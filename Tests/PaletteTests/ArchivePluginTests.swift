import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import ArchivePluginCore

final class ArchivePluginTests: XCTestCase {
    private func invoke(_ tool: String, host: FakeFileToolsHost, root: URL) async -> PluginInvokeResult {
        await ArchiveCore.invoke(
            actionID: "run",
            actionValue: .string(tool),
            host: host,
            environment: FileToolsEnvironment(home: root, stateDirectory: root.appendingPathComponent("state"))
        )
    }

    private func zipEntries(_ archive: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", archive.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasPrefix("__MACOSX") && !$0.hasSuffix("/") }
    }

    func testManifestAndRows() throws {
        let manifest = try validateBundledManifest(
            id: "archive",
            stubExecutable: "archive-plugin",
            expectedTriggers: ["zip"],
            expectedPermissions: ["notify", "files.read", "files.write"]
        )
        XCTAssertEqual(manifest.name, "Archive")
        XCTAssertEqual(manifest.triggers.first?.label, "Zip & Unzip")
        XCTAssertEqual(manifest.groupOrder, 67)
        XCTAssertEqual(ArchiveCore.declaration.id, manifest.id)
        XCTAssertEqual(ArchiveCore.declaration.name, manifest.name)
        XCTAssertEqual(ArchiveCore.declaration.version, manifest.version)
        XCTAssertEqual(ArchiveCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))

