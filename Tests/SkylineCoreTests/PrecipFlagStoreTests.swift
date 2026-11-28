import Foundation
import Testing
@testable import SkylineCore

struct PrecipFlagStoreTests {
    private let slot = PrecipSynthetic.utc(2026, 11, 28, 18, 44)

    @Test func lagWindowIsInclusiveAndRejectsTheFuture() async {
        let store = PrecipFlagStore(fetch: { _ in nil }, now: { self.slot })
        #expect(await store.lagAllows(frame: slot, maskValid: slot.addingTimeInterval(-359)))
        #expect(await store.lagAllows(frame: slot, maskValid: slot.addingTimeInterval(-360)))
        #expect(await !store.lagAllows(frame: slot, maskValid: slot.addingTimeInterval(-361)))
        #expect(await !store.lagAllows(frame: slot, maskValid: slot.addingTimeInterval(1)))
    }

    @Test func fieldIfReadyDoesNotStartAFetch() async {
        let gate = PrecipGate()
        let calls = Counter()
        let store = PrecipFlagStore(fetch: { _ in
            calls.add()
            await gate.wait()
            return Data()
        }, now: { self.slot }, requestTimeout: 5)
        let ready = Task { await store.fieldIfReady(slot: slot) }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(calls.value == 0)
        gate.open()
        #expect(await ready.value == nil)
        #expect(calls.value == 0)
    }

    @Test func awsHitThenNcepAndOlderSlots() async throws {
        let aws = try #require(PrecipFlagEndpoints.aws(slot))
        let store = PrecipFlagStore(fetch: { url in
            url == aws ? Data([1]) : nil
        }, now: { self.slot }, decode: { _, requested in precipTinyField(valid: requested) })
        let field = await store.resolve(slot: slot)
        #expect(field?.valid == slot)
        #expect(await store.fetches == 1)

        let ncep = PrecipFlagStore(fetch: { url in
            url.host == PrecipFlagEndpoints.ncepHost && url.absoluteString.contains("184400") ? Data([1]) : nil
        }, now: { self.slot }, decode: { _, requested in precipTinyField(valid: requested) })
        #expect(await ncep.resolve(slot: slot)?.valid == slot)
        #expect(await ncep.fetches == 2)

        let older = slot.addingTimeInterval(-240)
        let fell = PrecipFlagStore(fetch: { url in
            url.absoluteString.contains("184000") ? Data([1]) : nil
        }, now: { self.slot }, decode: { _, requested in precipTinyField(valid: requested) })
        #expect(await fell.resolve(slot: slot)?.valid == older)
        #expect(await fell.fetches == 5)
    }

