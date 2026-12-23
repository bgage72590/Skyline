import Foundation

/// Item 1 (saved cities wiped by new builds): where sync may run and with which files, the explicit
/// delete log, the launch reconcile and the one-time recovery. Pure or file-only, so it's testable here.
public enum LocationPersistence {
    public static var bundleID: String { SkylineIdentity.bundleID }

    /// This Mac's cities in their order, plus any city from the last-synced state this process lacks, in the
    /// place it has there, unless this Mac recorded deleting it (a delete just before a quit or crash stays
    /// deleted). `deleted` holds only the deletes that still count (`SyncDocument.overrules`).
    public static func launchLocations(local: [WeatherLocation], lastSynced: [WeatherLocation],
                                       deleted: [String: Date] = [:]) -> [WeatherLocation] {
        LocationList.filling(local.filter { deleted[$0.id] == nil },
                             from: lastSynced.filter { !$0.isCurrentLocation && deleted[$0.id] == nil })
    }
}

/// Where sync reads and writes. nil = no sync at all (an unbundled or test process without an
/// explicit override file: its defaults domain holds another city list, which is what wiped them).
public struct SyncEnvironment: Equatable, Sendable {
    /// sync.json (nil when iCloud Drive is off: cities stay on this Mac).
    public var fileURL: URL?
    public var stateURL: URL
    public var deletionsURL: URL
    /// Logged re-adds (search, undo) not yet synced, next to the delete log.
    public var additionsURL: URL { deletionsURL.deletingLastPathComponent().appendingPathComponent("additions.json") }
    /// nil = UserDefaults.standard; otherwise an isolated suite that never touches the real app's defaults.
    public var defaultsSuite: String?
    public var isOverride: Bool { defaultsSuite != nil }

    public static let overrideArgument = "-SkylineSyncFile"
    /// Default-build QA suite. The share identity ignores `-SkylineSyncFile` entirely.
    public static var overrideSuite: String { SkylineIdentity.overrideSuite(for: SkylineIdentity.defaultBundleID) }

    public static func resolve(bundleIdentifier: String?, arguments: [String], home: URL,
                               iCloudAvailable: Bool) -> SyncEnvironment? {
        let identity = bundleIdentifier ?? ""
        // Share and QA must not be pointed at Brian's sync.json / accuracy.json.
        if identity != SkylineIdentity.shareBundleID && identity != SkylineIdentity.qaBundleID,
           let i = arguments.firstIndex(of: overrideArgument), arguments.indices.contains(i + 1) {
            // QA hook: everything next to the override file, nothing shared with the real app.
            let file = URL(fileURLWithPath: arguments[i + 1])
            let dir = file.deletingLastPathComponent()
                .appendingPathComponent("." + file.deletingPathExtension().lastPathComponent + "-state", isDirectory: true)
            return SyncEnvironment(fileURL: file, stateURL: dir.appendingPathComponent("sync-state.json"),
                                   deletionsURL: dir.appendingPathComponent("deletions.json"), defaultsSuite: overrideSuite)
        }
        if identity == SkylineIdentity.shareBundleID || identity == SkylineIdentity.qaBundleID {
            // Share and QA never read or write iCloud Drive/Skyline/sync.json. QA is the same switch:
            // its own Application Support directory, and no accuracy.json beside Brian's sync file.
            let support = home.appendingPathComponent(
                "Library/Application Support/\(identity)", isDirectory: true)
            return SyncEnvironment(fileURL: nil, stateURL: support.appendingPathComponent("sync-state.json"),
                                   deletionsURL: support.appendingPathComponent("deletions.json"), defaultsSuite: nil)
        }
        guard identity == SkylineIdentity.defaultBundleID else { return nil }
        let support = home.appendingPathComponent(
            "Library/Application Support/\(SkylineIdentity.defaultBundleID)", isDirectory: true)
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")
        return SyncEnvironment(fileURL: iCloudAvailable ? icloud : nil, stateURL: support.appendingPathComponent("sync-state.json"),
                               deletionsURL: support.appendingPathComponent("deletions.json"), defaultsSuite: nil)
    }
}

/// Logged re-adds use the same on-disk log (`additions.json`).
public typealias AdditionLog = DeletionLog

/// The user's deletes, written synchronously (atomic) at delete time so a quit or crash before the next
/// push can't bring the city back. Entries age out after 180 days, like tombstones, or go as soon as another
/// Mac has added the city back (`forgetOverruled`).
public final class DeletionLog: @unchecked Sendable {
    public let url: URL
    public private(set) var entries: [String: Date]
    /// The city's sync version this Mac had seen when the entry was recorded (Sint Maarten fix): a pending
    /// delete is overruled only by a re-add with a higher version, never by a later wall-clock stamp.
    public private(set) var seenVersions: [String: Int]
    private var versionsURL: URL { url.deletingPathExtension().appendingPathExtension("versions.json") }
    private let lock = NSLock()

