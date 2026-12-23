import Foundation

// MARK: - Protocol constants

/// Client-facing Unix socket protocol (ARCHITECTURE-PLUGINS.md §8).
///
/// Framing and error codes are the same NDJSON JSON-RPC 2.0 contract as the
/// plugin wire protocol (§3.1, §3.6). `initialize` must be the first request;
/// anything else is answered with `-32006`.
public enum PaletteSocketProtocol {
    public static let version = 1
    public static let defaultClientName = "palette-cli"
    public static let defaultClientVersion = "1.0"
    public static let notRunningMessage = "Palette is not running"
    /// Longer socket timeout for agent mutations that may show a consent alert
    /// and wait for a human response.
    public static let agentApprovalTimeout: TimeInterval = 120
    public static let agentApprovalMethods: Set<String> = [
        snippetsSaveMethod, snippetsDeleteMethod,
        bookmarksAddMethod, bookmarksRemoveMethod,
        webappsAddMethod, webappsRemoveMethod,
        cronRunMethod, cronEnableMethod, cronDisableMethod, cronRemoveMethod,
    ]

    /// Request: query, limit?, bound?; result: `{items, parsed{scope, text}}`.
    public static let searchMethod = "search"
    /// Request: query, limit?, bound?; result: `{ok, watchId}` followed by
    /// `search` notifications on the same connection until `cancel`.
    public static let watchMethod = "watch"
    /// Notification or request: watchId or id. Stops the matching watch.
    public static let cancelMethod = "cancel"
    /// Notification method carrying watch updates.
    public static let searchNotificationMethod = "search"
    public static let initializeMethod = "initialize"
    public static let actionMethod = "action"
    public static let pluginsListMethod = "plugins.list"
    public static let pluginsEnableMethod = "plugins.enable"
    public static let pluginsDisableMethod = "plugins.disable"
    public static let pluginsValidateMethod = "plugins.validate"
    public static let clipboardReadMethod = "clipboard.read"
    public static let clipboardWriteMethod = "clipboard.write"
    public static let themeCurrentMethod = "theme.current"
    public static let themeListMethod = "theme.list"
    public static let themeApplyMethod = "theme.apply"
    public static let snippetsListMethod = "snippets.list"
    public static let snippetsGetMethod = "snippets.get"
    public static let snippetsSaveMethod = "snippets.save"
    public static let snippetsDeleteMethod = "snippets.delete"
    public static let bookmarksListMethod = "bookmarks.list"
    public static let bookmarksAddMethod = "bookmarks.add"
    public static let bookmarksRemoveMethod = "bookmarks.remove"
    public static let webappsListMethod = "webapps.list"
    public static let webappsAddMethod = "webapps.add"
    public static let webappsRemoveMethod = "webapps.remove"
    public static let cronListMethod = "cron.list"
    public static let cronRunMethod = "cron.run"
    public static let cronEnableMethod = "cron.enable"
    public static let cronDisableMethod = "cron.disable"
    public static let cronRemoveMethod = "cron.remove"
    public static let agentListMethod = "agent.list"
    public static let agentAuditMethod = "agent.audit"
}

public enum PaletteJSON {
    /// Compact single-line JSON used for socket notifications, CLI output and
    /// MCP text content.
    public static func string(_ value: JSONValue, sortedKeys: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = sortedKeys ? [.withoutEscapingSlashes, .sortedKeys] : [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }
}

public extension JSONValue {
    var compactJSONString: String { PaletteJSON.string(self) }
}

public extension JSONRPCError {
    var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "code": .int(code),
            "message": .string(message),
        ]
        if let data {
            object["data"] = data
        }
        return .object(object)
    }

    init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let code = object["code"]?.intValue,
              let message = object["message"]?.stringValue else {
            return nil
        }
        self.init(code: code, message: message, data: object["data"])
    }
}

// MARK: - Wire payloads

public struct PaletteClientInfo: Equatable, Sendable {
    public var name: String
    public var version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }

    public static let paletteCLI = PaletteClientInfo(
        name: PaletteSocketProtocol.defaultClientName,
        version: PaletteSocketProtocol.defaultClientVersion
    )

    public var jsonValue: JSONValue {
        .object(["name": .string(name), "version": .string(version)])
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let name = object["name"]?.stringValue,
              let version = object["version"]?.stringValue else {
            return nil
        }
        self.name = name
        self.version = version
    }
}

