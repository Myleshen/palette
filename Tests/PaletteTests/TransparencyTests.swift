import TOMLKit
import XCTest
import PaletteCore
import PalettePlatform

final class TransparencyDetectionTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-transparency-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ text: String, to relativePath: String) throws {
        let url = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func detect() -> TransparencyProfile {
        TransparencyDetection.detect(home: home.path)
    }

    func testKittyOpacityOnlyStripsTheTerminal() throws {
        try write("font_size 14\nbackground_opacity 0.6\n", to: ".config/kitty/kitty.conf")
        let result = detect()
        XCTAssertEqual(result.kittyOpacity, 0.6)
        XCTAssertTrue(result.isTransparent)
        XCTAssertTrue(result.stripsInTerminal)
        XCTAssertFalse(result.stripsInNeovide, "kitty's opacity must not strip Neovide's background")
        XCTAssertEqual(result.blendOpacity, 0.6)
        XCTAssertEqual(result.reason, "kitty 0.6")
    }

    func testKittyOpacityOneAndAbsentAreOpaque() throws {
        try write("background_opacity 1.0\n", to: ".config/kitty/kitty.conf")
        XCTAssertFalse(detect().isTransparent)
        XCTAssertNil(detect().blendOpacity)

        try write("font_size 14\n", to: ".config/kitty/kitty.conf")
        XCTAssertFalse(detect().isTransparent)
    }

    func testKittyLastValueWinsAndCommentsAreIgnored() throws {
        try write("# background_opacity 0.5\nbackground_opacity 0.6\nbackground_opacity 1\n",
                  to: ".config/kitty/kitty.conf")
        XCTAssertFalse(detect().isTransparent)

        try write("background_opacity=0.7  # dim\n", to: ".config/kitty/kitty.conf")
        let result = detect()
        XCTAssertEqual(result.kittyOpacity, 0.7)
        XCTAssertTrue(result.isTransparent)
        XCTAssertEqual(result.reason, "kitty 0.7")
    }

    func testQuickAccessTerminalCounts() throws {
        try write("background_opacity 0.7\n", to: ".config/kitty/quick-access-terminal.conf")
        let result = detect()
        XCTAssertTrue(result.isTransparent)
        XCTAssertEqual(result.kittyOpacity, 0.7)
        XCTAssertEqual(result.reason, "kitty 0.7")
    }

    func testGhosttyOpacityStripsOnlyTheTerminal() throws {
        try write("background-opacity = 0.8\n", to: ".config/ghostty/config")
        let result = detect()
        XCTAssertTrue(result.isTransparent)
        XCTAssertTrue(result.stripsInTerminal)
        XCTAssertFalse(result.stripsInNeovide)
        XCTAssertEqual(result.ghosttyOpacity, 0.8)
        XCTAssertEqual(result.reason, "ghostty 0.8")

        try write("background-opacity = 1\n", to: ".config/ghostty/config")
        XCTAssertFalse(detect().isTransparent)
    }

    func testNeovideWindowAndNormalOpacityAreSeparate() throws {
        try write(
            "vim.g.neovide_normal_opacity = 0.6\n",
            to: ".config/nvim/lua/plugins/ui.lua"
        )
        let normalOnly = detect()
        XCTAssertEqual(normalOnly.neovideNormalOpacity, 0.6)
        XCTAssertNil(normalOnly.neovideOpacity)
        XCTAssertTrue(normalOnly.isTransparent)
        XCTAssertFalse(normalOnly.stripsInNeovide, "normal opacity keeps Normal's bg for Neovide to blend")
        XCTAssertFalse(normalOnly.stripsInTerminal)
        XCTAssertEqual(normalOnly.blendOpacity, 0.6)
        XCTAssertTrue(normalOnly.reason.contains("normal_opacity 0.6"))

        try write("vim.g.neovide_opacity = 0.9\n", to: ".config/nvim/lua/settings.lua")
        let both = detect()
        XCTAssertEqual(both.neovideNormalOpacity, 0.6)
        XCTAssertEqual(both.neovideOpacity, 0.9)
        XCTAssertTrue(both.stripsInNeovide, "whole-window opacity strips panels")
        XCTAssertEqual(both.blendOpacity, 0.6, "the lowest active opacity is the most demanding blend")
        XCTAssertTrue(both.reason.contains("neovide opacity 0.9"))
    }

