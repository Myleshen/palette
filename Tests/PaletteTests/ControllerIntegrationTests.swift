import AppKit
import XCTest
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime
@testable import PaletteApp

/// Drives the real `SearchController` and `AskWindowController` against a
/// sandbox home, the way the panel does. These replace the scripted e2e flows
/// that only proved "a window opened": the assertions here are on controller
/// state, so a broken mode switch fails the suite instead of an earlier row
/// count.
private actor SilentBridge: HostBridge {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

private final class ThemeActionTestProvider: PaletteProvider, @unchecked Sendable {
    let descriptor = ProviderDescriptor(
        id: "theme",
        name: "Themes",
        trigger: "theme",
        priority: 5,
        icon: "symbol:circle.lefthalf.filled",
        capabilities: ["theme"]
    )
    private let lock = NSLock()
    private var activeStorage = "default-dark"
    private var searchCountStorage = 0
    private var activateCountStorage = 0

    var active: String {
        get { lock.withLock { activeStorage } }
        set { lock.withLock { activeStorage = newValue } }
    }

    var searchCount: Int { lock.withLock { searchCountStorage } }
    var activateCount: Int { lock.withLock { activateCountStorage } }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let current = lock.withLock {
            searchCountStorage += 1
            return activeStorage
        }
        return ["default-dark", "catppuccin-mocha"].map { name in
            PaletteItem(
                id: name,
                title: name,
                badge: name == current ? "ACTIVE" : nil,
                score: name == current ? 100 : 0,
                actions: [
                    PaletteAction(id: "select", title: "Use Theme", kind: .themeApply, value: .text(name)),
                    PaletteAction(id: "apply-palette", title: "Apply Palette", kind: .custom, value: .text(name)),
                ],
                providerID: "theme",
                providerName: "Themes"
            )
        } + [
            PaletteItem(
                id: "theme-cards",
                title: "Theme Cards",
                score: 10,
                actions: [PaletteAction(id: "cards", title: "Open Theme Cards", kind: .custom, value: .text("cards"))],
                providerID: "theme",
                providerName: "Themes"
            ),
        ]
    }

    func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        lock.withLock { activateCountStorage += 1 }
    }
}

private final class HookActionTestProvider: PaletteProvider, @unchecked Sendable {
    let descriptor: ProviderDescriptor
    private let rows: [PaletteItem]
    private let activateHandler: @Sendable (PaletteItem, PaletteAction) async throws -> Void
    private let lock = NSLock()
    private var searchCountStorage = 0

    init(
        id: String,
        trigger: String? = nil,
        rows: [PaletteItem] = [],
        activate: @escaping @Sendable (PaletteItem, PaletteAction) async throws -> Void = { _, _ in }
    ) {
        self.descriptor = ProviderDescriptor(id: id, name: id, trigger: trigger, isGlobal: true)
        self.rows = rows
        self.activateHandler = activate
    }

    var searchCount: Int { lock.withLock { searchCountStorage } }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        lock.withLock { searchCountStorage += 1 }
        return rows
    }

    func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        try await activateHandler(item, action)
    }
}

private final class ActionObserverTestProvider: PaletteProvider, ActionObservingProvider, @unchecked Sendable {
    let descriptor = ProviderDescriptor(id: "obs", name: "Obs", trigger: "obs", isGlobal: true)
    private let lock = NSLock()
    private var performed: [String] = []

    var performedIDs: [String] { lock.withLock { performed } }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] { [] }

    func didPerform(item: PaletteItem, action: PaletteAction) async {
        lock.withLock { performed.append("\(item.id):\(action.id)") }
    }
}

