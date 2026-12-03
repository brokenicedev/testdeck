import Foundation
import TestDeckKit

/// What Watch Mode did last, shown under the run bar.
struct WatchActivity: Equatable {
    enum Kind: Equatable {
        /// Related tests are running.
        case ran
        /// The run started by the last save is over.
        case passed
        case failed
        /// Nothing related to run.
        case skipped
        /// The change affects every test: not run automatically.
        case affectsAll
        /// Changes arrived during a run: they run when it ends.
        case queued
        case error
    }

    var kind: Kind
    var message: String
    var date = Date()
}

/// Watch Mode and the automatic test-tree refresh. FSEvents watches the project and the
/// local packages symlinked in vendor/ for the whole session: test files and configuration
/// changes refresh the tree; with Watch Mode on, related tests run again.
extension ProjectSession {
    /// Wait after the last change before acting: editors save several files at once.
    private static let debounce: Duration = .milliseconds(400)

    func setWatching(_ on: Bool) {
        guard on != isWatching else { return }
        isWatching = on
        onWatchingChanged?(on)
        pendingWatchChanges = []
        watchActivity = nil
        if on {
            RunNotifier.requestAuthorization()
            updateFileWatcher()
        }
    }

    /// (Re)starts FSEvents on the project root and the linked packages when they change.
    func updateFileWatcher() {
        let rootPath = Self.realPath(root.path)
        let paths = [rootPath] + vendorLinks.map(\.target).filter { !$0.hasPrefix(rootPath + "/") }
        guard paths != watchedPaths || fileWatcher == nil else { return }
        fileWatchTask?.cancel()
        fileWatcher?.stop()
        watchedPaths = paths
        let watcher = FileWatcher(paths: paths)
        fileWatcher = watcher
        fileWatchTask = Task { [weak self] in
            for await batch in watcher.events {
                guard let self else { return }
                self.received(batch)
            }
        }
    }

    private func received(_ batch: [String]) {
        changeBuffer += batch
        changeDebounce?.cancel()
        changeDebounce = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled, let self else { return }
            let paths = self.changeBuffer
            self.changeBuffer = []
            await self.handleChanges(paths)
        }
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Relative path of a watched absolute path (FSEvents reports real paths).
    func relativePath(_ absolute: String) -> String? {
        let rootPath = watchedPaths.first ?? root.path
        if absolute.hasPrefix(rootPath + "/") { return String(absolute.dropFirst(rootPath.count + 1)) }
        for link in vendorLinks where absolute.hasPrefix(link.target + "/") {
            return link.relative + "/" + absolute.dropFirst(link.target.count + 1)
        }
        return nil
    }

    func handleChanges(_ absolute: [String]) async {
        let changes = WatchPlanner.relevant(absolute.compactMap(relativePath), linkedPackages: vendorLinks.map(\.relative))
        guard !changes.isEmpty else { return }
        if catalog == nil || WatchPlanner.needsRescan(changes, catalog: catalog ?? .empty) {
            await refresh()
        }
        guard isWatching else { return }
        if isRunning {
            pendingWatchChanges += changes
            watchActivity = WatchActivity(kind: .queued, message: tr("Changes saved during the run: related tests run when it ends"))
            return
        }
        await runWatch(changes)
    }

    private func runWatch(_ changes: [(path: String, kind: WatchChangeKind)]) async {
        guard let catalog else { return }
        let root = root
        let strategy = watchStrategy
        let decision = await Task.detached(priority: .userInitiated) {
            WatchPlanner.plan(changed: changes, catalog: catalog, strategy: strategy) {
                try? String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)
            }
        }.value
        guard let scope = decision.scope else {
            watchActivity = WatchActivity(kind: decision.affectsAllTests ? .affectsAll : .skipped, message: decision.summary)
            return
        }
        watchActivity = WatchActivity(kind: .ran, message: decision.summary)
        do {
            try await start(.scope(scope), coverage: false, confirmed: false, profile: nil, title: decision.summary, fromWatch: true)
        } catch {
            watchActivity = WatchActivity(kind: .error, message: error.localizedDescription)
        }
    }

    /// Called when a run is over: notification, then the changes saved meanwhile.
    func runEnded(_ run: TestRunState, fromWatch: Bool) {
        RunNotifier.runEnded(run, project: projectName)
        if fromWatch, var activity = watchActivity, activity.kind == .ran {
            switch run.status {
            case .passed: activity.kind = .passed
            case .cancelled: activity.kind = .skipped
            default: activity.kind = .failed
            }
            watchActivity = activity
        }
        guard isWatching, !pendingWatchChanges.isEmpty else { return }
        var seen = Set<String>()
        let changes = pendingWatchChanges.filter { seen.insert($0.path).inserted }
        pendingWatchChanges = []
        Task { await runWatch(changes) }
    }
}
