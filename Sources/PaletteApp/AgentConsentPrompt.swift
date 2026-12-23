import AppKit
import Foundation
import PaletteCore

/// Presents the agent approval alert. Policy persistence stays in
/// `AgentPolicyStore`; this helper only asks the user and maps the clicked
/// button to an `AgentApprovalDecision`.
@MainActor
enum AgentConsentPrompt {
    static func authorizeAgent(request: AgentConsentRequest) async -> AgentApprovalDecision {
        if ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] != nil {
            return .deny
        }
        guard let app = NSApp else {
            return .deny
        }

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

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            return .deny
        case .alertSecondButtonReturn:
            return .allowOnce
        case .alertThirdButtonReturn:
            return .allowAlways
        default:
            let alwaysDeny = NSApplication.ModalResponse(
                rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1
            )
            return response == alwaysDeny ? .denyAlways : .deny
        }
    }
}