@MainActor
final class ControllerIntegrationTests: XCTestCase {
    private var root: URL!
    private var paths: PalettePaths!
    private var store: PaletteStore!
    private var themeManager: ThemeManager!
    private var controller: SearchController!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-controller-\(UUID().uuidString)", isDirectory: true)
        paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        store = try PaletteStore(path: paths.databaseFile.path)
        themeManager = ThemeManager(paths: paths, selection: ThemeSelection(), store: store)
        controller = SearchController(
            // The real clipboard provider, so `/clip` is a known prefix and the
            // controller keeps the preview on the way the app does.
            registry: ProviderRegistry(
                providers: [
                    ClipboardProvider(store: store, bridge: SilentBridge()),
                    PortProvider(
                        launcher: LauncherService(),
                        bridge: SilentBridge(),
                        run: { _, _, _ in throw ProviderError.failed("stub") }
                    ),
                ],
                prefix: "/"
            ),
            configuration: PaletteConfig(),
            paths: paths,
            store: store,
            launcher: LauncherService(),
            pasteboard: PasteboardService(),
            themeManager: themeManager,
            clipboardMonitor: nil
        )
    }

    override func tearDown() {
        controller = nil
        themeManager = nil
        store = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// The `empty-query-reset` flow: a hidden panel comes back empty and on the
    /// first row, rather than restoring the last query.
    func testHidingThePanelDropsTheQueryAndSelection() {
        controller.query = "safari"
        controller.selectionIndex = 3

        controller.panelDidHide()

        XCTAssertEqual(controller.query, "")
        XCTAssertEqual(controller.selectionIndex, 0)
        XCTAssertTrue(controller.items.isEmpty)

        controller.panelDidShow()
        XCTAssertEqual(controller.query, "")
        XCTAssertEqual(controller.selectionIndex, 0)
        XCTAssertFalse(controller.scratchpadActive)
        XCTAssertFalse(controller.terminalActive)
    }

    /// One content area: opening a mode closes the previous one instead of
    /// leaving two active flags for the view to disambiguate.
    func testOpeningAModeClosesThePreviousContent() {
        controller.openScratchpad()
        XCTAssertTrue(controller.scratchpadActive)
        XCTAssertFalse(controller.terminalActive)
        XCTAssertFalse(controller.previewEnabled)

        controller.openTerminalPanel(command: "sleep 5")
        XCTAssertTrue(controller.terminalActive)
        XCTAssertFalse(controller.scratchpadActive, "terminal replaces the scratchpad")
        XCTAssertFalse(controller.previewEnabled)

        controller.openScratchpad()
        XCTAssertTrue(controller.scratchpadActive)
        XCTAssertFalse(controller.terminalActive, "scratchpad replaces the terminal")
        XCTAssertFalse(controller.previewEnabled)

        controller.openClipboard()
        XCTAssertTrue(controller.previewEnabled)
        XCTAssertFalse(controller.scratchpadActive, "the clipboard preview replaces the scratchpad")
        XCTAssertFalse(controller.terminalActive)
    }

    /// Bound `/port` results carry a text preview, so the pane opens for them
    /// and closes again for an unbound query.
    func testPortQueryEnablesPreview() {
        controller.query = "/port"
        XCTAssertTrue(controller.previewEnabled)

        controller.query = "plain query"
        XCTAssertFalse(controller.previewEnabled)

        controller.query = "/clip"
        XCTAssertTrue(controller.previewEnabled)
    }

    /// Ask lives in its own window. Opening and closing it must leave the
    /// panel's scratchpad and its draft exactly where they were.
    func testAskWindowLeavesThePanelContentAlone() {
        controller.openScratchpad(seed: "half-written note")
        XCTAssertTrue(controller.scratchpadActive)
        XCTAssertEqual(controller.scratchpadText, "half-written note")

        // Quiet presentation keeps the test from activating the app or asking
        // for notification permission the way a real window would.
        setenv("PALETTE_SCRIPT", "1", 1)
        defer { unsetenv("PALETTE_SCRIPT") }
        let ask = AskWindowController(
            service: AskService(store: store, configuration: AskConfig(), environment: [:]),
            question: "",
            model: AskModel(id: "test", name: "Test", endpoint: .opencodeGo, free: true),
            themeManager: themeManager,
            notify: false,
            onOpenSettings: {}
        )
        ask.show(below: nil)
        XCTAssertTrue(controller.scratchpadActive, "opening Ask must not tear down the panel")
        XCTAssertEqual(controller.scratchpadText, "half-written note")

        ask.close()
        XCTAssertTrue(controller.scratchpadActive)
        XCTAssertEqual(controller.scratchpadText, "half-written note")
    }

    func testThemeActionsAndCustomRoutesRefreshInPlace() async throws {
        let provider = ThemeActionTestProvider()
        controller.replace(registry: ProviderRegistry(providers: [provider], prefix: "/"), configuration: PaletteConfig())
        controller.onApplyTheme = { name in provider.active = name }
        var cardsCalls = 0
        controller.onShowThemeCards = { cardsCalls += 1 }
        var applied: [String] = []
        controller.onApplyPaletteToApps = { applied.append($0) }

        controller.query = "/theme"
        try await waitUntil { provider.searchCount >= 1 && !self.controller.items.isEmpty }
        let initialSearches = provider.searchCount
        let selectItem = try XCTUnwrap(controller.items.first { $0.id == "catppuccin-mocha" })
        let selectAction = try XCTUnwrap(selectItem.actions.first { $0.kind == .themeApply })
        controller.run(selectAction, on: selectItem)
        try await waitUntil {
            self.controller.items.first { $0.id == "catppuccin-mocha" }?.badge == "ACTIVE"
        }
        XCTAssertEqual(provider.active, "catppuccin-mocha")
        XCTAssertGreaterThan(provider.searchCount, initialSearches, "theme.apply refreshes ACTIVE in place")
        XCTAssertEqual(provider.activateCount, 0, "kernel intercepts theme.apply before plugin invoke")

        let cardsItem = try XCTUnwrap(controller.items.first { $0.id == "theme-cards" })
        let searchesBeforeCards = provider.searchCount
        controller.run(try XCTUnwrap(cardsItem.actions.first), on: cardsItem)
        try await waitUntil { cardsCalls == 1 && provider.searchCount > searchesBeforeCards }
        XCTAssertEqual(provider.activateCount, 0)

        let paletteItem = try XCTUnwrap(controller.items.first { $0.id == "catppuccin-mocha" })
        let paletteAction = try XCTUnwrap(paletteItem.actions.first { $0.id == "apply-palette" })
        let searchesBeforePalette = provider.searchCount
        controller.run(paletteAction, on: paletteItem)
        try await waitUntil { applied == ["catppuccin-mocha"] && provider.searchCount > searchesBeforePalette }
        XCTAssertEqual(provider.activateCount, 0)
    }

    func testGitHubBranchActionsKeepPanelOpen() async throws {
        let item = PaletteItem(
            id: "ghb:local:main",
            title: "main",
            actions: [PaletteAction(id: "fetch", title: "Fetch origin", kind: .custom)],
            providerID: "github",
            providerName: "GitHub"
        )
        let provider = HookActionTestProvider(id: "github", trigger: "ghb", rows: [item])
        controller.replace(registry: ProviderRegistry(providers: [provider], prefix: "/"), configuration: PaletteConfig())

        controller.query = "/ghb"
        try await waitUntil { provider.searchCount >= 1 && !self.controller.items.isEmpty }
        let searchesBefore = provider.searchCount
        let action = try XCTUnwrap(item.actions.first)
        controller.run(action, on: item)
        try await waitUntil { provider.searchCount > searchesBefore }
    }

    func testRunSocketActionRecordsFrecencyOnlyForNonTransientSuccess() async throws {
        let success = HookActionTestProvider(id: "github")
        let failing = HookActionTestProvider(id: "failing", activate: { _, _ in
            throw ProviderError.failed("boom")
        })
        let cancelled = HookActionTestProvider(id: "cancelled", activate: { _, _ in
            throw ProviderError.cancelled
        })
        controller.replace(
            registry: ProviderRegistry(providers: [success, failing, cancelled], prefix: "/"),
            configuration: PaletteConfig()
        )
        let item = PaletteItem(id: "ghb:local:main", title: "main", providerID: "github")
        let fetch = PaletteAction(id: "fetch", title: "Fetch", kind: .custom)

        let ok = await controller.runSocketAction(item: item, action: fetch)
        XCTAssertTrue(ok.ok)
        let count = try await store.useCounts(for: [item.stableID])[item.stableID]
        XCTAssertEqual(count, 1)

        let transient = await controller.runSocketAction(
            item: item,
            action: PaletteAction(id: "add", title: "Add", kind: .custom)
        )
        XCTAssertTrue(transient.ok)
        let afterTransient = try await store.useCounts(for: [item.stableID])[item.stableID]
        XCTAssertEqual(afterTransient, 1, "transient actions must not record frecency")

        let failedItem = PaletteItem(id: "row", title: "Row", providerID: "failing")
        let failure = await controller.runSocketAction(
            item: failedItem,
            action: PaletteAction(id: "open", title: "Open", kind: .custom)
        )
        XCTAssertFalse(failure.ok)
        XCTAssertEqual(failure.message, "boom")
        let failedCount = try await store.useCounts(for: [failedItem.stableID])[failedItem.stableID] ?? 0
        XCTAssertEqual(failedCount, 0, "failed actions must not record frecency")

        let cancelledItem = PaletteItem(id: "row", title: "Row", providerID: "cancelled")
        let cancelResult = await controller.runSocketAction(
            item: cancelledItem,
            action: PaletteAction(id: "open", title: "Open", kind: .custom)
        )
        XCTAssertFalse(cancelResult.ok)
        XCTAssertEqual(cancelResult.message, "Cancelled")
        let cancelledCount = try await store.useCounts(for: [cancelledItem.stableID])[cancelledItem.stableID] ?? 0
        XCTAssertEqual(cancelledCount, 0)
    }

    func testSuccessfulActionNotifiesActionObservingProvider() async throws {
        let provider = ActionObserverTestProvider()
        controller.replace(registry: ProviderRegistry(providers: [provider], prefix: "/"), configuration: PaletteConfig())
        let item = PaletteItem(id: "row", title: "Row", providerID: "obs")
        let copy = PaletteAction(id: "copy", title: "Copy", kind: .copyText, value: .text("hi"))
        let ok = await controller.runSocketAction(item: item, action: copy)
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(provider.performedIDs, ["row:copy"])

        let failing = PaletteAction(id: "missing", title: "Missing", kind: .copyText, value: .none)
        let failed = await controller.runSocketAction(item: item, action: failing)
        XCTAssertFalse(failed.ok)
        XCTAssertEqual(provider.performedIDs, ["row:copy"], "failed actions are not recorded")
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition not met within \(timeout)s")
    }
}
