import Foundation

/// `[linkwarden]` settings. The API token is never stored here; it lives in
/// the encrypted local file managed by `LinkwardenTokenStore`.
public struct LinkwardenConfig: Sendable, Equatable {
    public static let defaultBaseURL = "https://linkwarden.myleshenp.dev"

    /// Raw editable server URL; empty or invalid means the default.
    public var baseURL: String

    public init(baseURL: String = LinkwardenConfig.defaultBaseURL) {
        self.baseURL = baseURL
    }

    /// Trimmed, trailing slashes stripped, empty/invalid falls back to default.
    public var normalizedBaseURL: String {
        Self.normalize(baseURL)
    }

    /// `LINKWARDEN_URL` in the environment wins over the config value.
    public func resolvedBaseURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let env = environment["LINKWARDEN_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return Self.normalize(env)
        }
        return normalizedBaseURL
    }

    /// Linkwarden's access-token page, or nil when the normalized URL is not a
    /// valid http(s) URL with a host.
    public var accessTokensURL: URL? {
        let base = normalizedBaseURL
        guard let components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else { return nil }
        return URL(string: base + "/settings/access-tokens")
    }

    public static func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty, isValidBase(value) else { return defaultBaseURL }
        return value
    }

    private static func isValidBase(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else { return false }
        return true
    }
}
