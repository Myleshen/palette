import CoreServices
import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Persists one scope's snapshot in a small SQLite database keyed by the
/// scope signature hash, so a cold launch serves the first query from disk and
/// the native walk refreshes in the background. Older than 24 h is ignored.
public struct PathDiskCache: Sendable {
    public static let maxAge: TimeInterval = 24 * 60 * 60
    private static let version = 2
    // shortcut: a snapshot above this is not cached (the walk cap is 150k);
    // raise both together if the cap grows.
    private static let maxEntries = 200_000

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Blocking SQLite read: callers must be off the main thread.
    public func load(signature: String, now: Date = Date()) -> [PathEntry]? {
        let url = url(for: signature)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db = handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        defer { sqlite3_close(db) }

        guard let meta = Self.readMeta(db),
              meta.version == Self.version,
              meta.signature == signature,
              now.timeIntervalSince(meta.created) < Self.maxAge else {
            return nil
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT path, is_dir FROM entries ORDER BY seq", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }

        var entries: [PathEntry] = []
        entries.reserveCapacity(min(meta.count, 20_000))
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement, 0) else { continue }
            let path = String(cString: raw)
            let isDirectory = sqlite3_column_int(statement, 1) != 0
            entries.append(PathEntry(path: path, isDirectory: isDirectory))
            if entries.count > Self.maxEntries { return nil }
        }
        return entries
    }

    public func save(_ entries: [PathEntry], signature: String) {
        guard !entries.isEmpty, entries.count <= Self.maxEntries else { return }
        let url = url(for: signature)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        defer { sqlite3_close(db) }

        let setup = """
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS entries (seq INTEGER PRIMARY KEY, path TEXT NOT NULL, is_dir INTEGER NOT NULL);
        """
        guard sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK else { return }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE; DELETE FROM entries;", nil, nil, nil) == SQLITE_OK else { return }
        var committed = false
        defer {
            if !committed { sqlite3_exec(db, "ROLLBACK;", nil, nil, nil) }
        }

        var insert: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO entries(seq, path, is_dir) VALUES (?, ?, ?)", -1, &insert, nil) == SQLITE_OK,
              let insert else { return }
        defer { sqlite3_finalize(insert) }

        for (index, entry) in entries.enumerated() {
            sqlite3_reset(insert)
            sqlite3_clear_bindings(insert)
            sqlite3_bind_int64(insert, 1, Int64(index))
            sqlite3_bind_text(insert, 2, entry.path, -1, sqliteTransient)
            sqlite3_bind_int(insert, 3, entry.isDirectory ? 1 : 0)
            guard sqlite3_step(insert) == SQLITE_DONE else { return }
        }

        var meta: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT OR REPLACE INTO meta(key, value) VALUES ('version', ?), ('signature', ?), ('created', ?), ('count', ?)",
            -1,
            &meta,
            nil
        ) == SQLITE_OK, let meta else { return }
        defer { sqlite3_finalize(meta) }
        sqlite3_bind_text(meta, 1, String(Self.version), -1, sqliteTransient)
        sqlite3_bind_text(meta, 2, signature, -1, sqliteTransient)
        sqlite3_bind_text(meta, 3, String(Date().timeIntervalSince1970), -1, sqliteTransient)
        sqlite3_bind_text(meta, 4, String(entries.count), -1, sqliteTransient)
        guard sqlite3_step(meta) == SQLITE_DONE else { return }
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else { return }
        committed = true
    }

    private struct Meta {
        var version: Int
        var signature: String
        var created: Date
        var count: Int
    }

    private static func readMeta(_ db: OpaquePointer) -> Meta? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM meta", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var values: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let keyRaw = sqlite3_column_text(statement, 0),
                  let valueRaw = sqlite3_column_text(statement, 1) else { continue }
            values[String(cString: keyRaw)] = String(cString: valueRaw)
        }
        guard let version = values["version"].flatMap(Int.init),
              let signature = values["signature"],
              let createdRaw = values["created"].flatMap(Double.init),
              let count = values["count"].flatMap(Int.init) else {
            return nil
        }
        return Meta(
            version: version,
            signature: signature,
            created: Date(timeIntervalSince1970: createdRaw),
            count: count
        )
    }

    private func url(for signature: String) -> URL {
        // FNV-1a: `hashValue` is seeded per process and would miss every launch.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in signature.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return directory
            .appendingPathComponent("Paths", isDirectory: true)
            .appendingPathComponent("\(String(hash, radix: 16)).sqlite")
    }
}

/// Coalesces FSEvents directory changes into one callback after a quiet
/// debounce interval. The callback never scans; the owner marks its snapshot
/// stale and schedules a background refresh.
public final class PathChangeWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.myleshen.palette.paths.fsevents")
    private let debounce: TimeInterval
    private let handler: @Sendable () -> Void
    private let eventFilter: @Sendable (String) -> Bool
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    private var stopped = false

    public init?(
        paths: [String],
        latency: CFTimeInterval = 0.5,
        debounce: TimeInterval = 1.0,
        eventFilter: @escaping @Sendable (String) -> Bool = { _ in true },
        handler: @escaping @Sendable () -> Void
    ) {
        guard !paths.isEmpty else { return nil }
        self.debounce = max(0, debounce)
        self.handler = handler
        self.eventFilter = eventFilter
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
                | kFSEventStreamCreateFlagIgnoreSelf
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, eventPaths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<PathChangeWatcher>.fromOpaque(info).takeUnretainedValue()
                let changed = Unmanaged<CFArray>.fromOpaque(UnsafeRawPointer(eventPaths)).takeUnretainedValue() as NSArray
                var relevant = false
                for case let path as String in changed where watcher.eventFilter(path) {
                    relevant = true
                    break
                }
                if relevant { watcher.schedule() }
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            return nil
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        stop()
    }

    public func stop() {
        lock.lock()
        stopped = true
        pending?.cancel()
        pending = nil
        let stream = self.stream
        self.stream = nil
        lock.unlock()
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private func schedule() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isStopped = self.stopped
            self.pending = nil
            self.lock.unlock()
            if !isStopped { self.handler() }
        }
        pending = work
        lock.unlock()
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
