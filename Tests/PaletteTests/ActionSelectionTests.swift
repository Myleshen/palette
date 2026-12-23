import TOMLKit
import XCTest
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteProviders

private struct FakeAX: AXReading {
    var trusted: Bool
    var outcome: AXReadOutcome

    func isTrusted() -> Bool { trusted }
    func selectedText(pid: pid_t) -> AXReadOutcome { outcome }
}

private struct FakeFinder: FinderReading {
    var outcome: FinderReadOutcome

    func selectedPaths() -> FinderReadOutcome { outcome }
}

final class ActionSelectionTests: XCTestCase {
    private let descriptor = SelectionProvider(box: SelectionContextBox()).descriptor

    // MARK: - Row shaping

    func testUnavailableSelectionShowsRetryRow() {
        for result in [nil, SelectionCaptureResult.empty] {
            let items = SelectionProvider.items(for: result, engines: WebSearchEngine.defaults, webSearchEnabled: true, provider: descriptor)
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items[0].id, "selection:empty")
            XCTAssertEqual(items[0].actions.first?.id, "selection-retry")
            XCTAssertEqual(items[0].actions.first?.kind, .custom)
            XCTAssertTrue(items[0].subtitle?.contains("selection") == true)
        }
    }

    func testPermissionRowRoutesToSettingsAnchor() {
        let items = SelectionProvider.items(
            for: .accessibilityDenied,
            engines: WebSearchEngine.defaults,
            webSearchEnabled: true,
            provider: descriptor
        )
        let row = try? XCTUnwrap(items.first)
        XCTAssertEqual(row?.id, "selection:permission")
        XCTAssertEqual(row?.trouble?.settingsAnchor, "general-permissions")
        XCTAssertEqual(row?.actions.map(\.id), ["selection-retry", "open-settings"])
        XCTAssertTrue(row?.subtitle?.contains("Accessibility") == true)
    }

    func testFailedSelectionShowsVisibleMessage() {
        let items = SelectionProvider.items(
            for: .failed("Finder selection failed: not authorized"),
            engines: WebSearchEngine.defaults,
            webSearchEnabled: true,
            provider: descriptor
        )
        XCTAssertEqual(items.first?.id, "selection:error")
        XCTAssertEqual(items.first?.subtitle, "Finder selection failed: not authorized")
        XCTAssertEqual(items.first?.actions.first?.id, "selection-retry")
        XCTAssertEqual(items.first?.trouble?.detail, "Finder selection failed: not authorized")
    }

    func testTextSelectionBuildsSearchCopyAskAndTransformRows() throws {
        let items = SelectionProvider.items(
            for: .text("hello world"),
            engines: WebSearchEngine.defaults,
            webSearchEnabled: true,
            provider: descriptor
        )
        let ids = items.map(\.id)
        XCTAssertFalse(ids.contains("selection:open-url"))
        XCTAssertTrue(ids.contains("selection:search:google"))
        XCTAssertTrue(ids.contains("selection:copy"))
        XCTAssertTrue(ids.contains("selection:ask"))
        XCTAssertTrue(ids.contains("selection:transform:uppercase"))
        XCTAssertTrue(ids.contains("selection:transform:slug"))

        let google = try XCTUnwrap(items.first { $0.id == "selection:search:google" })
        XCTAssertEqual(google.title, "Search Google for “hello world”")
        XCTAssertEqual(google.actions.first?.kind, .openURL)
        XCTAssertEqual(google.actions.first?.value.object?["url"], "https://www.google.com/search?q=hello%20world")
        XCTAssertNil(google.actions.first?.value.object?["mode"])

        let copy = try XCTUnwrap(items.first { $0.id == "selection:copy" })
        XCTAssertEqual(copy.actions.first?.kind, .copyText)
        XCTAssertEqual(copy.actions.first?.value.text, "hello world")
        XCTAssertEqual(copy.actions.dropFirst().first?.kind, .pasteText)

        let ask = try XCTUnwrap(items.first { $0.id == "selection:ask" })
        XCTAssertEqual(ask.actions.first?.id, "selection-ask")
        XCTAssertEqual(ask.actions.first?.kind, .custom)
        XCTAssertEqual(ask.actions.first?.value.text, "hello world")

        let upper = try XCTUnwrap(items.first { $0.id == "selection:transform:uppercase" })
        XCTAssertEqual(upper.title, "Transform: Uppercase")
        XCTAssertEqual(upper.actions.first?.kind, .copyText)
        XCTAssertEqual(upper.actions.first?.value.text, "HELLO WORLD")
        XCTAssertEqual(upper.actions.dropFirst().first?.kind, .pasteText)

        // Scores keep the primary action first and transforms last.
        XCTAssertEqual(items.first?.id, "selection:search:google")
        let scores = items.map(\.score)
        XCTAssertEqual(scores, scores.sorted(by: >))
    }

    func testWebSearchDisabledSkipsSearchRows() {
        let items = SelectionProvider.items(
            for: .text("hello world"),
            engines: WebSearchEngine.defaults,
            webSearchEnabled: false,
            provider: descriptor
        )
        XCTAssertFalse(items.contains { $0.id.hasPrefix("selection:search:") })
        XCTAssertEqual(items.first?.id, "selection:copy")
    }

    func testSelectedURLOpensDirectly() {
        XCTAssertEqual(SelectionText.openableURL(in: " https://example.com/a?b=1\n")?.absoluteString, "https://example.com/a?b=1")
        XCTAssertNil(SelectionText.openableURL(in: "https://example.com and more"))
        XCTAssertNil(SelectionText.openableURL(in: "example.com"))
        XCTAssertNil(SelectionText.openableURL(in: "ftp://example.com"))
        XCTAssertNil(SelectionText.openableURL(in: "https://"))
        XCTAssertNil(SelectionText.openableURL(in: "   "))

        let items = SelectionProvider.items(
            for: .text("https://example.com/a?b=1"),
            engines: WebSearchEngine.defaults,
            webSearchEnabled: true,
            provider: descriptor
        )
        XCTAssertEqual(items.first?.id, "selection:open-url")
        XCTAssertEqual(items.first?.actions.first?.kind, .openURL)
        XCTAssertEqual(items.first?.actions.first?.value.text, "https://example.com/a?b=1")
        XCTAssertEqual(items.first?.actions.dropFirst().first?.id, "copy-url")
    }

    func testFinderFilesRows() {
        let folderPath = NSHomeDirectory() + "/projects/docs"
        let paths = ["/tmp/notes.txt", folderPath]
        let items = SelectionProvider.items(
            for: .files(paths),
            engines: WebSearchEngine.defaults,
            webSearchEnabled: true,
            provider: descriptor,
            isDirectory: { $0 == folderPath }
        )
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].id, "selection:files:all")
        XCTAssertEqual(items[0].title, "2 Finder Items Selected")
        XCTAssertEqual(items[0].actions.first?.kind, .copyFiles)
        XCTAssertEqual(items[0].actions.first?.value.list, paths)
        XCTAssertEqual(items[0].actions.dropFirst().first?.kind, .copyText)
        XCTAssertEqual(items[0].actions.dropFirst().first?.value.text, paths.joined(separator: "\n"))
        XCTAssertEqual(items[0].actions.last?.kind, .reveal)
        XCTAssertEqual(items[0].preview, .files(paths: paths))

        let file = items[1]
        XCTAssertEqual(file.id, "selection:file:/tmp/notes.txt")
        XCTAssertEqual(file.title, "notes.txt")
        XCTAssertEqual(file.icon, .symbol("doc"))
        XCTAssertEqual(file.actions.map(\.kind), [.openPath, .reveal, .copyText, .copyFiles])
        XCTAssertEqual(file.actions.first?.value.text, "/tmp/notes.txt")
        XCTAssertEqual(file.actions.last?.value.list, ["/tmp/notes.txt"])

        let folder = items[2]
        XCTAssertEqual(folder.icon, .symbol("folder"))
        XCTAssertEqual(folder.subtitle, "~/projects")

        let single = SelectionProvider.items(
            for: .files(["/tmp/notes.txt"]),
            engines: [],
            webSearchEnabled: false,
            provider: descriptor,
            isDirectory: { _ in false }
        )
        XCTAssertEqual(single.map(\.id), ["selection:file:/tmp/notes.txt"])
    }

    func testFinderPathParsing() {
        XCTAssertEqual(
            FinderSelection.parsePaths("/Users/me/a b.txt\n/Users/me/c,d.txt\n\n"),
            ["/Users/me/a b.txt", "/Users/me/c,d.txt"]
        )
        XCTAssertEqual(
            FinderSelection.parsePaths("/Users/me/x\r\nrelative/path\n"),
            ["/Users/me/x"]
        )
        XCTAssertEqual(FinderSelection.parsePaths(""), [])
        XCTAssertTrue(FinderSelection.script.contains("POSIX path"))
        XCTAssertTrue(FinderSelection.script.contains("Finder"))
    }

    // MARK: - Capture routing

    func testCaptureRoutesThroughInjectedReaders() {
        let denied = FakeAX(trusted: false, outcome: .text("unused"))
        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.example.editor",
                frontmostPID: 10,
                ax: denied,
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .accessibilityDenied
        )

        let reading = FakeAX(trusted: true, outcome: .text("selected words"))
        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.example.editor",
                frontmostPID: 10,
                ax: reading,
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .text("selected words")
        )

        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.example.editor",
                frontmostPID: 10,
                ax: FakeAX(trusted: true, outcome: .text("  \n ")),
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .empty
        )

        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.example.editor",
                frontmostPID: 10,
                ax: FakeAX(trusted: true, outcome: .apiDisabled),
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .accessibilityDenied
        )

        guard case .failed(let message) = SelectionCapture.capture(
            frontmostBundleID: "com.example.editor",
            frontmostPID: 10,
            ax: FakeAX(trusted: true, outcome: .unsupported),
            finder: FakeFinder(outcome: .empty),
            ownBundleID: "dev.myleshen.palette"
        ) else {
            return XCTFail("an unsupported app should be reported, not silently empty")
        }
        XCTAssertTrue(message.contains("does not expose selected text"))
        XCTAssertTrue(message.contains("/clip"))
    }

    func testCapturePrefersFinderSelectionAndSurfacesFinderErrors() {
        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.apple.finder",
                frontmostPID: 20,
                ax: FakeAX(trusted: true, outcome: .text("ignored")),
                finder: FakeFinder(outcome: .paths(["/Users/me/one.txt", "bad", "/Users/me/two.txt"])),
                ownBundleID: "dev.myleshen.palette"
            ),
            .files(["/Users/me/one.txt", "/Users/me/two.txt"])
        )

        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.apple.finder",
                frontmostPID: 20,
                ax: FakeAX(trusted: false, outcome: .empty),
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .empty
        )

        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "com.apple.finder",
                frontmostPID: 20,
                ax: FakeAX(trusted: true, outcome: .empty),
                finder: FakeFinder(outcome: .failed("Allow Palette to control Finder")),
                ownBundleID: "dev.myleshen.palette"
            ),
            .failed("Allow Palette to control Finder")
        )
    }

    func testCaptureIgnoresMissingFrontmostAndOwnApp() {
        let ax = FakeAX(trusted: true, outcome: .text("text"))
        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: nil,
                frontmostPID: nil,
                ax: ax,
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .empty
        )
        XCTAssertEqual(
            SelectionCapture.capture(
                frontmostBundleID: "dev.myleshen.palette",
                frontmostPID: 1,
                ax: ax,
                finder: FakeFinder(outcome: .empty),
                ownBundleID: "dev.myleshen.palette"
            ),
            .empty
        )
    }

    // MARK: - Provider

    func testProviderDescriptorAndFiltering() async throws {
        let box = SelectionContextBox(.text("hello world"))
        let provider = SelectionProvider(box: box)
        XCTAssertEqual(provider.descriptor.id, "selection")
        XCTAssertEqual(provider.descriptor.trigger, "selection")
        XCTAssertFalse(provider.descriptor.isGlobal)

        let all = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertTrue(all.contains { $0.id == "selection:copy" })
        XCTAssertTrue(all.contains { $0.id == "selection:ask" })

        let filtered = try await provider.search(SearchRequest(text: "uppercase", isBound: true))
        XCTAssertTrue(filtered.contains { $0.id == "selection:transform:uppercase" })
        XCTAssertFalse(filtered.contains { $0.id == "selection:copy" })

        let emptyBox = SelectionContextBox(.empty)
        let emptyProvider = SelectionProvider(box: emptyBox)
        let status = try await emptyProvider.search(SearchRequest(text: "no-such-row", isBound: true))
        XCTAssertEqual(status.map(\.id), ["selection:empty"])

        let files = try await SelectionProvider(box: SelectionContextBox(.files(["/tmp/a"]))).search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(files.first?.id, "selection:file:/tmp/a")
    }

    // MARK: - Config + hotkey

    func testSelectionBindingNeedsNoValue() throws {
        var diagnostics: [Diagnostic] = []
        let table = try TOMLTable(string: """
        [[binding]]
        keys = "ctrl+alt+s"
        action = "selection"
        """)
        let config = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertEqual(config.bindings, [HotkeyBinding(keys: "ctrl+alt+s", action: .selection, value: "")])
        XCTAssertTrue(diagnostics.isEmpty)
        XCTAssertEqual(HotkeyAction(rawValue: "selection"), .selection)

        let usable = HotKeyBindings.usable(config.bindings)
        XCTAssertEqual(usable.usable.count, 1)
        XCTAssertTrue(usable.issues.isEmpty)
    }

    func testOtherBindingActionsStillRequireValues() throws {
        var diagnostics: [Diagnostic] = []
        let missingValue = try TOMLTable(string: """
        [[binding]]
        keys = "ctrl+alt+l"
        action = "launch"
        """)
        let config = try ConfigLoader.parse(missingValue, diagnostics: &diagnostics)
        XCTAssertTrue(config.bindings.isEmpty)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertTrue(diagnostics[0].message.contains("selection"))

        let rejected = HotKeyBindings.usable([HotkeyBinding(keys: "ctrl+alt+l", action: .launch, value: "")])
        XCTAssertTrue(rejected.usable.isEmpty)
        XCTAssertFalse(rejected.issues.isEmpty)
    }

    func testDefaultConfigIncludesQuicklinkGlobalAndSelectionExample() throws {
        let table = try TOMLTable(string: ConfigLoader.defaultTOML())
        let globals = try XCTUnwrap(table.table("providers")?.strArray("global"))
        XCTAssertTrue(globals.contains("quicklink"))
        XCTAssertEqual(Set(globals), Set(PaletteConfig.defaultGlobalProviders))
        XCTAssertTrue(ConfigLoader.defaultTOML().contains("action = \"selection\""))
        XCTAssertTrue(PaletteConfig.defaultGlobalProviders.contains("quicklink"))
    }
}
