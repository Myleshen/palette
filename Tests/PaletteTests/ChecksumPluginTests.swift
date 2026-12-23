import CryptoKit
import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import ChecksumPluginCore

final class ChecksumPluginTests: XCTestCase {
    private func invoke(host: FakeFileToolsHost, root: URL, tool: String = "file") async -> PluginInvokeResult {
        await ChecksumCore.invoke(
            actionID: "run",
            actionValue: .string(tool),
            host: host,
            environment: FileToolsEnvironment(home: root, stateDirectory: root.appendingPathComponent("state"))
        )
    }

    func testManifestAndRows() throws {
        let manifest = try validateBundledManifest(
            id: "checksum",
            stubExecutable: "checksum-plugin",
            expectedTriggers: ["checksum"],
            expectedPermissions: ["clipboard", "notify", "files.read"]
        )
        XCTAssertEqual(manifest.name, "Checksums")
        XCTAssertEqual(manifest.triggers.first?.label, "File Checksums")
        XCTAssertEqual(manifest.groupOrder, 68)
        XCTAssertEqual(ChecksumCore.declaration.id, manifest.id)
        XCTAssertEqual(ChecksumCore.declaration.name, manifest.name)
        XCTAssertEqual(ChecksumCore.declaration.version, manifest.version)
        XCTAssertEqual(ChecksumCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))

        let rows = ChecksumCore.search(trigger: "checksum", query: "")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "checksum:file")
        XCTAssertEqual(rows[0].title, "File Checksums")
        XCTAssertEqual(rows[0].actions.first?.kind, "custom")
        XCTAssertEqual(rows[0].actions.first?.value?.stringValue, "file")
        XCTAssertEqual(ChecksumCore.search(trigger: nil, query: "/checksum md5").count, 1)
        XCTAssertEqual(ChecksumCore.search(trigger: "checksum", query: "unrelated").first?.id, "checksum:no-match")
        XCTAssertTrue(ChecksumCore.search(trigger: "other", query: "").isEmpty)
    }

    func testKnownVectors() throws {
        let root = makeFileToolsTempRoot("checksum-vectors")
        let empty = root.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        let emptySums = try ChecksumCore.checksums(of: empty)
        XCTAssertEqual(emptySums.sha256, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(emptySums.sha1, "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        XCTAssertEqual(emptySums.md5, "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(emptySums.size, 0)

        let abc = root.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: abc)
        let abcSums = try ChecksumCore.checksums(of: abc)
        XCTAssertEqual(abcSums.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(abcSums.sha1, "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(abcSums.md5, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(abcSums.size, 3)

        // Binary data with NUL and high bytes.
        let binary = root.appendingPathComponent("binary.dat")
        let bytes: [UInt8] = [0, 1, 2, 255, 128, 10, 13, 0, 42]
        let data = Data(bytes)
        try data.write(to: binary)
        let binarySums = try ChecksumCore.checksums(of: binary)
        XCTAssertEqual(binarySums.sha256, FileToolsHashing.hex(SHA256.hash(data: data)))
        XCTAssertEqual(binarySums.sha1, FileToolsHashing.hex(Insecure.SHA1.hash(data: data)))
        XCTAssertEqual(binarySums.md5, FileToolsHashing.hex(Insecure.MD5.hash(data: data)))
        XCTAssertEqual(binarySums.size, Int64(bytes.count))
    }

    func testLargeFileStreamsInChunks() throws {
        let root = makeFileToolsTempRoot("checksum-large")
        let url = root.appendingPathComponent("large.bin")
        var data = Data(capacity: 3 * 1024 * 1024 + 123)
        var state: UInt32 = 0x12345678
        for _ in 0..<(3 * 1024 * 1024 + 123) {
            state = state &* 1664525 &+ 1013904223
            data.append(UInt8(truncatingIfNeeded: state >> 24))
        }
        try data.write(to: url)
        let sums = try ChecksumCore.checksums(of: url)
        XCTAssertEqual(sums.size, Int64(data.count))
        XCTAssertEqual(sums.sha256, FileToolsHashing.hex(SHA256.hash(data: data)))
        XCTAssertEqual(sums.sha1, FileToolsHashing.hex(Insecure.SHA1.hash(data: data)))
        XCTAssertEqual(sums.md5, FileToolsHashing.hex(Insecure.MD5.hash(data: data)))
    }

    func testInvokeCopiesSHA256AndNotifiesAllHashes() async throws {
        let root = makeFileToolsTempRoot("checksum-invoke")
        let file = root.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: file)
        let expected = try ChecksumCore.checksums(of: file)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[file.path]]
        let result = await invoke(host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        XCTAssertEqual(host.clipboard, [expected.sha256])
        XCTAssertEqual(host.notifications.count, 1)
        let message = try XCTUnwrap(host.messages.first)
        XCTAssertTrue(message.contains("hello.txt"), message)
        XCTAssertTrue(message.contains(expected.sha256), message)
        XCTAssertTrue(message.contains(expected.sha1), message)
        XCTAssertTrue(message.contains(expected.md5), message)
        XCTAssertTrue(message.contains("SHA-256 copied to clipboard"), message)
        XCTAssertEqual(host.notifications.first?.1, .info)
        XCTAssertTrue(host.revealed.isEmpty)
        XCTAssertEqual(host.pickFilesCalls.first?.1, false)
        XCTAssertEqual(host.pickFilesCalls.first?.2, [])

        // A host that returns several paths despite multiple=false still gets one.
        let multiHost = FakeFileToolsHost()
        let second = root.appendingPathComponent("second.txt")
        try Data("second".utf8).write(to: second)
        multiHost.pickFilesResults = [[file.path, second.path]]
        let multiResult = await invoke(host: multiHost, root: root)
        XCTAssertTrue(multiResult.ok)
        XCTAssertEqual(multiHost.clipboard, [expected.sha256])
    }

    func testCancelAndErrors() async throws {
        let root = makeFileToolsTempRoot("checksum-errors")
        let cancelHost = FakeFileToolsHost()
        let cancelled = await invoke(host: cancelHost, root: root)
        XCTAssertTrue(cancelled.ok)
        XCTAssertEqual(cancelled.message, "Cancelled")
        XCTAssertTrue(cancelHost.messages.isEmpty)
        XCTAssertTrue(cancelHost.clipboard.isEmpty)

        // Empty file still works.
        let empty = root.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        let emptyHost = FakeFileToolsHost()
        emptyHost.pickFilesResults = [[empty.path]]
        let emptyResult = await invoke(host: emptyHost, root: root)
        XCTAssertTrue(emptyResult.ok)
        XCTAssertEqual(emptyHost.clipboard.first?.count, 64)

        // Missing file reported visibly.
        let missingHost = FakeFileToolsHost()
        missingHost.pickFilesResults = [[root.appendingPathComponent("nope.bin").path]]
        let missing = await invoke(host: missingHost, root: root)
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.message?.contains("missing") == true, missing.message ?? "")
        XCTAssertEqual(missingHost.notifications.last?.1, .error)
        XCTAssertTrue(missingHost.clipboard.isEmpty)

        // Direct API errors.
        XCTAssertThrowsError(try ChecksumCore.checksums(of: root.appendingPathComponent("nope.bin")))
        XCTAssertThrowsError(try ChecksumCore.checksums(of: root)) { error in
            XCTAssertTrue(error.localizedDescription.contains("folder"), error.localizedDescription)
        }
        let unknown = await invoke(host: FakeFileToolsHost(), root: root, tool: "other")
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown checksum tool") == true)
    }
}