public struct PaletteSocketInitializeResult: Equatable, Sendable {
    public var protocolVersion: Int
    public var version: String
    public var capabilities: [String]

    public init(
        protocolVersion: Int = PaletteSocketProtocol.version,
        version: String,
        capabilities: [String] = []
    ) {
        self.protocolVersion = protocolVersion
        self.version = version
        self.capabilities = capabilities
    }

    public var jsonValue: JSONValue {
        .object([
            "protocol": .int(protocolVersion),
            "version": .string(version),
            "capabilities": .array(capabilities.map { .string($0) }),
        ])
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let protocolVersion = object["protocol"]?.intValue,
              let version = object["version"]?.stringValue else {
            return nil
        }
        let rawCapabilities = object["capabilities"]?.arrayValue ?? []
        let capabilities = rawCapabilities.compactMap(\.stringValue)
        self.init(protocolVersion: protocolVersion, version: version, capabilities: capabilities)
    }
}

public struct PaletteSearchRequest: Equatable, Sendable {
    public var query: String
    public var limit: Int?
    public var bound: String?

    public init(query: String, limit: Int? = nil, bound: String? = nil) {
        self.query = query
        self.limit = limit
        self.bound = bound
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["query": .string(query)]
        if let limit {
            object["limit"] = .int(limit)
        }
        if let bound {
            object["bound"] = .string(bound)
        }
        return .object(object)
    }
}

public struct PaletteParsedQuery: Equatable, Sendable {
    public var scope: String
    public var text: String

    public init(scope: String, text: String) {
        self.scope = scope
        self.text = text
    }

    public var jsonValue: JSONValue {
        .object(["scope": .string(scope), "text": .string(text)])
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let scope = object["scope"]?.stringValue,
              let text = object["text"]?.stringValue else {
            return nil
        }
        self.init(scope: scope, text: text)
    }
}

public struct PaletteSearchResponse: Equatable, Sendable {
    public var items: [JSONValue]
    public var parsed: PaletteParsedQuery

    public init(items: [JSONValue], parsed: PaletteParsedQuery) {
        self.items = items
        self.parsed = parsed
    }

    public var jsonValue: JSONValue {
        .object(["items": .array(items), "parsed": parsed.jsonValue])
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let items = object["items"]?.arrayValue,
              let rawParsed = object["parsed"],
              let parsed = PaletteParsedQuery(jsonValue: rawParsed) else {
            return nil
        }
        self.init(items: items, parsed: parsed)
    }
}

/// Payload of a `search` notification sent for a `watch` subscription.
public struct PaletteWatchUpdate: Equatable, Sendable {
    public var watchId: String
    public var items: [JSONValue]
    public var partial: Bool
    public var parsed: PaletteParsedQuery?
    public var error: JSONRPCError?
    public var query: String?

    public init(
        watchId: String = "",
        items: [JSONValue] = [],
        partial: Bool = true,
        parsed: PaletteParsedQuery? = nil,
        error: JSONRPCError? = nil,
        query: String? = nil
    ) {
        self.watchId = watchId
        self.items = items
        self.partial = partial
        self.parsed = parsed
        self.error = error
        self.query = query
    }

    public var isFinal: Bool { !partial || error != nil }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "watchId": .string(watchId),
            "items": .array(items),
            "partial": .bool(partial),
        ]
        if let parsed {
            object["parsed"] = parsed.jsonValue
        }
        if let error {
            object["error"] = error.jsonValue
        }
        if let query {
            object["query"] = .string(query)
        }
        return .object(object)
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue else { return nil }
        let watchId = object["watchId"]?.stringValue ?? ""
        let items = object["items"]?.arrayValue ?? []
        let partial = object["partial"]?.boolValue ?? false
        let parsed = object["parsed"].flatMap { PaletteParsedQuery(jsonValue: $0) }
        let error = object["error"].flatMap { JSONRPCError(jsonValue: $0) }
        let query = object["query"]?.stringValue
        self.init(watchId: watchId, items: items, partial: partial, parsed: parsed, error: error, query: query)
    }
}

public struct PaletteActionResult: Equatable, Sendable {
    public var ok: Bool
    public var message: String?

    public init(ok: Bool, message: String? = nil) {
        self.ok = ok
        self.message = message
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["ok": .bool(ok)]
        if let message {
            object["message"] = .string(message)
        }
        return .object(object)
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let ok = object["ok"]?.boolValue else {
            return nil
        }
        self.init(ok: ok, message: object["message"]?.stringValue)
    }
}