    public init(url: URL, now: Date = Date()) {
        self.url = url
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let read = (try? Data(contentsOf: url)).flatMap { try? dec.decode([String: Date].self, from: $0) } ?? [:]
        entries = read.filter { now.timeIntervalSince($0.value) < 180 * 86400 }
        let vURL = url.deletingPathExtension().appendingPathExtension("versions.json")
        let v = (try? Data(contentsOf: vURL)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
        seenVersions = v.filter { read[$0.key] != nil && now.timeIntervalSince(read[$0.key]!) < 180 * 86400 }
    }

    public func record(_ id: String, at date: Date = Date(), seenVersion: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        entries[id] = date
        seenVersions[id] = seenVersion
        write()
    }

    public func forget(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        guard entries.removeValue(forKey: id) != nil else { return }
        seenVersions[id] = nil
        write()
    }

    /// Drops the deletes `doc` has overruled. Left in the log, such an entry took the city out of the list
    /// again at every launch, until the sync a moment later put it back.
    public func forgetOverruled(by doc: SyncDocument) {
        for (id, at) in entries where doc.overrules(deleteOf: id, at: at, seenVersion: seenVersions[id]) { forget(id) }
    }

    private func write() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .sortedKeys
        guard let data = try? enc.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Versions first (CR #10 L4): a crash between the two atomic writes never leaves a delete without its
        // seen version; at worst a stale version for an entry that wasn't written, which `init` ignores.
        if let v = try? enc.encode(seenVersions) { try? v.write(to: versionsURL, options: .atomic) }
        try? data.write(to: url, options: .atomic)
    }
}

public enum LocationRecovery {
    /// Tombstones that no delete action recorded (not in the synced `deletedByUser`, not in this Mac's
    /// log) were inferred by pre-fix builds, i.e. the wipe. One city or many, any timestamps. A bulk
    /// delete made by a fixed build is always recorded, so it is never read as a wipe.
    public static func wipedIDs(removed: [String: Date], userDeleted: [String: Date], localDeletions: [String: Date],
                                present: Set<String>, before cutoff: Date) -> [String] {
        removed.filter { id, at in
            !present.contains(id) && userDeleted[id] == nil && localDeletions[id] == nil && at < cutoff
                && coordinate(fromID: id) != nil
        }.map(\.key).sorted()
    }

    /// Saved-city ids are "%.4f,%.4f" of the coordinate.
    public static func coordinate(fromID id: String) -> Coordinate? {
        let parts = id.split(separator: ",")
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return Coordinate(latitude: lat, longitude: lon)
    }

    /// Cities to add back: legacy records first (they carry names), else rebuilt from the id's coordinate.
    public static func recover(current: [WeatherLocation], legacy: [WeatherLocation], removed: [String: Date],
                               userDeleted: [String: Date] = [:], localDeletions: [String: Date] = [:],
                               before cutoff: Date = .distantFuture) -> [WeatherLocation] {
        var have = Set(current.map(\.id))
        let wiped = wipedIDs(removed: removed, userDeleted: userDeleted, localDeletions: localDeletions,
                             present: have, before: cutoff)
        let legacyByID = Dictionary(legacy.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [WeatherLocation] = []
        for id in wiped where have.insert(id).inserted {
            if let l = legacyByID[id], !l.isCurrentLocation { out.append(l); continue }
            guard let c = coordinate(fromID: id) else { continue }
            out.append(WeatherLocation(id: id, name: String(format: "%.2f, %.2f", c.latitude, c.longitude), coordinate: c))
        }
        return out
    }
}

/// What the coordinator does at launch when this Mac has synced before (testable without AppKit).
public enum LaunchSync {
    public static let recoveryFlagKey = "recovery.wipedCities.v1"

    public struct Plan: Equatable, Sendable {
        public var cities: [WeatherLocation]
        public var recovered: [WeatherLocation]
    }

    /// Reconcile (missing ≠ deleted, recorded deletes stay deleted), then, once per Mac (flag in
    /// `defaults`), add back the cities a pre-fix build tombstoned without a delete action.
    ///
    /// A recorded delete no longer counts once `last` shows the city added back on another Mac: it took the
    /// city away here at launch, and the sync that followed put it back at the bottom of every Mac's list.
    public static func plan(local: [WeatherLocation], last: SyncDocument, deletions: [String: Date],
                            deletionVersions: [String: Int] = [:], legacy: [WeatherLocation],
                            defaults: UserDefaults, now: Date = Date()) -> Plan {
        let standing = deletions.filter { !last.overrules(deleteOf: $0.key, at: $0.value, seenVersion: deletionVersions[$0.key]) }
        var cities = LocationPersistence.launchLocations(local: local, lastSynced: last.locations, deleted: standing)
        var recovered: [WeatherLocation] = []
        if !defaults.bool(forKey: recoveryFlagKey) {
            recovered = LocationRecovery.recover(current: cities, legacy: legacy, removed: last.removed,
                                                 userDeleted: last.deletedByUser, localDeletions: deletions, before: now)
            cities += recovered
            defaults.set(true, forKey: recoveryFlagKey)
        }
        return Plan(cities: cities, recovered: recovered)
    }
}
