import Foundation
import PaletteCore

/// Ask API keys live in a user-only file, not the login Keychain. Ad-hoc
/// development builds change signature constantly, which made Keychain ACL
/// prompts appear on every rebuild. Values are sealed by `EncryptedSecretStore`
/// with a key kept outside the config directory. Nothing in this type returns
/// a saved key to the Settings UI, and no key enters config.toml or logs.
public enum AskKeychain {
    private static let store = EncryptedSecretStore(
        queueLabel: "dev.myleshen.palette.ask-keys",
        valuesFileName: "ask-keys.bin",
        keyFileName: "ask-key.bin",
        legacyKeyFileName: "ask-key.bin",
        source: "ask",
        displayName: "Ask keys"
    )

    private static func account(for endpoint: AskEndpoint) -> String {
        "api-key-\(endpoint.rawValue)"
    }

    /// Clears the refusal latch between isolated keychain tests.
    static func resetCorruptStateForTesting() {
        store.resetCorruptStateForTesting()
    }

    public static func hasStoredKey(for endpoint: AskEndpoint) -> Bool {
        store.hasStoredValue(for: account(for: endpoint))
    }

    public static func save(_ key: String, for endpoint: AskEndpoint) -> Bool {
        store.save(key, for: account(for: endpoint))
    }

    public static func delete(endpoint: AskEndpoint) {
        store.delete(account: account(for: endpoint))
    }

    /// Environment first (for tests and shell launches), then the saved file.
    public static func resolve(
        endpoint: AskEndpoint,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        for name in endpoint.keyEnvironment {
            if let value = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return store.value(for: account(for: endpoint))
    }
}
