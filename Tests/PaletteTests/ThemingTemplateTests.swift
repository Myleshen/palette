import Foundation
import XCTest
@testable import PaletteCore
import PalettePlatform

/// Templates carry the built-in content, so these pin the refactor to the
/// pre-template renderer byte for byte, then exercise user edits.
final class ThemingTemplateTests: XCTestCase {
    private let palette = PalettePalette(theme: .defaultDark)
    private let metadata = PaletteMetadata(
        source: "theme",
        theme: "Default Dark",
        appearance: "dark",
        themeID: "default-dark",
        generatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    private var goldenDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/theming-golden", isDirectory: true)
    }

    private var templateTargets: [ThemingTarget] {
        ThemingTarget.allCases.filter { ThemingTemplates.fileName(for: $0) != nil }
    }

    private func golden(_ target: ThemingTarget) throws -> String {
        try String(
            contentsOf: goldenDirectory.appendingPathComponent(target.fileName),
            encoding: .utf8
        )
    }

    private func render(
        _ target: ThemingTarget,
        palette: PalettePalette? = nil,
        in directory: URL? = nil
    ) throws -> String {
        try XCTUnwrap(
            ThemingRenderer.contents(
                for: target,
                palette: palette ?? self.palette,
                metadata: metadata,
                templatesDirectory: directory
            ),
            "\(target) rendered nothing"
        )
    }

    private func sandbox() -> PalettePaths {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-templates-\(UUID().uuidString)", isDirectory: true)
        return PalettePaths(
            home: base.path,
            configDir: base.appendingPathComponent("config", isDirectory: true),
            stateDir: base.appendingPathComponent("state", isDirectory: true),
            cacheDir: base.appendingPathComponent("cache", isDirectory: true)
        )
    }

    // MARK: - Built-in parity

    func testBuiltInTemplatesMatchGoldenOutput() throws {
        XCTAssertEqual(templateTargets.count, 10)
        for target in templateTargets {
            XCTAssertEqual(
                try render(target),
                try golden(target),
                "\(target.rawValue) drifted from the pre-template renderer"
            )
        }
    }

    func testNoPlaceholderSurvivesRendering() throws {
        for target in templateTargets {
            XCTAssertFalse(try render(target).contains("{{"), "\(target.rawValue)")
        }
    }

    // MARK: - Placeholders

    func testEveryDirectPlaceholderExistsForEveryTarget() {
        let direct = [
            "background", "foreground", "cursor", "cursor_text",
            "selection_background", "selection_foreground",
            "surface", "elevated", "border", "muted", "accent",
            "appearance", "theme_name", "theme_id", "generated_at",
        ] + (0..<16).map { "ansi\($0)" }
        for target in templateTargets {
            let values = ThemingRenderer.templateValues(
                for: target, palette: palette, metadata: metadata
            )
            for token in direct {
                XCTAssertNotNil(values[token], "\(target.rawValue) is missing \(token)")
            }
            // Contrast-corrected chips are shared by bat, delta, nvim and yazi.
            for token in (0..<16).map({ "chip_text_ansi\($0)" }) + ["chip_text_muted"] {
                XCTAssertNotNil(values[token], "\(target.rawValue) is missing \(token)")
            }
        }
    }

    func testSubstitutionReplacesEveryTokenForEveryTarget() throws {
        for target in templateTargets {
            let values = ThemingRenderer.templateValues(
                for: target, palette: palette, metadata: metadata
            )
            let keys = values.keys.sorted()
            let template = keys.map { "{{\($0)}}" }.joined(separator: "|")
            let expected = keys.compactMap { values[$0] }.joined(separator: "|")
            XCTAssertEqual(
                try ThemingTemplates.substitute(template, values: values, file: "test"),
                expected,
                target.rawValue
            )
        }
    }

    func testFishPlaceholdersDropTheHash() {
        let values = ThemingRenderer.templateValues(
            for: .fish, palette: palette, metadata: metadata
        )
        XCTAssertEqual(values["background"], String(palette.background.dropFirst()))
        XCTAssertEqual(values["ansi4"], String(palette.ansi[4].dropFirst()))
        XCTAssertEqual(values["appearance"], "dark")
    }

