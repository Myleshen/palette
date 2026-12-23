import Foundation
import PaletteCore

/// Per-request context for talking to the host and streaming correlated
/// notifications for the current request.
public final class PluginContext: @unchecked Sendable {
    private let connection: PluginConnection
    public let hostInfo: PluginHostInfo
    /// Envelope id used for the response frame.
    public let requestID: JSONRPCID
    /// Correlation id used by `search`/`action` notifications (usually the
    /// same as `requestID`).
    public let correlationID: JSONRPCID
    private let lock = NSLock()
    private var acknowledged = false
    private var responded = false

    init(connection: PluginConnection, hostInfo: PluginHostInfo, requestID: JSONRPCID, correlationID: JSONRPCID? = nil) {
        self.connection = connection
        self.hostInfo = hostInfo
        self.requestID = requestID
        self.correlationID = correlationID ?? requestID
    }

    // MARK: Host request services

    public func request(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try await connection.sendRequest(method: method, params: params)
    }

    /// Prompt the user. Returns nil when the prompt was cancelled.
    public func prompt(
        kind: String = "text",
        title: String,
        placeholder: String? = nil,
        validation: String? = nil
    ) async throws -> String? {
        var params: [String: JSONValue] = [
            "kind": .string(kind),
            "title": .string(title),
        ]
        if let placeholder { params["placeholder"] = .string(placeholder) }
        if let validation { params["validation"] = .string(validation) }
        let result = try await request("prompt", params: .object(params))
        if result.objectValue?["cancelled"]?.boolValue == true { return nil }
        return result.objectValue?["value"]?.stringValue
    }

    public func notify(_ message: String, level: String = "info") async throws {
        _ = try await request("notify", params: .object([
            "level": .string(level),
            "message": .string(message),
        ]))
    }

    public func confirm(
        title: String,
        message: String? = nil,
        confirmTitle: String? = nil,
        destructive: Bool = false
    ) async throws -> Bool {
        var params: [String: JSONValue] = ["title": .string(title)]
        if let message { params["message"] = .string(message) }
        if let confirmTitle { params["confirmTitle"] = .string(confirmTitle) }
        if destructive { params["destructive"] = .bool(true) }
        let result = try await request("confirm", params: .object(params))
        return result.objectValue?["confirmed"]?.boolValue ?? false
    }

    public func readClipboard(kind: String = "text", concealedOk: Bool = false) async throws -> JSONValue {
        try await request("readClipboard", params: .object([
            "kind": .string(kind),
            "concealedOk": .bool(concealedOk),
        ]))
    }

    public func writeClipboard(text: String, concealed: Bool = false, clearAfterMs: Int? = nil) async throws {
        var params: [String: JSONValue] = [
            "text": .string(text),
            "concealed": .bool(concealed),
        ]
        if let clearAfterMs { params["clearAfterMs"] = .int(clearAfterMs) }
        _ = try await request("writeClipboard", params: .object(params))
    }

    public func openTerminal(command: [String], cwd: String? = nil, title: String? = nil) async throws -> Bool {
        var params: [String: JSONValue] = [
            "command": .array(command.map { .string($0) }),
        ]
        if let cwd { params["cwd"] = .string(cwd) }
        if let title { params["title"] = .string(title) }
        let result = try await request("openTerminal", params: .object(params))
        return result.objectValue?["ok"]?.boolValue ?? false
    }

    public func secret(op: String, key: String, value: String? = nil) async throws -> String? {
        var params: [String: JSONValue] = ["op": .string(op), "key": .string(key)]
        if let value { params["value"] = .string(value) }
        let result = try await request("secret", params: .object(params))
        return result.objectValue?["value"]?.stringValue
    }

    public func health(state: String = "ready") async throws -> JSONValue {
        try await request("health", params: .object(["state": .string(state)]))
    }

    public func theme(op: String = "current") async throws -> JSONValue {
        try await request("theme", params: .object(["op": .string(op)]))
    }

    /// Open a path with the host's default handler.
    public func openPath(_ path: String) async throws -> Bool {
        let result = try await request("openPath", params: .object(["path": .string(path)]))
        return result.objectValue?["ok"]?.boolValue ?? false
    }

    /// Reveal a path in the host's file manager.
    public func revealPath(_ path: String) async throws -> Bool {
        let result = try await request("revealPath", params: .object(["path": .string(path)]))
        return result.objectValue?["ok"]?.boolValue ?? false
    }

    /// Show the host's native file picker. Returns nil when cancelled or when
    /// the host has no picker. Extensions are matched without leading dots.
    public func pickFiles(
        title: String = "Choose Files",
        multiple: Bool = false,
        extensions: [String] = []
    ) async throws -> [String]? {
        let result = try await request("pickFiles", params: .object([
            "title": .string(title),
            "multiple": .bool(multiple),
            "extensions": .array(extensions.map { .string($0) }),
        ]))
        if result.objectValue?["cancelled"]?.boolValue == true { return nil }
        let paths = (result.objectValue?["paths"]?.arrayValue ?? []).compactMap(\.stringValue)
        return paths.isEmpty ? nil : paths
    }

    /// Show the host's native folder chooser. Returns nil when cancelled.
    public func pickDirectory(title: String = "Choose Folder") async throws -> String? {
        let result = try await request("pickDirectory", params: .object(["title": .string(title)]))
        if result.objectValue?["cancelled"]?.boolValue == true { return nil }
        guard let path = result.objectValue?["path"]?.stringValue, !path.isEmpty else { return nil }
        return path
    }

    // MARK: Capture host services

