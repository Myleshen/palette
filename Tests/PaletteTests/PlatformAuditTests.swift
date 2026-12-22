import AppKit
import Foundation
import XCTest
@testable import BitwardenPluginCore
@testable import CapturePluginCore
@testable import FilesPluginCore
@testable import GitHubPluginCore
@testable import PaletteApp
@testable import PaletteCore
@testable import PalettePathEngine
@testable import PalettePlatform
@testable import PaletteProviders
@testable import SnippetsPluginCore

private final class PlatformAuditEnumerator: PathEnumerating, @unchecked Sendable {
    private let lock = NSLock()
    private var enumerateCount = 0
    private var walkCount = 0
    let entries: [PathEntry]

    init(entries: [PathEntry] = []) {
        self.entries = entries
    }

    var enumerations: Int {
        lock.lock()
        defer { lock.unlock() }
        return enumerateCount
    }

    var walks: Int {
        lock.lock()
        defer { lock.unlock() }
        return walkCount
    }

    func enumerate(scope: Scope, kind: PathKind) async throws -> [String] {
        lock.lock()
        enumerateCount += 1
        lock.unlock()
        return entries.map(\.path)
    }

    func enumerateEntries(scope: Scope, kind: PathKind) async throws -> [PathEntry] {
        entries
    }

    func enumerateEntries(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> [PathEntry] {
        Array(entries.prefix(maxEntries))
    }

    func walk(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> PathWalk {
        lock.lock()
        walkCount += 1
        lock.unlock()
        return PathWalk(entries: Array(entries.prefix(maxEntries)))
    }
}

@MainActor
final class PlatformAuditTests: XCTestCase {
    // MARK: - Clipboard

    func testConcealedFilesWriteSetsConcealedTypeAndClears() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            NSPasteboard.general.clearContents()
            try? FileManager.default.removeItem(at: root)
        }
        let file = root.appendingPathComponent("secret.txt")
        try "secret".write(to: file, atomically: true, encoding: .utf8)

        let service = PasteboardService()
        service.write(files: [file.path], concealed: true, clearAfterMs: 60)
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        XCTAssertTrue((NSPasteboard.general.types ?? []).contains(concealed))
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
        XCTAssertTrue(urls?.contains { $0.path == file.path } ?? false)

        try await Task.sleep(nanoseconds: 300_000_000)
        let after = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
        XCTAssertFalse(after?.contains { $0.path == file.path } ?? false, "concealed files must clear after the timeout")
    }

