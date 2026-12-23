import Foundation
import SQLite3

public struct BrowserHistoryEntry: Equatable, Sendable {
    public var browser: BrowserSource
    public var title: String
    public var url: String
    public var lastVisited: Date?

    public init(browser: BrowserSource, title: String, url: String, lastVisited: Date?) {
        self.browser = browser
        self.title = title
        self.url = url
        self.lastVisited = lastVisited
    }
}

public enum BrowserReadError: Error, LocalizedError, Equatable, Sendable {
    case permissionDenied(String)
    case database(code: Int32, message: String)
    case unreadable(String)
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied(let message):
            return message
        case .database(let code, let message):
            return "SQLite error \(code): \(message)"
        case .unreadable(let message):
            return message
        case .malformed(let message):
            return message
        }
    }

    /// macOS privacy denials surface as SQLITE_AUTH or a plain message.
    public var isPermissionProblem: Bool {
        switch self {
        case .permissionDenied:
            return true
        case .database(let code, let message):
            return code == SQLITE_AUTH
                || code == SQLITE_CANTOPEN
                || message.localizedCaseInsensitiveContains("authorization denied")
                || message.localizedCaseInsensitiveContains("operation not permitted")
        case .unreadable, .malformed:
            return false
        }
    }

    public var isBusy: Bool {
        guard case .database(let code, _) = self else { return false }
        return code == SQLITE_BUSY || code == SQLITE_LOCKED
    }
}

