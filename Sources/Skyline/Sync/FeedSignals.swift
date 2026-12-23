import Foundation
import SkylineCore
import os

/// Wakes the auto-updater when the iCloud feed changes, without polling.
///
/// `NSMetadataQuery` is the signal that matches the checker's ubiquitous status: it reports
/// `current` for items in the feed folder, including ones that were dataless, and it can be
/// restarted after sleep (a query started before sleep often stays quiet). The file presenter
/// covers a coordinated write that Spotlight has not indexed yet, which is common for a minute
/// or two after wake. Both are event-driven. Subitem callbacks are limited to the three feed
/// names, so `sync.json` beside them does not stat. A missed signal still lands in the backoff.
final class FeedSignals: NSObject, NSFilePresenter {
    let folder: URL
    private let onActivity: @MainActor () -> Void
    private let query = NSMetadataQuery()
    private let presenterQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "skyline.feed.presenter"
        return queue
    }()
    private var running = false
    private let relayQueued = OSAllocatedUnfairLock(initialState: false)

    init(folder: URL, onActivity: @escaping @MainActor () -> Void) {
        self.folder = folder
        self.onActivity = onActivity
        super.init()
    }

    private static let queryNotificationNames: [Notification.Name] = [
        .NSMetadataQueryDidFinishGathering,
        .NSMetadataQueryDidUpdate,
    ]

    var presentedItemURL: URL? { folder }
    var presentedItemOperationQueue: OperationQueue { presenterQueue }

    @MainActor
    func start() {
        guard !running else { return }
        running = true
        NSFileCoordinator.addFilePresenter(self)
        query.searchScopes = [folder]
        // Match each feed file name with its own equality predicate, joined with OR.
        query.predicate = NSCompoundPredicate(
            orPredicateWithSubpredicates: FeedWatch.monitoredNames().map {
                NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, $0)
            })
        query.notificationBatchingInterval = FeedWatch.coalesce
        let center = NotificationCenter.default
        for name in Self.queryNotificationNames {
            // The block form of addObserver is @Sendable. Capturing this NSObject there fails the
            // warning-free share build. The selector hops to the main queue, which is where the
            // query is started.
            center.addObserver(self, selector: #selector(metadataChanged(_:)), name: name, object: query)
        }
        // False when metadata is unavailable. The presenter and the not-current backoff still run.
        _ = query.start()
    }

    /// Delivered on the thread that started the query. The stat runs on the main actor either way.
    @objc private func metadataChanged(_: Notification) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.handleQuery() }
        }
    }

    /// Sleep leaves a live query silent. Stop and start so the next gathering sees post-wake status.
    @MainActor
    func restartQuery() {
        guard running else { return }
        if query.isStarted { query.stop() }
        _ = query.start()
    }

    @MainActor
    func stop() {
        guard running else { return }
        running = false
        NotificationCenter.default.removeObserver(self)
        if query.isStarted { query.stop() }
        NSFileCoordinator.removeFilePresenter(self)
    }

    func presentedSubitemDidChange(at url: URL) { relay(url) }
    func presentedSubitemDidAppear(at url: URL) { relay(url) }

    @MainActor
    private func handleQuery() {
        guard running else { return }
        query.disableUpdates()
        onActivity()
        if running { query.enableUpdates() }
    }

    /// Presenter callbacks are not on the main queue and must return without coordinating.
    private func relay(_ url: URL) {
        guard FeedWatch.isFeedEventName(url.lastPathComponent) else { return }
        scheduleActivity()
    }

    /// One main-queue stat per burst. The stat reads the files as they are now, so coalescing
    /// does not drop a download that finished while an earlier callback was waiting.
    private func scheduleActivity() {
        let alreadyQueued = relayQueued.withLock { queued -> Bool in
            if queued { return true }
            queued = true
            return false
        }
        guard !alreadyQueued else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.relayQueued.withLock { $0 = false }
                guard self.running else { return }
                self.onActivity()
            }
        }
    }
}
