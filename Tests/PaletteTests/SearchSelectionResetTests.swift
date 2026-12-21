import AppKit
import Combine
import XCTest
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime
@testable import PaletteApp

@MainActor
final class SearchSelectionResetTests: XCTestCase {
    private final class StubProvider: PaletteProvider, @unchecked Sendable {
        let descriptor: ProviderDescriptor
        private let handler: @Sendable (SearchRequest) -> [PaletteItem]
        private let lock = NSLock()
        private var calls = 0

        init(
            id: String = "test",
            name: String = "Test",
            trigger: String? = "test",
            handler: @escaping @Sendable (SearchRequest) -> [PaletteItem]
        ) {
            descriptor = ProviderDescriptor(id: id, name: name, trigger: trigger, isGlobal: true)
            self.handler = handler
        }

        var callCount: Int {
            lock.withLock { calls }
        }

        func search(_ request: SearchRequest) async throws -> [PaletteItem] {
            lock.withLock { calls += 1 }
            return handler(request)
        }
    }

    private var root: URL!
    private var paths: PalettePaths!
    private var store: PaletteStore!
    private var themeManager: ThemeManager!
    private var controller: SearchController!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-selection-\(UUID().uuidString)", isDirectory: true)
        paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        store = try PaletteStore(path: paths.databaseFile.path)
        themeManager = ThemeManager(paths: paths, selection: ThemeSelection(), store: store)
    }

    override func tearDown() {
        controller = nil
        themeManager = nil
        store = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeController(
        provider: StubProvider,
        configuration: PaletteConfig = PaletteConfig()
    ) -> SearchController {
        SearchController(
            registry: ProviderRegistry(
                providers: [provider],
                prefix: "/",
                global: [provider.descriptor.id]
            ),
            configuration: configuration,
            paths: paths,
            store: store,
            launcher: LauncherService(),
            pasteboard: PasteboardService(),
            themeManager: themeManager,
            clipboardMonitor: nil
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for condition", file: file, line: line)
    }

    private func waitForSearchPublish(
        timeout: TimeInterval = 2,
        _ operation: @MainActor () -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let published = expectation(description: "items published")
        var cancellable: AnyCancellable?
        var fulfilled = false
        cancellable = controller.$items.dropFirst().sink { _ in
            guard !fulfilled else { return }
            fulfilled = true
            published.fulfill()
        }
        operation()
        await fulfillment(of: [published], timeout: timeout)
        cancellable?.cancel()
    }

    private func item(_ id: String, title: String, score: Double) -> PaletteItem {
        PaletteItem(id: id, title: title, score: score, providerID: "test")
    }

    /// Exact regression: `blogs` -> `blog` re-ranks Blog above src; selection
    /// must follow the new top row instead of staying on src.
    func testBackspaceFromBlogsToBlogSelectsTopResult() async {
        let provider = StubProvider { request in
            if request.text == "blogs" {
                return [
                    PaletteItem(id: "src", title: "src", score: 100, providerID: "test"),
                    PaletteItem(id: "blog", title: "Blog", score: 50, providerID: "test"),
                ]
            }
            return [
                PaletteItem(id: "blog", title: "Blog", score: 100, providerID: "test"),
                PaletteItem(id: "src", title: "src", score: 50, providerID: "test"),
            ]
        }
        controller = makeController(provider: provider)

        controller.query = "blogs"
        await waitUntil { provider.callCount == 1 && !self.controller.isSearching }
        XCTAssertEqual(controller.selectedItem?.title, "src")

        controller.query = "blog"
        await waitUntil { provider.callCount == 2 && !self.controller.isSearching }
        XCTAssertEqual(controller.items.first?.title, "Blog")
        XCTAssertEqual(controller.selectionIndex, 0)
        XCTAssertEqual(controller.selectedItem?.title, "Blog")
    }

    func testTypingForwardResetsSelectionImmediatelyAndAfterResults() async {
        let items = [
            PaletteItem(id: "a", title: "Alpha", score: 30, providerID: "test"),
            PaletteItem(id: "b", title: "Beta", score: 20, providerID: "test"),
            PaletteItem(id: "c", title: "Gamma", score: 10, providerID: "test"),
        ]
        let provider = StubProvider { _ in items }
        controller = makeController(provider: provider)

        controller.query = "a"
        await waitUntil { provider.callCount == 1 && !self.controller.isSearching }
        controller.select(1)
        XCTAssertEqual(controller.selectionIndex, 1)

        controller.query = "ab"
        XCTAssertEqual(controller.selectionIndex, 0, "selection resets as soon as the query changes")
        await waitUntil { provider.callCount == 2 && !self.controller.isSearching }
        XCTAssertEqual(controller.selectionIndex, 0)
        XCTAssertEqual(controller.selectedItem?.title, "Alpha")
    }

    func testSameQueryRefreshPreservesArrowSelectionButEditResets() async {
        let items = [
            PaletteItem(id: "a", title: "Alpha", score: 30, providerID: "test"),
            PaletteItem(id: "b", title: "Beta", score: 20, providerID: "test"),
            PaletteItem(id: "c", title: "Gamma", score: 10, providerID: "test"),
        ]
        let provider = StubProvider { _ in items }
        controller = makeController(provider: provider)

        controller.query = "a"
        await waitUntil { provider.callCount == 1 && !self.controller.isSearching }
        controller.select(1)

        controller.refreshResults()
        XCTAssertEqual(controller.selectionIndex, 1, "refresh keeps the selection while the query is unchanged")
        await waitUntil { provider.callCount == 2 && !self.controller.isSearching }
        XCTAssertEqual(controller.selectionIndex, 1)
        XCTAssertEqual(controller.selectedItem?.title, "Beta")

        controller.query = "ab"
        await waitUntil { provider.callCount == 3 && !self.controller.isSearching }
        XCTAssertEqual(controller.selectionIndex, 0)
        XCTAssertEqual(controller.selectedItem?.title, "Alpha")
    }

    func testRailScopeSwitchResetsSelection() async {
        let items = [
            PaletteItem(id: "a", title: "Alpha", score: 30, providerID: "test"),
            PaletteItem(id: "b", title: "Beta", score: 20, providerID: "test"),
            PaletteItem(id: "c", title: "Gamma", score: 10, providerID: "test"),
        ]
        let provider = StubProvider { _ in items }
        controller = makeController(provider: provider)

        controller.query = "x"
        await waitUntil { provider.callCount == 1 && !self.controller.isSearching }
        controller.select(1)

        controller.selectRail("test")
        XCTAssertEqual(controller.selectionIndex, 0, "switching to a provider rail resets to the top")
        await waitUntil { provider.callCount == 2 && !self.controller.isSearching }
        XCTAssertEqual(controller.query, "/test ")
        XCTAssertEqual(controller.selectedItem?.title, "Alpha")
        XCTAssertEqual(controller.selectionIndex, 0)

        controller.select(1)
        controller.selectRail("everything")
        XCTAssertEqual(controller.selectionIndex, 0, "leaving a provider rail resets to the top")
        await waitUntil { provider.callCount == 3 && !self.controller.isSearching }
        XCTAssertEqual(controller.query, "")
        XCTAssertEqual(controller.selectionIndex, 0)
    }

    func testScopedProviderRailResetsSelection() async {
        let items = [
            PaletteItem(id: "a", title: "Alpha", score: 30, providerID: "apps"),
            PaletteItem(id: "b", title: "Beta", score: 20, providerID: "apps"),
            PaletteItem(id: "c", title: "Gamma", score: 10, providerID: "apps"),
        ]
        let provider = StubProvider(id: "apps", name: "Apps", trigger: nil) { _ in items }
        controller = makeController(provider: provider)

        controller.query = "x"
        await waitUntil { provider.callCount == 1 && !self.controller.isSearching }
        controller.select(1)

        controller.selectRail("apps")
        XCTAssertEqual(controller.selectionIndex, 0)
        await waitUntil { provider.callCount == 2 && !self.controller.isSearching }
        XCTAssertEqual(controller.scopeProviderID, "apps")
        XCTAssertEqual(controller.selectedItem?.title, "Alpha")
        XCTAssertEqual(controller.selectionIndex, 0)

        controller.select(1)
        controller.selectRail("everything")
        XCTAssertEqual(controller.selectionIndex, 0)
        await waitUntil { provider.callCount == 3 && !self.controller.isSearching }
        XCTAssertNil(controller.scopeProviderID)
        XCTAssertEqual(controller.selectedItem?.title, "Alpha")
        XCTAssertEqual(controller.selectionIndex, 0)
    }

    func testBangPathResetsOnQueryChangeAndPreservesOnRefresh() async {
        var configuration = PaletteConfig()
        configuration.webSearchEngines = [
            WebSearchEngine(name: "DX", urlTemplate: "https://dx.test/?q={query}", keyword: "dx"),
            WebSearchEngine(name: "DY", urlTemplate: "https://dy.test/?q={query}", keyword: "dy"),
        ]
        let provider = StubProvider { _ in [] }
        controller = makeController(provider: provider, configuration: configuration)

        await waitForSearchPublish { controller.query = "!" }
        XCTAssertEqual(controller.items.count, 2)
        controller.select(1)
        XCTAssertEqual(controller.selectionIndex, 1)

        await waitForSearchPublish { controller.query = "!d" }
        XCTAssertEqual(controller.items.count, 2)
        XCTAssertEqual(controller.selectionIndex, 0)

        controller.select(1)
        await waitForSearchPublish { controller.refreshResults() }
        XCTAssertEqual(controller.selectionIndex, 1, "refreshing the same bang query keeps the selection")
    }

    func testActionsModeKeepsSelectionAndReturnsToTheSameRow() async {
        let items = [
            PaletteItem(id: "a", title: "Alpha", score: 30, providerID: "test"),
            PaletteItem(id: "b", title: "Beta", score: 20, providerID: "test"),
            PaletteItem(id: "c", title: "Gamma", score: 10, providerID: "test"),
        ]
        let provider = StubProvider { _ in items }
        controller = makeController(provider: provider)

        controller.query = "x"
        await waitUntil { provider.callCount == 1 && !self.controller.isSearching }
        controller.select(1)

        controller.toggleActions()
        XCTAssertTrue(controller.actionsMode)
        XCTAssertEqual(controller.selectionIndex, 1)

        controller.query = "zzz"
        XCTAssertTrue(controller.actionsMode)
        XCTAssertEqual(controller.selectionIndex, 1, "filtering actions must not move the row selection")

        controller.toggleActions()
        XCTAssertFalse(controller.actionsMode)
        XCTAssertEqual(controller.query, "x")
        await waitUntil { provider.callCount == 2 && !self.controller.isSearching }
        XCTAssertEqual(controller.selectionIndex, 1, "closing actions keeps the owner row selected")
        XCTAssertEqual(controller.selectedItem?.title, "Beta")
    }

    func testSettingsWindowJoinsAllSpacesAndFullScreenAuxiliary() {
        let behavior = AppDelegate.settingsWindowCollectionBehavior
        XCTAssertTrue(behavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(behavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(behavior.contains(.fullScreenPrimary))
    }
}
