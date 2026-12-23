import Foundation
import PaletteCore
import PalettePlatform
import PaletteProviders

/// App-side implementation of the agent socket methods (3.1 beta). Every
/// capability call is authorized and audited through `AgentPolicyStore`;
/// introspection (`agent.list`/`agent.audit`) never mutates policy.
final class AppAgentOperations: @unchecked Sendable {
    typealias Approver = @Sendable (AgentConsentRequest) async -> AgentApprovalDecision

    private enum Method {
        static let snippetsList = PaletteSocketProtocol.snippetsListMethod
        static let snippetsGet = PaletteSocketProtocol.snippetsGetMethod
        static let snippetsSave = PaletteSocketProtocol.snippetsSaveMethod
        static let snippetsDelete = PaletteSocketProtocol.snippetsDeleteMethod
        static let bookmarksList = PaletteSocketProtocol.bookmarksListMethod
        static let bookmarksAdd = PaletteSocketProtocol.bookmarksAddMethod
        static let bookmarksRemove = PaletteSocketProtocol.bookmarksRemoveMethod
        static let webappsList = PaletteSocketProtocol.webappsListMethod
        static let webappsAdd = PaletteSocketProtocol.webappsAddMethod
        static let webappsRemove = PaletteSocketProtocol.webappsRemoveMethod
        static let cronList = PaletteSocketProtocol.cronListMethod
        static let cronRun = PaletteSocketProtocol.cronRunMethod
        static let cronEnable = PaletteSocketProtocol.cronEnableMethod
        static let cronDisable = PaletteSocketProtocol.cronDisableMethod
        static let cronRemove = PaletteSocketProtocol.cronRemoveMethod
        static let agentList = PaletteSocketProtocol.agentListMethod
        static let agentAudit = PaletteSocketProtocol.agentAuditMethod

        static let all: Set<String> = [
            snippetsList, snippetsGet, snippetsSave, snippetsDelete,
            bookmarksList, bookmarksAdd, bookmarksRemove,
            webappsList, webappsAdd, webappsRemove,
            cronList, cronRun, cronEnable, cronDisable, cronRemove,
            agentList, agentAudit,
        ]
    }

    private enum Capability {
        static let snippetsRead = AgentCapability.snippetsRead
        static let snippetsWrite = AgentCapability.snippetsWrite
        static let bookmarksRead = AgentCapability.bookmarksRead
        static let bookmarksWrite = AgentCapability.bookmarksWrite
        static let webappsRead = AgentCapability.webappsRead
        static let webappsWrite = AgentCapability.webappsWrite
        static let cronRead = AgentCapability.cronRead
        static let cronWrite = AgentCapability.cronWrite
        static let cronRun = AgentCapability.cronRun
    }

    private struct AuthorizedCall {
        var capability: AgentCapability
        var method: String
        var clientName: String
        var clientVersion: String
        var decision: String
    }

    private let paths: PalettePaths
    private let store: PaletteStore
    private let cronScheduler: CronScheduler?
    private let policyStore: AgentPolicyStore
    private let approve: Approver
    private let refreshHotKeys: @MainActor @Sendable () async -> Void
    private let snippetStore: SnippetStore
    private let snippetFile: URL
    private let fileLock = NSLock()

    init(
        paths: PalettePaths,
        store: PaletteStore,
        cronScheduler: CronScheduler?,
        policyStore: AgentPolicyStore,
        approve: @escaping Approver,
        refreshHotKeys: @escaping @MainActor @Sendable () async -> Void = {}
    ) {
        self.paths = paths
        self.store = store
        self.cronScheduler = cronScheduler
        self.policyStore = policyStore
        self.approve = approve
        self.refreshHotKeys = refreshHotKeys
        let snippets = paths.configDir.appendingPathComponent("snippets.toml")
        self.snippetFile = snippets
        self.snippetStore = SnippetStore(fileURL: snippets)
    }

