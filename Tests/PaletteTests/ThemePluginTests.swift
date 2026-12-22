import XCTest
import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime
import PalettePluginSDK
import ThemePluginCore

private final class ThemeWireHost: @unchecked Sendable {
    private let lock = NSLock()
    private var connectionStorage: PluginConnection?
    private var initializeNotification: JSONRPCNotification?
    private var initializeWaiter: CheckedContinuation<JSONRPCNotification, Never>?
    private var hostRequestsStorage: [(String, JSONValue?)] = []
    private var currentThemeStorage: String? = "bundled-dark"

    var connection: PluginConnection? {
        get { lock.withLock { connectionStorage } }
        set { lock.withLock { connectionStorage = newValue } }
    }

    var hostRequests: [(String, JSONValue?)] { lock.withLock { hostRequestsStorage } }

    func setCurrentTheme(_ id: String?) {
        lock.withLock { currentThemeStorage = id }
    }

    func waitForInitialize() async -> JSONRPCNotification {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let initializeNotification {
                lock.unlock()
                continuation.resume(returning: initializeNotification)
            } else {
                initializeWaiter = continuation
                lock.unlock()
            }
        }
    }

    func receive(_ message: JSONRPCMessage) {
        switch message {
        case .notification(let notification):
            if notification.method == "initialize" {
                lock.lock()
                if let waiter = initializeWaiter {
                    initializeWaiter = nil
                    lock.unlock()
                    waiter.resume(returning: notification)
                } else {
                    initializeNotification = notification
                    lock.unlock()
                }
            }
        case .request(let request):
            let current = connection
            let currentTheme = lock.withLock {
                hostRequestsStorage.append((request.method, request.params))
                return currentThemeStorage
            }
            guard let current else { return }
            Task {
                switch request.method {
                case "theme":
                    if let currentTheme {
                        current.sendResponse(id: request.id, result: .object(["id": .string(currentTheme)]))
                    } else {
                        current.sendResponse(id: request.id, result: .object([:]))
                    }
                default:
                    current.sendResponse(id: request.id, result: .object([:]))
                }
            }
        case .response:
            break
        }
    }
}

private final class ThemeNoopBridge: HostBridge, @unchecked Sendable {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

final class ThemePluginTests: XCTestCase {
    private struct Fixture {
        var root: URL
        var userThemes: URL
        var bundledThemes: URL
        var ghosttyExample: URL
    }

    // MARK: - Fixtures

