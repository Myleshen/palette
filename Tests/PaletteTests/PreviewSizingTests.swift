import AppKit
import XCTest
import PaletteCore
@testable import PaletteApp

@MainActor
final class PreviewSizingTests: XCTestCase {
    private let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private func item(
        _ preview: ItemPreview,
        title: String = "Entry",
        subtitle: String? = "just now · 10 chars"
    ) -> PaletteItem {
        PaletteItem(
            id: "test",
            title: title,
            subtitle: subtitle,
            preview: preview,
            providerID: "clip"
        )
    }

    func testShortTextHugsContentAndLongTextReachesCap() {
        let short = item(.text("Hello"), title: "Hello", subtitle: "just now · 5 chars")
        let long = item(
            .text(String(repeating: "Long line of clipboard text that wraps. ", count: 60)),
            title: "Long line",
            subtitle: "just now · 2,000 chars"
        )
        let shortHeight = SearchController.desiredBelowPreviewHeight(
            for: short,
            contentWidth: 600,
            font: font
        )
        let longHeight = SearchController.desiredBelowPreviewHeight(
            for: long,
            contentWidth: 600,
            font: font
        )
        XCTAssertGreaterThan(shortHeight, PreviewLayoutMetrics.minBelowHeight - 40)
        XCTAssertLessThan(shortHeight, 140)
        XCTAssertGreaterThan(longHeight, 300)
        XCTAssertEqual(
            PreviewLayoutMetrics.belowHeight(desired: shortHeight, panelHeight: 900, focused: false),
            PreviewLayoutMetrics.minBelowHeight
        )
        XCTAssertEqual(
            PreviewLayoutMetrics.belowHeight(desired: longHeight, panelHeight: 900, focused: false),
            PreviewLayoutMetrics.maxBelowHeight(panelHeight: 900, focused: false)
        )
    }

    func testImageDesiredHeightIncludesAspectFitHeaderAndCaption() {
        let image = item(
            .image(base64: "", width: 418, height: 363),
            title: "Image 418×363",
            subtitle: "just now · PNG image"
        )
        let height = SearchController.desiredBelowPreviewHeight(
            for: image,
            contentWidth: 600,
            font: font
        )
        // header 54 + padding 24 + fit 521.05 + caption gap 6 + caption 13
        XCTAssertEqual(height, 618.05, accuracy: 0.1)
    }

    func testDocumentAndFileDesiredHeightsUseHeaderAndBody() {
        let document = item(
            .document(url: "/tmp/sample.pdf", kind: "pdf"),
            title: "sample.pdf",
            subtitle: "just now · 12 KB"
        )
        XCTAssertEqual(
            SearchController.desiredBelowPreviewHeight(for: document, contentWidth: 600, font: font),
            278,
            accuracy: 0.1
        )
        let files = item(
            .files(paths: ["/nonexistent/a.txt", "/nonexistent/b.txt"]),
            title: "2 items",
            subtitle: "just now · /nonexistent"
        )
        let expectedFiles = 24 + 54 + PreviewLayoutMetrics.fileListBodyHeight(count: 2)
        XCTAssertEqual(
            SearchController.desiredBelowPreviewHeight(for: files, contentWidth: 600, font: font),
            expectedFiles,
            accuracy: 0.1
        )
        XCTAssertEqual(
            SearchController.desiredBelowPreviewHeight(for: nil, contentWidth: 600, font: font),
            PreviewLayoutMetrics.minBelowHeight
        )
    }
}
