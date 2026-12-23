import XCTest
import Foundation
import SQLite3
import PaletteCore
import PalettePlatform
import PalettePluginSDK
import PaletteRuntime
import BrowserPluginCore

// MARK: - Helpers

private final class BrowserHostBridge: HostBridge, @unchecked Sendable {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

private struct FakeTabReader: BrowserTabReading {
    let result: BrowserTabReadResult
    func readOpenTabs() async -> BrowserTabReadResult { result }
}

private struct FakeAppleScriptRunner: AppleScriptRunning {
    let handler: @Sendable (String, TimeInterval) async -> AppleScriptOutcome
    func run(source: String, timeout: TimeInterval) async -> AppleScriptOutcome {
        await handler(source, timeout)
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class BrowserPluginTests: XCTestCase {
    private let fm = FileManager.default

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeRoot() throws -> URL {
        let root = fm.temporaryDirectory
            .appendingPathComponent("palette-browser-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [fm] in try? fm.removeItem(at: root) }
        return root
    }

    private func python3Available() -> Bool {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            if fm.isExecutableFile(atPath: String(directory) + "/python3") { return true }
        }
        return fm.isExecutableFile(atPath: "/usr/bin/python3")
    }

    private func requirePython3() throws {
        if !python3Available() {
            throw XCTSkip("python3 is not available on this machine")
        }
    }

    private func writeFile(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func executeSQL(at url: URL, statements: [String]) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            throw NSError(domain: "BrowserPluginTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Could not create fixture sqlite database at \(url.lastPathComponent)",
            ])
        }
        defer { sqlite3_close_v2(db) }
        for statement in statements {
            var errorPointer: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(db, statement, nil, nil, &errorPointer)
            if result != SQLITE_OK {
                let message = errorPointer.map { String(cString: $0) } ?? "sqlite error \(result)"
                if let errorPointer { sqlite3_free(errorPointer) }
                throw NSError(domain: "BrowserPluginTests", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Fixture SQL failed: \(message)",
                ])
            }
        }
    }

    private func chromeMicros(_ unixSeconds: Double) -> Int64 {
        Int64((unixSeconds + 11_644_473_600) * 1_000_000)
    }

    private func safariSeconds(_ unixSeconds: Double) -> Double {
        unixSeconds - 978_307_200
    }

    private func makeChromeHistoryFixture(in home: URL) throws -> URL {
        let url = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default/History")
        try executeSQL(at: url, statements: [
            "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER);",
            """
            INSERT INTO urls (url, title, visit_count, last_visit_time) VALUES
              ('https://swift.org', 'Swift.org', 3, \(chromeMicros(1_700_000_000))),
              ('https://github.com/myleshen/palette', 'Palette — GitHub', 5, \(chromeMicros(1_700_000_300))),
              ('https://example.com/news', 'Example News', 1, \(chromeMicros(1_700_000_600)));
            """,
        ])
        return url
    }

    private func makeSafariHistoryFixture(in home: URL) throws -> URL {
        let url = home.appendingPathComponent("Library/Safari/History.db")
        try executeSQL(at: url, statements: [
            "CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);",
            "CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item_id INTEGER, visit_time REAL, title TEXT);",
            """
            INSERT INTO history_items (id, url, visit_count) VALUES
              (1, 'https://apple.com', 2),
              (2, 'https://swift.org', 4),
              (3, 'https://example.com/archive', 1);
            """,
            """
            INSERT INTO history_visits (id, history_item_id, visit_time, title) VALUES
              (1, 1, \(safariSeconds(1_700_000_000)), 'Apple old'),
              (2, 1, \(safariSeconds(1_700_000_500)), 'Apple'),
              (3, 2, \(safariSeconds(1_700_000_200)), 'Swift'),
              (4, 3, \(safariSeconds(1_700_000_100)), 'Example Archive');
            """,
        ])
        return url
    }

    private func chromeBookmarksJSON() -> String {
        """
        {
          "roots": {
            "bookmark_bar": {
              "type": "folder",
              "name": "Bookmarks bar",
              "children": [
                {"type": "url", "name": "GitHub", "url": "https://github.com"},
                {
                  "type": "folder",
                  "name": "Dev",
                  "children": [
                    {"type": "url", "name": "Swift Docs", "url": "https://swift.org/documentation"}
                  ]
                }
              ]
            },
            "other": {
              "type": "folder",
              "name": "Other bookmarks",
              "children": [
                {"type": "url", "name": "Bookmarklet", "url": "javascript:alert(1)"}
              ]
            }
          }
        }
        """
    }

