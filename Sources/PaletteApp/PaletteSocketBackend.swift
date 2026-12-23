import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime

/// A consistent snapshot of everything a search needs. AppDelegate builds this
/// on the main actor so socket work never touches live UI state directly.
public struct PaletteSearchRuntime: Sendable {
    public var registry: ProviderRegistry
    public var configuration: PaletteConfig
    public var store: PaletteStore?

    public init(
        registry: ProviderRegistry,
        configuration: PaletteConfig,
        store: PaletteStore? = nil
    ) {
        self.registry = registry
        self.configuration = configuration
        self.store = store
    }
}

/// Injectable dependencies for `AppPaletteSocketBackend`. Every closure is
/// `@Sendable` so the backend can be called from socket connection threads;
/// AppDelegate hops to the main actor inside the closures that touch UI state.
public struct AppPaletteSocketDependencies: Sendable {
    public static let defaultCapabilities = ["search", "watch", "action", "plugins", "clipboard", "theme"]

    public static var defaultHostVersion: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.isEmpty {
            return version
        }
        return PaletteCLI.version
    }

    public var hostVersion: String
    public var capabilities: [String]

    public var searchRuntime: @Sendable () async -> PaletteSearchRuntime?
    public var panelItems: @Sendable () async -> [PaletteItem]
    /// Panel `actions(for:)` result, including synthetic pin/unpin rows.
    public var panelActions: (@Sendable (PaletteItem) async -> [PaletteAction])?
    /// Mirrors `SearchController.perform`/`execute`; returns the user-visible
    /// outcome and handles frecency/learned writes on non-transient success.
    public var executeAction: @Sendable (PaletteItem, PaletteAction) async throws -> PaletteActionResult

    public var pluginInfos: @Sendable () async -> [PluginInfo]
    public var pluginDiagnostics: @Sendable () async -> [Diagnostic]
    public var pluginConfiguration: @Sendable () async -> PluginConfiguration
    public var pluginDecisions: @Sendable (_ pluginID: String, _ version: String) async -> [String: PermissionDecision]
    public var enablePlugin: @Sendable (_ id: String) async throws -> PalettePluginMutationResponse
    public var disablePlugin: @Sendable (_ id: String) async throws -> PalettePluginMutationResponse
    public var pluginsDirectory: @Sendable () async -> URL

    public var readClipboard: @Sendable (_ kind: String?, _ concealedOk: Bool) async throws -> ClipboardReadResult
    public var writeClipboard: @Sendable (_ text: String?, _ base64: String?, _ concealed: Bool, _ clearAfterMs: Int?) async throws -> Void

    public var currentTheme: @Sendable () async -> String?
    public var listThemes: @Sendable () async -> [String]
    public var applyTheme: @Sendable (_ id: String) async -> Bool

    /// Handles agent tool methods (3.1 beta) after the socket handshake.
    public var agentMethodHandler: (@Sendable (_ method: String, _ params: JSONValue, _ client: PaletteClientInfo?) async throws -> JSONValue)? = nil

    public init(
        hostVersion: String = AppPaletteSocketDependencies.defaultHostVersion,
        capabilities: [String] = AppPaletteSocketDependencies.defaultCapabilities,
        searchRuntime: @escaping @Sendable () async -> PaletteSearchRuntime? = { nil },
        panelItems: @escaping @Sendable () async -> [PaletteItem] = { [] },
        panelActions: (@Sendable (PaletteItem) async -> [PaletteAction])? = nil,
        executeAction: @escaping @Sendable (PaletteItem, PaletteAction) async throws -> PaletteActionResult = { _, _ in
            PaletteActionResult(ok: false, message: "Actions are not available")
        },
        pluginInfos: @escaping @Sendable () async -> [PluginInfo] = { [] },
        pluginDiagnostics: @escaping @Sendable () async -> [Diagnostic] = { [] },
        pluginConfiguration: @escaping @Sendable () async -> PluginConfiguration = { PluginConfiguration() },
        pluginDecisions: @escaping @Sendable (String, String) async -> [String: PermissionDecision] = { _, _ in [:] },
        enablePlugin: @escaping @Sendable (String) async throws -> PalettePluginMutationResponse = { id in
            PalettePluginMutationResponse(ok: false, message: "Could not enable plugin '\(id)'")
        },
        disablePlugin: @escaping @Sendable (String) async throws -> PalettePluginMutationResponse = { id in
            PalettePluginMutationResponse(ok: false, message: "Could not disable plugin '\(id)'")
        },
        pluginsDirectory: @escaping @Sendable () async -> URL = { PalettePaths.resolve().pluginsDir },
        readClipboard: @escaping @Sendable (String?, Bool) async throws -> ClipboardReadResult = { _, _ in
            ClipboardReadResult(concealed: false)
        },
        writeClipboard: @escaping @Sendable (String?, String?, Bool, Int?) async throws -> Void = { _, _, _, _ in },
        currentTheme: @escaping @Sendable () async -> String? = { nil },
        listThemes: @escaping @Sendable () async -> [String] = { [] },
        applyTheme: @escaping @Sendable (String) async -> Bool = { _ in false },
        agentMethodHandler: (@Sendable (_ method: String, _ params: JSONValue, _ client: PaletteClientInfo?) async throws -> JSONValue)? = nil
    ) {
        self.hostVersion = hostVersion
        self.capabilities = capabilities
        self.searchRuntime = searchRuntime
        self.panelItems = panelItems
        self.panelActions = panelActions
        self.executeAction = executeAction
        self.pluginInfos = pluginInfos
        self.pluginDiagnostics = pluginDiagnostics
        self.pluginConfiguration = pluginConfiguration
        self.pluginDecisions = pluginDecisions
        self.enablePlugin = enablePlugin
        self.disablePlugin = disablePlugin
        self.pluginsDirectory = pluginsDirectory
        self.readClipboard = readClipboard
        self.writeClipboard = writeClipboard
        self.currentTheme = currentTheme
        self.listThemes = listThemes
        self.applyTheme = applyTheme
        self.agentMethodHandler = agentMethodHandler
    }
}

