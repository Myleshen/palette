import XCTest
import Foundation
import TOMLKit
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime

private final class CapabilityRecordingProvider: PaletteProvider, @unchecked Sendable {
    let descriptor: ProviderDescriptor
    private let lock = NSLock()
    private var storedRequests: [SearchRequest] = []
    private let rows: [PaletteItem]

    init(
        id: String,
        name: String? = nil,
        trigger: String? = nil,
        extraTriggers: [String] = [],
        priority: Int = 0,
        capabilities: [String] = [],
        rows: [PaletteItem]? = nil
    ) {
        descriptor = ProviderDescriptor(
            id: id,
            name: name ?? id,
            trigger: trigger,
            priority: priority,
            extraTriggers: extraTriggers,
            capabilities: capabilities
        )
        self.rows = rows ?? [PaletteItem(id: "\(id)-row", title: "\(id) row", providerID: id)]
    }

    var requests: [SearchRequest] {
        lock.withLock { storedRequests }
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        lock.withLock { storedRequests.append(request) }
        return rows
    }
}

private final class CapabilityTestBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var promptValues: [String?]
    private var notificationsStorage: [String] = []
    private var promptsStorage: [(PromptKind, String)] = []

    init(promptValues: [String?] = []) {
        self.promptValues = promptValues
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock {
            promptsStorage.append((kind, title))
            guard !promptValues.isEmpty else { return nil }
            return promptValues.removeFirst()
        }
    }

    func notify(_ message: String) async {
        lock.withLock { notificationsStorage.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}

    var notifications: [String] { lock.withLock { notificationsStorage } }
    var prompts: [(PromptKind, String)] { lock.withLock { promptsStorage } }
}

final class CapabilityRegistryTests: XCTestCase {
    private var originalEnvironment: [String: String] = [:]

    override func setUp() {
        super.setUp()
        originalEnvironment = ProcessInfo.processInfo.environment
    }

    override func tearDown() {
        for key in [
            "PATH", "PALETTE_CACHE_DIR", "PALETTE_STATE_DIR",
            "PALETTE_CONFIG_DIR", "PALETTE_HOME", "PALETTE_PLUGIN_ID",
        ] {
            if let value = originalEnvironment[key] {
                setenv(key, value, 1)
            } else {
                unsetenv(key)
            }
        }
        super.tearDown()
    }

    // MARK: - Config and generic triggers

