import XCTest
import Foundation
import SQLite3
import PalettePluginSDK
import BrowserPluginCore

private struct GeckoFakeTabReader: BrowserTabReading {
    let result: BrowserTabReadResult
    func readOpenTabs() async -> BrowserTabReadResult { result }
}

private struct GeckoFakeAppleScriptRunner: AppleScriptRunning {
    let handler: @Sendable (String, TimeInterval) async -> AppleScriptOutcome
    func run(source: String, timeout: TimeInterval) async -> AppleScriptOutcome {
        await handler(source, timeout)
    }
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

final class BrowserGeckoPluginTests: XCTestCase {
    private let fm = FileManager.default
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func makeRoot() throws -> URL {
        let root = fm.temporaryDirectory
            .appendingPathComponent("palette-gecko-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [fm] in try? fm.removeItem(at: root) }
        return root
    }

    private func appSupport(_ root: URL) -> URL {
        root.appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    private func makeDir(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func writeData(_ data: Data, to url: URL) throws {
        try makeDir(url.deletingLastPathComponent())
        try data.write(to: url)
    }

    private func writeText(_ text: String, to url: URL) throws {
        try writeData(Data(text.utf8), to: url)
    }

    private func setModified(_ url: URL, _ date: Date) throws {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func executeSQL(at url: URL, statements: [String]) throws {
        try makeDir(url.deletingLastPathComponent())
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            throw NSError(domain: "BrowserGeckoPluginTests", code: 1)
        }
        defer { sqlite3_close_v2(db) }
        for statement in statements {
            var errorPointer: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(db, statement, nil, nil, &errorPointer)
            if result != SQLITE_OK {
                let message = errorPointer.map { String(cString: $0) } ?? "sqlite error \(result)"
                if let errorPointer { sqlite3_free(errorPointer) }
                throw NSError(domain: "BrowserGeckoPluginTests", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: message,
                ])
            }
        }
    }

    private func mozLz4Payload(block: [UInt8], declaredSize: Int) -> Data {
        var bytes = Array("mozLz40\0".utf8)
        bytes.append(UInt8(declaredSize & 0xFF))
        bytes.append(UInt8((declaredSize >> 8) & 0xFF))
        bytes.append(UInt8((declaredSize >> 16) & 0xFF))
        bytes.append(UInt8((declaredSize >> 24) & 0xFF))
        bytes.append(contentsOf: block)
        return Data(bytes)
    }

    /// Literal-only LZ4 block: token 0xF0 + extended length + literal bytes.
    private func literalOnlyBlock(_ payload: [UInt8]) -> [UInt8] {
        var block: [UInt8] = []
        if payload.count < 15 {
            block.append(UInt8(payload.count << 4))
        } else {
            block.append(0xF0)
            var remaining = payload.count - 15
            while remaining >= 255 {
                block.append(255)
                remaining -= 255
            }
            block.append(UInt8(remaining))
        }
        block.append(contentsOf: payload)
        return block
    }

    private func mozLz4Compressed(_ json: String) -> Data {
        let payload = Array(json.utf8)
        return mozLz4Payload(block: literalOnlyBlock(payload), declaredSize: payload.count)
    }

    private func geckoMicros(_ unixSeconds: Double) -> Int64 {
        Int64(unixSeconds * 1_000_000)
    }

    // MARK: - mozLz4 / LZ4

    func testMozLz4DecodesKnownHeaderLiteralBlock() throws {
        let literal = Array("hello world".utf8)
        let payload = mozLz4Payload(block: [0xB0] + literal, declaredSize: 11)
        XCTAssertEqual(Array(payload.prefix(12)), [
            0x6D, 0x6F, 0x7A, 0x4C, 0x7A, 0x34, 0x30, 0x00,
            0x0B, 0x00, 0x00, 0x00,
        ])
        XCTAssertEqual(try MozLz4.decode(payload), Data("hello world".utf8))

        let longLiteral = Array(repeating: UInt8(ascii: "A"), count: 20)
        let longBlock: [UInt8] = [0xF0, 5] + longLiteral
        let longPayload = mozLz4Payload(block: longBlock, declaredSize: 20)
        XCTAssertEqual(try MozLz4.decode(longPayload), Data(longLiteral))
    }

    func testMozLz4DecodesOverlappingMatch() throws {
        // Literals "abc", match offset 3 length 6 → "abcabcabc", then literal "X".
        let block: [UInt8] = [0x32, 0x61, 0x62, 0x63, 0x03, 0x00, 0x10, 0x58]
        let payload = mozLz4Payload(block: block, declaredSize: 10)
        XCTAssertEqual(try MozLz4.decode(payload), Data("abcabcabcX".utf8))
    }

    func testMozLz4AcceptsPlainJSONFallback() throws {
        let json = Data("  \n{\"windows\":[]}".utf8)
        XCTAssertEqual(try MozLz4.decode(json), json)
        let withBOM = Data([0xEF, 0xBB, 0xBF] + Array("[1]".utf8))
        XCTAssertEqual(try MozLz4.decode(withBOM), withBOM)
    }

    func testMozLz4RejectsTruncatedAndCorruptInputs() {
        XCTAssertThrowsError(try MozLz4.decode(Data())) { error in
            guard case MozLz4Error.truncated = error else {
                return XCTFail("expected truncated, got \(error)")
            }
        }
        let badMagic = Data("notmozlz4\0\0\0\0".utf8)
        XCTAssertThrowsError(try MozLz4.decode(badMagic)) { error in
            guard case MozLz4Error.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
        let truncatedLiteral = mozLz4Payload(block: [0x50, 0x61], declaredSize: 5)
        XCTAssertThrowsError(try MozLz4.decode(truncatedLiteral)) { error in
            guard case MozLz4Error.truncated = error else {
                return XCTFail("expected truncated, got \(error)")
            }
        }
        let truncatedMatch = mozLz4Payload(block: [0x30, 0x61, 0x62, 0x63, 0x03], declaredSize: 9)
        XCTAssertThrowsError(try MozLz4.decode(truncatedMatch)) { error in
            guard case MozLz4Error.truncated = error else {
                return XCTFail("expected truncated, got \(error)")
            }
        }
        let badOffset = mozLz4Payload(
            block: [0x30, 0x61, 0x62, 0x63, 0x09, 0x00, 0x10, 0x58],
            declaredSize: 8
        )
        XCTAssertThrowsError(try MozLz4.decode(badOffset)) { error in
            guard case MozLz4Error.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
        let zeroOffset = mozLz4Payload(
            block: [0x30, 0x61, 0x62, 0x63, 0x00, 0x00, 0x10, 0x58],
            declaredSize: 8
        )
        XCTAssertThrowsError(try MozLz4.decode(zeroOffset)) { error in
            guard case MozLz4Error.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
        let sizeMismatch = mozLz4Payload(block: literalOnlyBlock(Array("hello".utf8)), declaredSize: 4)
        XCTAssertThrowsError(try MozLz4.decode(sizeMismatch)) { error in
            guard case MozLz4Error.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
        let tooLarge = mozLz4Payload(block: [], declaredSize: MozLz4.maxDecompressedSize + 1)
        XCTAssertThrowsError(try MozLz4.decode(tooLarge)) { error in
            guard case MozLz4Error.tooLarge = error else {
                return XCTFail("expected tooLarge, got \(error)")
            }
        }
    }

    // MARK: - Sessionstore flattening

    private func sessionJSON() -> String {
        """
        {
          "windows": [
            {
              "title": "Main",
              "tabs": [
                {"index": 2, "entries": [
                  {"url": "https://old.example", "title": "Old"},
                  {"url": "https://new.example", "title": "New"}
                ]},
                {"hidden": true, "index": 1, "entries": [
                  {"url": "https://hidden.example", "title": "Hidden"}
                ]},
                {"index": 1, "entries": [
                  {"url": "about:blank", "title": "Blank"}
                ]},
                {"index": 1, "entries": [
                  {"url": "file:///tmp/local.html", "title": "Local"}
                ]},
                {"isPrivate": true, "index": 1, "entries": [
                  {"url": "https://private.example", "title": "Private"}
                ]},
                {"index": 9, "entries": [
                  {"url": "https://first.example", "title": "First"},
                  {"url": "https://last.example", "title": "Last"}
                ]}
              ]
            },
            {
              "isPrivate": true,
              "tabs": [
                {"index": 1, "entries": [
                  {"url": "https://privwin.example", "title": "Private window"}
                ]}
              ]
            },
            {
              "title": "Second",
              "tabs": [
                {"index": 1, "entries": [
                  {"url": "https://second.example", "title": "Second Tab"}
                ]},
                {"entries": [
                  {"url": "https://second-old.example", "title": "Second old"},
                  {"url": "https://second-last.example", "title": "Second last"}
                ]}
              ]
            }
          ]
        }
        """
    }

    func testSessionJSONFlattensSelectedEntriesAndSkipsHiddenPrivateAndNonOpenable() throws {
        let data = Data(sessionJSON().utf8)
        let tabs = try GeckoTabsReader.tabs(fromSessionJSON: data, browser: .firefox)
        XCTAssertEqual(tabs.map(\.url), [
            "https://new.example",
            "https://last.example",
            "https://second.example",
            "https://second-last.example",
        ])
        XCTAssertEqual(tabs.map(\.title), ["New", "Last", "Second Tab", "Second last"])
        XCTAssertTrue(tabs.allSatisfy { $0.browser == .firefox })
        XCTAssertEqual(tabs.map(\.window), ["Main", "Main", "Second", "Second"])

        let limited = try GeckoTabsReader.tabs(fromSessionJSON: data, browser: .zen, maxTabs: 2)
        XCTAssertEqual(limited.count, 2)
        XCTAssertTrue(limited.allSatisfy { $0.browser == .zen })
    }

    func testSessionDataReadsMozLz4AndPlainJSON() throws {
        let json = sessionJSON()
        let compressed = mozLz4Compressed(json)
        let fromLz4 = try GeckoTabsReader.tabs(fromSessionData: compressed, browser: .zen)
        let fromPlain = try GeckoTabsReader.tabs(fromSessionData: Data(json.utf8), browser: .zen)
        let fromJSON = try GeckoTabsReader.tabs(fromSessionJSON: Data(json.utf8), browser: .zen)
        XCTAssertEqual(fromLz4.count, 4)
        XCTAssertEqual(fromLz4.map(\.url), fromPlain.map(\.url))
        XCTAssertEqual(fromLz4, fromPlain)
        XCTAssertEqual(fromPlain, fromJSON)
        XCTAssertEqual(fromLz4.first?.browser, .zen)
    }

    func testSessionFileRejectsMalformedJSONAndDoesNotModifyFile() throws {
        let root = try makeRoot()
        let file = root.appendingPathComponent("recovery.jsonlz4")
        let data = mozLz4Compressed("{not json")
        try writeData(data, to: file)
        XCTAssertThrowsError(try GeckoTabsReader.tabs(fromSessionFile: file, browser: .firefox))
        XCTAssertEqual(try Data(contentsOf: file), data)

        let missingWindows = root.appendingPathComponent("nowindows.json")
        try writeText("{\"foo\":1}", to: missingWindows)
        XCTAssertThrowsError(try GeckoTabsReader.tabs(fromSessionFile: missingWindows, browser: .firefox)) { error in
            guard case BrowserReadError.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
    }

    // MARK: - Profile discovery

    func testGeckoProfileDiscoveryRespectsProfilesIniAndExtraProfiles() throws {
        let root = try makeRoot()
        let firefox = appSupport(root).appendingPathComponent("Firefox", isDirectory: true)
        let defaultRelease = firefox.appendingPathComponent("Profiles/abc.default-release", isDirectory: true)
        let work = firefox.appendingPathComponent("Profiles/Work Profilé", isDirectory: true)
        let orphan = firefox.appendingPathComponent("Profiles/extra.orphan", isDirectory: true)
        for dir in [defaultRelease, work, orphan] { try makeDir(dir) }
        try writeText("""
        [Install4F96D1932A9F858E]
        Default=Profiles/abc.default-release
        Locked=1

        [Profile1]
        Name=work
        IsRelative=1
        Path=Profiles/Work Profilé

        [Profile0]
        Name=default-release
        IsRelative=1
        Path=Profiles/abc.default-release
        Default=1
        """, to: firefox.appendingPathComponent("profiles.ini"))

        let paths = BrowserPaths(home: root)
        let profiles = paths.geckoProfiles(for: .firefox)
        XCTAssertEqual(profiles.map(\.name), [
            "abc.default-release",
            "Work Profilé",
            "extra.orphan",
        ])
        XCTAssertEqual(profiles.map(\.isDefault), [true, false, false])
        XCTAssertTrue(profiles.allSatisfy { $0.browser == .firefox })
        XCTAssertEqual(profiles.first?.directory.standardizedFileURL, defaultRelease.standardizedFileURL)
    }

    func testGeckoProfileDiscoveryHandlesAbsolutePathsAndInstallDefault() throws {
        let root = try makeRoot()
        let rootDir = appSupport(root).appendingPathComponent("Firefox", isDirectory: true)
        let absolute = root.appendingPathComponent("Elsewhere/My Profile", isDirectory: true)
        let relative = rootDir.appendingPathComponent("Profiles/rel.default", isDirectory: true)
        try makeDir(absolute)
        try makeDir(relative)
        try writeText("""
        [Profile0]
        Name=abs
        IsRelative=0
        Path=\(absolute.path)

        [Profile1]
        Name=rel
        IsRelative=1
        Path=Profiles/rel.default

        [InstallABC]
        Default=Profiles/rel.default
        """, to: rootDir.appendingPathComponent("profiles.ini"))

        let profiles = BrowserPaths(home: root).geckoProfiles(for: .firefox)
        XCTAssertEqual(Set(profiles.map(\.name)), ["My Profile", "rel.default"])
        XCTAssertEqual(profiles.first(where: { $0.name == "rel.default" })?.isDefault, true)
        XCTAssertEqual(profiles.first(where: { $0.name == "My Profile" })?.isDefault, false)
        XCTAssertEqual(profiles.first?.name, "rel.default", "default profile is ordered first")
    }

    func testGeckoProfileDiscoveryIsCaseTolerantAndCoversForks() throws {
        let root = try makeRoot()
        let support = appSupport(root)
        let layout: [(browser: BrowserSource, rootName: String, profile: String)] = [
            (.firefox, "FIREFOX", "Profiles/f.default"),
            (.zen, "Zen", "Profiles/z.default"),
            (.librewolf, "LibreWolf", "Profiles/lw.default"),
            (.waterfox, "Waterfox", "Profiles/w.default"),
            (.floorp, "Floorp", "Profiles/fl.default"),
        ]
        for item in layout {
            try makeDir(support.appendingPathComponent("\(item.rootName)/\(item.profile)", isDirectory: true))
        }
        let paths = BrowserPaths(home: root)
        for item in layout {
            let profiles = paths.geckoProfiles(for: item.browser)
            XCTAssertEqual(profiles.count, 1, "\(item.browser)")
            XCTAssertEqual(profiles.first?.directory.lastPathComponent, item.profile.split(separator: "/").last.map(String.init))
            XCTAssertEqual(profiles.first?.browser, item.browser)
        }

        let lowerRoot = try makeRoot()
        try makeDir(appSupport(lowerRoot).appendingPathComponent("librewolf/Profiles/lower.default", isDirectory: true))
        try makeDir(appSupport(lowerRoot).appendingPathComponent("zen/Profiles/lowerzen.default", isDirectory: true))
        let lowerPaths = BrowserPaths(home: lowerRoot)
        XCTAssertEqual(lowerPaths.geckoProfiles(for: .librewolf).map(\.name), ["lower.default"])
        XCTAssertEqual(lowerPaths.geckoProfiles(for: .zen).map(\.name), ["lowerzen.default"])
        XCTAssertTrue(lowerPaths.geckoProfiles(for: .chrome).isEmpty)
    }

    // MARK: - places.sqlite history and bookmarks

    private func makeGeckoPlacesFixture(
        in home: URL,
        rootName: String = "Firefox",
        profile: String = "Profiles/abc.default-release"
    ) throws -> URL {
        let url = appSupport(home)
            .appendingPathComponent("\(rootName)/\(profile)/places.sqlite")
        try executeSQL(at: url, statements: [
            "CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_date INTEGER);",
            "CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER, title TEXT);",
            """
            INSERT INTO moz_places (id, url, title, visit_count, last_visit_date) VALUES
              (1, 'https://swift.org', 'Swift.org', 3, \(geckoMicros(1_700_000_000))),
              (2, 'https://github.com/myleshen/palette', 'Palette — GitHub', 5, \(geckoMicros(1_700_000_300))),
              (3, 'https://example.com/news', 'Example News', 1, \(geckoMicros(1_700_000_600))),
              (4, 'javascript:alert(1)', 'Bookmarklet', 1, \(geckoMicros(1_699_999_000))),
              (5, 'https://untitled.example', NULL, 1, NULL),
              (6, 'https://old-title.example', 'Place Title', 2, \(geckoMicros(1_699_998_000)));
            """,
            """
            INSERT INTO moz_bookmarks (id, type, fk, parent, position, title) VALUES
              (1, 2, NULL, 0, 0, ''),
              (2, 2, NULL, 1, 0, 'Bookmarks Toolbar'),
              (3, 2, NULL, 2, 0, 'Dev'),
              (4, 1, 1, 3, 0, 'Swift Docs'),
              (5, 1, 2, 2, 1, ''),
              (6, 1, 4, 2, 2, 'Bookmarklet'),
              (7, 1, 999, 2, 3, 'Dangling place'),
              (8, 1, 6, 1, 0, NULL),
              (9, 1, 5, 3, 1, 'Untitled');
            """,
        ])
        return url
    }

    func testGeckoHistoryReadsNewestFirstFilteredBoundedAndReadOnly() throws {
        let root = try makeRoot()
        let historyURL = try makeGeckoPlacesFixture(in: root)
        let original = try Data(contentsOf: historyURL)

        let all = try BrowserHistoryReader.geckoEntries(
            from: historyURL,
            browser: .firefox,
            query: "",
            limit: 10
        )
        XCTAssertEqual(all.map(\.url), [
            "https://example.com/news",
            "https://github.com/myleshen/palette",
            "https://swift.org",
            "javascript:alert(1)",
            "https://old-title.example",
            "https://untitled.example",
        ])
        XCTAssertEqual(all.first?.title, "Example News")
        XCTAssertEqual(all.first?.lastVisited, Date(timeIntervalSince1970: 1_700_000_600))
        XCTAssertNil(all.last?.lastVisited)
        XCTAssertTrue(all.allSatisfy { $0.browser == .firefox })

        let limited = try BrowserHistoryReader.geckoEntries(
            from: historyURL,
            browser: .zen,
            query: "",
            limit: 2
        )
        XCTAssertEqual(limited.map(\.url), [
            "https://example.com/news",
            "https://github.com/myleshen/palette",
        ])
        XCTAssertTrue(limited.allSatisfy { $0.browser == .zen })

        let filtered = try BrowserHistoryReader.geckoEntries(
            from: historyURL,
            browser: .firefox,
            query: "palette",
            limit: 10
        )
        XCTAssertEqual(filtered.map(\.url), ["https://github.com/myleshen/palette"])

        let caseInsensitive = try BrowserHistoryReader.geckoEntries(
            from: historyURL,
            browser: .firefox,
            query: "SWIFT",
            limit: 10
        )
        XCTAssertEqual(caseInsensitive.map(\.url), ["https://swift.org"])

        let multiTerm = try BrowserHistoryReader.geckoEntries(
            from: historyURL,
            browser: .firefox,
            query: "example news",
            limit: 10
        )
        XCTAssertEqual(multiTerm.map(\.url), ["https://example.com/news"])

        XCTAssertEqual(try Data(contentsOf: historyURL), original)
    }

    func testGeckoHistoryFallsBackToTemporaryCopyWhenLocked() throws {
        let root = try makeRoot()
        let historyURL = try makeGeckoPlacesFixture(in: root)
        var lockHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(historyURL.path, &lockHandle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let db = try XCTUnwrap(lockHandle)
        defer {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            sqlite3_close_v2(db)
        }
        XCTAssertEqual(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)

        let entries = try BrowserHistoryReader.geckoEntries(
            from: historyURL,
            browser: .firefox,
            query: "",
            limit: 10
        )
        XCTAssertEqual(entries.count, 6)
        XCTAssertEqual(entries.first?.url, "https://example.com/news")

        let bookmarks = try BrowserBookmarksReader.geckoBookmarks(from: historyURL, browser: .firefox)
        XCTAssertEqual(bookmarks.count, 5)
    }

    func testGeckoBookmarksJoinPlacesAndPreserveFolderPaths() throws {
        let root = try makeRoot()
        let db = try makeGeckoPlacesFixture(in: root)
        let bookmarks = try BrowserBookmarksReader.geckoBookmarks(from: db, browser: .firefox)
        XCTAssertEqual(bookmarks.map(\.url), [
            "https://old-title.example",
            "https://github.com/myleshen/palette",
            "javascript:alert(1)",
            "https://swift.org",
            "https://untitled.example",
        ])
        XCTAssertEqual(bookmarks.map(\.title), [
            "Place Title",
            "Palette — GitHub",
            "Bookmarklet",
            "Swift Docs",
            "Untitled",
        ])
        XCTAssertEqual(bookmarks.map(\.folderPath), [
            "",
            "Bookmarks Toolbar",
            "Bookmarks Toolbar",
            "Bookmarks Toolbar / Dev",
            "Bookmarks Toolbar / Dev",
        ])
        XCTAssertTrue(bookmarks.allSatisfy { $0.browser == .firefox })
        XCTAssertFalse(bookmarks.contains { $0.title == "Dangling place" })
    }

    func testGeckoHistoryAndBookmarkRowsRouteThroughBrowserCore() throws {
        let root = try makeRoot()
        _ = try makeGeckoPlacesFixture(in: root)
        let now = Date(timeIntervalSince1970: 1_700_000_600)

        let history = BrowserCore.historyRows(home: root, query: "swift", limit: 10, now: now)
        XCTAssertEqual(history.map(\.title), ["Swift.org"])
        XCTAssertEqual(history.first?.id, "browser:history:firefox:https://swift.org")
        XCTAssertTrue(history.first?.subtitle?.contains("Firefox") == true)
        XCTAssertEqual(history.first?.actions.map(\.kind), ["open_url", "copy_text"])

        let allHistory = BrowserCore.historyRows(home: root, query: "", limit: 10, now: now)
        XCTAssertFalse(allHistory.contains { $0.title == "Bookmarklet" }, "non-openable entries are filtered")

        let bookmarks = BrowserCore.bookmarkRows(home: root, query: "dev", limit: 10)
        XCTAssertEqual(bookmarks.map(\.title), ["Swift Docs", "Untitled"])
        XCTAssertTrue(bookmarks.allSatisfy { $0.subtitle?.contains("Firefox") == true })
        XCTAssertTrue(bookmarks.allSatisfy { $0.subtitle?.contains("Bookmarks Toolbar / Dev") == true })
        XCTAssertEqual(bookmarks.first?.payload?.objectValue?["browser"]?.stringValue, "firefox")

        let noJavascript = BrowserCore.bookmarkRows(home: root, query: "bookmarklet", limit: 10)
        XCTAssertEqual(noJavascript.map(\.id), ["browser:bookmarks:empty"])
    }

    func testGeckoCorruptAndUnreadablePlacesProduceVisibleErrorRows() throws {
        let root = try makeRoot()
        let corrupt = appSupport(root)
            .appendingPathComponent("Firefox/Profiles/bad.default/places.sqlite")
        try writeText("this is not a sqlite database at all, just noise", to: corrupt)

        let history = BrowserCore.historyRows(home: root, query: "", limit: 10)
        XCTAssertEqual(history.map(\.id), ["browser:history:issue:firefox:unreadable"])
        XCTAssertEqual(history.first?.title, "Could not read Firefox history")
        XCTAssertEqual(history.first?.icon, .symbol("exclamationmark.triangle"))
        XCTAssertTrue(history.first?.actions.isEmpty == true)

        let bookmarks = BrowserCore.bookmarkRows(home: root, query: "", limit: 10)
        XCTAssertEqual(bookmarks.map(\.id), ["browser:bookmarks:issue:firefox:unreadable"])
        XCTAssertEqual(bookmarks.first?.title, "Could not read Firefox bookmarks")

        let permissionRoot = try makeRoot()
        let locked = try makeGeckoPlacesFixture(in: permissionRoot, rootName: "zen", profile: "Profiles/p.default")
        addTeardownBlock { [fm] in
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
        }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let permissionHistory = BrowserCore.historyRows(home: permissionRoot, query: "", limit: 10)
        XCTAssertEqual(permissionHistory.first?.id, "browser:history:issue:zen:privacy")
        XCTAssertEqual(permissionHistory.first?.title, "Zen history needs Full Disk Access")
        XCTAssertTrue(permissionHistory.first?.subtitle?.contains("Full Disk Access") == true)

        let permissionBookmarks = BrowserCore.bookmarkRows(home: permissionRoot, query: "", limit: 10)
        XCTAssertEqual(permissionBookmarks.first?.id, "browser:bookmarks:issue:zen:privacy")
        XCTAssertEqual(permissionBookmarks.first?.title, "Zen bookmarks need Full Disk Access")
    }

    // MARK: - Gecko tabs reader and routing

    private func writeSession(
        _ json: String,
        to file: URL,
        modified: Date,
        compressed: Bool = true
    ) throws {
        let data = compressed ? mozLz4Compressed(json) : Data(json.utf8)
        try writeData(data, to: file)
        try setModified(file, modified)
    }

    private func singleTabSession(url: String, title: String) -> String {
        """
        {"windows":[{"title":"Main","tabs":[{"index":1,"entries":[{"url":"\(url)","title":"\(title)"}]}]}]}
        """
    }

    func testGeckoTabReaderPicksNewestValidCandidateAndFallsBackFromCorrupt() async throws {
        let root = try makeRoot()
        let profile = appSupport(root).appendingPathComponent("Firefox/Profiles/abc.default-release")
        try makeDir(profile.appendingPathComponent("sessionstore-backups"))

        let stale = profile.appendingPathComponent("sessionstore.jsonlz4")
        try writeSession(
            singleTabSession(url: "https://stale.example", title: "Stale"),
            to: stale,
            modified: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let backup = profile.appendingPathComponent("sessionstore-backups/recovery.baklz4")
        try writeSession(
            singleTabSession(url: "https://backup.example", title: "Backup"),
            to: backup,
            modified: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let recovery = profile.appendingPathComponent("sessionstore-backups/recovery.jsonlz4")
        try writeData(Data("corrupt".utf8), to: recovery)
        try setModified(recovery, Date(timeIntervalSince1970: 1_700_000_300))

        let reader = GeckoSessionTabReader(home: root)
        let fallbackResult = await reader.readOpenTabs()
        XCTAssertEqual(fallbackResult.tabs.map(\.title), ["Backup"])
        XCTAssertEqual(fallbackResult.tabs.map(\.browser), [.firefox])
        XCTAssertEqual(fallbackResult.runningBrowsers, [.firefox])
        XCTAssertTrue(fallbackResult.failures.isEmpty)

        try writeSession(
            singleTabSession(url: "https://fresh.example", title: "Fresh"),
            to: recovery,
            modified: Date(timeIntervalSince1970: 1_700_000_400)
        )
        let freshResult = await reader.readOpenTabs()
        XCTAssertEqual(freshResult.tabs.map(\.title), ["Fresh"])
        XCTAssertEqual(freshResult.tabs.map(\.url), ["https://fresh.example"])
        XCTAssertTrue(freshResult.failures.isEmpty)
    }

    func testGeckoTabReaderPicksNewestValidProfilePerBrowser() async throws {
        let root = try makeRoot()
        let older = appSupport(root).appendingPathComponent("Zen/Profiles/older.default")
        let newer = appSupport(root).appendingPathComponent("Zen/Profiles/newer.default")
        try writeSession(
            singleTabSession(url: "https://older.example", title: "Older"),
            to: older.appendingPathComponent("sessionstore.jsonlz4"),
            modified: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try writeSession(
            singleTabSession(url: "https://newer.example", title: "Newer"),
            to: newer.appendingPathComponent("sessionstore.jsonlz4"),
            modified: Date(timeIntervalSince1970: 1_700_000_500)
        )

        let result = await GeckoSessionTabReader(home: root).readOpenTabs()
        XCTAssertEqual(result.tabs.map(\.url), ["https://newer.example"])
        XCTAssertEqual(result.runningBrowsers, [.zen])
        XCTAssertTrue(result.failures.isEmpty)
    }

    func testGeckoTabReaderAcceptsPlainJSONAndReportsAllCorruptCandidates() async throws {
        let root = try makeRoot()
        let profile = appSupport(root).appendingPathComponent("LibreWolf/Profiles/lw.default")
        let file = profile.appendingPathComponent("sessionstore-backups/previous.jsonlz4")
        try writeSession(
            sessionJSON(),
            to: file,
            modified: Date(timeIntervalSince1970: 1_700_000_000),
            compressed: false
        )
        let plainResult = await GeckoSessionTabReader(home: root).readOpenTabs()
        XCTAssertEqual(plainResult.tabs.count, 4)
        XCTAssertEqual(plainResult.tabs.first?.browser, .librewolf)
        XCTAssertEqual(plainResult.runningBrowsers, [.librewolf])

        let corruptRoot = try makeRoot()
        let corruptFile = appSupport(corruptRoot)
            .appendingPathComponent("Floorp/Profiles/bad.default/sessionstore-backups/recovery.jsonlz4")
        try writeData(Data("not lz4 and not json".utf8), to: corruptFile)
        let corruptResult = await GeckoSessionTabReader(home: corruptRoot).readOpenTabs()
        XCTAssertTrue(corruptResult.tabs.isEmpty)
        XCTAssertTrue(corruptResult.runningBrowsers.isEmpty)
        XCTAssertEqual(corruptResult.failures.map(\.browser), [.floorp])
        XCTAssertEqual(corruptResult.failures.map(\.kind), [.unreadable])

        let rows = BrowserCore.tabRows(from: corruptResult, query: "", limit: 10)
        XCTAssertEqual(rows.map(\.id), ["browser:tabs:issue:floorp:unreadable"])
        XCTAssertEqual(rows.first?.title, "Could not read Floorp tabs")
        XCTAssertTrue(rows.first?.subtitle?.contains("Floorp") == true)
        XCTAssertTrue(rows.first?.actions.isEmpty == true)
    }

    func testCompositeReaderRoutesTabsHistoryAndBookmarks() async throws {
        let root = try makeRoot()
        _ = try makeGeckoPlacesFixture(in: root)
        let profile = appSupport(root).appendingPathComponent("Firefox/Profiles/abc.default-release")
        try writeSession(
            singleTabSession(url: "https://firefox-tab.example", title: "Firefox Tab"),
            to: profile.appendingPathComponent("sessionstore-backups/recovery.jsonlz4"),
            modified: Date(timeIntervalSince1970: 1_700_000_500)
        )
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_600)
        let appleResult = BrowserTabReadResult(
            runningBrowsers: [.chrome],
            tabs: [BrowserTab(browser: .chrome, title: "Chrome Tab", url: "https://chrome-tab.example")]
        )
        let composite = CompositeTabReader(
            appleScript: GeckoFakeTabReader(result: appleResult),
            gecko: GeckoSessionTabReader(home: root)
        )
        let dependencies = BrowserSearchDependencies(home: root, now: fixedNow, tabReader: composite)

        let tabs = await BrowserCore.search(trigger: "tabs", query: "", limit: 10, dependencies: dependencies)
        XCTAssertEqual(Set(tabs.map(\.title)), ["Chrome Tab", "Firefox Tab"])
        XCTAssertEqual(Set(tabs.compactMap { $0.payload?.objectValue?["browser"]?.stringValue }), ["chrome", "firefox"])

        let filteredTabs = await BrowserCore.search(trigger: "tabs", query: "firefox", limit: 10, dependencies: dependencies)
        XCTAssertEqual(filteredTabs.map(\.title), ["Firefox Tab"])
        XCTAssertTrue(filteredTabs[0].subtitle?.contains("Firefox") == true)

        let slashTabs = await BrowserCore.search(trigger: nil, query: "/tabs chrome", limit: 10, dependencies: dependencies)
        XCTAssertEqual(slashTabs.map(\.title), ["Chrome Tab"])

        let history = await BrowserCore.search(trigger: "history", query: "swift", limit: 10, dependencies: dependencies)
        XCTAssertEqual(history.map(\.title), ["Swift.org"])
        XCTAssertTrue(history.first?.subtitle?.contains("Firefox") == true)

        let books = await BrowserCore.search(trigger: "books", query: "swift docs", limit: 10, dependencies: dependencies)
        XCTAssertEqual(books.map(\.title), ["Swift Docs"])
        XCTAssertTrue(books.first?.subtitle?.contains("Bookmarks Toolbar / Dev") == true)

        let bmarks = await BrowserCore.search(trigger: "bmarks", query: "dev", limit: 10, dependencies: dependencies)
        XCTAssertTrue(bmarks.allSatisfy { $0.payload?.objectValue?["trigger"]?.stringValue == "bmarks" })
        XCTAssertTrue(bmarks.contains { $0.title == "Swift Docs" })
    }

    func testTabRowsIncludeWindowGroupingAndAppleScriptSkipsGeckoBrowsers() async {
        let result = BrowserTabReadResult(
            runningBrowsers: [.firefox],
            tabs: [BrowserTab(
                browser: .firefox,
                title: "Grouped",
                url: "https://grouped.example",
                window: "Main"
            )]
        )
        let rows = BrowserCore.tabRows(from: result, query: "", limit: 10)
        XCTAssertEqual(rows.first?.id, "browser:tab:firefox:https://grouped.example")
        XCTAssertEqual(rows.first?.subtitle, "Firefox · Main · https://grouped.example")
        XCTAssertEqual(rows.first?.actions.first?.value?.objectValue?["browser"]?.stringValue, "Firefox")

        let seenSources = LockedStringBox()
        let apple = AppleScriptTabReader(
            runner: GeckoFakeAppleScriptRunner { source, _ in
                seenSources.append(source)
                return .success("Chrome\u{1F}https://chrome.example\u{1E}")
            },
            timeoutPerBrowser: 0.2,
            runningBrowsers: { [.firefox, .zen, .chrome] }
        )
        let appleResult = await apple.readOpenTabs()
        XCTAssertEqual(appleResult.runningBrowsers, [.chrome])
        XCTAssertEqual(appleResult.tabs.map(\.browser), [.chrome])
        XCTAssertEqual(seenSources.all.count, 1)
        XCTAssertTrue(seenSources.all[0].contains("Google Chrome"))
        XCTAssertFalse(seenSources.all[0].contains("Firefox"))
        XCTAssertFalse(seenSources.all[0].contains("Zen"))
    }

}
