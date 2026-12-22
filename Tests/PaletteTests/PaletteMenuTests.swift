import XCTest
import AppKit
@testable import PaletteApp
@testable import PaletteCore

/// The menu panel reuses this pure selection model; the item rules and the
/// keyboard path are pinned here without opening a window.
final class PaletteMenuTests: XCTestCase {
    private let items: [PaletteMenuItem] = [
        PaletteMenuItem(id: "first", title: "First", shortcut: "⌘1"),
        .separator("gap"),
        PaletteMenuItem(id: "off", title: "Disabled", enabled: false),
        PaletteMenuItem(id: "checked", title: "Checked", checked: true),
        PaletteMenuItem(id: "last", title: "Last"),
    ]

    func testInitialHighlightSkipsSeparatorsAndDisabledRows() {
        let selection = PaletteMenuSelection(items: items)
        XCTAssertEqual(selection.highlightedID, "first")
        XCTAssertEqual(selection.selectableIDs, ["first", "checked", "last"])
        XCTAssertEqual(selection.activation?.id, "first")
    }

    func testMoveSkipsNonSelectableRowsAndWraps() {
        var selection = PaletteMenuSelection(items: items)
        selection.move(1)
        XCTAssertEqual(selection.highlightedID, "checked")
        selection.move(1)
        XCTAssertEqual(selection.highlightedID, "last")
        selection.move(1)
        XCTAssertEqual(selection.highlightedID, "first")
        selection.move(-1)
        XCTAssertEqual(selection.highlightedID, "last")
    }

    func testHoveringDisabledOrSeparatorKeepsTheSelection() {
        var selection = PaletteMenuSelection(items: items)
        selection.highlight("off")
        XCTAssertEqual(selection.highlightedID, "first")
        selection.highlight("gap")
        XCTAssertEqual(selection.highlightedID, "first")
    }

    func testPreferredHighlightStartsOnTheCheckedRow() {
        var selection = PaletteMenuSelection(items: items, preferred: "checked")
        XCTAssertEqual(selection.activation?.id, "checked")
        selection.highlight("off")
        XCTAssertEqual(selection.highlightedID, "checked")
    }

    func testDismissClearsTheHighlightSoReturnRunsNothing() {
        var selection = PaletteMenuSelection(items: items)
        XCTAssertNotNil(selection.activation)
        selection.dismiss()
        XCTAssertNil(selection.highlightedID)
        XCTAssertNil(selection.activation)
    }

    func testAllDisabledMenuHasNoHighlight() {
        var selection = PaletteMenuSelection(items: [
            .separator("gap"),
            PaletteMenuItem(id: "off", title: "Disabled", enabled: false),
        ])
        XCTAssertNil(selection.highlightedID)
        selection.move(1)
        XCTAssertNil(selection.highlightedID)
        XCTAssertNil(selection.activation)
    }

    func testItemKeepsShortcutAndCheckedState() {
        let item = PaletteMenuItem(id: "id", title: "Title", shortcut: "⌘K", checked: true)
        XCTAssertEqual(item.shortcut, "⌘K")
        XCTAssertTrue(item.checked)
        XCTAssertTrue(item.isSelectable)
        XCTAssertFalse(PaletteMenuItem.separator("s").isSelectable)
        XCTAssertFalse(PaletteMenuItem(id: "x", title: "X", enabled: false).isSelectable)
    }

    /// Mirrors `PaletteMenuPicker`: menu ids map back to values, the current
    /// value is the checkmarked row, and a disabled row cannot be chosen.
    func testPickerSelectionRoundTripsAndSkipsDisabledRows() {
        let values = ["png", "jpg", "gif"]
        var selected = "png"
        let items = [
            PaletteMenuItem(id: "choice:0", title: "PNG", checked: selected == values[0]),
            .heading("heading:png", "Images"),
            PaletteMenuItem(id: "choice:1", title: "JPG", checked: selected == values[1], enabled: false),
            PaletteMenuItem(id: "choice:2", title: "GIF", checked: false),
        ]
        var model = PaletteMenuSelection(items: items)

        XCTAssertEqual(model.activation?.id, "choice:0")
        model.move(1)
        XCTAssertEqual(model.activation?.id, "choice:2", "disabled row and heading are skipped")
        if let id = model.activation?.id, let index = Int(id.dropFirst("choice:".count)) {
            selected = values[index]
        }
        XCTAssertEqual(selected, "gif")
        model.highlight("choice:1")
        XCTAssertEqual(model.activation?.id, "choice:2", "a disabled row cannot take the highlight")
        XCTAssertFalse(PaletteMenuItem.heading("h", "Heading").isSelectable)
    }

