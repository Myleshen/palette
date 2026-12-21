import AppKit
import TOMLKit
import XCTest
import PaletteCore
@testable import PalettePlatform

/// macOS is never switched in tests; the engine's closure records the request.
@MainActor
final class SystemAppearanceTests: XCTestCase {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Bool] = []
        func append(_ value: Bool) {
            lock.lock(); defer { lock.unlock() }
            storage.append(value)
        }
        var values: [Bool] {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
    }

    private func makePaths() throws -> (PalettePaths, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-appearance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        return (paths, root)
    }

    private func writePicture(_ value: Double, at url: URL) throws {
        let size = 16
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(red: value, green: value, blue: value, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    // MARK: - Legacy key removal

    func testLegacySystemAppearanceLoadsQuietlyAndIsDroppedOnSave() throws {
        let (paths, root) = try makePaths()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
        try """
        [theming]
        enabled = true
        dark_mode = "dark"
        system_appearance = "off"
        """.write(to: paths.configFile, atomically: true, encoding: .utf8)

        let loaded = ConfigLoader.load(paths: paths)
        XCTAssertNil(loaded.parseError)
        XCTAssertEqual(loaded.config.theming.darkMode, "dark")
        XCTAssertFalse(loaded.diagnostics.contains { $0.message.contains("system_appearance") })

        try ConfigWriter.write(loaded.config, to: paths.configFile)
        let rendered = try String(contentsOf: paths.configFile, encoding: .utf8)
        XCTAssertFalse(rendered.contains("system_appearance"))
        XCTAssertTrue(rendered.contains("dark_mode = \"dark\""))
    }

    func testConfigRenderHasNoLegacyKeyAndIgnoresItWithoutDiagnostic() throws {
        let table = try TOMLTable(string: """
        [theming]
        system_appearance = "auto"
        """)
        let theming = try XCTUnwrap(table.table("theming"))
        let parsed = ThemingConfig.parse(theming)
        XCTAssertEqual(parsed.darkMode, "auto")
        XCTAssertTrue(ThemingConfig.diagnostics(for: theming).isEmpty)
        XCTAssertFalse(parsed.render().contains("system_appearance"))
    }

    // MARK: - Single Appearance control

    func testDarkModeDrivesThemePaletteAndMacOSAppearance() async throws {
        let (paths, root) = try makePaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = Recorder()
        let engine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            reloadsEnabled: false,
            setSystemAppearance: { dark in
                recorder.append(dark)
                return true
            }
        )
        var config = ThemingConfig(enabled: true, source: .theme, targets: [], darkMode: "auto")

        _ = await engine.applyTheme(named: "default-light", config: config)
        XCTAssertEqual(recorder.values, [false], "auto follows a light theme")

        _ = await engine.applyTheme(named: "default-dark", config: config)
        XCTAssertEqual(recorder.values, [false, true], "auto follows a dark theme")

        config.darkMode = "dark"
        _ = await engine.applyTheme(named: "default-light", config: config)
        XCTAssertEqual(recorder.values.last, true, "dark forces macOS dark")

        config.darkMode = "light"
        _ = await engine.applyTheme(named: "default-dark", config: config)
        XCTAssertEqual(recorder.values.last, false, "light forces macOS light")
    }

    func testDarkModeDrivesWallpaperPaletteAndMacOSAppearance() async throws {
        let (paths, root) = try makePaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let bright = root.appendingPathComponent("bright.png")
        let dark = root.appendingPathComponent("dark.png")
        try writePicture(0.95, at: bright)
        try writePicture(0.04, at: dark)

        let recorder = Recorder()
        let engine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            reloadsEnabled: false,
            wallpaperOverride: [bright],
            setSystemAppearance: { dark in
                recorder.append(dark)
                return true
            }
        )
        var config = ThemingConfig(enabled: true, source: .wallpaper, targets: [], darkMode: "auto")

        let autoBright = await engine.applyWallpaper(config)
        XCTAssertEqual(autoBright.appearance, "light")
        XCTAssertEqual(recorder.values.last, false)

        // A bright picture must not flip a forced Dark setting to light.
        config.darkMode = "dark"
        let forcedDark = await engine.applyWallpaper(config)
        XCTAssertEqual(forcedDark.appearance, "dark")
        XCTAssertEqual(recorder.values.last, true)

        config.darkMode = "light"
        engine.wallpaperURLOverride = dark
        let forcedLight = await engine.applyWallpaper(config)
        XCTAssertEqual(forcedLight.appearance, "light")
        XCTAssertEqual(recorder.values.last, false)
    }

    func testDisabledAndFailedAppliesDoNotAskForAppearance() async throws {
        let (paths, root) = try makePaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = Recorder()
        let engine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            reloadsEnabled: false,
            setSystemAppearance: { dark in
                recorder.append(dark)
                return true
            }
        )

        _ = await engine.applyTheme(
            named: "default-dark",
            config: ThemingConfig(enabled: false, source: .theme, targets: [])
        )
        _ = await engine.applyTheme(
            named: "definitely-missing",
            config: ThemingConfig(enabled: true, source: .theme, targets: [])
        )
        engine.wallpaperURLOverride = root.appendingPathComponent("missing.png")
        _ = await engine.applyWallpaper(
            ThemingConfig(enabled: true, source: .wallpaper, targets: [])
        )
        XCTAssertTrue(recorder.values.isEmpty)
    }

    func testRefusedAppearanceSwitchIsVisible() async throws {
        let (paths, root) = try makePaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            reloadsEnabled: false,
            setSystemAppearance: { _ in false }
        )
        let result = await engine.applyTheme(
            named: "default-dark",
            config: ThemingConfig(enabled: true, source: .theme, targets: [])
        )
        XCTAssertNil(result.error)
        XCTAssertTrue(result.notices.contains { $0.contains("macOS appearance unchanged") })
        XCTAssertTrue(result.status.contains("macOS appearance unchanged"))
    }
}