    func testConcealedFilesWithoutExplicitTimeoutStillScheduleAClear() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-concealed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            NSPasteboard.general.clearContents()
            try? FileManager.default.removeItem(at: root)
        }
        let stateFile = root.appendingPathComponent("clipboard-clear.json")
        let service = PasteboardService()
        service.stateFile = stateFile
        let file = root.appendingPathComponent("secret.txt")
        try "secret".write(to: file, atomically: true, encoding: .utf8)

        service.write(files: [file.path], concealed: true, clearAfterMs: nil)
        var persisted: PendingClipboardClear?
        for _ in 0..<100 where persisted == nil {
            if let data = try? Data(contentsOf: stateFile),
               let record = try? JSONDecoder().decode(PendingClipboardClear.self, from: data) {
                persisted = record
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let record = try XCTUnwrap(persisted, "a concealed write must persist a positive clear deadline")
        XCTAssertGreaterThan(record.expiresAt, Date().timeIntervalSince1970)
        service.write(text: "cancel", concealed: false)
    }

    // MARK: - Database

    func testUseCountsAndFrecencyBoostsChunkLargeIDLists() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PaletteStore(path: root.appendingPathComponent("palette.sqlite").path)
        for index in 0..<520 {
            try await store.recordUse(stableID: "item-\(index)", provider: "test")
        }
        let ids = (0..<520).map { "item-\($0)" } + (520..<650).map { "missing-\($0)" } + ["item-1"]
        let counts = try await store.useCounts(for: ids)
        XCTAssertEqual(counts.count, 520)
        XCTAssertEqual(counts["item-0"], 1)
        XCTAssertEqual(counts["item-519"], 1)
        XCTAssertNil(counts["missing-600"])

        let boosts = try await store.frecencyBoosts(for: ids)
        XCTAssertEqual(boosts.count, 520)
        XCTAssertTrue(boosts.values.allSatisfy { $0 > 0 })
    }

    // MARK: - Files scope and consent

    func testFilesBrowseRespectsHomeConsentAndScopeRoots() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-files-scope-\(UUID().uuidString)", isDirectory: true)
        let allowed = root.appendingPathComponent("allowed", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let child = allowed.appendingPathComponent("child.txt")
        try "child".write(to: child, atomically: true, encoding: .utf8)
        let outsideFile = outside.appendingPathComponent("other.txt")
        try "other".write(to: outsideFile, atomically: true, encoding: .utf8)
        let fd: @Sendable (String) -> String? = { tool in
            tool == "fd" ? "/usr/bin/true" : nil
        }

        let denied = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "files", kind: .any, scopeName: "home",
                freeform: false, homeIndexingAllowed: false, home: allowed.path
            ),
            scope: Scope(roots: [allowed.path], maxDepth: 4),
            cacheDirectory: cache,
            enumerator: PlatformAuditEnumerator(),
            toolPath: fd
        )
        let deniedRows = try await denied.search(query: "~/", isBound: true, limit: 20)
        XCTAssertTrue(deniedRows.contains { $0.id == "files:home-consent" }, "\(deniedRows.map(\.id))")
        let deniedEnumerator = PlatformAuditEnumerator()
        let deniedWithCounter = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "files", kind: .any, scopeName: "home",
                freeform: false, homeIndexingAllowed: false, home: allowed.path
            ),
            scope: Scope(roots: [allowed.path], maxDepth: 4),
            cacheDirectory: cache.appendingPathComponent("counter"),
            enumerator: deniedEnumerator,
            toolPath: fd
        )
        _ = try await deniedWithCounter.search(query: "~/", isBound: true, limit: 20)
        XCTAssertEqual(deniedEnumerator.enumerations, 0, "no home browse without consent")
        XCTAssertEqual(deniedEnumerator.walks, 0, "no home walk without consent")

        let restrictedEnumerator = PlatformAuditEnumerator(entries: [
            PathEntry(path: child.path, isDirectory: false),
        ])
        let restricted = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "files", kind: .any, scopeName: "custom",
                freeform: false, homeIndexingAllowed: true, home: allowed.path
            ),
            scope: Scope(roots: [allowed.path], maxDepth: 4),
            cacheDirectory: cache.appendingPathComponent("restricted"),
            enumerator: restrictedEnumerator,
            toolPath: fd
        )
        _ = try await restricted.search(query: outside.path + "/", isBound: true, limit: 20)
        XCTAssertEqual(restrictedEnumerator.enumerations, 0, "non-freeform browse outside scope roots must not enumerate")
        let browsed = try await restricted.search(query: allowed.path + "/", isBound: true, limit: 20)
        XCTAssertEqual(restrictedEnumerator.enumerations, 1)
        XCTAssertTrue(browsed.contains { $0.title == "child.txt" }, "\(browsed.map(\.title))")

        let freeformEnumerator = PlatformAuditEnumerator(entries: [
            PathEntry(path: outsideFile.path, isDirectory: false),
        ])
        let freeform = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "files", kind: .any, scopeName: "custom",
                freeform: true, homeIndexingAllowed: true, home: allowed.path
            ),
            scope: Scope(roots: [allowed.path], maxDepth: 4),
            cacheDirectory: cache.appendingPathComponent("freeform"),
            enumerator: freeformEnumerator,
            toolPath: fd
        )
        let freeformRows = try await freeform.search(query: outside.path + "/", isBound: true, limit: 20)
        XCTAssertEqual(freeformEnumerator.enumerations, 1, "freeform browsing stays unrestricted")
        XCTAssertTrue(freeformRows.contains { $0.title == "other.txt" }, "\(freeformRows.map(\.title))")
    }

    // MARK: - Capture movie atoms

    func testMovieDurationRejectsOverflowingExtendedAtomSize() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-mov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("overflow.mov")
        var data = Data()
        data.append(contentsOf: [0, 0, 0, 1])
        data.append(contentsOf: Array("moov".utf8))
        data.append(contentsOf: [UInt8](repeating: 0xFF, count: 8))
        try data.write(to: url)
        XCTAssertNil(CaptureCore.movieDurationMs(url: url))
    }

    // MARK: - GitHub / Bitwarden / Snippets

    func testGitHubRepoSearchMatchesOwnerRepoSlug() async {
        let json = #"[{"nameWithOwner":"owner/repo","description":"A repo","isPrivate":false,"updatedAt":"2026-01-01T00:00:00Z","url":"https://github.com/owner/repo"}]"#
        let core = GitHubCore(
            run: { _, _, _ in
                ProcessResult(status: 0, stdout: Data(json.utf8), stderr: Data())
            },
            resolveTool: { _ in "/usr/bin/gh" },
            cwd: { "/tmp" },
            devxRoots: { [] },
            fileExists: { _ in false },
            home: { "/tmp" },
            openURL: { _ in true },
            now: { Date() }
        )
        let rows = await core.search(kind: .repos, query: "owner/repo")
        XCTAssertEqual(rows.map(\.id), ["repo:owner/repo"])
        XCTAssertEqual(rows.first?.title, "repo")
    }

    func testBitwardenClearResetsEmailAndStatus() async {
        let vault = BitwardenVault(persistCache: false, session: "initial")
        await vault.setSession("next-session", email: "user@example.com")
        let before = await vault.accountEmail()
        XCTAssertEqual(before, "user@example.com")
        let cachedStatus = await vault.status(bw: "/nonexistent/bw")
        XCTAssertEqual(cachedStatus, "unlocked")

        await vault.clear()
        let email = await vault.accountEmail()
        let session = await vault.currentSession()
        XCTAssertNil(email)
        XCTAssertNil(session)
        let after = await vault.status(bw: "/nonexistent/bw")
        XCTAssertEqual(after, "unknown", "clear must drop the cached unlocked status")
    }

    func testSnippetsCacheInvalidatesWhenFileChanges() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-snippets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("snippets.toml")
        try """
        [[snippet]]
        title = "First"
        text = "one"
        """.write(to: file, atomically: true, encoding: .utf8)
        let core = SnippetsCore(fileURL: file)
        XCTAssertEqual(core.load().map(\.title), ["First"])

        try """
        [[snippet]]
        title = "Second"
        text = "two"
        """.write(to: file, atomically: true, encoding: .utf8)
        let future = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: file.path)
        XCTAssertEqual(core.load().map(\.title), ["Second"])
    }

    // MARK: - Annotation and media preview

    func testAnnotationAsyncSaveWritesRenderedFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-audit-annotate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        let image = NSImage(size: NSSize(width: 80, height: 40))
        if let rep { image.addRepresentation(rep) }
        let editor = AnnotationEditor(image: image, url: nil)
        editor.add(.rectangle(rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), color: .red, width: 0.01))
        let url = root.appendingPathComponent("out.png")
        _ = try await editor.saveAsync(to: url)
        let saved = try XCTUnwrap(NSImage(contentsOf: url))
        XCTAssertEqual(saved.pixelSize.width, 80, accuracy: 1)
        XCTAssertEqual(saved.pixelSize.height, 40, accuracy: 1)
    }

    func testMediaPreviewFailedClipboardWriteReportsErrorAndStaysOpen() {
        let scheduler = FakeAuditScheduler()
        let model = MediaPreviewModel(
            sourceURL: URL(fileURLWithPath: "/tmp/rec.mov"),
            conversionPending: false
        ) { delay, action in scheduler.schedule(after: delay, action) }
        var closed = 0
        model.closeWindow = { closed += 1 }
        model.copyPathOperation = { _ in false }
        model.copyPath()
        XCTAssertEqual(model.toast, "Could not copy the path to the clipboard")
        scheduler.advance(by: 1)
        XCTAssertEqual(closed, 0)
    }
}

@MainActor
private final class FakeAuditScheduler {
    private var pending: [(due: TimeInterval, action: @MainActor () -> Void)] = []
    private var now: TimeInterval = 0

    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        pending.append((now + delay, action))
    }

    func advance(by interval: TimeInterval) {
        now += interval
        while let due = pending.enumerated().min(by: { $0.element.due < $1.element.due }) {
            guard due.element.due <= now else { break }
            pending.remove(at: due.offset)
            due.element.action()
        }
    }
}