    private func themeTOML(name: String, appearance: String, base: String, bg: String, fg: String, accent: String) -> String {
        """
        name = "\(name)"
        appearance = "\(appearance)"
        extends = "\(base)"

        [palette]
        bg = "\(bg)"
        surface = "\(bg)"
        elevated = "#222233"
        fg = "\(fg)"
        fg_muted = "#b0b0c0"
        accent = "\(accent)"
        accent_fg = "#111111"
        selection_bg = "#333355"
        selection_fg = "#ffffff"
        match_fg = "#ffcc00"
        border = "#444466"
        separator = "#333355"
        danger = "#ff6666"
        warning = "#ffcc66"
        success = "#66dd88"
        info = "#66aaff"
        badge_bg = "#444466"
        badge_fg = "#ffffff"
        """
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-theme-plugin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let userThemes = root.appendingPathComponent("config/themes", isDirectory: true)
        let bundledThemes = root.appendingPathComponent("bundled-themes", isDirectory: true)
        try FileManager.default.createDirectory(at: userThemes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundledThemes, withIntermediateDirectories: true)

        try themeTOML(
            name: "User Light",
            appearance: "light",
            base: "default-light",
            bg: "#f7f7fb",
            fg: "#202030",
            accent: "#3355cc"
        ).write(to: userThemes.appendingPathComponent("user-light.toml"), atomically: true, encoding: .utf8)

        try themeTOML(
            name: "Bundled Dark",
            appearance: "dark",
            base: "default-dark",
            bg: "#101018",
            fg: "#e6e6f0",
            accent: "#8aa8ff"
        ).write(to: bundledThemes.appendingPathComponent("bundled-dark.toml"), atomically: true, encoding: .utf8)

        let ghostty = bundledThemes.appendingPathComponent("ghostty-ocean.toml")
        try themeTOML(
            name: "Ghostty · Ocean",
            appearance: "dark",
            base: "default-dark",
            bg: "#0b1c2c",
            fg: "#d8e8f0",
            accent: "#66c2ff"
        ).write(to: ghostty, atomically: true, encoding: .utf8)

        return Fixture(root: root, userThemes: userThemes, bundledThemes: bundledThemes, ghosttyExample: ghostty)
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func pluginBinary(named name: String) throws -> URL {
        let root = repoRoot()
        let builds = [".build-m5d", ".build-m5", ".build"]
        let suffixes = [
            "debug/\(name)",
            "arm64-apple-darwin/debug/\(name)",
            "arm64-apple-macosx/debug/\(name)",
            "x86_64-apple-macosx/debug/\(name)",
        ]
        for build in builds {
            for suffix in suffixes {
                let candidate = root.appendingPathComponent("\(build)/\(suffix)")
                if FileManager.default.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        throw XCTSkip("\(name) executable not built; run `swift build --product \(name)`")
    }

    private func spawnedThemePlugin(
        binary: URL,
        configDir: URL,
        bundledThemes: URL,
        environmentDirectory: URL? = nil
    ) throws -> (process: Process, connection: PluginConnection, host: ThemeWireHost, stdin: Pipe) {
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = configDir
        var environment = ProcessInfo.processInfo.environment
        environment["PALETTE_CONFIG_DIR"] = configDir.path
        environment["PALETTE_THEMES_DIR"] = (environmentDirectory ?? bundledThemes).path
        environment["PALETTE_PLUGIN_ID"] = "theme"
        process.environment = environment
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            try? stdinPipe.fileHandleForWriting.close()
        }
        let host = ThemeWireHost()
        let connection = PluginConnection(
            inputFD: stdoutPipe.fileHandleForReading.fileDescriptor,
            outputFD: stdinPipe.fileHandleForWriting.fileDescriptor
        )
        host.connection = connection
        connection.onMessage = { host.receive($0) }
        connection.start()
        return (process, connection, host, stdinPipe)
    }

    private func initializeThemeWire(
        _ connection: PluginConnection,
        host: ThemeWireHost,
        settings: [String: JSONValue]
    ) async throws -> JSONRPCNotification {
        let initialize = await host.waitForInitialize()
        XCTAssertEqual(initialize.params?["protocol"]?.intValue, 1)
        XCTAssertEqual(initialize.params?["plugin"]?["id"]?.stringValue, "theme")
        XCTAssertEqual(initialize.params?["plugin"]?["name"]?.stringValue, "Themes")
        XCTAssertEqual(initialize.params?["plugin"]?["version"]?.stringValue, "3.0.0")
        XCTAssertEqual(initialize.params?["capabilities"]?.arrayValue?.compactMap(\.stringValue), ["theme"])
        let triggers = initialize.params?["triggers"]?.arrayValue ?? []
        XCTAssertEqual(triggers.compactMap { $0["trigger"]?.stringValue }, ["theme"])
        XCTAssertEqual(triggers.first?["capability"]?.stringValue, "theme")

        let result = try await connection.sendRequest(method: "initialize", params: .object([
            "protocol": .int(1),
            "host": .object(["version": .string("3.0.0-test")]),
            "granted": .array([.string("files.read")]),
            "capabilities": .array([.string("theme")]),
            "triggers": .array([.object(["trigger": .string("theme"), "capability": .string("theme")])]),
            "settings": .object(settings),
        ]))
        XCTAssertEqual(result["protocol"]?.intValue, 1)
        XCTAssertEqual(result["ok"]?.boolValue, true)
        return initialize
    }

    private func search(
        _ connection: PluginConnection,
        query: String,
        id: String = "h-theme-search"
    ) async throws -> JSONValue {
        try await connection.sendRequest(method: "search", params: .object([
            "id": .string(id),
            "query": .string(query),
            "hints": .object([
                "trigger": .string("theme"),
                "capability": .string("theme"),
                "bound": .bool(true),
            ]),
            "limit": .int(50),
        ]))
    }

    // MARK: - Core

    func testSearchRowsActionsExtrasAndCurrentTheme() async throws {
        let fx = try makeFixture()
        let core = ThemeCore(themesDirectory: fx.userThemes, bundledThemesDirectory: fx.bundledThemes)

        let rows = await core.search(query: "", currentThemeID: "bundled-dark", themingEnabled: false)
        let active = try XCTUnwrap(rows.first { $0.id == "bundled-dark" })
        XCTAssertEqual(active.title, "Bundled Dark")
        XCTAssertEqual(active.subtitle, "Built-in · dark · current")
        XCTAssertEqual(active.icon, .symbol("moon"))
        XCTAssertEqual(active.badge, "ACTIVE")
        XCTAssertEqual(active.score, 100)
        XCTAssertEqual(active.appearance, "dark")
        XCTAssertEqual(active.palette?.count, ThemeCore.paletteRoles.count)
        XCTAssertTrue(active.palette?.allSatisfy { $0.hasPrefix("#") } == true)
        XCTAssertEqual(active.actions.map(\.id), ["select"])
        XCTAssertEqual(active.actions[0].title, "Use Theme")
        XCTAssertEqual(active.actions[0].kind, "theme.apply")
        XCTAssertEqual(active.actions[0].value, .string("bundled-dark"))

        let light = try XCTUnwrap(rows.first { $0.id == "user-light" })
        XCTAssertEqual(light.title, "User Light")
        XCTAssertEqual(light.subtitle, "User theme · light")
        XCTAssertEqual(light.icon, .symbol("sun.max"))
        XCTAssertNil(light.badge)
        XCTAssertEqual(light.score, 0)
        XCTAssertEqual(light.appearance, "light")
        XCTAssertEqual(light.palette?.count, ThemeCore.paletteRoles.count)

        let ghostty = try XCTUnwrap(rows.first { $0.id == "ghostty-ocean" })
        XCTAssertEqual(ghostty.subtitle, "Built-in · Ghostty port · dark")
        XCTAssertEqual(ghostty.title, "Ghostty · Ocean")

        let builtIn = try XCTUnwrap(rows.first { $0.id == "catppuccin-mocha" })
        XCTAssertEqual(builtIn.appearance, "dark")
        XCTAssertEqual(builtIn.palette?.count, ThemeCore.paletteRoles.count)

        let cards = try XCTUnwrap(rows.first { $0.id == "theme-cards" })
        XCTAssertEqual(cards.title, "Theme Cards")
        XCTAssertEqual(cards.subtitle, "Large card gallery · wallpaper palette first")
        XCTAssertEqual(cards.icon, .symbol("rectangle.on.rectangle"))
        XCTAssertEqual(cards.score, 10)
        XCTAssertEqual(cards.actions.map(\.id), ["cards"])
        XCTAssertEqual(cards.actions[0].title, "Open Theme Cards")
        XCTAssertEqual(cards.actions[0].kind, "custom")
        XCTAssertEqual(cards.actions[0].value, .string("cards"))
        XCTAssertFalse(rows.contains { $0.id == "open-folder" })

        // Palette-enabled rows add the legacy Apply Palette action as a second action.
        let paletteRows = await core.search(query: "", currentThemeID: nil, themingEnabled: true)
        let paletteRow = try XCTUnwrap(paletteRows.first { $0.id == "user-light" })
        XCTAssertEqual(paletteRow.actions.map(\.id), ["select", "apply-palette"])
        XCTAssertEqual(paletteRow.actions[1].title, "Apply Palette")
        XCTAssertEqual(paletteRow.actions[1].kind, "custom")
        XCTAssertEqual(paletteRow.actions[1].value, .string("user-light"))

        // Filters, current boost, and cards/folder rows.
        let filtered = await core.search(query: "ocean", currentThemeID: "ghostty-ocean", themingEnabled: false)
        let ocean = try XCTUnwrap(filtered.first { $0.id == "ghostty-ocean" })
        let base = try XCTUnwrap(Ranking.score(query: "ocean", candidate: "Ghostty · Ocean ghostty-ocean dark Ghostty port"))
        let oceanScore = try XCTUnwrap(ocean.score)
        XCTAssertEqual(oceanScore, base + 50, accuracy: 0.0001)
        XCTAssertEqual(ocean.badge, "ACTIVE")
        XCTAssertEqual(ocean.subtitle, "Built-in · Ghostty port · dark · current")

        let cardsSearch = await core.search(query: "theme cards gallery", currentThemeID: nil, themingEnabled: false)
        XCTAssertTrue(cardsSearch.contains { $0.id == "theme-cards" })

        let folderSearch = await core.search(query: "themes folder", currentThemeID: nil, themingEnabled: false)
        let folder = try XCTUnwrap(folderSearch.first { $0.id == "open-folder" })
        XCTAssertEqual(folder.title, "Open Themes Folder")
        XCTAssertEqual(folder.subtitle, fx.userThemes.path)
        XCTAssertEqual(folder.icon, .symbol("folder"))
        XCTAssertEqual(folder.actions.map(\.id), ["open-folder"])
        XCTAssertEqual(folder.actions[0].title, "Open Themes Folder")
        XCTAssertEqual(folder.actions[0].kind, "open_path")
        XCTAssertEqual(folder.actions[0].value, .string(fx.userThemes.path))
    }

    func testCapabilityListCurrentAndInvoke() async throws {
        let fx = try makeFixture()
        let core = ThemeCore(themesDirectory: fx.userThemes, bundledThemesDirectory: fx.bundledThemes)
        let list = await core.listPayload()
        let themes = list["themes"]?.arrayValue ?? []
        XCTAssertGreaterThanOrEqual(themes.count, 12)
        let light = try XCTUnwrap(themes.first { $0["id"]?.stringValue == "user-light" })
        XCTAssertEqual(light["name"]?.stringValue, "user-light")
        XCTAssertEqual(light["title"]?.stringValue, "User Light")
        XCTAssertEqual(light["displayName"]?.stringValue, "User Light")
        XCTAssertEqual(light["appearance"]?.stringValue, "light")
        XCTAssertEqual(light["isBuiltin"]?.boolValue, false)
        XCTAssertEqual(light["palette"]?.arrayValue?.count, ThemeCore.paletteRoles.count)
        let bundled = try XCTUnwrap(themes.first { $0["id"]?.stringValue == "bundled-dark" })
        XCTAssertEqual(bundled["isBuiltin"]?.boolValue, true)
        XCTAssertEqual(bundled["appearance"]?.stringValue, "dark")

        let current = await core.currentPayload(currentThemeID: "user-light")
        XCTAssertEqual(current["id"]?.stringValue, "user-light")
        XCTAssertEqual(current["displayName"]?.stringValue, "User Light")
        XCTAssertEqual(current["appearance"]?.stringValue, "light")
        XCTAssertEqual(current["palette"]?.arrayValue?.count, ThemeCore.paletteRoles.count)

        let byDisplayName = await core.currentPayload(currentThemeID: "Bundled Dark")
        XCTAssertEqual(byDisplayName["id"]?.stringValue, "bundled-dark")
        let empty = await core.currentPayload(currentThemeID: nil)
        XCTAssertEqual(empty, .object([:]))
        let missing = await core.currentPayload(currentThemeID: "removed-theme")
        XCTAssertEqual(missing, .object(["id": .string("removed-theme")]))

        let cards = core.invoke(actionID: "cards", actionValue: .string("cards"))
        XCTAssertFalse(cards.ok)
        XCTAssertTrue(cards.message?.contains("Theme Cards") == true)
        let palette = core.invoke(actionID: "apply-palette", actionValue: .string("user-light"))
        XCTAssertFalse(palette.ok)
        XCTAssertTrue(palette.message?.contains("theming") == true)
        let select = core.invoke(actionID: "select", actionValue: .string("user-light"))
        XCTAssertTrue(select.ok)
    }

    func testCatalogCacheUsesDirectoryMTimeAndTTL() async throws {
        let fx = try makeFixture()
        let core = ThemeCore(themesDirectory: fx.userThemes, bundledThemesDirectory: fx.bundledThemes)
        _ = await core.search(query: "", currentThemeID: nil, themingEnabled: false)
        XCTAssertEqual(core.catalogBuildCount, 1)
        _ = await core.search(query: "dark", currentThemeID: nil, themingEnabled: false)
        XCTAssertEqual(core.catalogBuildCount, 1, "warm catalog must be reused")

        let future = Date().addingTimeInterval(120)
        try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: fx.userThemes.path)
        _ = await core.search(query: "", currentThemeID: nil, themingEnabled: false)
        XCTAssertEqual(core.catalogBuildCount, 2, "directory mtime change must invalidate")

        let shortTTL = ThemeCore(
            themesDirectory: fx.userThemes,
            bundledThemesDirectory: fx.bundledThemes,
            cacheTTL: 0.15
        )
        _ = await shortTTL.search(query: "", currentThemeID: nil, themingEnabled: false)
        XCTAssertEqual(shortTTL.catalogBuildCount, 1)
        _ = await shortTTL.search(query: "", currentThemeID: nil, themingEnabled: false)
        XCTAssertEqual(shortTTL.catalogBuildCount, 1)
        try await Task.sleep(nanoseconds: 250_000_000)
        _ = await shortTTL.search(query: "", currentThemeID: nil, themingEnabled: false)
        XCTAssertEqual(shortTTL.catalogBuildCount, 2, "TTL expiry must rebuild")
    }

    // MARK: - Manifest and descriptor parity

    func testManifestAndDescriptorMatchOldProvider() async throws {
        let binary = try pluginBinary(named: "ThemePlugin")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-theme-manifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let pluginDir = bundled.appendingPathComponent("theme", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let resourceManifest = repoRoot().appendingPathComponent("Resources/Plugins/theme/plugin.toml")
        try FileManager.default.copyItem(at: resourceManifest, to: pluginDir.appendingPathComponent("plugin.toml"))
        let targetBinary = pluginDir.appendingPathComponent("theme-plugin")
        try FileManager.default.copyItem(at: binary, to: targetBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)

        let result = PluginManifestLoader.load(fromDirectory: pluginDir, isBundled: true)
        XCTAssertTrue(result.isValid, "\(result.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertEqual(manifest.id, "theme")
        XCTAssertEqual(manifest.name, "Themes")
        XCTAssertEqual(manifest.version, "3.0.0")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.entry, ["./theme-plugin"])
        XCTAssertEqual(manifest.capabilities, ["theme"])
        XCTAssertEqual(manifest.permissions, ["files.read"])
        XCTAssertEqual(manifest.priority, 5)
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["theme"])
        XCTAssertEqual(manifest.triggers.first?.capability, "theme")
        XCTAssertEqual(manifest.triggers.first?.label, "Themes")
        XCTAssertEqual(manifest.triggers.first?.shortName, "Themes")
        XCTAssertEqual(manifest.triggers.first?.icon, "circle.lefthalf.filled")

        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let store = try PluginStore(path: paths.stateDir.appendingPathComponent("plugins.db").path)
        let host = PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: ThemeNoopBridge(),
            consent: { _ in .allow }
        )
        addTeardownBlock { await host.shutdownAll() }
        let provider = try XCTUnwrap(host.providers.first { $0.descriptor.id == "theme" })
        let descriptor = provider.descriptor
        XCTAssertEqual(descriptor.name, "Themes")
        XCTAssertEqual(descriptor.trigger, "theme")
        XCTAssertEqual(descriptor.priority, 5)
        XCTAssertEqual(descriptor.icon, "symbol:circle.lefthalf.filled")
        XCTAssertNil(descriptor.group)
        XCTAssertEqual(descriptor.capabilities, ["theme"])
        XCTAssertEqual(descriptor.triggerDescriptors, [
            ProviderTriggerDescriptor(id: "theme", trigger: "theme", title: "Themes", icon: "symbol:circle.lefthalf.filled"),
        ])
    }

