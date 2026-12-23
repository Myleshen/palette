import Foundation
import PaletteCore
import PalettePluginSDK

public struct BrowserSearchDependencies: Sendable {
    public var home: URL
    public var now: Date
    public var tabReader: any BrowserTabReading

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date(),
        tabReader: (any BrowserTabReading)? = nil
    ) {
        self.home = home
        self.now = now
        self.tabReader = tabReader ?? CompositeTabReader(
            appleScript: AppleScriptTabReader(),
            gecko: GeckoSessionTabReader(home: home)
        )
    }
}

/// Command-capability implementation for browser tabs, history and bookmarks.
/// Every trigger is declared in `Resources/Plugins/browser/plugin.toml` with
/// `capability = "command"`; the host passes the matched word as the search
/// trigger hint.
public enum BrowserCore {
    public static let triggers: [String] = ["tabs", "history", "books", "bmarks"]
    public static let maxResults = 200

    public static let declaration = PluginDeclaration(
        id: "browser",
        name: "Browser",
        version: "3.2.0",
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "tabs", capability: "command", label: "Open Tabs"),
            PluginTriggerDeclaration(trigger: "history", capability: "command", label: "Browser History"),
            PluginTriggerDeclaration(trigger: "books", capability: "command", label: "Browser Bookmarks"),
            PluginTriggerDeclaration(trigger: "bmarks", capability: "command", label: "Browser Bookmarks"),
        ]
    )

    public static func search(
        request: PluginSearchRequest,
        dependencies: BrowserSearchDependencies = BrowserSearchDependencies()
    ) async -> [PluginRow] {
        await search(
            trigger: request.trigger,
            query: request.query,
            limit: request.limit,
            dependencies: dependencies
        )
    }

    public static func search(
        trigger: String?,
        query: String,
        limit: Int = 20,
        dependencies: BrowserSearchDependencies = BrowserSearchDependencies()
    ) async -> [PluginRow] {
        let resolved = resolvedTrigger(trigger: trigger, query: query)
        guard let active = resolved.trigger else { return [] }
        let cap = max(1, min(limit, maxResults))
        switch active {
        case "tabs":
            let result = await dependencies.tabReader.readOpenTabs()
            return tabRows(from: result, query: resolved.query, limit: cap)
        case "history":
            return historyRows(
                home: dependencies.home,
                query: resolved.query,
                limit: cap,
                now: dependencies.now
            )
        case "books", "bmarks":
            return bookmarkRows(
                home: dependencies.home,
                query: resolved.query,
                limit: cap,
                trigger: active
            )
        default:
            return []
        }
    }

    public static func invoke(actionID: String, actionValue: JSONValue? = nil) -> PluginInvokeResult {
        switch actionID {
        case "open-url":
            return PluginInvokeResult(ok: true, message: "Opened")
        case "copy-url":
            return PluginInvokeResult(ok: true, message: "Copied")
        default:
            return PluginInvokeResult(ok: false, message: "Unknown action '\(actionID)'")
        }
    }

    // MARK: - Tabs

    public static func tabRows(
        from result: BrowserTabReadResult,
        query: String,
        limit: Int = 20
    ) -> [PluginRow] {
        let cap = max(1, min(limit, maxResults))
        let terms = BrowserQuery.terms(query)
        var seen = Set<String>()
        var tabs: [BrowserTab] = []
        for tab in result.tabs where BrowserURL.isOpenable(tab.url) {
            let key = "\(tab.browser.rawValue)|\(tab.url)"
            if seen.insert(key).inserted {
                tabs.append(tab)
            }
        }
        let matched = tabs.filter {
            BrowserQuery.matches(
                terms: terms,
                fields: [$0.title, $0.url, $0.browser.displayName]
            )
        }
        var rows: [PluginRow] = Array(matched.prefix(cap)).enumerated().map { index, tab in
            let title = BrowserText.title(tab.title, fallback: tab.url)
            var subtitleParts = [tab.browser.displayName]
            if let window = tab.window?.trimmingCharacters(in: .whitespacesAndNewlines),
               !window.isEmpty {
                subtitleParts.append(window)
            }
            subtitleParts.append(tab.url)
            return makeRow(
                id: "browser:tab:\(tab.browser.rawValue):\(tab.url)",
                title: title,
                subtitle: subtitleParts.joined(separator: " · "),
                icon: "macwindow",
                badge: "TAB",
                score: 1_000 - Double(index),
                trigger: "tabs",
                kind: "tab",
                browser: tab.browser,
                url: tab.url
            )
        }
        let issueRows = dedupeRows(result.failures.map(tabFailureRow))
        if rows.isEmpty && issueRows.isEmpty {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.runningBrowsers.isEmpty {
                rows.append(infoRow(
                    id: "browser:tabs:none",
                    title: "No supported browser is running",
                    subtitle: "Open Safari, Chrome, Chromium, Brave, Edge, Arc, Helium, Firefox, Zen, LibreWolf, Waterfox or Floorp, then retry /tabs.",
                    icon: "macwindow",
                    badge: "TABS"
                ))
            } else {
                let names = result.runningBrowsers.map(\.displayName).joined(separator: ", ")
                if trimmed.isEmpty {
                    rows.append(infoRow(
                        id: "browser:tabs:empty",
                        title: "No open tabs found",
                        subtitle: "No readable tabs in \(names).",
                        icon: "macwindow",
                        badge: "TABS"
                    ))
                } else {
                    rows.append(infoRow(
                        id: "browser:tabs:no-match",
                        title: "No matching open tabs",
                        subtitle: "No open tab in \(names) matches \"\(BrowserText.displayQuery(query))\".",
                        icon: "macwindow",
                        badge: "TABS"
                    ))
                }
            }
        }
        rows.append(contentsOf: issueRows)
        return rows
    }

    private static func tabFailureRow(_ failure: BrowserTabFailure) -> PluginRow {
        let name = failure.browser.displayName
        switch failure.kind {
        case .permissionDenied:
            return errorRow(
                id: "browser:tabs:issue:\(failure.browser.rawValue):permission",
                title: "Allow Palette to control \(name)",
                subtitle: "Automation permission is required to read open tabs. Open System Settings → Privacy & Security → Automation, enable \(name) under Palette, then retry /tabs.",
                badge: "TABS"
            )
        case .timeout:
            return errorRow(
                id: "browser:tabs:issue:\(failure.browser.rawValue):timeout",
                title: "\(name) did not answer",
                subtitle: "Allow Palette to control \(name) in System Settings → Privacy & Security → Automation, then retry /tabs.",
                badge: "TABS"
            )
        case .scriptFailed:
            let detail = failure.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty
                ? "AppleScript failed. Check System Settings → Privacy & Security → Automation."
                : "\(detail) — check System Settings → Privacy & Security → Automation."
            return errorRow(
                id: "browser:tabs:issue:\(failure.browser.rawValue):script",
                title: "Could not read \(name) tabs",
                subtitle: message,
                badge: "TABS"
            )
        case .unreadable:
            let detail = failure.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty
                ? "\(name) session data could not be read."
                : "\(name) session data was skipped: \(detail)"
            return errorRow(
                id: "browser:tabs:issue:\(failure.browser.rawValue):unreadable",
                title: "Could not read \(name) tabs",
                subtitle: message,
                badge: "TABS"
            )
        }
    }

    // MARK: - History

    public static func historyRows(
        home: URL,
        query: String,
        limit: Int = 20,
        now: Date = Date()
    ) -> [PluginRow] {
        let cap = max(1, min(limit, maxResults))
        let terms = BrowserQuery.terms(query)
        let paths = BrowserPaths(home: home)
        let fileManager = FileManager.default
        var entries: [BrowserHistoryEntry] = []
        var issues: [PluginRow] = []
        var filesFound = 0

        for browser in BrowserSource.chromiumFamily {
            for file in paths.chromiumFiles(named: "History", for: browser) {
                filesFound += 1
                do {
                    entries.append(contentsOf: try BrowserHistoryReader.chromiumEntries(
                        from: file,
                        browser: browser,
                        query: query,
                        limit: cap
                    ))
                } catch {
                    issues.append(historyIssueRow(browser: browser, error: error))
                }
            }
        }
        if fileManager.fileExists(atPath: paths.safariHistoryFile.path) {
            filesFound += 1
            do {
                entries.append(contentsOf: try BrowserHistoryReader.safariEntries(
                    from: paths.safariHistoryFile,
                    query: query,
                    limit: cap
                ))
            } catch {
                issues.append(historyIssueRow(browser: .safari, error: error))
            }
        }
        for browser in BrowserSource.geckoFamily {
            for file in paths.geckoDatabaseFiles(for: browser) {
                filesFound += 1
                do {
                    entries.append(contentsOf: try BrowserHistoryReader.geckoEntries(
                        from: file,
                        browser: browser,
                        query: query,
                        limit: cap
                    ))
                } catch {
                    issues.append(historyIssueRow(browser: browser, error: error))
                }
            }
        }

        entries = entries.filter { BrowserURL.isOpenable($0.url) }
        entries = dedupeHistory(entries)
        entries = entries.filter {
            BrowserQuery.matches(terms: terms, fields: [$0.title, $0.url])
        }
        entries.sort(by: historySort)

        var rows: [PluginRow] = Array(entries.prefix(cap)).enumerated().map { index, entry in
            let title = BrowserText.title(entry.title, fallback: entry.url)
            var parts = [entry.browser.displayName, entry.url]
            if let visited = entry.lastVisited {
                parts.append(BrowserText.relativeTime(from: now, to: visited))
            }
            return makeRow(
                id: "browser:history:\(entry.browser.rawValue):\(entry.url)",
                title: title,
                subtitle: parts.joined(separator: " · "),
                icon: "clock",
                badge: "HISTORY",
                score: 1_000 - Double(index),
                trigger: "history",
                kind: "history",
                browser: entry.browser,
                url: entry.url
            )
        }
        let issueRows = dedupeRows(issues)
        if rows.isEmpty && issueRows.isEmpty {
            if filesFound == 0 {
                rows.append(infoRow(
                    id: "browser:history:none",
                    title: "No browser history found",
                    subtitle: "Looked in Chrome, Chromium, Brave, Edge, Arc, Helium, Safari, Firefox, Zen, LibreWolf, Waterfox and Floorp profiles.",
                    icon: "clock",
                    badge: "HISTORY"
                ))
            } else {
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                rows.append(infoRow(
                    id: "browser:history:empty",
                    title: trimmed.isEmpty ? "No browser history entries found" : "No matching browser history",
                    subtitle: trimmed.isEmpty
                        ? "The browser history databases have no openable entries."
                        : "No browser history matches \"\(BrowserText.displayQuery(query))\".",
                    icon: "clock",
                    badge: "HISTORY"
                ))
            }
        }
        rows.append(contentsOf: issueRows)
        return rows
    }

    private static func dedupeHistory(_ entries: [BrowserHistoryEntry]) -> [BrowserHistoryEntry] {
        var byKey: [String: BrowserHistoryEntry] = [:]
        for entry in entries {
            let key = "\(entry.browser.rawValue)|\(entry.url)"
            if let existing = byKey[key] {
                let old = existing.lastVisited ?? .distantPast
                let new = entry.lastVisited ?? .distantPast
                if new > old { byKey[key] = entry }
            } else {
                byKey[key] = entry
            }
        }
        return Array(byKey.values)
    }

    private static func historySort(_ lhs: BrowserHistoryEntry, _ rhs: BrowserHistoryEntry) -> Bool {
        let ldate = lhs.lastVisited ?? .distantPast
        let rdate = rhs.lastVisited ?? .distantPast
        if ldate != rdate { return ldate > rdate }
        if lhs.browser.order != rhs.browser.order { return lhs.browser.order < rhs.browser.order }
        return lhs.url < rhs.url
    }

    private static func historyIssueRow(browser: BrowserSource, error: Error) -> PluginRow {
        let readError = error as? BrowserReadError
        let name = browser.displayName
        let message = (readError?.errorDescription ?? error.localizedDescription)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if readError?.isPermissionProblem == true, browser == .safari || browser.isGecko {
            return errorRow(
                id: "browser:history:issue:\(browser.rawValue):privacy",
                title: "\(name) history needs Full Disk Access",
                subtitle: "Open System Settings → Privacy & Security → Full Disk Access, enable Palette, then retry /history. (\(message))",
                badge: "HISTORY"
            )
        }
        if readError?.isBusy == true {
            return errorRow(
                id: "browser:history:issue:\(browser.rawValue):busy",
                title: "\(name) history is busy",
                subtitle: "The history database stayed locked even after a temporary copy. Retry /history in a moment or close \(name). (\(message))",
                badge: "HISTORY"
            )
        }
        return errorRow(
            id: "browser:history:issue:\(browser.rawValue):unreadable",
            title: "Could not read \(name) history",
            subtitle: "\(name) history was skipped: \(message)",
            badge: "HISTORY"
        )
    }

    // MARK: - Bookmarks

    public static func bookmarkRows(
        home: URL,
        query: String,
        limit: Int = 20,
        trigger: String = "books"
    ) -> [PluginRow] {
        let cap = max(1, min(limit, maxResults))
        let terms = BrowserQuery.terms(query)
        let paths = BrowserPaths(home: home)
        let fileManager = FileManager.default
        var bookmarks: [BrowserBookmark] = []
        var issues: [PluginRow] = []
        var filesFound = 0

        for browser in BrowserSource.chromiumFamily {
            for file in paths.chromiumFiles(named: "Bookmarks", for: browser) {
                filesFound += 1
                do {
                    let data = try Data(contentsOf: file)
                    bookmarks.append(contentsOf: try BrowserBookmarksReader.chromiumBookmarks(
                        from: data,
                        browser: browser
                    ))
                } catch {
                    issues.append(bookmarkIssueRow(browser: browser, error: error, isSafariRead: false))
                }
            }
        }
        if fileManager.fileExists(atPath: paths.safariBookmarksFile.path) {
            filesFound += 1
            let data: Data
            var readFailed = false
            do {
                data = try Data(contentsOf: paths.safariBookmarksFile)
            } catch {
                readFailed = true
                issues.append(bookmarkIssueRow(browser: .safari, error: error, isSafariRead: true))
                data = Data()
            }
            if !readFailed {
                do {
                    bookmarks.append(contentsOf: try BrowserBookmarksReader.safariBookmarks(from: data))
                } catch {
                    issues.append(bookmarkIssueRow(browser: .safari, error: error, isSafariRead: false))
                }
            }
        }
        for browser in BrowserSource.geckoFamily {
            for file in paths.geckoDatabaseFiles(for: browser) {
                filesFound += 1
                do {
                    bookmarks.append(contentsOf: try BrowserBookmarksReader.geckoBookmarks(
                        from: file,
                        browser: browser
                    ))
                } catch {
                    issues.append(bookmarkIssueRow(browser: browser, error: error, isSafariRead: false))
                }
            }
        }

        bookmarks = bookmarks.filter { BrowserURL.isOpenable($0.url) }
        var seen = Set<String>()
        var unique: [BrowserBookmark] = []
        for bookmark in bookmarks {
            let key = "\(bookmark.browser.rawValue)|\(bookmark.url)"
            if seen.insert(key).inserted {
                unique.append(bookmark)
            }
        }
        let matched = unique.filter {
            BrowserQuery.matches(
                terms: terms,
                fields: [$0.title, $0.url, $0.folderPath, $0.browser.displayName]
            )
        }

        var rows: [PluginRow] = Array(matched.prefix(cap)).enumerated().map { index, bookmark in
            let title = BrowserText.title(bookmark.title, fallback: bookmark.url)
            var parts = [bookmark.browser.displayName]
            if !bookmark.folderPath.isEmpty {
                parts.append(bookmark.folderPath)
            }
            parts.append(bookmark.url)
            return makeRow(
                id: "browser:bookmark:\(bookmark.browser.rawValue):\(bookmark.folderPath):\(bookmark.url)",
                title: title,
                subtitle: parts.joined(separator: " · "),
                icon: "bookmark",
                badge: "BOOKMARK",
                score: 1_000 - Double(index),
                trigger: trigger,
                kind: "bookmark",
                browser: bookmark.browser,
                url: bookmark.url,
                folder: bookmark.folderPath.isEmpty ? nil : bookmark.folderPath
            )
        }
        let issueRows = dedupeRows(issues)
        if rows.isEmpty && issueRows.isEmpty {
            if filesFound == 0 {
                rows.append(infoRow(
                    id: "browser:bookmarks:none",
                    title: "No browser bookmarks found",
                    subtitle: "Looked in Chrome, Chromium, Brave, Edge, Arc, Helium, Safari, Firefox, Zen, LibreWolf, Waterfox and Floorp profiles.",
                    icon: "bookmark",
                    badge: "BOOKMARK"
                ))
            } else {
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                rows.append(infoRow(
                    id: "browser:bookmarks:empty",
                    title: trimmed.isEmpty ? "No browser bookmarks to show" : "No matching browser bookmarks",
                    subtitle: trimmed.isEmpty
                        ? "The browser bookmark files have no openable entries."
                        : "No browser bookmark matches \"\(BrowserText.displayQuery(query))\".",
                    icon: "bookmark",
                    badge: "BOOKMARK"
                ))
            }
        }
        rows.append(contentsOf: issueRows)
        return rows
    }

    private static func bookmarkIssueRow(
        browser: BrowserSource,
        error: Error,
        isSafariRead: Bool
    ) -> PluginRow {
        let name = browser.displayName
        let message = (error as? BrowserReadError)?.errorDescription
            ?? error.localizedDescription
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if browser == .safari, isSafariRead {
            return errorRow(
                id: "browser:bookmarks:issue:safari:privacy",
                title: "Safari bookmarks need Full Disk Access",
                subtitle: "Open System Settings → Privacy & Security → Full Disk Access, enable Palette, then retry /books. (\(trimmed))",
                badge: "BOOKMARK"
            )
        }
        if browser == .safari,
           let readError = error as? BrowserReadError,
           case .malformed = readError {
            return errorRow(
                id: "browser:bookmarks:issue:safari:malformed",
                title: "Could not parse Safari bookmarks",
                subtitle: "Safari Bookmarks.plist could not be read: \(trimmed)",
                badge: "BOOKMARK"
            )
        }
        if browser.isGecko,
           let readError = error as? BrowserReadError,
           readError.isPermissionProblem {
            return errorRow(
                id: "browser:bookmarks:issue:\(browser.rawValue):privacy",
                title: "\(name) bookmarks need Full Disk Access",
                subtitle: "Open System Settings → Privacy & Security → Full Disk Access, enable Palette, then retry /books. (\(trimmed))",
                badge: "BOOKMARK"
            )
        }
        return errorRow(
            id: "browser:bookmarks:issue:\(browser.rawValue):unreadable",
            title: "Could not read \(name) bookmarks",
            subtitle: "\(name) bookmarks were skipped: \(trimmed)",
            badge: "BOOKMARK"
        )
    }

    // MARK: - Rows

    private static func makeRow(
        id: String,
        title: String,
        subtitle: String,
        icon: String,
        badge: String,
        score: Double,
        trigger: String,
        kind: String,
        browser: BrowserSource,
        url: String,
        folder: String? = nil
    ) -> PluginRow {
        var payload: [String: JSONValue] = [
            "trigger": .string(trigger),
            "kind": .string(kind),
            "browser": .string(browser.rawValue),
            "url": .string(url),
        ]
        if let folder { payload["folder"] = .string(folder) }
        return PluginRow(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            badge: badge,
            score: score,
            preview: .text(subtitle),
            payload: .object(payload),
            actions: [
                PluginAction(
                    id: "open-url",
                    title: "Open URL",
                    kind: "open_url",
                    value: .object([
                        "url": .string(url),
                        "browser": .string(browser.displayName),
                    ])
                ),
                PluginAction(
                    id: "copy-url",
                    title: "Copy URL",
                    kind: "copy_text",
                    value: .string(url)
                ),
            ]
        )
    }

    private static func infoRow(
        id: String,
        title: String,
        subtitle: String,
        icon: String,
        badge: String
    ) -> PluginRow {
        PluginRow(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            badge: badge,
            score: 0,
            preview: .text(subtitle)
        )
    }

    private static func errorRow(
        id: String,
        title: String,
        subtitle: String,
        badge: String
    ) -> PluginRow {
        PluginRow(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol("exclamationmark.triangle"),
            badge: badge,
            score: 0,
            preview: .text(subtitle)
        )
    }

    private static func dedupeRows(_ rows: [PluginRow]) -> [PluginRow] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Trigger resolution

    private static func resolvedTrigger(trigger: String?, query: String) -> (trigger: String?, query: String) {
        if let trigger {
            let word = trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if triggers.contains(word) { return (word, query) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(whereSeparator: \.isWhitespace).first else {
            return (nil, query)
        }
        var word = String(first)
        if word.hasPrefix("/") { word.removeFirst() }
        word = word.lowercased()
        guard triggers.contains(word) else { return (nil, query) }
        let remainder = trimmed.dropFirst(first.count)
        return (word, String(remainder).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