/// App-side implementation of the socket protocol (ARCHITECTURE-PLUGINS.md §8).
/// It owns no UI state: search goes through `PaletteSearchPipeline`, actions and
/// plugins/theme/clipboard go through the injected dependencies.
public final class AppPaletteSocketBackend: PaletteSocketBackend, PaletteAgentSocketBackend, @unchecked Sendable {
    public static let cacheLimit = 1000

    private let deps: AppPaletteSocketDependencies
    private let cache = RowCache(limit: AppPaletteSocketBackend.cacheLimit)

    public init(dependencies: AppPaletteSocketDependencies = AppPaletteSocketDependencies()) {
        self.deps = dependencies
    }

    // MARK: Handshake

    public func initialize(client: PaletteClientInfo) async throws -> PaletteSocketInitializeResult {
        PaletteSocketInitializeResult(
            protocolVersion: PaletteSocketProtocol.version,
            version: deps.hostVersion,
            capabilities: deps.capabilities
        )
    }

    // MARK: Search

    public func search(_ request: PaletteSearchRequest) async throws -> PaletteSearchResponse {
        let runtime = try await requireRuntime()
        let raw = try PaletteSearchPipeline.rawQuery(for: request, registry: runtime.registry)
        let result = await PaletteSearchPipeline.run(
            raw: raw,
            scope: nil,
            selectedIDs: [],
            limit: request.limit,
            registry: runtime.registry,
            configuration: runtime.configuration,
            store: runtime.store,
            onPartial: nil
        )
        cache.insert(contentsOf: result.items)
        return PaletteSearchResponse(
            items: PaletteSocketRowCodec.rows(result.items),
            parsed: result.parsedQuery
        )
    }

    public func watch(
        _ request: PaletteSearchRequest,
        emit: @escaping @Sendable (PaletteWatchUpdate) -> Void
    ) async throws {
        if Task.isCancelled { throw CancellationError() }
        let runtime = try await requireRuntime()
        let raw = try PaletteSearchPipeline.rawQuery(for: request, registry: runtime.registry)
        let parsed = runtime.registry.parser.parse(raw)
        let socketParsed = PaletteParsedQuery(scope: parsed.providerID ?? "global", text: parsed.text)
        let buffer = WatchBuffer(bound: parsed.isBound, limit: request.limit, parsed: socketParsed)
        let cache = self.cache

        try await withTaskCancellationHandler {
            let result = await PaletteSearchPipeline.run(
                raw: raw,
                scope: nil,
                selectedIDs: [],
                limit: request.limit,
                registry: runtime.registry,
                configuration: runtime.configuration,
                store: runtime.store,
                onPartial: { update in
                    buffer.partialUpdate(
                        update,
                        query: request.query,
                        emit: emit,
                        cache: { cache.insert(contentsOf: $0) }
                    )
                }
            )
            if Task.isCancelled {
                buffer.cancel()
                throw CancellationError()
            }
            let emitted = buffer.finish(
                result: result,
                query: request.query,
                emit: emit,
                cache: { cache.insert(contentsOf: $0) }
            )
            if !emitted, Task.isCancelled {
                throw CancellationError()
            }
        } onCancel: {
            buffer.cancel()
        }
    }

