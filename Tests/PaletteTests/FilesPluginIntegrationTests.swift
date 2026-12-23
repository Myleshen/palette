import Foundation
import XCTest
import PaletteCore
import PalettePathEngine
import PalettePluginSDK
import PaletteRuntime

private final class FilesIntegrationBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var terminalsStorage: [(command: [String], cwd: String?, title: String?)] = []
    private var openPathsStorage: [String] = []
    private var revealPathsStorage: [String] = []
    private var openResult = true
    private var revealResult = true
    private var promptsStorage: [(title: String, placeholder: String?)] = []
    private var promptAnswers: [String?] = []
    private var confirmationsStorage: [(title: String, message: String?, confirmTitle: String?, destructive: Bool)] = []
    private var confirmResult = false
    private var notificationsStorage: [String] = []

    func setOpenResult(_ value: Bool) { lock.withLock { openResult = value } }
    func setRevealResult(_ value: Bool) { lock.withLock { revealResult = value } }
    func setConfirmResult(_ value: Bool) { lock.withLock { confirmResult = value } }
    func enqueuePrompt(_ value: String?) { lock.withLock { promptAnswers.append(value) } }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock {
            promptsStorage.append((title, placeholder))
            return promptAnswers.isEmpty ? nil : promptAnswers.removeFirst()
        }
    }

    func notify(_ message: String) async {
        lock.withLock { notificationsStorage.append(message) }
    }

    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        lock.withLock {
            confirmationsStorage.append((title, message, confirmTitle, destructive))
            return confirmResult
        }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}

    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        lock.withLock { terminalsStorage.append((command, cwd, title)) }
        return true
    }

    func openPath(_ path: String) async -> Bool {
        lock.withLock {
            openPathsStorage.append(path)
            return openResult
        }
    }

    func revealPath(_ path: String) async -> Bool {
        lock.withLock {
            revealPathsStorage.append(path)
            return revealResult
        }
    }

    var terminals: [(command: [String], cwd: String?, title: String?)] {
        lock.withLock { terminalsStorage }
    }

    var openPaths: [String] { lock.withLock { openPathsStorage } }
    var revealPaths: [String] { lock.withLock { revealPathsStorage } }
    var prompts: [(title: String, placeholder: String?)] { lock.withLock { promptsStorage } }
    var confirmations: [(title: String, message: String?, confirmTitle: String?, destructive: Bool)] {
        lock.withLock { confirmationsStorage }
    }
    var notifications: [String] { lock.withLock { notificationsStorage } }
    func clearNotifications() { lock.withLock { notificationsStorage.removeAll() } }
}

private actor FilesConsentLog {
    private(set) var requests: [PluginConsentRequest] = []
    private let decision: PermissionDecision

    init(decision: PermissionDecision = .allow) {
        self.decision = decision
    }

    func ask(_ request: PluginConsentRequest) -> PermissionDecision {
        requests.append(request)
        return decision
    }
}

final class FilesPluginIntegrationTests: XCTestCase {
    private var originalEnvironment: [String: String] = [:]

    override func setUp() {
        super.setUp()
        originalEnvironment = ProcessInfo.processInfo.environment
    }

    override func tearDown() {
        for key in [
            "PATH", "PALETTE_CACHE_DIR",
            "PALETTE_STATE_DIR", "PALETTE_CONFIG_DIR", "PALETTE_PLUGIN_ID",
        ] {
            if let value = originalEnvironment[key] {
                setenv(key, value, 1)
            } else {
                unsetenv(key)
            }
        }
        super.tearDown()
    }

