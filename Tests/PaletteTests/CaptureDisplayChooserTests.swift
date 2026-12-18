import XCTest
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteApp

final class CaptureDisplayChooserTests: XCTestCase {
    private let displays = [
        CaptureDisplay(index: 1, name: "Built-in", width: 1728, height: 1117, displayID: 10),
        CaptureDisplay(index: 2, name: "Studio Display", width: 2560, height: 1440, displayID: 20),
        CaptureDisplay(index: 3, name: "Sidecar", width: 1920, height: 1080, displayID: 30),
    ]

    func testPointerDisplayFallsBackToMainThenFirst() {
        XCTAssertEqual(
            CaptureDisplays.pointerDisplayIndex(in: displays, pointerDisplayID: 30, mainDisplayID: 10),
            3,
            "the display under the pointer wins"
        )
        XCTAssertEqual(
            CaptureDisplays.pointerDisplayIndex(in: displays, pointerDisplayID: nil, mainDisplayID: 20),
            2,
            "no pointer match falls back to the main display"
        )
        XCTAssertEqual(
            CaptureDisplays.pointerDisplayIndex(in: displays, pointerDisplayID: 99, mainDisplayID: 99),
            1,
            "unknown ids fall back to the first display"
        )
        XCTAssertEqual(
            CaptureDisplays.pointerDisplayIndex(in: [], pointerDisplayID: 10, mainDisplayID: 10),
            1
        )
    }

    func testChooserDefaultsToPointerDisplayAndWraps() {
        var state = CaptureDisplayChooserState(displays: displays, pointerDisplayIndex: 2)
        XCTAssertEqual(state.highlightedIndex, 1)
        XCTAssertEqual(state.selectedDisplayIndex, 2, "pointer display is preselected")

        state.move(1)
        XCTAssertEqual(state.selectedDisplayIndex, 3)
        state.move(1)
        XCTAssertEqual(state.selectedDisplayIndex, 1, "moving past the end wraps to the first row")
        state.move(-1)
        XCTAssertEqual(state.selectedDisplayIndex, 3, "moving before the start wraps to the last row")

        XCTAssertTrue(state.highlight(displayIndex: 2))
        XCTAssertEqual(state.selectedDisplayIndex, 2)
        XCTAssertFalse(state.highlight(displayIndex: 99))
        XCTAssertEqual(state.selectedDisplayIndex, 2, "an unknown display leaves the highlight alone")

        let fallback = CaptureDisplayChooserState(displays: displays, pointerDisplayIndex: 99)
        XCTAssertEqual(fallback.highlightedIndex, 0)
        let empty = CaptureDisplayChooserState(displays: [], pointerDisplayIndex: 1)
        XCTAssertNil(empty.selectedDisplay)
    }

    func testChooserHeightCapsAndRowsScrollForManyDisplays() {
        let naturalOne = CaptureDisplayChooserView.headerHeight + 1
            + CaptureDisplayChooserView.rowsPadding * 2 + CaptureDisplayChooserView.rowHeight
            + 1 + CaptureDisplayChooserView.footerHeight
        let naturalTwo = CaptureDisplayChooserView.headerHeight + 1
            + CaptureDisplayChooserView.rowsPadding * 2
            + CaptureDisplayChooserView.rowHeight * 2 + CaptureDisplayChooserView.rowSpacing
            + 1 + CaptureDisplayChooserView.footerHeight
        XCTAssertEqual(CaptureDisplayChooserView.height(displayCount: 1), naturalOne)
        XCTAssertEqual(CaptureDisplayChooserView.height(displayCount: 2), naturalTwo)
        XCTAssertEqual(
            CaptureDisplayChooserView.height(displayCount: 0),
            CaptureDisplayChooserView.height(displayCount: 1),
            "an empty list keeps the one-row height"
        )
        XCTAssertEqual(CaptureDisplayChooserView.height(displayCount: 12), CaptureDisplayChooserView.maxHeight)
        XCTAssertLessThanOrEqual(
            CaptureDisplayChooserView.rowViewportHeight(displayCount: 12),
            CaptureDisplayChooserView.maxRowsHeight,
            "many displays scroll inside a bounded viewport"
        )
        XCTAssertEqual(
            CaptureDisplayChooserView.rowViewportHeight(displayCount: 2),
            CaptureDisplayChooserView.rowContentHeight(displayCount: 2),
            "small lists keep their natural row height"
        )
    }

