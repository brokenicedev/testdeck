import CoreServices
import Foundation

/// Watches folders recursively with FSEvents and delivers batches of changed file paths
/// (absolute, real paths: FSEvents resolves symlinks). Events are coalesced by `latency`.
/// The stream stops when the watcher is deallocated or `stop()` is called.
public final class FileWatcher: @unchecked Sendable {
    public let paths: [String]
    public let events: AsyncStream<[String]>

    private let continuation: AsyncStream<[String]>.Continuation
    private let queue = DispatchQueue(label: "testdeck.filewatcher")
    private var stream: FSEventStreamRef?
    private let lock = NSLock()

    /// What the C callback holds: only the continuation (thread-safe), retained by the stream
    /// itself, so a callback still in flight while the watcher goes away stays valid.
    private final class Sink {
        let continuation: AsyncStream<[String]>.Continuation
        init(_ c: AsyncStream<[String]>.Continuation) { continuation = c }
    }

    public init(paths: [String], latency: TimeInterval = 0.3) {
        self.paths = paths
        (events, continuation) = AsyncStream.makeStream(of: [String].self, bufferingPolicy: .bufferingNewest(64))
        start(latency: latency)
    }

    deinit { stop() }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        continuation.finish()
    }

    private func start(latency: TimeInterval) {
        guard !paths.isEmpty else { continuation.finish(); return }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(Sink(continuation)).toOpaque(),
            retain: nil,
            release: { info in if let info { Unmanaged<Sink>.fromOpaque(info).release() } },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as NSArray
            var changed: [String] = []
            for i in 0..<count {
                guard let path = array[i] as? String else { continue }
                let flag = Int(flags[i])
                // Directory-only metadata events carry no file change worth acting on.
                if flag & kFSEventStreamEventFlagItemIsDir != 0, flag & kFSEventStreamEventFlagItemRemoved == 0,
                   flag & kFSEventStreamEventFlagItemRenamed == 0, flag & kFSEventStreamEventFlagItemCreated == 0 { continue }
                changed.append(path)
            }
            if !changed.isEmpty { sink.continuation.yield(changed) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else {
            Unmanaged<Sink>.fromOpaque(context.info!).release()
            continuation.finish()
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }
}
