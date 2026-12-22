import Foundation
import PaletteCore

/// Shared Bitwarden session for the five vault triggers. The CLI receives the
/// key as `BW_SESSION` for each call; Palette keeps one copy in memory and an
/// AES-GCM-sealed copy beside the six-hour vault cache, so restarting the app
/// does not ask for the master password again inside that window. The master
/// password itself is only handed to the `bw` child process through its
/// environment and is never stored.
public actor BitwardenVault {
    private var session: String?
    private var lastStatus: String?
    private var lastStatusDate: Date?
    private var email: String?
    private var listCache: (date: Date, data: Data)?
    private var itemCache: [String: (date: Date, data: Data)] = [:]
    private var listTask: Task<ListResult, Never>?
    private var lastListAttempt: Date?
    private var statusTask: Task<String, Never>?
    private var statusGeneration = 0
    private var generation = 0
    private let persistCache: Bool
    private let cacheScope: String

    private static let cacheTTL = SecureVaultCache.ttl
    private static let maxItemCache = 128
    /// After an expired snapshot fails to refresh, keep showing it and wait
    /// this long before spawning `bw` again.
    private static let refreshBackoff: TimeInterval = 30

    public init(
        persistCache: Bool = true,
        cacheScope: String = SecureVaultCache.scope(),
        session initialSession: String? = nil
    ) {
        self.persistCache = persistCache
        self.cacheScope = cacheScope
        if let initialSession, !initialSession.isEmpty {
            session = initialSession
            lastStatus = "unlocked"
            lastStatusDate = Date()
        }
        if persistCache, let snapshot = SecureVaultCache.load(scope: cacheScope) {
            listCache = (snapshot.date, snapshot.data)
            email = snapshot.email
        }
        if persistCache, let saved = SecureVaultCache.loadSession(scope: cacheScope) {
            session = saved.session
            lastStatus = "unlocked"
            lastStatusDate = Date()
            Log.shared.info("Bitwarden restored the cached session", source: "bitwarden")
        }
    }

    public func currentSession() -> String? { session }

    public func accountEmail() -> String? { email }

    /// Full logout: drop the session and every cached copy.
    public func clear() {
        Log.shared.info("Bitwarden session cleared: logout", source: "bitwarden")
        session = nil
        lastStatus = nil
        lastStatusDate = nil
        email = nil
        listCache = nil
        itemCache.removeAll()
        listTask = nil
        statusTask = nil
        statusGeneration += 1
        generation += 1
        if persistCache {
            SecureVaultCache.remove(scope: cacheScope)
            SecureVaultCache.removeSession(scope: cacheScope)
        }
    }

    /// The CLI session went stale, but the encrypted vault snapshot is still
    /// useful once the user unlocks again.
    public func sessionExpired() {
        Log.shared.info("Bitwarden session cleared: CLI reported an expired session", source: "bitwarden")
        session = nil
        lastStatusDate = nil
        itemCache.removeAll()
        listTask = nil
        statusTask = nil
        statusGeneration += 1
        generation += 1
        if persistCache { SecureVaultCache.removeSession(scope: cacheScope) }
    }

    /// Force the next search to read the vault again, keeping the session.
    public func refresh() {
        listCache = nil
        itemCache.removeAll()
        listTask = nil
        generation += 1
        if persistCache { SecureVaultCache.remove(scope: cacheScope) }
        Log.shared.info("Bitwarden cache refreshed", source: "bitwarden")
    }

    public struct ListResult: Sendable {
        public var data: Data?
        public var status: Int32
        public var stderr: String
        public var timedOut: Bool
        public var fromCache: Bool
    }

    /// One `bw list items` call is reused for every prefix and keystroke.
    /// Switching `/bw` → `/bwn` → `/bwu` should not spawn the CLI again.
    public func list(bw: String, session: String) async -> ListResult {
        if let listCache, Date().timeIntervalSince(listCache.date) < Self.cacheTTL {
            return ListResult(
                data: listCache.data, status: 0, stderr: "",
                timedOut: false, fromCache: true
            )
        }
        // An expired snapshot stays on screen while one refresh runs in the
        // background. After a failed refresh, wait a little before trying
        // again so a burst of keystrokes does not spawn the CLI per key.
        if let stale = listCache {
            if listTask == nil, let lastListAttempt,
               Date().timeIntervalSince(lastListAttempt) < Self.refreshBackoff {
                return ListResult(
                    data: stale.data, status: 0, stderr: "",
                    timedOut: false, fromCache: true
                )
            }
            _ = startList(bw: bw, session: session)
            return ListResult(
                data: stale.data, status: 0, stderr: "",
                timedOut: false, fromCache: true
            )
        }
        return await startList(bw: bw, session: session).value
    }

    /// The user-visible rows a cached snapshot can already answer with.
    public func hasCachedList() -> Bool { listCache != nil }

    /// Coalesce simultaneous searches for the same vault instead of spawning
    /// two `bw list` processes. The result is cached before the task resolves.
    private func startList(bw: String, session: String) -> Task<ListResult, Never> {
        if let listTask { return listTask }
        lastListAttempt = Date()
        let startedAt = Date()
        let activeGeneration = generation
        let task = Task<ListResult, Never> { [weak self] in
            let result: ListResult
            do {
                let output = try await ProcessRunner.run(
                    [bw, "list", "items"],
                    environment: ["BW_SESSION": session],
                    timeout: 15
                )
                if output.status == 0, !output.stdout.isEmpty {
                    let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
                    Log.shared.info("Bitwarden list fetched in \(ms) ms", source: "bitwarden")
                    result = ListResult(
                        data: output.stdout, status: 0, stderr: "",
                        timedOut: false, fromCache: false
                    )
                } else {
                    result = ListResult(
                        data: nil, status: output.status,
                        stderr: output.stderrString, timedOut: output.timedOut,
                        fromCache: false
                    )
                }
            } catch {
                result = ListResult(
                    data: nil, status: -1, stderr: error.localizedDescription,
                    timedOut: false, fromCache: false
                )
            }
            await self?.store(result, generation: activeGeneration)
            return result
        }
        listTask = task
        return task
    }

    private func store(_ result: ListResult, generation activeGeneration: Int) {
        if generation == activeGeneration { listTask = nil }
        guard generation == activeGeneration, let data = result.data else { return }
        listCache = (Date(), data)
        itemCache.removeAll()
        if persistCache { SecureVaultCache.save(data: data, email: email, scope: cacheScope) }
    }

    /// Reuse the JSON from the cached list for copy/open actions instead of a
    /// second `bw get item` process.
    public func entryData(id: String) -> Data? {
        if let cached = itemCache[id], Date().timeIntervalSince(cached.date) < Self.cacheTTL {
            return cached.data
        }
        guard let listCache, Date().timeIntervalSince(listCache.date) < Self.cacheTTL,
              let entries = try? JSONSerialization.jsonObject(with: listCache.data) as? [[String: Any]],
              let entry = entries.first(where: { $0["id"] as? String == id }),
              let data = try? JSONSerialization.data(withJSONObject: entry) else { return nil }
        itemCache[id] = (Date(), data)
        if itemCache.count > Self.maxItemCache {
            itemCache.removeAll()
        }
        return data
    }

    public func cacheEntry(id: String, data: Data) {
        itemCache[id] = (Date(), data)
    }

    public func setSession(_ key: String, email: String?) {
        session = key
        if let email, !email.isEmpty { self.email = email }
        lastStatus = "unlocked"
        lastStatusDate = Date()
        statusTask = nil
        statusGeneration += 1
        if persistCache { SecureVaultCache.saveSession(key, scope: cacheScope) }
    }

    public func status(bw: String) async -> String {
        if let lastStatus, let lastStatusDate, Date().timeIntervalSince(lastStatusDate) < 30 {
            return lastStatus
        }
        return await startStatus(bw: bw).value
    }

    /// Prewarm and the first search share one `bw status` process instead of
    /// racing two, and the 30 s cache still answers a later query.
    private func startStatus(bw: String) -> Task<String, Never> {
        if let statusTask { return statusTask }
        let activeGeneration = statusGeneration
        let task = Task<String, Never> { [weak self] in
            let status = await self?.readStatus(bw: bw, generation: activeGeneration) ?? "unknown"
            await self?.storeStatus(status, generation: activeGeneration)
            return status
        }
        statusTask = task
        return task
    }

    private func readStatus(bw: String, generation activeGeneration: Int) async -> String {
        guard let result = try? await ProcessRunner.run([bw, "status"], timeout: 10),
              result.status == 0,
              let data = result.stdoutString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = object["status"] as? String else {
            return "unknown"
        }
        if generation == activeGeneration,
           let email = object["userEmail"] as? String, !email.isEmpty {
            self.email = email
        }
        return status
    }

    private func storeStatus(_ status: String, generation activeGeneration: Int) {
        guard generation == activeGeneration else { return }
        statusTask = nil
        guard status != "unknown" else { return }
        lastStatus = status
        lastStatusDate = Date()
    }

    public func login(bw: String, host: any BitwardenHost, environment: [String: String]) async {
        var email = environment["BW_EMAIL"]
        if email == nil || email?.isEmpty == true {
            email = await host.prompt(
                kind: .text,
                title: "Bitwarden email",
                placeholder: "you@example.com"
            )
        }
        guard let account = email, !account.isEmpty else { return }
        self.email = account

        var password = environment["BW_PASSWORD"]
        if password == nil || password?.isEmpty == true {
            password = await host.prompt(
                kind: .secureText,
                title: "Bitwarden password for \(account)",
                placeholder: "Master password"
            )
        }
        guard let password, !password.isEmpty else { return }

        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(
                [bw, "login", account, "--passwordenv", "BW_PASSWORD", "--raw"],
                environment: ["BW_PASSWORD": password, "BW_SESSION": ""],
                timeout: 60
            )
        } catch {
            await host.notify("Login failed: \(error.localizedDescription)")
            return
        }
        guard result.status == 0 else {
            await host.notify("Login failed: \(result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines))")
            return
        }
        let key = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            await host.notify("Login returned no session key")
            return
        }
        session = key
        lastStatus = "unlocked"
        lastStatusDate = Date()
        statusTask = nil
        statusGeneration += 1
        if persistCache { SecureVaultCache.saveSession(key, scope: cacheScope) }
        // Login may be a different account, so do not reuse another vault's
        // cached payload.
        listCache = nil
        itemCache.removeAll()
        if persistCache { SecureVaultCache.remove(scope: cacheScope) }
        await host.notify("Bitwarden unlocked")
    }

    public func unlock(bw: String, host: any BitwardenHost, environment: [String: String]) async {
        let account = email ?? "your account"
        var password = environment["BW_PASSWORD"]
        if password == nil || password?.isEmpty == true {
            password = await host.prompt(
                kind: .secureText,
                title: "Unlock Bitwarden \(account)",
                placeholder: "Master password for \(account)"
            )
        }
        guard let password, !password.isEmpty else { return }

        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(
                [bw, "unlock", "--passwordenv", "BW_PASSWORD", "--raw"],
                environment: ["BW_PASSWORD": password, "BW_SESSION": ""],
                timeout: 60
            )
        } catch {
            await host.notify("Unlock failed: \(error.localizedDescription)")
            return
        }
        guard result.status == 0 else {
            await host.notify("Unlock failed: \(result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines))")
            return
        }
        let key = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            await host.notify("Unlock returned no session key")
            return
        }
        session = key
        lastStatus = "unlocked"
        lastStatusDate = Date()
        statusTask = nil
        statusGeneration += 1
        if persistCache { SecureVaultCache.saveSession(key, scope: cacheScope) }
        // Reuse a fresh six-hour snapshot so unlocking feels instant; use the
        // menu-bar refresh when the vault has changed on another device.
        await host.notify("Bitwarden unlocked")
    }
}
