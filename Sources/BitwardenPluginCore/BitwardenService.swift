import Foundation
import PaletteCore
import PalettePluginSDK

/// Bitwarden provider behavior: rows, actions, caching and the passwords
/// capability ops, independent of the SDK transport and the host UI.
public actor BitwardenService {
    private let vault: BitwardenVault
    private let environment: [String: String]
    private let resolveTool: @Sendable () -> String?
    private let openURL: @Sendable (String) async -> Bool

    public static let handledCustomActions: Set<String> = [
        "install", "login", "unlock", "retry", "primary", "open-url",
    ]

    public init(
        vault: BitwardenVault = BitwardenVault(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resolveTool: @escaping @Sendable () -> String? = { ToolLocator.shared.path(for: "bw") },
        openURL: @escaping @Sendable (String) async -> Bool = { url in
            guard let url = URL(string: url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return false
            }
            do {
                try ProcessRunner.launch(["/usr/bin/open", url.absoluteString])
                return true
            } catch {
                Log.shared.warn("Bitwarden could not open \(url): \(error.localizedDescription)", source: "bitwarden")
                return false
            }
        }
    ) {
        self.vault = vault
        self.environment = environment
        self.resolveTool = resolveTool
        self.openURL = openURL
    }

    public func currentVault() -> BitwardenVault { vault }

    /// Warm the status cache once at process start; the first search shares
    /// the in-flight `bw status` process.
    public func prewarm() async {
        guard let bw = resolveTool(), await vault.currentSession() == nil else { return }
        _ = await vault.status(bw: bw)
    }

    public func refreshCache() async {
        await vault.refresh()
    }

    // MARK: - Search

    public func search(
        _ request: SearchRequest,
        kind: BitwardenKind,
        host: any BitwardenHost
    ) async -> [PluginRow] {
        guard let bw = resolveTool() else {
            return [installRow(kind: kind, trigger: request.trigger)]
        }

        let session = await vault.currentSession()
        if session == nil {
            let status = await vault.status(bw: bw)
            let email = await vault.accountEmail()
            switch status {
            case "unauthenticated":
                return [loginRow(kind: kind, email: email)]
            case "locked":
                return [unlockRow(kind: kind, message: "The vault is locked", email: email)]
            default:
                break
            }
            return [unlockRow(kind: kind, message: "Unlock to search your vault", email: email)]
        }

        guard let session else { return [] }

        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A cold vault read can take seconds; a cached one returns at once, so
        // the footer only reports work that is actually happening.
        let cold = await vault.hasCachedList() == false
        if cold { await host.beginProgress("Reading vault…") }
        let list = await vault.list(bw: bw, session: session)
        if cold {
            await host.notify(list.data == nil ? "Vault read failed" : "Vault loaded")
        }
        if let data = list.data {
            guard let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                Log.shared.warn("Bitwarden returned an unreadable item list", source: "bitwarden")
                return [errorRow(kind: kind, message: "Could not read the vault response.")]
            }
            let matched: [[String: Any]]
            if query.isEmpty {
                matched = raw
            } else {
                matched = raw.compactMap { entry in
                    BitwardenRows.matchScore(entry, query: query).map { (entry, $0) }
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
            }
            let items: [PluginRow] = matched.compactMap { entry in
                BitwardenRows.makeRow(entry, kind: kind)
            }
            return Array(items.prefix(max(1, request.limit)))
        }

        let stderr = list.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        Log.shared.warn(
            "Bitwarden list failed (status \(list.status), timedOut=\(list.timedOut)): \(stderr.prefix(300))",
            source: "bitwarden"
        )
        if list.timedOut {
            // A slow vault is not a locked vault. Keep the session so the
            // next query can retry without asking for the password again.
            return [errorRow(kind: kind, message: "Bitwarden did not answer in time. Press \u{23CE} to retry.")]
        }
        if Self.looksLikeSessionFailure(stderr) {
            await vault.sessionExpired()
            return [unlockRow(kind: kind, message: "Session expired — unlock again", email: await vault.accountEmail())]
        }
        // Network or server errors must not throw the session away.
        let detail = stderr.isEmpty ? "bw list items failed" : String(stderr.prefix(200))
        return [errorRow(kind: kind, message: detail)]
    }

    // MARK: - Actions

    public func invoke(
        itemID: String,
        actionID: String,
        actionValue: String?,
        host: any BitwardenHost
    ) async throws -> PluginInvokeResult {
        guard Self.handledCustomActions.contains(actionID) else { return PluginInvokeResult() }
        if let command = actionValue, ["install", "login", "unlock", "retry"].contains(command) {
            try await runRowCommand(command, host: host)
            return PluginInvokeResult()
        }
        guard let bw = resolveTool(),
              let session = await vault.currentSession() else {
            await host.notify("Unlock Bitwarden first")
            return PluginInvokeResult()
        }
        guard let command = actionValue else { return PluginInvokeResult() }

        // TOTP is time-based, so it always comes from the CLI.
        if command == "copy-totp" {
            let totp = try await ProcessRunner.run(
                [bw, "get", "totp", itemID],
                environment: ["BW_SESSION": session],
                timeout: 15
            )
            guard totp.status == 0 else {
                await host.notify("Could not read the TOTP code")
                return PluginInvokeResult()
            }
            let value = totp.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                await host.notify("That item has no TOTP code")
                return PluginInvokeResult()
            }
            try await copy(value, host: host)
            return PluginInvokeResult()
        }

        // Everything else is already in the cached `bw list items` payload.
        guard let entry = try await entry(for: itemID, bw: bw, session: session, host: host) else {
            return PluginInvokeResult()
        }

        if command == "open-url" {
            if let url = BitwardenRows.firstURL(from: entry) {
                _ = await openURL(url)
            }
            return PluginInvokeResult()
        }

        let value: String?
        if command == "copy-notes" {
            value = entry["notes"] as? String
        } else if let login = entry["login"] as? [String: Any] {
            value = login[command == "copy-username" ? "username" : "password"] as? String
        } else {
            value = nil
        }

        guard let value, !value.isEmpty else {
            await host.notify("That item has no \(Self.kind(forCommand: command)?.rawValue.dropLast() ?? "value")")
            return PluginInvokeResult()
        }
        try await copy(value, host: host)
        return PluginInvokeResult()
    }

    private func copy(_ value: String, host: any BitwardenHost) async throws {
        // Every vault value is concealed: Palette's monitor ignores concealed
        // pasteboard writes, so nothing copied from the vault enters history.
        try await host.copyToClipboard(value, concealed: true, clearAfterMs: 30_000)
        await host.notify("Copied securely; clipboard clears in 30 seconds")
    }

    private func entry(
        for itemID: String,
        bw: String,
        session: String,
        host: any BitwardenHost
    ) async throws -> [String: Any]? {
        if let cached = await vault.entryData(id: itemID),
           let object = try? JSONSerialization.jsonObject(with: cached) as? [String: Any] {
            return object
        }
        let result = try await ProcessRunner.run(
            [bw, "get", "item", itemID],
            environment: ["BW_SESSION": session],
            timeout: 15
        )
        guard result.status == 0,
              let object = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            let stderr = result.stderrString
            Log.shared.warn("Bitwarden get item failed: \(stderr.prefix(300))", source: "bitwarden")
            if Self.looksLikeSessionFailure(stderr) {
                await vault.sessionExpired()
                await host.notify("Session expired — unlock Bitwarden again")
            } else {
                await host.notify("Could not read the item: \(stderr.prefix(120))")
            }
            return nil
        }
        await vault.cacheEntry(id: itemID, data: result.stdout)
        return object
    }

    private func runRowCommand(_ command: String, host: any BitwardenHost) async throws {
        guard let bw = resolveTool() else { return }
        switch command {
        case "install":
            _ = try await host.openTerminal(command: ["brew", "install", "bitwarden-cli"])
        case "login":
            await vault.login(bw: bw, host: host, environment: environment)
        case "unlock":
            await vault.unlock(bw: bw, host: host, environment: environment)
        case "retry":
            await vault.refresh()
        default:
            break
        }
    }

    // MARK: - Rows

    private func installRow(kind: BitwardenKind, trigger: String?) -> PluginRow {
        let word = trigger ?? kind.trigger
        let requirement = ProviderRequirements.requirements(forProviderID: kind.trigger).first
        let trouble = requirement.map {
            PluginTrouble(
                title: "Install \($0.tool)",
                detail: $0.install,
                settingsAnchor: "providers-missing-tools"
            )
        }
        return PluginRow(
            id: "install",
            title: "Install Bitwarden CLI",
            subtitle: "Run brew install bitwarden-cli, then /\(word) again",
            icon: .symbol("exclamationmark.triangle"),
            score: 10_000,
            trouble: trouble,
            actions: [PluginAction(id: "install", title: "Open Terminal", kind: "custom", value: .string("install"))]
        )
    }

    private func loginRow(kind: BitwardenKind, email: String?) -> PluginRow {
        PluginRow(
            id: "login",
            title: "Log in to Bitwarden",
            subtitle: "\(email ?? "No account") · sign in without leaving Palette",
            icon: .symbol("person.badge.key"),
            score: 10_000,
            actions: [PluginAction(id: "login", title: "Log In", kind: "custom", value: .string("login"))]
        )
    }

    private func unlockRow(kind: BitwardenKind, message: String, email: String?) -> PluginRow {
        PluginRow(
            id: "unlock",
            title: email.map { "Unlock Bitwarden — \($0)" } ?? "Unlock Bitwarden",
            subtitle: "\(message) · master password is never stored",
            icon: .symbol("lock.open"),
            score: 10_000,
            actions: [PluginAction(id: "unlock", title: "Unlock Vault", kind: "custom", value: .string("unlock"))]
        )
    }

    private func errorRow(kind: BitwardenKind, message: String) -> PluginRow {
        PluginRow(
            id: "error",
            title: "Bitwarden error",
            subtitle: message,
            icon: .symbol("exclamationmark.triangle"),
            score: 10_000,
            actions: [PluginAction(id: "retry", title: "Retry", kind: "custom", value: .string("retry"))]
        )
    }

    /// Only clear the cached session when the CLI actually says it is stale.
    public static func looksLikeSessionFailure(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        // Avoid matching the word "session" on its own: a timeout or network
        // error often includes it, and dropping the session for those makes
        // the master password prompt appear at random.
        return text.contains("invalid session")
            || text.contains("session key")
            || text.contains("session expired")
            || text.contains("session is expired")
            || text.contains("not logged in")
            || text.contains("unauthorized")
            || text.contains("401")
            || text.contains("vault is locked")
            || text.contains("locked")
    }

    public static func kind(forCommand command: String) -> BitwardenKind? {
        BitwardenKind.allCases.first(where: { $0.command == command })
    }

    // MARK: - Capability ops (passwords.*)

    public func capabilityStatus() async -> JSONValue {
        var object: [String: JSONValue] = [:]
        if resolveTool() == nil {
            object["state"] = .string("missing")
            return .object(object)
        }
        if await vault.currentSession() != nil {
            object["state"] = .string("ok")
            if let email = await vault.accountEmail() { object["account"] = .string(email) }
            return .object(object)
        }
        guard let bw = resolveTool() else {
            object["state"] = .string("missing")
            return .object(object)
        }
        let status = await vault.status(bw: bw)
        let state: String
        switch status {
        case "unauthenticated": state = "signedOut"
        case "locked": state = "locked"
        default: state = "locked"
        }
        object["state"] = .string(state)
        if let email = await vault.accountEmail() { object["account"] = .string(email) }
        return .object(object)
    }

    public func capabilityUnlock(host: any BitwardenHost) async -> JSONValue {
        guard let bw = resolveTool() else {
            return .object(["state": .string("missing")])
        }
        if await vault.currentSession() == nil {
            await vault.unlock(bw: bw, host: host, environment: environment)
        }
        let state = await vault.currentSession() != nil ? "ok" : "locked"
        return .object(["state": .string(state)])
    }

    public func capabilityList(params: JSONValue?) async throws -> JSONValue {
        guard let bw = resolveTool() else {
            throw JSONRPCError(code: .internalError, message: "Bitwarden CLI is not installed")
        }
        guard let session = await vault.currentSession() else {
            throw JSONRPCError(code: .locked, message: "Vault is locked")
        }
        let object = params?.objectValue ?? [:]
        let query = (object["query"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, object["limit"]?.intValue ?? 100)
        let requestedKinds: Set<String>? = object["kinds"]?.arrayValue.map { Set($0.compactMap(\.stringValue)) }
        let list = await vault.list(bw: bw, session: session)
        guard let data = list.data,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw JSONRPCError(code: .internalError, message: "Could not read the vault response")
        }
        let matched: [(entry: [String: Any], score: Double)]
        if query.isEmpty {
            matched = raw.map { ($0, 0) }
        } else {
            matched = raw.compactMap { entry in
                BitwardenRows.matchScore(entry, query: query).map { (entry, $0) }
            }.sorted { $0.1 > $1.1 }
        }
        let rows: [JSONValue] = matched.compactMap { item in
            guard let row = BitwardenRows.capabilityRow(item.entry) else { return nil }
            if let requestedKinds, !requestedKinds.isEmpty {
                guard let secretKind = row.objectValue?["secretKind"]?.stringValue,
                      requestedKinds.contains(secretKind) else { return nil }
            }
            return row
        }
        return .object(["items": .array(Array(rows.prefix(limit)))])
    }

    public func capabilityGet(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let id = object["id"]?.stringValue, !id.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "passwords.get needs an id")
        }
        guard let field = object["field"]?.stringValue,
              ["password", "username", "notes"].contains(field) else {
            throw JSONRPCError(code: .invalidParams, message: "passwords.get field must be password, username or notes")
        }
        guard let bw = resolveTool() else {
            throw JSONRPCError(code: .internalError, message: "Bitwarden CLI is not installed")
        }
        guard let session = await vault.currentSession() else {
            throw JSONRPCError(code: .locked, message: "Vault is locked")
        }
        let rawID = Self.stripPrefix(id)
        guard let entry = try await entry(for: rawID, bw: bw, session: session, host: NullBitwardenHost.shared) else {
            throw JSONRPCError(code: .internalError, message: "Could not read the item")
        }
        let value: String
        switch field {
        case "notes":
            value = entry["notes"] as? String ?? ""
        case "username":
            value = (entry["login"] as? [String: Any])?["username"] as? String ?? ""
        default:
            value = (entry["login"] as? [String: Any])?["password"] as? String ?? ""
        }
        return .object(["value": .string(value)])
    }

    public func capabilityTOTP(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let id = object["id"]?.stringValue, !id.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "passwords.totp needs an id")
        }
        guard let bw = resolveTool() else {
            throw JSONRPCError(code: .internalError, message: "Bitwarden CLI is not installed")
        }
        guard let session = await vault.currentSession() else {
            throw JSONRPCError(code: .locked, message: "Vault is locked")
        }
        let result = try await ProcessRunner.run(
            [bw, "get", "totp", Self.stripPrefix(id)],
            environment: ["BW_SESSION": session],
            timeout: 15
        )
        let code = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, !code.isEmpty else {
            throw JSONRPCError(code: .internalError, message: "Could not read the TOTP code")
        }
        let period = 30
        let remaining = period - Int(Date().timeIntervalSince1970) % period
        return .object([
            "code": .string(code),
            "expiresIn": .int(remaining),
        ])
    }

    public func capabilityOpen(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let id = object["id"]?.stringValue, !id.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "passwords.open needs an id")
        }
        guard let bw = resolveTool() else {
            throw JSONRPCError(code: .internalError, message: "Bitwarden CLI is not installed")
        }
        guard let session = await vault.currentSession() else {
            throw JSONRPCError(code: .locked, message: "Vault is locked")
        }
        guard let entry = try await entry(for: Self.stripPrefix(id), bw: bw, session: session, host: NullBitwardenHost.shared) else {
            throw JSONRPCError(code: .internalError, message: "Could not read the item")
        }
        guard let url = BitwardenRows.firstURL(from: entry) else {
            return .object(["ok": .bool(false)])
        }
        let ok = await openURL(url)
        return .object(["ok": .bool(ok)])
    }

    private static func stripPrefix(_ id: String) -> String {
        id.hasPrefix("bw:") ? String(id.dropFirst(3)) : id
    }
}