    func testNeovideNormalOpacityOneIsOpaque() throws {
        try write(
            "vim.g.neovide_opacity = 1.0\nvim.g.neovide_normal_opacity = 1\n",
            to: ".config/nvim/lua/init.lua"
        )
        XCTAssertFalse(detect().isTransparent)
    }

    func testHostsCombineAndTakeTheLowestOpacity() throws {
        try write("background_opacity 0.6\n", to: ".config/kitty/kitty.conf")
        try write("vim.g.neovide_opacity = 1.0\nvim.g.neovide_normal_opacity = 0.75\n",
                  to: ".config/nvim/lua/config/options.lua")
        let result = detect()
        XCTAssertEqual(result.kittyOpacity, 0.6)
        XCTAssertEqual(result.neovideNormalOpacity, 0.75)
        XCTAssertTrue(result.stripsInTerminal)
        XCTAssertFalse(result.stripsInNeovide)
        XCTAssertEqual(result.blendOpacity, 0.6)
        XCTAssertTrue(result.reason.contains("kitty 0.6"))
        XCTAssertTrue(result.reason.contains("normal_opacity 0.75"))
    }

    func testMissingAndUnreadableFilesAreOpaque() throws {
        XCTAssertFalse(detect().isTransparent)

        try write("background_opacity 0.6\n", to: ".config/kitty/kitty.conf")
        let url = home.appendingPathComponent(".config/kitty/kitty.conf")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        XCTAssertFalse(detect().isTransparent)
    }
}

final class TransparencyRenderTests: XCTestCase {
    private let palette = PalettePalette(theme: .defaultDark)

    private func nvim(
        transparent: Bool = false,
        terminalTransparent: Bool? = nil,
        neovideTransparent: Bool? = nil
    ) throws -> String {
        try XCTUnwrap(ThemingRenderer.contents(
            for: .nvim,
            palette: palette,
            metadata: PaletteMetadata(
                source: "theme",
                theme: "Default Dark",
                appearance: "dark",
                generatedAt: Date(timeIntervalSince1970: 0),
                transparentBackgrounds: transparent,
                terminalTransparent: terminalTransparent,
                neovideTransparent: neovideTransparent
            )
        ))
    }

    private func table(_ text: String, named name: String) -> String {
        let marker = "local \(name) = {"
        guard let start = text.range(of: marker) else { return "" }
        guard let end = text.range(of: "\n}", range: start.upperBound..<text.endIndex) else { return "" }
        return String(text[start.lowerBound..<end.upperBound])
    }

    func testTransparentNvimDropsNormalBackground() throws {
        let text = try nvim(transparent: true)
        XCTAssertTrue(text.contains("  Normal = { fg = p.fg },\n  NormalNC = { fg = p.fg },"))
        XCTAssertTrue(text.contains("  NormalFloat = { fg = p.fg, bg = p.surface },"))
        XCTAssertFalse(text.contains("Normal = { fg = p.fg, bg = p.bg }"))
    }

    func testOpaqueNvimKeepsThePaletteBackground() throws {
        let text = try nvim(transparent: false)
        XCTAssertTrue(text.contains("  Normal = { fg = p.fg, bg = p.bg },"))
        XCTAssertTrue(text.contains("  NormalNC = { fg = p.fg, bg = p.bg },"))
        XCTAssertTrue(text.contains("  NormalFloat = { fg = p.fg, bg = p.surface },"))
    }