    @Test func badValidTimeIsNotCached() async {
        let tooOld = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, _ in
            precipTinyField(valid: self.slot.addingTimeInterval(-361))
        })
        #expect(await tooOld.resolve(slot: slot) == nil)
        #expect(await tooOld.fieldIfReady(slot: slot) == nil)
        #expect(await tooOld.isBackingOff(slot))

        let future = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, _ in
            precipTinyField(valid: self.slot.addingTimeInterval(30))
        })
        #expect(await future.resolve(slot: slot) == nil)
        #expect(await future.heldBytes == 0)

        let ok = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, _ in
            precipTinyField(valid: self.slot.addingTimeInterval(-359))
        })
        #expect(await ok.resolve(slot: slot)?.valid == slot.addingTimeInterval(-359))
    }

    @Test func allUntypedFieldIsReturned() async {
        let store = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, requested in
            precipTinyField(valid: requested, cls: 0)
        })
        let field = await store.resolve(slot: slot)
        #expect(field?.runClass.allSatisfy { $0 == 0 } == true)
    }

    @Test func corruptDataBacksOffWithoutASecondFetch() async {
        let store = PrecipFlagStore(fetch: { _ in Data([0x00]) }, now: { self.slot })
        #expect(await store.resolve(slot: slot) == nil)
        let first = await store.fetches
        #expect(first > 0)
        #expect(await store.isBackingOff(slot))
        #expect(await store.resolve(slot: slot) == nil)
        #expect(await store.fetches == first)
        #expect(PrecipFlagStore.backoff(attempts: 1) == 10)
        #expect(PrecipFlagStore.backoff(attempts: 2) == 20)
        #expect(PrecipFlagStore.backoff(attempts: 8) == 300)
    }

    @Test func concurrentResolvesShareOneFetch() async {
        let gate = PrecipGate()
        let calls = Counter()
        let store = PrecipFlagStore(fetch: { _ in
            calls.add()
            await gate.wait()
            return Data([1])
        }, now: { self.slot }, requestTimeout: 5, decode: { _, requested in precipTinyField(valid: requested) })
        let first = Task { await store.resolve(slot: slot) }
        let second = Task { await store.resolve(slot: slot) }
        for _ in 0..<100 where calls.value < 1 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(calls.value == 1)
        gate.open()
        #expect(await first.value?.valid == slot)
        #expect(await second.value?.valid == slot)
        #expect(calls.value == 1)
    }

    @Test func lruHonoursTheSlotCapAndTheByteCap() async {
        let store = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, requested in
            precipTinyField(valid: requested)
        })
        for minute in 0..<45 {
            let when = slot.addingTimeInterval(Double(minute) * 120)
            _ = await store.resolve(slot: when)
        }
        #expect(await store.count <= PrecipFlagStore.slotCap)

        let heavy = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, requested in
            precipTinyField(valid: requested, runs: 400_000)
        })
        for minute in 0..<15 {
            let when = slot.addingTimeInterval(Double(minute) * 120)
            _ = await store.resolve(slot: when)
        }
        #expect(await heavy.heldBytes <= PrecipFlagStore.byteCap)
        #expect(await heavy.count < 15)
    }

    @Test func purgeDropsADecodeThatFinishesLate() async {
        let gate = PrecipGate()
        let resolved = Counter()
        let store = PrecipFlagStore(fetch: { _ in
            await gate.wait()
            return Data([1])
        }, now: { self.slot }, requestTimeout: 5, onResolved: { _ in resolved.add() }, decode: { _, requested in
            precipTinyField(valid: requested)
        })
        let pending = Task { await store.resolve(slot: slot) }
        for _ in 0..<50 where await store.fetches < 1 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await store.fetches >= 1)
        await store.purge()
        gate.open()
        #expect(await pending.value == nil)
        #expect(await store.heldBytes == 0)
        #expect(resolved.value == 0)
    }

    @Test func pinRefetchesOnlyTheMaskThatWon() async {
        let seen = ListBox()
        let store = PrecipFlagStore(fetch: { url in
            seen.add(url.absoluteString)
            return url.absoluteString.contains("184200") ? Data([1]) : nil
        }, now: { self.slot }, decode: { _, requested in precipTinyField(valid: requested) })
        #expect(await store.resolve(slot: slot)?.valid == slot.addingTimeInterval(-120))
        await store.trim(keep: 0)
        #expect(await store.heldBytes == 0)
        #expect(await store.count == 0)
        seen.clear()
        #expect(await store.resolve(slot: slot)?.valid == slot.addingTimeInterval(-120))
        let again = seen.values
        #expect(!again.isEmpty)
        #expect(again.allSatisfy { $0.contains("184200") })
        #expect(again.allSatisfy { !$0.contains("184400") && !$0.contains("184000") })
    }

    @Test func trimThenRestoreKeepsTheCap() async {
        let store = PrecipFlagStore(fetch: { _ in Data([1]) }, now: { self.slot }, decode: { _, requested in
            precipTinyField(valid: requested)
        })
        for minute in 0..<6 {
            _ = await store.resolve(slot: slot.addingTimeInterval(Double(minute) * 120))
        }
        await store.trim(keep: 2)
        #expect(await store.count <= 2)
        await store.restore()
        _ = await store.resolve(slot: slot.addingTimeInterval(6 * 120))
        #expect(await store.count == 3)
    }

    @Test func waitAfterOpenReturnsImmediately() async {
        let gate = PrecipGate()
        gate.open()
        await gate.wait()
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }
}

private final class ListBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    func clear() { lock.lock(); items.removeAll(); lock.unlock() }
}
