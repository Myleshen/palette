import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import DedupePluginCore

final class DedupePluginTests: XCTestCase {
    private func invoke(host: FakeFileToolsHost, root: URL, now: Date = Date(timeIntervalSince1970: 1_800_000_000)) async -> PluginInvokeResult {
        await DedupeCore.invoke(
            actionID: "run",
            actionValue: .string("find"),
            host: host,
            environment: FileToolsEnvironment(
                home: root,
                stateDirectory: root.appendingPathComponent("state", isDirectory: true),
                now: now
            )
        )
    }

    func testManifestAndRows() throws {
        let manifest = try validateBundledManifest(
            id: "dedupe",
            stubExecutable: "dedupe-plugin",
            expectedTriggers: ["dupes"],
            expectedPermissions: ["notify", "files.read", "files.write"]
        )
        XCTAssertEqual(manifest.name, "Duplicate Finder")
        XCTAssertEqual(manifest.triggers.first?.label, "Duplicate Finder")
        XCTAssertEqual(manifest.groupOrder, 69)
        XCTAssertEqual(DedupeCore.declaration.id, manifest.id)
        XCTAssertEqual(DedupeCore.declaration.name, manifest.name)
        XCTAssertEqual(DedupeCore.declaration.version, manifest.version)
        XCTAssertEqual(DedupeCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))