    private func safariBookmarksData() throws -> Data {
        let plist: [String: Any] = [
            "Title": "Bookmarks",
            "WebBookmarkType": "WebBookmarkTypeList",
            "Children": [
                [
                    "Title": "Favorites",
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://apple.com",
                            "URIDictionary": ["title": "Apple"],
                        ],
                        [
                            "Title": "Reading",
                            "WebBookmarkType": "WebBookmarkTypeList",
                            "Children": [
                                [
                                    "WebBookmarkType": "WebBookmarkTypeLeaf",
                                    "URLString": "https://swift.org",
                                    "URIDictionary": ["title": "Swift"],
                                ],
                            ],
                        ],
                    ],
                ],
                [
                    "WebBookmarkType": "WebBookmarkTypeProxy",
                    "Title": "Bonjour",
                ],
            ],
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    // MARK: - Manifest

    func testManifestValidatesAndDeclarationMatchesTriggers() throws {
        let root = try makeRoot()
        let directory = root.appendingPathComponent("browser", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = repoRoot().appendingPathComponent("Resources/Plugins/browser/plugin.toml")
        try fm.copyItem(at: source, to: directory.appendingPathComponent("plugin.toml"))
        let stub = directory.appendingPathComponent("browser-plugin")
        try writeFile("#!/bin/sh\nexit 0\n", to: stub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let loaded = PluginManifestLoader.load(fromDirectory: directory)
        XCTAssertTrue(loaded.isValid, "\(loaded.diagnostics.map(\.rendered))")
        XCTAssertFalse(loaded.diagnostics.contains { $0.level == .warning }, "\(loaded.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(loaded.manifest)
        XCTAssertEqual(manifest.id, "browser")
        XCTAssertEqual(manifest.name, "Browser")
        XCTAssertEqual(manifest.version, "3.2.0")
        XCTAssertEqual(manifest.capabilities, ["command"])
        XCTAssertTrue(manifest.permissions.isEmpty)
        XCTAssertEqual(manifest.triggers.map(\.trigger), BrowserCore.triggers)
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["tabs", "history", "books", "bmarks"])
        XCTAssertTrue(manifest.triggers.allSatisfy { $0.capability == "command" })
        XCTAssertTrue(manifest.triggers.allSatisfy { ($0.label?.isEmpty == false) && ($0.shortName?.isEmpty == false) && ($0.icon?.isEmpty == false) })
        XCTAssertEqual(manifest.capability(forTrigger: "tabs"), "command")
        XCTAssertEqual(manifest.capability(forTrigger: "history"), "command")
        XCTAssertEqual(manifest.capability(forTrigger: "books"), "command")
        XCTAssertEqual(manifest.capability(forTrigger: "bmarks"), "command")
        XCTAssertEqual(BrowserCore.declaration.id, manifest.id)
        XCTAssertEqual(BrowserCore.declaration.capabilities, ["command"])
        XCTAssertEqual(BrowserCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))
    }

    func testTriggersDoNotCollideWithBundledPlugins() throws {
        let pluginsDirectory = repoRoot().appendingPathComponent("Resources/Plugins")
        let directories = try fm.contentsOfDirectory(at: pluginsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath && $0.lastPathComponent != "browser" }
        var existing = Set<String>()
        for directory in directories {
            let manifestURL = directory.appendingPathComponent("plugin.toml")
            guard let text = try? String(contentsOf: manifestURL, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("trigger = \""), trimmed.hasSuffix("\"") else { continue }
                let value = trimmed.dropFirst("trigger = \"".count).dropLast()
                existing.insert(String(value))
            }
        }
        XCTAssertFalse(existing.isEmpty)
        for trigger in BrowserCore.triggers {
            XCTAssertFalse(existing.contains(trigger), "trigger '\(trigger)' collides with a bundled plugin")
        }
        // /bookmark is the kernel user-bookmark trigger; the browser plugin
        // uses /books and /bmarks so the two never compete.
        XCTAssertFalse(BrowserCore.triggers.contains("bookmark"))
    }

    // MARK: - Chromium history

    func testChromiumHistoryReadsNewestFirstFilteredAndBounded() throws {
        let root = try makeRoot()
        let historyURL = try makeChromeHistoryFixture(in: root)
        let originalData = try Data(contentsOf: historyURL)

        let all = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "",
            limit: 10
        )
        XCTAssertEqual(all.map(\.url), [
            "https://example.com/news",
            "https://github.com/myleshen/palette",
            "https://swift.org",
        ])
        XCTAssertEqual(all.map(\.title), ["Example News", "Palette — GitHub", "Swift.org"])
        XCTAssertEqual(all[2].lastVisited, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(all[0].browser, .chrome)

        let limited = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "",
            limit: 1
        )
        XCTAssertEqual(limited.map(\.url), ["https://example.com/news"])

        let filtered = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "palette",
            limit: 10
        )
        XCTAssertEqual(filtered.map(\.url), ["https://github.com/myleshen/palette"])