    // MARK: Action

    public func action(item: JSONValue, action: String?) async throws -> PaletteActionResult {
        let runtime = await deps.searchRuntime()
        guard let resolved = await resolveItem(item, runtime: runtime) else {
            let label = item.stringValue ?? item["id"]?.stringValue ?? item.compactJSONString
            return PaletteActionResult(ok: false, message: "Unknown item '\(label)'")
        }
        let panelActions = await resolvedPanelActions(for: resolved)
        let chosen: PaletteAction
        if let actionID = action {
            guard let match = resolved.actions.first(where: { $0.id == actionID })
                ?? panelActions.first(where: { $0.id == actionID }) else {
                return PaletteActionResult(
                    ok: false,
                    message: "Unknown action '\(actionID)' for item '\(resolved.stableID)'"
                )
            }
            chosen = match
        } else {
            guard let primary = resolved.primaryAction else {
                if let trouble = resolved.trouble {
                    let detail = trouble.detail.flatMap { $0.isEmpty ? nil : $0 } ?? trouble.title
                    return PaletteActionResult(ok: false, message: "This row needs attention: \(detail)")
                }
                return PaletteActionResult(ok: false, message: resolved.noActionHint)
            }
            chosen = primary
        }

        guard Self.isAllowedSocketAction(chosen) else {
            return PaletteActionResult(
                ok: false,
                message: "Action '\(chosen.id)' is not available over the socket"
            )
        }

        do {
            return try await deps.executeAction(resolved, chosen)
        } catch is CancellationError {
            return PaletteActionResult(ok: false, message: "Cancelled")
        } catch let error as ProviderError where error == .cancelled {
            return PaletteActionResult(ok: false, message: error.errorDescription ?? "Cancelled")
        } catch let error as JSONRPCError {
            return PaletteActionResult(ok: false, message: error.message)
        } catch {
            return PaletteActionResult(ok: false, message: error.localizedDescription)
        }
    }

    /// Resolves request-supplied item input only against host-known state.
    /// Caller-supplied row objects may name a stable id but their actions and
    /// other fields are never trusted or executed.
    private func resolveItem(_ raw: JSONValue, runtime: PaletteSearchRuntime?) async -> PaletteItem? {
        switch raw {
        case .string(let stableID):
            if let cached = cache.item(for: stableID) { return cached }
            return await panelItem(stableID: stableID)
        case .object:
            var cached: PaletteItem?
            if let rawID = raw["id"]?.stringValue {
                cached = cache.item(for: rawID)
            }
            if cached == nil {
                let known = runtime?.registry.providers.map(\.descriptor.id) ?? []
                if let stableID = PaletteSocketRowCodec.stableID(from: raw, knownProviderIDs: known) {
                    cached = cache.item(for: stableID)
                    if cached == nil {
                        cached = await panelItem(stableID: stableID)
                    }
                }
            }
            return cached
        default:
            return nil
        }
    }

    private static let shellCustomActionIDs: Set<String> = [
        "run", "cmd-run-panel", "term-open", "term-here", "connect-panel",
    ]

    private static func isAllowedSocketAction(_ action: PaletteAction) -> Bool {
        switch action.kind {
        case .run:
            return false
        case .openPathWith:
            return action.value.object?["create"] != "true"
        case .custom:
            return !shellCustomActionIDs.contains(action.id)
        default:
            return true
        }
    }

    private func panelItem(stableID: String) async -> PaletteItem? {
        let items = await deps.panelItems()
        return items.first { $0.stableID == stableID }
    }

