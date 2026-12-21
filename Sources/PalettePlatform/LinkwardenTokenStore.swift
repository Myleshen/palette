import Foundation

/// The Linkwarden API token is kept in its own sealed values file, beside Ask
/// keys, with a key in the support directory. Settings only learns whether a
/// token exists; the saved value is never shown or written to config.toml.
public enum LinkwardenTokenStore {
    private static let account = "api-token"
    private static let store = EncryptedSecretStore(
        queueLabel: "dev.myleshen.palette.linkwarden-token",
        valuesFileName: "linkwarden-token.bin",
        keyFileName: "linkwarden-key.bin",
        source: "linkwarden",
        displayName: "Linkwarden token"
    )

    public static func hasStoredToken() -> Bool {
        store.hasStoredValue(for: account)
    }

    @discardableResult
    public static func save(_ token: String) -> Bool {
        store.save(token, for: account)
    }

    public static func delete() {
        store.delete(account: account)
    }

    /// `LINKWARDEN_TOKEN` first (for shell launches), then the stored token.
    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let env = environment["LINKWARDEN_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return store.value(for: account)
    }

    static func resetCorruptStateForTesting() {
        store.resetCorruptStateForTesting()
    }
}