    func handle(method: String, params: JSONValue, client: PaletteClientInfo?) async throws -> JSONValue {
        guard Method.all.contains(method) else {
            throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
        }
        let object = try Self.paramsObject(params)
        switch method {
        case Method.snippetsList:
            return try await snippetsList(object, client: client)
        case Method.snippetsGet:
            return try await snippetsGet(object, client: client)
        case Method.snippetsSave:
            return try await snippetsSave(object, client: client)
        case Method.snippetsDelete:
            return try await snippetsDelete(object, client: client)
        case Method.bookmarksList:
            return try await bookmarksList(object, client: client)
        case Method.bookmarksAdd:
            return try await bookmarksAdd(object, client: client)
        case Method.bookmarksRemove:
            return try await bookmarksRemove(object, client: client)
        case Method.webappsList:
            return try await webappsList(object, client: client)
        case Method.webappsAdd:
            return try await webappsAdd(object, client: client)
        case Method.webappsRemove:
            return try await webappsRemove(object, client: client)
        case Method.cronList:
            return try await cronList(object, client: client)
        case Method.cronRun:
            return try await cronRun(object, client: client)
        case Method.cronEnable:
            return try await cronSetEnabled(object, enabled: true, client: client)
        case Method.cronDisable:
            return try await cronSetEnabled(object, enabled: false, client: client)
        case Method.cronRemove:
            return try await cronRemove(object, client: client)
        case Method.agentList:
            return try await agentList(client: client)
        case Method.agentAudit:
            return try await agentAudit(object, client: client)
        default:
            throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
        }
    }

    // MARK: Snippets

    private func snippetsList(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        try await runAuthorized(
            capability: Capability.snippetsRead,
            method: Method.snippetsList,
            client: client,
            target: snippetFile.path,
            summary: "List snippets in \(snippetFile.path)"
        ) {
            let records = try self.wrap("Could not load snippets") { try self.snippetStore.load() }
            let rows = try records.map { try self.encode($0) }
            return .object(["snippets": .array(rows)])
        }
    }

    private func snippetsGet(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let id = try Self.nonEmptyString(object, "id", method: Method.snippetsGet)
        return try await runAuthorized(
            capability: Capability.snippetsRead,
            method: Method.snippetsGet,
            client: client,
            target: id,
            summary: "Read snippet '\(id)' from \(snippetFile.path)"
        ) {
            let records = try self.wrap("Could not load snippets") { try self.snippetStore.load() }
            let lookup = Self.normalizedSnippetID(id)
            guard let record = records.first(where: { $0.id == lookup }) else {
                throw Self.notFound("Snippet not found: \(id)")
            }
            return .object(["snippet": try self.encode(record)])
        }
    }

