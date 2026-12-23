import Foundation
import XCTest
import PaletteCore
import PalettePathEngine
import PalettePluginSDK
import FilesPluginCore

private final class FileOpsEnumerator: PathEnumerating, @unchecked Sendable {
    let entries: [PathEntry]

    init(entries: [PathEntry]) {
        self.entries = entries
    }

    func enumerateEntries(scope: Scope, kind: PathKind) async throws -> [PathEntry] {
        entries
    }
}

private final class RecordingActionHost: FilesActionHost, @unchecked Sendable {
    private let lock = NSLock()
    private var promptAnswers: [String?]
    private var confirmAnswer: Bool
    private var promptsStorage: [String] = []
    private var notificationsStorage: [(message: String, level: String)] = []
    private var confirmsStorage: [String] = []

    init(prompts: [String?] = [], confirm: Bool = false) {
        self.promptAnswers = prompts
        self.confirmAnswer = confirm
    }

    func prompt(title: String, placeholder: String?) async -> String? {
        lock.withLock {
            promptsStorage.append(title)
            return promptAnswers.isEmpty ? nil : promptAnswers.removeFirst()
        }
    }

    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        lock.withLock {
            confirmsStorage.append(title)
            return confirmAnswer
        }
    }

    func notify(_ message: String, level: String) async {
        lock.withLock { notificationsStorage.append((message, level)) }
    }

    var prompts: [String] { lock.withLock { promptsStorage } }
    var confirms: [String] { lock.withLock { confirmsStorage } }
    var notifications: [(message: String, level: String)] { lock.withLock { notificationsStorage } }
}