    // MARK: - Fixture helpers

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func pluginBinary() throws -> URL {
        let root = repoRoot()
        let candidates = [
            root.appendingPathComponent(".build-m5c/debug/FilesPlugin"),
            root.appendingPathComponent(".build-m5c/arm64-apple-darwin/debug/FilesPlugin"),
            root.appendingPathComponent(".build-m5c/arm64-apple-macosx/debug/FilesPlugin"),
            root.appendingPathComponent(".build-m5c/x86_64-apple-macosx/debug/FilesPlugin"),
            root.appendingPathComponent(".build-m5b/debug/FilesPlugin"),
            root.appendingPathComponent(".build/debug/FilesPlugin"),
            root.appendingPathComponent(".build/arm64-apple-darwin/debug/FilesPlugin"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/FilesPlugin"),
            root.appendingPathComponent(".build/x86_64-apple-macosx/debug/FilesPlugin"),
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw XCTSkip("FilesPlugin executable not built; run `swift build --product FilesPlugin`")
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-files-plugin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makePaths(_ root: URL) throws -> PalettePaths {
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        return paths
    }

    private func makeStore(_ root: URL) throws -> PluginStore {
        let state = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        return try PluginStore(path: state.appendingPathComponent("plugins.db").path)
    }

    private func installPlugins(_ root: URL, binary: URL, ids: [String] = ["neo", "neof"]) throws -> URL {
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        for id in ids {
            let dir = bundled.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifestSource = repoRoot().appendingPathComponent("Resources/Plugins/\(id)/plugin.toml")
            try FileManager.default.copyItem(at: manifestSource, to: dir.appendingPathComponent("plugin.toml"))
            let targetBinary = dir.appendingPathComponent("files-plugin")
            try FileManager.default.copyItem(at: binary, to: targetBinary)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)
        }
        return bundled
    }

    private func writeFixtureText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// An empty bin directory proves the plugin needs no `fd` or `fzf` on PATH.
    private func writeEmptyBin(in root: URL) throws -> URL {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        return bin
    }

    private func configureEnvironment(root: URL, bin: URL) {
        let path = bin.path + ":/usr/bin:/bin"
        setenv("PATH", path, 1)
        setenv("PALETTE_CACHE_DIR", root.appendingPathComponent("plugin-cache").path, 1)
        setenv("PALETTE_STATE_DIR", root.appendingPathComponent("plugin-state").path, 1)
    }

    private func makeSettings(
        paths: PalettePaths,
        home: URL,
        roots: [String],
        editor: String = "neovide",
        indexingConsent: Bool = true,
        bin: URL,
        maxDepth: Int = 8,
        excluding: [String] = []
    ) -> [String: JSONValue] {
        let scope: JSONValue = .object([
            "roots": .array(roots.map { .string($0) }),
            "exclude": .array(excluding.map { .string($0) }),
            "include": .array([]),
            "include_hidden": .bool(false),
            "max_depth": .int(maxDepth),
            "respect_gitignore": .bool(false),
        ])
        return [
            "cwd": .string(paths.cacheDir.path),
            "devx_config": .string(paths.configDir.appendingPathComponent("devx.toml").path),
            "tools_path": .array([.string(bin.path)]),
            "scopes": .object(["home": scope, "projects": scope]),
            "editor_open_with": .string(editor),
            "terminal_app": .string("kitty"),
            "indexing_home_consent": .bool(indexingConsent),
            "cache_dir": .string(paths.cacheDir.path),
            "config_dir": .string(paths.configDir.path),
            "home": .string(home.path),
        ]
    }

    private func makeHost(
        paths: PalettePaths,
        bundled: URL,
        store: PluginStore,
        bridge: FilesIntegrationBridge,
        settings: [String: JSONValue],
        pluginSettings: [String: [String: JSONValue]] = [:],
        consent: @escaping PluginConsentHandler = { _ in .allow }
    ) -> PluginHost {
        PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: consent,
            options: PluginHostOptions(
                requestTimeout: .seconds(6),
                handshakeTimeout: .seconds(4),
                idleTimeout: .seconds(120),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test",
            settings: settings,
            pluginSettings: pluginSettings
        )
    }

    private func provider(_ host: PluginHost, id: String) throws -> PluginProvider {
        let providers = host.providers.compactMap { $0 as? PluginProvider }
        return try XCTUnwrap(
            providers.first { $0.descriptor.id == id },
            "missing plugin '\(id)'; have \(host.providers.map(\.descriptor.id))"
        )
    }

    private func registry(
        host: PluginHost,
        prefer: [String: String] = [:],
        capabilitySelection: [String: String] = [:]
    ) -> ProviderRegistry {
        ProviderRegistry(
            providers: host.providers,
            prefix: "/",
            aliases: ProviderAliases.defaults,
            boundDeadline: .seconds(8),
            prefer: prefer,
            capabilitySelection: capabilitySelection
        )
    }

    private func searchSettled(
        _ registry: ProviderRegistry,
        raw: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> RegistrySearchResult {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = await registry.search(raw: raw)
        while Date() < deadline {
            if !latest.items.contains(where: { $0.id.hasSuffix(":indexing") }) {
                return latest
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
            latest = await registry.search(raw: raw)
        }
        XCTFail(
            "index did not settle for \(raw); rows: \(latest.items.map { "\($0.id)|\($0.title)" })",
            file: file,
            line: line
        )
        return latest
    }

    private func makeReadyFixture(
        ids: [String] = ["neo", "neof"],
        editor: String = "neovide",
        consentDecision: PermissionDecision = .allow,
        extraSettings: [String: JSONValue] = [:],
        pluginSettings: [String: [String: JSONValue]] = [:],
        consent: FilesConsentLog? = nil
    ) async throws -> (
        root: URL,
        home: URL,
        paths: PalettePaths,
        store: PluginStore,
        host: PluginHost,
        bridge: FilesIntegrationBridge,
        bin: URL,
        settings: [String: JSONValue],
        consent: FilesConsentLog
    ) {
        let root = try makeRoot()
        let rawHome = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: rawHome, withIntermediateDirectories: true)
        let home = URL(fileURLWithPath: PathCanonical.canonicalPath(rawHome.path), isDirectory: true)
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try pluginBinary()
        let bundled = try installPlugins(root, binary: binary, ids: ids)
        let bin = try writeEmptyBin(in: root)
        configureEnvironment(root: root, bin: bin)
        var settings = makeSettings(
            paths: paths,
            home: home,
            roots: [home.path],
            editor: editor,
            bin: bin
        )
        for (key, value) in extraSettings { settings[key] = value }
        let bridge = FilesIntegrationBridge()
        let log = consent ?? FilesConsentLog(decision: consentDecision)
        let host = makeHost(
            paths: paths,
            bundled: bundled,
            store: store,
            bridge: bridge,
            settings: settings,
            pluginSettings: pluginSettings,
            consent: { request in await log.ask(request) }
        )
        addTeardownBlock { await host.shutdownAll() }
        return (root, home, paths, store, host, bridge, bin, settings, log)
    }

    // MARK: - Manifest, rail and trigger metadata

    func testBundledManifestsValidateWithSettingsSchema() throws {
        let root = try makeRoot()
        let binary = try pluginBinary()
        let bundled = try installPlugins(root, binary: binary)
        for (id, name, trigger, kind) in [
            ("neo", "Editor", "edit", "any"),
            ("neof", "Editor Folders", "editf", "directories"),
        ] {
            let result = PluginManifestLoader.load(
                fromDirectory: bundled.appendingPathComponent(id),
                isBundled: true
            )
            XCTAssertTrue(result.isValid, "\(id): \(result.diagnostics.map(\.rendered))")
            let manifest = try XCTUnwrap(result.manifest)
            XCTAssertEqual(manifest.id, id)
            XCTAssertEqual(manifest.name, name)
            XCTAssertEqual(manifest.capabilities, ["files"])
            XCTAssertEqual(manifest.permissions, ["files.read", "files.write", "terminal", "notify"])
            XCTAssertEqual(manifest.priority, 60)
            XCTAssertEqual(manifest.triggers.map(\.trigger), [trigger])
            XCTAssertEqual(manifest.triggers.first?.capability, "files")
            XCTAssertEqual(manifest.triggers.first?.shortName, name)
            XCTAssertEqual(manifest.settingsSchema["kind"]?.defaultValue?.stringValue, kind)
            XCTAssertEqual(manifest.settingsSchema["scope_name"]?.defaultValue?.stringValue, "home")
            XCTAssertEqual(manifest.settingsSchema["max_results"]?.defaultValue?.intValue, 2000)
            XCTAssertEqual(manifest.settingsSchema["max_entries"]?.defaultValue?.intValue, 150_000)
            XCTAssertEqual(manifest.settingsSchema["refresh_interval"]?.defaultValue?.intValue, 300)
            XCTAssertEqual(manifest.settingsSchema["freeform"]?.defaultValue?.boolValue, true)
        }
    }

    func testRailMetadataAndTriggersAliasesAndGenericRouting() async throws {
        let ready = try await makeReadyFixture()
        let host = ready.host
        let neo = try provider(host, id: "neo")
        let neof = try provider(host, id: "neof")
        XCTAssertEqual(neo.descriptor.name, "Editor")
        XCTAssertEqual(neo.descriptor.trigger, "edit")
        XCTAssertEqual(neo.descriptor.icon, "symbol:pencil")
        XCTAssertEqual(neo.descriptor.shortName, "Editor")
        XCTAssertEqual(neo.descriptor.priority, 60)
        XCTAssertEqual(neo.descriptor.capabilities, ["files"])
        XCTAssertEqual(neof.descriptor.name, "Editor Folders")
        XCTAssertEqual(neof.descriptor.trigger, "editf")
        XCTAssertNil(neof.descriptor.icon)
        XCTAssertEqual(neof.descriptor.priority, 60)

        let entries = ProviderRail.entries(for: host.providers.map(\.descriptor))
        let neoEntry = try XCTUnwrap(entries.first { $0.id == "neo" })
        let neofEntry = try XCTUnwrap(entries.first { $0.id == "neof" })
        XCTAssertEqual(neoEntry.title, "Editor")
        XCTAssertEqual(neoEntry.trigger, "edit")
        XCTAssertEqual(neoEntry.icon, "symbol:pencil")
        XCTAssertEqual(neofEntry.title, "Editor Folders")
        XCTAssertEqual(neofEntry.trigger, "editf")
        XCTAssertNil(neofEntry.icon)
        XCTAssertFalse(neoEntry.isGroup)
        XCTAssertFalse(neofEntry.isGroup)

        let defaultRegistry = registry(host: host)
        XCTAssertEqual(defaultRegistry.parser.parse("/edit foo").providerID, "neo")
        XCTAssertEqual(defaultRegistry.parser.parse("/editf foo").providerID, "neof")
        XCTAssertEqual(defaultRegistry.parser.parse("/neo").providerID, "neo")
        XCTAssertEqual(defaultRegistry.parser.parse("/neof").providerID, "neof")
        XCTAssertEqual(defaultRegistry.parser.parse("/editor").providerID, "neo")
        XCTAssertEqual(defaultRegistry.parser.parse("/folders").providerID, "neof")
        XCTAssertEqual(defaultRegistry.parser.parse("/files foo").providerID, "neo")

        let preferredRegistry = registry(host: host, prefer: ["files": "neof"])
        XCTAssertEqual(preferredRegistry.parser.parse("/files foo").providerID, "neof")
        XCTAssertEqual(preferredRegistry.parser.parse("/edit foo").providerID, "neo")
        XCTAssertEqual(preferredRegistry.parser.parse("/editf foo").providerID, "neof")

        let selectedRegistry = registry(host: host, capabilitySelection: ["files": "neof"])
        XCTAssertEqual(selectedRegistry.parser.parse("/files foo").providerID, "neof")

        await host.shutdownAll()
    }

    // MARK: - Rows, actions, browse, freeform, permissions

    func testRowsActionsBrowseFreeformAndConsentThroughPluginHost() async throws {
        let ready = try await makeReadyFixture()
        let home = ready.home
        try writeFixtureText("swift", to: home.appendingPathComponent("Alpha/App.swift"))
        try writeFixtureText("nested", to: home.appendingPathComponent("Alpha/Deep/Nested.txt"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Beta"), withIntermediateDirectories: true)
        try writeFixtureText("markdown", to: home.appendingPathComponent("notes.md"))
        let outside = ready.root.appendingPathComponent("outside/extra.txt")
        try writeFixtureText("outside", to: outside)

        let registry = registry(host: ready.host)
        let result = await searchSettled(registry, raw: "/edit")
        XCTAssertFalse(result.items.isEmpty)
        let filePath = home.appendingPathComponent("notes.md").path
        let fileRow = try XCTUnwrap(result.items.first { $0.id == filePath })
        XCTAssertEqual(fileRow.providerID, "neo")
        XCTAssertEqual(fileRow.title, "notes.md")
        XCTAssertEqual(fileRow.subtitle, "~/notes.md")
        XCTAssertEqual(fileRow.icon, .file(filePath))
        XCTAssertEqual(fileRow.badge, "MD")
        XCTAssertEqual(fileRow.preview, .files(paths: [filePath]))
        XCTAssertEqual(fileRow.path, filePath)
        XCTAssertEqual(fileRow.isDirectory, false)
        XCTAssertNotNil(fileRow.size)
        XCTAssertNotNil(fileRow.modified)
        XCTAssertEqual(fileRow.actions.map(\.id), [
            "open", "reveal", "copy-extra", "term-here",
            "rename", "duplicate", "move-to", "copy-to", "trash",
        ])
        XCTAssertEqual(fileRow.actions[0].title, "Open with neovide")
        XCTAssertEqual(fileRow.actions[0].kind, .openPathWith)
        XCTAssertEqual(fileRow.actions[0].value, .object(["path": filePath, "app": "neovide"]))
        XCTAssertEqual(fileRow.actions[1].kind, .reveal)
        XCTAssertEqual(fileRow.actions[1].value, .text(filePath))
        XCTAssertEqual(fileRow.actions[2].kind, .copyText)
        XCTAssertEqual(fileRow.actions[2].value, .text(filePath))
        XCTAssertEqual(fileRow.actions[3].kind, .custom)
        XCTAssertEqual(fileRow.actions[3].value, .object(["path": home.path]))
        for action in fileRow.actions.dropFirst(4) {
            XCTAssertEqual(action.kind, .custom)
            XCTAssertEqual(action.value, .object(["path": filePath]))
        }
        XCTAssertEqual(fileRow.actions[8].title, "Move to Trash…")
        XCTAssertTrue(fileRow.isSelectable)

        let dirPath = home.appendingPathComponent("Alpha").path
        let dirRow = try XCTUnwrap(result.items.first { $0.id == dirPath })
        XCTAssertEqual(dirRow.title, "Alpha")
        XCTAssertEqual(dirRow.icon, .symbol("folder.fill"))
        XCTAssertEqual(dirRow.badge, "folder")
        XCTAssertEqual(dirRow.isDirectory, true)
        XCTAssertEqual(dirRow.actions.last?.value, .object(["path": dirPath]))

        // `/editf` is the directories-only implementation.
        let folders = await searchSettled(registry, raw: "/editf")
        XCTAssertFalse(folders.items.isEmpty)
        XCTAssertTrue(folders.items.allSatisfy { $0.providerID == "neof" })
        XCTAssertTrue(folders.items.allSatisfy { $0.icon == .symbol("folder.fill") })
        XCTAssertTrue(folders.items.contains { $0.id == dirPath })
        XCTAssertFalse(folders.items.contains { $0.id == filePath })

        // `/files` reaches the selected generic implementation (neo by default).
        let generic = await searchSettled(registry, raw: "/files alpha")
        XCTAssertTrue(generic.items.contains { $0.providerID == "neo" })

        // Browse a directory: direct children come before grandchildren.
        let browse = await searchSettled(registry, raw: "/edit \(dirPath)/")
        let titles = browse.items.map(\.title)
        let deep = try XCTUnwrap(titles.firstIndex(of: "Deep"))
        let nested = try XCTUnwrap(titles.firstIndex(of: "Nested.txt"))
        let app = try XCTUnwrap(titles.firstIndex(of: "App.swift"))
        XCTAssertLessThan(deep, nested)
        XCTAssertLessThan(app, nested)

        // Freeform exact path outside the indexed scope is prepended.
        let freeform = await searchSettled(registry, raw: "/edit \(outside.path)")
        XCTAssertEqual(freeform.items.first?.id, outside.path)
        XCTAssertEqual(freeform.items.first?.title, "extra.txt")
        XCTAssertEqual(freeform.items.first?.badge, "TXT")

        // Consent was requested once per plugin with every declared permission.
        let requests = await ready.consent.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(Set(requests.map(\.pluginID)), ["neo", "neof"])
        for request in requests {
            XCTAssertEqual(Set(request.permissions), ["files.read", "files.write", "terminal", "notify"])
            XCTAssertEqual(request.descriptions.count, request.permissions.count)
        }
        for permission in ["files.read", "files.write", "terminal", "notify"] {
            let decision = try await ready.store.decision(
                pluginID: "neo",
                version: "3.0.0",
                permission: permission
            )
            XCTAssertEqual(decision, .allow)
        }

        // Editor subtitle parity: editors that reuse their window say so.
        await ready.host.shutdownAll()
    }

    func testEditorSubtitleUsesConfiguredEditor() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"], editor: "Visual Studio Code")
        let home = ready.home
        try writeFixtureText("x", to: home.appendingPathComponent("App.swift"))
        let registry = registry(host: ready.host)
        let result = await searchSettled(registry, raw: "/edit")
        let row = try XCTUnwrap(result.items.first { $0.id == home.appendingPathComponent("App.swift").path }, "want \(home.appendingPathComponent("App.swift").path) got \(result.items.map(\.id))")
        XCTAssertTrue(row.subtitle?.hasSuffix(" · reuses the open window") == true)
        XCTAssertEqual(row.actions.first?.title, "Open with Visual Studio Code")
        await ready.host.shutdownAll()
    }

    // MARK: - No external tools, home consent, denied permission

    func testSearchWorksWithoutFdOrFzfOnPath() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"])
        let fixtures = ["alpha.swift", "beta-notes.md", "gamma.txt"]
        for name in fixtures {
            try writeFixtureText("x", to: ready.home.appendingPathComponent(name))
        }
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: ready.bin.appendingPathComponent("fd").path))
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: ready.bin.appendingPathComponent("fzf").path))
        let hostRegistry = registry(host: ready.host)
        let result = await searchSettled(hostRegistry, raw: "/edit alpha")
        XCTAssertFalse(result.items.contains { $0.id == "install-tools" })
        XCTAssertFalse(result.items.contains { $0.title == "Install fd" })
        XCTAssertEqual(result.items.first { $0.id == ready.home.appendingPathComponent("alpha.swift").path }?.title, "alpha.swift")
        await ready.host.shutdownAll()
    }

    func testHomeIndexingConsentRowWhenOff() async throws {
        let ready = try await makeReadyFixture(
            ids: ["neo"],
            extraSettings: ["indexing_home_consent": .bool(false)]
        )
        try writeFixtureText("x", to: ready.home.appendingPathComponent("App.swift"))
        let hostRegistry = registry(host: ready.host)
        let result = await hostRegistry.search(raw: "/edit foo")
        let row = try XCTUnwrap(result.items.first)
        XCTAssertEqual(row.id, "neo:home-consent")
        XCTAssertEqual(row.title, "Home indexing is off")
        XCTAssertEqual(row.icon, .symbol("lock.shield"))
        XCTAssertEqual(row.trouble?.settingsAnchor, "providers-indexing")
        let cacheFiles = (try? FileManager.default.contentsOfDirectory(
            at: ready.paths.cacheDir.appendingPathComponent("Paths"),
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(cacheFiles.isEmpty, "no walk or cache file without home consent")
        await ready.host.shutdownAll()
    }

    func testDeniedFilesPermissionShowsVisibleRowAndDiagnostic() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"], consentDecision: .deny)
        try writeFixtureText("x", to: ready.home.appendingPathComponent("App.swift"))
        let hostRegistry = registry(host: ready.host)
        let result = await hostRegistry.search(raw: "/edit foo")
        let permissionRow = try XCTUnwrap(result.items.first { $0.title == "Permission required" })
        XCTAssertEqual(permissionRow.badge, "PERMISSION")
        XCTAssertEqual(permissionRow.actions.first?.id, "open-settings")
        XCTAssertTrue(result.diagnostics.contains { $0.message.localizedCaseInsensitiveContains("denied") })
        XCTAssertTrue(ready.host.diagnostics.contains { $0.message.localizedCaseInsensitiveContains("denied") })
        let requests = await ready.consent.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(Set(requests.first?.permissions ?? []), ["files.read", "files.write", "terminal", "notify"])
        let decision = try await ready.store.decision(
            pluginID: "neo",
            version: "3.0.0",
            permission: "files.read"
        )
        XCTAssertEqual(decision, .deny)
        await ready.host.shutdownAll()
    }

    // MARK: - Disk cache, refresh notification and budgets

    func testDiskCacheWarmRefreshNotificationAndThousandFiles() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"])
        let home = ready.home
        for index in 0..<1000 {
            let url = home.appendingPathComponent(String(format: "scale-file-%04d.txt", index))
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
        let hostRegistry = registry(host: ready.host)
        let updated = expectation(forNotification: PluginHost.providerUpdatedNotification, object: "neo")
        let coldStart = Date()
        let cold = await hostRegistry.search(raw: "/edit")
        let coldElapsed = Date().timeIntervalSince(coldStart)
        XCTAssertLessThan(coldElapsed, 2.0, "cold query returns without waiting for the walk")
        if cold.items.contains(where: { $0.id.hasSuffix(":indexing") }) {
            await fulfillment(of: [updated], timeout: 15)
        } else {
            // Prewarm may already have finished the background walk.
            XCTAssertEqual(cold.items.count, 1000)
        }

        let clock = ContinuousClock()
        let warmStart = clock.now
        let warm = await hostRegistry.search(raw: "/edit")
        let warmMs = Double(clock.now.duration(to: warmStart).components.seconds) * 1000
            + Double(clock.now.duration(to: warmStart).components.attoseconds) / 1e15
        XCTAssertEqual(warm.items.count, 1000)
        XCTAssertLessThan(warmMs, 2_000, "warm query ranks from memory")
        let filtered = await hostRegistry.search(raw: "/edit scale-file-0999")
        XCTAssertEqual(filtered.items.first?.title, "scale-file-0999.txt")

        let cacheDir = ready.paths.cacheDir.appendingPathComponent("Paths")
        let cached = try FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(cached.count, 1)
        XCTAssertEqual(cached.first?.pathExtension, "sqlite")
        await ready.host.shutdownAll()

        // A fresh host (next launch) serves the disk snapshot without returning
        // an indexing row and refreshes in the background.
        let bridge = FilesIntegrationBridge()
        let store = try makeStore(ready.root.appendingPathComponent("store2", isDirectory: true))
        try FileManager.default.createDirectory(
            at: ready.root.appendingPathComponent("store2/state", isDirectory: true),
            withIntermediateDirectories: true
        )
        let host2 = makeHost(
            paths: ready.paths,
            bundled: ready.root.appendingPathComponent("bundled", isDirectory: true),
            store: store,
            bridge: bridge,
            settings: ready.settings
        )
        addTeardownBlock { await host2.shutdownAll() }
        let registry2 = registry(host: host2)
        let refreshed = expectation(forNotification: PluginHost.providerUpdatedNotification, object: "neo")
        let started = Date()
        let cachedResult = await registry2.search(raw: "/edit")
        let cachedElapsed = Date().timeIntervalSince(started)
        XCTAssertFalse(cachedResult.items.contains { $0.id.hasSuffix(":indexing") })
        XCTAssertEqual(cachedResult.items.count, 1000, "disk cache warms the first query")
        XCTAssertLessThan(cachedElapsed, 2.0, "disk snapshot must not wait for a walk")
        await fulfillment(of: [refreshed], timeout: 15)
        await host2.shutdownAll()
    }

    // MARK: - Settings delivery and reload

    func testSettingsReloadUpdatesScopesAndEditorWithoutRestart() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"])
        let homeA = ready.root.appendingPathComponent("scope-a", isDirectory: true)
        let homeB = ready.root.appendingPathComponent("scope-b", isDirectory: true)
        try FileManager.default.createDirectory(at: homeA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeB, withIntermediateDirectories: true)
        try writeFixtureText("a", to: homeA.appendingPathComponent("a.txt"))
        try writeFixtureText("b", to: homeB.appendingPathComponent("b.txt"))

        var settings = ready.settings
        var scopeHome = try XCTUnwrap(settings["scopes"]?["home"]?.objectValue)
        scopeHome["roots"] = .array([.string(homeA.path)])
        var scopes = try XCTUnwrap(settings["scopes"]?.objectValue)
        scopes["home"] = .object(scopeHome)
        scopes["projects"] = .object(scopeHome)
        settings["scopes"] = .object(scopes)
        settings["editor_open_with"] = .string("neovide")
        ready.host.updateConfiguration(PluginConfiguration(), settings: settings)
        await ready.host.waitForBackgroundTasks()

        let hostRegistry = registry(host: ready.host)
        let first = await searchSettled(hostRegistry, raw: "/edit")
        let firstRow = try XCTUnwrap(first.items.first { $0.title == "a.txt" })
        XCTAssertEqual(firstRow.actions.first?.title, "Open with neovide")
        XCTAssertTrue(hostRegistry.providers.contains { $0.descriptor.id == "neo" })
        XCTAssertTrue(ready.host.isRunning(id: "neo"))

        // Same process receives reload with updated settings.
        var updated = settings
        var updatedHome = try XCTUnwrap(updated["scopes"]?["home"]?.objectValue)
        updatedHome["roots"] = .array([.string(homeB.path)])
        var updatedScopes = try XCTUnwrap(updated["scopes"]?.objectValue)
        updatedScopes["home"] = .object(updatedHome)
        updatedScopes["projects"] = .object(updatedHome)
        updated["scopes"] = .object(updatedScopes)
        updated["editor_open_with"] = .string("vscode")
        ready.host.updateConfiguration(PluginConfiguration(), settings: updated)
        await ready.host.waitForBackgroundTasks()
        XCTAssertTrue(ready.host.isRunning(id: "neo"), "settings reload keeps the process")
        XCTAssertEqual(ready.host.status(for: "neo"), .ready)

        let second = await searchSettled(hostRegistry, raw: "/edit")
        XCTAssertTrue(second.items.contains { $0.title == "b.txt" })
        XCTAssertFalse(second.items.contains { $0.title == "a.txt" })
        let secondRow = try XCTUnwrap(second.items.first { $0.title == "b.txt" })
        XCTAssertEqual(secondRow.actions.first?.title, "Open with vscode")
        await ready.host.shutdownAll()
    }

    func testPerPluginSettingsOverrideManifestDefaults() async throws {
        let ready = try await makeReadyFixture(
            ids: ["neo"],
            pluginSettings: [
                "neo": [
                    "editor_open_with": .string("Zed"),
                    "kind": .string("directories"),
                ],
            ]
        )
        let home = ready.home
        try writeFixtureText("x", to: home.appendingPathComponent("file.txt"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("folder"), withIntermediateDirectories: true)
        let hostRegistry = registry(host: ready.host)
        let result = await searchSettled(hostRegistry, raw: "/edit")
        XCTAssertFalse(result.items.contains { $0.title == "file.txt" })
        let folder = try XCTUnwrap(result.items.first { $0.title == "folder" })
        XCTAssertEqual(folder.actions.first?.title, "Open with Zed")
        await ready.host.shutdownAll()
    }

    // MARK: - Capability operations over the wire

    func testFilesCapabilityOpsOverWire() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"])
        let home = ready.home
        let fixture = home.appendingPathComponent("Alpha/App.swift")
        try writeFixtureText("x", to: fixture)
        let provider = try provider(ready.host, id: "neo")

        let roots = try await provider.capabilityRequest("files.roots")
        XCTAssertEqual(roots["roots"]?.arrayValue?.compactMap(\.stringValue), [home.path])
        XCTAssertEqual(roots["scope"]?.stringValue, "home")
        XCTAssertEqual(roots["kind"]?.stringValue, "any")

        var rows: [JSONValue] = []
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let result = try await provider.capabilityRequest("files.search", params: .object([
                "query": .string("app"),
                "limit": .int(20),
            ]))
            rows = result["items"]?.arrayValue ?? []
            if !rows.contains(where: { $0["id"]?.stringValue?.hasSuffix(":indexing") == true }) {
                break
            }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        let row = try XCTUnwrap(rows.first { $0["id"]?.stringValue == fixture.path })
        XCTAssertEqual(row["title"]?.stringValue, "App.swift")
        XCTAssertEqual(row["path"]?.stringValue, fixture.path)
        XCTAssertEqual(row["isDirectory"]?.boolValue, false)
        XCTAssertNotNil(row["size"]?.intValue)
        XCTAssertNotNil(row["modified"]?.doubleValue)
        XCTAssertEqual(row["actions"]?.arrayValue?.first?["kind"]?.stringValue, "open_path_with")

        let opened = try await provider.capabilityRequest("files.open", params: .object([
            "path": .string(fixture.path),
        ]))
        XCTAssertEqual(opened["ok"]?.boolValue, true)
        XCTAssertEqual(ready.bridge.openPaths, [fixture.path])

        let revealed = try await provider.capabilityRequest("files.reveal", params: .object([
            "path": .string(fixture.path),
        ]))
        XCTAssertEqual(revealed["ok"]?.boolValue, true)
        XCTAssertEqual(ready.bridge.revealPaths, [fixture.path])

        ready.bridge.setOpenResult(false)
        let refused = try await provider.capabilityRequest("files.open", params: .object([
            "path": .string(fixture.path),
        ]))
        XCTAssertEqual(refused["ok"]?.boolValue, false)
        ready.bridge.setOpenResult(true)

        do {
            _ = try await provider.capabilityRequest("files.reveal", params: .object([:]))
            XCTFail("missing path must be invalid params")
        } catch let error as ProviderError {
            XCTAssertTrue(error.localizedDescription.lowercased().contains("invalid params")
                || error.localizedDescription.lowercased().contains("path"))
        }
        await ready.host.shutdownAll()
    }

    // MARK: - File operations, drag payload and multi-select

    private func action(_ id: String, on item: PaletteItem) throws -> PaletteAction {
        try XCTUnwrap(item.actions.first { $0.id == id }, "missing action \(id) on \(item.title); have \(item.actions.map(\.id))")
    }

    private func waitForRow(
        _ registry: ProviderRegistry,
        raw: String,
        id: String,
        present: Bool = true,
        timeout: TimeInterval = 10
    ) async -> RegistrySearchResult? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let result = await searchSettled(registry, raw: raw, timeout: max(1, deadline.timeIntervalSinceNow))
            let has = result.items.contains { $0.id == id }
            if has == present { return result }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return nil
    }

    func testFileOperationsThroughPluginInvokeAndRefresh() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"])
        let home = ready.home
        let original = home.appendingPathComponent("notes.md")
        try writeFixtureText("one", to: original)
        let registry = registry(host: ready.host)
        let provider = try provider(ready.host, id: "neo")

        let initial = await searchSettled(registry, raw: "/edit")
        let row = try XCTUnwrap(initial.items.first { $0.id == original.path })
        XCTAssertEqual(row.actions.map(\.id), [
            "open", "reveal", "copy-extra", "term-here",
            "rename", "duplicate", "move-to", "copy-to", "trash",
        ])
        XCTAssertTrue(row.isSelectable)
        XCTAssertEqual(FileDragPayload.path(for: row), original.path)

        // Rename prompts, reports, and refreshes the index to the new path.
        ready.bridge.enqueuePrompt("renamed.md")
        let renamed = try await provider.invoke(item: row, action: try action("rename", on: row))
        XCTAssertTrue(renamed.ok, renamed.message ?? "")
        let renamedURL = home.appendingPathComponent("renamed.md")
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "one")
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertEqual(ready.bridge.prompts.last?.title, "Rename “notes.md”")
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("Renamed “notes.md” to “renamed.md”") })
        let afterRenameResult = await waitForRow(registry, raw: "/edit", id: renamedURL.path)
        let renamedRow = try XCTUnwrap(afterRenameResult?.items.first { $0.id == renamedURL.path })

        // Rename conflict fails loudly, leaves both files untouched, and reports an error.
        let other = home.appendingPathComponent("other.md")
        try writeFixtureText("other", to: other)
        ready.bridge.enqueuePrompt("other.md")
        let conflict = try await provider.invoke(item: renamedRow, action: try action("rename", on: renamedRow))
        XCTAssertFalse(conflict.ok)
        XCTAssertTrue(conflict.message?.contains("already exists") == true)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "other")
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("already exists") })

        // Duplicate adds a “ copy” suffix and a second duplicate numbers it.
        let dup1 = try await provider.invoke(item: renamedRow, action: try action("duplicate", on: renamedRow))
        XCTAssertTrue(dup1.ok, dup1.message ?? "")
        let copy1 = home.appendingPathComponent("renamed copy.md")
        XCTAssertEqual(try String(contentsOf: copy1, encoding: .utf8), "one")
        let dup2 = try await provider.invoke(item: renamedRow, action: try action("duplicate", on: renamedRow))
        XCTAssertTrue(dup2.ok, dup2.message ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("renamed copy 2.md").path))
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("Duplicated as “renamed copy.md”") })

        // Copy to a folder is collision-safe and never overwrites.
        let copyDest = home.appendingPathComponent("CopyDest", isDirectory: true)
        try FileManager.default.createDirectory(at: copyDest, withIntermediateDirectories: true)
        ready.bridge.enqueuePrompt(copyDest.path)
        let copied = try await provider.invoke(item: renamedRow, action: try action("copy-to", on: renamedRow))
        XCTAssertTrue(copied.ok, copied.message ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyDest.appendingPathComponent("renamed.md").path))
        ready.bridge.enqueuePrompt(copyDest.path)
        let copiedAgain = try await provider.invoke(item: renamedRow, action: try action("copy-to", on: renamedRow))
        XCTAssertTrue(copiedAgain.ok, copiedAgain.message ?? "")
        XCTAssertEqual(try String(contentsOf: copyDest.appendingPathComponent("renamed.md"), encoding: .utf8), "one")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyDest.appendingPathComponent("renamed copy.md").path))
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("Copied “renamed.md”") })

        // A missing or non-directory destination fails visibly and leaves the source.
        ready.bridge.enqueuePrompt(home.appendingPathComponent("MissingDir").path)
        let badMove = try await provider.invoke(item: renamedRow, action: try action("move-to", on: renamedRow))
        XCTAssertFalse(badMove.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("Not an existing folder") })

        // Move to a folder removes the source and reports success.
        let moveDest = home.appendingPathComponent("MoveDest", isDirectory: true)
        try FileManager.default.createDirectory(at: moveDest, withIntermediateDirectories: true)
        ready.bridge.enqueuePrompt(moveDest.path)
        let moved = try await provider.invoke(item: renamedRow, action: try action("move-to", on: renamedRow))
        XCTAssertTrue(moved.ok, moved.message ?? "")
        let movedURL = moveDest.appendingPathComponent("renamed.md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedURL.path))
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("Moved “renamed.md”") })
        let afterMoveResult = await waitForRow(registry, raw: "/edit", id: movedURL.path)
        let movedRow = try XCTUnwrap(afterMoveResult?.items.first { $0.id == movedURL.path })

        // Trash requires confirmation; cancelling leaves the file in place.
        ready.bridge.setConfirmResult(false)
        let cancelled = try await provider.invoke(item: movedRow, action: try action("trash", on: movedRow))
        XCTAssertTrue(cancelled.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedURL.path))
        let confirmation = try XCTUnwrap(ready.bridge.confirmations.last)
        XCTAssertTrue(confirmation.destructive)
        XCTAssertTrue(confirmation.title.contains("Move “renamed.md” to the Trash?"))
        XCTAssertEqual(confirmation.confirmTitle, "Move to Trash")

        // Rejecting a nonexistent path never prompts.
        let promptCount = ready.bridge.prompts.count
        let missing = PaletteAction(
            id: "rename",
            title: "Rename…",
            kind: .custom,
            value: .object(["path": home.appendingPathComponent("gone.md").path])
        )
        let missingResult = try await provider.invoke(item: movedRow, action: missing)
        XCTAssertFalse(missingResult.ok)
        XCTAssertEqual(ready.bridge.prompts.count, promptCount)
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("No longer exists") })
        await ready.host.shutdownAll()
    }

    func testSelectedIDsRoundTripAndBatchActionsThroughPlugin() async throws {
        let ready = try await makeReadyFixture(ids: ["neo"])
        let home = ready.home
        let alpha = home.appendingPathComponent("alpha.txt")
        let beta = home.appendingPathComponent("beta.txt")
        try writeFixtureText("alpha", to: alpha)
        try writeFixtureText("beta", to: beta)
        let registry = registry(host: ready.host)
        let provider = try provider(ready.host, id: "neo")

        let initial = await searchSettled(registry, raw: "/edit")
        XCTAssertFalse(initial.items.contains { $0.id == "neo:selection" })

        let selected = await registry.search(raw: "/edit", selectedIDs: [alpha.path, beta.path])
        let batch = try XCTUnwrap(selected.items.first { $0.id == "neo:selection" })
        XCTAssertEqual(batch.title, "2 items selected")
        XCTAssertFalse(batch.isSelectable)
        XCTAssertEqual(batch.actions.map(\.id), [
            "copy-selected-paths", "move-selected", "copy-selected", "trash-selected",
        ])
        let copiedPaths = try XCTUnwrap(batch.primaryAction)
        XCTAssertEqual(copiedPaths.kind, .copyText)
        XCTAssertEqual(Set(copiedPaths.value.text?.split(separator: "\n").map(String.init) ?? []), [alpha.path, beta.path])
        let copyAction = try XCTUnwrap(batch.actions.first { $0.id == "copy-selected" })
        XCTAssertEqual(copyAction.kind, .custom)
        XCTAssertEqual(Set(copyAction.value.list ?? []), [alpha.path, beta.path])
        let moveAction = try XCTUnwrap(batch.actions.first { $0.id == "move-selected" })
        XCTAssertEqual(moveAction.kind, .custom)
        XCTAssertEqual(Set(moveAction.value.list ?? []), [alpha.path, beta.path])

        let dest = home.appendingPathComponent("BatchDest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        ready.bridge.enqueuePrompt(dest.path)
        let moved = try await provider.invoke(item: batch, action: moveAction)
        XCTAssertTrue(moved.ok, moved.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: alpha.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: beta.path))
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("alpha.txt"), encoding: .utf8), "alpha")
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("beta.txt"), encoding: .utf8), "beta")
        XCTAssertTrue(ready.bridge.notifications.contains { $0.contains("Moved 2 items") })

        // Selected ids that vanish from the results do not keep a batch row.
        let none = await registry.search(raw: "/edit", selectedIDs: ["/not/selected"])
        XCTAssertFalse(none.items.contains { $0.id == "neo:selection" })
        await ready.host.shutdownAll()
    }

}
