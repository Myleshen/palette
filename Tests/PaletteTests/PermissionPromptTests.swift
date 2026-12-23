import AppKit
import XCTest
import PalettePlatform

@MainActor
final class PermissionPromptTests: XCTestCase {
    func testPolicyRestoresAfterDelayOrAfterResignAndReactivate() {
        let delay = PermissionPromptPolicy.restoreDelay
        XCTAssertFalse(PermissionPromptPolicy.shouldRestore(
            elapsed: 1, restoreDelay: delay, didResignActive: false, didBecomeActive: false
        ))
        XCTAssertFalse(PermissionPromptPolicy.shouldRestore(
            elapsed: 1, restoreDelay: delay, didResignActive: true, didBecomeActive: false
        ))
        XCTAssertTrue(PermissionPromptPolicy.shouldRestore(
            elapsed: 1, restoreDelay: delay, didResignActive: true, didBecomeActive: true
        ))
        XCTAssertTrue(PermissionPromptPolicy.shouldRestore(
            elapsed: delay, restoreDelay: delay, didResignActive: false, didBecomeActive: false
        ))
        XCTAssertFalse(PermissionPromptPolicy.shouldRestore(
            elapsed: 1, restoreDelay: 5, didResignActive: false, didBecomeActive: true
        ))
        XCTAssertEqual(PermissionPromptPolicy.loweredLevel, .normal)
    }

    func testGuardLowersFloatingWindowsAndRestoresTheirLevel() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        let guardrail = SystemPermissionPromptGuard()
        guardrail.restoreDelay = 60

        guardrail.begin()
        XCTAssertTrue(guardrail.isActive)
        XCTAssertEqual(window.level, .normal)

        // Beginning again must not capture `.normal` as the level to restore.
        guardrail.begin()
        XCTAssertEqual(window.level, .normal)

        guardrail.end()
        XCTAssertFalse(guardrail.isActive)
        XCTAssertEqual(window.level, .floating)
    }

    func testGuardLeavesNormalWindowsAloneAndRestoresOnTimer() async {
        let normal = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        normal.level = .normal
        let floating = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        floating.level = .floating
        let guardrail = SystemPermissionPromptGuard()
        guardrail.restoreDelay = 0.05

        guardrail.begin()
        XCTAssertEqual(normal.level, .normal)
        XCTAssertEqual(floating.level, .normal)

        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertFalse(guardrail.isActive)
        XCTAssertEqual(normal.level, .normal)
        XCTAssertEqual(floating.level, .floating)
    }

    func testGuardEndIsIdempotent() {
        let guardrail = SystemPermissionPromptGuard()
        guardrail.end()
        guardrail.begin()
        guardrail.end()
        guardrail.end()
        XCTAssertFalse(guardrail.isActive)
    }

    func testWindowPreparedWhilePromptIsActiveIsLoweredAndRestored() {
        let guardrail = SystemPermissionPromptGuard()
        guardrail.restoreDelay = 60
        guardrail.begin()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        guardrail.prepare(window, preferredLevel: .floating)
        XCTAssertEqual(window.level, .normal)

        guardrail.end()
        XCTAssertEqual(window.level, .floating)
    }
}
