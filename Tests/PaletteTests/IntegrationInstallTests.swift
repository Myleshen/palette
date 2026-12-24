import Foundation
import XCTest
import PaletteCore
import PalettePlatform

@MainActor
final class IntegrationInstallTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let home: String
        let themeDir: URL
        let resources: URL
        let includes: ThemingIncludes
    }

    private var fileManager: FileManager { .default }

    private var bundledThemes: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Themes", isDirectory: true)
    }

    private func makeFixture(includeJar: Bool = true) throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-integrations-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let themeDir = root.appendingPathComponent("theme", isDirectory: true)
        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: themeDir, withIntermediateDirectories: true)
        if includeJar {
            let jar = resources.appendingPathComponent("Integrations/intellij/palette-theme-sync.jar")
            try fileManager.createDirectory(at: jar.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fake-palette-theme-sync-jar".utf8).write(to: jar)
        }
        let includes = ThemingIncludes(
            home: home.path,
            themeDir: themeDir,
            resources: resources,
            executablePath: "/usr/bin/true"
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return Fixture(
            root: root,
            home: home.path,
            themeDir: themeDir,
            resources: resources,
            includes: includes
        )
    }

    private func metadata(
        appearance: String = "dark",
        theme: String = "Default Dark"
    ) -> PaletteMetadata {
        PaletteMetadata(
            source: "theme",
            theme: theme,
            appearance: appearance,
            generatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func writeRenderedTheme(
        _ target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata,
        into themeDir: URL
    ) throws {
        try fileManager.createDirectory(at: themeDir, withIntermediateDirectories: true)
        for file in try ThemingRenderer.generatedFiles(for: target, palette: palette, metadata: metadata) {
            try file.contents.write(
                to: themeDir.appendingPathComponent(file.name),
                atomically: true,
                encoding: .utf8
            )
        }
    }

    private func write(_ text: String, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOfFile: path, encoding: .utf8)
    }

    private func inode(_ path: String) throws -> NSNumber {
        let attributes = try fileManager.attributesOfItem(atPath: path)
        return try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber, "no inode for \(path)")
    }

    private func modificationDate(_ path: String) throws -> Date {
        let attributes = try fileManager.attributesOfItem(atPath: path)
        return try XCTUnwrap(attributes[.modificationDate] as? Date, "no mtime for \(path)")
    }

    private func strippingComments(_ text: String) -> String {
        enum State { case normal, string, lineComment, blockComment }
        var state = State.normal
        var escaped = false
        var result = ""
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            switch state {
            case .normal:
                if char == "\"" {
                    state = .string
                    result.append(char)
                    index += 1
                } else if char == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                    state = .lineComment
                    index += 2
                } else if char == "/", index + 1 < chars.count, chars[index + 1] == "*" {
                    state = .blockComment
                    index += 2
                } else {
                    result.append(char)
                    index += 1
                }
            case .string:
                result.append(char)
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    state = .normal
                }
                index += 1
            case .lineComment:
                if char == "\n" {
                    state = .normal
                    result.append(char)
                }
                index += 1
            case .blockComment:
                if char == "*", index + 1 < chars.count, chars[index + 1] == "/" {
                    state = .normal
                    index += 2
                } else {
                    index += 1
                }
            }
        }
        return result
    }

    private func parsedJSON(_ path: String) throws -> [String: Any] {
        let text = try read(path)
        let value = try JSONSerialization.jsonObject(with: Data(strippingComments(text).utf8))
        return try XCTUnwrap(value as? [String: Any], "\(path) is not a JSON object")
    }

    // MARK: - VS Code

    func testVSCodeInstallWritesExtensionThemesSettingsAndRemovesExtensionOnly() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let darkMetadata = metadata()
        try writeRenderedTheme(.vscode, palette: palette, metadata: darkMetadata, into: fixture.themeDir)
        let settingsPath = fixture.home + "/Library/Application Support/Code/User/settings.json"
        try write("{\n  // keep this comment\n  \"editor.fontSize\": 13\n}\n", to: settingsPath)

        let before = fixture.includes.status(for: .vscode)
        XCTAssertTrue(before.available)
        XCTAssertFalse(before.installed)
        XCTAssertTrue(before.note.contains("Not installed"), before.note)

        let first = fixture.includes.install(.vscode, palette: palette, metadata: darkMetadata)
        XCTAssertNil(first.error)
        XCTAssertEqual(first.action, .installed)

        let extensionDir = fixture.home + "/.vscode/extensions/palette.palette-theme-1.0.0"
        let manifest = try parsedJSON(extensionDir + "/package.json")
        let contributes = try XCTUnwrap(manifest["contributes"] as? [String: Any])
        let themes = try XCTUnwrap(contributes["themes"] as? [[String: Any]])
        XCTAssertEqual(themes.count, 2)
        XCTAssertEqual(themes.compactMap { $0["uiTheme"] as? String }, ["vs-dark", "vs"])
        for entry in themes {
            XCTAssertEqual(entry["_watch"] as? Bool, true, "\(entry)")
            let path = try XCTUnwrap(entry["path"] as? String)
            XCTAssertTrue(path.hasPrefix("./themes/"), path)
            XCTAssertTrue(fileManager.fileExists(atPath: extensionDir + "/" + path.dropFirst(2)))
        }

        let darkPath = extensionDir + "/themes/palette-dark.json"
        let lightPath = extensionDir + "/themes/palette-light.json"
        let generated = try read(fixture.themeDir.appendingPathComponent("vscode.json").path)
        XCTAssertEqual(try read(darkPath), generated)
        XCTAssertEqual(try read(lightPath), generated)
        XCTAssertEqual(try parsedJSON(darkPath)["type"] as? String, "dark")

        let settingsText = try read(settingsPath)
        XCTAssertTrue(settingsText.contains("// keep this comment"))
        let settings = try parsedJSON(settingsPath)
        XCTAssertEqual(settings["workbench.colorTheme"] as? String, "Palette Dark")
        XCTAssertEqual(settings["editor.fontSize"] as? Int, 13)

        let after = fixture.includes.status(for: .vscode)
        XCTAssertTrue(after.available)
        XCTAssertTrue(after.installed)

        let same = fixture.includes.install(.vscode, palette: palette, metadata: darkMetadata)
        XCTAssertNil(same.error)
        XCTAssertEqual(same.action, .unchanged)

        // VS Code watches the active theme file for UPDATED events, so a second
        // apply with different bytes must rewrite the same inode.
        let darkInode = try inode(darkPath)
        let lightInode = try inode(lightPath)
        let lightPalette = PalettePalette(theme: .defaultLight)
        let lightMetadata = metadata(appearance: "light", theme: "Default Light")
        try writeRenderedTheme(.vscode, palette: lightPalette, metadata: lightMetadata, into: fixture.themeDir)
        let second = fixture.includes.install(.vscode, palette: lightPalette, metadata: lightMetadata)
        XCTAssertNil(second.error)
        XCTAssertEqual(second.action, .installed)
        XCTAssertEqual(try inode(darkPath), darkInode)
        XCTAssertEqual(try inode(lightPath), lightInode)
        let updatedGenerated = try read(fixture.themeDir.appendingPathComponent("vscode.json").path)
        XCTAssertNotEqual(updatedGenerated, generated)
        XCTAssertEqual(try read(darkPath), updatedGenerated)
        XCTAssertEqual(try parsedJSON(darkPath)["type"] as? String, "light")
        let updatedSettingsText = try read(settingsPath)
        XCTAssertTrue(updatedSettingsText.contains("// keep this comment"))
        XCTAssertEqual(try parsedJSON(settingsPath)["workbench.colorTheme"] as? String, "Palette Light")

        let removed = fixture.includes.remove(.vscode)
        XCTAssertNil(removed.error)
        XCTAssertEqual(removed.action, .removed)
        XCTAssertFalse(fileManager.fileExists(atPath: extensionDir))
        XCTAssertTrue(fileManager.fileExists(atPath: settingsPath))
        XCTAssertEqual(try parsedJSON(settingsPath)["workbench.colorTheme"] as? String, "Palette Light")
        XCTAssertTrue(try read(settingsPath).contains("// keep this comment"))
        XCTAssertFalse(fixture.includes.status(for: .vscode).installed)
        XCTAssertEqual(fixture.includes.remove(.vscode).action, .unchanged)
    }

    func testVSCodeThemeOnlyChangeWithSameSettingsReportsInstalled() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.vscode, palette: palette, metadata: metadata, into: fixture.themeDir)
        let settingsPath = fixture.home + "/Library/Application Support/Code/User/settings.json"
        try write("{\n  // keep\n  \"editor.fontSize\": 13\n}\n", to: settingsPath)

        let first = fixture.includes.install(.vscode, palette: palette, metadata: metadata)
        XCTAssertNil(first.error)
        XCTAssertEqual(first.action, .installed)
        XCTAssertEqual(fixture.includes.install(.vscode, palette: palette, metadata: metadata).action, .unchanged)

        var changedPalette = palette
        changedPalette.background = "#101010"
        try writeRenderedTheme(.vscode, palette: changedPalette, metadata: metadata, into: fixture.themeDir)
        let changed = fixture.includes.install(.vscode, palette: changedPalette, metadata: metadata)
        XCTAssertNil(changed.error)
        XCTAssertEqual(changed.action, .installed, "theme JSON changes must count even when settings stay the same")
        let extensionDir = fixture.home + "/.vscode/extensions/palette.palette-theme-1.0.0"
        XCTAssertTrue(try read(extensionDir + "/themes/palette-dark.json").contains("#101010"))
        XCTAssertTrue(try read(extensionDir + "/themes/palette-light.json").contains("#101010"))
        XCTAssertEqual(try parsedJSON(settingsPath)["workbench.colorTheme"] as? String, "Palette Dark")
        XCTAssertTrue(try read(settingsPath).contains("// keep"))
    }

    func testVSCodeInvalidSettingsFailsWithoutWritingExtensionFiles() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.vscode, palette: palette, metadata: metadata, into: fixture.themeDir)
        let settingsPath = fixture.home + "/Library/Application Support/Code/User/settings.json"
        let invalid = "{ \"workbench.colorTheme\": "
        try write(invalid, to: settingsPath)

        let outcome = fixture.includes.install(.vscode, palette: palette, metadata: metadata)
        XCTAssertEqual(outcome.action, .failed)
        XCTAssertTrue(try XCTUnwrap(outcome.error).contains("Could not update"), outcome.error ?? "")
        let extensionDir = fixture.home + "/.vscode/extensions/palette.palette-theme-1.0.0"
        XCTAssertFalse(fileManager.fileExists(atPath: extensionDir))
        XCTAssertEqual(try read(settingsPath), invalid)
    }

    // MARK: - Zed

    func testZedInstallWritesThemeAndSelectsItPreservingComments() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.zed, palette: palette, metadata: metadata, into: fixture.themeDir)
        let settingsPath = fixture.home + "/.config/zed/settings.json"
        try write("{\n  // user comment\n  \"vim_mode\": true\n}\n", to: settingsPath)

        let before = fixture.includes.status(for: .zed)
        XCTAssertTrue(before.available)
        XCTAssertFalse(before.installed)

        let installed = fixture.includes.install(.zed, palette: palette, metadata: metadata)
        XCTAssertNil(installed.error)
        XCTAssertEqual(installed.action, .installed)

        let themePath = fixture.home + "/.config/zed/themes/palette.json"
        XCTAssertEqual(
            try read(themePath),
            try read(fixture.themeDir.appendingPathComponent("zed.json").path)
        )
        let settingsText = try read(settingsPath)
        XCTAssertTrue(settingsText.contains("// user comment"))
        let settings = try parsedJSON(settingsPath)
        XCTAssertEqual(settings["theme"] as? String, "Palette")
        XCTAssertEqual(settings["vim_mode"] as? Bool, true)

        let after = fixture.includes.status(for: .zed)
        XCTAssertTrue(after.available)
        XCTAssertTrue(after.installed)

        let same = fixture.includes.install(.zed, palette: palette, metadata: metadata)
        XCTAssertNil(same.error)
        XCTAssertEqual(same.action, .unchanged)

        var changedPalette = palette
        changedPalette.background = "#101010"
        try writeRenderedTheme(.zed, palette: changedPalette, metadata: metadata, into: fixture.themeDir)
        let changed = fixture.includes.install(.zed, palette: changedPalette, metadata: metadata)
        XCTAssertNil(changed.error)
        XCTAssertEqual(changed.action, .installed)
        XCTAssertTrue(try read(themePath).contains("#101010"))

        let removed = fixture.includes.remove(.zed)
        XCTAssertNil(removed.error)
        XCTAssertEqual(removed.action, .removed)
        XCTAssertFalse(fileManager.fileExists(atPath: themePath))
        XCTAssertTrue(fileManager.fileExists(atPath: settingsPath))
        XCTAssertEqual(try parsedJSON(settingsPath)["theme"] as? String, "Palette")
        XCTAssertTrue(try read(settingsPath).contains("// user comment"))
        XCTAssertFalse(fixture.includes.status(for: .zed).installed)
        XCTAssertEqual(fixture.includes.remove(.zed).action, .unchanged)
    }

    func testZedRejectsDanglingSettingsSymlinkWithoutClobberingIt() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.zed, palette: palette, metadata: metadata, into: fixture.themeDir)
        let settingsPath = fixture.home + "/.config/zed/settings.json"
        let linkURL = URL(fileURLWithPath: settingsPath)
        try fileManager.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let missingTarget = URL(fileURLWithPath: fixture.home + "/.config/zed/missing-settings.json")
        try fileManager.createSymbolicLink(at: linkURL, withDestinationURL: missingTarget)

        let outcome = fixture.includes.install(.zed, palette: palette, metadata: metadata)
        XCTAssertEqual(outcome.action, .failed)
        let error = try XCTUnwrap(outcome.error)
        XCTAssertTrue(error.contains("symlink to a missing file"), error)
        let attributes = try fileManager.attributesOfItem(atPath: settingsPath)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
        XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: settingsPath), missingTarget.path)
        XCTAssertFalse(fileManager.fileExists(atPath: missingTarget.path))
        XCTAssertFalse(
            fileManager.fileExists(atPath: fixture.home + "/.config/zed/themes/palette.json"),
            "a settings failure must not leave the theme file written"
        )
    }

    func testZedInvalidSettingsFailsWithoutWritingThemeFile() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.zed, palette: palette, metadata: metadata, into: fixture.themeDir)
        let settingsPath = fixture.home + "/.config/zed/settings.json"
        let invalid = "{ \"theme\": "
        try write(invalid, to: settingsPath)

        let outcome = fixture.includes.install(.zed, palette: palette, metadata: metadata)
        XCTAssertEqual(outcome.action, .failed)
        XCTAssertTrue(try XCTUnwrap(outcome.error).contains("Could not update"), outcome.error ?? "")
        XCTAssertFalse(fileManager.fileExists(atPath: fixture.home + "/.config/zed/themes/palette.json"))
        XCTAssertEqual(try read(settingsPath), invalid)
    }

    // MARK: - IntelliJ

    private func makeIntellijDirs(home: String) throws -> String {
        let ide = home + "/Library/Application Support/JetBrains/IntelliJIdea2024.3"
        try fileManager.createDirectory(atPath: ide + "/options", withIntermediateDirectories: true)
        try fileManager.createDirectory(atPath: ide + "/plugins", withIntermediateDirectories: true)
        return ide
    }

    func testIntelliJOnlyInstallsIntoSupportedJetBrainsProductDirs() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.intellij, palette: palette, metadata: metadata, into: fixture.themeDir)
        let base = fixture.home + "/Library/Application Support/JetBrains"
        let accepted = [
            "IntelliJIdea2024.3",
            "IdeaIC2024.3",
            "WebStorm2025.1",
            "PyCharmCE2024.3",
            "GoLand2024.3",
            "RustRover2024.3",
        ]
        for name in accepted {
            let marker = name == "IdeaIC2024.3" || name == "RustRover2024.3" ? "/plugins" : "/options"
            try fileManager.createDirectory(atPath: base + "/" + name + marker, withIntermediateDirectories: true)
        }
        let rejected = [
            "IntelliJIdea2024.2",
            "PyCharm2023.3",
            "Toolbox",
            "Daemon",
            "PrivacyPolicy",
            "MyIDE2026.1",
        ]
        for name in rejected {
            try fileManager.createDirectory(atPath: base + "/" + name + "/options", withIntermediateDirectories: true)
        }
        // A supported product with no options/plugins directory yet (never opened).
        try fileManager.createDirectory(atPath: base + "/GoLand2025.1", withIntermediateDirectories: true)
        let ignored = rejected + ["GoLand2025.1"]
        let oldPlugin = base + "/IntelliJIdea2024.2/plugins/dev.palette.theme-sync"
        try fileManager.createDirectory(at: URL(fileURLWithPath: oldPlugin), withIntermediateDirectories: true)
        let marker = oldPlugin + "/keep.txt"
        try write("old", to: marker)

        let outcome = fixture.includes.install(.intellij, palette: palette, metadata: metadata)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.action, .installed)
        let expectedJar = try Data(
            contentsOf: fixture.resources.appendingPathComponent("Integrations/intellij/palette-theme-sync.jar")
        )
        for name in accepted {
            let target = base + "/" + name + "/plugins/dev.palette.theme-sync/lib/palette-theme-sync.jar"
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), expectedJar, name)
        }
        for name in ignored {
            let jar = base + "/" + name + "/plugins/dev.palette.theme-sync/lib/palette-theme-sync.jar"
            XCTAssertFalse(fileManager.fileExists(atPath: jar), "\(name) must be ignored")
        }
        XCTAssertTrue(fileManager.fileExists(atPath: marker), "unsupported config dirs must stay untouched")
        XCTAssertTrue(fixture.includes.status(for: .intellij).installed)

        let removed = fixture.includes.remove(.intellij)
        XCTAssertNil(removed.error)
        XCTAssertEqual(removed.action, .removed)
        for name in accepted {
            XCTAssertFalse(
                fileManager.fileExists(atPath: base + "/" + name + "/plugins/dev.palette.theme-sync"),
                name
            )
        }
        XCTAssertTrue(fileManager.fileExists(atPath: oldPlugin))
        XCTAssertTrue(fileManager.fileExists(atPath: marker))
        XCTAssertFalse(fixture.includes.status(for: .intellij).installed)
    }

    func testIntelliJInstallFailsWhenOnlyUnsupportedJetBrainsDirsExist() throws {
        let fixture = try makeFixture()
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.intellij, palette: palette, metadata: metadata, into: fixture.themeDir)
        let base = fixture.home + "/Library/Application Support/JetBrains"
        for name in ["IntelliJIdea2024.2", "Toolbox", "Daemon", "PrivacyPolicy", "MyIDE2026.1"] {
            try fileManager.createDirectory(atPath: base + "/" + name + "/options", withIntermediateDirectories: true)
        }

        let outcome = fixture.includes.install(.intellij, palette: palette, metadata: metadata)
        XCTAssertEqual(outcome.action, .failed)
        XCTAssertTrue(
            try XCTUnwrap(outcome.error).contains("No IntelliJ config directory found"),
            outcome.error ?? ""
        )
        XCTAssertFalse(fileManager.fileExists(atPath: fixture.themeDir.appendingPathComponent("intellij").path))
        XCTAssertFalse(fixture.includes.status(for: .intellij).installed)
    }

    func testIntelliJInstallCopiesPluginWritesWatchFilesAndUpdatesRefreshToken() throws {
        let fixture = try makeFixture()
        let ide = try makeIntellijDirs(home: fixture.home)
        let palette = PalettePalette(theme: .defaultDark)
        let darkMetadata = metadata()
        try writeRenderedTheme(.intellij, palette: palette, metadata: darkMetadata, into: fixture.themeDir)

        let before = fixture.includes.status(for: .intellij)
        XCTAssertTrue(before.available)
        XCTAssertFalse(before.installed)
        XCTAssertTrue(before.note.contains("Not installed"), before.note)

        let first = fixture.includes.install(.intellij, palette: palette, metadata: darkMetadata)
        XCTAssertNil(first.error)
        XCTAssertEqual(first.action, .installed)

        let watch = fixture.themeDir.appendingPathComponent("intellij", isDirectory: true)
        let themePath = watch.appendingPathComponent("palette.theme.json").path
        let schemePath = watch.appendingPathComponent("palette.icls").path
        let tokenPath = watch.appendingPathComponent("refresh.token").path
        let generatedThemePath = fixture.themeDir.appendingPathComponent("intellij.json").path
        let generatedSchemePath = fixture.themeDir.appendingPathComponent("intellij.icls").path
        XCTAssertEqual(try read(themePath), try read(generatedThemePath))
        XCTAssertEqual(try read(schemePath), try read(generatedSchemePath))
        let firstToken = try read(tokenPath)
        XCTAssertFalse(firstToken.isEmpty)

        let pluginJar = ide + "/plugins/dev.palette.theme-sync/lib/palette-theme-sync.jar"
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: pluginJar)),
            try Data(contentsOf: fixture.resources.appendingPathComponent("Integrations/intellij/palette-theme-sync.jar"))
        )
        XCTAssertFalse(
            fileManager.fileExists(atPath: ide + "/plugins/palette-theme-sync"),
            "plugin folder must match the plugin ID"
        )
        let themeMtime = try modificationDate(themePath)
        let schemeMtime = try modificationDate(schemePath)
        let tokenMtime = try modificationDate(tokenPath)
        XCTAssertGreaterThanOrEqual(tokenMtime, themeMtime, "refresh.token must be written after palette.theme.json")
        XCTAssertGreaterThanOrEqual(tokenMtime, schemeMtime, "refresh.token must be written after palette.icls")

        let after = fixture.includes.status(for: .intellij)
        XCTAssertTrue(after.available)
        XCTAssertTrue(after.installed)

        let same = fixture.includes.install(.intellij, palette: palette, metadata: darkMetadata)
        XCTAssertNil(same.error)
        XCTAssertEqual(same.action, .unchanged)
        XCTAssertEqual(try read(tokenPath), firstToken)

        let lightPalette = PalettePalette(theme: .defaultLight)
        let lightMetadata = metadata(appearance: "light", theme: "Default Light")
        try writeRenderedTheme(.intellij, palette: lightPalette, metadata: lightMetadata, into: fixture.themeDir)
        let second = fixture.includes.install(.intellij, palette: lightPalette, metadata: lightMetadata)
        XCTAssertNil(second.error)
        XCTAssertEqual(second.action, .installed)
        let secondToken = try read(tokenPath)
        XCTAssertNotEqual(secondToken, firstToken)
        XCTAssertEqual(try read(themePath), try read(generatedThemePath))
        XCTAssertEqual(try read(schemePath), try read(generatedSchemePath))

        let removed = fixture.includes.remove(.intellij)
        XCTAssertNil(removed.error)
        XCTAssertEqual(removed.action, .removed)
        XCTAssertFalse(fileManager.fileExists(atPath: watch.path))
        XCTAssertFalse(fileManager.fileExists(atPath: ide + "/plugins/dev.palette.theme-sync"))
        XCTAssertTrue(fileManager.fileExists(atPath: ide + "/options"))
        XCTAssertFalse(fixture.includes.status(for: .intellij).installed)
        XCTAssertEqual(fixture.includes.remove(.intellij).action, .unchanged)
    }

    func testIntelliJRefreshTokenIsDeterministicAcrossFixturesAndTracksSchemeContent() throws {
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()

        let first = try makeFixture()
        _ = try makeIntellijDirs(home: first.home)
        try writeRenderedTheme(.intellij, palette: palette, metadata: metadata, into: first.themeDir)
        let firstOutcome = first.includes.install(.intellij, palette: palette, metadata: metadata)
        XCTAssertNil(firstOutcome.error)
        let firstToken = try read(first.themeDir.appendingPathComponent("intellij/refresh.token").path)
        XCTAssertNotNil(
            firstToken.range(of: #"^[0-9a-f]{16}$"#, options: .regularExpression),
            "token should be a stable content hash: \(firstToken)"
        )

        let second = try makeFixture()
        _ = try makeIntellijDirs(home: second.home)
        try writeRenderedTheme(.intellij, palette: palette, metadata: metadata, into: second.themeDir)
        let secondOutcome = second.includes.install(.intellij, palette: palette, metadata: metadata)
        XCTAssertNil(secondOutcome.error)
        let secondToken = try read(second.themeDir.appendingPathComponent("intellij/refresh.token").path)
        XCTAssertEqual(firstToken, secondToken, "same theme and scheme must produce the same token")

        let schemePath = first.themeDir.appendingPathComponent("intellij.icls")
        try write(try read(schemePath.path) + "\n", to: schemePath.path)
        let changed = first.includes.install(.intellij, palette: palette, metadata: metadata)
        XCTAssertNil(changed.error)
        XCTAssertEqual(changed.action, .installed)
        XCTAssertNotEqual(
            try read(first.themeDir.appendingPathComponent("intellij/refresh.token").path),
            firstToken,
            "scheme changes must change the token"
        )
    }

    func testIntelliJMissingJarFailsWithoutPartialIntegrationFiles() throws {
        let fixture = try makeFixture(includeJar: false)
        let ide = try makeIntellijDirs(home: fixture.home)
        let palette = PalettePalette(theme: .defaultDark)
        let metadata = metadata()
        try writeRenderedTheme(.intellij, palette: palette, metadata: metadata, into: fixture.themeDir)

        let outcome = fixture.includes.install(.intellij, palette: palette, metadata: metadata)
        XCTAssertEqual(outcome.action, .failed)
        let error = try XCTUnwrap(outcome.error)
        XCTAssertTrue(error.contains("JAR is missing"), error)
        XCTAssertFalse(fileManager.fileExists(atPath: fixture.themeDir.appendingPathComponent("intellij").path))
        XCTAssertFalse(fileManager.fileExists(atPath: ide + "/plugins/dev.palette.theme-sync"))
        XCTAssertFalse(fixture.includes.status(for: .intellij).installed)
    }

    // MARK: - Engine integration

    func testEngineApplyAndUnselectHandlesIntelliJGeneratedAndIntegrationFiles() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-engine-intellij-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let configDir = home.appendingPathComponent(".config/palette", isDirectory: true)
        let themeDir = configDir.appendingPathComponent("theme", isDirectory: true)
        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        let jar = resources.appendingPathComponent("Integrations/intellij/palette-theme-sync.jar")
        try fileManager.createDirectory(at: jar.deletingLastPathComponent(), withIntermediateDirectories: true)
        let jarData = Data("fake-engine-intellij-jar".utf8)
        try jarData.write(to: jar)
        let ide = try makeIntellijDirs(home: home.path)

        let paths = PalettePaths(
            home: home.path,
            configDir: configDir,
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        // The engine resolves bundled Resources from the current directory, so
        // point it at the temporary Resources just for initialization.
        let engine: ThemingEngine
        do {
            let original = fileManager.currentDirectoryPath
            XCTAssertTrue(fileManager.changeCurrentDirectoryPath(root.path))
            defer { fileManager.changeCurrentDirectoryPath(original) }
            engine = ThemingEngine(
                paths: paths,
                themesDirectory: bundledThemes,
                reloadsEnabled: false
            )
        }

        var config = ThemingConfig(enabled: true, theme: "default-dark", targets: ["intellij"])
        let first = await engine.apply(config)
        XCTAssertNil(first.error, first.error ?? "")
        XCTAssertTrue(first.written.contains("intellij.json"), "\(first.written)")
        XCTAssertTrue(first.written.contains("intellij.icls"), "\(first.written)")
        let generatedTheme = themeDir.appendingPathComponent("intellij.json")
        let generatedScheme = themeDir.appendingPathComponent("intellij.icls")
        XCTAssertTrue(fileManager.fileExists(atPath: generatedTheme.path))
        XCTAssertTrue(fileManager.fileExists(atPath: generatedScheme.path))
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(try read(generatedTheme.path).utf8)))
        XCTAssertNoThrow(try XMLDocument(xmlString: try read(generatedScheme.path)))

        let watch = themeDir.appendingPathComponent("intellij", isDirectory: true)
        XCTAssertTrue(fileManager.fileExists(atPath: watch.appendingPathComponent("palette.theme.json").path))
        XCTAssertTrue(fileManager.fileExists(atPath: watch.appendingPathComponent("palette.icls").path))
        XCTAssertTrue(fileManager.fileExists(atPath: watch.appendingPathComponent("refresh.token").path))
        XCTAssertEqual(
            try read(watch.appendingPathComponent("palette.theme.json").path),
            try read(generatedTheme.path)
        )
        XCTAssertEqual(
            try read(watch.appendingPathComponent("palette.icls").path),
            try read(generatedScheme.path)
        )
        let pluginDir = ide + "/plugins/dev.palette.theme-sync"
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: pluginDir + "/lib/palette-theme-sync.jar")),
            jarData
        )
        XCTAssertTrue(engine.includeStatus(for: .intellij).installed)

        config.targets = ["kitty"]
        let second = await engine.apply(config)
        XCTAssertNil(second.error, second.error ?? "")
        XCTAssertFalse(fileManager.fileExists(atPath: generatedTheme.path))
        XCTAssertFalse(fileManager.fileExists(atPath: generatedScheme.path))
        XCTAssertFalse(fileManager.fileExists(atPath: watch.path))
        XCTAssertFalse(fileManager.fileExists(atPath: pluginDir))
        XCTAssertTrue(fileManager.fileExists(atPath: ide + "/options"))
        XCTAssertFalse(engine.includeStatus(for: .intellij).installed)
    }
}