/// Read-only SQLite access for browser History files. Nothing here creates,
/// updates or writes a browser database: a locked/readonly failure falls back
/// to copying the database (and its `-wal`/`-shm` sidecars) into a temporary
/// directory that is removed after the query.
enum BrowserSQLite {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func withReadOnlyDatabase<T>(at url: URL, _ body: (OpaquePointer) throws -> T) throws -> T {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw BrowserReadError.unreadable("database file not found")
        }
        do {
            return try openAndRun(url, body)
        } catch let original as BrowserReadError {
            guard shouldCopyAndRetry(original) else { throw original }
            do {
                return try withTemporaryCopy(of: url) { copy in
                    try openAndRun(copy, body)
                }
            } catch {
                // Report the original read-only failure rather than hiding it
                // behind a temp-copy failure.
                throw original
            }
        }
    }

    private static func shouldCopyAndRetry(_ error: BrowserReadError) -> Bool {
        guard case .database(let code, let message) = error else { return false }
        if code == SQLITE_AUTH || message.localizedCaseInsensitiveContains("authorization denied") {
            return false
        }
        return code == SQLITE_BUSY
            || code == SQLITE_LOCKED
            || code == SQLITE_READONLY
            || code == SQLITE_IOERR
            || code == SQLITE_CANTOPEN
            || code == SQLITE_NOTADB
    }

    private static func openAndRun<T>(_ url: URL, _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard result == SQLITE_OK, let db = handle else {
            let code = result != SQLITE_OK ? result : (handle.map { sqlite3_errcode($0) } ?? SQLITE_CANTOPEN)
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open database"
            if let handle { sqlite3_close_v2(handle) }
            throw classify(code: code, message: message)
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_busy_timeout(db, 250)
        do {
            return try body(db)
        } catch let error as BrowserReadError {
            throw error
        } catch {
            let code = sqlite3_errcode(db)
            let message = String(cString: sqlite3_errmsg(db))
            throw classify(code: code, message: message)
        }
    }

    static func classify(code: Int32, message: String) -> BrowserReadError {
        if code == SQLITE_AUTH
            || message.localizedCaseInsensitiveContains("authorization denied")
            || message.localizedCaseInsensitiveContains("operation not permitted") {
            return .permissionDenied(message)
        }
        return .database(code: code, message: message)
    }

    private static func withTemporaryCopy<T>(of url: URL, _ body: (URL) throws -> T) throws -> T {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory
            .appendingPathComponent("palette-browser-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw BrowserReadError.unreadable("Could not create a temporary history copy: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: directory) }
        let copy = directory.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.copyItem(at: url, to: copy)
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: url.path + suffix)
                if fm.fileExists(atPath: sidecar.path) {
                    try? fm.copyItem(at: sidecar, to: URL(fileURLWithPath: copy.path + suffix))
                }
            }
        } catch {
            throw BrowserReadError.unreadable("Could not copy locked database: \(error.localizedDescription)")
        }
        return try body(copy)
    }

    static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            let code = sqlite3_errcode(db)
            let message = String(cString: sqlite3_errmsg(db))
            throw classify(code: code, message: message)
        }
        return statement
    }

    static func bindText(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let raw = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: raw)
    }

    /// Chrome/Chromium timestamps are microseconds since 1601-01-01 UTC.
    static func chromiumDate(microseconds: Double) -> Date? {
        guard microseconds.isFinite else { return nil }
        let seconds = microseconds / 1_000_000 - 11_644_473_600
        return date(secondsSince1970: seconds)
    }

    /// Gecko `places.sqlite` timestamps are microseconds since 1970-01-01 UTC.
    static func geckoDate(microseconds: Int64) -> Date? {
        guard microseconds > 0 else { return nil }
        let seconds = Double(microseconds) / 1_000_000
        guard seconds.isFinite else { return nil }
        return date(secondsSince1970: seconds)
    }

    /// Safari History is seconds since 2001-01-01 UTC.
    static func safariDate(secondsSince2001: Double) -> Date? {
        guard secondsSince2001.isFinite else { return nil }
        return date(secondsSince1970: secondsSince2001 + 978_307_200)
    }

    private static func date(secondsSince1970 seconds: Double) -> Date? {
        guard seconds.isFinite,
              seconds >= -62_135_596_800,
              seconds <= 253_402_300_799 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

public enum BrowserHistoryReader {
    /// Recent history from a Chromium `History` database, newest first.
    /// Search terms are applied in SQLite so old matching pages are reachable
    /// without loading the whole table; the result is always bounded by `limit`.
    public static func chromiumEntries(
        from database: URL,
        browser: BrowserSource,
        query: String = "",
        limit: Int = 50
    ) throws -> [BrowserHistoryEntry] {
        let terms = BrowserQuery.terms(query)
        let cap = max(1, min(limit, 200))
        var sql = "SELECT url, COALESCE(title, ''), last_visit_time FROM urls"
        if !terms.isEmpty {
            let clause = "(instr(lower(url), ?) > 0 OR instr(lower(COALESCE(title, '')), ?) > 0)"
            sql += " WHERE " + Array(repeating: clause, count: terms.count).joined(separator: " AND ")
        }
        sql += " ORDER BY last_visit_time DESC LIMIT ?"

        return try BrowserSQLite.withReadOnlyDatabase(at: database) { db in
            let statement = try BrowserSQLite.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var index: Int32 = 1
            for term in terms {
                let lowered = term.lowercased()
                BrowserSQLite.bindText(statement, index, lowered)
                BrowserSQLite.bindText(statement, index + 1, lowered)
                index += 2
            }
            sqlite3_bind_int64(statement, index, Int64(cap))

            var entries: [BrowserHistoryEntry] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_ROW {
                    let url = BrowserSQLite.text(statement, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { continue }
                    let title = BrowserSQLite.text(statement, 1)
                    // Chromium stores integer microseconds; read as Int64 so
                    // 1.3e16 values keep second precision before conversion.
                    let rawMicros = sqlite3_column_int64(statement, 2)
                    let visited = BrowserSQLite.chromiumDate(microseconds: Double(rawMicros))
                    entries.append(BrowserHistoryEntry(
                        browser: browser,
                        title: title,
                        url: url,
                        lastVisited: visited
                    ))
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw BrowserSQLite.classify(
                        code: sqlite3_errcode(db),
                        message: String(cString: sqlite3_errmsg(db))
                    )
                }
            }
            return entries
        }
    }

    /// Recent history from Safari's `History.db`, newest first. `History.db`
    /// is normally protected by Full Disk Access; a denial throws
    /// `.permissionDenied` / `.database(SQLITE_AUTH|SQLITE_CANTOPEN, …)`.
    public static func safariEntries(
        from database: URL,
        query: String = "",
        limit: Int = 50
    ) throws -> [BrowserHistoryEntry] {
        let terms = BrowserQuery.terms(query)
        let cap = max(1, min(limit, 200))
        var sql = """
        SELECT hi.url,
               COALESCE((
                   SELECT hv2.title
                   FROM history_visits hv2
                   WHERE hv2.history_item_id = hi.id
                     AND hv2.title IS NOT NULL
                     AND hv2.title != ''
                   ORDER BY hv2.visit_time DESC
                   LIMIT 1
               ), ''),
               MAX(hv.visit_time)
        FROM history_items hi
        JOIN history_visits hv ON hv.history_item_id = hi.id
        """
        if !terms.isEmpty {
            let clause = "(instr(lower(hi.url), ?) > 0 OR instr(lower(COALESCE(hv.title, '')), ?) > 0)"
            sql += " WHERE " + Array(repeating: clause, count: terms.count).joined(separator: " AND ")
        }
        sql += " GROUP BY hi.id ORDER BY MAX(hv.visit_time) DESC LIMIT ?"

        return try BrowserSQLite.withReadOnlyDatabase(at: database) { db in
            let statement = try BrowserSQLite.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var index: Int32 = 1
            for term in terms {
                let lowered = term.lowercased()
                BrowserSQLite.bindText(statement, index, lowered)
                BrowserSQLite.bindText(statement, index + 1, lowered)
                index += 2
            }
            sqlite3_bind_int64(statement, index, Int64(cap))

            var entries: [BrowserHistoryEntry] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_ROW {
                    let url = BrowserSQLite.text(statement, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { continue }
                    let title = BrowserSQLite.text(statement, 1)
                    let visited = BrowserSQLite.safariDate(secondsSince2001: sqlite3_column_double(statement, 2))
                    entries.append(BrowserHistoryEntry(
                        browser: .safari,
                        title: title,
                        url: url,
                        lastVisited: visited
                    ))
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw BrowserSQLite.classify(
                        code: sqlite3_errcode(db),
                        message: String(cString: sqlite3_errmsg(db))
                    )
                }
            }
            return entries
        }
    }
}