    // MARK: - Over the wire

    func testSearchCapabilityOpsAndInvokeOverWire() async throws {
        let binary = try pluginBinary(named: "ThemePlugin")
        let fx = try makeFixture()
        let configDir = fx.root.appendingPathComponent("config", isDirectory: true)
        let spawned = try spawnedThemePlugin(
            binary: binary,
            configDir: configDir,
            bundledThemes: fx.bundledThemes
        )
        _ = try await initializeThemeWire(
            spawned.connection,
            host: spawned.host,
            settings: ["theming_enabled": .bool(true)]
        )

        let result = try await search(spawned.connection, query: "")
        let items = result["items"]?.arrayValue ?? []
        XCTAssertEqual(result["partial"]?.boolValue, false)
        let active = try XCTUnwrap(items.first { $0["id"]?.stringValue == "bundled-dark" })
        XCTAssertEqual(active["title"]?.stringValue, "Bundled Dark")
        XCTAssertEqual(active["subtitle"]?.stringValue, "Built-in · dark · current")
        XCTAssertEqual(active["icon"]?["type"]?.stringValue, "symbol")
        XCTAssertEqual(active["icon"]?["value"]?.stringValue, "moon")
        XCTAssertEqual(active["badge"]?.stringValue, "ACTIVE")
        XCTAssertEqual(active["appearance"]?.stringValue, "dark")
        XCTAssertEqual(active["palette"]?.arrayValue?.count, ThemeCore.paletteRoles.count)
        XCTAssertTrue(active["palette"]?.arrayValue?.allSatisfy { $0.stringValue?.hasPrefix("#") == true } == true)
        let activeActions = active["actions"]?.arrayValue ?? []
        XCTAssertEqual(activeActions.map { $0["id"]?.stringValue }, ["select", "apply-palette"])
        XCTAssertEqual(activeActions[0]["title"]?.stringValue, "Use Theme")
        XCTAssertEqual(activeActions[0]["kind"]?.stringValue, "theme.apply")
        XCTAssertEqual(activeActions[0]["value"]?.stringValue, "bundled-dark")
        XCTAssertEqual(activeActions[1]["title"]?.stringValue, "Apply Palette")
        XCTAssertEqual(activeActions[1]["kind"]?.stringValue, "custom")
        XCTAssertEqual(activeActions[1]["value"]?.stringValue, "bundled-dark")

        let light = try XCTUnwrap(items.first { $0["id"]?.stringValue == "user-light" })
        XCTAssertEqual(light["title"]?.stringValue, "User Light")
        XCTAssertEqual(light["icon"]?["value"]?.stringValue, "sun.max")
        XCTAssertEqual(light["appearance"]?.stringValue, "light")
        XCTAssertNil(light["badge"]?.stringValue)

        let cards = try XCTUnwrap(items.first { $0["id"]?.stringValue == "theme-cards" })
        XCTAssertEqual(cards["title"]?.stringValue, "Theme Cards")
        XCTAssertEqual(cards["actions"]?.arrayValue?.first?["id"]?.stringValue, "cards")
        XCTAssertEqual(cards["actions"]?.arrayValue?.first?["title"]?.stringValue, "Open Theme Cards")
        XCTAssertTrue(spawned.host.hostRequests.contains { request in
            request.0 == "theme" && request.1?["op"]?.stringValue == "current"
        })

        let folderSearch = try await search(spawned.connection, query: "themes folder", id: "h-folder")
        let folder = try XCTUnwrap(folderSearch["items"]?.arrayValue?.first { $0["id"]?.stringValue == "open-folder" })
        XCTAssertEqual(folder["title"]?.stringValue, "Open Themes Folder")
        XCTAssertEqual(folder["subtitle"]?.stringValue, fx.userThemes.path)
        let folderAction = try XCTUnwrap(folder["actions"]?.arrayValue?.first)
        XCTAssertEqual(folderAction["id"]?.stringValue, "open-folder")
        XCTAssertEqual(folderAction["title"]?.stringValue, "Open Themes Folder")
        XCTAssertEqual(folderAction["kind"]?.stringValue, "open_path")
        XCTAssertEqual(folderAction["value"]?.stringValue, fx.userThemes.path)

        let list = try await spawned.connection.sendRequest(method: "theme.list")
        let themes = list["themes"]?.arrayValue ?? []
        XCTAssertGreaterThanOrEqual(themes.count, 12)
        let listedLight = try XCTUnwrap(themes.first { $0["id"]?.stringValue == "user-light" })
        XCTAssertEqual(listedLight["name"]?.stringValue, "user-light")
        XCTAssertEqual(listedLight["displayName"]?.stringValue, "User Light")
        XCTAssertEqual(listedLight["appearance"]?.stringValue, "light")
        XCTAssertEqual(listedLight["isBuiltin"]?.boolValue, false)
        XCTAssertEqual(listedLight["palette"]?.arrayValue?.count, ThemeCore.paletteRoles.count)

        let current = try await spawned.connection.sendRequest(method: "theme.current")
        XCTAssertEqual(current["id"]?.stringValue, "bundled-dark")
        XCTAssertEqual(current["displayName"]?.stringValue, "Bundled Dark")
        XCTAssertEqual(current["appearance"]?.stringValue, "dark")
        XCTAssertEqual(current["palette"]?.arrayValue?.count, ThemeCore.paletteRoles.count)

        spawned.host.setCurrentTheme(nil)
        let noCurrent = try await spawned.connection.sendRequest(method: "theme.current")
        XCTAssertNil(noCurrent["id"]?.stringValue)

        let cardsInvoke = try await spawned.connection.sendRequest(method: "invoke", params: .object([
            "id": .string("h-cards"),
            "action": .object([
                "id": .string("cards"),
                "kind": .string("custom"),
                "value": .string("cards"),
            ]),
            "item": .object(["id": .string("theme-cards"), "title": .string("Theme Cards")]),
        ]))
        XCTAssertEqual(cardsInvoke["ok"]?.boolValue, false)
        XCTAssertTrue(cardsInvoke["message"]?.stringValue?.contains("Theme Cards") == true)

        let paletteInvoke = try await spawned.connection.sendRequest(method: "invoke", params: .object([
            "id": .string("h-palette"),
            "action": .object([
                "id": .string("apply-palette"),
                "kind": .string("custom"),
                "value": .string("user-light"),
            ]),
            "item": .object(["id": .string("user-light"), "title": .string("User Light")]),
        ]))
        XCTAssertEqual(paletteInvoke["ok"]?.boolValue, false)
        XCTAssertTrue(paletteInvoke["message"]?.stringValue?.contains("theming") == true)

        try? spawned.stdin.fileHandleForWriting.close()
    }