        let rows = ArchiveCore.search(trigger: "zip", query: "")
        XCTAssertEqual(rows.map(\.title), ["Zip File", "Zip Folder", "Unzip Archive"])
        XCTAssertEqual(rows.map(\.payload?.objectValue?["tool"]?.stringValue), ["zipFile", "zipFolder", "unzip"])
        XCTAssertTrue(rows.allSatisfy { $0.actions.count == 1 && $0.actions[0].kind == "custom" })
        XCTAssertEqual(ArchiveCore.search(trigger: nil, query: "/zip unzip").map(\.title), ["Unzip Archive"])
        XCTAssertEqual(ArchiveCore.search(trigger: "zip", query: "folder").map(\.title), ["Zip Folder", "Unzip Archive"])
        XCTAssertEqual(ArchiveCore.search(trigger: "zip", query: "missing").first?.id, "archive:no-match")
        XCTAssertTrue(ArchiveCore.search(trigger: "pdf", query: "").isEmpty)
    }

    func testZipAndUnzipFileRoundTripAndCollisions() async throws {
        let root = makeFileToolsTempRoot("archive-file")
        let source = root.appendingPathComponent("note.txt")
        try "hello archive\n".write(to: source, atomically: true, encoding: .utf8)

        let zipHost = FakeFileToolsHost()
        zipHost.pickFilesResults = [[source.path]]
        let zipped = await invoke("zipFile", host: zipHost, root: root)
        XCTAssertTrue(zipped.ok, zipped.message ?? "")
        let archive = root.appendingPathComponent("note.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertEqual(try zipEntries(archive), ["note.txt"])
        XCTAssertEqual(zipHost.revealed, [archive.path])
        XCTAssertTrue(zipHost.messages.last?.contains(archive.path) == true)

        // A second zip gets a collision-safe name.
        let zipAgain = FakeFileToolsHost()
        zipAgain.pickFilesResults = [[source.path]]
        let second = await invoke("zipFile", host: zipAgain, root: root)
        XCTAssertTrue(second.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("note 2.zip").path))

        // Unzip into a sibling folder named after the archive.
        let unzipHost = FakeFileToolsHost()
        unzipHost.pickFilesResults = [[archive.path]]
        let unzipped = await invoke("unzip", host: unzipHost, root: root)
        XCTAssertTrue(unzipped.ok, unzipped.message ?? "")
        let folder = root.appendingPathComponent("note", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("note.txt").path))
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("note.txt"), encoding: .utf8),
            "hello archive\n"
        )
        XCTAssertEqual(unzipHost.revealed, [folder.path])
        XCTAssertEqual(unzipHost.messages.last?.contains(folder.path), true)

        // Second extraction collides safely and leaves the first folder intact.
        let unzipAgain = FakeFileToolsHost()
        unzipAgain.pickFilesResults = [[archive.path]]
        let repeated = await invoke("unzip", host: unzipAgain, root: root)
        XCTAssertTrue(repeated.ok)
        let secondFolder = root.appendingPathComponent("note 2", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondFolder.appendingPathComponent("note.txt").path))
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("note.txt"), encoding: .utf8),
            "hello archive\n"
        )
    }

    func testZipFolderRoundTripKeepsContentsAtArchiveRoot() async throws {
        let root = makeFileToolsTempRoot("archive-folder")
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "top".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "nested".write(to: sub.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

        let zipHost = FakeFileToolsHost()
        zipHost.pickDirectoryResults = [folder.path]
        let zipped = await invoke("zipFolder", host: zipHost, root: root)
        XCTAssertTrue(zipped.ok, zipped.message ?? "")
        let archive = root.appendingPathComponent("bundle.zip")
        XCTAssertEqual(try zipEntries(archive).sorted(), ["a.txt", "sub/b.txt"])
        XCTAssertEqual(zipHost.revealed, [archive.path])

        // Copy the archive elsewhere and extract: layout is restored under a new folder.
        let other = root.appendingPathComponent("restore", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let movedArchive = other.appendingPathComponent("bundle.zip")
        try FileManager.default.copyItem(at: archive, to: movedArchive)
        let unzipHost = FakeFileToolsHost()
        unzipHost.pickFilesResults = [[movedArchive.path]]
        let unzipped = await invoke("unzip", host: unzipHost, root: root)
        XCTAssertTrue(unzipped.ok, unzipped.message ?? "")
        let restored = other.appendingPathComponent("bundle", isDirectory: true)
        XCTAssertEqual(try String(contentsOf: restored.appendingPathComponent("a.txt"), encoding: .utf8), "top")
        XCTAssertEqual(try String(contentsOf: restored.appendingPathComponent("sub/b.txt"), encoding: .utf8), "nested")
        XCTAssertEqual(unzipHost.revealed, [restored.path])

        // Zipping the same folder again is collision-safe.
        let again = FakeFileToolsHost()
        again.pickDirectoryResults = [folder.path]
        let repeated = await invoke("zipFolder", host: again, root: root)
        XCTAssertTrue(repeated.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("bundle 2.zip").path))
    }

    func testInvalidArchiveAndTraversalValidation() async throws {
        let root = makeFileToolsTempRoot("archive-invalid")
        let bad = root.appendingPathComponent("bad.zip")
        try "this is not a zip archive".write(to: bad, atomically: true, encoding: .utf8)
        let host = FakeFileToolsHost()
        host.pickFilesResults = [[bad.path]]
        let result = await invoke("unzip", host: host, root: root)
        XCTAssertFalse(result.ok)
        XCTAssertTrue(result.message?.contains("not a valid zip archive") == true, result.message ?? "")
        XCTAssertEqual(host.notifications.last?.1, .error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("bad").path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".unzip-") }.isEmpty)

        // Empty file is rejected before calling unzip.
        let empty = root.appendingPathComponent("empty.zip")
        try Data().write(to: empty)
        let emptyHost = FakeFileToolsHost()
        emptyHost.pickFilesResults = [[empty.path]]
        let emptyResult = await invoke("unzip", host: emptyHost, root: root)
        XCTAssertFalse(emptyResult.ok)
        XCTAssertTrue(emptyResult.message?.contains("empty") == true, emptyResult.message ?? "")

        // Pure entry validation catches traversal before extraction.
        XCTAssertEqual(try ArchiveCore.validateEntryNames(["a.txt", "sub/b.txt", "dir/"]), 3)
        for badEntries in [
            ["../evil.txt"],
            ["a/../../evil.txt"],
            ["/etc/passwd"],
            ["ok.txt", ".."],
            ["dir/.."],
            ["nul\0byte"],
        ] {
            XCTAssertThrowsError(try ArchiveCore.validateEntryNames(badEntries), "\(badEntries)")
        }

        // Missing selected file is a visible error.
        let missingHost = FakeFileToolsHost()
        missingHost.pickFilesResults = [[root.appendingPathComponent("gone.zip").path]]
        let missing = await invoke("unzip", host: missingHost, root: root)
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.message?.contains("missing") == true, missing.message ?? "")
    }

    func testArchiveWithEscapingSymlinkIsRejected() async throws {
        let root = makeFileToolsTempRoot("archive-symlink")
        let folder = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "inside".write(to: folder.appendingPathComponent("inside.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent("escape").path,
            withDestinationPath: "/etc/hosts"
        )
        let zipHost = FakeFileToolsHost()
        zipHost.pickDirectoryResults = [folder.path]
        let zipped = await invoke("zipFolder", host: zipHost, root: root)
        XCTAssertTrue(zipped.ok, zipped.message ?? "")
        let archive = root.appendingPathComponent("vault.zip")

        let unzipHost = FakeFileToolsHost()
        unzipHost.pickFilesResults = [[archive.path]]
        let result = await invoke("unzip", host: unzipHost, root: root)
        XCTAssertFalse(result.ok)
        XCTAssertTrue(result.message?.contains("symlink") == true, result.message ?? "")
        XCTAssertEqual(unzipHost.notifications.last?.1, .error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("vault 2").path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".unzip-") }
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
    }

    func testPickerCancellationIsQuiet() async throws {
        let root = makeFileToolsTempRoot("archive-cancel")
        for tool in ["zipFile", "zipFolder", "unzip"] {
            let host = FakeFileToolsHost()
            let result = await invoke(tool, host: host, root: root)
            XCTAssertTrue(result.ok)
            XCTAssertEqual(result.message, "Cancelled")
            XCTAssertTrue(host.messages.isEmpty)
            XCTAssertTrue(host.revealed.isEmpty)
        }
    }
}