/// Used only by capability reads that must not talk to the host.
private struct NullBitwardenHost: BitwardenHost {
    static let shared = NullBitwardenHost()
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async throws {}
    func beginProgress(_ message: String) async {}
    func openTerminal(command: [String]) async throws -> Bool { false }
}

// MARK: - Row mapping

public enum BitwardenRows {
    public static func matches(_ entry: [String: Any], query: String) -> Bool {
        matchScore(entry, query: query) != nil
    }

    /// Rank a vault item with the same fuzzy matcher as apps and clipboard.
    /// Fields stay separate so a term cannot be assembled from unrelated
    /// secrets; a lower-scored combined pass still allows "test example" to
    /// span the name and URL.
    public static func matchScore(_ entry: [String: Any], query: String) -> Double? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        let name = entry["name"] as? String ?? ""
        let notes = entry["notes"] as? String ?? ""
        let login = entry["login"] as? [String: Any]
        let username = login?["username"] as? String ?? ""
        let uris = (login?["uris"] as? [[String: Any]])?
            .compactMap { $0["uri"] as? String }
            .joined(separator: " ") ?? ""

        let fields = [name, username, uris, notes]
        var best: Double?
        for field in fields where !field.isEmpty {
            if let score = Ranking.score(query: trimmed, candidate: String(field.prefix(2_000))) {
                best = max(best ?? score, score)
            }
        }
        let combined = fields.joined(separator: " ")
        if let score = Ranking.score(query: trimmed, candidate: String(combined.prefix(4_000))) {
            best = max(best ?? score, score * 0.9)
        }
        return best
    }

    static func makeRow(_ entry: [String: Any], kind: BitwardenKind) -> PluginRow? {
        guard let id = entry["id"] as? String,
              let name = entry["name"] as? String else { return nil }
        let login = entry["login"] as? [String: Any]
        let username = login?["username"] as? String ?? ""
        let uris = login?["uris"] as? [[String: Any]]
        let url = uris?.compactMap { $0["uri"] as? String }.first
        let notes = entry["notes"] as? String ?? ""

        switch kind {
        case .usernames where username.isEmpty: return nil
        case .notes where notes.isEmpty: return nil
        case .urls where (url ?? "").isEmpty: return nil
        case .passwords where (login?["password"] as? String ?? "").isEmpty: return nil
        case .totp where login == nil: return nil
        default: break
        }

        var actions: [PluginAction] = []
        if kind == .urls {
            actions.append(PluginAction(
                id: "primary",
                title: kind.actionTitle,
                kind: "open_url",
                value: .string(url ?? "")
            ))
        } else {
            actions.append(PluginAction(
                id: "primary",
                title: kind.actionTitle,
                kind: "custom",
                value: .string(kind.command)
            ))
            if let url, !url.isEmpty {
                actions.append(PluginAction(
                    id: "open-url",
                    title: "Open Website",
                    kind: "open_url",
                    value: .string(url)
                ))
            }
        }

        let subtitleParts: [String]
        if kind == .notes {
            subtitleParts = [username, notes.split(separator: "\n").first.map(String.init) ?? ""]
        } else {
            subtitleParts = [username, url ?? ""]
        }

        return PluginRow(
            id: id,
            title: name,
            subtitle: subtitleParts.filter { !$0.isEmpty }.joined(separator: " · "),
            icon: .symbol(kind.icon),
            badge: kind.rawValue.capitalized,
            actions: actions
        )
    }

    /// RFC §4.1 password row used by `passwords.list`.
    static func capabilityRow(_ entry: [String: Any]) -> JSONValue? {
        guard let id = entry["id"] as? String,
              let name = entry["name"] as? String else { return nil }
        let login = entry["login"] as? [String: Any]
        let username = login?["username"] as? String ?? ""
        let url = firstURL(from: entry) ?? ""
        let notes = entry["notes"] as? String ?? ""
        let password = login?["password"] as? String ?? ""
        let secretKind: String
        if !password.isEmpty {
            secretKind = "password"
        } else if login != nil {
            secretKind = "totp"
        } else if !notes.isEmpty {
            secretKind = "note"
        } else {
            secretKind = "key"
        }
        var copyable: [String] = []
        if !password.isEmpty { copyable.append("password") }
        if !username.isEmpty { copyable.append("username") }
        if login != nil { copyable.append("totp") }
        return .object([
            "id": .string("bw:\(id)"),
            "title": .string(name),
            "subtitle": .string(username),
            "username": .string(username),
            "url": .string(url),
            "secretKind": .string(secretKind),
            "copyable": .array(copyable.map { .string($0) }),
        ])
    }

    public static func firstURL(from entry: [String: Any]) -> String? {
        let login = entry["login"] as? [String: Any]
        let uris = login?["uris"] as? [[String: Any]]
        return uris?.compactMap { $0["uri"] as? String }.first
    }
}
