import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

private actor FakeMenuSource: MenuSource {
    var commandsList: [MenuCommand]
    var pressResult: Bool
    private var commandCalls = 0
    private var pressCalls: [(path: [String], pid: pid_t)] = []

    init(commands: [MenuCommand] = [], pressResult: Bool = true) {
        self.commandsList = commands
        self.pressResult = pressResult
    }

    func setCommands(_ value: [MenuCommand]) { commandsList = value }
    func setPressResult(_ value: Bool) { pressResult = value }

    func commands(for pid: pid_t) async -> [MenuCommand] {
        commandCalls += 1
        return commandsList
    }

    func press(path: [String], pid: pid_t) async -> Bool {
        pressCalls.append((path, pid))
        return pressResult
    }

    func stats() -> (commands: Int, presses: [(path: [String], pid: pid_t)]) {
        (commandCalls, pressCalls)
    }
}

private final class MenuTargetBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: MenuTarget?

    init(_ value: MenuTarget?) { self.value = value }

    var target: MenuTarget? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class MenuProviderTests: XCTestCase {
    private let roots: [MenuNode] = [
        MenuNode(title: "File", children: [
            MenuNode(title: "New Window"),
            MenuNode(title: "Export", children: [
                MenuNode(title: "PDF…"),
                MenuNode(title: "Disabled Export", enabled: false),
            ]),
            MenuNode(title: ""), // separator
        ]),
        MenuNode(title: "Edit", children: [
            MenuNode(title: "Copy"),
            MenuNode(title: "Paste", enabled: false),
            MenuNode(title: "Transformations", children: [
                MenuNode(title: "Make Upper Case"),
            ]),
        ]),
        MenuNode(title: "Lone Menu Bar Item"),
    ]

    private let target = MenuTarget(pid: 4242, name: "Finder")

    private var fixtureCommands: [MenuCommand] {
        MenuTree.commands(from: roots)
    }

    // MARK: - Pure tree

    func testFlattenBuildsPathsDropsSeparatorsAndDisabledLeaves() {
        let commands = fixtureCommands
        XCTAssertEqual(commands.map(\.displayPath), [
            "File > New Window",
            "File > Export > PDF…",
            "Edit > Copy",
            "Edit > Transformations > Make Upper Case",
        ])
        XCTAssertEqual(commands[1].path, ["File", "Export", "PDF…"])
        XCTAssertFalse(commands.contains { $0.displayPath.contains("Disabled") })
        XCTAssertFalse(commands.contains { $0.displayPath.contains("Paste") })
        XCTAssertFalse(commands.contains { $0.displayPath.contains("Lone") })
    }

    func testFlattenRespectsDepthAndCountCaps() {
        let shallow = MenuTree.commands(from: roots, maxDepth: 1)
        XCTAssertEqual(shallow.map(\.displayPath), ["File > New Window", "Edit > Copy"])
        let deep = MenuTree.commands(from: roots, maxDepth: 2)
        XCTAssertTrue(deep.map(\.displayPath).contains("File > Export > PDF…"))
        XCTAssertTrue(deep.map(\.displayPath).contains("Edit > Transformations > Make Upper Case"))
        let deeper = MenuTree.commands(from: roots, maxDepth: 0)
        XCTAssertTrue(deeper.isEmpty)

        let capped = MenuTree.commands(from: roots, maxCount: 2)
        XCTAssertEqual(capped.count, 2)
        XCTAssertEqual(capped.map(\.displayPath), ["File > New Window", "File > Export > PDF…"])

        XCTAssertTrue(MenuTree.commands(from: []).isEmpty)
        XCTAssertTrue(MenuTree.commands(from: [MenuNode(title: "Only Root")]).isEmpty)
    }

    func testPathEncodingRoundTripsTitlesWithPunctuation() {
        let path = ["File", "Export > PDF", "A · B", "C", "item"]
        let encoded = MenuTree.encode(path)
        XCTAssertEqual(MenuTree.decode(encoded), path)
        XCTAssertEqual(MenuTree.decode(""), [])
        XCTAssertTrue(encoded.contains(MenuTree.pathSeparator))
    }

    func testRowsFilterRankAndCarryPressAction() throws {
        let rows = MenuProvider.rows(commands: fixtureCommands, query: "", target: target, limit: 10)
        XCTAssertEqual(rows.map(\.title), ["New Window", "PDF…", "Copy", "Make Upper Case"])
        XCTAssertEqual(rows[1].subtitle, "File > Export · Finder")
        XCTAssertEqual(rows[1].id, "menu:4242:File > Export > PDF…")
        XCTAssertEqual(rows[1].preview, .text("File > Export > PDF…"))

        let export = try XCTUnwrap(rows[1].actions.first)
        XCTAssertEqual(export.id, "press")
        XCTAssertEqual(export.kind, .custom)
        XCTAssertEqual(export.value.object?["pid"], "4242")
        XCTAssertEqual(MenuTree.decode(try XCTUnwrap(export.value.object?["path"])), ["File", "Export", "PDF…"])

        let filtered = MenuProvider.rows(commands: fixtureCommands, query: "export", target: target, limit: 10)
        XCTAssertEqual(filtered.first?.title, "PDF…")
        let fullPath = MenuProvider.rows(commands: fixtureCommands, query: "Edit Transformations", target: target, limit: 10)
        XCTAssertEqual(fullPath.map(\.title), ["Make Upper Case"])
        XCTAssertTrue(MenuProvider.rows(commands: fixtureCommands, query: "zzzz", target: target, limit: 10).isEmpty)
        XCTAssertEqual(MenuProvider.rows(commands: fixtureCommands, query: "", target: target, limit: 2).count, 2)
    }

    // MARK: - Provider

    func testUntrustedAccessibilityShowsGuidanceWithoutReadingMenus() async throws {
        let source = FakeMenuSource(commands: fixtureCommands)
        let provider = MenuProvider(
            source: source,
            bridge: UtilityBridge(),
            target: { self.target },
            isTrusted: { false }
        )
        let items = try await provider.search(SearchRequest(text: "export", isBound: true))
        let row = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(row.id, "menu-accessibility")
        XCTAssertTrue(row.title.contains("Accessibility permission required"))
        XCTAssertTrue(row.subtitle?.contains("Privacy & Security → Accessibility") == true)
        XCTAssertEqual(row.trouble?.title, row.title)
        let action = try XCTUnwrap(row.actions.first)
        XCTAssertEqual(action.kind, .openURL)
        XCTAssertTrue(action.value.text?.contains("Privacy_Accessibility") == true)
        let stats = await source.stats()
        XCTAssertEqual(stats.commands, 0)
    }

    func testNoTargetAndEmptyMenuShowMessageRows() async throws {
        let noTarget = MenuProvider(
            source: FakeMenuSource(commands: fixtureCommands),
            bridge: UtilityBridge(),
            target: { nil },
            isTrusted: { true }
        )
        let noTargetItems = try await noTarget.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(noTargetItems.first?.id, "menu-no-app")

        let empty = MenuProvider(
            source: FakeMenuSource(commands: []),
            bridge: UtilityBridge(),
            target: { self.target },
            isTrusted: { true }
        )
        let emptyItems = try await empty.search(SearchRequest(text: "", isBound: true))
        let row = try XCTUnwrap(emptyItems.first)
        XCTAssertEqual(row.id, "menu-empty")
        XCTAssertTrue(row.subtitle?.contains("Finder") == true)
    }

    func testSearchReturnsRankedRowsAndNoMatchMessage() async throws {
        let source = FakeMenuSource(commands: fixtureCommands)
        let provider = MenuProvider(
            source: source,
            bridge: UtilityBridge(),
            target: { self.target },
            isTrusted: { true }
        )
        let export = try await provider.search(SearchRequest(text: "export", isBound: true))
        XCTAssertEqual(export.first?.title, "PDF…")
        XCTAssertEqual(export.first?.group, "Finder")

        let none = try await provider.search(SearchRequest(text: "zzzz", isBound: true))
        let row = try XCTUnwrap(none.first)
        XCTAssertEqual(row.id, "menu-none")
        XCTAssertTrue(row.title.contains("zzzz"))
        XCTAssertTrue(row.subtitle?.contains("Finder") == true)
    }

    func testMenuTreeIsCachedBrieflyAndPerApp() async throws {
        let source = FakeMenuSource(commands: fixtureCommands)
        let clock = UtilityClock(utilityDate("2026-12-23T12:00:00Z"))
        let targetBox = MenuTargetBox(target)
        let provider = MenuProvider(
            source: source,
            bridge: UtilityBridge(),
            target: { targetBox.target },
            isTrusted: { true },
            now: { clock.now },
            ttl: 3
        )
        _ = try await provider.search(SearchRequest(text: "", isBound: true))
        _ = try await provider.search(SearchRequest(text: "export", isBound: true))
        var stats = await source.stats()
        XCTAssertEqual(stats.commands, 1, "second search inside the TTL uses the cache")

        clock.advance(4)
        _ = try await provider.search(SearchRequest(text: "", isBound: true))
        stats = await source.stats()
        XCTAssertEqual(stats.commands, 2, "expired cache refreshes")

        targetBox.target = MenuTarget(pid: 777, name: "Safari")
        _ = try await provider.search(SearchRequest(text: "", isBound: true))
        stats = await source.stats()
        XCTAssertEqual(stats.commands, 3, "a different frontmost app misses the cache")
    }

    func testActivatePressesDecodedPathNotifiesAndInvalidatesCache() async throws {
        let source = FakeMenuSource(commands: fixtureCommands)
        let bridge = UtilityBridge()
        let provider = MenuProvider(
            source: source,
            bridge: bridge,
            target: { self.target },
            isTrusted: { true }
        )
        _ = try await provider.search(SearchRequest(text: "", isBound: true))
        let rows = MenuProvider.rows(commands: fixtureCommands, query: "export", target: target, limit: 5)
        let item = try XCTUnwrap(rows.first)
        let action = try XCTUnwrap(item.actions.first)

        try await provider.activate(item, action: action)
        var stats = await source.stats()
        XCTAssertEqual(stats.presses.count, 1)
        XCTAssertEqual(stats.presses.first?.path, ["File", "Export", "PDF…"])
        XCTAssertEqual(stats.presses.first?.pid, 4242)
        var messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Ran File > Export > PDF…"])

        // A successful press drops the 3 s cache so the next search re-reads the menu.
        _ = try await provider.search(SearchRequest(text: "", isBound: true))
        stats = await source.stats()
        XCTAssertEqual(stats.commands, 2)

        await source.setPressResult(false)
        try await provider.activate(item, action: action)
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Could not run File > Export > PDF…")

        let broken = PaletteAction(id: "press", title: "Run", kind: .custom, value: .object(["pid": "4242", "path": "only-one"]))
        try await provider.activate(item, action: broken)
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Menu command is missing its path")
    }
}
