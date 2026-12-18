import AppKit
import XCTest
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime
@testable import PaletteApp

private actor ConfirmBridge: HostBridge {
    private let confirmAnswer: String?
    private var notes: [String] = []
    private var prompts: [String] = []

    init(confirmAnswer: String? = nil) {
        self.confirmAnswer = confirmAnswer
    }

    func lastNotification() -> String? { notes.last }
    func promptTitles() -> [String] { prompts }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        prompts.append(title)
        return kind == .confirm ? confirmAnswer : nil
    }

    func notify(_ message: String) async {
        notes.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

@MainActor
final class AtlasBulkSelectionTests: XCTestCase {
    private var root: URL!
    private var paths: PalettePaths!
    private var store: PaletteStore!
    private var themeManager: ThemeManager!
    private var alpha: URL!
    private var beta: URL!
    private var log: URL!
    private var fakeTool: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-atlas-select-\(UUID().uuidString)", isDirectory: true)
        paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        store = try PaletteStore(path: paths.databaseFile.path)
        themeManager = ThemeManager(paths: paths, selection: ThemeSelection(), store: store)

        let dir = root.appendingPathComponent("dev/proj", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        alpha = URL(fileURLWithPath: (dir.appendingPathComponent("alpha.md").path as NSString).standardizingPath)
        beta = URL(fileURLWithPath: (dir.appendingPathComponent("beta note.md").path as NSString).standardizingPath)
        try "---\nreview: true\n---\n# Alpha\n".write(to: alpha, atomically: true, encoding: .utf8)
        try "---\nreview: true\n---\n# Beta\n".write(to: beta, atomically: true, encoding: .utf8)
        let stateFile = root.appendingPathComponent(".config/atlas/state.json")
        try FileManager.default.createDirectory(
            at: stateFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let state: [String: Any] = [
            "version": 2,
            "files": [
                alpha.path: ["title": "Alpha", "kind": "artifact", "last_seen": "2026-01-02"],
                beta.path: ["title": "Beta", "kind": "artifact", "last_seen": "2026-01-01"],
            ],
        ]
        try JSONSerialization.data(withJSONObject: state).write(to: stateFile)

        log = root.appendingPathComponent("review.log")
        let tools = root.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        fakeTool = tools.appendingPathComponent("atlas")
        let script = "#!/bin/sh\nprintf 'CALL\\n' >> '\(log.path)'\nprintf '%s\\n' \"$@\" >> '\(log.path)'\n"
        try script.write(to: fakeTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeTool.path)
    }

    override func tearDown() {
        themeManager = nil
        store = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeController(confirmAnswer: String?) -> (SearchController, ConfirmBridge) {
        let bridge = ConfirmBridge(confirmAnswer: confirmAnswer)
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: root.appendingPathComponent(".config/atlas/state.json"),
            previewDirectory: root.appendingPathComponent(".cache/atlas/preview", isDirectory: true),
            home: root.path,
            toolPath: { self.fakeTool.path }
        )
        let controller = SearchController(
            registry: ProviderRegistry(providers: [provider], prefix: "/"),
            configuration: PaletteConfig(),
            paths: paths,
            store: store,
            launcher: LauncherService(),
            pasteboard: PasteboardService(),
            themeManager: themeManager,
            clipboardMonitor: nil
        )
        return (controller, bridge)
    }

    private func waitFor(
        _ controller: SearchController,
        timeout: Double = 3,
        until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for expected controller state")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func key(_ keyCode: UInt16, _ characters: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func index(_ controller: SearchController, id: String) -> Int? {
        controller.items.firstIndex { $0.id == id }
    }

    private func logLines() -> [String] {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    func testSpaceTogglesSelectableRowWithoutActivating() async throws {
        let (controller, _) = makeController(confirmAnswer: "true")
        controller.query = "/atlas review"
        controller.refreshResults()
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }
        XCTAssertEqual(controller.items.count, 3)
        XCTAssertFalse(controller.items[0].isSelectable)

        let alphaIndex = try XCTUnwrap(index(controller, id: alpha.path))
        controller.select(alphaIndex)
        XCTAssertTrue(controller.handleKey(key(49, " ")))
        try await waitFor(controller) { controller.items.first?.title == "Review 1 selected" }

        XCTAssertEqual(controller.selectedIDs, [alpha.path])
        XCTAssertEqual(controller.query, "/atlas review")
        XCTAssertTrue(controller.isSelected(try XCTUnwrap(controller.selectedItem)))
        XCTAssertEqual(controller.selectedItem?.id, alpha.path)
        let action = try XCTUnwrap(controller.items.first?.actions.first)
        XCTAssertEqual(action.id, "review-selected")
        XCTAssertEqual(action.value, .list([alpha.path]))

        // Space again unticks it and the count row disappears.
        XCTAssertTrue(controller.handleKey(key(49, " ")))
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }
        XCTAssertTrue(controller.selectedIDs.isEmpty)
        XCTAssertEqual(controller.query, "/atlas review")
    }

    func testSpaceOnNonSelectableActionRowChangesNothing() async throws {
        let (controller, _) = makeController(confirmAnswer: "true")
        controller.query = "/atlas review"
        controller.refreshResults()
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }
        controller.select(0)
        XCTAssertTrue(controller.handleKey(key(49, " ")))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(controller.selectedIDs.isEmpty)
        XCTAssertEqual(controller.items.first?.title, "Mark all 2 reviewed")
    }

    func testSelectionSurvivesFilterAndClearsOnScopeLeave() async throws {
        let (controller, _) = makeController(confirmAnswer: "true")
        controller.query = "/atlas review"
        controller.refreshResults()
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }

        controller.select(try XCTUnwrap(index(controller, id: alpha.path)))
        _ = controller.handleKey(key(49, " "))
        try await waitFor(controller) { controller.items.first?.title == "Review 1 selected" }
        controller.select(try XCTUnwrap(index(controller, id: beta.path)))
        _ = controller.handleKey(key(49, " "))
        try await waitFor(controller) { controller.items.first?.title == "Review 2 selected" }
        XCTAssertEqual(controller.selectedIDs, [alpha.path, beta.path])

        // Typing inside the review scope keeps the still-visible selection.
        controller.query = "/atlas review alpha"
        try await waitFor(controller) {
            controller.items.map(\.title) == ["Review 1 selected", "Mark all 2 reviewed", "Alpha"]
        }
        XCTAssertEqual(controller.selectedIDs, [alpha.path])
        XCTAssertEqual(controller.items.first?.actions.first?.value, .list([alpha.path]))

        // Leaving the review scope (normal /atlas rows are not selectable) clears it.
        controller.query = "/atlas "
        controller.refreshResults()
        try await waitFor(controller) { controller.items.contains { $0.id == beta.path } }
        XCTAssertTrue(controller.selectedIDs.isEmpty)
        XCTAssertTrue(controller.items.allSatisfy { !$0.isSelectable })
    }

    func testCompletingBatchReviewClearsSelectionAndKeepsPanelOpen() async throws {
        let (controller, bridge) = makeController(confirmAnswer: "true")
        controller.query = "/atlas review"
        controller.refreshResults()
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }

        controller.select(try XCTUnwrap(index(controller, id: alpha.path)))
        _ = controller.handleKey(key(49, " "))
        try await waitFor(controller) { controller.items.first?.title == "Review 1 selected" }
        controller.select(try XCTUnwrap(index(controller, id: beta.path)))
        _ = controller.handleKey(key(49, " "))
        try await waitFor(controller) { controller.items.first?.title == "Review 2 selected" }

        controller.select(0)
        controller.executePrimary()
        try await waitFor(controller) { controller.selectedIDs.isEmpty }
        try await waitFor(controller) { !self.logLines().isEmpty }

        XCTAssertEqual(logLines(), ["CALL", "review", alpha.path, beta.path])
        let note = await bridge.lastNotification()
        XCTAssertEqual(note, "Reviewed 2 documents")
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }
        XCTAssertEqual(controller.query, "/atlas review")
        XCTAssertFalse(controller.items.isEmpty)
    }

    func testCancellingBatchReviewKeepsSelection() async throws {
        let (controller, bridge) = makeController(confirmAnswer: nil)
        controller.query = "/atlas review"
        controller.refreshResults()
        try await waitFor(controller) { controller.items.first?.title == "Mark all 2 reviewed" }

        controller.select(try XCTUnwrap(index(controller, id: alpha.path)))
        _ = controller.handleKey(key(49, " "))
        try await waitFor(controller) { controller.items.first?.title == "Review 1 selected" }

        controller.select(0)
        controller.executePrimary()
        try await waitFor(controller) { controller.selectedIDs.isEmpty == false }
        let deadline = Date().addingTimeInterval(3)
        while (await bridge.promptTitles().isEmpty), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(controller.selectedIDs, [alpha.path])
        XCTAssertEqual(controller.items.first?.title, "Review 1 selected")
        XCTAssertTrue(logLines().isEmpty)
        let prompts = await bridge.promptTitles()
        XCTAssertEqual(prompts, ["Mark 1 document reviewed?"])
    }
}
