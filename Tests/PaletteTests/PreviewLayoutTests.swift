import CoreGraphics
import XCTest
import PaletteCore

final class PreviewLayoutTests: XCTestCase {
    func testBelowMaxHeightFollowsPanelHeightAndStaysUsable() {
        let tall = PreviewLayoutMetrics.maxBelowHeight(panelHeight: 900, focused: false)
        XCTAssertEqual(tall, 306, accuracy: 0.001)
        XCTAssertLessThanOrEqual(tall, PreviewLayoutMetrics.maxBelowHeightCap)
        let short = PreviewLayoutMetrics.maxBelowHeight(panelHeight: 540, focused: false)
        XCTAssertEqual(short, 183.6, accuracy: 0.001)
        let tiny = PreviewLayoutMetrics.maxBelowHeight(panelHeight: 300, focused: false)
        XCTAssertEqual(tiny, PreviewLayoutMetrics.minBelowHeight)
    }

    func testBelowHeightHugsContentBetweenMinAndMax() {
        XCTAssertEqual(
            PreviewLayoutMetrics.belowHeight(desired: 40, panelHeight: 900, focused: false),
            PreviewLayoutMetrics.minBelowHeight
        )
        XCTAssertEqual(
            PreviewLayoutMetrics.belowHeight(desired: 170, panelHeight: 900, focused: false),
            170
        )
        XCTAssertEqual(
            PreviewLayoutMetrics.belowHeight(desired: 2_000, panelHeight: 900, focused: false),
            PreviewLayoutMetrics.maxBelowHeight(panelHeight: 900, focused: false)
        )
    }

    func testFocusedBelowHeightGrowsAndIsCapped() {
        let grown = PreviewLayoutMetrics.belowHeight(desired: 120, panelHeight: 900, focused: true)
        XCTAssertEqual(grown, 480, accuracy: 0.001)
        XCTAssertEqual(PreviewLayoutMetrics.belowHeight(desired: 120, panelHeight: 540, focused: true), 220)
        XCTAssertEqual(PreviewLayoutMetrics.belowHeight(desired: 120, panelHeight: 2_000, focused: true), 520)
    }

    func testHeaderChromeCountsSpacingAndSeparator() {
        XCTAssertEqual(PreviewLayoutMetrics.headerChrome(showsTitle: false, showsSubtitle: false), 0)
        XCTAssertEqual(PreviewLayoutMetrics.headerChrome(showsTitle: true, showsSubtitle: false), 33)
        XCTAssertEqual(PreviewLayoutMetrics.headerChrome(showsTitle: false, showsSubtitle: true), 30)
        XCTAssertEqual(PreviewLayoutMetrics.headerChrome(showsTitle: true, showsSubtitle: true), 54)
    }

    func testImageFitHeightUsesWidthAndRejectsInvalidSizes() {
        XCTAssertEqual(
            PreviewLayoutMetrics.imageFitHeight(imageWidth: 418, imageHeight: 363, contentWidth: 600),
            521.052, accuracy: 0.01
        )
        XCTAssertEqual(PreviewLayoutMetrics.imageFitHeight(imageWidth: 800, imageHeight: 200, contentWidth: 600), 150)
        XCTAssertEqual(PreviewLayoutMetrics.imageFitHeight(imageWidth: 0, imageHeight: 200, contentWidth: 600), 0)
        XCTAssertEqual(PreviewLayoutMetrics.imageFitHeight(imageWidth: 200, imageHeight: 200, contentWidth: 0), 0)
    }

    func testFileListHeightGrowsWithRowsAndCaps() {
        XCTAssertEqual(PreviewLayoutMetrics.fileListBodyHeight(count: 0), 88)
        XCTAssertEqual(PreviewLayoutMetrics.fileListBodyHeight(count: 2), 124)
        XCTAssertEqual(
            PreviewLayoutMetrics.fileListBodyHeight(count: 20),
            PreviewLayoutMetrics.fileListMaxHeight
        )
    }
}
