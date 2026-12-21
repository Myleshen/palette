import Foundation
import PaletteCore
import PalettePluginSDK

public enum BitwardenKind: String, Sendable, CaseIterable {
    case passwords
    case usernames
    case totp
    case notes
    case urls

    public init?(trigger: String) {
        guard let match = Self.allCases.first(where: { $0.trigger == trigger.lowercased() }) else {
            return nil
        }
        self = match
    }

    public var trigger: String {
        switch self {
        case .passwords: return "bw"
        case .usernames: return "bwu"
        case .totp: return "bwt"
        case .notes: return "bwn"
        case .urls: return "bwo"
        }
    }

    public var name: String {
        switch self {
        case .passwords: return "Bitwarden Passwords"
        case .usernames: return "Bitwarden Usernames"
        case .totp: return "Bitwarden TOTP"
        case .notes: return "Bitwarden Notes"
        case .urls: return "Bitwarden URLs"
        }
    }

    /// Strip label: the group name already says Bitwarden.
    public var shortName: String {
        switch self {
        case .passwords: return "Passwords"
        case .usernames: return "Usernames"
        case .totp: return "TOTP"
        case .notes: return "Notes"
        case .urls: return "URLs"
        }
    }

    public var icon: String {
        switch self {
        case .passwords: return "key.fill"
        case .usernames: return "person.fill"
        case .totp: return "clock.badge.checkmark"
        case .notes: return "note.text"
        case .urls: return "globe"
        }
    }

    public var actionTitle: String {
        switch self {
        case .passwords: return "Copy Password"
        case .usernames: return "Copy Username"
        case .totp: return "Copy TOTP"
        case .notes: return "Copy Note"
        case .urls: return "Open Website"
        }
    }

    public var command: String {
        switch self {
        case .passwords: return "copy-password"
        case .usernames: return "copy-username"
        case .totp: return "copy-totp"
        case .notes: return "copy-notes"
        case .urls: return "open-url"
        }
    }
}

/// Host services the Bitwarden logic needs. The executable adapts this to the
/// SDK's `PluginContext`; tests use an in-memory double.
public protocol BitwardenHost: Sendable {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String?
    func notify(_ message: String) async
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async throws
    func beginProgress(_ message: String) async
    func openTerminal(command: [String]) async throws -> Bool
}