    private func snippetsSave(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let title = try Self.nonEmptyString(object, "title", method: Method.snippetsSave)
        let text = try Self.string(object, "text", method: Method.snippetsSave)

        var id: String?
        if let rawID = object["id"] {
            guard let value = rawID.stringValue, !value.isEmpty else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.snippetsSave) id must be a non-empty string")
            }
            id = value
        }

        var keywords: [String]?
        if let rawKeywords = object["keywords"] {
            guard let array = rawKeywords.arrayValue, array.allSatisfy({ $0.stringValue != nil }) else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.snippetsSave) keywords must be an array of strings")
            }
            keywords = array.compactMap(\.stringValue)
        }

        var languageProvided = false
        var language: String?
        if let rawLanguage = object["language"] {
            languageProvided = true
            if case .null = rawLanguage {
                language = nil
            } else if let value = rawLanguage.stringValue {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                language = trimmed.isEmpty ? nil : trimmed
            } else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.snippetsSave) language must be a string or null")
            }
        }

        let target = id ?? title
        return try await runAuthorized(
            capability: Capability.snippetsWrite,
            method: Method.snippetsSave,
            client: client,
            target: target,
            summary: "Save snippet '\(title)' in \(snippetFile.path)"
        ) {
            try self.withFileLock {
                let existing = try self.wrap("Could not load snippets") { try self.snippetStore.load() }
                if let id {
                    let lookup = Self.normalizedSnippetID(id)
                    guard let current = existing.first(where: { $0.id == lookup }) else {
                        throw Self.notFound("Snippet not found: \(id)")
                    }
                    let record = try self.wrap("Could not save snippet") {
                        try self.snippetStore.save(
                            id: id,
                            title: title,
                            text: text,
                            keywords: keywords ?? current.keywords,
                            language: languageProvided ? language : current.language,
                            trigger: current.trigger
                        )
                    }
                    return .object(["snippet": try self.encode(record)])
                }
                let record = try self.wrap("Could not save snippet") {
                    try self.snippetStore.save(
                        id: nil,
                        title: title,
                        text: text,
                        keywords: keywords ?? [],
                        language: language
                    )
                }
                return .object(["snippet": try self.encode(record)])
            }
        }
    }

    private func snippetsDelete(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let id = try Self.nonEmptyString(object, "id", method: Method.snippetsDelete)
        return try await runAuthorized(
            capability: Capability.snippetsWrite,
            method: Method.snippetsDelete,
            client: client,
            target: id,
            summary: "Delete snippet '\(id)' from \(snippetFile.path)"
        ) {
            try self.withFileLock {
                let existing = try self.wrap("Could not load snippets") { try self.snippetStore.load() }
                let lookup = Self.normalizedSnippetID(id)
                guard existing.contains(where: { $0.id == lookup }) else {
                    throw Self.notFound("Snippet not found: \(id)")
                }
                _ = try self.wrap("Could not delete snippet") { try self.snippetStore.delete(id: id) }
                return .object(["deleted": .bool(true), "id": .string(id)])
            }
        }
    }

    // MARK: Bookmarks

    private func bookmarksList(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        try await runAuthorized(
            capability: Capability.bookmarksRead,
            method: Method.bookmarksList,
            client: client,
            target: paths.bookmarksFile.path,
            summary: "List bookmarks in \(paths.bookmarksFile.path)"
        ) {
            let bookmarks = try self.loadBookmarks()
            return .object(["bookmarks": .array(bookmarks.map(Self.bookmarkJSON))])
        }
    }

    private func bookmarksAdd(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let name = try Self.nonEmptyString(object, "name", method: Method.bookmarksAdd)
        let rawURL = try Self.string(object, "url", method: Method.bookmarksAdd)
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host,
              !host.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "\(Method.bookmarksAdd) url must be an http(s) URL")
        }

        var browser = ""
        if let rawBrowser = object["browser"] {
            guard let value = rawBrowser.stringValue else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.bookmarksAdd) browser must be a string")
            }
            browser = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var keywords: [String] = []
        if let rawKeywords = object["keywords"] {
            guard let array = rawKeywords.arrayValue, array.allSatisfy({ $0.stringValue != nil }) else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.bookmarksAdd) keywords must be an array of strings")
            }
            keywords = array.compactMap(\.stringValue)
        }

        return try await runAuthorized(
            capability: Capability.bookmarksWrite,
            method: Method.bookmarksAdd,
            client: client,
            target: url,
            summary: "Add bookmark '\(name)' for \(url) in \(paths.bookmarksFile.path)"
        ) {
            try self.withFileLock {
                var bookmarks = try self.loadBookmarks()
                let bookmark = Bookmark(name: name, url: url, browser: browser, keywords: keywords)
                bookmarks.append(bookmark)
                try self.saveBookmarks(bookmarks)
                return .object(["bookmark": Self.bookmarkJSON(bookmark)])
            }
        }
    }

    private func bookmarksRemove(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let rawURL = try Self.nonEmptyString(object, "url", method: Method.bookmarksRemove)
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "\(Method.bookmarksRemove) url must not be empty")
        }
        return try await runAuthorized(
            capability: Capability.bookmarksWrite,
            method: Method.bookmarksRemove,
            client: client,
            target: url,
            summary: "Remove bookmark for \(url) from \(paths.bookmarksFile.path)"
        ) {
            try self.withFileLock {
                let bookmarks = try self.loadBookmarks()
                let remaining = bookmarks.filter { $0.url != url }
                let removed = bookmarks.count - remaining.count
                guard removed > 0 else {
                    throw Self.notFound("Bookmark not found: \(url)")
                }
                try self.saveBookmarks(remaining)
                return .object(["removed": .int(removed)])
            }
        }
    }

    private func loadBookmarks() throws -> [Bookmark] {
        try wrap("Could not load bookmarks") {
            try BookmarkStore.load(from: paths.bookmarksFile)
        }
    }

    private func saveBookmarks(_ bookmarks: [Bookmark]) throws {
        try wrap("Could not save bookmarks") {
            try BookmarkStore.save(bookmarks, to: paths.bookmarksFile)
        }
    }

    // MARK: Web apps

    private func webappsList(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        try await runAuthorized(
            capability: Capability.webappsRead,
            method: Method.webappsList,
            client: client,
            target: paths.databaseFile.path,
            summary: "List web apps from \(paths.databaseFile.path)"
        ) {
            let apps = try await self.wrapAsync("Could not load web apps") {
                try await self.store.webApps()
            }
            return .object(["webapps": .array(apps.map(Self.webAppJSON))])
        }
    }

    private func webappsAdd(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let rawURL = try Self.string(object, "url", method: Method.webappsAdd)
        guard let normalized = WebAppURL.normalize(rawURL),
              let scheme = normalized.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = normalized.host,
              !host.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "\(Method.webappsAdd) url must be an http(s) address")
        }
        let url = normalized.absoluteString

        var name: String?
        if let rawName = object["name"] {
            guard let value = rawName.stringValue else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.webappsAdd) name must be a string")
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { name = trimmed }
        }
        let finalName = name ?? WebAppURL.defaultName(for: normalized)

        var shortcut: String?
        if let rawShortcut = object["shortcut"] {
            switch rawShortcut {
            case .null:
                shortcut = nil
            case .string(let value):
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    guard let parsed = WebAppShortcut.parse(trimmed) else {
                        throw JSONRPCError(
                            code: .invalidParams,
                            message: "\(Method.webappsAdd) shortcut must use at least two modifiers and a supported key, e.g. ctrl+alt+f"
                        )
                    }
                    shortcut = parsed.canonical
                }
            default:
                throw JSONRPCError(code: .invalidParams, message: "\(Method.webappsAdd) shortcut must be a string")
            }
        }

        return try await runAuthorized(
            capability: Capability.webappsWrite,
            method: Method.webappsAdd,
            client: client,
            target: url,
            summary: "Add web app '\(finalName)' at \(url)"
        ) {
            let app = try await self.wrapAsync("Could not add web app") {
                try await self.store.addWebApp(name: finalName, url: url, shortcut: shortcut)
            }
            await self.refreshHotKeys()
            return .object(["webapp": Self.webAppJSON(app)])
        }
    }

    private func webappsRemove(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let id = try Self.nonEmptyString(object, "id", method: Method.webappsRemove)
        return try await runAuthorized(
            capability: Capability.webappsWrite,
            method: Method.webappsRemove,
            client: client,
            target: id,
            summary: "Remove web app \(id)"
        ) {
            let apps = try await self.wrapAsync("Could not load web apps") {
                try await self.store.webApps()
            }
            guard apps.contains(where: { $0.id == id }) else {
                throw Self.notFound("Web app not found: \(id)")
            }
            try await self.wrapAsync("Could not remove web app") {
                try await self.store.deleteWebApp(id: id)
            }
            await self.refreshHotKeys()
            return .object(["deleted": .bool(true), "id": .string(id)])
        }
    }

    // MARK: Scheduled scripts

    private func cronList(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        try await runAuthorized(
            capability: Capability.cronRead,
            method: Method.cronList,
            client: client,
            target: paths.cronFile.path,
            summary: "List scheduled scripts in \(paths.cronFile.path)"
        ) {
            let load = try self.loadCronConfig()
            return .object([
                "scripts": .array(load.config.scripts.map(Self.cronScriptJSON)),
                "diagnostics": .array(load.diagnostics.map { .string($0) }),
            ])
        }
    }

    private func cronRun(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let id = try Self.nonEmptyString(object, "id", method: Method.cronRun)
        return try await runAuthorized(
            capability: Capability.cronRun,
            method: Method.cronRun,
            client: client,
            target: id,
            summary: "Run scheduled script '\(id)'"
        ) {
            guard let scheduler = self.cronScheduler else {
                throw Self.notFound("Cron is not available")
            }
            let outcome = await scheduler.runNow(scriptID: id)
            switch outcome {
            case .ran(let run):
                return .object(["status": .string("ran"), "run": Self.cronRunJSON(run)])
            case .alreadyRunning:
                return .object(["status": .string("alreadyRunning")])
            case .unavailable(let reason):
                throw Self.notFound("Scheduled script '\(id)' is unavailable: \(reason)")
            }
        }
    }

    private func cronSetEnabled(
        _ object: [String: JSONValue],
        enabled: Bool,
        client: PaletteClientInfo?
    ) async throws -> JSONValue {
        let method = enabled ? Method.cronEnable : Method.cronDisable
        let id = try Self.nonEmptyString(object, "id", method: method)
        let verb = enabled ? "Enable" : "Disable"
        return try await runAuthorized(
            capability: Capability.cronWrite,
            method: method,
            client: client,
            target: id,
            summary: "\(verb) scheduled script '\(id)' in \(paths.cronFile.path)"
        ) {
            let script: CronScript = try self.withFileLock {
                var config = try self.loadCronConfig().config
                guard let index = config.scripts.firstIndex(where: { $0.id == id }) else {
                    throw Self.notFound("Scheduled script not found: \(id)")
                }
                config.scripts[index].enabled = enabled
                try self.saveCronConfig(config)
                return config.scripts[index]
            }
            if let scheduler = self.cronScheduler {
                await scheduler.reload()
            }
            return .object(["script": Self.cronScriptJSON(script)])
        }
    }

    private func cronRemove(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        let id = try Self.nonEmptyString(object, "id", method: Method.cronRemove)
        return try await runAuthorized(
            capability: Capability.cronWrite,
            method: Method.cronRemove,
            client: client,
            target: id,
            summary: "Remove scheduled script '\(id)' from \(paths.cronFile.path)"
        ) {
            try self.withFileLock {
                var config = try self.loadCronConfig().config
                guard let index = config.scripts.firstIndex(where: { $0.id == id }) else {
                    throw Self.notFound("Scheduled script not found: \(id)")
                }
                config.scripts.remove(at: index)
                try self.saveCronConfig(config)
            }
            if let scheduler = self.cronScheduler {
                await scheduler.reload()
            }
            return .object(["deleted": .bool(true), "id": .string(id)])
        }
    }

    private func loadCronConfig() throws -> (config: CronConfig, diagnostics: [String]) {
        let result = CronConfigLoader.load(from: paths.cronFile)
        if let parseError = result.parseError {
            throw JSONRPCError(code: .internalError, message: parseError)
        }
        return (result.config, result.diagnostics.map(\.message))
    }

    private func saveCronConfig(_ config: CronConfig) throws {
        try wrap("Could not save cron.toml") {
            try CronConfigStore.save(config, to: paths.cronFile)
        }
    }

    // MARK: Introspection

    private func agentList(client: PaletteClientInfo?) async throws -> JSONValue {
        let statuses = policyStore.status()
        let rows: [JSONValue] = statuses.map { status in
            .object([
                "capability": .string(status.capability.rawValue),
                "readOnly": .bool(status.readOnly),
                "status": .string(status.status),
            ])
        }
        return .object(["capabilities": .array(rows)])
    }

    private func agentAudit(_ object: [String: JSONValue], client: PaletteClientInfo?) async throws -> JSONValue {
        var limit: Int?
        if let rawLimit = object["limit"] {
            guard let value = rawLimit.intValue, value > 0 else {
                throw JSONRPCError(code: .invalidParams, message: "\(Method.agentAudit) limit must be a positive integer")
            }
            limit = value
        }
        let entries = policyStore.auditEntries(limit: limit)
        let rows = try wrap("Could not encode audit entries") {
            try entries.map { try self.encode($0) }
        }
        return .object(["entries": .array(rows)])
    }

    // MARK: Authorization and audit

    private func authorize(
        capability: AgentCapability,
        method: String,
        client: PaletteClientInfo?,
        target: String?,
        summary: String
    ) async throws -> AuthorizedCall {
        let clientName = client?.name ?? PaletteSocketProtocol.defaultClientName
        let clientVersion = client?.version ?? PaletteSocketProtocol.defaultClientVersion
        if Task.isCancelled {
            let call = AuthorizedCall(
                capability: capability,
                method: method,
                clientName: clientName,
                clientVersion: clientVersion,
                decision: "cancelled"
            )
            appendAudit(call, outcome: "cancelled", target: target, error: "Request cancelled")
            throw JSONRPCError(code: .cancelled, message: "Request cancelled")
        }
        let approver = approve
        let authorization = await policyStore.authorize(
            capability: capability,
            clientName: clientName,
            clientVersion: clientVersion,
            method: method,
            summary: summary,
            approve: { request in
                if Task.isCancelled { return .deny }
                return await approver(request)
            }
        )
        let call = AuthorizedCall(
            capability: capability,
            method: method,
            clientName: clientName,
            clientVersion: clientVersion,
            decision: authorization.decision.rawValue
        )
        if Task.isCancelled {
            let cancelledCall = AuthorizedCall(
                capability: capability,
                method: method,
                clientName: clientName,
                clientVersion: clientVersion,
                decision: "cancelled"
            )
            appendAudit(cancelledCall, outcome: "cancelled", target: target, error: "Request cancelled")
            throw JSONRPCError(code: .cancelled, message: "Request cancelled")
        }
        guard authorization.isAllowed else {
            let message = "Permission denied for \(capability.rawValue); approve in Palette or run `palette agent allow \(capability.rawValue)`"
            appendAudit(call, outcome: "denied", target: target, error: nil)
            throw JSONRPCError(code: .permissionDenied, message: message)
        }
        return call
    }

    private func runAuthorized(
        capability: AgentCapability,
        method: String,
        client: PaletteClientInfo?,
        target: String?,
        summary: String,
        body: () async throws -> JSONValue
    ) async throws -> JSONValue {
        let call = try await authorize(
            capability: capability,
            method: method,
            client: client,
            target: target,
            summary: summary
        )
        if Task.isCancelled {
            appendAudit(call, outcome: "cancelled", target: target, error: "Request cancelled")
            throw JSONRPCError(code: .cancelled, message: "Request cancelled")
        }
        do {
            try Task.checkCancellation()
            let result = try await body()
            appendAudit(call, outcome: "ok", target: target, error: nil)
            return result
        } catch {
            let isCancellation = Task.isCancelled || error is CancellationError
            if isCancellation {
                appendAudit(call, outcome: "cancelled", target: target, error: "Request cancelled")
                throw JSONRPCError(code: .cancelled, message: "Request cancelled")
            }
            appendAudit(call, outcome: "error", target: target, error: Self.errorMessage(error))
            throw error
        }
    }

    private func appendAudit(
        _ call: AuthorizedCall,
        outcome: String,
        target: String?,
        error: String?
    ) {
        policyStore.appendAudit(
            clientName: call.clientName,
            clientVersion: call.clientVersion,
            method: call.method,
            capability: call.capability,
            decision: call.decision,
            outcome: outcome,
            target: target,
            error: error
        )
    }

    // MARK: Helpers

    private func withFileLock<T>(_ body: () throws -> T) rethrows -> T {
        fileLock.lock()
        defer { fileLock.unlock() }
        return try body()
    }

    private func wrap<T>(_ label: String, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as JSONRPCError {
            throw error
        } catch {
            throw JSONRPCError(code: .internalError, message: "\(label): \(error.localizedDescription)")
        }
    }

    private func wrapAsync<T>(_ label: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as JSONRPCError {
            throw error
        } catch {
            throw JSONRPCError(code: .internalError, message: "\(label): \(error.localizedDescription)")
        }
    }

    private func encode(_ value: some Encodable) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func paramsObject(_ params: JSONValue) throws -> [String: JSONValue] {
        switch params {
        case .null:
            return [:]
        case .object(let object):
            return object
        default:
            throw JSONRPCError(code: .invalidParams, message: "params must be an object")
        }
    }

    private static func string(_ object: [String: JSONValue], _ key: String, method: String) throws -> String {
        guard let value = object[key]?.stringValue else {
            throw JSONRPCError(code: .invalidParams, message: "\(method) requires \(key) (string)")
        }
        return value
    }

    private static func nonEmptyString(_ object: [String: JSONValue], _ key: String, method: String) throws -> String {
        let raw = try string(object, key, method: method)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "\(method) \(key) must not be empty")
        }
        return trimmed
    }

    private static func normalizedSnippetID(_ id: String) -> String {
        id.hasPrefix("snip:") ? String(id.dropFirst(5)) : id
    }

    private static func notFound(_ message: String) -> JSONRPCError {
        JSONRPCError(code: -32004, message: message)
    }

    private static func errorMessage(_ error: Error) -> String {
        if let rpc = error as? JSONRPCError { return rpc.message }
        return error.localizedDescription
    }

    private static func bookmarkJSON(_ bookmark: Bookmark) -> JSONValue {
        .object([
            "name": .string(bookmark.name),
            "url": .string(bookmark.url),
            "browser": .string(bookmark.browser),
            "keywords": .array(bookmark.keywords.map { .string($0) }),
        ])
    }

    private static func webAppJSON(_ app: WebApp) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(app.id),
            "name": .string(app.name),
            "url": .string(app.url),
        ]
        if let shortcut = app.shortcut {
            object["shortcut"] = .string(shortcut)
        }
        return .object(object)
    }

    private static func cronScriptJSON(_ script: CronScript) -> JSONValue {
        .object([
            "id": .string(script.id),
            "name": .string(script.name),
            "command": .string(script.command),
            "schedule": .string(script.schedule),
            "shell": .string(script.shell),
            "cwd": .string(script.cwd),
            "keep": .int(script.keep),
            "enabled": .bool(script.enabled),
        ])
    }

    private static func cronRunJSON(_ run: CronRun) -> JSONValue {
        let formatter = ISO8601DateFormatter()
        var object: [String: JSONValue] = [
            "id": .string(run.id),
            "scriptID": .string(run.scriptID),
            "scriptName": .string(run.scriptName),
            "startedAt": .string(formatter.string(from: run.startedAt)),
            "finishedAt": .string(formatter.string(from: run.finishedAt)),
            "status": .string(run.status.rawValue),
            "output": .string(run.output),
            "truncated": .bool(run.truncated),
            "trigger": .string(run.trigger.rawValue),
        ]
        if let exitCode = run.exitCode {
            object["exitCode"] = .int(exitCode)
        }
        if let signal = run.signal {
            object["signal"] = .int(signal)
        }
        if let spawnError = run.spawnError {
            object["spawnError"] = .string(spawnError)
        }
        return .object(object)
    }
}