    private func resolvedPanelActions(for item: PaletteItem) async -> [PaletteAction] {
        if let panelActions = deps.panelActions {
            return await panelActions(item)
        }
        var actions = item.actions
        let pinID = item.providerID == "pins" ? "unpin-item" : "pin-item"
        if !actions.contains(where: { $0.id == "pin-item" || $0.id == "unpin-item" }) {
            actions.append(PaletteAction(
                id: pinID,
                title: pinID == "pin-item" ? "Pin to Palette" : "Unpin from Palette",
                kind: .custom,
                value: .text(item.stableID)
            ))
        }
        return actions
    }

    // MARK: Plugins

    public func pluginsList() async throws -> PalettePluginsListResponse {
        let infos = await deps.pluginInfos().sorted { $0.id < $1.id }
        let configuration = await deps.pluginConfiguration()
        let disabled = Set(configuration.disabled.map { $0.lowercased() })
        var pluginRows: [JSONValue] = []
        for info in infos {
            let key = info.id.lowercased()
            let enabled = !disabled.contains(key)
            let decisions = await deps.pluginDecisions(info.id, info.version ?? "")
            var decisionObject: [String: JSONValue] = [:]
            for permission in decisions.keys.sorted() {
                if let decision = decisions[permission] {
                    decisionObject[permission] = .string(decision.rawValue)
                }
            }
            var row: [String: JSONValue] = [
                "id": .string(info.id),
                "name": .string(info.name),
                "version": .string(info.version ?? ""),
                "enabled": .bool(enabled),
                "status": .string(enabled ? info.status.label : PluginStatus.disabled.label),
                "bundled": .bool(info.isBundled),
                "directory": .string(info.directory.path),
                "triggers": .array(info.triggers.map { .string($0) }),
                "capabilities": .array(info.capabilities.map { .string($0) }),
                "permissions": .array(info.permissions.map { .string($0) }),
                "permissionDecisions": .object(decisionObject),
                "priority": .int(info.priority),
                "diagnostics": .array(info.diagnostics.map { .string($0) }),
            ]
            if let pin = configuration.pin.first(where: { $0.key.lowercased() == key })?.value {
                row["pin"] = .string(pin)
            }
            pluginRows.append(.object(row))
        }
        let diagnostics = await deps.pluginDiagnostics()
        let diagnosticRows: [JSONValue] = diagnostics.map { diagnostic in
            .object([
                "level": .string(diagnostic.level.rawValue),
                "source": .string(diagnostic.source ?? "palette"),
                "message": .string(diagnostic.message),
            ])
        }
        return PalettePluginsListResponse(plugins: pluginRows, diagnostics: diagnosticRows)
    }

    public func pluginsEnable(id: String) async throws -> PalettePluginMutationResponse {
        try await mutatePlugin(id: id, enable: true)
    }

    public func pluginsDisable(id: String) async throws -> PalettePluginMutationResponse {
        try await mutatePlugin(id: id, enable: false)
    }

    private func mutatePlugin(id: String, enable: Bool) async throws -> PalettePluginMutationResponse {
        let infos = await deps.pluginInfos()
        guard let info = infos.first(where: { $0.id.lowercased() == id.lowercased() }) else {
            return PalettePluginMutationResponse(ok: false, message: "Unknown plugin '\(id)'")
        }
        if enable {
            return try await deps.enablePlugin(info.id)
        }
        return try await deps.disablePlugin(info.id)
    }

    public func pluginsValidate(path: String?) async throws -> PalettePluginValidationResponse {
        let defaultDirectory = await deps.pluginsDirectory()
        switch PaletteCLI.resolvePluginDirectories(path, defaultDirectory: defaultDirectory) {
        case .failure(let diagnostic):
            return PalettePluginValidationResponse(diagnostics: [Self.diagnosticRow(diagnostic)])
        case .pluginDirectories(let directories):
            var rows: [JSONValue] = []
            for directory in directories {
                let result = PluginManifestLoader.load(fromDirectory: directory)
                rows.append(contentsOf: result.diagnostics.map(Self.diagnosticRow))
            }
            return PalettePluginValidationResponse(diagnostics: rows)
        }
    }

    private static func diagnosticRow(_ diagnostic: PluginDiagnostic) -> JSONValue {
        var object: [String: JSONValue] = [
            "level": .string(diagnostic.level.rawValue),
            "source": .string(diagnostic.source),
            "message": .string(diagnostic.message),
        ]
        if let field = diagnostic.field, !field.isEmpty {
            object["field"] = .string(field)
        }
        return .object(object)
    }

    // MARK: Clipboard

