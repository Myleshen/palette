import XCTest
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteApp

/// Pure coordinate math, region parsing and boundary lifecycle for the
/// interactive region selector and the persistent recording outline.
final class RecordingRegionTests: XCTestCase {
    private let mainFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let leftFrame = CGRect(x: -1920, y: 0, width: 1920, height: 1080)

    // MARK: - Coordinate math

    func testLocalRectMapsToGlobalTopLeftOnPrimaryDisplay() {
        let local = CGRect(x: 120, y: 80, width: 640, height: 360)
        let appKit = RegionGeometry.localToAppKit(local, inPanel: mainFrame)
        XCTAssertEqual(appKit, CGRect(x: 120, y: 460, width: 640, height: 360))

        let cg = RegionGeometry.appKitToCG(appKit, mainDisplayHeight: 900)
        XCTAssertEqual(cg, CGRect(x: 120, y: 80, width: 640, height: 360))
        XCTAssertEqual(CaptureRegion(cgRect: cg).formatted, "120,80,640,360")
    }

    func testLocalRectMapsThroughSecondaryDisplayWithNegativeOrigin() {
        // A taller display to the left of the primary starts at x = -1920 and
        // sits above the primary's top edge in AppKit coordinates.
        let local = CGRect(x: 100, y: 50, width: 640, height: 360)
        let cg = RegionGeometry.localToCG(local, inPanel: leftFrame, mainDisplayHeight: 900)
        XCTAssertEqual(cg.origin.x, -1820)
        XCTAssertEqual(cg.origin.y, -130)
        XCTAssertEqual(cg.size, CGSize(width: 640, height: 360))
        XCTAssertEqual(CaptureRegion(cgRect: cg).formatted, "-1820,-130,640,360")

        let back = RegionGeometry.cgToLocal(cg, inPanel: leftFrame, mainDisplayHeight: 900)
        XCTAssertEqual(back, local, "pre-filling a region on a secondary display round-trips")
    }

    // MARK: - Drag normalisation and minimum size

    func testDragUpLeftNormalisesToPositiveRect() {
        let rect = RegionGeometry.normalized(
            from: CGPoint(x: 500, y: 400),
            to: CGPoint(x: 200, y: 100),
            in: CGRect(x: 0, y: 0, width: 1000, height: 800)
        )
        XCTAssertEqual(rect, CGRect(x: 200, y: 100, width: 300, height: 300))
    }