    func testChooserWrapsAndReloadsAcrossManyDisplays() {
        let twelve = (1...12).map { index in
            CaptureDisplay(index: index, name: "Display \(index)", width: 1920, height: 1080, displayID: UInt32(index))
        }
        var state = CaptureDisplayChooserState(displays: twelve, pointerDisplayIndex: 12)
        XCTAssertEqual(state.selectedDisplayIndex, 12)
        state.move(1)
        XCTAssertEqual(state.selectedDisplayIndex, 1, "wraps from display 12 to display 1")
        state.move(-1)
        XCTAssertEqual(state.selectedDisplayIndex, 12, "wraps back to display 12")

        state.highlight(displayIndex: 7)
        state.reload(displays: twelve.filter { $0.index != 12 }, pointerDisplayIndex: 1)
        XCTAssertEqual(state.selectedDisplayIndex, 7, "a still-connected display stays highlighted")
        XCTAssertEqual(state.highlightedIndex, 6, "highlight tracks the new row position")

        state.reload(displays: twelve.filter { $0.index == 1 || $0.index == 2 }, pointerDisplayIndex: 2)
        XCTAssertEqual(state.selectedDisplayIndex, 2, "a removed display falls back to the pointer display")

        var fallback = CaptureDisplayChooserState(displays: twelve, pointerDisplayIndex: 12)
        fallback.reload(displays: twelve.filter { $0.index == 1 || $0.index == 2 }, pointerDisplayIndex: 99)
        XCTAssertEqual(fallback.highlightedIndex, 0, "removed selection and unknown pointer fall back to first")
        XCTAssertEqual(fallback.displays.count, 2)

        let first = CaptureDisplay(index: 1, name: "Display 1", width: 1920, height: 1080, displayID: 1)
        let moved = CaptureDisplay(index: 2, name: "Display 7", width: 1920, height: 1080, displayID: 7)
        var movedState = CaptureDisplayChooserState(displays: twelve, pointerDisplayIndex: 7)
        movedState.reload(displays: [first, moved], pointerDisplayIndex: 1)
        XCTAssertEqual(
            movedState.selectedDisplayIndex,
            2,
            "a still-connected display is tracked by display ID even when its -D index changes"
        )
    }

    @MainActor
    func testChooserModelReloadKeepsSelectionOrFallsBack() {
        let model = CaptureDisplayChooserModel()
        model.present(displays: displays, pointerDisplayIndex: 2)
        XCTAssertTrue(model.highlight(displayIndex: 3))
        XCTAssertTrue(model.reload(displays: [displays[0], displays[2]], pointerDisplayIndex: 1))
        XCTAssertEqual(model.selectedDisplayIndex, 3, "surviving display keeps its selection")
        XCTAssertTrue(model.reload(displays: [displays[0], displays[1]], pointerDisplayIndex: 1))
        XCTAssertEqual(model.selectedDisplayIndex, 1, "removed selection falls back to pointer display")
        XCTAssertFalse(
            model.reload(displays: [displays[0]], pointerDisplayIndex: 1),
            "one remaining display cannot keep the chooser open"
        )
        XCTAssertFalse(model.reload(displays: [], pointerDisplayIndex: 1))
    }

