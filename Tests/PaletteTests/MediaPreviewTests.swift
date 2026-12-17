import AppKit
import Foundation
import XCTest
@testable import PaletteApp
@testable import PaletteCore
@testable import PalettePlatform

@MainActor
private final class FakeScheduler {
    private var pending: [(due: TimeInterval, action: @MainActor () -> Void)] = []
    private(set) var now: TimeInterval = 0

    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        pending.append((now + delay, action))
    }

    func advance(by interval: TimeInterval) {
        now += interval
        while true {
            let due = pending.enumerated()
                .filter { $0.element.due <= now }
                .min { $0.element.due < $1.element.due }
            guard let due else { break }
            pending.remove(at: due.offset)
            due.element.action()
        }
    }
}

@MainActor
final class MediaPreviewTests: XCTestCase {
    private let mov = URL(fileURLWithPath: "/tmp/rec.mov")
    private let mp4 = URL(fileURLWithPath: "/tmp/rec.mp4")

    private func model(
        pending: Bool,
        scheduler: FakeScheduler
    ) -> MediaPreviewModel {
        MediaPreviewModel(sourceURL: mov, conversionPending: pending) { delay, action in
            scheduler.schedule(after: delay, action)
        }
    }

    private func themeManager() -> ThemeManager {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-preview-\(UUID().uuidString)", isDirectory: true)
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config"),
            stateDir: root.appendingPathComponent("state"),
            cacheDir: root.appendingPathComponent("cache")
        )
        return ThemeManager(
            paths: paths,
            selection: ThemeSelection(mode: .dark, dark: "default-dark", light: "default-light"),
            store: nil
        )
    }

    func testPreviewStartsOnTheMovThenSwapsToTheMP4WhenConversionSucceeds() {
        let scheduler = FakeScheduler()
        let model = model(pending: true, scheduler: scheduler)
        var swapped: [URL] = []
        model.onURLChanged = { swapped.append($0) }

        XCTAssertEqual(model.url, mov)
        XCTAssertEqual(model.statusMessage, "Converting to MP4…")
        XCTAssertTrue(model.isConversionPending)

        model.conversionSucceeded(url: mp4)

        XCTAssertEqual(model.url, mp4)
        XCTAssertEqual(swapped, [mp4])
        XCTAssertNil(model.statusMessage)
        XCTAssertFalse(model.isConversionPending)

        // A late failure from the same stop cannot undo a completed swap.
        model.conversionFailed("too late")
        XCTAssertEqual(model.url, mp4)
        XCTAssertNil(model.statusMessage)
    }

    func testConversionFailureKeepsPlayingTheMovAndShowsTheError() {
        let scheduler = FakeScheduler()
        let model = model(pending: true, scheduler: scheduler)
        var swapped: [URL] = []
        model.onURLChanged = { swapped.append($0) }

        model.conversionFailed("transcode failed")

        XCTAssertEqual(model.url, mov)
        XCTAssertTrue(swapped.isEmpty)
        XCTAssertEqual(model.statusMessage, "Could not convert to MP4: transcode failed")
        XCTAssertTrue(model.isConversionFailed)
        XCTAssertFalse(model.isConversionPending)
    }

    func testCopyPathShowsInWindowToastThenClosesAfterTheSameDelayAsScreenshot() {
        let scheduler = FakeScheduler()
        let model = model(pending: true, scheduler: scheduler)
        var copied: [URL] = []
        var closed = 0
        model.copyToPasteboard = { copied.append($0) }
        model.closeWindow = { closed += 1 }

        model.copyPath()

        XCTAssertEqual(copied, [mov], "while conversion is pending, the existing mov path is copied")
        XCTAssertEqual(model.toast, "Path copied")
        XCTAssertEqual(closed, 0, "the window stays up long enough to see the toast")

        scheduler.advance(by: 0.69)
        XCTAssertEqual(closed, 0)

        scheduler.advance(by: 0.02)
        XCTAssertEqual(closed, 1, "the preview closes after the toast delay, like the annotator")
        XCTAssertEqual(model.toast, "Path copied", "the toast is still what the user saw before closing")

        scheduler.advance(by: 2.0)
        XCTAssertNil(model.toast, "the toast auto-clears on its own timer")
    }

    func testCopyPathAfterConversionCopiesTheFinalMP4() {
        let scheduler = FakeScheduler()
        let model = model(pending: true, scheduler: scheduler)
        var copied: [URL] = []
        var closed = 0
        model.copyToPasteboard = { copied.append($0) }
        model.closeWindow = { closed += 1 }

        model.conversionSucceeded(url: mp4)
        model.copyPath()

        XCTAssertEqual(copied, [mp4])
        XCTAssertEqual(model.toast, "Path copied")
        scheduler.advance(by: 0.7)
        XCTAssertEqual(closed, 1)
    }

    func testRevealToastDoesNotCloseTheWindow() {
        let scheduler = FakeScheduler()
        let model = model(pending: false, scheduler: scheduler)
        var closed = 0
        model.closeWindow = { closed += 1 }

        model.notify("Revealed in Finder")
        XCTAssertEqual(model.toast, "Revealed in Finder")
        scheduler.advance(by: 1.0)
        XCTAssertEqual(closed, 0)
        scheduler.advance(by: 2.0)
        XCTAssertNil(model.toast)
    }

    func testControllerUpdatesOnlyItsOwnRecordingAndCopyClosesItsWindow() {
        let scheduler = FakeScheduler()
        let theme = themeManager()
        let controller = MediaPreviewWindowController(
            url: mov,
            conversionPending: true,
            themeManager: theme,
            scheduler: { delay, action in scheduler.schedule(after: delay, action) }
        )
        defer { controller.close() }
        var closed = 0
        controller.onClose = { closed += 1 }

        // Conversion for another recording is ignored.
        controller.updateConversion(.converted(source: URL(fileURLWithPath: "/tmp/other.mov"), final: mp4))
        XCTAssertEqual(controller.model.url, mov)
        XCTAssertTrue(controller.model.isConversionPending)

        controller.updateConversion(.converted(source: mov, final: mp4))
        XCTAssertEqual(controller.model.url, mp4)
        XCTAssertNil(controller.model.statusMessage)

        controller.model.copyPath()
        XCTAssertEqual(controller.model.toast, "Path copied")
        XCTAssertEqual(closed, 0)
        scheduler.advance(by: 0.7)
        XCTAssertEqual(closed, 1, "the controller closes its own window after the copy toast")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), mp4.path)
    }
}
