import CoreServices
import Foundation

/// One filesystem stamp: path, modification date and byte size. Used to
/// invalidate caches (terminal font, config watchers) without rereading a file.
struct FileStamp: Equatable, Sendable {
    var path: String
    var modified: TimeInterval?
    var size: Int64?

    static func read(_ url: URL) -> FileStamp {
        let values = try? url.resourceValues(forKeys: [
            .contentModificationDateKey,
            .fileSizeKey,
        ])
        return FileStamp(
            path: url.standardizedFileURL.path,
            modified: values?.contentModificationDate?.timeIntervalSince1970,
            size: values?.fileSize.map(Int64.init)
        )
    }
}

/// Recursive directory watcher built on FSEvents. The event callback only
/// wakes the owner; it never scans directories itself. The owner coalesces the
/// work and compares stamps off the main thread.
final class FSEventsWatcher {
    typealias Handler = @Sendable () -> Void

    private let queue = DispatchQueue(label: "dev.myleshen.palette.fsevents")
    private let handler: Handler
    private var stream: FSEventStreamRef?

    init(paths: [String], latency: CFTimeInterval = 0.3, handler: @escaping Handler) {
        self.handler = handler
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.fire()
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        )
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        stop()
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private func fire() {
        handler()
    }
}
