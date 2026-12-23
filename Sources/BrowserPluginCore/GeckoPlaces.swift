import Foundation
import SQLite3

extension BrowserHistoryReader {
    /// Recent history from a Gecko `places.sqlite` database, newest first.
    /// Timestamps are microseconds since the Unix epoch. Search terms are
    /// applied in SQLite and results are bounded by `limit`.
    public static func geckoEntries(
        from database: URL,
        browser: BrowserSource,
        query: String = "",
        limit: Int = 50
    ) throws -> [BrowserHistoryEntry] {
        let terms = BrowserQuery.terms(query)
        let cap = max(1, min(limit, 200))
        var sql = """
        SELECT url,
               COALESCE(title, ''),
               last_visit_date
        FROM moz_places
        WHERE url IS NOT NULL AND url != ''
        """
        if !terms.isEmpty {
            let clause = "(instr(lower(url), ?) > 0 OR instr(lower(COALESCE(title, '')), ?) > 0)"
            sql += " AND " + Array(repeating: clause, count: terms.count).joined(separator: " AND ")
        }
        sql += " ORDER BY COALESCE(last_visit_date, 0) DESC, id DESC LIMIT ?"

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
                    let url = BrowserSQLite.text(statement, 0)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { continue }
                    let title = BrowserSQLite.text(statement, 1)
                    let visited: Date?
                    if sqlite3_column_type(statement, 2) == SQLITE_NULL {
                        visited = nil
                    } else {
                        visited = BrowserSQLite.geckoDate(
                            microseconds: sqlite3_column_int64(statement, 2)
                        )
                    }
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
}

extension BrowserBookmarksReader {
    private static let geckoMaxNodes = 50_000

    /// Bookmarks from a Gecko `places.sqlite` database. Only bookmark rows
    /// (`type = 1`) joined to `moz_places` are returned; parent folder titles
    /// are reconstructed recursively and joined with ` / `.
    public static func geckoBookmarks(
        from database: URL,
        browser: BrowserSource,
        limit: Int = 50_000
    ) throws -> [BrowserBookmark] {
        let cap = max(1, min(limit, geckoMaxNodes))
        let sql = """
        WITH RECURSIVE folder_paths(id, path, depth) AS (
            SELECT id,
                   CASE WHEN COALESCE(title, '') = '' THEN '' ELSE title END,
                   0
            FROM moz_bookmarks
            WHERE type = 2
              AND (parent IS NULL OR parent = 0
                   OR parent NOT IN (SELECT id FROM moz_bookmarks))
            UNION ALL
            SELECT child.id,
                   CASE
                       WHEN folder_paths.path = '' THEN COALESCE(child.title, '')
                       WHEN COALESCE(child.title, '') = '' THEN folder_paths.path
                       ELSE folder_paths.path || ' / ' || child.title
                   END,
                   folder_paths.depth + 1
            FROM moz_bookmarks child
            JOIN folder_paths ON child.parent = folder_paths.id
            WHERE child.type = 2 AND folder_paths.depth < 32
        )
        SELECT p.url,
               CASE WHEN COALESCE(b.title, '') = '' THEN COALESCE(p.title, '') ELSE b.title END,
               COALESCE(folder_paths.path, '')
        FROM moz_bookmarks b
        JOIN moz_places p ON p.id = b.fk
        LEFT JOIN folder_paths ON folder_paths.id = b.parent
        WHERE b.type = 1 AND p.url IS NOT NULL AND p.url != ''
        ORDER BY b.parent, b.position, b.id
        LIMIT ?
        """

        return try BrowserSQLite.withReadOnlyDatabase(at: database) { db in
            let statement = try BrowserSQLite.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(cap))

            var bookmarks: [BrowserBookmark] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_ROW {
                    let url = BrowserSQLite.text(statement, 0)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { continue }
                    let title = BrowserSQLite.text(statement, 1)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let folderPath = BrowserSQLite.text(statement, 2)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    bookmarks.append(BrowserBookmark(
                        browser: browser,
                        title: title,
                        url: url,
                        folderPath: folderPath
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
            return bookmarks
        }
    }
}