    /// The rows the real `PaletteMenuPicker` builds: the heading is drawn once
    /// for a repeated group, the current value is the checked row, and the id
    /// maps back to the value a picker would write.
    func testPickerBuilderCountsRowsAndRoundTripsTheChoice() {
        let values = ["png", "jpg", "gif"]
        let rows = paletteMenuPickerItems(
            choices: [
                PaletteMenuChoice(value: values[0], label: "PNG", heading: "Images"),
                PaletteMenuChoice(value: values[1], label: "JPG"),
                PaletteMenuChoice(value: values[2], label: "GIF", heading: "Images"),
            ],
            selected: values[0]
        )

        XCTAssertEqual(rows.count, 4, "three choices plus one heading")
        XCTAssertEqual(rows.filter(\.isSelectable).count, 3)

        var model = PaletteMenuSelection(items: rows)
        XCTAssertEqual(model.activation?.id, "choice:0")

        model.move(1)
        guard let id = model.activation?.id else { return XCTFail("no row highlighted") }
        let index = Int(id.dropFirst("choice:".count))
        XCTAssertEqual(index.map { values[$0] }, "jpg")
    }

    // MARK: - Search

    func testSearchAppearsOnlyAboveTheRowThreshold() {
        let short = (0..<PaletteMenuSearch.threshold).map {
            PaletteMenuItem(id: "row-\($0)", title: "Row \($0)")
        }
        XCTAssertFalse(PaletteMenuSearch.isSearchable(short))
        XCTAssertTrue(PaletteMenuSearch.isSearchable(short + [PaletteMenuItem(id: "extra", title: "Extra")]))
    }

    func testFilterMatchesCaseInsensitiveSubstringsAndKeepsEmptyQuery() {
        let items = [
            PaletteMenuItem(id: "solarized", title: "Solarized Dark"),
            PaletteMenuItem(id: "nord", title: "Nord"),
        ]
        XCTAssertEqual(PaletteMenuSearch.filtered(items, query: "SOLAR").map(\.id), ["solarized"])
        XCTAssertEqual(PaletteMenuSearch.filtered(items, query: "dark").map(\.id), ["solarized"])
        XCTAssertEqual(PaletteMenuSearch.filtered(items, query: "  ").map(\.id), ["solarized", "nord"])
        XCTAssertEqual(PaletteMenuSearch.filtered(items, query: "zzz").count, 0)
    }

    func testFilterDropsOrphanHeadingsAndSeparators() {
        let items: [PaletteMenuItem] = [
            .heading("h1", "OpenAI"),
            PaletteMenuItem(id: "gpt", title: "GPT-5"),
            .separator("gap"),
            PaletteMenuItem(id: "mini", title: "GPT-5 mini"),
            .heading("h2", "Anthropic"),
            PaletteMenuItem(id: "claude", title: "Claude Sonnet"),
        ]
        let filtered = PaletteMenuSearch.filtered(items, query: "gpt")
        XCTAssertEqual(filtered.map(\.id), ["h1", "gpt", "mini"])
        XCTAssertEqual(filtered.map(\.role), [.heading, .action, .action])

        let claude = PaletteMenuSearch.filtered(items, query: "anthropic")
        XCTAssertTrue(claude.isEmpty, "a heading alone is not a match")
    }

    func testFilteredSelectionStartsAtFirstMatchAndNavigatesMatches() {
        let items = (1...50).map {
            PaletteMenuItem(id: "row-\($0)", title: "Theme \($0)")
        }
        let filtered = PaletteMenuSearch.filtered(items, query: "theme 4")
        XCTAssertEqual(filtered.count, 11, "4 and 40...49")

        var selection = PaletteMenuSelection(items: filtered)
        XCTAssertEqual(selection.highlightedID, "row-4")
        selection.move(1)
        XCTAssertEqual(selection.highlightedID, "row-40")
        selection.move(1)
        XCTAssertEqual(selection.highlightedID, "row-41")
        selection.move(-1)
        XCTAssertEqual(selection.highlightedID, "row-40")
        selection.move(-1)
        XCTAssertEqual(selection.highlightedID, "row-4", "wraps inside the filtered rows")
        selection.move(-1)
        XCTAssertEqual(selection.highlightedID, "row-49", "wraps back to the last match")
    }

