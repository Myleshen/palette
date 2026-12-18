import AppKit
import XCTest
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteProviders
@testable import PaletteApp

private actor RecordingGlassBridge: HostBridge {
    private(set) var messages: [String] = []

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async { messages.append(message) }
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

final class RecordingGlassControlsTests: XCTestCase {
    private let displays = [
        CaptureDisplay(index: 1, name: "Built-in", width: 1728, height: 1117, displayID: 10),
        CaptureDisplay(index: 2, name: "Studio Display", width: 2560, height: 1440, displayID: 20),
    ]

    // MARK: - Screenshot chooser scope

    @MainActor
    func testAppDelegateScreenshotCaptureSkipsChooserForRegionAndWindow() async {
        for mode in [CaptureMode.region, CaptureMode.window] {
            var chooserCalls = 0
            var captured: [Int?] = []
            let ran = await AppDelegate.runScreenshotCapture(
                mode: mode,
                displays: displays,
                pointerDisplayIndex: 2,
                choose: { _, _ in
                    chooserCalls += 1
                    return 2
                },
                capture: { display in captured.append(display) }
            )
            XCTAssertTrue(ran)
            XCTAssertEqual(chooserCalls, 0, "\(mode.rawValue) must not ask for a display")
            XCTAssertEqual(captured, [nil], "\(mode.rawValue) runs without -D")
        }

        var screenChooserCalls = 0
        var screenCaptured: [Int?] = []
        let ran = await AppDelegate.runScreenshotCapture(
            mode: .screen,
            displays: displays,
            pointerDisplayIndex: 2,
            choose: { _, pointer in
                screenChooserCalls += 1
                XCTAssertEqual(pointer, 2)
                return 2
            },
            capture: { display in screenCaptured.append(display) }
        )
        XCTAssertTrue(ran)
        XCTAssertEqual(screenChooserCalls, 1, "full-screen still asks when multiple displays are active")
        XCTAssertEqual(screenCaptured, [2])

        var cancelledChooserCalls = 0
        var cancelledCaptured = 0
        let cancelled = await AppDelegate.runScreenshotCapture(
            mode: .screen,
            displays: displays,
            pointerDisplayIndex: 1,
            choose: { _, _ in
                cancelledChooserCalls += 1
                return nil
            },
            capture: { _ in cancelledCaptured += 1 }
        )
        XCTAssertFalse(cancelled)
        XCTAssertEqual(cancelledChooserCalls, 1)
        XCTAssertEqual(cancelledCaptured, 0, "Escape cancels the full-screen capture")
    }

    @MainActor
    func testShotProviderSkipsChooseDisplayForRegionAndWindow() async throws {
        let service = CaptureService()
        let bridge = RecordingGlassBridge()
        var chooserCalls = 0
        var captured: [(CaptureMode, Int?)] = []
        let provider = ShotProvider(
            service: service,
            bridge: bridge,
            lastScreenshot: { nil },
            beforeCapture: {},
            chooseDisplay: {
                chooserCalls += 1
                return .capture(display: 2)
            },
            capture: { mode, display in captured.append((mode, display)) }
        )

        for mode in [CaptureMode.region, CaptureMode.window] {
            let item = PaletteItem(
                id: "shot:\(mode.rawValue)",
                title: "Capture",
                icon: .symbol("camera.viewfinder"),
                group: "Screenshot",
                score: 1,
                actions: [PaletteAction(
                    id: mode.rawValue,
                    title: "Capture",
                    kind: .custom,
                    value: .text(mode.rawValue)
                )],
                providerID: "shot",
                providerName: "Screenshot"
            )
            try await provider.activate(item, action: item.actions[0])
        }
        XCTAssertEqual(chooserCalls, 0, "region and window drags do not ask for a display")
        XCTAssertEqual(captured.map(\.0), [.region, .window])
        XCTAssertEqual(captured.map(\.1), [nil, nil], "no display flag reaches screencapture")

        let screenItem = PaletteItem(
            id: "shot:screen",
            title: "Capture",
            icon: .symbol("camera.viewfinder"),
            group: "Screenshot",
            score: 1,
            actions: [PaletteAction(id: "screen", title: "Capture", kind: .custom, value: .text("screen"))],
            providerID: "shot",
            providerName: "Screenshot"
        )
        try await provider.activate(screenItem, action: screenItem.actions[0])
        XCTAssertEqual(chooserCalls, 1, "full-screen still asks through chooseDisplay")
        XCTAssertEqual(captured.last?.0, .screen)
        XCTAssertEqual(captured.last?.1, 2)

        let messages = await bridge.messages
        XCTAssertTrue(messages.isEmpty)
    }

    @MainActor
    func testShotProviderReportsCancelledScreenCapture() async throws {
        let bridge = RecordingGlassBridge()
        var captureCalls = 0
        let provider = ShotProvider(
            service: CaptureService(),
            bridge: bridge,
            lastScreenshot: { nil },
            beforeCapture: {},
            chooseDisplay: { .cancelled },
            capture: { _, _ in captureCalls += 1 }
        )
        let item = PaletteItem(
            id: "shot:screen",
            title: "Capture",
            icon: .symbol("camera.viewfinder"),
            group: "Screenshot",
            score: 1,
            actions: [PaletteAction(id: "screen", title: "Capture", kind: .custom, value: .text("screen"))],
            providerID: "shot",
            providerName: "Screenshot"
        )
        try await provider.activate(item, action: item.actions[0])
        XCTAssertEqual(captureCalls, 0)
        let messages = await bridge.messages
        XCTAssertEqual(messages, ["Screenshot cancelled"])
    }

    // MARK: - Recording control bar lifecycle

    @MainActor
    func testControlCoordinatorShowsOnStartAndDismissesOnStopFailureAndQuit() {
        var present: [RecordingOptions] = []
        var dismissCount = 0
        let coordinator = RecordingControlCoordinator(
            present: { present.append($0) },
            dismiss: { dismissCount += 1 }
        )
        let options = RecordingOptions(target: .region, region: "120,80,640,360")

        XCTAssertFalse(coordinator.isShowing)
        coordinator.started(options)
        XCTAssertTrue(coordinator.isShowing)
        XCTAssertEqual(present, [options])
        XCTAssertEqual(dismissCount, 0)

        coordinator.stopped()
        XCTAssertFalse(coordinator.isShowing)
        XCTAssertEqual(dismissCount, 1)

        coordinator.stopped()
        XCTAssertEqual(dismissCount, 1, "stopping twice does not dismiss twice")

        coordinator.started(options)
        coordinator.failed()
        XCTAssertFalse(coordinator.isShowing)
        XCTAssertEqual(dismissCount, 2)

        coordinator.started(options)
        coordinator.quit()
        XCTAssertFalse(coordinator.isShowing)
        XCTAssertEqual(dismissCount, 3)
        XCTAssertEqual(present.count, 3)
    }

    @MainActor
    func testControlBarIsClickableBorderlessNonActivatingAndExcludedFromCapture() {
        let previous = ProcessInfo.processInfo.environment["PALETTE_SCRIPT"]
        setenv("PALETTE_SCRIPT", "1", 1)
        defer {
            if let previous { setenv("PALETTE_SCRIPT", previous, 1) } else { unsetenv("PALETTE_SCRIPT") }
        }
        let themeManager = makeThemeManager()
        let bar = RecordingControlBar()
        bar.show(theme: themeManager.theme, elapsed: 0, onStop: {})
        defer { bar.hide() }

        XCTAssertTrue(bar.isVisible)
        let window = bar.panelWindow
        XCTAssertNotNil(window)
        XCTAssertTrue(window?.styleMask.contains(.borderless) == true)
        XCTAssertTrue(window?.styleMask.contains(.nonactivatingPanel) == true)
        XCTAssertEqual(window?.sharingType, NSWindow.SharingType.none, "the control bar must not be recorded")
        XCTAssertEqual(window?.ignoresMouseEvents, false, "the control bar is clickable")
        XCTAssertEqual(window?.backgroundColor, .clear)
        XCTAssertEqual(window?.isOpaque, false)
        XCTAssertNotNil(bar.snapshotView)

        bar.scriptSetElapsed(12)
        XCTAssertNotNil(bar.snapshotView)
        bar.hide()
        XCTAssertFalse(bar.isVisible)
    }

    // MARK: - Recording options bar

    @MainActor
    func testRecordingOptionsBarScriptsAndKeyboardNavigation() {
        let previous = ProcessInfo.processInfo.environment["PALETTE_SCRIPT"]
        setenv("PALETTE_SCRIPT", "1", 1)
        defer {
            if let previous { setenv("PALETTE_SCRIPT", previous, 1) } else { unsetenv("PALETTE_SCRIPT") }
        }
        let themeManager = makeThemeManager()
        var recorded: RecordingOptions?
        var cancelled = 0
        let controller = RecordingOptionsPanelController(
            options: RecordingOptions(target: .screen, display: 1),
            displays: displays,
            microphones: [(id: "mic-1", name: "Built-in Microphone")],
            format: "mov",
            themeManager: themeManager,
            onRecord: { recorded = $0 },
            onCancel: { cancelled += 1 }
        )
        controller.show()
        defer { controller.discard() }

        let window = try? XCTUnwrap(controller.window)
        XCTAssertTrue(window?.styleMask.contains(.borderless) == true)
        XCTAssertTrue(window?.styleMask.contains(.nonactivatingPanel) == true)
        XCTAssertEqual(window?.backgroundColor, .clear)
        XCTAssertEqual(window?.isOpaque, false)
        XCTAssertNotNil(controller.snapshotView)

        // Anchored bottom-center inside the pointer screen's visible frame.
        if let window, let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            XCTAssertEqual(window.frame.minY, visible.minY + 24, accuracy: 1)
            let expectedMidX = min(
                max(visible.minX + 8 + window.frame.width / 2, visible.midX),
                max(visible.minX + 8 + window.frame.width / 2, visible.maxX - window.frame.width / 2 - 8)
            )
            XCTAssertEqual(window.frame.midX, expectedMidX, accuracy: 1)
        }

        controller.scriptSetTarget(.display)
        controller.scriptSetDisplay(2)
        XCTAssertEqual(controller.scriptOptions.target, .display)
        XCTAssertEqual(controller.scriptOptions.display, 2)

        controller.scriptSetTarget(.region)
        controller.scriptSetRegion("")
        XCTAssertFalse(controller.scriptOptions.canRecord)
        XCTAssertEqual(controller.scriptOptions.recordDisabledReason, "Choose an area to record")
        XCTAssertTrue(controller.scriptKey(keyEvent(36)), "Return is consumed")
        XCTAssertNil(recorded, "Record does nothing until a valid area exists")

        controller.scriptSetRegion("120,80,640,360")
        XCTAssertTrue(controller.scriptOptions.canRecord)
        XCTAssertEqual(controller.scriptOptions.parsedRegion?.summary, "640 × 360 at 120, 80")

        // Arrows cycle the three targets: selection -> screen.
        XCTAssertTrue(controller.scriptKey(keyEvent(124)))
        XCTAssertEqual(controller.scriptOptions.target, .screen)
        XCTAssertTrue(controller.scriptKey(keyEvent(123)))
        XCTAssertEqual(controller.scriptOptions.target, .region)

        XCTAssertTrue(controller.scriptKey(keyEvent(36)))
        XCTAssertEqual(recorded?.target, .region)
        XCTAssertEqual(recorded?.region, "120,80,640,360")
        XCTAssertEqual(cancelled, 0)

        let cancelController = RecordingOptionsPanelController(
            options: RecordingOptions(target: .screen),
            displays: displays,
            microphones: [],
            format: "mov",
            themeManager: themeManager,
            onRecord: { _ in XCTFail("Esc must not record") },
            onCancel: { cancelled += 1 }
        )
        cancelController.show()
        XCTAssertTrue(cancelController.scriptKey(keyEvent(53)))
        XCTAssertEqual(cancelled, 1, "Esc cancels the bar")
        cancelController.discard()
    }

    // MARK: - Menu bar recording indicator

    func testStatusItemRecordingTitleFormatAndState() {
        XCTAssertEqual(StatusItemDisplay.recordingTitle(elapsed: 0), " 0:00")
        XCTAssertEqual(StatusItemDisplay.recordingTitle(elapsed: 12), " 0:12")
        XCTAssertEqual(StatusItemDisplay.recordingTitle(elapsed: 65), " 1:05")
        XCTAssertEqual(StatusItemDisplay.recordingTitle(elapsed: 3661), " 1:01:01")

        let idle = StatusItemDisplay.state(
            isRecording: false,
            elapsed: 42,
            baseToolTip: "Palette — ⌘Space"
        )
        XCTAssertFalse(idle.isRecording)
        XCTAssertEqual(idle.title, "")
        XCTAssertEqual(idle.toolTip, "Palette — ⌘Space")

        let recording = StatusItemDisplay.state(
            isRecording: true,
            elapsed: 12,
            baseToolTip: "Palette — ⌘Space"
        )
        XCTAssertTrue(recording.isRecording)
        XCTAssertEqual(recording.title, " 0:12")
        XCTAssertEqual(recording.toolTip, "Recording · 0:12 — click to stop")
    }

    func testStatusItemClickStopsOnlyOnLeftClickWhileRecording() {
        XCTAssertEqual(StatusItemDisplay.click(isRecording: true, isRightClick: false), .stopRecording)
        XCTAssertEqual(StatusItemDisplay.click(isRecording: true, isRightClick: true), .togglePanel)
        XCTAssertEqual(StatusItemDisplay.click(isRecording: false, isRightClick: false), .togglePanel)
        XCTAssertEqual(StatusItemDisplay.click(isRecording: false, isRightClick: true), .togglePanel)
    }

    // MARK: - Helpers

    @MainActor
    private func makeThemeManager() -> ThemeManager {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-glass-\(UUID().uuidString)", isDirectory: true)
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        return ThemeManager(paths: paths, selection: ThemeSelection(), store: nil)
    }

    private func keyEvent(_ keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}
