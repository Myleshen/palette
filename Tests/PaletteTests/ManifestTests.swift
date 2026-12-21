import XCTest
import Foundation
import PaletteCore
import PaletteRuntime

final class ManifestTests: XCTestCase {
    func testLegacyCommandManifestParses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-manifest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("provider.toml")
        try """
        id = "hello"
        name = "Hello Provider"
        trigger = "hello"
        engine = "command"
        command = ["/usr/bin/env", "python3", "main.py"]
        icon = "hand.wave"
        keywords = ["greeting"]
        priority = 12
        timeout_ms = 3000
        idle_timeout_s = 60
        """.write(to: url, atomically: true, encoding: .utf8)

        var diagnostics: [Diagnostic] = []
        let manifest = ManifestLoader.parse(url: url, diagnostics: &diagnostics)
        XCTAssertNotNil(manifest)
        XCTAssertEqual(manifest?.id, "hello")
        XCTAssertEqual(manifest?.trigger, "hello")
        XCTAssertEqual(manifest?.command, ["/usr/bin/env", "python3", "main.py"])
        XCTAssertEqual(manifest?.icon, "hand.wave")
        XCTAssertEqual(manifest?.keywords, ["greeting"])
        XCTAssertEqual(manifest?.priority, 12)
        XCTAssertEqual(manifest?.timeoutMs, 3000)
        XCTAssertEqual(manifest?.idleTimeoutS, 60)
        XCTAssertTrue(diagnostics.isEmpty)
    }

    func testPathsEngineManifestIsRejectedWithMigrationDiagnostic() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-manifest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("provider.toml")
        try """
        id = "neo"
        name = "Neovide Directories"
        trigger = "neo"
        engine = "paths"
        kind = "directories"
        scope = "projects"
        open_with = "neovide"
        priority = 60
        """.write(to: url, atomically: true, encoding: .utf8)

        var diagnostics: [Diagnostic] = []
        XCTAssertNil(ManifestLoader.parse(url: url, diagnostics: &diagnostics))
        XCTAssertTrue(
            diagnostics.contains { $0.level == .error && $0.message.contains("files plugins") },
            "expected migration diagnostic, got \(diagnostics.map(\.message))"
        )
    }

    func testInvalidManifestReportsDiagnostic() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-manifest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("provider.toml")
        try """
        id = "Broken ID"
        command = ["echo"]
        """.write(to: url, atomically: true, encoding: .utf8)

        var diagnostics: [Diagnostic] = []
        XCTAssertNil(ManifestLoader.parse(url: url, diagnostics: &diagnostics))
        XCTAssertFalse(diagnostics.isEmpty)
    }
}