    public func clipboardRead(kind: String?, concealedOk: Bool) async throws -> ClipboardReadResult {
        if let kind, kind != "text", kind != "image" {
            throw JSONRPCError(code: .invalidParams, message: "kind must be \"text\" or \"image\"")
        }
        return try await deps.readClipboard(kind, concealedOk)
    }

    public func clipboardWrite(
        text: String?,
        base64: String?,
        concealed: Bool,
        clearAfterMs: Int?
    ) async throws {
        guard (text != nil) != (base64 != nil) else {
            throw JSONRPCError(
                code: .invalidParams,
                message: "clipboard.write requires exactly one of text or base64"
            )
        }
        if let base64 {
            guard let data = Data(base64Encoded: base64), !data.isEmpty else {
                throw JSONRPCError(code: .invalidParams, message: "base64 must be valid base64 image data")
            }
        }
        if let clearAfterMs, clearAfterMs < 0 {
            throw JSONRPCError(code: .invalidParams, message: "clearAfterMs must be a non-negative integer")
        }
        try await deps.writeClipboard(text, base64, concealed, clearAfterMs)
    }

    // MARK: Theme

    public func themeCurrent() async throws -> String? {
        await deps.currentTheme()
    }

    public func themeList() async throws -> [String] {
        await deps.listThemes()
    }

    public func themeApply(id: String) async throws -> Bool {
        guard !id.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "theme.apply requires a non-empty theme id")
        }
        return await deps.applyTheme(id)
    }

    // MARK: Agent tools

    public func handleAgentMethod(
        _ method: String,
        params: JSONValue,
        client: PaletteClientInfo?
    ) async throws -> JSONValue {
        guard let handler = deps.agentMethodHandler else {
            throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
        }
        return try await handler(method, params, client)
    }

    // MARK: Helpers

    private func requireRuntime() async throws -> PaletteSearchRuntime {
        guard let runtime = await deps.searchRuntime() else {
            throw JSONRPCError(code: .internalError, message: "Palette search is not available")
        }
        return runtime
    }
}

// MARK: - Bounded item cache

/// Small LRU keyed by stable id so `action` can resolve a row returned by an
/// earlier `search` without re-running it.
private final class RowCache: @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var items: [String: PaletteItem] = [:]
    private var order: [String] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func insert(contentsOf newItems: [PaletteItem]) {
        guard !newItems.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for item in newItems {
            let key = item.stableID
            if items[key] != nil {
                order.removeAll { $0 == key }
            }
            items[key] = item
            order.append(key)
        }
        while order.count > limit {
            let evicted = order.removeFirst()
            items.removeValue(forKey: evicted)
        }
    }

    func item(for key: String) -> PaletteItem? {
        lock.lock()
        defer { lock.unlock() }
        guard let item = items[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return item
    }
}

// MARK: - Watch streaming state

private final class WatchBuffer: @unchecked Sendable {
    private let bound: Bool
    private let limit: Int?
    private let parsed: PaletteParsedQuery
    private let lock = NSLock()
    private var rows: [PaletteItem] = []
    private var finished = false
    private var cancelled = false

    init(bound: Bool, limit: Int?, parsed: PaletteParsedQuery) {
        self.bound = bound
        self.limit = limit
        self.parsed = parsed
    }

    func partialUpdate(
        _ update: RegistryPartialUpdate,
        query: String,
        emit: @escaping @Sendable (PaletteWatchUpdate) -> Void,
        cache: ([PaletteItem]) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !cancelled else { return }
        let merged = PaletteSearchPipeline.mergePartial(existing: rows, update: update, bound: bound)
        guard !merged.isEmpty else { return }
        rows = merged
        let visible = PaletteSearchPipeline.limitRows(merged, limit: limit)
        cache(visible)
        emit(PaletteWatchUpdate(
            items: PaletteSocketRowCodec.rows(visible),
            partial: true,
            parsed: parsed,
            query: query
        ))
    }

    @discardableResult
    func finish(
        result: PaletteSearchResult,
        query: String,
        emit: @escaping @Sendable (PaletteWatchUpdate) -> Void,
        cache: ([PaletteItem]) -> Void
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !cancelled else { return false }
        finished = true
        cache(result.items)
        emit(PaletteWatchUpdate(
            items: PaletteSocketRowCodec.rows(result.items),
            partial: false,
            parsed: result.parsedQuery,
            query: query
        ))
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