    func testThemingDisabledOmitsApplyPaletteOverWire() async throws {
        let binary = try pluginBinary(named: "ThemePlugin")
        let fx = try makeFixture()
        let configDir = fx.root.appendingPathComponent("config", isDirectory: true)
        let spawned = try spawnedThemePlugin(
            binary: binary,
            configDir: configDir,
            bundledThemes: fx.bundledThemes
        )
        _ = try await initializeThemeWire(spawned.connection, host: spawned.host, settings: [:])
        let result = try await search(spawned.connection, query: "")
        let active = try XCTUnwrap(result["items"]?.arrayValue?.first { $0["id"]?.stringValue == "bundled-dark" })
        XCTAssertEqual(active["actions"]?.arrayValue?.map { $0["id"]?.stringValue }, ["select"])
        let select = try XCTUnwrap(active["actions"]?.arrayValue?.first)
        XCTAssertEqual(select["kind"]?.stringValue, "theme.apply")
        XCTAssertEqual(select["value"]?.stringValue, "bundled-dark")
        try? spawned.stdin.fileHandleForWriting.close()
    }

    func testSettingsReloadFlipsApplyPaletteAndBundledDirectorySettingWinsOverEnv() async throws {
        let binary = try pluginBinary(named: "ThemePlugin")
        let fx = try makeFixture()
        let configDir = fx.root.appendingPathComponent("config", isDirectory: true)
        let emptyEnvDir = fx.root.appendingPathComponent("empty-bundled", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyEnvDir, withIntermediateDirectories: true)
        let spawned = try spawnedThemePlugin(
            binary: binary,
            configDir: configDir,
            bundledThemes: fx.bundledThemes,
            environmentDirectory: emptyEnvDir
        )
        _ = try await initializeThemeWire(spawned.connection, host: spawned.host, settings: [
            "theming_enabled": .bool(false),
            "themes_directory": .string(fx.userThemes.path),
            "bundled_themes_directory": .string(fx.bundledThemes.path),
        ])

        // The setting wins over PALETTE_THEMES_DIR (which points at an empty folder).
        let initial = try await search(spawned.connection, query: "")
        let active = try XCTUnwrap(initial["items"]?.arrayValue?.first { $0["id"]?.stringValue == "bundled-dark" })
        XCTAssertEqual(active["actions"]?.arrayValue?.map { $0["id"]?.stringValue }, ["select"])
        XCTAssertTrue(initial["items"]?.arrayValue?.contains { $0["id"]?.stringValue == "user-light" } == true)

        // A settings reload flips theming_enabled live and adds apply-palette.
        let enabledReload = try await spawned.connection.sendRequest(method: "reload", params: .object([
            "reason": .string("settings"),
            "settings": .object([
                "theming_enabled": .bool(true),
                "themes_directory": .string(fx.userThemes.path),
                "bundled_themes_directory": .string(fx.bundledThemes.path),
            ]),
        ]))
        XCTAssertEqual(enabledReload["ok"]?.boolValue, true)
        let enabled = try await search(spawned.connection, query: "", id: "h-theme-enabled")
        let enabledActive = try XCTUnwrap(enabled["items"]?.arrayValue?.first { $0["id"]?.stringValue == "bundled-dark" })
        XCTAssertEqual(enabledActive["actions"]?.arrayValue?.map { $0["id"]?.stringValue }, ["select", "apply-palette"])

        let disabledReload = try await spawned.connection.sendRequest(method: "reload", params: .object([
            "reason": .string("settings"),
            "settings": .object([
                "theming_enabled": .bool(false),
                "themes_directory": .string(fx.userThemes.path),
                "bundled_themes_directory": .string(fx.bundledThemes.path),
            ]),
        ]))
        XCTAssertEqual(disabledReload["ok"]?.boolValue, true)
        let disabled = try await search(spawned.connection, query: "", id: "h-theme-disabled")
        let disabledActive = try XCTUnwrap(disabled["items"]?.arrayValue?.first { $0["id"]?.stringValue == "bundled-dark" })
        XCTAssertEqual(disabledActive["actions"]?.arrayValue?.map { $0["id"]?.stringValue }, ["select"])
        try? spawned.stdin.fileHandleForWriting.close()
    }