    func testDragClampsToPanelBounds() {
        let rect = RegionGeometry.normalized(
            from: CGPoint(x: -50, y: -40),
            to: CGPoint(x: 1500, y: 1000),
            in: CGRect(x: 0, y: 0, width: 1000, height: 800)
        )
        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 1000, height: 800))
    }

    func testMinimumSizeRejectsTinyDrags() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertNil(RegionGeometry.normalized(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 105, y: 150),
            in: bounds
        ), "narrow drags are rejected")
        XCTAssertNil(RegionGeometry.normalized(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 200, y: 105),
            in: bounds
        ), "flat drags are rejected")
        XCTAssertNil(RegionGeometry.normalized(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 100, y: 100),
            in: bounds
        ), "a click without a drag is rejected")
        XCTAssertNotNil(RegionGeometry.normalized(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 108, y: 108),
            in: bounds
        ), "the minimum accepted size is inclusive")
    }

    // MARK: - Parse / format

    func testRegionParseAndFormatRoundTrip() {
        let region = CaptureRegion.parse(" 120, 80, 640, 360 ")
        XCTAssertEqual(region, CaptureRegion(x: 120, y: 80, width: 640, height: 360))
        XCTAssertEqual(region?.formatted, "120,80,640,360")
        XCTAssertEqual(region?.summary, "640 × 360 at 120, 80")

        let negative = CaptureRegion.parse("-1820,-130,640,360")
        XCTAssertEqual(negative?.formatted, "-1820,-130,640,360")

        for invalid in ["", "1,2,3", "1,2,0,4", "1,2,3,-4", "a,b,c,d", "1,2,3,4,5", "nan,2,3,4"] {
            XCTAssertNil(CaptureRegion.parse(invalid), "'\(invalid)' must not parse")
        }
    }

    func testRecordingArgumentsStillEmitSelectedRegion() {
        let region = CaptureRegion(x: 120, y: 80, width: 640, height: 360)
        let options = RecordingOptions(target: .region, region: region.formatted)
        XCTAssertEqual(
            options.recordingArguments(path: "/tmp/rec.mov"),
            ["-v", "-R", "120,80,640,360", "/tmp/rec.mov"]
        )
    }

    // MARK: - Disabled Record rule

    func testRecordRequiresAValidRegionOnlyForSelection() {
        let missing = RecordingOptions(target: .region, region: "")
        XCTAssertFalse(missing.canRecord)
        XCTAssertEqual(missing.recordDisabledReason, "Choose an area to record")

        let invalid = RecordingOptions(target: .region, region: "10,20,0,30")
        XCTAssertFalse(invalid.canRecord)
        XCTAssertNotNil(invalid.recordDisabledReason)

        let valid = RecordingOptions(target: .region, region: "10,20,300,400")
        XCTAssertTrue(valid.canRecord)
        XCTAssertNil(valid.recordDisabledReason)

        XCTAssertTrue(RecordingOptions(target: .screen).canRecord)
        XCTAssertTrue(RecordingOptions(target: .display, display: 2).canRecord)
    }

    // MARK: - Boundary overlay frames

    func testBoundaryForRegionOnPrimaryDisplay() {
        let windows = RecordingBoundary.windows(
            options: RecordingOptions(target: .region, region: "120,80,640,360"),
            screens: [BoundaryScreen(frame: mainFrame, displayID: 1)],
            mainDisplayHeight: 900,
            selectedDisplayID: nil
        )
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows.first?.frame, CGRect(x: 120, y: 460, width: 640, height: 360))
        XCTAssertEqual(windows.first?.outline, CGRect(x: 0, y: 0, width: 640, height: 360))
    }

    func testBoundaryForRegionSpanningPrimaryAndSecondaryScreens() {
        // CG region x=-300..200 crosses the seam at x=0 between the negative
        // secondary and the primary display.
        let screens = [
            BoundaryScreen(frame: mainFrame, displayID: 1),
            BoundaryScreen(frame: leftFrame, displayID: 2),
        ]
        let windows = RecordingBoundary.windows(
            options: RecordingOptions(target: .region, region: "-300,100,500,300"),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: nil
        )
        XCTAssertEqual(windows.count, 2)

        let primary = windows.first { $0.frame.minX == 0 }
        XCTAssertEqual(primary?.frame, CGRect(x: 0, y: 500, width: 200, height: 300))
        XCTAssertEqual(primary?.outline, CGRect(x: -300, y: 0, width: 500, height: 300))

        let secondary = windows.first { $0.frame.minX == -300 }
        XCTAssertEqual(secondary?.frame, CGRect(x: -300, y: 500, width: 300, height: 300))
        XCTAssertEqual(secondary?.outline, CGRect(x: 0, y: 0, width: 500, height: 300))
    }

    func testBoundaryForRegionSpanningThreeScreens() {
        let rightFrame = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let screens = [
            BoundaryScreen(frame: mainFrame, displayID: 101),
            BoundaryScreen(frame: leftFrame, displayID: 102),
            BoundaryScreen(frame: rightFrame, displayID: 103),
        ]
        // CG region x=-300..2000, y=100..400 crosses left, main and right.
        let windows = RecordingBoundary.windows(
            options: RecordingOptions(target: .region, region: "-300,100,2300,300"),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: nil
        )
        XCTAssertEqual(windows.count, 3)

        let left = windows.first { $0.frame.minX == -300 }
        XCTAssertEqual(left?.frame, CGRect(x: -300, y: 500, width: 300, height: 300))
        XCTAssertEqual(left?.outline, CGRect(x: 0, y: 0, width: 2300, height: 300))

        let main = windows.first { $0.frame.minX == 0 }
        XCTAssertEqual(main?.frame, CGRect(x: 0, y: 500, width: 1440, height: 300))
        XCTAssertEqual(main?.outline, CGRect(x: -300, y: 0, width: 2300, height: 300))

        let right = windows.first { $0.frame.minX == 1440 }
        XCTAssertEqual(right?.frame, CGRect(x: 1440, y: 500, width: 560, height: 300))
        XCTAssertEqual(right?.outline, CGRect(x: -1740, y: 0, width: 2300, height: 300))
    }

    func testBoundaryForDisplayTargetWithThreeScreens() {
        let rightFrame = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let screens = [
            BoundaryScreen(frame: mainFrame, displayID: 201),
            BoundaryScreen(frame: leftFrame, displayID: 202),
            BoundaryScreen(frame: rightFrame, displayID: 203),
        ]
        let display = RecordingBoundary.windows(
            options: RecordingOptions(target: .display, display: 3),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: 203
        )
        XCTAssertEqual(display.count, 1)
        XCTAssertEqual(display.first?.frame, rightFrame)
        XCTAssertEqual(display.first?.outline, CGRect(origin: .zero, size: rightFrame.size))
    }

    func testBoundaryRecomputeDropsWindowsForRemovedScreen() {
        let rightFrame = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let options = RecordingOptions(target: .region, region: "-300,100,2300,300")
        let all = [
            BoundaryScreen(frame: mainFrame, displayID: 101),
            BoundaryScreen(frame: leftFrame, displayID: 102),
            BoundaryScreen(frame: rightFrame, displayID: 103),
        ]
        let before = RecordingBoundary.windows(
            options: options,
            screens: all,
            mainDisplayHeight: 900,
            selectedDisplayID: nil
        )
        XCTAssertEqual(before.count, 3)

        let after = RecordingBoundary.windows(
            options: options,
            screens: all.filter { $0.displayID != 103 },
            mainDisplayHeight: 900,
            selectedDisplayID: nil
        )
        XCTAssertEqual(after.count, 2, "the removed screen drops out of the recomputed pieces")
        XCTAssertFalse(after.contains { $0.frame.minX == rightFrame.minX })
    }

    func testBoundaryForDisplayTargetAndWholeScreen() {
        // IDs deliberately avoid a small real CGMainDisplayID(), which would
        // win the unknown-display fallback on some machines.
        let screens = [
            BoundaryScreen(frame: mainFrame, displayID: 101),
            BoundaryScreen(frame: leftFrame, displayID: 102),
        ]
        let display = RecordingBoundary.windows(
            options: RecordingOptions(target: .display, display: 2),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: 102
        )
        XCTAssertEqual(display.count, 1)
        XCTAssertEqual(display.first?.frame, leftFrame)
        XCTAssertEqual(display.first?.outline, CGRect(origin: .zero, size: leftFrame.size))

        let unknownDisplay = RecordingBoundary.windows(
            options: RecordingOptions(target: .display, display: 9),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: 999
        )
        XCTAssertEqual(unknownDisplay.first?.frame, mainFrame, "unknown display falls back to main")

        let whole = RecordingBoundary.windows(
            options: RecordingOptions(target: .screen),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: 1
        )
        XCTAssertTrue(whole.isEmpty, "whole-screen recording has no sub-area boundary")

        let missingRegion = RecordingBoundary.windows(
            options: RecordingOptions(target: .region, region: ""),
            screens: screens,
            mainDisplayHeight: 900,
            selectedDisplayID: nil
        )
        XCTAssertTrue(missingRegion.isEmpty)
    }

    // MARK: - Overlay lifecycle

    @MainActor
    func testOverlayLifecycleShowsOnStartAndHidesOnStopFailureAndQuit() {
        var events: [RecordingOptions?] = []
        let coordinator = RecordingBoundaryCoordinator { options in
            events.append(options)
        }
        let options = RecordingOptions(target: .region, region: "120,80,640,360")

        coordinator.started(options)
        XCTAssertTrue(coordinator.isShowing)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.last ?? nil, options)

        coordinator.stopped()
        XCTAssertFalse(coordinator.isShowing)
        XCTAssertNil(events.last ?? nil)
        XCTAssertEqual(events.count, 2)

        coordinator.started(options)
        coordinator.failed()
        XCTAssertFalse(coordinator.isShowing)
        XCTAssertNil(events.last ?? nil)

        coordinator.started(options)
        coordinator.quit()
        XCTAssertFalse(coordinator.isShowing)
        XCTAssertNil(events.last ?? nil)

        let count = events.count
        coordinator.stopped()
        XCTAssertEqual(events.count, count, "stopping twice does not re-announce")
    }

    @MainActor
    func testBoundaryCoordinatorRepublishesOnScreenChangeUntilStopped() {
        var events: [RecordingOptions?] = []
        let coordinator = RecordingBoundaryCoordinator { options in
            events.append(options)
        }
        let options = RecordingOptions(target: .region, region: "120,80,640,360")

        coordinator.screenParametersChanged()
        XCTAssertTrue(events.isEmpty, "nothing is republished while no recording owns a boundary")

        coordinator.started(options)
        coordinator.screenParametersChanged()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.last ?? nil, options, "screen change republishes the active options")

        coordinator.stopped()
        XCTAssertEqual(events.count, 3)
        XCTAssertNil(events.last ?? nil)
        coordinator.screenParametersChanged()
        XCTAssertEqual(events.count, 3, "the observation stops with the recording")
    }
}