    @MainActor
    func testSingleDisplaySkipsChooserAndCapturesDirectly() async {
        let single = [displays[0]]
        var chooserCalls = 0
        var captured = -1
        let ran = await CaptureDisplayPlan.run(
            displays: single,
            pointerDisplayIndex: 1,
            choose: { _, _ in
                chooserCalls += 1
                return nil
            },
            capture: { display in
                captured = display ?? -1
            }
        )
        XCTAssertTrue(ran)
        XCTAssertEqual(chooserCalls, 0, "one display never opens the chooser")
        XCTAssertEqual(captured, 1)

        let emptyPlan = await CaptureDisplayPlan.resolve(
            displays: [],
            pointerDisplayIndex: 1,
            choose: { _, _ in
                XCTFail("no displays must not open the chooser")
                return nil
            }
        )
        XCTAssertEqual(emptyPlan, .capture(display: nil))
    }

    @MainActor
    func testMultiDisplayChooserReceivesPointerDefaultAndSelection() async {
        var offeredPointer = 0
        let plan = await CaptureDisplayPlan.resolve(
            displays: displays,
            pointerDisplayIndex: 2,
            choose: { list, pointer in
                offeredPointer = pointer
                XCTAssertEqual(list.count, 3)
                return 3
            }
        )
        XCTAssertEqual(offeredPointer, 2)
        XCTAssertEqual(plan, .capture(display: 3))

        var captured = -1
        let ran = await CaptureDisplayPlan.run(
            displays: displays,
            pointerDisplayIndex: 2,
            choose: { _, _ in 3 },
            capture: { display in captured = display ?? -1 }
        )
        XCTAssertTrue(ran)
        XCTAssertEqual(captured, 3, "the chosen display reaches the capture call")
    }

    @MainActor
    func testCancelDoesNotCallCapture() async {
        var captureCalls = 0
        let ran = await CaptureDisplayPlan.run(
            displays: displays,
            pointerDisplayIndex: 2,
            choose: { _, _ in nil },
            capture: { _ in captureCalls += 1 }
        )
        XCTAssertFalse(ran)
        XCTAssertEqual(captureCalls, 0, "Escape must leave the capture service untouched")
    }

    func testScreenshotArgumentsIncludeDisplayForEveryMode() {
        let path = "/tmp/shot.png"
        XCTAssertEqual(
            CaptureService.screenshotArguments(mode: .screen, display: 2, path: path),
            ["-x", "-D", "2", "-t", "png", path]
        )
        XCTAssertEqual(
            CaptureService.screenshotArguments(mode: .region, display: 2, path: path),
            ["-x", "-i", "-D", "2", "-t", "png", path]
        )
        XCTAssertEqual(
            CaptureService.screenshotArguments(mode: .window, display: 2, path: path),
            ["-x", "-i", "-w", "-D", "2", "-t", "png", path]
        )
        XCTAssertEqual(
            CaptureService.screenshotArguments(mode: .screen, path: path),
            ["-x", "-t", "png", path],
            "without a chosen display the old arguments stay unchanged"
        )
        let dressed = CaptureService.screenshotArguments(
            mode: .region,
            display: 0,
            format: "jpg",
            captureCursor: true,
            delay: 3,
            path: path
        )
        XCTAssertEqual(
            dressed,
            ["-x", "-i", "-D", "1", "-C", "-T", "3.0", "-t", "jpg", path],
            "display indexes are one-based and the other flags keep their order"
        )
    }

    func testRecordingOptionsCanDefaultToPointerDisplay() {
        var config = CaptureConfig()
        config.recordingTarget = "display"
        config.recordingDisplay = 3

        let pointed = RecordingOptions(capture: config, defaultDisplay: 2)
        XCTAssertEqual(pointed.display, 2, "the panel starts on the pointer display")
        XCTAssertEqual(
            pointed.recordingArguments(path: "/tmp/rec.mov"),
            ["-v", "-D", "2", "/tmp/rec.mov"]
        )

        let remembered = RecordingOptions(capture: config)
        XCTAssertEqual(remembered.display, 3, "an explicit call without a default keeps the stored value")
    }
}
