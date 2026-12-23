import XCTest
import AppKit
@testable import PalettePlatform

@MainActor
final class PasteboardTests: XCTestCase {
    func testConcealedPasteSchedulesAClear() async throws {
        let secret = "palette-secret-\(UUID().uuidString)"
        let service = PasteboardService()
        service.requestsAccessibility = false
        await service.paste(text: secret, concealed: true, clearAfterMs: 60, into: nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), secret)

        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotEqual(NSPasteboard.general.string(forType: .string), secret)
    }

    func testAnUnrelatedLaterClipboardValueIsNotCleared() async throws {
        let service = PasteboardService()
        service.requestsAccessibility = false
        await service.paste(text: "old-secret", concealed: true, clearAfterMs: 60, into: nil)

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("later-value", forType: .string)

        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "later-value")
    }

    func testAPasteWritesTheClipboardOnce() async {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = true

        let outcome = await service.paste(text: "single-write", into: nil)

        XCTAssertEqual(service.writes, 1)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "single-write")
        XCTAssertEqual(outcome, .noTarget)
    }

    func testACopyOnlyTargetWritesOnceAndPostsNoKeystroke() async {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = true

        let outcome = await service.paste(text: "copy-only", into: NSRunningApplication.current, route: .copyOnly)

        XCTAssertEqual(service.writes, 1)
        XCTAssertEqual(outcome, .copiedOnly)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "copy-only")
    }

    func testMissingAccessibilityIsReportedAfterTheWrite() async {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = false

        let outcome = await service.paste(text: "untrusted", into: nil)

        XCTAssertEqual(service.writes, 1)
        XCTAssertEqual(outcome, .needsAccessibility)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "untrusted")
    }

    /// A target that never becomes frontmost must report failure so the host
    /// keeps the panel up; claiming `.pasted` hid it silently.
    func testATargetThatNeverTakesFocusReportsFailure() async {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = true
        service.frontmostApplicationOverride = { nil }
        service.activationPollMilliseconds = 0

        let outcome = await service.paste(
            text: "no-focus",
            into: NSRunningApplication.current,
            route: .keystroke
        )

        XCTAssertEqual(service.writes, 1)
        XCTAssertEqual(outcome, .activationFailed)
        XCTAssertEqual(
            outcome.fallbackStatus,
            "Could not paste — the target app did not come forward; press ⌘V"
        )
    }

    // MARK: - Plain paste, restore and auto-clear

    func testRestoreDecisionOnlyAfterSuccessfulPasteAndMatchingChangeCount() {
        XCTAssertTrue(ClipboardRestorePolicy.shouldRestore(
            restoreAfterPaste: true, outcome: .pasted,
            writtenChangeCount: 5, currentChangeCount: 5, hasSnapshot: true
        ))
        XCTAssertFalse(ClipboardRestorePolicy.shouldRestore(
            restoreAfterPaste: true, outcome: .pasted,
            writtenChangeCount: 5, currentChangeCount: 6, hasSnapshot: true
        ), "user copied something else")
        XCTAssertFalse(ClipboardRestorePolicy.shouldRestore(
            restoreAfterPaste: false, outcome: .pasted,
            writtenChangeCount: 5, currentChangeCount: 5, hasSnapshot: true
        ))
        XCTAssertFalse(ClipboardRestorePolicy.shouldRestore(
            restoreAfterPaste: true, outcome: .pasted,
            writtenChangeCount: 5, currentChangeCount: 5, hasSnapshot: false
        ))
        for outcome in [PasteOutcome.copiedOnly, .needsAccessibility, .noTarget, .activationFailed] {
            XCTAssertFalse(ClipboardRestorePolicy.shouldRestore(
                restoreAfterPaste: true, outcome: outcome,
                writtenChangeCount: 5, currentChangeCount: 5, hasSnapshot: true
            ), "\(outcome)")
        }
    }

    func testPlainPasteWritesOnlyPlainTextAndDropsRichFormats() async {
        NSPasteboard.general.clearContents()
        let rich = NSPasteboardItem()
        rich.setString("rich value", forType: .string)
        rich.setData(Data("{\\rtf1 rich}".utf8), forType: .rtf)
        rich.setData(Data("<b>rich</b>".utf8), forType: .html)
        NSPasteboard.general.writeObjects([rich])

        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = false
        let outcome = await service.pastePlain(text: "plain value", into: nil)

        XCTAssertEqual(outcome, .needsAccessibility)
        XCTAssertEqual(service.writes, 1)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "plain value")
        let types = Set(NSPasteboard.general.types ?? [])
        XCTAssertTrue(types.contains(.string))
        XCTAssertFalse(types.contains(.rtf))
        XCTAssertFalse(types.contains(.html))
    }

    func testPasteRestoresPreviousClipboardAfterSuccessfulPaste() async throws {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = true
        service.deliverOutcomeOverride = .pasted
        service.restoreDelayMilliseconds = 20
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("previous value", forType: .string)

        let outcome = await service.paste(text: "history value", restoreAfterPaste: true, into: nil)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "history value")
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "previous value")
        XCTAssertEqual(service.writes, 2, "one write for the paste, one for the restore")
    }

    func testPasteDoesNotRestoreWhenUserCopiesAgain() async throws {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = true
        service.deliverOutcomeOverride = .pasted
        service.restoreDelayMilliseconds = 80
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("previous value", forType: .string)

        _ = await service.paste(text: "history value", restoreAfterPaste: true, into: nil)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("user copied", forType: .string)
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "user copied")
    }

    func testFailedPasteKeepsHistoryEntryOnClipboard() async throws {
        let service = PasteboardService()
        service.requestsAccessibility = false
        service.deliverOutcomeOverride = .needsAccessibility
        service.restoreDelayMilliseconds = 20
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("previous value", forType: .string)

        let outcome = await service.paste(text: "history value", restoreAfterPaste: true, into: nil)
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(outcome, .needsAccessibility)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "history value")
        XCTAssertEqual(service.writes, 1)
    }

    func testRestorePreservesTheConcealedMarker() async throws {
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let seeded = NSPasteboardItem()
        seeded.setString("old secret", forType: .string)
        seeded.setData(Data(), forType: concealedType)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([seeded])

        let service = PasteboardService()
        service.requestsAccessibility = false
        service.accessibilityTrustedOverride = true
        service.deliverOutcomeOverride = .pasted
        service.restoreDelayMilliseconds = 20
        _ = await service.paste(text: "history value", restoreAfterPaste: true, into: nil)
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "old secret")
        XCTAssertTrue(NSPasteboard.general.types?.contains(concealedType) == true)
        // Cancel the restored secret's clear timer so it cannot leak into another test.
        service.write(text: "cleanup")
    }

    func testAutoClearClearsAnUnchangedNonSecretWrite() async throws {
        let service = PasteboardService()
        service.autoClearAfterMs = 60
        service.write(text: "auto-clear-value")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "auto-clear-value")

        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotEqual(NSPasteboard.general.string(forType: .string), "auto-clear-value")
    }

    func testAutoClearDoesNotClobberALaterUserCopy() async throws {
        let service = PasteboardService()
        service.autoClearAfterMs = 60
        service.write(text: "auto-clear-value")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("user later", forType: .string)

        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "user later")
    }

    func testAutoClearAppliesToPasteWrites() async throws {
        let service = PasteboardService()
        service.autoClearAfterMs = 60
        service.requestsAccessibility = false
        service.deliverOutcomeOverride = .needsAccessibility

        await service.paste(text: "pasted-auto", into: nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "pasted-auto")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotEqual(NSPasteboard.general.string(forType: .string), "pasted-auto")
    }

    func testConcealedWriteWithExplicitZeroClearIgnoresAutoClear() async throws {
        let service = PasteboardService()
        service.autoClearAfterMs = 50
        service.write(text: "secret-kept", concealed: true, clearAfterMs: 0)

        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "secret-kept")
        service.write(text: "cleanup")
    }
}