    /// Kitty/Ghostty transparency must not strip Neovide: one shared file
    /// picks the table at runtime on vim.g.neovide.
    func testTerminalTransparencyOnlyKeepsNormalBackgroundUnderNeovide() throws {
        let text = try nvim(terminalTransparent: true, neovideTransparent: false)
        XCTAssertTrue(text.contains("local groups = vim.g.neovide and opaque_groups or transparent_groups"), text)

        let opaque = table(text, named: "opaque_groups")
        let transparent = table(text, named: "transparent_groups")
        XCTAssertTrue(opaque.contains("Normal = { fg = p.fg, bg = p.bg }"), opaque)
        XCTAssertTrue(opaque.contains("LineNr = { fg = p.muted, bg = p.bg }"), opaque)
        XCTAssertFalse(transparent.contains("Normal = { fg = p.fg, bg = p.bg }"), transparent)
        XCTAssertTrue(transparent.contains("Normal = { fg = p.fg }"), transparent)
    }

    /// Neovide whole-window opacity strips only Neovide, not a terminal that
    /// shares the same generated file.
    func testNeovideOpacityOnlyStripsUnderNeovide() throws {
        let text = try nvim(terminalTransparent: false, neovideTransparent: true)
        XCTAssertTrue(text.contains("local groups = vim.g.neovide and transparent_groups or opaque_groups"), text)
        XCTAssertTrue(table(text, named: "opaque_groups").contains("Normal = { fg = p.fg, bg = p.bg }"))
        XCTAssertTrue(table(text, named: "transparent_groups").contains("Normal = { fg = p.fg }"))
    }

    func testNeovideNormalOpacityAloneLeavesTheTableOpaque() throws {
        let text = try nvim(terminalTransparent: false, neovideTransparent: false)
        XCTAssertFalse(text.contains("transparent_groups"))
        XCTAssertTrue(text.contains("  Normal = { fg = p.fg, bg = p.bg },"))
    }

    func testTransparentConfigRoundTrip() throws {
        for value in ThemingTransparency.allCases {
            let rendered = ThemingConfig(transparent: value).render()
            XCTAssertTrue(rendered.contains("transparent = \"\(value.rawValue)\""))
            let table = try XCTUnwrap(try TOMLTable(string: rendered).table("theming"))
            XCTAssertEqual(ThemingConfig.parse(table).transparent, value)
        }

        let invalid = try TOMLTable(string: "transparent = \"sometimes\"")
        XCTAssertEqual(ThemingConfig.parse(invalid).transparent, .auto)
        XCTAssertTrue(
            ThemingConfig.diagnostics(for: invalid).contains { $0.message.contains("transparent") }
        )
    }
}

@MainActor
final class TransparencyEngineTests: XCTestCase {
    private func makePaths() -> PalettePaths {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-transparency-engine-\(UUID().uuidString)", isDirectory: true)
        return PalettePaths(
            home: base.path,
            configDir: base.appendingPathComponent("config", isDirectory: true),
            stateDir: base.appendingPathComponent("state", isDirectory: true),
            cacheDir: base.appendingPathComponent("cache", isDirectory: true)
        )
    }

