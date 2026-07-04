import Foundation
import CoreServices

/// Watches a folder subtree for changes and fires a debounced callback. Used to trigger an
/// incremental re-index when new screenshots land, so the index stays fresh with no button press.
///
/// The callback fires on a private serial queue, coalesced so a burst of filesystem events
/// (a screenshot write is several events) results in one re-index, not dozens.
public final class FolderWatcher {

    private let url: URL
    private let latency: TimeInterval
    private let onChange: @Sendable () -> Void

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.isaiahmcpeak.shotfinder.folderwatcher")

    /// - Parameters:
    ///   - url: folder to watch (recursively).
    ///   - latency: seconds FSEvents coalesces events over before delivering. A slightly high
    ///     value is deliberate: it batches the multiple events of one screenshot write.
    ///   - onChange: called on a background queue after a coalesced batch of changes.
    public init(url: URL, latency: TimeInterval = 2.0, onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.latency = latency
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Begin watching. Safe to call once; a second call is ignored while already running.
    public func start() {
        queue.async { [weak self] in
            guard let self, self.stream == nil else { return }

            // Pass an unretained pointer to self through the FSEvents context. We invalidate
            // the stream in stop()/deinit before self dies, so the pointer stays valid.
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.onChange()
            }

            let flags = UInt32(
                kFSEventStreamCreateFlagUseCFTypes |
                kFSEventStreamCreateFlagFileEvents |
                kFSEventStreamCreateFlagIgnoreSelf
            )

            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                [self.url.path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                self.latency,
                flags
            ) else {
                return
            }

            FSEventStreamSetDispatchQueue(stream, self.queue)
            FSEventStreamStart(stream)
            self.stream = stream
        }
    }

    /// Stop watching and release the stream.
    public func stop() {
        queue.sync {
            guard let stream = self.stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}