    func testCapabilitiesConfigParseRenderRoundTripAndValidation() throws {
        var config = PaletteConfig()
        config.plugins.disabled = ["sh.1password"]
        config.plugins.prefer = ["pw": "bitwarden"]
        config.capabilitySelection = [
            "passwords": "sh.1password",
            "codehost": "linear",
        ]

        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(rendered.contains("[capabilities]"))
        XCTAssertTrue(rendered.contains("\"passwords\" = \"sh.1password\""))
        XCTAssertTrue(rendered.contains("\"codehost\" = \"linear\""))
        XCTAssertTrue(rendered.contains("[plugins]"))
        XCTAssertTrue(rendered.contains("[plugins.prefer]"))

        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(TOMLTable(string: rendered), diagnostics: &diagnostics)
        XCTAssertEqual(parsed.capabilitySelection, config.capabilitySelection)
        XCTAssertEqual(parsed.plugins, config.plugins)
        XCTAssertTrue(diagnostics.isEmpty)

        let defaultRendered = ConfigWriter.render(PaletteConfig())
        XCTAssertFalse(defaultRendered.contains("[capabilities]"))

        let warnings = try ConfigLoader.parse(
            TOMLTable(string: """
            [capabilities]
            passwords = "Bitwarden"
            bogus = "x"
            codehost = 3
            """),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(warnings.capabilitySelection, ["passwords": "bitwarden"])
        XCTAssertTrue(diagnostics.contains { $0.level == .warning && $0.message.contains("bogus") })
        XCTAssertTrue(diagnostics.contains { $0.level == .warning && $0.message.contains("codehost") })
    }

    func testGenericTriggerMapCoversEverySelectableCapability() {
        let expected = [
            "passwords": "pw",
            "codehost": "code",
            "clipboard": "clip",
            "appindex": "apps",
            "files": "files",
            "snippets": "snip",
            "capture": "cap",
            "theme": "theme",
        ]
        XCTAssertEqual(CapabilityTriggers.generic, expected)
        for capability in PluginCapabilities.selectable {
            let trigger = CapabilityTriggers.trigger(for: capability)
            XCTAssertNotNil(trigger, capability)
            XCTAssertEqual(CapabilityTriggers.capability(forTrigger: trigger ?? ""), capability)
        }
        XCTAssertEqual(CapabilityTriggers.generic.count, PluginCapabilities.selectable.count)
        XCTAssertEqual(
            CapabilityTriggers.kernelProviderIDs,
            ["clipboard": "clip", "appindex": "apps"]
        )
    }

    func testCommandCapabilityHasNoGenericTriggerOrSelection() throws {
        XCTAssertTrue(PluginCapabilities.supported.contains("command"))
        XCTAssertTrue(PluginCapabilities.all.contains("command"))
        XCTAssertFalse(PluginCapabilities.selectable.contains("command"))
        XCTAssertNil(CapabilityTriggers.trigger(for: "command"))
        XCTAssertNil(CapabilityTriggers.capability(forTrigger: "command"))
        XCTAssertFalse(CapabilityTriggers.order.contains("command"))
        XCTAssertEqual(CapabilityTriggers.order.count, 8)
        XCTAssertEqual(PluginCapabilities.selectable, Set(CapabilityTriggers.generic.keys))
        XCTAssertEqual(CapabilityTriggers.generic.count + 1, PluginCapabilities.all.count)

        var diagnostics: [Diagnostic] = []
        let config = try ConfigLoader.parse(
            TOMLTable(string: """
            [capabilities]
            command = "utils"
            passwords = "bitwarden"
            """),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(config.capabilitySelection, ["passwords": "bitwarden"])
        XCTAssertTrue(diagnostics.contains {
            $0.level == .warning
                && $0.message.contains("command")
                && $0.message.contains("cannot be selected")
        })
    }

    func testCommandTriggersRouteWithoutGenericCapability() async throws {
        let utils = CapabilityRecordingProvider(
            id: "utils",
            name: "Utilities",
            trigger: "uuid",
            extraTriggers: ["hash", "epoch"],
            priority: 52,
            capabilities: ["command"]
        )
        let other = CapabilityRecordingProvider(
            id: "other.utils",
            name: "Other Utilities",
            trigger: "uuid",
            extraTriggers: ["base64"],
            priority: 10,
            capabilities: ["command"]
        )
        let registry = ProviderRegistry(providers: [other, utils], prefix: "/")
        XCTAssertEqual(registry.parser.parse("/uuid").providerID, "utils")
        XCTAssertEqual(registry.parser.parse("/hash abc").providerID, "utils")
        XCTAssertEqual(registry.parser.parse("/hash abc").trigger, "hash")
        XCTAssertEqual(registry.parser.parse("/base64 x").providerID, "other.utils")
        XCTAssertTrue(registry.diagnostics.contains {
            $0.message.contains("utils") && $0.message.contains("other.utils") && $0.message.contains("uuid")
        })

        // Command plugins receive the same search hints as other capabilities.
        let result = await registry.search(raw: "/hash abc")
        XCTAssertEqual(result.items.map(\.id), ["utils-row"])
        XCTAssertEqual(utils.requests.last?.text, "abc")
        XCTAssertEqual(utils.requests.last?.trigger, "hash")
        XCTAssertNil(utils.requests.last?.capability, "direct triggers carry no generic capability hint")
        XCTAssertEqual(utils.requests.last?.isBound, true)

        let preferred = ProviderRegistry(
            providers: [other, utils],
            prefix: "/",
            prefer: ["uuid": "other.utils"]
        )
        XCTAssertEqual(preferred.parser.parse("/uuid").providerID, "other.utils")
        XCTAssertEqual(preferred.parser.parse("/hash abc").providerID, "utils")

        let alpha = CapabilityRecordingProvider(id: "alpha.utils", trigger: "uuid", priority: 7, capabilities: ["command"])
        let beta = CapabilityRecordingProvider(id: "beta.utils", trigger: "uuid", priority: 7, capabilities: ["command"])
        let tieBreak = ProviderRegistry(providers: [beta, alpha], prefix: "/")
        XCTAssertEqual(tieBreak.parser.parse("/uuid").providerID, "alpha.utils")

        // There is no generic /command trigger; an unclaimed word stays global.
        let parsedUnknown = registry.parser.parse("/command x")
        XCTAssertNil(parsedUnknown.trigger)
        XCTAssertNil(parsedUnknown.providerID)
        let commandResult = await registry.search(raw: "/command x")
        XCTAssertFalse(commandResult.items.contains { $0.id == "missing:command" })

        let selection = ProviderRegistry(
            providers: [other, utils],
            prefix: "/",
            capabilitySelection: ["command": "utils"]
        )
        XCTAssertEqual(selection.parser.parse("/command x").trigger, nil)
        XCTAssertEqual(selection.parser.parse("/uuid").providerID, "utils")
    }

    // MARK: - Selection and routing

    func testGenericTriggerRoutesToEffectiveImplementationAndSwitches() async throws {
        let bitwarden = CapabilityRecordingProvider(
            id: "bitwarden",
            name: "Bitwarden",
            trigger: "bw",
            extraTriggers: ["bwu", "bwt", "bwn", "bwo"],
            priority: 34,
            capabilities: ["passwords"]
        )
        let onePassword = CapabilityRecordingProvider(
            id: "sh.1password",
            name: "1Password",
            trigger: "pw",
            priority: 10,
            capabilities: ["passwords"]
        )

        let automatic = ProviderRegistry(providers: [bitwarden, onePassword], prefix: "/")
        XCTAssertEqual(automatic.parser.parse("/pw github").providerID, "bitwarden")
        let automaticResult = await automatic.search(raw: "/pw github")
        XCTAssertEqual(automaticResult.items.map(\.id), ["bitwarden-row"])
        let automaticRequest = try XCTUnwrap(bitwarden.requests.last)
        XCTAssertEqual(automaticRequest.text, "github")
        XCTAssertEqual(automaticRequest.trigger, "pw")
        XCTAssertEqual(automaticRequest.capability, "passwords")
        XCTAssertTrue(automaticRequest.isBound)

        let selected = ProviderRegistry(
            providers: [bitwarden, onePassword],
            prefix: "/",
            capabilitySelection: ["passwords": "sh.1password"]
        )
        XCTAssertEqual(selected.parser.parse("/pw github").providerID, "sh.1password")
        let selectedResult = await selected.search(raw: "/pw github")
        XCTAssertEqual(selectedResult.items.map(\.id), ["sh.1password-row"])
        let selectedRequest = try XCTUnwrap(onePassword.requests.last)
        XCTAssertEqual(selectedRequest.text, "github")
        XCTAssertEqual(selectedRequest.trigger, "pw")
        XCTAssertEqual(selectedRequest.capability, "passwords")
        XCTAssertTrue(selectedRequest.isBound)

        // Plugin-specific triggers keep working unchanged while another
        // implementation is selected for the generic trigger.
        XCTAssertEqual(selected.parser.parse("/bw github").providerID, "bitwarden")
        XCTAssertEqual(selected.parser.parse("/bwu github").providerID, "bitwarden")
        let specific = await selected.search(raw: "/bwu github")
        XCTAssertEqual(specific.items.map(\.id), ["bitwarden-row"])
        XCTAssertEqual(bitwarden.requests.last?.trigger, "bwu")
        XCTAssertEqual(bitwarden.requests.last?.text, "github")
    }

    func testSelectedPluginFallbackShowsVisibleReasonAndDiagnostic() async throws {
        let bitwarden = CapabilityRecordingProvider(
            id: "bitwarden",
            name: "Bitwarden",
            trigger: "bw",
            priority: 34,
            capabilities: ["passwords"]
        )
        let onePassword = CapabilityRecordingProvider(
            id: "sh.1password",
            name: "1Password",
            trigger: "pw",
            priority: 10,
            capabilities: ["passwords"]
        )

        // Disabled explicit choice falls back to the next eligible plugin.
        let disabledRegistry = ProviderRegistry(
            providers: [bitwarden, onePassword],
            prefix: "/",
            capabilitySelection: ["passwords": "sh.1password"],
            disabledPlugins: ["sh.1password"]
        )
        XCTAssertFalse(disabledRegistry.providers.contains { $0.descriptor.id == "sh.1password" })
        XCTAssertEqual(disabledRegistry.parser.parse("/pw github").providerID, "bitwarden")
        let disabledResult = await disabledRegistry.search(raw: "/pw github")
        let notice = try XCTUnwrap(disabledResult.items.first)
        XCTAssertEqual(notice.id, "capability-notice:passwords")
        XCTAssertEqual(notice.providerID, "bitwarden")
        XCTAssertEqual(notice.title, "sh.1password is disabled — using bitwarden")
        XCTAssertEqual(notice.trouble?.settingsAnchor, "plugins-list")
        XCTAssertTrue(disabledResult.items.contains { $0.id == "bitwarden-row" })
        XCTAssertTrue(disabledResult.diagnostics.contains { $0.message.contains("sh.1password is disabled") })
        XCTAssertTrue(disabledRegistry.diagnostics.contains { $0.message.contains("sh.1password is disabled") })

        // A missing explicit choice falls back with a reason naming both ids.
        let missingRegistry = ProviderRegistry(
            providers: [bitwarden],
            prefix: "/",
            capabilitySelection: ["passwords": "sh.1password"]
        )
        XCTAssertEqual(missingRegistry.parser.parse("/pw github").providerID, "bitwarden")
        let missingResult = await missingRegistry.search(raw: "/pw github")
        XCTAssertEqual(
            missingResult.items.first?.title,
            "sh.1password is not installed — using bitwarden"
        )
        XCTAssertTrue(missingResult.items.contains { $0.id == "bitwarden-row" })

        // An installed plugin that does not declare the capability says so.
        let linear = CapabilityRecordingProvider(
            id: "linear",
            name: "Linear",
            trigger: "lin",
            capabilities: ["codehost"]
        )
        let wrongCapability = ProviderRegistry(
            providers: [bitwarden, linear],
            prefix: "/",
            capabilitySelection: ["passwords": "linear"]
        )
        XCTAssertEqual(wrongCapability.parser.parse("/pw").providerID, "bitwarden")
        let wrongResult = await wrongCapability.search(raw: "/pw")
        XCTAssertEqual(
            wrongResult.items.first?.title,
            "linear does not implement passwords — using bitwarden"
        )

        // Pin-refused / invalid plugin status carries its reason.
        let pinnedRegistry = ProviderRegistry(
            providers: [bitwarden],
            prefix: "/",
            capabilitySelection: ["passwords": "sh.1password"],
            pluginStatuses: [
                "sh.1password": "invalid: version 1.0.0 is outside pinned range '>=2,<3'",
            ]
        )
        let pinnedResult = await pinnedRegistry.search(raw: "/pw")
        let pinnedTitle = try XCTUnwrap(pinnedResult.items.first?.title)
        XCTAssertTrue(pinnedTitle.contains("sh.1password is invalid"), pinnedTitle)
        XCTAssertTrue(pinnedTitle.contains("outside pinned range"), pinnedTitle)
        XCTAssertTrue(pinnedTitle.contains("using bitwarden"), pinnedTitle)
    }

    func testDisabledSelectedPluginFallsBackToNativeAndShowsWhy() async throws {
        let clip = CapabilityRecordingProvider(id: "clip", name: "Clipboard", trigger: "clip", priority: 40)
        let plugin = CapabilityRecordingProvider(
            id: "clip.plugin",
            name: "Clip Plugin",
            trigger: "cb",
            priority: 1,
            capabilities: ["clipboard"],
            rows: [PaletteItem(id: "plugin-row", title: "Plugin", providerID: "clip.plugin")]
        )
        let registry = ProviderRegistry(
            providers: [clip, plugin],
            prefix: "/",
            capabilitySelection: ["clipboard": "clip.plugin"],
            disabledPlugins: ["clip.plugin"]
        )
        XCTAssertEqual(registry.parser.parse("/clip foo").providerID, "clip")
        let result = await registry.search(raw: "/clip foo")
        XCTAssertEqual(result.items.first?.title, "clip.plugin is disabled — using built-in clip")
        XCTAssertEqual(result.items.first?.providerID, "clip")
        XCTAssertTrue(result.items.contains { $0.id == "clip-row" })
    }

    func testGenericTriggerWithoutImplementationReturnsPlaceholderRow() async throws {
        let clip = CapabilityRecordingProvider(id: "clip", name: "Clipboard", trigger: "clip", priority: 40)
        let registry = ProviderRegistry(providers: [clip], prefix: "/")

        let parsed = registry.parser.parse("/pw github")
        XCTAssertEqual(parsed.scope, .provider("capability:passwords"))
        XCTAssertEqual(parsed.trigger, "pw")
        XCTAssertEqual(parsed.text, "github")

        let result = await registry.search(raw: "/pw github")
        XCTAssertEqual(result.items.count, 1)
        let row = try XCTUnwrap(result.items.first)
        XCTAssertEqual(row.id, "missing:passwords")
        XCTAssertEqual(row.providerID, "capability:passwords")
        XCTAssertTrue(row.title.contains("passwords"))
        XCTAssertTrue(row.subtitle?.contains("Install a plugin") == true)
        XCTAssertTrue(row.subtitle?.contains("Settings → Plugins") == true)
        XCTAssertEqual(row.trouble?.settingsAnchor, "plugins-list")
        XCTAssertTrue(result.diagnostics.contains {
            $0.level == .warning && $0.message.contains("passwords")
        })

        // A native provider keeps its colliding trigger without a notice row.
        XCTAssertEqual(registry.parser.parse("/clip foo").providerID, "clip")
        let clipResult = await registry.search(raw: "/clip foo")
        XCTAssertEqual(clipResult.items.map(\.id), ["clip-row"])
        XCTAssertTrue(clipResult.diagnostics.isEmpty)

        // /files has no native fallback either and answers with a placeholder.
        let files = await registry.search(raw: "/files foo")
        XCTAssertEqual(files.items.first?.providerID, "capability:files")
        XCTAssertEqual(files.items.first?.id, "missing:files")
    }

    func testSameTriggerPrecedenceAndLoserRemainsListable() {
        let high = CapabilityRecordingProvider(
            id: "b.plugin",
            trigger: "pw",
            extraTriggers: ["bpw"],
            priority: 10,
            capabilities: ["passwords"]
        )
        let low = CapabilityRecordingProvider(
            id: "a.plugin",
            trigger: "pw",
            extraTriggers: ["apw"],
            priority: 5,
            capabilities: ["passwords"]
        )

        let automatic = ProviderRegistry(providers: [high, low], prefix: "/")
        XCTAssertEqual(automatic.parser.parse("/pw x").providerID, "b.plugin")
        XCTAssertEqual(automatic.parser.parse("/apw x").providerID, "a.plugin")
        XCTAssertEqual(automatic.parser.parse("/bpw x").providerID, "b.plugin")
        XCTAssertTrue(automatic.providers.contains { $0.descriptor.id == "a.plugin" })
        XCTAssertTrue(automatic.providers.contains { $0.descriptor.id == "b.plugin" })
        XCTAssertTrue(automatic.diagnostics.contains {
            $0.message.contains("a.plugin")
                && $0.message.contains("b.plugin")
                && $0.message.contains("pw")
        })

        let preferTrigger = ProviderRegistry(
            providers: [high, low],
            prefix: "/",
            prefer: ["pw": "a.plugin"]
        )
        XCTAssertEqual(preferTrigger.parser.parse("/pw x").providerID, "a.plugin")

        let preferCapability = ProviderRegistry(
            providers: [high, low],
            prefix: "/",
            prefer: ["passwords": "a.plugin"]
        )
        XCTAssertEqual(preferCapability.parser.parse("/pw x").providerID, "a.plugin")

        // Mixed-case config keys/values still match the way config parsing stores them.
        let mixedCase = ProviderRegistry(
            providers: [high, low],
            prefix: "/",
            prefer: ["PW": "A.PLUGIN"]
        )
        XCTAssertEqual(mixedCase.parser.parse("/pw x").providerID, "a.plugin")

        let alpha = CapabilityRecordingProvider(
            id: "alpha",
            trigger: "pw",
            priority: 7,
            capabilities: ["passwords"]
        )
        let beta = CapabilityRecordingProvider(
            id: "beta",
            trigger: "pw",
            priority: 7,
            capabilities: ["passwords"]
        )
        let lexicographic = ProviderRegistry(providers: [beta, alpha], prefix: "/")
        XCTAssertEqual(lexicographic.parser.parse("/pw x").providerID, "alpha")
    }

    func testLongestTriggerAndAbsolutePathStillWork() async throws {
        let bitwarden = CapabilityRecordingProvider(
            id: "bitwarden",
            name: "Bitwarden",
            trigger: "bw",
            extraTriggers: ["bwn"],
            priority: 34,
            capabilities: ["passwords"]
        )
        let registry = ProviderRegistry(providers: [bitwarden], prefix: "/")

        let notes = registry.parser.parse("/bwn secret")
        XCTAssertEqual(notes.providerID, "bitwarden")
        XCTAssertEqual(notes.trigger, "bwn")
        XCTAssertEqual(notes.text, "secret")

        let passwords = registry.parser.parse("/bw secret")
        XCTAssertEqual(passwords.providerID, "bitwarden")
        XCTAssertEqual(passwords.trigger, "bw")
        XCTAssertEqual(passwords.text, "secret")

        let generic = registry.parser.parse("/pw secret")
        XCTAssertEqual(generic.providerID, "bitwarden")
        XCTAssertEqual(generic.trigger, "pw")
        XCTAssertEqual(generic.text, "secret")

        let absolute = registry.parser.parse("/Users/me/project")
        XCTAssertEqual(absolute.scope, .global)
        XCTAssertEqual(absolute.text, "/Users/me/project")
        XCTAssertNil(absolute.trigger)

        let result = await registry.search(raw: "/bwn secret")
        XCTAssertEqual(result.items.map(\.id), ["bitwarden-row"])
        XCTAssertEqual(bitwarden.requests.last?.trigger, "bwn")
        XCTAssertEqual(bitwarden.requests.last?.text, "secret")
    }

    func testNativeFallbackUnchangedWithoutPluginAndPluginWinsWhenPresent() async throws {
        let apps = CapabilityRecordingProvider(id: "apps", name: "Apps", trigger: nil, priority: 100)
        let clip = CapabilityRecordingProvider(id: "clip", name: "Clipboard", trigger: "clip", priority: 40)
        let natives: [any PaletteProvider] = [apps, clip]

        let registry = ProviderRegistry(providers: natives, prefix: "/")
        for (query, expected, text) in [
            ("/clip foo", "clip", "foo"),
            ("/apps foo", "apps", "foo"),
        ] {
            let parsed = registry.parser.parse(query)
            XCTAssertEqual(parsed.providerID, expected, query)
            XCTAssertEqual(parsed.text, text, query)
            let result = await registry.search(raw: query)
            XCTAssertEqual(result.items.map(\.id), ["\(expected)-row"], query)
            XCTAssertFalse(result.items.contains {
                $0.id.hasPrefix("capability-notice") || $0.id.hasPrefix("missing:")
            }, query)
            XCTAssertTrue(result.diagnostics.isEmpty, query)
        }

        // Snippets and themes are plugins now, so with no plugin installed the
        // generic triggers show the visible install placeholder.
        for (query, capability) in [("/snip foo", "snippets"), ("/theme foo", "theme")] {
            let result = await registry.search(raw: query)
            XCTAssertEqual(result.items.first?.id, "missing:\(capability)", query)
            XCTAssertEqual(result.items.first?.providerID, "capability:\(capability)", query)
        }

        let plugin = CapabilityRecordingProvider(
            id: "clip.plugin",
            name: "Clip Plugin",
            trigger: "cb",
            priority: 1,
            capabilities: ["clipboard"],
            rows: [PaletteItem(id: "plugin-row", title: "Plugin", providerID: "clip.plugin")]
        )
        let withPlugin = ProviderRegistry(providers: natives + [plugin], prefix: "/")
        XCTAssertEqual(withPlugin.parser.parse("/clip foo").providerID, "clip.plugin")
        XCTAssertEqual(withPlugin.parser.parse("/cb foo").providerID, "clip.plugin")
        XCTAssertTrue(withPlugin.providers.contains { $0.descriptor.id == "clip" })
        let routed = await withPlugin.search(raw: "/clip foo")
        XCTAssertEqual(routed.items.map(\.id), ["plugin-row"])
        XCTAssertTrue(withPlugin.diagnostics.contains {
            $0.message.contains("clip") && $0.message.contains("clip.plugin")
        })

        let disabled = ProviderRegistry(
            providers: natives + [plugin],
            prefix: "/",
            disabledPlugins: ["clip.plugin"]
        )
        XCTAssertEqual(disabled.parser.parse("/clip foo").providerID, "clip")
    }

    // MARK: - PluginStore permissions

    func testPluginStoreClearDecisionsForgetsPersistedAndSessionAnswers() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-capability-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try PluginStore(path: root.appendingPathComponent("plugins.db").path)

        try await store.setDecision(.allow, pluginID: "p", version: "1.0.0", permission: "notify")
        try await store.setDecision(.deny, pluginID: "p", version: "1.0.0", permission: "clipboard")
        try await store.setDecision(.allowOnce, pluginID: "p", version: "1.0.0", permission: "terminal")
        let notifyDecision = try await store.decision(pluginID: "p", version: "1.0.0", permission: "notify")
        let grantsBefore = await store.sessionGrantCount()
        XCTAssertEqual(notifyDecision, .allow)
        XCTAssertEqual(grantsBefore, 1)

        try await store.clearDecisions(pluginID: "p", version: "1.0.0")
        let notifyAfter = try await store.decision(pluginID: "p", version: "1.0.0", permission: "notify")
        let clipboardAfter = try await store.decision(pluginID: "p", version: "1.0.0", permission: "clipboard")
        let terminalAfter = try await store.decision(pluginID: "p", version: "1.0.0", permission: "terminal")
        let recordsAfter = try await store.allPermissionRecords()
        let grantsAfter = await store.sessionGrantCount()
        XCTAssertNil(notifyAfter)
        XCTAssertNil(clipboardAfter)
        XCTAssertNil(terminalAfter)
        XCTAssertEqual(recordsAfter.count, 0)
        XCTAssertEqual(grantsAfter, 0)
    }

    // MARK: - Plugin host integration

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-capability-host-\(UUID().uuidString)", isDirectory: true)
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

    private func makeHost(
        paths: PalettePaths,
        store: PluginStore,
        bridge: HostBridge,
        bundledDirectory: URL? = nil
    ) -> PluginHost {
        PluginHost(
            bundledDirectory: bundledDirectory,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: { _ in .allow },
            options: PluginHostOptions(
                requestTimeout: .seconds(5),
                handshakeTimeout: .seconds(3),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test"
        )
    }

    func testGenericTriggerSendsCapabilityAndTriggerHintsToPlugin() async throws {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let directory = paths.pluginsDir.appendingPathComponent("hints", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = """
        #!/usr/bin/env python3
        import json, os, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\\n")
            sys.stdout.flush()

        def read_msg():
            line = sys.stdin.readline()
            if not line:
                return None
            try:
                return json.loads(line)
            except Exception:
                return {}

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": os.environ.get("PALETTE_PLUGIN_ID", "hints"), "name": "Hints", "version": "1.0.0"},
            "capabilities": ["passwords"],
            "triggers": [{"trigger": "bw", "capability": "passwords", "label": "Hints"}]
        }})

        while True:
            msg = read_msg()
            if msg is None:
                sys.exit(0)
            if msg.get("method") == "initialize" and "id" in msg:
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocol": 1, "ok": True}})
                break
            if msg.get("method") == "reload" and "id" in msg:
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"ok": True}})

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception:
                continue
            method = msg.get("method")
            mid = msg.get("id")
            params = msg.get("params") or {}
            if method == "reload" and mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {"ok": True}})
            elif method == "cancel":
                continue
            elif method == "search" and mid is not None:
                hints = params.get("hints") or {}
                subtitle = "%s|%s|%s|%s" % (
                    hints.get("trigger", ""),
                    hints.get("capability", ""),
                    hints.get("prefix", ""),
                    str(hints.get("bound", "")).lower(),
                )
                send({"jsonrpc": "2.0", "id": mid, "result": {
                    "items": [{"id": "hints", "title": "Hints", "subtitle": subtitle}],
                    "partial": False,
                }})
            elif mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {}})
        """
        try script.write(
            to: directory.appendingPathComponent("main.py"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directory.appendingPathComponent("main.py").path
        )
        let manifest = """
        id = "hints"
        name = "Hints"
        version = "1.0.0"
        protocol = 1
        entry = ["./main.py"]
        capabilities = ["passwords"]
        permissions = []
        priority = 1

        [[triggers]]
        trigger = "bw"
        capability = "passwords"
        label = "Hints"
        """
        try manifest.write(
            to: directory.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )

        let host = makeHost(paths: paths, store: store, bridge: CapabilityTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let registry = ProviderRegistry(
            providers: host.providers,
            prefix: "/",
            boundDeadline: .seconds(5)
        )
        XCTAssertEqual(registry.parser.parse("/pw hello").providerID, "hints")

        let generic = await registry.search(raw: "/pw hello")
        XCTAssertEqual(generic.items.first?.id, "hints")
        XCTAssertEqual(generic.items.first?.subtitle, "pw|passwords|/|true")

        let specific = await registry.search(raw: "/bw hello")
        XCTAssertEqual(specific.items.first?.id, "hints")
        XCTAssertEqual(specific.items.first?.subtitle, "bw|passwords|/|true")
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func bitwardenPluginBinary() throws -> URL {
        let root = repoRoot()
        let candidates = [
            root.appendingPathComponent(".build/debug/BitwardenPlugin"),
            root.appendingPathComponent(".build/arm64-apple-darwin/debug/BitwardenPlugin"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/BitwardenPlugin"),
            root.appendingPathComponent(".build/x86_64-apple-macosx/debug/BitwardenPlugin"),
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw XCTSkip("BitwardenPlugin executable not built; run `swift build --product BitwardenPlugin`")
    }

    private func installBitwarden(_ root: URL, binary: URL) throws -> URL {
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let directory = bundled.appendingPathComponent("bitwarden", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = repoRoot().appendingPathComponent("Resources/Plugins/bitwarden/plugin.toml")
        try FileManager.default.copyItem(
            at: manifest,
            to: directory.appendingPathComponent("plugin.toml")
        )
        let target = directory.appendingPathComponent("bitwarden-plugin")
        try FileManager.default.copyItem(at: binary, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        return bundled
    }

    private func writeFakeBW(_ root: URL) throws -> URL {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let scriptURL = bin.appendingPathComponent("bw")
        let items = "[{\"id\":\"item-1\",\"name\":\"GitHub\",\"notes\":\"first line\",\"login\":{\"username\":\"myleshen\",\"password\":\"secret\",\"uris\":[{\"uri\":\"https://github.com\"}]}}]"
        let escapedItems = items.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/sh
        case "$1" in
          status) printf '%s' '{"status":"locked","userEmail":"user@example.com"}' ;;
          unlock) printf '%s\\n' 'session-1' ;;
          list) printf '%s\\n' '\(escapedItems)' ;;
        esac
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return bin
    }

    func testGenericPwRoutesToBitwardenDefaultPasswordsView() async throws {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try bitwardenPluginBinary()
        let bundled = try installBitwarden(root, binary: binary)
        let bin = try writeFakeBW(root)
        setenv("PATH", bin.path + ":" + (originalEnvironment["PATH"] ?? "/usr/bin:/bin"), 1)
        setenv("PALETTE_CACHE_DIR", root.appendingPathComponent("plugin-cache").path, 1)
        setenv("PALETTE_STATE_DIR", root.appendingPathComponent("plugin-state").path, 1)

        let bridge = CapabilityTestBridge(promptValues: ["master-password"])
        let host = makeHost(paths: paths, store: store, bridge: bridge, bundledDirectory: bundled)
        addTeardownBlock { await host.shutdownAll() }
        let provider = try XCTUnwrap(
            host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == "bitwarden" }
        )
        let registry = ProviderRegistry(
            providers: host.providers,
            prefix: "/",
            boundDeadline: .seconds(6)
        )

        XCTAssertEqual(registry.parser.parse("/pw").providerID, "bitwarden")
        XCTAssertEqual(registry.parser.parse("/pw").trigger, "pw")
        XCTAssertEqual(registry.parser.parse("/bw").trigger, "bw")

        let genericLocked = await registry.search(raw: "/pw")
        let specificLocked = await registry.search(raw: "/bw")
        XCTAssertEqual(genericLocked.items.map(\.id), ["unlock"])
        XCTAssertEqual(genericLocked.items, specificLocked.items)

        let unlockItem = try XCTUnwrap(genericLocked.items.first)
        try await provider.activate(unlockItem, action: try XCTUnwrap(unlockItem.primaryAction))

        let generic = await registry.search(raw: "/pw")
        let passwords = await registry.search(raw: "/bw")
        let usernames = await registry.search(raw: "/bwu")
        let notes = await registry.search(raw: "/bwn")
        XCTAssertEqual(generic.items.first?.badge, "Passwords")
        XCTAssertEqual(generic.items.first?.title, "GitHub")
        XCTAssertEqual(generic.items, passwords.items)
        XCTAssertEqual(usernames.items.first?.badge, "Usernames")
        XCTAssertEqual(notes.items.first?.badge, "Notes")
    }
}