    private func write(_ text: String, to relativePath: String, paths: PalettePaths) throws {
        let url = URL(fileURLWithPath: paths.home).appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeKitty(_ paths: PalettePaths, opacity: String) throws {
        try write("background_opacity \(opacity)\n", to: ".config/kitty/kitty.conf", paths: paths)
    }

    private func nvimFile(_ paths: PalettePaths) throws -> String {
        try String(contentsOf: paths.themeDir.appendingPathComponent("nvim.lua"), encoding: .utf8)
    }

    private func table(_ text: String, named name: String) -> String {
        let marker = "local \(name) = {"
        guard let start = text.range(of: marker),
              let end = text.range(of: "\n}", range: start.upperBound..<text.endIndex) else { return "" }
        return String(text[start.lowerBound..<end.upperBound])
    }

    func testEngineAutoKittyStripsTerminalButKeepsNeovideNormalBackground() async throws {
        let paths = makePaths()
        try writeKitty(paths, opacity: "0.6")
        let engine = ThemingEngine(paths: paths, themesDirectory: paths.themesDir, reloadsEnabled: false)

        let result = await engine.apply(
            ThemingConfig(enabled: true, theme: "default-dark", targets: ["nvim"])
        )

        let text = try nvimFile(paths)
        XCTAssertTrue(text.contains("local groups = vim.g.neovide and opaque_groups or transparent_groups"), text)
        XCTAssertTrue(table(text, named: "opaque_groups").contains("Normal = { fg = p.fg, bg = p.bg }"))
        XCTAssertTrue(table(text, named: "transparent_groups").contains("Normal = { fg = p.fg }"))
        XCTAssertTrue(result.notices.contains("nvim: transparent background (kitty 0.6)"))
    }

    func testEngineNeovideNormalOpacityKeepsTheBackground() async throws {
        let paths = makePaths()
        try write(
            "vim.g.neovide_opacity = 1.0\nvim.g.neovide_normal_opacity = 0.6\n",
            to: ".config/nvim/lua/config/options.lua",
            paths: paths
        )
        let engine = ThemingEngine(paths: paths, themesDirectory: paths.themesDir, reloadsEnabled: false)

        let result = await engine.apply(
            ThemingConfig(enabled: true, theme: "default-dark", targets: ["nvim"])
        )

        let text = try nvimFile(paths)
        XCTAssertFalse(text.contains("transparent_groups"))
        XCTAssertTrue(text.contains("  Normal = { fg = p.fg, bg = p.bg },"))
        XCTAssertFalse(result.notices.contains { $0.contains("transparent background") })
        XCTAssertTrue(result.notices.contains { $0.contains("palette background kept") })
    }

    func testEngineNeovideWholeWindowOpacityStripsOnlyNeovide() async throws {
        let paths = makePaths()
        try write(
            "vim.g.neovide_opacity = 0.85\n",
            to: ".config/nvim/lua/init.lua",
            paths: paths
        )
        let engine = ThemingEngine(paths: paths, themesDirectory: paths.themesDir, reloadsEnabled: false)

        let result = await engine.apply(
            ThemingConfig(enabled: true, theme: "default-dark", targets: ["nvim"])
        )

        let text = try nvimFile(paths)
        XCTAssertTrue(text.contains("local groups = vim.g.neovide and transparent_groups or opaque_groups"), text)
        XCTAssertTrue(result.notices.contains("nvim: transparent background (neovide opacity 0.85)"))
    }

    func testEngineOffOverridesDetectedTransparency() async throws {
        let paths = makePaths()
        try writeKitty(paths, opacity: "0.6")
        let engine = ThemingEngine(paths: paths, themesDirectory: paths.themesDir, reloadsEnabled: false)

        let result = await engine.apply(
            ThemingConfig(enabled: true, theme: "default-dark", targets: ["nvim"], transparent: .off)
        )

        let text = try nvimFile(paths)
        XCTAssertTrue(text.contains("  Normal = { fg = p.fg, bg = p.bg },"))
        XCTAssertFalse(text.contains("transparent_groups"))
        XCTAssertFalse(result.notices.contains { $0.contains("transparent background") })
    }

    func testEngineOnForcesTransparencyWithoutDetection() async throws {
        let paths = makePaths()
        let engine = ThemingEngine(paths: paths, themesDirectory: paths.themesDir, reloadsEnabled: false)

        let result = await engine.apply(
            ThemingConfig(enabled: true, theme: "default-dark", targets: ["nvim"], transparent: .on)
        )

        let text = try nvimFile(paths)
        XCTAssertTrue(text.contains("  NormalNC = { fg = p.fg },"))
        XCTAssertFalse(text.contains("transparent_groups"), "forced transparency strips both hosts")
        XCTAssertTrue(result.notices.contains("nvim: transparent background (transparent = on)"))
    }
}
