import XCTest
import Foundation
import PaletteCore
import PalettePlatform
@testable import PaletteProviders

private final class RecordingClipboardBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var _prompts: [(title: String, placeholder: String?)] = []
    private var _notifications: [String] = []
    var promptAnswer: String?

    var prompts: [(title: String, placeholder: String?)] {
        lock.withLock { _prompts }
    }

    var notifications: [String] {
        lock.withLock { _notifications }
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock { _prompts.append((title, placeholder)) }
        return promptAnswer
    }

    func notify(_ message: String) async {
        lock.withLock { _notifications.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

final class ClipboardHistoryTests: XCTestCase {
    private func makeStore(images: Bool = false) throws -> (PaletteStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-clip-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try PaletteStore(
            path: root.appendingPathComponent("palette.sqlite").path,
            imagesDirectory: images ? root.appendingPathComponent("clipboard", isDirectory: true) : nil
        )
        return (store, root)
    }

    private func sqlite(_ database: String, _ sql: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [database, sql]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
            throw NSError(domain: "ClipboardHistoryTests", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message ?? "sqlite3 failed",
            ])
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func search(_ provider: ClipboardProvider, _ text: String) async throws -> [PaletteItem] {
        try await provider.search(SearchRequest(text: text, limit: 50, isBound: true))
    }

    func testKeywordsNormalizeSerializeParse() {
        XCTAssertEqual(ClipboardKeywords.normalize(" Work, #email  work  ,, "), ["Work", "email"])
        XCTAssertEqual(ClipboardKeywords.serialize(["Work", "email"]), "Work,email")
        XCTAssertEqual(ClipboardKeywords.parse(stored: "Work,email"), ["Work", "email"])
        XCTAssertEqual(ClipboardKeywords.parse(stored: ""), [])

        let long = String(repeating: "x", count: 50)
        XCTAssertEqual(ClipboardKeywords.normalize(long).first?.count, ClipboardKeywords.maxLength)
        let many = (0..<25).map { "tag\($0)" }.joined(separator: " ")
        XCTAssertEqual(ClipboardKeywords.normalize(many).count, ClipboardKeywords.maxCount)
        XCTAssertEqual(ClipboardKeywords.normalize("##double"), ["double"])
    }

    func testKeywordsPersistSearchAndFilters() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await store.insertClipboard(text: "alpha note", maxEntries: 50, at: Date(timeIntervalSince1970: 100))
        _ = try await store.insertClipboard(text: "beta note", maxEntries: 50, at: Date(timeIntervalSince1970: 101))
        _ = try await store.insertClipboardImage(
            png: Data("filter-image".utf8), thumbnail: nil, width: 6, height: 5,
            maxEntries: 50, at: Date(timeIntervalSince1970: 102)
        )
        _ = try await store.insertClipboardFiles(
            paths: ["/tmp/report.txt"], thumbnail: nil, maxEntries: 50,
            at: Date(timeIntervalSince1970: 103)
        )

        var entries = try await store.clipboardEntries(limit: 20)
        func id(_ text: String) throws -> String {
            try XCTUnwrap(entries.first { $0.text == text }?.id)
        }
        let alphaID = try id("alpha note")
        let betaID = try id("beta note")
        let imageID = try id("")
        let filesID = try id("/tmp/report.txt")
        try await store.setClipboardKeywords(id: alphaID, keywords: ["work", "Email"])
        try await store.setClipboardKeywords(id: betaID, keywords: ["personal"])
        try await store.setClipboardKeywords(id: imageID, keywords: ["work"])
        try await store.setClipboardKeywords(id: filesID, keywords: ["work", "report"])
        try await store.setClipboardPinned(id: betaID, pinned: true)

        entries = try await store.clipboardEntries(limit: 20)
        XCTAssertEqual(entries.first { $0.id == alphaID }?.keywords, ["work", "Email"])
        XCTAssertEqual(entries.first { $0.id == betaID }?.keywords, ["personal"])

        let provider = ClipboardProvider(store: store, bridge: RecordingClipboardBridge())
        let all = try await search(provider, "")
        XCTAssertEqual(all.count, 4)

        // tag: filters match every tag and combine with AND.
        let work = try await search(provider, "tag:work")
        XCTAssertEqual(work.map(\.id), [filesID, imageID, alphaID])
        let upperWork = try await search(provider, "tag:WORK")
        XCTAssertEqual(upperWork.map(\.id), [filesID, imageID, alphaID])
        let workReport = try await search(provider, "tag:work tag:report")
        XCTAssertEqual(workReport.map(\.id), [filesID])
        let hashPersonal = try await search(provider, "#personal")
        XCTAssertEqual(hashPersonal.map(\.id), [betaID])

        // kind / bare kind / pin / is filters.
        let imageOnly = try await search(provider, "kind:image")
        XCTAssertEqual(imageOnly.map(\.id), [imageID])
        let bareImage = try await search(provider, "image:")
        XCTAssertEqual(bareImage.map(\.id), [imageID])
        let bareFiles = try await search(provider, "files:")
        XCTAssertEqual(bareFiles.map(\.id), [filesID])
        let bareText = try await search(provider, "text:")
        XCTAssertEqual(bareText.map(\.id), [betaID, alphaID])
        let textAlpha = try await search(provider, "kind:text alpha")
        XCTAssertEqual(textAlpha.map(\.id), [alphaID])
        let pinnedOnly = try await search(provider, "is:pinned")
        XCTAssertEqual(pinnedOnly.map(\.id), [betaID])
        let pinTrue = try await search(provider, "pin:true")
        XCTAssertEqual(pinTrue.map(\.id), [betaID])
        let pinFalse = try await search(provider, "pin:false")
        XCTAssertEqual(pinFalse.map(\.id), [filesID, imageID, alphaID])
        let mismatched = try await search(provider, "kind:image alpha")
        XCTAssertEqual(mismatched, [])

        // Keywords are plain search text too.
        let email = try await search(provider, "email")
        XCTAssertEqual(email.map(\.id), [alphaID])
        let report = try await search(provider, "report")
        XCTAssertEqual(report.map(\.id), [filesID])
        // Unrecognised filter syntax degrades to an ordinary term.
        let unknownKind = try await search(provider, "kind:video")
        XCTAssertEqual(unknownKind, [])
    }

    func testKeywordActionPromptsAndUpdatesRow() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await store.insertClipboard(text: "hello world", maxEntries: 50)
        let bridge = RecordingClipboardBridge()
        let provider = ClipboardProvider(store: store, bridge: bridge)

        let initial = try await search(provider, "")
        var item = try XCTUnwrap(initial.first)
        let itemID = item.id
        let plain = try XCTUnwrap(item.actions.first { $0.id == "paste-plain" })
        XCTAssertEqual(plain.title, "Paste as Plain Text")
        XCTAssertEqual(plain.kind, .pasteText)
        let addAction = try XCTUnwrap(item.actions.first { $0.id == "edit-keywords" })
        XCTAssertEqual(addAction.title, "Add Keywords…")

        bridge.promptAnswer = "work, email"
        try await provider.activate(item, action: addAction)
        XCTAssertEqual(bridge.prompts.last?.title, "Add Keywords")
        let saved = try await store.clipboardEntry(id: itemID)
        XCTAssertEqual(saved?.keywords, ["work", "email"])
        XCTAssertEqual(bridge.notifications.last, "Keywords saved")

        let refreshed = try await search(provider, "")
        item = try XCTUnwrap(refreshed.first { $0.id == itemID })
        XCTAssertTrue(item.subtitle?.contains("#work #email") ?? false, item.subtitle ?? "")
        XCTAssertEqual(item.actions.first { $0.id == "edit-keywords" }?.title, "Edit Keywords…")

        // Cancelling leaves the tags untouched; an empty answer clears them.
        bridge.promptAnswer = nil
        let editAction = try XCTUnwrap(item.actions.first { $0.id == "edit-keywords" })
        try await provider.activate(item, action: editAction)
        let afterCancel = try await store.clipboardEntry(id: itemID)
        XCTAssertEqual(afterCancel?.keywords, ["work", "email"])
        bridge.promptAnswer = ""
        try await provider.activate(item, action: editAction)
        let cleared = try await store.clipboardEntry(id: itemID)
        XCTAssertEqual(cleared?.keywords, [])
        XCTAssertEqual(bridge.notifications.last, "Keywords cleared")
    }

    func testKeywordActionExistsForImageAndFileRows() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await store.insertClipboardImage(
            png: Data("img".utf8), thumbnail: nil, width: 2, height: 2, maxEntries: 50
        )
        _ = try await store.insertClipboardFiles(
            paths: ["/tmp/one.txt"], thumbnail: nil, maxEntries: 50
        )
        let provider = ClipboardProvider(store: store, bridge: RecordingClipboardBridge())
        let items = try await search(provider, "")
        XCTAssertEqual(items.count, 2)
        for item in items {
            let action = item.actions.first { $0.id == "edit-keywords" }
            XCTAssertEqual(action?.title, "Add Keywords…")
            XCTAssertEqual(action?.kind, .custom)
        }
    }

    func testDuplicateCopyPreservesPinnedAndKeywordsAndBumpsToNewest() async throws {
        let (store, root) = try makeStore(images: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Text
        _ = try await store.insertClipboard(text: "keep me", maxEntries: 50, at: Date(timeIntervalSince1970: 10))
        _ = try await store.insertClipboard(text: "other", maxEntries: 50, at: Date(timeIntervalSince1970: 11))
        var entries = try await store.clipboardEntries(limit: 20)
        let textID = try XCTUnwrap(entries.first { $0.text == "keep me" }?.id)
        try await store.setClipboardPinned(id: textID, pinned: true)
        try await store.setClipboardKeywords(id: textID, keywords: ["work", "keep"])
        let textDuplicate = try await store.insertClipboard(
            text: "keep me", maxEntries: 50, at: Date(timeIntervalSince1970: 20)
        )
        XCTAssertFalse(textDuplicate)
        entries = try await store.clipboardEntries(limit: 20)
        XCTAssertEqual(entries.first?.id, textID, "duplicate bumps the original row to newest")
        XCTAssertEqual(entries.first?.pinned, true)
        XCTAssertEqual(entries.first?.keywords, ["work", "keep"])
        XCTAssertEqual(entries.filter { $0.text == "keep me" }.count, 1)

        // Image
        let imageA = Data("image-a".utf8)
        _ = try await store.insertClipboardImage(
            png: imageA, thumbnail: nil, width: 2, height: 2, maxEntries: 50,
            at: Date(timeIntervalSince1970: 30)
        )
        _ = try await store.insertClipboardImage(
            png: Data("image-b".utf8), thumbnail: nil, width: 2, height: 2, maxEntries: 50,
            at: Date(timeIntervalSince1970: 31)
        )
        let images = try await store.clipboardEntries(limit: 20, kind: .image)
        let imageID = try XCTUnwrap(images.first { $0.text.isEmpty && $0.imageWidth == 2 }?.id)
        // Find the image row by reading its bytes, since both are 2x2.
        var firstImageID = imageID
        for entry in images {
            if try await store.clipboardImage(id: entry.id) == imageA { firstImageID = entry.id }
        }
        try await store.setClipboardPinned(id: firstImageID, pinned: true)
        try await store.setClipboardKeywords(id: firstImageID, keywords: ["shots"])
        let imageDuplicate = try await store.insertClipboardImage(
            png: imageA, thumbnail: nil, width: 2, height: 2, maxEntries: 50,
            at: Date(timeIntervalSince1970: 40)
        )
        XCTAssertFalse(imageDuplicate)
        let imageEntries = try await store.clipboardEntries(limit: 20, kind: .image)
        XCTAssertEqual(imageEntries.first?.id, firstImageID)
        XCTAssertEqual(imageEntries.first?.pinned, true)
        XCTAssertEqual(imageEntries.first?.keywords, ["shots"])
        XCTAssertEqual(imageEntries.count, 2)

        // Files
        _ = try await store.insertClipboardFiles(
            paths: ["/tmp/a.txt"], thumbnail: nil, maxEntries: 50, at: Date(timeIntervalSince1970: 50)
        )
        _ = try await store.insertClipboardFiles(
            paths: ["/tmp/b.txt"], thumbnail: nil, maxEntries: 50, at: Date(timeIntervalSince1970: 51)
        )
        let fileEntries = try await store.clipboardEntries(limit: 20, kind: .files)
        let fileID = try XCTUnwrap(fileEntries.first { $0.text == "/tmp/a.txt" }?.id)
        try await store.setClipboardPinned(id: fileID, pinned: true)
        try await store.setClipboardKeywords(id: fileID, keywords: ["docs"])
        let fileDuplicate = try await store.insertClipboardFiles(
            paths: ["/tmp/a.txt"], thumbnail: nil, maxEntries: 50, at: Date(timeIntervalSince1970: 60)
        )
        XCTAssertFalse(fileDuplicate)
        let fileEntriesAfter = try await store.clipboardEntries(limit: 20, kind: .files)
        XCTAssertEqual(fileEntriesAfter.first?.id, fileID)
        XCTAssertEqual(fileEntriesAfter.first?.pinned, true)
        XCTAssertEqual(fileEntriesAfter.first?.keywords, ["docs"])
        XCTAssertEqual(fileEntriesAfter.count, 2)
    }

    func testKeywordsMigrationAddsColumnToOldDatabase() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-clip-migrate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("palette.sqlite")
        try sqlite(database.path, """
        CREATE TABLE clipboard (
            id TEXT PRIMARY KEY,
            hash TEXT NOT NULL UNIQUE,
            text TEXT NOT NULL,
            created REAL NOT NULL,
            pinned INTEGER NOT NULL DEFAULT 0,
            kind TEXT NOT NULL DEFAULT 'text',
            width INTEGER NOT NULL DEFAULT 0,
            height INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO clipboard (id, hash, text, created, pinned, kind, width, height)
            VALUES ('legacy-1', 'hash-legacy', 'old note', 1000.0, 0, 'text', 0, 0);
        """)

        let store = try PaletteStore(path: database.path)
        let legacy = try await store.clipboardEntry(id: "legacy-1")
        XCTAssertEqual(legacy?.text, "old note")
        XCTAssertEqual(legacy?.keywords, [])

        let columns = try sqlite(database.path, "PRAGMA table_info(clipboard);")
        XCTAssertTrue(columns.contains("|keywords|"), columns)

        try await store.setClipboardKeywords(id: "legacy-1", keywords: ["legacy", "tag"])
        let tagged = try await store.clipboardEntry(id: "legacy-1")
        XCTAssertEqual(tagged?.keywords, ["legacy", "tag"])

        let reopened = try PaletteStore(path: database.path)
        let persisted = try await reopened.clipboardEntry(id: "legacy-1")
        XCTAssertEqual(persisted?.keywords, ["legacy", "tag"])
        let searchRows = try await reopened.clipboardSearchRows(limit: 10)
        XCTAssertEqual(searchRows.first?.keywords, ["legacy", "tag"])
    }

    func testClipboardFilesAndDatabaseAreOwnerOnly() async throws {
        let (store, root) = try makeStore(images: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = Data("private-image".utf8)
        let thumbnail = Data("private-thumb".utf8)
        _ = try await store.insertClipboardImage(
            png: image, thumbnail: thumbnail, width: 4, height: 4, maxEntries: 50
        )

        func mode(_ url: URL) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }
        XCTAssertEqual(try mode(root.appendingPathComponent("palette.sqlite")), 0o600)
        let clipboardDir = root.appendingPathComponent("clipboard", isDirectory: true)
        XCTAssertEqual(try mode(clipboardDir), 0o700)
        XCTAssertEqual(try mode(clipboardDir.appendingPathComponent("images", isDirectory: true)), 0o700)
        XCTAssertEqual(try mode(clipboardDir.appendingPathComponent("thumbs", isDirectory: true)), 0o700)

        let enumerator = FileManager.default.enumerator(
            at: clipboardDir,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(url)
            }
        }
        XCTAssertEqual(files.count, 2)
        for file in files {
            XCTAssertEqual(try mode(file), 0o600, file.path)
        }
    }
}