    func testUnknownTokenNamesTokenAndFile() {
        XCTAssertThrowsError(
            try ThemingTemplates.substitute("x {{bogus}} y", values: [:], file: "kitty.conf")
        ) { error in
            XCTAssertEqual(
                error as? ThemingTemplateError,
                .unknownToken("bogus", file: "kitty.conf")
            )
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("bogus"), message)
            XCTAssertTrue(message.contains("kitty.conf"), message)
        }
    }

    /// Default Dark reuses a hex for several roles (foreground and ANSI 15, for
    /// example), which can hide a swapped token. Every role is unique here.
    func testDensePaletteMapsEachRoleToItsOwnToken() throws {
        let dense = PalettePalette(
            name: "Dense",
            appearance: "dark",
            background: "#010101",
            foreground: "#020202",
            cursor: "#030303",
            cursorText: "#040404",
            selectionBackground: "#050505",
            selectionForeground: "#060606",
            surface: "#070707",
            elevated: "#080808",
            border: "#090909",
            muted: "#0a0a0a",
            ansi: (0..<16).map { String(format: "#%02x%02x%02x", 0x40 + $0, 0x50 + $0, 0x60 + $0) }
        )
        let kitty = try render(.kitty, palette: dense)
        XCTAssertTrue(kitty.contains("background            \(dense.background)"))
        XCTAssertTrue(kitty.contains("foreground            \(dense.foreground)"))
        XCTAssertTrue(kitty.contains("cursor                \(dense.cursor)"))
        XCTAssertTrue(kitty.contains("cursor_text_color     \(dense.cursorText)"))
        XCTAssertTrue(kitty.contains("selection_background  \(dense.selectionBackground)"))
        XCTAssertTrue(kitty.contains("selection_foreground  \(dense.selectionForeground)"))
        for index in 0..<16 {
            XCTAssertTrue(kitty.contains("color\(index)              \(dense.ansi[index])"), "color\(index)")
        }

        let ghostty = try render(.ghostty, palette: dense)
        XCTAssertTrue(ghostty.contains("background = \(dense.background)"))
        XCTAssertTrue(ghostty.contains("palette = 15=\(dense.ansi[15])"))

        let zellij = try render(.zellij, palette: dense)
        XCTAssertTrue(zellij.contains("fg \"\(dense.foreground)\""))
        XCTAssertTrue(zellij.contains("bg \"\(dense.background)\""))
        XCTAssertTrue(zellij.contains("black \"\(dense.ansi[0])\""))
        XCTAssertTrue(zellij.contains("white \"\(dense.ansi[7])\""))
        XCTAssertTrue(zellij.contains("orange \"\(dense.ansi[3])\""))
        XCTAssertTrue(zellij.contains("gray \"\(dense.muted)\""))

        let nvim = try render(.nvim, palette: dense)
        XCTAssertTrue(nvim.contains("bg = \"\(dense.background)\", fg = \"\(dense.foreground)\""))
        XCTAssertTrue(nvim.contains("surface = \"\(dense.surface)\", elevated = \"\(dense.elevated)\""))
        XCTAssertTrue(nvim.contains("border = \"\(dense.border)\", muted = \"\(dense.muted)\""))
        XCTAssertTrue(nvim.contains("cursor = \"\(dense.cursor)\", cursorText = \"\(dense.cursorText)\""))

        let fish = try render(.fish, palette: dense)
        XCTAssertTrue(fish.contains("set -g fish_color_normal \(String(dense.foreground.dropFirst()))"))
        XCTAssertTrue(fish.contains("set -g fish_color_git \(String(dense.ansi[2].dropFirst()))"))
        XCTAssertTrue(fish.contains(
            "set -g fish_color_search_match \(String(dense.selectionForeground.dropFirst())) --background=\(String(dense.selectionBackground.dropFirst()))"
        ))
        XCTAssertFalse(fish.contains("fish_color_search_match \(String(dense.selectionForeground.dropFirst())) --background=\(String(dense.elevated.dropFirst()))"))

        let delta = try render(.delta, palette: dense)
        XCTAssertTrue(delta.contains("minus-style = syntax \"\(dense.background)\""))
        XCTAssertTrue(delta.contains("line-numbers-minus-style = \"\(dense.ansi[1])\""))
        XCTAssertTrue(delta.contains("hunk-header-decoration-style = \"\(dense.border)\""))

        let bat = try render(.bat, palette: dense)
        XCTAssertTrue(bat.contains("<key>selectionBackground</key>\n    <string>\(dense.selectionBackground)</string>"))
        XCTAssertTrue(bat.contains("<key>selectionForeground</key>\n    <string>\(dense.selectionForeground)</string>"))

        let btop = try render(.btop, palette: dense)
        XCTAssertTrue(btop.contains("theme[selected_bg]=\"\(dense.selectionBackground)\""))
        XCTAssertTrue(btop.contains("theme[proc_misc]=\"\(dense.ansi[6])\""))
        XCTAssertTrue(btop.contains("theme[div_line]=\"\(dense.border)\""))

        let yazi = try render(.yazi, palette: dense)
        XCTAssertTrue(yazi.contains("cwd = { fg = \"\(dense.ansi[4])\" }"))
        XCTAssertTrue(
            yazi.contains("current = { fg = \"\(dense.selectionForeground)\", bg = \"\(dense.selectionBackground)\" }")
        )
        XCTAssertTrue(yazi.contains("border_style = { fg = \"\(dense.border)\" }"))
    }

    // MARK: - Missing template falls back

    func testMissingTemplateFallsBackToBuiltIn() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-templates-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for target in templateTargets {
            XCTAssertEqual(try render(target, in: directory), try golden(target), target.rawValue)
        }
    }

    // MARK: - File lifecycle

    func testSeedingNeverOverwritesAnExistingTemplate() throws {
        let paths = sandbox()
        let created = try ThemingTemplates.writeMissing(to: paths.templatesDir)
        XCTAssertEqual(created.count, 10)
        let kitty = paths.templatesDir.appendingPathComponent("kitty.conf")
        try "custom {{background}}\n".write(to: kitty, atomically: true, encoding: .utf8)

        let again = try ThemingTemplates.writeMissing(to: paths.templatesDir)
        XCTAssertTrue(again.isEmpty)
        XCTAssertEqual(
            try String(contentsOf: kitty, encoding: .utf8),
            "custom {{background}}\n"
        )
    }

    func testResetRestoresEveryBuiltIn() throws {
        let paths = sandbox()
        try ThemingTemplates.writeMissing(to: paths.templatesDir)
        for target in templateTargets {
            let name = try XCTUnwrap(ThemingTemplates.fileName(for: target))
            try "edited\n".write(
                to: paths.templatesDir.appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

        let restored = try ThemingTemplates.resetAll(to: paths.templatesDir)
        XCTAssertEqual(Set(restored), Set(templateTargets.compactMap { ThemingTemplates.fileName(for: $0) }))
        for target in templateTargets {
            let name = try XCTUnwrap(ThemingTemplates.fileName(for: target))
            let builtIn = try XCTUnwrap(ThemingTemplates.builtIn(for: target))
            XCTAssertEqual(
                try String(contentsOf: paths.templatesDir.appendingPathComponent(name), encoding: .utf8),
                ThemingTemplates.normalized(builtIn),
                name
            )
        }
    }

    // MARK: - Apply with a user template

    @MainActor
    func testEditedTemplateSurvivesApplyAndColoursStayLive() async throws {
        let paths = sandbox()
        let engine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            reloadsEnabled: false
        )
        var config = ThemingConfig(enabled: true, theme: "default-dark", targets: ["kitty"])
        _ = await engine.apply(config)

        let template = paths.templatesDir.appendingPathComponent("kitty.conf")
        var edited = try String(contentsOf: template, encoding: .utf8)
        edited += "font_size 15\n"
        try edited.write(to: template, atomically: true, encoding: .utf8)

        _ = await engine.apply(config)
        let generated = paths.themeDir.appendingPathComponent("kitty.conf")
        var rendered = try String(contentsOf: generated, encoding: .utf8)
        XCTAssertTrue(rendered.contains("font_size 15"), "the edit did not survive")
        XCTAssertTrue(rendered.contains("background            #1e1e2e"))

        config.theme = "default-light"
        _ = await engine.apply(config)
        rendered = try String(contentsOf: generated, encoding: .utf8)
        XCTAssertTrue(rendered.contains("font_size 15"), "the edit did not survive a colour change")
        XCTAssertTrue(rendered.contains("background            #ffffff"), rendered)
        XCTAssertFalse(rendered.contains("background            #1e1e2e"), rendered)
    }

    @MainActor
    func testInvalidTemplateIsRejectedAndKeepsThePreviousFile() async throws {
        let paths = sandbox()
        let engine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            reloadsEnabled: false
        )
        let config = ThemingConfig(enabled: true, theme: "default-dark", targets: ["zellij"])
        _ = await engine.apply(config)

        let generated = paths.themeDir.appendingPathComponent("zellij.kdl")
        let before = try String(contentsOf: generated, encoding: .utf8)
        let template = paths.templatesDir.appendingPathComponent("zellij-theme.kdl")
        var broken = try String(contentsOf: template, encoding: .utf8)
        XCTAssertTrue(broken.hasSuffix("    }\n}\n"), broken.suffix(20).description)
        broken = String(broken.dropLast(2)) // delete the outer closing brace
        try broken.write(to: template, atomically: true, encoding: .utf8)

        let result = await engine.apply(config)
        XCTAssertNotNil(result.error)
        XCTAssertTrue(result.status.contains("zellij"), result.status)
        XCTAssertTrue(result.status.contains("zellij-theme.kdl"), result.status)
        XCTAssertEqual(try String(contentsOf: generated, encoding: .utf8), before)
        let note = result.targets.first { $0.id == "zellij" }?.note ?? ""
        XCTAssertTrue(note.contains("zellij-theme.kdl"), note)
        XCTAssertTrue(note.contains("unbalanced braces"), note)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: paths.themeDir.appendingPathComponent("previous/zellij.kdl").path),
            "a rejected template must not advance the Revert snapshot"
        )
    }

    func testUneditedSeededTemplateUpgradesWhenBuiltInChanges() throws {
        let paths = sandbox()
        _ = try ThemingTemplates.writeMissing(to: paths.templatesDir)
        let nvim = paths.templatesDir.appendingPathComponent("nvim.lua")
        let builtin = try String(contentsOf: nvim, encoding: .utf8)
        // Pretend this copy was seeded by an older built-in: same recorded
        // hash, different content.
        let stale = builtin.replacingOccurrences(of: "palette_colours", with: "palette_colours_old")
        try stale.write(to: nvim, atomically: true, encoding: .utf8)
        let manifestURL = paths.templatesDir.appendingPathComponent(ThemingTemplates.manifestName)
        let manifest = [ThemingTemplates.fileName(for: .nvim)!: ThemingTemplates.digest(stale)]
        try JSONEncoder().encode(manifest).write(to: manifestURL)

        _ = try ThemingTemplates.writeMissing(to: paths.templatesDir)
        XCTAssertEqual(try String(contentsOf: nvim, encoding: .utf8), builtin)
    }

    func testLegacyNvimSnapTemplateIsUpgradedButEditedOneIsKept() throws {
        let paths = sandbox()
        try FileManager.default.createDirectory(at: paths.templatesDir, withIntermediateDirectories: true)
        let nvim = paths.templatesDir.appendingPathComponent("nvim.lua")
        let legacy = ThemingTemplates.builtIn(for: .nvim)!
            .replacingOccurrences(of: "local allowed = {}", with: "local allowed = {}\n  local legacy = true -- for _, hex in ipairs(p.ansi) do allowed")
        try legacy.write(to: nvim, atomically: true, encoding: .utf8)
        _ = try ThemingTemplates.writeMissing(to: paths.templatesDir)
        XCTAssertTrue(try String(contentsOf: nvim, encoding: .utf8).contains("palette_colours"))

        let custom = "-- my own handler\n" + ThemingTemplates.builtIn(for: .nvim)!
        try custom.write(to: nvim, atomically: true, encoding: .utf8)
        _ = try ThemingTemplates.writeMissing(to: paths.templatesDir)
        XCTAssertEqual(try String(contentsOf: nvim, encoding: .utf8), custom)
    }

    func testNvimTemplateSnapAllowsEveryPaletteRole() throws {
        let template = try XCTUnwrap(ThemingTemplates.builtIn(for: .nvim))
        XCTAssertTrue(template.contains("for _, hex in pairs(p) do"))
        XCTAssertTrue(template.contains("palette_colours"))
        let snap = try XCTUnwrap(template.range(of: "palette_colours"))
        XCTAssertLessThan(snap.lowerBound, template.range(of: "local allowed")!.lowerBound)
    }
}