final class FileOperationsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-fileops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func file(_ name: String, in directory: URL? = nil, contents: String = "x") throws -> URL {
        let url = (directory ?? root).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func directory(_ name: String, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? root).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func assertOperationError<T>(
        _ expression: @autoclosure () throws -> T,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ check: (FileOperationError) -> Bool
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            guard let operation = error as? FileOperationError else {
                XCTFail("unexpected error: \(error)", file: file, line: line)
                return
            }
            XCTAssertTrue(check(operation), "unexpected error: \(operation)", file: file, line: line)
        }
    }

    // MARK: - Validation

    func testValidateSourceRejectsBadPathsAndAcceptsRealItems() throws {
        let fileURL = try file("notes.md")
        let dirURL = try directory("Folder")
        XCTAssertEqual(try FileOperations.validateSource(fileURL.path).path, fileURL.path)
        XCTAssertEqual(try FileOperations.validateSource(dirURL.path).path, dirURL.path)

        assertOperationError(try FileOperations.validateSource("")) { if case .invalidPath = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateSource("notes.md")) { if case .invalidPath = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateSource("/")) { if case .invalidPath = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateSource(root.path + "/../root")) {
            if case .invalidPath = $0 { return true }
            return false
        }
        assertOperationError(try FileOperations.validateSource(root.appendingPathComponent("missing").path)) {
            if case .notFound = $0 { return true }
            return false
        }

        let link = root.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: fileURL.path)
        XCTAssertEqual(try FileOperations.validateSource(link.path).path, link.path)

        // /var and /private/var are the same existing files; don't reject the alias.
        let alias = "/private" + fileURL.path
        if FileManager.default.fileExists(atPath: alias) {
            XCTAssertEqual(try FileOperations.validateSource(alias).path, alias)
        }
        assertOperationError(try FileOperations.validateSource(fileURL.path + "/")) {
            if case .invalidPath = $0 { return true }
            return false
        }
        assertOperationError(try FileOperations.validateSource(root.path + "//" + fileURL.lastPathComponent)) {
            if case .invalidPath = $0 { return true }
            return false
        }
    }

    func testValidateNameAndDestinationDirectory() throws {
        XCTAssertEqual(try FileOperations.validateName("  New Name.md  "), "New Name.md")
        XCTAssertEqual(try FileOperations.validateName("Ünïcode.txt"), "Ünïcode.txt")
        assertOperationError(try FileOperations.validateName("   ")) { if case .invalidName = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateName("a/b")) { if case .invalidName = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateName(".")) { if case .invalidName = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateName("..")) { if case .invalidName = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateName("a\nb")) { if case .invalidName = $0 { return true }; return false }
        assertOperationError(try FileOperations.validateName(String(repeating: "a", count: 256))) {
            if case .invalidName = $0 { return true }
            return false
        }

        let home = try directory("home")
        let docs = try directory("Docs", in: home)
        XCTAssertEqual(
            try FileOperations.validateDestinationDirectory("~/Docs", home: home.path).path,
            docs.path
        )
        XCTAssertEqual(
            try FileOperations.validateDestinationDirectory(docs.path, home: home.path).path,
            docs.path
        )
        let plain = try file("plain.txt", in: home)
        assertOperationError(try FileOperations.validateDestinationDirectory(plain.path, home: home.path)) {
            if case .notDirectory = $0 { return true }
            return false
        }
        assertOperationError(try FileOperations.validateDestinationDirectory("~/Missing", home: home.path)) {
            if case .notDirectory = $0 { return true }
            return false
        }
        assertOperationError(try FileOperations.validateDestinationDirectory("   ", home: home.path)) {
            if case .invalidPath = $0 { return true }
            return false
        }
        assertOperationError(try FileOperations.validateDestinationDirectory("relative/dir", home: home.path)) {
            if case .invalidPath = $0 { return true }
            return false
        }
    }

    func testCollisionNamingIsDeterministic() {
        let dir = URL(fileURLWithPath: "/tmp/naming")
        let exists: (String) -> Bool = { existing in
            existing == dir.appendingPathComponent("notes.md").path
                || existing == dir.appendingPathComponent("notes copy.md").path
                || existing == dir.appendingPathComponent("notes copy 2.md").path
                || existing == dir.appendingPathComponent("notes 2.md").path
                || existing == dir.appendingPathComponent("Folder copy").path
        }
        XCTAssertEqual(
            FileOperations.destinationURL(for: "notes.md", in: dir, style: .copy, isDirectory: false, fileExists: exists).lastPathComponent,
            "notes copy 3.md"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: "notes.md", in: dir, style: .numbered, isDirectory: false, fileExists: exists).lastPathComponent,
            "notes 3.md"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: "notes.md", in: dir, style: .copyOnCollision, isDirectory: false, fileExists: exists).lastPathComponent,
            "notes copy 3.md"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: "notes.md", in: dir, style: .copyOnCollision, isDirectory: false, fileExists: { _ in false }).lastPathComponent,
            "notes.md"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: "notes.md", in: dir, style: .numbered, isDirectory: false, fileExists: { _ in false }).lastPathComponent,
            "notes.md"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: "Folder", in: dir, style: .copy, isDirectory: true, fileExists: exists).lastPathComponent,
            "Folder copy 2"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: "Folder", in: dir, style: .copy, isDirectory: true, fileExists: { _ in false }).lastPathComponent,
            "Folder copy"
        )
        // A dotted folder keeps its whole name instead of splitting the dot.
        XCTAssertEqual(
            FileOperations.destinationURL(for: "my.folder", in: dir, style: .copy, isDirectory: true, fileExists: { _ in false }).lastPathComponent,
            "my.folder copy"
        )
        XCTAssertEqual(
            FileOperations.destinationURL(for: ".env", in: dir, style: .copy, isDirectory: false, fileExists: { _ in false }).lastPathComponent,
            ".env copy"
        )
    }

    // MARK: - Operations

    func testRenameMovesAndNeverOverwrites() throws {
        let a = try file("a.md", contents: "alpha")
        let b = try file("b.md", contents: "beta")

        let renamed = try FileOperations.rename(a.path, to: "renamed.md")
        XCTAssertEqual(renamed.lastPathComponent, "renamed.md")
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "alpha")
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))

        assertOperationError(try FileOperations.rename(renamed.path, to: "b.md")) {
            if case .conflict(let name) = $0 { return name == "b.md" }
            return false
        }
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "alpha")
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "beta", "conflict must not overwrite")

        for invalid in ["", " ", "bad/name", "..", "."] {
            assertOperationError(try FileOperations.rename(renamed.path, to: invalid)) {
                if case .invalidName = $0 { return true }
                return false
            }
        }
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "alpha")

        let unchanged = try FileOperations.rename(renamed.path, to: "renamed.md")
        XCTAssertEqual(unchanged.path, renamed.path)
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "alpha")
    }

    func testDuplicateAddsCopySuffixCollisionSafe() throws {
        let notes = try file("notes.md", contents: "one")
        let first = try FileOperations.duplicate(notes.path)
        XCTAssertEqual(first.lastPathComponent, "notes copy.md")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "one")

        try "two".write(to: notes, atomically: true, encoding: .utf8)
        let second = try FileOperations.duplicate(notes.path)
        XCTAssertEqual(second.lastPathComponent, "notes copy 2.md")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "two")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "one", "existing copy stays untouched")
        XCTAssertEqual(try String(contentsOf: notes, encoding: .utf8), "two")

        let folder = try directory("Folder")
        _ = try file("inside.txt", in: folder)
        let folderCopy = try FileOperations.duplicate(folder.path)
        XCTAssertEqual(folderCopy.lastPathComponent, "Folder copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderCopy.appendingPathComponent("inside.txt").path))
        let folderCopy2 = try FileOperations.duplicate(folder.path)
        XCTAssertEqual(folderCopy2.lastPathComponent, "Folder copy 2")
    }

    func testMoveAndCopyAreCollisionSafeAndValidateDirectories() throws {
        let sourceDir = try directory("Source")
        let destDir = try directory("Dest")
        let original = try file("notes.md", in: destDir, contents: "existing")
        let moving = try file("notes.md", in: sourceDir, contents: "moving")

        let moved = try FileOperations.move(moving.path, toDirectory: destDir.path)
        XCTAssertEqual(moved.lastPathComponent, "notes 2.md")
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "moving")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "existing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: moving.path))

        let movingAgain = try file("notes.md", in: sourceDir, contents: "third")
        let movedAgain = try FileOperations.move(movingAgain.path, toDirectory: destDir.path)
        XCTAssertEqual(movedAgain.lastPathComponent, "notes 3.md")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "existing")

        let stay = try file("stay.md", in: sourceDir)
        assertOperationError(try FileOperations.move(stay.path, toDirectory: sourceDir.path)) {
            if case .invalidDestination = $0 { return true }
            return false
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stay.path))

        let folder = try directory("Folder", in: sourceDir)
        let nested = try directory("Nested", in: folder)
        assertOperationError(try FileOperations.move(folder.path, toDirectory: nested.path)) {
            if case .invalidDestination = $0 { return true }
            return false
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        assertOperationError(try FileOperations.copy(folder.path, toDirectory: nested.path)) {
            if case .invalidDestination = $0 { return true }
            return false
        }
        assertOperationError(try FileOperations.move(stay.path, toDirectory: root.appendingPathComponent("Missing").path)) {
            if case .notDirectory = $0 { return true }
            return false
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stay.path))

        let copySource = try file("copy.txt", in: sourceDir, contents: "copy me")
        let copied = try FileOperations.copy(copySource.path, toDirectory: destDir.path)
        XCTAssertEqual(copied.lastPathComponent, "copy.txt")
        XCTAssertEqual(try String(contentsOf: copied, encoding: .utf8), "copy me")
        let copiedAgain = try FileOperations.copy(copySource.path, toDirectory: destDir.path)
        XCTAssertEqual(copiedAgain.lastPathComponent, "copy copy.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copySource.path), "copy leaves the source")

        // Copying into the source folder also gets the copy suffix.
        let siblingCopy = try FileOperations.copy(copySource.path, toDirectory: sourceDir.path)
        XCTAssertEqual(siblingCopy.lastPathComponent, "copy copy.txt")

        let folderCopy = try FileOperations.copy(folder.path, toDirectory: destDir.path)
        XCTAssertEqual(folderCopy.lastPathComponent, "Folder")
        let folderCopy2 = try FileOperations.copy(folder.path, toDirectory: destDir.path)
        XCTAssertEqual(folderCopy2.lastPathComponent, "Folder copy")
    }

    func testTrashUsesInjectedTrashAndValidatesFirst() throws {
        let victim = try file("victim.txt", contents: "bye")
        let trashDir = try directory("FakeTrash")
        var trashed: [String] = []
        let result = try FileOperations.trash(victim.path) { url in
            trashed.append(url.lastPathComponent)
            let destination = trashDir.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        XCTAssertEqual(trashed, ["victim.txt"])
        XCTAssertEqual(result?.lastPathComponent, "victim.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: victim.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent("victim.txt").path))

        let missing = root.appendingPathComponent("missing.txt").path
        var called = false
        assertOperationError(try FileOperations.trash(missing) { _ in
            called = true
            return nil
        }) {
            if case .notFound = $0 { return true }
            return false
        }
        XCTAssertFalse(called, "validation must reject missing paths before trash runs")
        assertOperationError(try FileOperations.trash("relative.txt") { _ in called = true; return nil }) {
            if case .invalidPath = $0 { return true }
            return false
        }
        XCTAssertFalse(called)
    }

    func testPathsParsing() {
        XCTAssertEqual(FileOperations.paths(from: nil), [])
        XCTAssertEqual(FileOperations.paths(from: .string("/a")), ["/a"])
        XCTAssertEqual(FileOperations.paths(from: .object(["path": .string("/a")])), ["/a"])
        XCTAssertEqual(
            FileOperations.paths(from: .array([.string("/a"), .int(1), .string("/b"), .string("")])),
            ["/a", "/b"]
        )
        XCTAssertEqual(
            FileOperations.paths(from: .object(["paths": .array([.string("/a"), .string("/b")])])),
            ["/a", "/b"]
        )
    }

    // MARK: - Core rows, batch actions and host invocation

    func testCoreRowsExposeFileActionsAndSelectionRow() async throws {
        let a = try file("a.md", contents: "a")
        let b = try file("b.md", contents: "b")
        let cache = try directory("cache")
        let core = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "probe",
                kind: .any,
                scopeName: "probe",
                maxResults: 20,
                homeIndexingAllowed: true,
                home: root.path
            ),
            scope: Scope(roots: [root.path], exclude: [], maxDepth: 4),
            cacheDirectory: cache,
            enumerator: FileOpsEnumerator(entries: [
                PathEntry(path: a.path, isDirectory: false),
                PathEntry(path: b.path, isDirectory: false),
            ]),
            watchesFileSystem: false
        )
        let rows: [PluginRow]
        do {
            var latest: [PluginRow] = []
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                latest = try await core.search(query: "", isBound: true, limit: 10)
                if !latest.contains(where: { $0.id.hasSuffix(":indexing") }) { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            rows = latest
        }
        XCTAssertEqual(Set(rows.map(\.id)), [a.path, b.path])
        let row = try XCTUnwrap(rows.first { $0.id == a.path })
        XCTAssertEqual(row.selectable, true)
        XCTAssertEqual(row.path, a.path)
        XCTAssertEqual(row.actions.map(\.id), [
            "open", "reveal", "copy-extra", "term-here",
            "rename", "duplicate", "move-to", "copy-to", "trash",
        ])
        for action in row.actions.suffix(5) {
            XCTAssertEqual(action.kind, "custom")
            XCTAssertEqual(action.value, .object(["path": .string(a.path)]))
        }

        let selected = try await core.search(query: "", isBound: true, limit: 10, selectedIDs: [a.path, "/missing"])
        let batch = try XCTUnwrap(selected.first)
        XCTAssertEqual(batch.id, "probe:selection")
        XCTAssertEqual(batch.title, "1 item selected")
        XCTAssertNil(batch.selectable)
        XCTAssertEqual(batch.actions.map(\.id), [
            "copy-selected-paths", "move-selected", "copy-selected", "trash-selected",
        ])
        XCTAssertEqual(batch.actions[0].kind, "copy_text")
        XCTAssertEqual(batch.actions[0].value, .string(a.path))
        for action in batch.actions.dropFirst() {
            XCTAssertEqual(action.kind, "custom")
            XCTAssertEqual(action.value, .array([.string(a.path)]))
        }
        XCTAssertEqual(selected.dropFirst().map(\.id).sorted(), [a.path, b.path].sorted())

        // Selected ids that are not visible rows do not create a stale batch row.
        let none = try await core.search(query: "", isBound: true, limit: 10, selectedIDs: ["/missing"])
        XCTAssertFalse(none.contains { $0.id == "probe:selection" })
    }

    func testCoreInvokeOperationsRefreshSnapshotAndReport() async throws {
        let source = try file("notes.md", contents: "one")
        let other = try file("other.md", contents: "other")
        let dest = try directory("Dest")
        let cache = try directory("cache")
        let core = FilesPluginCore(
            configuration: FilesPluginConfiguration(
                id: "probe",
                kind: .any,
                scopeName: "probe",
                maxResults: 20,
                homeIndexingAllowed: true,
                home: root.path
            ),
            scope: Scope(roots: [root.path], exclude: [], maxDepth: 4),
            cacheDirectory: cache,
            enumerator: FileOpsEnumerator(entries: [
                PathEntry(path: source.path, isDirectory: false),
                PathEntry(path: other.path, isDirectory: false),
            ]),
            watchesFileSystem: false
        )

        let host = RecordingActionHost(prompts: ["renamed.md", "~"], confirm: false)
        let pathValue = JSONValue.object(["path": .string(source.path)])

        // Rename prompt and success report.
        let renamed = try await core.invoke(actionID: "rename", actionValue: pathValue, itemID: source.path, host: host)
        XCTAssertTrue(renamed.ok)
        let renamedURL = root.appendingPathComponent("renamed.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(host.notifications.contains { $0.message.contains("Renamed") && $0.level == "info" })

        // Rename conflict reports failure visibly and keeps both files.
        let conflictHost = RecordingActionHost(prompts: [other.lastPathComponent])
        let conflict = try await core.invoke(
            actionID: "rename",
            actionValue: .object(["path": .string(renamedURL.path)]),
            itemID: renamedURL.path,
            host: conflictHost
        )
        XCTAssertFalse(conflict.ok)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "other")
        XCTAssertTrue(conflictHost.notifications.contains { $0.level == "error" && $0.message.contains("already exists") })

        // Duplicate picks the collision-safe name and a second duplicate numbers.
        let duplicateHost = RecordingActionHost()
        let dupValue = JSONValue.object(["path": .string(renamedURL.path)])
        let dup1 = try await core.invoke(actionID: "duplicate", actionValue: dupValue, itemID: renamedURL.path, host: duplicateHost)
        XCTAssertTrue(dup1.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("renamed copy.md").path))
        _ = try await core.invoke(actionID: "duplicate", actionValue: dupValue, itemID: renamedURL.path, host: duplicateHost)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("renamed copy 2.md").path))

        // Copy to a folder with a collision suffix; invalid destination reports failure.
        let copyHost = RecordingActionHost(prompts: [dest.path])
        let copied = try await core.invoke(actionID: "copy-to", actionValue: dupValue, itemID: renamedURL.path, host: copyHost)
        XCTAssertTrue(copied.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("renamed.md").path))
        let copyHost2 = RecordingActionHost(prompts: [dest.path])
        _ = try await core.invoke(actionID: "copy-to", actionValue: dupValue, itemID: renamedURL.path, host: copyHost2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("renamed copy.md").path))

        let badDestHost = RecordingActionHost(prompts: [root.appendingPathComponent("Missing").path])
        let bad = try await core.invoke(actionID: "move-to", actionValue: dupValue, itemID: renamedURL.path, host: badDestHost)
        XCTAssertFalse(bad.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertTrue(badDestHost.notifications.contains { $0.level == "error" })

        // Move reports and removes the source.
        let moveDest = try directory("MoveDest")
        let moveHost = RecordingActionHost(prompts: [moveDest.path])
        let moved = try await core.invoke(actionID: "move-to", actionValue: dupValue, itemID: renamedURL.path, host: moveHost)
        XCTAssertTrue(moved.ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moveDest.appendingPathComponent("renamed.md").path))
        XCTAssertTrue(moveHost.notifications.contains { $0.message.contains("Moved") })

        // Trash requires explicit confirmation; declining keeps the file.
        let cancelHost = RecordingActionHost(confirm: false)
        let cancelled = try await core.invoke(
            actionID: "trash",
            actionValue: .object(["path": .string(other.path)]),
            itemID: other.path,
            host: cancelHost
        )
        XCTAssertTrue(cancelled.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertEqual(cancelHost.confirms.count, 1)

        // Nonexistent source fails before prompting or confirming.
        let missingHost = RecordingActionHost(prompts: ["x"], confirm: true)
        let missing = try await core.invoke(
            actionID: "rename",
            actionValue: .object(["path": .string(root.appendingPathComponent("gone.md").path)]),
            itemID: "",
            host: missingHost
        )
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missingHost.prompts.isEmpty)
        XCTAssertTrue(missingHost.notifications.contains { $0.level == "error" })
    }

    // MARK: - Drag payload

    func testFileDragPayloadOnlyForExistingFileRowsOrPathPayload() throws {
        let real = try file("draggable.md")
        let missing = root.appendingPathComponent("missing.md").path

        func item(actions: [PaletteAction], payload: JSONValue? = nil, path: String? = nil) -> PaletteItem {
            PaletteItem(
                id: "row",
                title: "Row",
                actions: actions,
                payload: payload,
                providerID: "test",
                path: path
            )
        }

        let openWith = item(actions: [
            PaletteAction(id: "open", title: "Open", kind: .openPathWith, value: .object(["path": real.path, "app": "neovide"])),
        ], path: real.path)
        XCTAssertEqual(FileDragPayload.path(for: openWith), real.path)

        let open = item(actions: [
            PaletteAction(id: "open", title: "Open", kind: .openPath, value: .text(real.path)),
        ])
        XCTAssertEqual(FileDragPayload.path(for: open), real.path)

        let revealed = item(actions: [
            PaletteAction(id: "reveal", title: "Reveal", kind: .reveal, value: .text(real.path)),
        ])
        XCTAssertEqual(FileDragPayload.path(for: revealed), real.path)

        let missingRow = item(actions: [
            PaletteAction(id: "open", title: "Open", kind: .openPath, value: .text(missing)),
        ])
        XCTAssertNil(FileDragPayload.path(for: missingRow))

        let remote = item(actions: [
            PaletteAction(id: "open", title: "Open", kind: .openURL, value: .text("https://example.com")),
        ], payload: .object(["repo": .string("owner/name")]))
        XCTAssertNil(FileDragPayload.path(for: remote))

        let textCopy = item(actions: [
            PaletteAction(id: "copy", title: "Copy", kind: .copyText, value: .text("hello")),
        ])
        XCTAssertNil(FileDragPayload.path(for: textCopy))

        let payloadPath = item(actions: [
            PaletteAction(id: "run", title: "Run", kind: .custom, value: .text("x")),
        ], payload: .string(real.path))
        XCTAssertEqual(FileDragPayload.path(for: payloadPath), real.path)

        let payloadObject = item(actions: [], payload: .object(["path": .string(real.path)]))
        XCTAssertEqual(FileDragPayload.path(for: payloadObject), real.path)

        let relative = item(actions: [
            PaletteAction(id: "open", title: "Open", kind: .openPath, value: .text("relative/file.md")),
        ])
        XCTAssertNil(FileDragPayload.path(for: relative))

        // An action path that is not a file can still fall back to a real payload path.
        let invalidPrimaryValidPayload = item(actions: [
            PaletteAction(id: "open", title: "Open", kind: .openPath, value: .text(missing)),
        ], payload: .string(real.path))
        XCTAssertEqual(FileDragPayload.path(for: invalidPrimaryValidPayload), real.path)
    }
}