    func testFilteringKeepsAHighlightThatSurvivedAndFallsBackOtherwise() {
        let items = [
            PaletteMenuItem(id: "dark", title: "Theme Dark"),
            PaletteMenuItem(id: "light", title: "Theme Light"),
        ]
        let kept = PaletteMenuSelection(items: PaletteMenuSearch.filtered(items, query: "theme"), preferred: "light")
        XCTAssertEqual(kept.highlightedID, "light")
        let dropped = PaletteMenuSelection(items: PaletteMenuSearch.filtered(items, query: "dark"), preferred: "light")
        XCTAssertEqual(dropped.highlightedID, "dark")
    }

    func testContentHeightUsesFixedRowsSo942ThemesCanOpenWithoutMeasuring() {
        let items = (1...942).map { PaletteMenuItem(id: "row-\($0)", title: "Theme \($0)") }
        let expected = 942 * PaletteMenuMetrics.rowHeight
            + PaletteMenuMetrics.verticalPadding
            + PaletteMenuMetrics.searchBarHeight
        XCTAssertEqual(PaletteMenuMetrics.contentHeight(of: items, searchable: true), expected)
    }
}

/// The panel is non-key so Settings keeps its active look, and a local key
/// monitor still drives arrows, typing and Esc.
@MainActor
final class PaletteMenuControllerTests: XCTestCase {
    private var parent: NSWindow!

    override func setUp() async throws {
        _ = NSApplication.shared
        parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        parent.isReleasedWhenClosed = false
        parent.makeKeyAndOrderFront(nil)
        pumpEvents(0.05)
    }

    override func tearDown() async throws {
        PaletteMenuController.shared.hide()
        parent.close()
        parent = nil
    }

    func testPanelNeverBecomesKeyAndParentStaysKey() {
        let items = [
            PaletteMenuItem(id: "one", title: "One"),
            PaletteMenuItem(id: "two", title: "Two"),
        ]
        PaletteMenuController.shared.show(
            items: items,
            anchoredTo: NSRect(x: 100, y: 200, width: 120, height: 20),
            theme: Theme()
        ) { _ in }
        pumpEvents(0.05)

        let panel = PaletteMenuController.shared.window
        XCTAssertNotNil(panel)
        XCTAssertFalse(panel?.canBecomeKey ?? true, "the panel must never take key status")
        XCTAssertFalse(panel?.isKeyWindow ?? true)
        if parent.isKeyWindow {
            XCTAssertTrue(NSApp.keyWindow === parent, "Settings stays the key window")
        }
        XCTAssertTrue(PaletteMenuController.shared.isOpen)
    }

    func testLocalMonitorRoutesTypingAndBackspaceToTheFilter() {
        let items = (1...50).map {
            PaletteMenuItem(
                id: "row-\($0)",
                title: $0.isMultiple(of: 2) ? "Alpha \($0)" : "Beta \($0)"
            )
        }
        PaletteMenuController.shared.show(
            items: items,
            anchoredTo: NSRect(x: 100, y: 200, width: 120, height: 20),
            theme: Theme()
        ) { _ in }
        pumpEvents(0.05)

        postKey(37, characters: "l")
        XCTAssertEqual(PaletteMenuController.shared.scriptRowCount, 25, "only Alpha rows contain l")
        postKey(51, characters: "\u{7F}")
        XCTAssertEqual(PaletteMenuController.shared.scriptRowCount, 50, "backspace restores the list")
    }

