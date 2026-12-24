import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import BatchRenamePluginCore

final class BatchRenamePluginTests: XCTestCase {
    private func invoke(host: FakeFileToolsHost, root: URL, tool: String = "rename") async -> PluginInvokeResult {
        await BatchRenameCore.invoke(
            actionID: "run",
            actionValue: .string(tool),
            host: host,
            environment: FileToolsEnvironment(home: root, stateDirectory: root.appendingPathComponent("state"))
        )
    }

    private func makeFolder(_ root: URL, name: String = "files", files: [(String, String)]) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, content) in files {
            try Data(content.utf8).write(to: folder.appendingPathComponent(name))
        }
        return folder
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func content(_ folder: URL, _ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    func testManifestAndRows() throws {
        let manifest = try validateBundledManifest(
            id: "batch-rename",
            stubExecutable: "batch-rename-plugin",
            expectedTriggers: ["rename"],
            expectedPermissions: ["notify", "files.read", "files.write"]
        )
        XCTAssertEqual(manifest.name, "Batch Rename")
        XCTAssertEqual(manifest.triggers.first?.label, "Batch Rename")
        XCTAssertEqual(manifest.groupOrder, 70)
        XCTAssertEqual(BatchRenameCore.declaration.id, manifest.id)
        XCTAssertEqual(BatchRenameCore.declaration.name, manifest.name)
        XCTAssertEqual(BatchRenameCore.declaration.version, manifest.version)
        XCTAssertEqual(BatchRenameCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))

        let rows = BatchRenameCore.search(trigger: "rename", query: "")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "batch-rename:rename")
        XCTAssertEqual(rows[0].title, "Batch Rename Files")
        XCTAssertEqual(rows[0].actions.first?.kind, "custom")
        XCTAssertEqual(rows[0].actions.first?.value?.stringValue, "rename")
        XCTAssertEqual(BatchRenameCore.search(trigger: nil, query: "/rename prefix").count, 1)
        XCTAssertEqual(BatchRenameCore.search(trigger: "rename", query: "zzz").first?.id, "batch-rename:no-match")
        XCTAssertTrue(BatchRenameCore.search(trigger: "other", query: "").isEmpty)
    }

    func testReplaceModePreviewsAndRenamesVisibleFilesOnly() async throws {
        let root = makeFileToolsTempRoot("rename-replace")
        let folder = try makeFolder(root, files: [
            ("file1.txt", "one"),
            ("file2.txt", "two"),
            ("file10.txt", "ten"),
            ("note.md", "note"),
            (".hidden", "secret"),
        ])
        let sub = folder.appendingPathComponent("file-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let host = FakeFileToolsHost()
        host.pickDirectoryResults = [folder.path]
        host.promptResults = ["replace", "file", "doc"]
        host.confirmResults = [true]
        let result = await invoke(host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        XCTAssertEqual(try names(in: folder), [".hidden", "doc1.txt", "doc10.txt", "doc2.txt", "file-dir", "note.md"])
        XCTAssertEqual(try content(folder, "doc1.txt"), "one")
        XCTAssertEqual(try content(folder, "doc2.txt"), "two")
        XCTAssertEqual(try content(folder, "doc10.txt"), "ten")
        XCTAssertEqual(try content(folder, "note.md"), "note")
        XCTAssertEqual(try content(folder, ".hidden"), "secret")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sub.path))

        let confirm = try XCTUnwrap(host.confirms.first)
        XCTAssertTrue(confirm.0.contains("Rename 3 files"), confirm.0)
        XCTAssertTrue(confirm.0.contains("files"), confirm.0)
        XCTAssertEqual(confirm.2, "Rename")
        let preview = try XCTUnwrap(confirm.1)
        XCTAssertTrue(preview.contains("file1.txt  →  doc1.txt"), preview)
        XCTAssertTrue(preview.contains("file2.txt  →  doc2.txt"), preview)
        XCTAssertTrue(preview.contains("file10.txt  →  doc10.txt"), preview)
        XCTAssertFalse(preview.contains("note.md"), preview)
        XCTAssertEqual(host.messages.last, "Renamed 3 files in “files”.")
        XCTAssertEqual(host.notifications.last?.1, .info)
        XCTAssertEqual(host.revealed, [folder.path])
    }

    func testPrefixCollisionsNeverOverwriteAndSuffixWorks() async throws {
        let root = makeFileToolsTempRoot("rename-collision")
        let folder = try makeFolder(root, files: [("a.txt", "A"), ("b.txt", "B")])
        // A directory occupies the exact name a.txt would take.
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("pre-a.txt", isDirectory: true),
            withIntermediateDirectories: true
        )

        let prefixHost = FakeFileToolsHost()
        prefixHost.pickDirectoryResults = [folder.path]
        prefixHost.promptResults = ["prefix", "pre-"]
        prefixHost.confirmResults = [true]
        let prefixed = await invoke(host: prefixHost, root: root)
        XCTAssertTrue(prefixed.ok, prefixed.message ?? "")
        XCTAssertEqual(try names(in: folder), ["pre-a 2.txt", "pre-a.txt", "pre-b.txt"])
        XCTAssertEqual(try content(folder, "pre-a 2.txt"), "A")
        XCTAssertEqual(try content(folder, "pre-b.txt"), "B")
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("pre-a.txt").path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        let suffixFolder = try makeFolder(root, name: "suffix", files: [("report.txt", "R"), ("noext", "N")])
        let suffixHost = FakeFileToolsHost()
        suffixHost.pickDirectoryResults = [suffixFolder.path]
        suffixHost.promptResults = ["suffix", "-v2"]
        suffixHost.confirmResults = [true]
        let suffixed = await invoke(host: suffixHost, root: root)
        XCTAssertTrue(suffixed.ok, suffixed.message ?? "")
        XCTAssertEqual(try names(in: suffixFolder), ["noext-v2", "report-v2.txt"])
        XCTAssertEqual(try content(suffixFolder, "report-v2.txt"), "R")
        XCTAssertEqual(try content(suffixFolder, "noext-v2"), "N")

        // Conflict between two files in the same batch: b.txt → a.txt collides with existing a.txt.
        let pairFolder = try makeFolder(root, name: "pair", files: [("a.txt", "from a"), ("b.txt", "from b")])
        let pairHost = FakeFileToolsHost()
        pairHost.pickDirectoryResults = [pairFolder.path]
        pairHost.promptResults = ["replace", "b", "a"]
        pairHost.confirmResults = [true]
        let paired = await invoke(host: pairHost, root: root)
        XCTAssertTrue(paired.ok, paired.message ?? "")
        XCTAssertEqual(try names(in: pairFolder), ["a 2.txt", "a.txt"])
        XCTAssertEqual(try content(pairFolder, "a.txt"), "from a")
        XCTAssertEqual(try content(pairFolder, "a 2.txt"), "from b")
    }

    func testNumberModeUsesNaturalOrderAndPadding() async throws {
        let root = makeFileToolsTempRoot("rename-number")
        let folder = try makeFolder(root, files: [
            ("f10.txt", "ten"),
            ("f2.txt", "two"),
            ("f1.txt", "one"),
        ])
        let host = FakeFileToolsHost()
        host.pickDirectoryResults = [folder.path]
        host.promptResults = ["number", ""]
        host.confirmResults = [true]
        let result = await invoke(host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        XCTAssertEqual(try names(in: folder), ["01.txt", "02.txt", "03.txt"])
        XCTAssertEqual(try content(folder, "01.txt"), "one")
        XCTAssertEqual(try content(folder, "02.txt"), "two")
        XCTAssertEqual(try content(folder, "03.txt"), "ten")

        // Wider start value widens padding.
        let wide = try makeFolder(root, name: "wide", files: [
            ("d.txt", "4"), ("a.txt", "1"), ("c.txt", "3"), ("b.txt", "2"),
        ])
        let wideHost = FakeFileToolsHost()
        wideHost.pickDirectoryResults = [wide.path]
        wideHost.promptResults = ["sequential", "98"]
        wideHost.confirmResults = [true]
        let wideResult = await invoke(host: wideHost, root: root)
        XCTAssertTrue(wideResult.ok, wideResult.message ?? "")
        XCTAssertEqual(try names(in: wide), ["098.txt", "099.txt", "100.txt", "101.txt"])
        XCTAssertEqual(try content(wide, "098.txt"), "1")
        XCTAssertEqual(try content(wide, "101.txt"), "4")
    }

    func testDeclinedConfirmationLeavesFilesUntouched() async throws {
        let root = makeFileToolsTempRoot("rename-decline")
        let folder = try makeFolder(root, files: [("a.txt", "A"), ("b.txt", "B")])
        let host = FakeFileToolsHost()
        host.pickDirectoryResults = [folder.path]
        host.promptResults = ["prefix", "x-"]
        host.confirmResults = [false]
        let result = await invoke(host: host, root: root)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Cancelled")
        XCTAssertTrue(host.messages.isEmpty)
        XCTAssertTrue(host.revealed.isEmpty)
        XCTAssertEqual(try names(in: folder), ["a.txt", "b.txt"])
        XCTAssertEqual(host.confirms.count, 1)
        XCTAssertTrue(host.confirms[0].1?.contains("a.txt  →  x-a.txt") == true)
    }

    func testValidationAndErrors() async throws {
        let root = makeFileToolsTempRoot("rename-errors")
        let folder = try makeFolder(root, files: [("a.txt", "A")])

        let unknownMode = FakeFileToolsHost()
        unknownMode.pickDirectoryResults = [folder.path]
        unknownMode.promptResults = ["shuffle"]
        let unknown = await invoke(host: unknownMode, root: root)
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown rename mode") == true, unknown.message ?? "")
        XCTAssertEqual(unknownMode.notifications.last?.1, .error)

        let emptyPrefix = FakeFileToolsHost()
        emptyPrefix.pickDirectoryResults = [folder.path]
        emptyPrefix.promptResults = ["prefix", ""]
        let emptyPrefixResult = await invoke(host: emptyPrefix, root: root)
        XCTAssertFalse(emptyPrefixResult.ok)
        XCTAssertTrue(emptyPrefixResult.message?.contains("Prefix cannot be empty") == true)

        let slashPrefix = FakeFileToolsHost()
        slashPrefix.pickDirectoryResults = [folder.path]
        slashPrefix.promptResults = ["suffix", "/x"]
        let slashResult = await invoke(host: slashPrefix, root: root)
        XCTAssertFalse(slashResult.ok)
        XCTAssertTrue(slashResult.message?.contains("cannot contain “/”") == true, slashResult.message ?? "")

        let noMatch = FakeFileToolsHost()
        noMatch.pickDirectoryResults = [folder.path]
        noMatch.promptResults = ["replace", "zzz", "y"]
        let noMatchResult = await invoke(host: noMatch, root: root)
        XCTAssertFalse(noMatchResult.ok)
        XCTAssertTrue(noMatchResult.message?.contains("No filenames") == true, noMatchResult.message ?? "")
        XCTAssertTrue(noMatch.confirms.isEmpty)

        for badStart in ["abc", "-1", "12.5"] {
            let bad = FakeFileToolsHost()
            bad.pickDirectoryResults = [folder.path]
            bad.promptResults = ["number", badStart]
            let badResult = await invoke(host: bad, root: root)
            XCTAssertFalse(badResult.ok, badStart)
            XCTAssertTrue(badResult.message?.contains("Start number") == true, badResult.message ?? "")
        }

        let emptyFolder = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
        let emptyHost = FakeFileToolsHost()
        emptyHost.pickDirectoryResults = [emptyFolder.path]
        emptyHost.promptResults = ["prefix", "x-"]
        let emptyResult = await invoke(host: emptyHost, root: root)
        XCTAssertFalse(emptyResult.ok)
        XCTAssertTrue(emptyResult.message?.contains("No visible files to rename") == true, emptyResult.message ?? "")

        let missingHost = FakeFileToolsHost()
        missingHost.pickDirectoryResults = [root.appendingPathComponent("gone").path]
        let missingResult = await invoke(host: missingHost, root: root)
        XCTAssertFalse(missingResult.ok)
        XCTAssertTrue(missingResult.message?.contains("missing") == true, missingResult.message ?? "")

        let cancelHost = FakeFileToolsHost()
        let cancelled = await invoke(host: cancelHost, root: root)
        XCTAssertEqual(cancelled.message, "Cancelled")
        XCTAssertTrue(cancelHost.messages.isEmpty)

        // Nothing above renamed or created anything.
        XCTAssertEqual(try names(in: folder), ["a.txt"])
        let unknownTool = await invoke(host: FakeFileToolsHost(), root: root, tool: "other")
        XCTAssertFalse(unknownTool.ok)
        XCTAssertTrue(unknownTool.message?.contains("Unknown rename tool") == true)
    }

    func testCaseOnlyRenameAndDirectPlan() async throws {
        let root = makeFileToolsTempRoot("rename-case")
        let folder = try makeFolder(root, files: [("a.txt", "lower")])
        let host = FakeFileToolsHost()
        host.pickDirectoryResults = [folder.path]
        host.promptResults = ["replace", "a", "A"]
        host.confirmResults = [true]
        let result = await invoke(host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        XCTAssertEqual(try names(in: folder), ["A.txt"])
        XCTAssertEqual(try content(folder, "A.txt"), "lower")

        // Direct plan API rejects invalid input and reports collisions deterministically.
        XCTAssertThrowsError(try BatchRenameCore.makePlan(in: folder, mode: .prefix("a/b")))
        XCTAssertThrowsError(try BatchRenameCore.makePlan(in: folder, mode: .replace(find: "", with: "x")))
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        XCTAssertThrowsError(try BatchRenameCore.makePlan(in: missing, mode: .prefix("x-")))
    }
}
