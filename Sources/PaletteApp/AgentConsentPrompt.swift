import AppKit
import Foundation
import PaletteCore

/// Presents the agent approval alert. Policy persistence stays in
/// `AgentPolicyStore`; this helper only asks the user and maps the clicked
/// button to an `AgentApprovalDecision`.
@MainActor
enum AgentConsentPrompt {
    private static let scriptLock = NSLock()
    private static var scriptedRaw: String?
    private static var scriptedDecisions: [AgentApprovalDecision] = []
    private static var scriptedIndex = 0

    /// Pure mapping for the four alert buttons, in display order:
    /// Deny, Allow Once, Always Allow, Always Deny.
    static func decision(forButtonIndex index: Int) -> AgentApprovalDecision {
        switch index {
        case 0: return .deny
        case 1: return .allowOnce
        case 2: return .allowAlways
        case 3: return .denyAlways
        default: return .deny
        }
    }

    static func decision(forButtonIndex index: Int, cancelled: Bool) -> AgentApprovalDecision {
        cancelled ? .deny : decision(forButtonIndex: index)
    }

    static func parseConsentScript(_ raw: String) -> [AgentApprovalDecision] {
        let tokens = raw.split(whereSeparator: { $0 == "," || $0 == "|" || $0.isWhitespace })
        guard !tokens.isEmpty else { return [] }
        var decisions: [AgentApprovalDecision] = []
        for token in tokens {
            switch token.lowercased() {
            case "allowonce", "allow-once", "allow_once":
                decisions.append(.allowOnce)
            case "allowalways", "allow-always", "allow_always":
                decisions.append(.allowAlways)
            case "deny":
                decisions.append(.deny)
            case "denyalways", "deny-always", "deny_always":
                decisions.append(.denyAlways)
            default:
                return []
            }
        }
        return decisions
    }

    /// Test-only hook: resets the comma-separated scripted decision cursor.
    static func resetScriptedConsentForTesting() {
        scriptLock.lock()
        scriptedRaw = nil
        scriptedDecisions = []
        scriptedIndex = 0
        scriptLock.unlock()
    }

    private static func scriptedDecision() -> AgentApprovalDecision? {
        scriptedDecision(environment: ProcessInfo.processInfo.environment)
    }

    static func scriptedDecision(environment: [String: String]) -> AgentApprovalDecision? {
        guard environment["PALETTE_SCRIPT"] != nil else { return nil }
        guard let raw = environment["PALETTE_AGENT_CONSENT"] else { return .deny }
        scriptLock.lock()
        if scriptedRaw != raw {
            scriptedRaw = raw
            scriptedDecisions = parseConsentScript(raw)
            scriptedIndex = 0
        }
        guard !scriptedDecisions.isEmpty else {
            scriptLock.unlock()
            return .deny
        }
        let index = min(scriptedIndex, scriptedDecisions.count - 1)
        scriptedIndex += 1
        let decision = scriptedDecisions[index]
        scriptLock.unlock()
        return decision
    }

    static func authorizeAgent(request: AgentConsentRequest) async -> AgentApprovalDecision {
        if Task.isCancelled { return .deny }
        if let scripted = scriptedDecision() {
            return Task.isCancelled ? .deny : scripted
        }
        guard let app = NSApp else {
            return .deny
        }

        let promptState = ConsentPromptCancellation()
        let outcome: AgentApprovalDecision = await withTaskCancellationHandler(operation: { () -> AgentApprovalDecision in
            if Task.isCancelled || promptState.isCancelled { return AgentApprovalDecision.deny }
            app.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Agent wants to \(request.capability.summary)"
            alert.informativeText = """
            Self-reported client: \(request.clientName) \(request.clientVersion)
            Method: \(request.method)
            \(request.summary)

            Only allow if you started this client and trust these changes.
            """
            alert.addButton(withTitle: "Deny")
            alert.addButton(withTitle: "Allow Once")
            alert.addButton(withTitle: "Always Allow")
            alert.addButton(withTitle: "Always Deny")
            alert.buttons.first?.hasDestructiveAction = true

            // Cancellation can arrive from a background socket thread; the timer
            // runs in the modal run loop and dismisses the alert promptly.
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                if promptState.isCancelled {
                    NSApp?.stopModal(withCode: .abort)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            defer { timer.invalidate() }

            let response = alert.runModal()
            let index = Int(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
            return AgentConsentPrompt.decision(forButtonIndex: index, cancelled: promptState.isCancelled)
        }, onCancel: {
            promptState.cancel()
        })
        return promptState.isCancelled ? .deny : outcome
    }
}

private final class ConsentPromptCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