        let rows = DedupeCore.search(trigger: "dupes", query: "")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "dedupe:find")
        XCTAssertEqual(rows[0].title, "Find Duplicate Files")
        XCTAssertEqual(rows[0].actions.first?.kind, "custom")
        XCTAssertEqual(rows[0].actions.first?.value?.stringValue, "find")
        XCTAssertEqual(DedupeCore.search(trigger: nil, query: "/dupes cleanup").count, 1)
        XCTAssertEqual(DedupeCore.search(trigger: "dupes", query: "zzz").first?.id, "dedupe:no-match")
        XCTAssertTrue(DedupeCore.search(trigger: "other", query: "").isEmpty)
    }

    private func makeFixtureFolder(_ root: URL) throws -> URL {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("files", isDirectory: true)
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        let hiddenDir = folder.appendingPathComponent(".hidden", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("hello".utf8).write(to: sub.appendingPathComponent("b.txt"))
        try Data("world".utf8).write(to: folder.appendingPathComponent("c.txt"))
        try Data("world".utf8).write(to: sub.appendingPathComponent("d.txt"))
        try Data("unique!".utf8).write(to: folder.appendingPathComponent("unique.txt"))
        try Data("hello".utf8).write(to: folder.appendingPathComponent(".hidden.txt"))
        try Data("hello".utf8).write(to: hiddenDir.appendingPathComponent("inside.txt"))
        try Data("hello".utf8).write(to: sub.appendingPathComponent(".secret.txt"))
        try fm.createSymbolicLink(
            atPath: folder.appendingPathComponent("link.txt").path,
            withDestinationPath: folder.appendingPathComponent("a.txt").path
        )
        try fm.createSymbolicLink(
            atPath: folder.appendingPathComponent("linkdir").path,
            withDestinationPath: sub.path
        )
        return folder
    }

    func testFindDuplicatesGroupsBySizeThenSHA256AndSkipsHiddenSymlinks() throws {
        let root = makeFileToolsTempRoot("dedupe-find")
        let folder = try makeFixtureFolder(root)
        let report = try DedupeCore.findDuplicates(in: folder, recursive: true)
        XCTAssertEqual(report.scannedFiles, 5)
        XCTAssertEqual(report.groups.count, 2)
        XCTAssertEqual(report.duplicateFiles, 4)
        XCTAssertEqual(report.wastedBytes, 10)

        let helloHash = try FileToolsHashing.sha256(of: folder.appendingPathComponent("a.txt"))
        let worldHash = try FileToolsHashing.sha256(of: folder.appendingPathComponent("c.txt"))
        XCTAssertEqual(report.groups[0].hash, helloHash)
        XCTAssertEqual(report.groups[0].size, 5)
        XCTAssertEqual(report.groups[0].wastedBytes, 5)
        XCTAssertEqual(report.groups[0].files.map(\.lastPathComponent), ["a.txt", "b.txt"])
        XCTAssertEqual(report.groups[0].files.map(\.path), [
            folder.appendingPathComponent("a.txt").path,
            folder.appendingPathComponent("sub/b.txt").path,
        ])
        XCTAssertEqual(report.groups[1].hash, worldHash)
        XCTAssertEqual(report.groups[1].files.map(\.path), [
            folder.appendingPathComponent("c.txt").path,
            folder.appendingPathComponent("sub/d.txt").path,
        ])
        for group in report.groups {
            XCTAssertFalse(group.files.contains { $0.lastPathComponent.hasPrefix(".") })
            XCTAssertFalse(group.files.contains { $0.lastPathComponent == "link.txt" })
            XCTAssertFalse(group.files.contains { $0.path.contains("linkdir") })
        }

        // Top-level scope only sees root files: a.txt, c.txt, unique.txt.
        let top = try DedupeCore.findDuplicates(in: folder, recursive: false)
        XCTAssertEqual(top.scannedFiles, 3)
        XCTAssertTrue(top.groups.isEmpty)
        XCTAssertFalse(top.recursive)
    }

    func testInvokeWritesReportInStateDirectoryAndNotifies() async throws {
        let root = makeFileToolsTempRoot("dedupe-invoke")
        let folder = try makeFixtureFolder(root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let host = FakeFileToolsHost()
        host.pickDirectoryResults = [folder.path]
        host.promptResults = ["recursive"]
        let result = await invoke(host: host, root: root, now: now)
        XCTAssertTrue(result.ok, result.message ?? "")

        let stamp = FileToolsFormat.utcStamp(now)
        let reportURL = root.appendingPathComponent("state/dedupe/duplicates-\(stamp).txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: reportURL.path), result.message ?? "")
        XCTAssertEqual(host.revealed, [reportURL.path])
        let message = try XCTUnwrap(host.messages.last)
        XCTAssertTrue(message.contains("2 duplicate groups"), message)
        XCTAssertTrue(message.contains("4 files"), message)
        XCTAssertTrue(message.contains("10 B wasted"), message)
        XCTAssertTrue(message.contains(reportURL.path), message)
        XCTAssertEqual(host.notifications.last?.1, .info)

        let report = try String(contentsOf: reportURL, encoding: .utf8)
        XCTAssertTrue(report.contains("Duplicate file report"), report)
        XCTAssertTrue(report.contains("Folder: \(folder.standardizedFileURL.path)"), report)
        XCTAssertTrue(report.contains("Scope: recursive"), report)
        XCTAssertTrue(report.contains("Files scanned: 5"), report)
        XCTAssertTrue(report.contains("Duplicate groups: 2"), report)
        XCTAssertTrue(report.contains("Duplicate files: 4"), report)
        XCTAssertTrue(report.contains("Wasted space: 10 bytes"), report)
        let helloHash = try FileToolsHashing.sha256(of: folder.appendingPathComponent("a.txt"))
        let worldHash = try FileToolsHashing.sha256(of: folder.appendingPathComponent("c.txt"))
        XCTAssertTrue(report.contains("SHA-256: \(helloHash)"), report)
        XCTAssertTrue(report.contains("SHA-256: \(worldHash)"), report)
        XCTAssertTrue(report.contains(folder.appendingPathComponent("a.txt").path), report)
        XCTAssertTrue(report.contains(folder.appendingPathComponent("sub/b.txt").path), report)
        XCTAssertTrue(report.contains(folder.appendingPathComponent("c.txt").path), report)
        XCTAssertTrue(report.contains(folder.appendingPathComponent("sub/d.txt").path), report)
        XCTAssertFalse(report.contains(".hidden.txt"), report)
        XCTAssertFalse(report.contains("link.txt"), report)
        // No files were deleted or created inside the scanned folder.
        let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(entries.filter { !$0.hasPrefix(".") }, ["a.txt", "c.txt", "link.txt", "linkdir", "sub", "unique.txt"])

        // Same timestamp again: report name collides safely.
        let secondHost = FakeFileToolsHost()
        secondHost.pickDirectoryResults = [folder.path]
        secondHost.promptResults = [""]
        let second = await invoke(host: secondHost, root: root, now: now)
        XCTAssertTrue(second.ok)
        XCTAssertEqual(secondHost.revealed, [root.appendingPathComponent("state/dedupe/duplicates-\(stamp) 2.txt").path])
        XCTAssertEqual(try String(contentsOf: reportURL, encoding: .utf8), report)
    }

    func testTopLevelAndEmptyResult() async throws {
        let root = makeFileToolsTempRoot("dedupe-empty")
        let folder = try makeFixtureFolder(root)
        let topHost = FakeFileToolsHost()
        topHost.pickDirectoryResults = [folder.path]
        topHost.promptResults = ["top-level"]
        let top = await invoke(host: topHost, root: root)
        XCTAssertTrue(top.ok, top.message ?? "")
        XCTAssertTrue(topHost.messages.last?.contains("No duplicate files found") == true, topHost.messages.last ?? "")
        XCTAssertTrue(topHost.revealed.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("state/dedupe").path))

        let clean = root.appendingPathComponent("clean", isDirectory: true)
        try FileManager.default.createDirectory(at: clean, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: clean.appendingPathComponent("one.txt"))
        try Data("two".utf8).write(to: clean.appendingPathComponent("two.txt"))
        let cleanHost = FakeFileToolsHost()
        cleanHost.pickDirectoryResults = [clean.path]
        cleanHost.promptResults = ["recursive"]
        let cleanResult = await invoke(host: cleanHost, root: root)
        XCTAssertTrue(cleanResult.ok)
        let cleanMessage = try XCTUnwrap(cleanHost.messages.last)
        XCTAssertTrue(cleanMessage.contains("No duplicate files found"), cleanMessage)
        XCTAssertTrue(cleanMessage.contains("2 files scanned"), cleanMessage)
        XCTAssertTrue(cleanHost.revealed.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("state/dedupe").path))
    }

    func testValidationAndCancellation() async throws {
        let root = makeFileToolsTempRoot("dedupe-errors")
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let cancelHost = FakeFileToolsHost()
        let cancelled = await invoke(host: cancelHost, root: root)
        XCTAssertTrue(cancelled.ok)
        XCTAssertEqual(cancelled.message, "Cancelled")
        XCTAssertTrue(cancelHost.messages.isEmpty)

        let badScope = FakeFileToolsHost()
        badScope.pickDirectoryResults = [folder.path]
        badScope.promptResults = ["sideways"]
        let scopeResult = await invoke(host: badScope, root: root)
        XCTAssertFalse(scopeResult.ok)
        XCTAssertTrue(scopeResult.message?.contains("recursive") == true, scopeResult.message ?? "")
        XCTAssertEqual(badScope.notifications.last?.1, .error)

        let missing = FakeFileToolsHost()
        missing.pickDirectoryResults = [root.appendingPathComponent("gone").path]
        let missingResult = await invoke(host: missing, root: root)
        XCTAssertFalse(missingResult.ok)
        XCTAssertTrue(missingResult.message?.contains("missing") == true, missingResult.message ?? "")

        let unknown = await DedupeCore.invoke(
            actionID: "run",
            actionValue: .string("delete-everything"),
            host: FakeFileToolsHost(),
            environment: FileToolsEnvironment(home: root, stateDirectory: root.appendingPathComponent("state"))
        )
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown duplicate-finder tool") == true)

        XCTAssertThrowsError(try DedupeCore.findDuplicates(in: root.appendingPathComponent("gone"), recursive: true))
    }

    func testEmptyFilesAreGroupedWhenIdentical() throws {
        let root = makeFileToolsTempRoot("dedupe-emptyfiles")
        let folder = root.appendingPathComponent("zeros", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("a.bin"))
        try Data().write(to: folder.appendingPathComponent("b.bin"))
        let report = try DedupeCore.findDuplicates(in: folder, recursive: true)
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(report.groups[0].size, 0)
        XCTAssertEqual(report.groups[0].files.count, 2)
        XCTAssertEqual(report.groups[0].wastedBytes, 0)
        XCTAssertEqual(report.groups[0].hash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertTrue(DedupeCore.renderReport(report).contains("Files scanned: 2"))
    }
}