public struct PalettePluginsListResponse: Equatable, Sendable {
    public var plugins: [JSONValue]
    public var diagnostics: [JSONValue]

    public init(plugins: [JSONValue], diagnostics: [JSONValue] = []) {
        self.plugins = plugins
        self.diagnostics = diagnostics
    }

    public var jsonValue: JSONValue {
        .object([
            "plugins": .array(plugins),
            "diagnostics": .array(diagnostics),
        ])
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue else { return nil }
        self.init(
            plugins: object["plugins"]?.arrayValue ?? [],
            diagnostics: object["diagnostics"]?.arrayValue ?? []
        )
    }
}

public struct PalettePluginMutationResponse: Equatable, Sendable {
    public var ok: Bool
    public var message: String?
    public var plugins: [JSONValue]?
    public var diagnostics: [JSONValue]?

    public init(
        ok: Bool = true,
        message: String? = nil,
        plugins: [JSONValue]? = nil,
        diagnostics: [JSONValue]? = nil
    ) {
        self.ok = ok
        self.message = message
        self.plugins = plugins
        self.diagnostics = diagnostics
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["ok": .bool(ok)]
        if let message {
            object["message"] = .string(message)
        }
        if let plugins {
            object["plugins"] = .array(plugins)
        }
        if let diagnostics {
            object["diagnostics"] = .array(diagnostics)
        }
        return .object(object)
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let ok = object["ok"]?.boolValue else {
            return nil
        }
        self.init(
            ok: ok,
            message: object["message"]?.stringValue,
            plugins: object["plugins"]?.arrayValue,
            diagnostics: object["diagnostics"]?.arrayValue
        )
    }
}

public struct PalettePluginValidationResponse: Equatable, Sendable {
    public var diagnostics: [JSONValue]

    public init(diagnostics: [JSONValue]) {
        self.diagnostics = diagnostics
    }

    public var jsonValue: JSONValue {
        .object(["diagnostics": .array(diagnostics)])
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue else { return nil }
        self.init(diagnostics: object["diagnostics"]?.arrayValue ?? [])
    }
}

// MARK: - Backend

/// Host-side implementation of the socket methods (RFC §8).
///
/// The app supplies a backend backed by the kernel registry, `PluginHost`,
/// `HostBridge` clipboard calls and the theme engine. Tests supply a fake.
/// Returned rows/plugins/diagnostics are opaque `JSONValue`s so the protocol
/// layer does not depend on AppKit or runtime types.
public protocol PaletteSocketBackend: Sendable {
    /// Handshake. The result's `protocolVersion` is validated by the client.
    func initialize(client: PaletteClientInfo) async throws -> PaletteSocketInitializeResult

    func search(_ request: PaletteSearchRequest) async throws -> PaletteSearchResponse

    /// Stream rows for a watch. Call `emit` for partial updates and once with
    /// `partial: false` (optionally carrying `error`) to finish. The server
    /// cancels the surrounding task when the client sends `cancel` or
    /// disconnects; implementations should observe `Task.isCancelled` or
    /// throw `CancellationError`.
    func watch(_ request: PaletteSearchRequest, emit: @escaping @Sendable (PaletteWatchUpdate) -> Void) async throws

    /// `item` is either a stable item id string or a full row object.
    func action(item: JSONValue, action: String?) async throws -> PaletteActionResult

    func pluginsList() async throws -> PalettePluginsListResponse
    func pluginsEnable(id: String) async throws -> PalettePluginMutationResponse
    func pluginsDisable(id: String) async throws -> PalettePluginMutationResponse
    func pluginsValidate(path: String?) async throws -> PalettePluginValidationResponse

    /// `kind` is `text`, `image` or nil for the host default.
    func clipboardRead(kind: String?, concealedOk: Bool) async throws -> ClipboardReadResult
    func clipboardWrite(text: String?, base64: String?, concealed: Bool, clearAfterMs: Int?) async throws

    func themeCurrent() async throws -> String?
    func themeList() async throws -> [String]
    func themeApply(id: String) async throws -> Bool
}

/// Optional extension for backends that serve the agent tool methods
/// (`snippets.*`, `bookmarks.*`, `webapps.*`, `cron.*`, `agent.*`).
public protocol PaletteAgentSocketBackend: Sendable {
    func handleAgentMethod(
        _ method: String,
        params: JSONValue,
        client: PaletteClientInfo?
    ) async throws -> JSONValue
}