        let caseInsensitive = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "SWIFT",
            limit: 10
        )
        XCTAssertEqual(caseInsensitive.map(\.url), ["https://swift.org"])

        let multiTerm = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "example news",
            limit: 10
        )
        XCTAssertEqual(multiTerm.map(\.url), ["https://example.com/news"])

        let missing = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "no-such-entry",
            limit: 10
        )
        XCTAssertTrue(missing.isEmpty)
        XCTAssertEqual(try Data(contentsOf: historyURL), originalData, "reading history must not modify the database")
    }

    func testChromiumHistoryFallsBackToTemporaryCopyWhenLocked() throws {
        let root = try makeRoot()
        let historyURL = try makeChromeHistoryFixture(in: root)

        var lockHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(historyURL.path, &lockHandle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let db = try XCTUnwrap(lockHandle)
        defer {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            sqlite3_close_v2(db)
        }
        XCTAssertEqual(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)

        let entries = try BrowserHistoryReader.chromiumEntries(
            from: historyURL,
            browser: .chrome,
            query: "",
            limit: 10
        )
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.first?.url, "https://example.com/news")
    }

    func testChromiumHistoryRowsHaveOpenAndCopyActions() throws {
        let root = try makeRoot()
        _ = try makeChromeHistoryFixture(in: root)
        let now = Date(timeIntervalSince1970: 1_700_000_600)

        let rows = BrowserCore.historyRows(home: root, query: "", limit: 2, now: now)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.title), ["Example News", "Palette — GitHub"])
        let first = rows[0]
        XCTAssertEqual(first.id, "browser:history:chrome:https://example.com/news")
        XCTAssertEqual(first.badge, "HISTORY")
        XCTAssertTrue(first.subtitle?.contains("Google Chrome") == true)
        XCTAssertTrue(first.subtitle?.contains("https://example.com/news") == true)
        XCTAssertEqual(first.actions.map(\.id), ["open-url", "copy-url"])
        XCTAssertEqual(first.actions.map(\.kind), ["open_url", "copy_text"])
        XCTAssertEqual(first.actions[0].value?.objectValue?["url"]?.stringValue, "https://example.com/news")
        XCTAssertEqual(first.actions[0].value?.objectValue?["browser"]?.stringValue, "Google Chrome")
        XCTAssertEqual(first.actions[1].value?.stringValue, "https://example.com/news")
        XCTAssertEqual(first.payload?.objectValue?["kind"]?.stringValue, "history")
        XCTAssertEqual(first.payload?.objectValue?["browser"]?.stringValue, "chrome")

        let filtered = BrowserCore.historyRows(home: root, query: "swift", limit: 10, now: now)
        XCTAssertEqual(filtered.map(\.title), ["Swift.org"])
        XCTAssertTrue(filtered[0].subtitle?.contains("10m ago") == true)

        let noMatch = BrowserCore.historyRows(home: root, query: "zzzz", limit: 10, now: now)
        XCTAssertEqual(noMatch.map(\.id), ["browser:history:empty"])
        XCTAssertEqual(noMatch.first?.title, "No matching browser history")
        XCTAssertTrue(noMatch.first?.subtitle?.contains("zzzz") == true)
    }

    func testMissingProfilesReturnVisibleInfoRow() throws {
        let root = try makeRoot()
        let historyRows = BrowserCore.historyRows(home: root, query: "", limit: 10)
        XCTAssertEqual(historyRows.map(\.id), ["browser:history:none"])
        XCTAssertEqual(historyRows.first?.title, "No browser history found")
        XCTAssertTrue(historyRows.first?.actions.isEmpty == true)

        let bookmarkRows = BrowserCore.bookmarkRows(home: root, query: "", limit: 10)
        XCTAssertEqual(bookmarkRows.map(\.id), ["browser:bookmarks:none"])
        XCTAssertEqual(bookmarkRows.first?.title, "No browser bookmarks found")
    }

    func testMultipleChromiumProfilesDedupeKeepNewest() throws {
        let root = try makeRoot()
        _ = try makeChromeHistoryFixture(in: root)
        let second = root.appendingPathComponent("Library/Application Support/Google/Chrome/Profile 1/History")
        try executeSQL(at: second, statements: [
            "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER);",
            """
            INSERT INTO urls (url, title, visit_count, last_visit_time) VALUES
              ('https://swift.org', 'Swift newer', 1, \(chromeMicros(1_700_000_900))),
              ('https://example.org/unique', 'Unique', 1, \(chromeMicros(1_700_000_050)));
            """,
        ])

        let rows = BrowserCore.historyRows(home: root, query: "", limit: 10, now: Date(timeIntervalSince1970: 1_700_001_000))
        let swiftRows = rows.filter { $0.actions.first?.value?.objectValue?["url"]?.stringValue == "https://swift.org" }
        XCTAssertEqual(swiftRows.count, 1, "same browser + URL appears once across profiles")
        XCTAssertEqual(swiftRows.first?.title, "Swift newer")
        XCTAssertEqual(rows.map(\.title), ["Swift newer", "Example News", "Palette — GitHub", "Unique"])
    }

    // MARK: - Safari history

    func testSafariHistoryReadsLatestTitleAndConvertsTimestamp() throws {
        let root = try makeRoot()
        let historyURL = try makeSafariHistoryFixture(in: root)
        let originalData = try Data(contentsOf: historyURL)

        let entries = try BrowserHistoryReader.safariEntries(
            from: historyURL,
            query: "",
            limit: 10
        )
        XCTAssertEqual(entries.map(\.url), [
            "https://apple.com",
            "https://swift.org",
            "https://example.com/archive",
        ])
        XCTAssertEqual(entries.map(\.title), ["Apple", "Swift", "Example Archive"])
        XCTAssertEqual(entries[0].browser, .safari)
        XCTAssertEqual(entries[0].lastVisited, Date(timeIntervalSince1970: 1_700_000_500))

        let filtered = try BrowserHistoryReader.safariEntries(
            from: historyURL,
            query: "swift",
            limit: 10
        )
        XCTAssertEqual(filtered.map(\.url), ["https://swift.org"])
        XCTAssertEqual(try Data(contentsOf: historyURL), originalData)

        let rows = BrowserCore.historyRows(
            home: root,
            query: "",
            limit: 2,
            now: Date(timeIntervalSince1970: 1_700_000_600)
        )
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].title, "Apple")
        XCTAssertTrue(rows[0].subtitle?.contains("Safari") == true)
        XCTAssertTrue(rows[0].subtitle?.contains("https://apple.com") == true)
        XCTAssertEqual(rows[0].actions.map(\.kind), ["open_url", "copy_text"])
    }

    // MARK: - Chromium bookmarks

    func testChromiumBookmarksParseFoldersAndPreservePath() throws {
        let root = try makeRoot()
        let data = Data(chromeBookmarksJSON().utf8)
        let bookmarks = try BrowserBookmarksReader.chromiumBookmarks(from: data, browser: .chrome)
        XCTAssertEqual(bookmarks.map(\.title), ["GitHub", "Swift Docs", "Bookmarklet"])
        XCTAssertEqual(bookmarks.map(\.url), [
            "https://github.com",
            "https://swift.org/documentation",
            "javascript:alert(1)",
        ])
        XCTAssertEqual(bookmarks.map(\.folderPath), [
            "Bookmarks bar",
            "Bookmarks bar / Dev",
            "Other bookmarks",
        ])
        XCTAssertTrue(bookmarks.allSatisfy { $0.browser == .chrome })

        let bookmarkURL = root.appendingPathComponent("Library/Application Support/Google/Chrome/Default/Bookmarks")
        try writeFile(chromeBookmarksJSON(), to: bookmarkURL)

        let rows = BrowserCore.bookmarkRows(home: root, query: "swift", limit: 10)
        XCTAssertEqual(rows.count, 1)
        let row = rows[0]
        XCTAssertEqual(row.title, "Swift Docs")
        XCTAssertEqual(row.badge, "BOOKMARK")
        XCTAssertTrue(row.subtitle?.contains("Google Chrome") == true)
        XCTAssertTrue(row.subtitle?.contains("Bookmarks bar / Dev") == true)
        XCTAssertTrue(row.subtitle?.contains("https://swift.org/documentation") == true)
        XCTAssertEqual(row.actions.map(\.kind), ["open_url", "copy_text"])
        XCTAssertEqual(row.actions[0].value?.objectValue?["browser"]?.stringValue, "Google Chrome")
        XCTAssertEqual(row.payload?.objectValue?["folder"]?.stringValue, "Bookmarks bar / Dev")
        XCTAssertEqual(row.payload?.objectValue?["trigger"]?.stringValue, "books")

        let all = BrowserCore.bookmarkRows(home: root, query: "", limit: 10, trigger: "bmarks")
        XCTAssertEqual(all.map(\.title), ["GitHub", "Swift Docs"], "javascript: bookmarks are not openable rows")
        XCTAssertTrue(all.allSatisfy { $0.payload?.objectValue?["trigger"]?.stringValue == "bmarks" })
        XCTAssertFalse(all.contains { $0.title == "Bookmarklet" })

        let noMatch = BrowserCore.bookmarkRows(home: root, query: "bookmarklet", limit: 10)
        XCTAssertEqual(noMatch.map(\.id), ["browser:bookmarks:empty"])
    }

    func testMalformedChromiumBookmarksProduceVisibleErrorRow() throws {
        let root = try makeRoot()
        let chromeURL = root.appendingPathComponent("Library/Application Support/Google/Chrome/Default/Bookmarks")
        try writeFile(chromeBookmarksJSON(), to: chromeURL)
        let braveURL = root.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser/Default/Bookmarks")
        try writeFile("{not valid json", to: braveURL)

        let rows = BrowserCore.bookmarkRows(home: root, query: "github", limit: 10)
        XCTAssertEqual(rows.map(\.title), ["GitHub", "Could not read Brave Browser bookmarks"])
        XCTAssertEqual(rows[1].id, "browser:bookmarks:issue:brave:unreadable")
        XCTAssertEqual(rows[1].icon, .symbol("exclamationmark.triangle"))
        XCTAssertTrue(rows[1].subtitle?.contains("Brave Browser") == true)
        XCTAssertTrue(rows[1].actions.isEmpty)
    }

    // MARK: - Safari bookmarks

    func testSafariBookmarksPlistParsesFoldersAndReportsMalformedFile() throws {
        let root = try makeRoot()
        let data = try safariBookmarksData()
        let bookmarks = try BrowserBookmarksReader.safariBookmarks(from: data)
        XCTAssertEqual(bookmarks.map(\.title), ["Apple", "Swift"])
        XCTAssertEqual(bookmarks.map(\.url), ["https://apple.com", "https://swift.org"])
        XCTAssertEqual(bookmarks.map(\.folderPath), ["Favorites", "Favorites / Reading"])
        XCTAssertTrue(bookmarks.allSatisfy { $0.browser == .safari })

        let plistURL = root.appendingPathComponent("Library/Safari/Bookmarks.plist")
        try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL)

        let rows = BrowserCore.bookmarkRows(home: root, query: "reading", limit: 10)
        XCTAssertEqual(rows.map(\.title), ["Swift"])
        XCTAssertTrue(rows[0].subtitle?.contains("Safari") == true)
        XCTAssertTrue(rows[0].subtitle?.contains("Favorites / Reading") == true)
        XCTAssertEqual(rows[0].id, "browser:bookmark:safari:Favorites / Reading:https://swift.org")

        let badRoot = try makeRoot()
        let badPlistURL = badRoot.appendingPathComponent("Library/Safari/Bookmarks.plist")
        try writeFile("this is not a property list", to: badPlistURL)
        let badRows = BrowserCore.bookmarkRows(home: badRoot, query: "", limit: 10)
        XCTAssertEqual(badRows.map(\.title), ["Could not parse Safari bookmarks"])
        XCTAssertEqual(badRows.first?.id, "browser:bookmarks:issue:safari:malformed")
        XCTAssertTrue(badRows.first?.subtitle?.contains("Full Disk Access") == false)
        XCTAssertFalse(badRows.first?.subtitle?.isEmpty ?? true)
    }

    // MARK: - Tabs

    func testAppleScriptParsingAndScripts() {
        let output = "GitHub\u{1F}https://github.com\u{1E}missing value\u{1F}https://example.com\u{1E}broken\u{1E}Empty URL\u{1F}\u{1E}"
        let tabs = AppleScriptTabReader.parse(output: output, browser: .brave)
        XCTAssertEqual(tabs.map(\.title), ["GitHub", ""])
        XCTAssertEqual(tabs.map(\.url), ["https://github.com", "https://example.com"])
        XCTAssertTrue(tabs.allSatisfy { $0.browser == .brave })

        let safariScript = AppleScriptTabReader.script(for: .safari)
        XCTAssertTrue(safariScript.contains("if application \"Safari\" is not running then return \"\""))
        XCTAssertTrue(safariScript.contains("name of t"))
        XCTAssertTrue(safariScript.contains("URL of t"))
        let chromeScript = AppleScriptTabReader.script(for: .chrome)
        XCTAssertTrue(chromeScript.contains("if application \"Google Chrome\" is not running then return \"\""))
        XCTAssertTrue(chromeScript.contains("title of t"))
        XCTAssertTrue(chromeScript.contains("ASCII character 31"))
    }

    func testTabRowsFilterDedupeAndActions() {
        let result = BrowserTabReadResult(
            runningBrowsers: [.safari, .chrome, .brave],
            tabs: [
                BrowserTab(browser: .chrome, title: "GitHub — Palette", url: "https://github.com/myleshen/palette"),
                BrowserTab(browser: .brave, title: "Swift", url: "https://swift.org"),
                BrowserTab(browser: .chrome, title: "Duplicate", url: "https://github.com/myleshen/palette"),
                BrowserTab(browser: .safari, title: "Settings", url: "safari://settings"),
                BrowserTab(browser: .safari, title: "JS", url: "javascript:alert(1)"),
            ]
        )
        let rows = BrowserCore.tabRows(from: result, query: "", limit: 10)
        XCTAssertEqual(rows.map(\.title), ["GitHub — Palette", "Swift"])
        XCTAssertEqual(rows.map(\.id), [
            "browser:tab:chrome:https://github.com/myleshen/palette",
            "browser:tab:brave:https://swift.org",
        ])
        let first = rows[0]
        XCTAssertEqual(first.badge, "TAB")
        XCTAssertEqual(first.subtitle, "Google Chrome · https://github.com/myleshen/palette")
        XCTAssertEqual(first.actions.map(\.kind), ["open_url", "copy_text"])
        XCTAssertEqual(first.actions[0].value?.objectValue?["browser"]?.stringValue, "Google Chrome")
        XCTAssertEqual(first.actions[1].value?.stringValue, "https://github.com/myleshen/palette")
        XCTAssertEqual(first.payload?.objectValue?["kind"]?.stringValue, "tab")

        let filtered = BrowserCore.tabRows(from: result, query: "swift", limit: 10)
        XCTAssertEqual(filtered.map(\.title), ["Swift"])
        XCTAssertEqual(BrowserCore.tabRows(from: result, query: "brave", limit: 10).map(\.title), ["Swift"])
        XCTAssertEqual(BrowserCore.tabRows(from: result, query: "", limit: 1).map(\.title), ["GitHub — Palette"])

        let noMatch = BrowserCore.tabRows(from: result, query: "zzz", limit: 10)
        XCTAssertEqual(noMatch.map(\.id), ["browser:tabs:no-match"])
        XCTAssertTrue(noMatch.first?.subtitle?.contains("zzz") == true)

        let noBrowsers = BrowserCore.tabRows(from: BrowserTabReadResult(), query: "", limit: 10)
        XCTAssertEqual(noBrowsers.map(\.id), ["browser:tabs:none"])
        XCTAssertEqual(noBrowsers.first?.title, "No supported browser is running")
    }

    func testTabFailuresProduceVisibleErrorRows() {
        let failures = [
            BrowserTabFailure(browser: .safari, kind: .permissionDenied, message: "Not authorized"),
            BrowserTabFailure(browser: .arc, kind: .timeout, message: "Timed out"),
            BrowserTabFailure(browser: .chrome, kind: .scriptFailed, message: "Chrome got an error"),
        ]
        let result = BrowserTabReadResult(
            runningBrowsers: [.safari, .chrome, .arc],
            tabs: [],
            failures: failures
        )
        let rows = BrowserCore.tabRows(from: result, query: "", limit: 10)
        XCTAssertEqual(rows.map(\.id), [
            "browser:tabs:issue:safari:permission",
            "browser:tabs:issue:arc:timeout",
            "browser:tabs:issue:chrome:script",
        ])
        XCTAssertEqual(rows[0].title, "Allow Palette to control Safari")
        XCTAssertTrue(rows[0].subtitle?.contains("System Settings → Privacy & Security → Automation") == true)
        XCTAssertTrue(rows[0].subtitle?.contains("Safari") == true)
        XCTAssertEqual(rows[1].title, "Arc did not answer")
        XCTAssertTrue(rows[1].subtitle?.contains("System Settings → Privacy & Security → Automation") == true)
        XCTAssertEqual(rows[2].title, "Could not read Google Chrome tabs")
        XCTAssertTrue(rows[2].subtitle?.contains("Chrome got an error") == true)
        XCTAssertTrue(rows.allSatisfy { $0.actions.isEmpty })
        XCTAssertTrue(rows.allSatisfy { $0.icon == .symbol("exclamationmark.triangle") })

        let withTabs = BrowserTabReadResult(
            runningBrowsers: [.safari, .chrome],
            tabs: [BrowserTab(browser: .chrome, title: "GitHub", url: "https://github.com")],
            failures: [failures[0]]
        )
        let mixed = BrowserCore.tabRows(from: withTabs, query: "", limit: 10)
        XCTAssertEqual(mixed.map(\.title), ["GitHub", "Allow Palette to control Safari"])
    }

    func testAppleScriptTabReaderMapsOutcomesWithoutTouchingRealBrowsers() async {
        let reader = AppleScriptTabReader(
            runner: FakeAppleScriptRunner { source, _ in
                if source.contains("Safari") {
                    return .success("GitHub\u{1F}https://github.com\u{1E}")
                }
                if source.contains("Google Chrome") {
                    return .failure(code: -1743, message: "Not authorized to send Apple events to Google Chrome.")
                }
                return .timeout
            },
            timeoutPerBrowser: 0.2,
            runningBrowsers: { [.chrome, .arc, .safari] }
        )
        let result = await reader.readOpenTabs()
        XCTAssertEqual(result.runningBrowsers, [.safari, .chrome, .arc])
        XCTAssertEqual(result.tabs.map(\.title), ["GitHub"])
        XCTAssertEqual(result.tabs.first?.browser, .safari)
        XCTAssertEqual(result.failures.map(\.browser), [.chrome, .arc])
        XCTAssertEqual(result.failures.map(\.kind), [.permissionDenied, .timeout])
    }

    // MARK: - Core dispatch

    func testSearchDispatchesByTriggerAndDependencies() async throws {
        let root = try makeRoot()
        _ = try makeChromeHistoryFixture(in: root)
        let bookmarkURL = root.appendingPathComponent("Library/Application Support/Google/Chrome/Default/Bookmarks")
        try writeFile(chromeBookmarksJSON(), to: bookmarkURL)
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_600)
        let fakeTabs = BrowserTabReadResult(
            runningBrowsers: [.brave],
            tabs: [BrowserTab(browser: .brave, title: "Palette", url: "https://github.com/myleshen/palette")]
        )
        let dependencies = BrowserSearchDependencies(
            home: root,
            now: fixedNow,
            tabReader: FakeTabReader(result: fakeTabs)
        )

        let tabRows = await BrowserCore.search(trigger: "tabs", query: "palette", limit: 10, dependencies: dependencies)
        XCTAssertEqual(tabRows.map(\.title), ["Palette"])
        XCTAssertEqual(tabRows.first?.badge, "TAB")

        let historyRows = await BrowserCore.search(trigger: "history", query: "swift", limit: 10, dependencies: dependencies)
        XCTAssertEqual(historyRows.map(\.title), ["Swift.org"])
        XCTAssertEqual(historyRows.first?.badge, "HISTORY")

        let bookRows = await BrowserCore.search(trigger: "books", query: "swift", limit: 10, dependencies: dependencies)
        XCTAssertEqual(bookRows.map(\.title), ["Swift Docs"])
        XCTAssertEqual(bookRows.first?.badge, "BOOKMARK")

        let bmarksRows = await BrowserCore.search(trigger: "bmarks", query: "github", limit: 10, dependencies: dependencies)
        XCTAssertEqual(bmarksRows.map(\.title), ["GitHub"])
        XCTAssertEqual(bmarksRows.first?.payload?.objectValue?["trigger"]?.stringValue, "bmarks")

        // Direct queries can also carry the trigger word themselves.
        let slashQueryRows = await BrowserCore.search(
            trigger: nil,
            query: "/history swift",
            limit: 10,
            dependencies: dependencies
        )
        XCTAssertEqual(slashQueryRows.map(\.title), ["Swift.org"])
        let slashBookRows = await BrowserCore.search(
            trigger: nil,
            query: "/bmarks swift",
            limit: 10,
            dependencies: dependencies
        )
        XCTAssertEqual(slashBookRows.map(\.title), ["Swift Docs"])

        let unknown = await BrowserCore.search(trigger: "nope", query: "x", limit: 10, dependencies: dependencies)
        XCTAssertTrue(unknown.isEmpty)
        let unknownQuery = await BrowserCore.search(trigger: nil, query: "plain", limit: 10, dependencies: dependencies)
        XCTAssertTrue(unknownQuery.isEmpty)
    }

    func testInvokeReportsDeclarativeActionsAndUnknown() {
        XCTAssertTrue(BrowserCore.invoke(actionID: "open-url").ok)
        XCTAssertTrue(BrowserCore.invoke(actionID: "copy-url").ok)
        let unknown = BrowserCore.invoke(actionID: "nope")
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown action") == true)
    }

    // MARK: - Plugin host routing

    func testPluginHostRoutesManifestTriggersWithCommandCapability() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let state = root.appendingPathComponent("state", isDirectory: true)
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        let store = try PluginStore(path: state.appendingPathComponent("plugins.db").path)

        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let directory = bundled.appendingPathComponent("browser", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifestSource = repoRoot().appendingPathComponent("Resources/Plugins/browser/plugin.toml")
        try fm.copyItem(at: manifestSource, to: directory.appendingPathComponent("plugin.toml"))

        let script = #"""
        #!/usr/bin/env python3
        import json, os, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()

        def read_msg():
            line = sys.stdin.readline()
            if not line:
                return None
            try:
                return json.loads(line)
            except Exception:
                return {}

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": "browser", "name": "Browser", "version": "3.2.0"},
            "capabilities": ["command"],
            "triggers": [
                {"trigger": "tabs", "capability": "command", "label": "Open Tabs"},
                {"trigger": "history", "capability": "command", "label": "Browser History"},
                {"trigger": "books", "capability": "command", "label": "Browser Bookmarks"},
                {"trigger": "bmarks", "capability": "command", "label": "Browser Bookmarks"},
            ],
        }})

        while True:
            msg = read_msg()
            if msg is None:
                sys.exit(0)
            if msg.get("method") == "initialize" and "id" in msg:
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocol": 1, "ok": True}})
                break
            if msg.get("method") == "reload" and "id" in msg:
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"ok": True}})

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception:
                continue
            method = msg.get("method")
            mid = msg.get("id")
            params = msg.get("params") or {}
            if method == "reload" and mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {"ok": True}})
            elif method == "cancel":
                continue
            elif method == "search" and mid is not None:
                hints = params.get("hints") or {}
                subtitle = "cap=%s trigger=%s query=%s bound=%s" % (
                    hints.get("capability", ""),
                    hints.get("trigger", ""),
                    str(params.get("query", "")),
                    str(hints.get("bound", "")).lower(),
                )
                send({"jsonrpc": "2.0", "id": mid, "result": {
                    "items": [{
                        "id": "stub",
                        "title": "Stub browser row",
                        "subtitle": subtitle,
                        "actions": [
                            {"id": "open-url", "title": "Open URL", "kind": "open_url",
                             "value": {"url": "https://example.com", "browser": "Safari"}},
                            {"id": "copy-url", "title": "Copy URL", "kind": "copy_text",
                             "value": "https://example.com"},
                        ],
                    }],
                    "partial": False,
                }})
            elif method == "invoke" and mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {"ok": True, "message": "Invoked"}})
            elif mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {}})
        """# + "\n"
        let entry = directory.appendingPathComponent("browser-plugin")
        try script.write(to: entry, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)

        let host = PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: BrowserHostBridge(),
            consent: { _ in .allow },
            options: PluginHostOptions(
                requestTimeout: .seconds(3),
                handshakeTimeout: .seconds(2),
                idleTimeout: .seconds(30),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test"
        )
        addTeardownBlock { await host.shutdownAll() }

        let browserProvider = host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == "browser" }
        XCTAssertNotNil(browserProvider, "have \(host.providers.map(\.descriptor.id))")
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(5))

        for (trigger, query) in [("tabs", "github"), ("history", "swift"), ("books", "swift"), ("bmarks", "swift")] {
            let raw = "/\(trigger) \(query)"
            let parsed = registry.parser.parse(raw)
            XCTAssertEqual(parsed.providerID, "browser", raw)
            XCTAssertEqual(parsed.trigger, trigger, raw)
            let result = await registry.search(raw: raw)
            let row = try XCTUnwrap(result.items.first, raw)
            XCTAssertEqual(row.providerID, "browser")
            XCTAssertEqual(row.providerName, "Browser")
            XCTAssertEqual(row.title, "Stub browser row")
            XCTAssertEqual(row.subtitle, "cap=command trigger=\(trigger) query=\(query) bound=true")
            XCTAssertEqual(row.actions.map(\.kind), [.openURL, .copyText])
            XCTAssertTrue(result.diagnostics.isEmpty, "\(result.diagnostics)")
        }
        XCTAssertNil(registry.parser.parse("/bookmark github").providerID)
    }
}