    func testHostSettingsReloadUpdatesRunningThemePlugin() async throws {
        let binary = try pluginBinary(named: "ThemePlugin")
        let fx = try makeFixture()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-theme-host-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let pluginDir = bundled.appendingPathComponent("theme", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let resourceManifest = repoRoot().appendingPathComponent("Resources/Plugins/theme/plugin.toml")
        try FileManager.default.copyItem(at: resourceManifest, to: pluginDir.appendingPathComponent("plugin.toml"))
        let targetBinary = pluginDir.appendingPathComponent("theme-plugin")
        try FileManager.default.copyItem(at: binary, to: targetBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)

        final class SettingsBridge: HostBridge, @unchecked Sendable {
            func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
            func notify(_ message: String) async {}
            func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
            func currentTheme() async -> String? { "bundled-dark" }
        }

        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let store = try PluginStore(path: paths.stateDir.appendingPathComponent("plugins.db").path)
        let host = PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: SettingsBridge(),
            consent: { _ in .allow },
            settings: [
                "theming_enabled": .bool(true),
                "themes_directory": .string(fx.userThemes.path),
                "bundled_themes_directory": .string(fx.bundledThemes.path),
            ]
        )
        addTeardownBlock { await host.shutdownAll() }
        let provider = try XCTUnwrap(host.providers.first { $0.descriptor.id == "theme" })

        let enabledRows = try await provider.search(SearchRequest(text: "", isBound: true, trigger: "theme"))
        let enabledActive = try XCTUnwrap(enabledRows.first { $0.id == "bundled-dark" })
        XCTAssertEqual(enabledActive.actions.map(\.id), ["select", "apply-palette"])

        _ = host.updateConfiguration(
            PluginConfiguration(),
            settings: [
                "theming_enabled": .bool(false),
                "themes_directory": .string(fx.userThemes.path),
                "bundled_themes_directory": .string(fx.bundledThemes.path),
            ]
        )
        await host.waitForBackgroundTasks()
        let disabledRows = try await provider.search(SearchRequest(text: "", isBound: true, trigger: "theme"))
        let disabledActive = try XCTUnwrap(disabledRows.first { $0.id == "bundled-dark" })
        XCTAssertEqual(disabledActive.actions.map(\.id), ["select"])
    }
}