    /// Capture engine state: delay, palette visibility, directory and recording status.
    public func captureState() async throws -> CaptureHostState? {
        let result = try await request("capture", params: .object(["op": .string("state")]))
        return CaptureHostState(jsonValue: result)
    }

    /// Starts a kernel capture. `mode` is `screen`, `region`, `window` or
    /// `recording` (which opens the recording options panel).
    public func beginCapture(mode: String, annotate: Bool = false) async throws -> Bool {
        let result = try await request("capture", params: .object([
            "op": .string("begin"),
            "mode": .string(mode),
            "annotate": .bool(annotate),
        ]))
        return result.objectValue?["ok"]?.boolValue ?? false
    }

    /// Stops the active recording and returns the saved file path, when one exists.
    public func stopRecording() async throws -> String? {
        let result = try await request("capture", params: .object(["op": .string("stop")]))
        return result.objectValue?["path"]?.stringValue
    }

    /// OCRs the last screenshot on the host and returns the status message.
    public func recognizeLastScreenshot(openLink: Bool = false) async throws -> String? {
        let result = try await request("capture", params: .object([
            "op": .string("recognize"),
            "openLink": .bool(openLink),
        ]))
        return result.objectValue?["message"]?.stringValue
    }

    public func log(_ message: String, level: String = "info") {
        connection.sendNotification(method: "log", params: .object([
            "level": .string(level),
            "message": .string(message),
        ]))
    }

    // MARK: Correlated notifications

    /// Send rows for the current search request. The final frame sets
    /// `partial: false`; an `error` ends the stream with a failure.
    public func sendSearch(rows: [PluginRow], partial: Bool, error: JSONRPCError? = nil) {
        var params: [String: JSONValue] = [
            "id": correlationID.jsonValue,
            "items": .array(rows.map(\.jsonValue)),
            "partial": .bool(partial),
        ]
        if let error {
            params["error"] = .object([
                "code": .int(error.code),
                "message": .string(error.message),
            ])
        }
        connection.sendNotification(method: "search", params: .object(params))
    }

    /// Acknowledge a streaming search with `{items: [], partial: true}`. Call
    /// this before sending search notifications, then return `.acknowledged`.
    public func acknowledgeSearchStreaming() {
        lock.lock()
        let already = acknowledged || responded
        acknowledged = true
        responded = true
        lock.unlock()
        guard !already else { return }
        connection.sendResponse(id: requestID, result: .object([
            "items": .array([]),
            "partial": .bool(true),
        ]))
    }

    /// Send an `action` progress notification for the current invoke/search.
    public func sendAction(state: String, message: String? = nil) {
        var params: [String: JSONValue] = [
            "id": correlationID.jsonValue,
            "state": .string(state),
        ]
        if let message { params["message"] = .string(message) }
        connection.sendNotification(method: "action", params: .object(params))
    }

    func isSearchAcknowledged() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return acknowledged
    }

    func markResponded() {
        lock.lock()
        responded = true
        lock.unlock()
    }

    func hasResponded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return responded
    }
}

// MARK: - Handlers

/// Handler for a capability operation method such as `snippets.list` or
/// `theme.current`.
public typealias PluginCapabilityHandler = @Sendable (JSONValue?, PluginContext) async throws -> JSONValue

public struct PluginHandlers: Sendable {
    public var onInitialize: @Sendable (PluginHostInfo) async -> Void
    /// Called with the full settings map on initialize and again whenever a
    /// `reload` carries updated settings, so live config changes apply without
    /// restarting the process.
    public var onSettings: @Sendable (PluginHostInfo) async -> Void
    public var onSearch: @Sendable (PluginSearchRequest, PluginContext) async throws -> PluginSearchOutcome
    public var onInvoke: @Sendable (PluginInvokeRequest, PluginContext) async throws -> PluginInvokeResult
    public var onRequest: @Sendable (String, JSONValue?, PluginContext) async throws -> JSONValue
    /// Registered capability-operation handlers keyed by method name. Checked
    /// before `onRequest`, so existing single-dispatch plugins keep working.
    public var capabilityHandlers: [String: PluginCapabilityHandler]
    public var onReload: @Sendable (String) async -> Void
    public var onCancel: @Sendable (String) async -> Void
    public var onClose: @Sendable () async -> Void

    public init(
        onInitialize: @escaping @Sendable (PluginHostInfo) async -> Void = { _ in },
        onSettings: @escaping @Sendable (PluginHostInfo) async -> Void = { _ in },
        onSearch: @escaping @Sendable (PluginSearchRequest, PluginContext) async throws -> PluginSearchOutcome = { _, _ in .rows([]) },
        onInvoke: @escaping @Sendable (PluginInvokeRequest, PluginContext) async throws -> PluginInvokeResult = { _, _ in PluginInvokeResult() },
        onRequest: @escaping @Sendable (String, JSONValue?, PluginContext) async throws -> JSONValue = { method, _, _ in
            throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
        },
        capabilityHandlers: [String: PluginCapabilityHandler] = [:],
        onReload: @escaping @Sendable (String) async -> Void = { _ in },
        onCancel: @escaping @Sendable (String) async -> Void = { _ in },
        onClose: @escaping @Sendable () async -> Void = {}
    ) {
        self.onInitialize = onInitialize
        self.onSettings = onSettings
        self.onSearch = onSearch
        self.onInvoke = onInvoke
        self.onRequest = onRequest
        self.capabilityHandlers = capabilityHandlers
        self.onReload = onReload
        self.onCancel = onCancel
        self.onClose = onClose
    }
}