    func testMouseClickOnARowSelectsItWhileThePanelIsNotKey() {
        let items = [
            PaletteMenuItem(id: "one", title: "One"),
            PaletteMenuItem(id: "two", title: "Two"),
            PaletteMenuItem(id: "three", title: "Three"),
        ]
        var selected: String?
        PaletteMenuController.shared.show(
            items: items,
            at: NSPoint(x: 300, y: 500),
            theme: Theme()
        ) { selected = $0 }
        pumpEvents(0.1)

        guard let panel = PaletteMenuController.shared.window else {
            return XCTFail("panel was not created")
        }
        let hosting = panel.contentView?.subviews.first {
            String(describing: type(of: $0)).hasPrefix("PaletteMenuHostingView")
        }
        XCTAssertNotNil(hosting)
        XCTAssertEqual(hosting?.acceptsFirstMouse(for: nil), true)

        let frame = panel.frame
        let windowPoint = NSPoint(
            x: frame.width / 2,
            y: frame.height - 5 - PaletteMenuMetrics.rowHeight / 2
        )
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        )!
        // Route the click to the hosting view's production mouseDown path
        // directly: `NSApp.sendEvent`/`NSWindow.sendEvent` drop synthetic clicks
        // for an inactive test process on headless CI.
        hosting?.mouseDown(with: down)
        hosting?.mouseUp(with: up)
        pumpEvents(0.3)
        XCTAssertEqual(selected, "one")
        XCTAssertFalse(PaletteMenuController.shared.isOpen)
    }

    func testClickOutsideDismissesAndIsConsumed() {
        final class ClickCounter: NSView {
            var clicks = 0
            override func mouseDown(with event: NSEvent) { clicks += 1 }
        }
        let counter = ClickCounter(frame: parent.contentView?.bounds ?? .zero)
        parent.contentView = counter
        PaletteMenuController.shared.show(
            items: [PaletteMenuItem(id: "one", title: "One")],
            anchoredTo: NSRect(x: 100, y: 200, width: 120, height: 20),
            theme: Theme()
        ) { _ in }
        pumpEvents(0.05)
        XCTAssertTrue(PaletteMenuController.shared.isOpen)

        let click = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 20, y: 20),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: parent.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        NSApp.postEvent(click, atStart: false)
        pumpEvents(0.2)
        XCTAssertFalse(PaletteMenuController.shared.isOpen)
        XCTAssertEqual(counter.clicks, 0, "the dismissing click must not reach Settings")
    }

    func testLocalMonitorRoutesArrowsReturnAndEscape() {
        let items = [
            PaletteMenuItem(id: "one", title: "One"),
            PaletteMenuItem(id: "two", title: "Two"),
        ]
        var selected: String?
        PaletteMenuController.shared.show(
            items: items,
            anchoredTo: NSRect(x: 100, y: 200, width: 120, height: 20),
            theme: Theme()
        ) { selected = $0 }
        pumpEvents(0.05)
        XCTAssertEqual(PaletteMenuController.shared.scriptHighlightedID, "one")

        postKey(125, characters: "")
        XCTAssertEqual(PaletteMenuController.shared.scriptHighlightedID, "two")
        postKey(126, characters: "")
        XCTAssertEqual(PaletteMenuController.shared.scriptHighlightedID, "one")
        postKey(36, characters: "\r")
        XCTAssertEqual(selected, "one")
        XCTAssertFalse(PaletteMenuController.shared.isOpen)

        PaletteMenuController.shared.show(
            items: items,
            anchoredTo: NSRect(x: 100, y: 200, width: 120, height: 20),
            theme: Theme()
        ) { selected = $0 }
        pumpEvents(0.05)
        postKey(53, characters: "\u{1B}")
        XCTAssertFalse(PaletteMenuController.shared.isOpen)
        XCTAssertEqual(selected, "one", "Esc dismisses without selecting")
    }

    func testNonSearchableMenuConsumesPlainTypingWithoutChangingHighlight() {
        let items = [
            PaletteMenuItem(id: "one", title: "One"),
            PaletteMenuItem(id: "two", title: "Two"),
        ]
        PaletteMenuController.shared.show(
            items: items,
            anchoredTo: NSRect(x: 100, y: 200, width: 120, height: 20),
            theme: Theme()
        ) { _ in }
        pumpEvents(0.05)
        postKey(7, characters: "x")
        XCTAssertTrue(PaletteMenuController.shared.isOpen)
        XCTAssertEqual(PaletteMenuController.shared.scriptHighlightedID, "one")
        XCTAssertEqual(PaletteMenuController.shared.scriptRowCount, 2)
    }

    // MARK: - Helpers

    private func keyEvent(_ keyCode: UInt16, characters: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: parent.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func postKey(_ keyCode: UInt16, characters: String) {
        NSApp.postEvent(keyEvent(keyCode, characters: characters), atStart: false)
        pumpEvents(0.1)
    }

    private func pumpEvents(_ duration: TimeInterval) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            if let event = NSApp.nextEvent(
                matching: .any,
                until: Date(timeIntervalSinceNow: 0.01),
                inMode: .default,
                dequeue: true
            ) {
                NSApp.sendEvent(event)
            }
        }
    }
}
