import Darwin
import Foundation

// MARK: - Public API

public struct PluginTestOptions: Sendable {
    public var pluginDirectory: URL
    public var query: String
    public var actionID: String?
    public var allow: Set<String>
    public var timeout: TimeInterval
    /// Trigger to search; defaults to the manifest's first trigger.
    public var trigger: String?

    public init(
        pluginDirectory: URL,
        query: String = "test",
        actionID: String? = nil,
        allow: Set<String> = [],
        timeout: TimeInterval = 5,
        trigger: String? = nil
    ) {
        self.pluginDirectory = pluginDirectory
        self.query = query
        self.actionID = actionID
        self.allow = allow
        self.timeout = timeout
        self.trigger = trigger
    }
}

public struct PluginTestReport: Sendable {
    public var output: String
    public var rowCount: Int
    public var actionCount: Int
    public var initialized: Bool

    public init(output: String, rowCount: Int, actionCount: Int, initialized: Bool) {
        self.output = output
        self.rowCount = rowCount
        self.actionCount = actionCount
        self.initialized = initialized
    }
}

public enum PluginTesterError: Error, Equatable, LocalizedError, Sendable {
    case invalidDirectory(String)
    case manifestInvalid(String)
    case undeclaredPermissions(String)
    case launchFailed(String)
    case protocolError(String)
    case rpcError(String)
    case pluginExited(String)
    case timedOut(String)
    case invokeFailed(String)
    case outputTooLarge(String)
    case unknownTrigger(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDirectory(let message),
             .manifestInvalid(let message),
             .undeclaredPermissions(let message),
             .launchFailed(let message),
             .protocolError(let message),
             .rpcError(let message),
             .pluginExited(let message),
             .timedOut(let message),
             .invokeFailed(let message),
             .outputTooLarge(let message),
             .unknownTrigger(let message):
            return message
        }
    }
}

public enum PluginTester {
    private static let hostVersion = "3.4.1-test"
    private static let searchLimit = 20
    private static let listedRowLimit = 50
    private static let outputLineTitleLimit = 160
    private static let outputLineIDLimit = 120

    /// Spawns the plugin in an isolated temporary configuration directory,
    /// runs the initialize handshake, `search` and (optionally) `invoke`, and
    /// returns a human-readable summary. Never reads real config, secrets or
    /// `plugins.db`; host service requests are denied unless explicitly
    /// allowed and are answered with deterministic stubs when possible.
    public static func run(_ options: PluginTestOptions) throws -> PluginTestReport {
        let fm = FileManager.default
        let pluginDirectory = options.pluginDirectory.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: pluginDirectory.path, isDirectory: &isDirectory) else {
            throw PluginTesterError.invalidDirectory("Plugin directory not found: \(pluginDirectory.path)")
        }
        guard isDirectory.boolValue else {
            throw PluginTesterError.invalidDirectory("Plugin path is not a directory: \(pluginDirectory.path)")
        }

        let loadResult = PluginManifestLoader.load(fromDirectory: pluginDirectory)
        guard loadResult.isValid, let manifest = loadResult.manifest else {
            let errors = loadResult.diagnostics.filter { $0.level == .error }
            let diagnostics = (errors.isEmpty ? loadResult.diagnostics : errors).map(\.rendered)
            let detail = diagnostics.isEmpty ? "manifest validation failed" : diagnostics.joined(separator: "; ")
            throw PluginTesterError.manifestInvalid("Invalid plugin manifest: \(detail)")
        }

        if let requested = options.trigger, !requested.isEmpty {
            let available = manifest.triggers.map(\.trigger)
            guard available.contains(requested) else {
                let listed = available.isEmpty ? "none" : available.joined(separator: ", ")
                throw PluginTesterError.unknownTrigger(
                    "Plugin '\(manifest.id)' does not declare trigger '\(requested)' (declared: \(listed))"
                )
            }
        }

        var declaredPermissions: [String] = []
        for permission in manifest.permissions where !declaredPermissions.contains(permission) {
            declaredPermissions.append(permission)
        }
        let undeclared = options.allow.subtracting(declaredPermissions)
        if !undeclared.isEmpty {
            let names = undeclared.sorted().joined(separator: ", ")
            let declaredText = declaredPermissions.isEmpty ? "none" : declaredPermissions.joined(separator: ", ")
            throw PluginTesterError.undeclaredPermissions(
                "Plugin '\(manifest.id)' does not declare allowed permission(s): \(names) (declared: \(declaredText))"
            )
        }
        let grantedPermissions = declaredPermissions.filter { options.allow.contains($0) }

        let timeout = options.timeout.isFinite && options.timeout > 0 ? options.timeout : 5
        let deadline = Date().addingTimeInterval(timeout)

        let arguments = manifest.resolvedEntryArguments()
        guard let executable = arguments.first else {
            throw PluginTesterError.launchFailed("Plugin '\(manifest.id)' has no entry command")
        }

        let tempRoot = fm.temporaryDirectory.appendingPathComponent(
            ".palette-plugin-test-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        } catch {
            throw PluginTesterError.launchFailed(
                "Could not create temporary test directory: \(error.localizedDescription)"
            )
        }
        defer { try? fm.removeItem(at: tempRoot) }

        let configDirectory = tempRoot.appendingPathComponent("config", isDirectory: true)
        do {
            try fm.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        } catch {
            throw PluginTesterError.launchFailed(
                "Could not create temporary PALETTE_CONFIG_DIR: \(error.localizedDescription)"
            )
        }

        var environment = testEnvironment(manifest: manifest)
        environment["PALETTE_PLUGIN_ID"] = manifest.id
        environment["PALETTE_CONFIG_DIR"] = configDirectory.path

        let session = try PluginTestSession(
            pluginID: manifest.id,
            executable: executable,
            arguments: Array(arguments.dropFirst()),
            cwd: pluginDirectory,
            environment: environment,
            stderrPath: tempRoot.appendingPathComponent("stderr.log").path,
            timeout: timeout,
            deadline: deadline
        )
        defer { session.cleanup() }

        let grantedSet = Set(grantedPermissions)
        var initialized = false
        var rows: [PaletteItem] = []
        var invokeSummary: String?

        // 1. Wait for the plugin's initialize notification.
        var initializeNotificationFound = false
        while !initializeNotificationFound {
            let message = try session.nextMessage(stage: "initialize notification")
            switch message {
            case .notification(let notification):
                if notification.method == "initialize" {
                    guard let params = notification.params?.objectValue else {
                        throw PluginTesterError.protocolError(
                            "Plugin '\(manifest.id)' protocol error: initialize notification params must be an object"
                        )
                    }
                    let protocolVersion = params["protocol"]?.intValue ?? 0
                    guard protocolVersion == 1 else {
                        throw PluginTesterError.protocolError(
                            "Plugin '\(manifest.id)' protocol error: unsupported protocol version \(protocolVersion) in initialize"
                        )
                    }
                    initializeNotificationFound = true
                } else {
                    session.sendError(
                        id: nil,
                        error: JSONRPCError(code: .notReady, message: "not ready (no handshake yet)")
                    )
                }
            case .request(let request):
                session.sendError(
                    id: request.id,
                    error: JSONRPCError(code: .notReady, message: "not ready (no handshake yet)")
                )
            case .response:
                continue
            }
        }

        // 2. Send the host initialize request and wait for its response.
        let initializeID = "h1"
        let initializeRequest = JSONRPCRequest(
            id: .string(initializeID),
            method: "initialize",
            params: hostInitializeParams(
                manifest: manifest,
                granted: grantedPermissions
            )
        )
        session.send(.request(initializeRequest))
        var initializeDone = false
        while !initializeDone {
            let message = try session.nextMessage(stage: "initialize response")
            switch message {
            case .request(let request):
                session.sendError(
                    id: request.id,
                    error: JSONRPCError(code: .notReady, message: "not ready (no handshake yet)")
                )
            case .notification:
                continue
            case .response(let response):
                guard response.id == JSONRPCID.string(initializeID) else { continue }
                if let error = response.error {
                    throw PluginTesterError.rpcError(
                        "Plugin '\(manifest.id)' initialize failed: error \(error.code): \(error.message)"
                    )
                }
                guard let result = response.result?.objectValue else {
                    throw PluginTesterError.protocolError(
                        "Plugin '\(manifest.id)' protocol error: initialize response must carry an object result"
                    )
                }
                if let protocolVersion = result["protocol"]?.intValue, protocolVersion != 1 {
                    throw PluginTesterError.rpcError(
                        "Plugin '\(manifest.id)' initialize failed: unsupported protocol \(protocolVersion) (expected 1)"
                    )
                }
                if result["ok"]?.boolValue == false {
                    let message = result["message"]?.stringValue ?? "initialize refused"
                    throw PluginTesterError.rpcError("Plugin '\(manifest.id)' initialize failed: \(message)")
                }
                initializeDone = true
            }
        }
        initialized = true

        // 3. Search.
        let searchID = "h2"
        let searchTrigger = options.trigger ?? manifest.triggers.first?.trigger ?? ""
        var hints: [String: JSONValue] = [
            "trigger": .string(searchTrigger),
            "bound": .bool(true),
        ]
        if let capability = manifest.capability(forTrigger: searchTrigger)
            ?? (searchTrigger.isEmpty ? manifest.capabilities.first : nil) {
            hints["capability"] = .string(capability)
        }
        let searchRequest = JSONRPCRequest(
            id: .string(searchID),
            method: "search",
            params: .object([
                "id": .string(searchID),
                "query": .string(options.query),
                "hints": .object(hints),
                "limit": .int(searchLimit),
            ])
        )
        session.send(.request(searchRequest))
        var searchDone = false
        while !searchDone {
            let message = try session.nextMessage(stage: "search")
            switch message {
            case .request(let request):
                session.send(.response(hostResponse(
                    to: request,
                    manifest: manifest,
                    declaredPermissions: declaredPermissions,
                    granted: grantedSet
                )))
            case .response(let response):
                guard response.id == JSONRPCID.string(searchID) else { continue }
                if let error = response.error {
                    throw PluginTesterError.rpcError(
                        "Plugin '\(manifest.id)' search failed: error \(error.code): \(error.message)"
                    )
                }
                guard let result = response.result?.objectValue else {
                    throw PluginTesterError.protocolError(
                        "Plugin '\(manifest.id)' protocol error: search response must carry an object result"
                    )
                }
                let incoming = PluginRowCodec.items(
                    from: result["items"],
                    providerID: manifest.id,
                    providerName: manifest.name
                )
                rows = mergeRows(rows, incoming)
                if result["partial"]?.boolValue != true {
                    searchDone = true
                }
            case .notification(let notification):
                guard notification.method == "search" else { continue }
                guard let params = notification.params?.objectValue,
                      let rawID = params["id"],
                      let requestID = JSONRPCID(jsonValue: rawID),
                      requestID == JSONRPCID.string(searchID) else { continue }
                if let rawError = params["error"]?.objectValue {
                    let code = rawError["code"]?.intValue ?? JSONRPCErrorCode.internalError.rawValue
                    let errorMessage = rawError["message"]?.stringValue ?? "Plugin search failed"
                    throw PluginTesterError.rpcError(
                        "Plugin '\(manifest.id)' search failed: error \(code): \(errorMessage)"
                    )
                }
                let incoming = PluginRowCodec.items(
                    from: params["items"],
                    providerID: manifest.id,
                    providerName: manifest.name
                )
                rows = mergeRows(rows, incoming)
                if params["partial"]?.boolValue != true {
                    searchDone = true
                }
            }
        }

        let actionCount = rows.reduce(0) { $0 + $1.actions.count }

        // 4. Optional invoke.
        if let actionID = options.actionID {
            let invokeID = "h3"
            var matchedItem: PaletteItem?
            var matchedAction: PaletteAction?
            for row in rows {
                if let action = row.actions.first(where: { $0.id == actionID }) {
                    matchedItem = row
                    matchedAction = action
                    break
                }
            }
            let item = matchedItem ?? rows.first
            var itemObject: [String: JSONValue] = [
                "id": .string(item?.id ?? ""),
                "title": .string(item?.title ?? ""),
                "subtitle": .string(item?.subtitle ?? ""),
            ]
            if let payload = item?.payload {
                itemObject["payload"] = payload
            }
            let actionObject: JSONValue = .object([
                "id": .string(actionID),
                "kind": .string(matchedAction?.kind.rawValue ?? ActionKind.custom.rawValue),
                "value": matchedAction.map { PluginRowCodec.actionValueJSON($0.value) } ?? .null,
            ])
            let invokeRequest = JSONRPCRequest(
                id: .string(invokeID),
                method: "invoke",
                params: .object([
                    "id": .string(invokeID),
                    "action": actionObject,
                    "item": .object(itemObject),
                ])
            )
            session.send(.request(invokeRequest))
            var invokeDone = false
            while !invokeDone {
                let message = try session.nextMessage(stage: "invoke")
                switch message {
                case .request(let request):
                    session.send(.response(hostResponse(
                        to: request,
                        manifest: manifest,
                        declaredPermissions: declaredPermissions,
                        granted: grantedSet
                    )))
                case .notification:
                    continue
                case .response(let response):
                    guard response.id == JSONRPCID.string(invokeID) else { continue }
                    if let error = response.error {
                        throw PluginTesterError.rpcError(
                            "Plugin '\(manifest.id)' invoke '\(actionID)' failed: error \(error.code): \(error.message)"
                        )
                    }
                    let result = response.result?.objectValue ?? [:]
                    let ok = result["ok"]?.boolValue ?? true
                    let invokeMessage = result["message"]?.stringValue
                    guard ok else {
                        let detail = (invokeMessage?.isEmpty == false ? invokeMessage : nil) ?? "ok=false"
                        throw PluginTesterError.invokeFailed(
                            "Plugin '\(manifest.id)' invoke '\(actionID)' failed: \(detail)"
                        )
                    }
                    if let invokeMessage, !invokeMessage.isEmpty {
                        invokeSummary = "ok - \(invokeMessage)"
                    } else {
                        invokeSummary = "ok"
                    }
                    invokeDone = true
                }
            }
        }

        session.finish()

        var lines: [String] = []
        lines.append("Plugin: \(singleLine(manifest.id, limit: outputLineIDLimit)) \(singleLine(manifest.version, limit: 40)) (\(singleLine(manifest.name, limit: outputLineTitleLimit)))")
        lines.append("Permissions declared: \(permissionsText(declaredPermissions))")
        lines.append("Permissions granted: \(permissionsText(grantedPermissions))")
        lines.append("Initialize: ok")
        let queryText = singleLine(options.query, limit: 80)
        lines.append(
            "Search \"\(queryText)\": \(rows.count) \(rows.count == 1 ? "row" : "rows"), \(actionCount) \(actionCount == 1 ? "action" : "actions")"
        )
        for row in rows.prefix(listedRowLimit) {
            var line = "  - \(singleLine(row.id, limit: outputLineIDLimit)): \(singleLine(row.title, limit: outputLineTitleLimit))"
            if !row.actions.isEmpty {
                let actionIDs = row.actions.prefix(8).map { singleLine($0.id, limit: 40) }.joined(separator: ", ")
                line += " [actions: \(actionIDs)\(row.actions.count > 8 ? ", ..." : "")]"
            }
            lines.append(line)
        }
        if rows.count > listedRowLimit {
            lines.append("  ... and \(rows.count - listedRowLimit) more \(rows.count - listedRowLimit == 1 ? "row" : "rows")")
        }
        if let actionID = options.actionID {
            lines.append(
                "Invoke \"\(singleLine(actionID, limit: 80))\": \(singleLine(invokeSummary ?? "ok", limit: 300))"
            )
        } else {
            lines.append("Invoke: not requested")
        }

        return PluginTestReport(
            output: lines.joined(separator: "\n"),
            rowCount: rows.count,
            actionCount: actionCount,
            initialized: initialized
        )
    }

    // MARK: - Environment

    private static func testEnvironment(manifest: PluginManifest) -> [String: String] {
        var environment = ProcessRunner.sanitizedEnvironment(ProcessInfo.processInfo.environment)
        let secretMarkers = [
            "SECRET", "TOKEN", "PASSWORD", "PASSWD", "API_KEY", "APIKEY",
            "PRIVATE_KEY", "CREDENTIAL", "ACCESS_KEY", "SESSION_KEY",
        ]
        for key in environment.keys {
            let upper = key.uppercased()
            if upper.hasPrefix("PALETTE_") || secretMarkers.contains(where: { upper.contains($0) }) {
                environment.removeValue(forKey: key)
            }
        }
        // Never inject real secrets from [env]; the plugin should behave as if
        // no secret has been configured for this test session.
        for key in manifest.env.keys {
            environment.removeValue(forKey: key)
        }
        return environment
    }

    // MARK: - Protocol parameters and host stubs

    private static func hostInitializeParams(manifest: PluginManifest, granted: [String]) -> JSONValue {
        var settings: [String: JSONValue] = [:]
        for (name, definition) in manifest.settingsSchema {
            if let value = definition.defaultValue {
                settings[name] = value
            }
        }
        let triggers: [JSONValue] = manifest.triggers.map { trigger in
            .object([
                "trigger": .string(trigger.trigger),
                "capability": .string(trigger.capability),
            ])
        }
        return .object([
            "protocol": .int(1),
            "host": .object(["version": .string(hostVersion)]),
            "granted": .array(granted.map { .string($0) }),
            "capabilities": .array(manifest.capabilities.map { .string($0) }),
            "triggers": .array(triggers),
            "settings": .object(settings),
        ])
    }

    private static let deniedMessage = "Permission not granted in test session"

    private static func hostResponse(
        to request: JSONRPCRequest,
        manifest: PluginManifest,
        declaredPermissions: [String],
        granted: Set<String>
    ) -> JSONRPCResponse {
        func failure(_ code: JSONRPCErrorCode, _ message: String) -> JSONRPCResponse {
            JSONRPCResponse(id: request.id, error: JSONRPCError(code: code, message: message))
        }
        func result(_ value: JSONValue) -> JSONRPCResponse {
            JSONRPCResponse(id: request.id, result: value)
        }
        func canUse(_ permission: String) -> Bool {
            declaredPermissions.contains(permission) && granted.contains(permission)
        }
        func denied() -> JSONRPCResponse {
            failure(.permissionDenied, deniedMessage)
        }
        func invalidParams(_ message: String) -> JSONRPCResponse {
            failure(.invalidParams, message)
        }
        func stubUnavailable(_ method: String) -> JSONRPCResponse {
            failure(.internalError, "test stub unavailable: \(method)")
        }

        let params = request.params?.objectValue ?? [:]
        let method = request.method

        switch method {
        case "health":
            guard let state = params["state"]?.stringValue, state == "ready" || state == "degraded" else {
                return invalidParams("health.state must be 'ready' or 'degraded'")
            }
            return result(.object([
                "ok": .bool(true),
                "panelOpen": .bool(false),
                "granted": .array(declaredPermissions.filter { granted.contains($0) }.map { .string($0) }),
            ]))

        case "log":
            return result(.object([:]))

        case "notify":
            guard canUse("notify") else { return denied() }
            guard params["message"]?.stringValue != nil else {
                return invalidParams("notify.message must be a string")
            }
            if let level = params["level"]?.stringValue, !["info", "warning", "error"].contains(level) {
                return invalidParams("notify.level must be info, warning or error")
            }
            return result(.object([:]))

        case "readClipboard":
            guard canUse("clipboard") else { return denied() }
            guard let kind = params["kind"]?.stringValue, kind == "text" || kind == "image" else {
                return invalidParams("readClipboard.kind must be text or image")
            }
            if kind == "text" {
                return result(.object(["text": .string(""), "concealed": .bool(false)]))
            }
            return result(.object(["base64": .string(""), "concealed": .bool(false)]))

        case "writeClipboard":
            guard canUse("clipboard") else { return denied() }
            let text = params["text"]?.stringValue
            let base64 = params["base64"]?.stringValue
            guard (text != nil) != (base64 != nil) else {
                return invalidParams("writeClipboard needs exactly one of text or base64")
            }
            if let base64, Data(base64Encoded: base64) == nil {
                return invalidParams("writeClipboard.base64 is not valid base64")
            }
            return result(.object([:]))

        case "prompt":
            guard let kind = params["kind"]?.stringValue, ["text", "secure_text", "confirm"].contains(kind) else {
                return invalidParams("prompt.kind must be text, secure_text or confirm")
            }
            guard params["title"]?.stringValue != nil else {
                return invalidParams("prompt.title must be a string")
            }
            return result(.object(["value": .string(""), "cancelled": .bool(true)]))

        case "pickFiles":
            return result(.object(["paths": .array([]), "cancelled": .bool(true)]))

        case "pickDirectory":
            return result(.object(["cancelled": .bool(true)]))

        case "confirm":
            guard params["title"]?.stringValue != nil else {
                return invalidParams("confirm.title must be a string")
            }
            return result(.object(["confirmed": .bool(false)]))

        case "theme":
            guard let op = params["op"]?.stringValue, op == "current" || op == "list" else {
                return invalidParams("theme.op must be current or list")
            }
            if op == "current" { return result(.object([:])) }
            return result(.object(["themes": .array([])]))

        case "openTerminal":
            guard canUse("terminal") else { return denied() }
            guard let command = params["command"]?.arrayValue?.compactMap(\.stringValue), !command.isEmpty else {
                return invalidParams("openTerminal.command must be a non-empty array of strings")
            }
            return stubUnavailable(method)

        case "openPath", "revealPath":
            guard canUse("files.read") else { return denied() }
            guard let path = params["path"]?.stringValue, !path.isEmpty else {
                return invalidParams("\(method).path must be a non-empty string")
            }
            return stubUnavailable(method)

        case "capture":
            guard manifest.capabilities.contains("capture") else {
                return failure(.permissionDenied, "Plugin '\(manifest.id)' does not declare the 'capture' capability")
            }
            guard let op = params["op"]?.stringValue else {
                return invalidParams("capture.op is required")
            }
            switch op {
            case "state":
                return result(.object([:]))
            case "begin", "stop", "recognize":
                guard canUse("notify") else { return denied() }
                return stubUnavailable("capture.\(op)")
            default:
                return invalidParams("capture.op must be state, begin, stop or recognize")
            }

        case "secret":
            guard let op = params["op"]?.stringValue, ["get", "set", "delete"].contains(op) else {
                return invalidParams("secret.op must be get, set or delete")
            }
            guard let key = params["key"]?.stringValue, !key.isEmpty else {
                return invalidParams("secret.key must be a non-empty string")
            }
            let permission = PluginPermissions.secretPrefix + key
            guard PluginPermissions.isValid(permission) else {
                return invalidParams("secret.key is not valid")
            }
            guard canUse(permission) else { return denied() }
            return stubUnavailable("secret")

        default:
            if let prefix = method.split(separator: ".").first,
               PluginCapabilities.supported.contains(String(prefix)) {
                return failure(.unsupportedCapability, "Unsupported capability method '\(method)'")
            }
            return failure(.methodNotFound, "Method not found: \(method)")
        }
    }

    // MARK: - Formatting

    private static func permissionsText(_ permissions: [String]) -> String {
        permissions.isEmpty ? "none" : permissions.map { singleLine($0, limit: 80) }.joined(separator: ", ")
    }

    private static func singleLine(_ value: String, limit: Int) -> String {
        let collapsed = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > limit, limit > 1 else { return collapsed }
        return String(collapsed.prefix(limit - 3)) + "..."
    }

    private static func mergeRows(_ existing: [PaletteItem], _ incoming: [PaletteItem]) -> [PaletteItem] {
        var result = existing
        var indexByID: [String: Int] = [:]
        for (index, item) in existing.enumerated() {
            indexByID[item.id] = index
        }
        for item in incoming {
            if let index = indexByID[item.id] {
                result[index] = item
            } else {
                indexByID[item.id] = result.count
                result.append(item)
            }
        }
        return result
    }
}

// MARK: - Process session

private final class PluginTestSession {
    private static let maxStdoutBytes = 1_048_576
    private static let maxStderrBytes = 2048
    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    private let pluginID: String
    private let timeout: TimeInterval
    private let deadline: Date

    private var pid: pid_t = 0
    private var stdinFD: Int32 = -1
    private var stdoutFD: Int32 = -1
    private var stderrPath = ""
    private var pending: [JSONRPCMessage] = []
    private var lineBuffer: [UInt8] = []
    private var lineNumber = 0
    private var totalStdoutBytes = 0
    private var eof = false
    private var reaped = false
    private var exitStatus: Int32 = 0

    init(
        pluginID: String,
        executable: String,
        arguments: [String],
        cwd: URL,
        environment: [String: String],
        stderrPath: String,
        timeout: TimeInterval,
        deadline: Date
    ) throws {
        self.pluginID = pluginID
        self.timeout = timeout
        self.deadline = deadline
        _ = Self.ignoreSIGPIPE

        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0 else {
            throw PluginTesterError.launchFailed(
                "Could not create stdin pipe for '\(pluginID)': \(String(cString: strerror(errno)))"
            )
        }
        guard pipe(&outPipe) == 0 else {
            Darwin.close(inPipe[0])
            Darwin.close(inPipe[1])
            throw PluginTesterError.launchFailed(
                "Could not create stdout pipe for '\(pluginID)': \(String(cString: strerror(errno)))"
            )
        }
        for fd in inPipe + outPipe {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(
            &actions,
            STDERR_FILENO,
            stderrPath,
            O_WRONLY | O_CREAT | O_TRUNC,
            0o600
        )
        posix_spawn_file_actions_addchdir_np(&actions, cwd.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = Self.cStrings([executable] + arguments)
        let envp = Self.cStrings(environment.map { "\($0.key)=\($0.value)" })
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        var childPID: pid_t = 0
        let spawnResult = posix_spawn(&childPID, executable, &actions, &attributes, argv, envp)
        if spawnResult != 0 {
            for fd in inPipe + outPipe {
                Darwin.close(fd)
            }
            throw PluginTesterError.launchFailed(
                "Could not start '\(executable)': \(String(cString: strerror(spawnResult)))"
            )
        }

        Darwin.close(inPipe[0])
        Darwin.close(outPipe[1])
        self.pid = childPID
        self.stdinFD = inPipe[1]
        self.stdoutFD = outPipe[0]
        self.stderrPath = stderrPath
        let flags = fcntl(self.stdoutFD, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(self.stdoutFD, F_SETFL, flags | O_NONBLOCK)
        }
    }

    deinit {
        cleanup()
    }

    private static func cStrings(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] {
        values.map { strdup($0) } + [nil]
    }

    // MARK: Reading

    func nextMessage(stage: String) throws -> JSONRPCMessage {
        while true {
            if !pending.isEmpty {
                return pending.removeFirst()
            }
            if eof {
                if !lineBuffer.isEmpty {
                    let line = lineBuffer
                    lineBuffer.removeAll(keepingCapacity: false)
                    lineNumber += 1
                    if let message = try decodeLine(line, number: lineNumber) {
                        return message
                    }
                }
                throw closedError(stage: stage)
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw timeoutError(stage: stage)
            }
            var descriptor = pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(min(max(1.0, remaining * 1000.0), Double(Int32.max)))
            let pollResult = poll(&descriptor, 1, milliseconds)
            if pollResult < 0 {
                if errno == EINTR { continue }
                throw PluginTesterError.protocolError(
                    "Plugin '\(pluginID)' protocol error: could not read stdout: \(String(cString: strerror(errno)))"
                )
            }
            if pollResult == 0 {
                if Date() >= deadline {
                    throw timeoutError(stage: stage)
                }
                continue
            }
            if descriptor.revents & Int16(POLLNVAL) != 0 {
                throw PluginTesterError.protocolError(
                    "Plugin '\(pluginID)' protocol error: stdout pipe closed unexpectedly"
                )
            }
            if descriptor.revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let count = buffer.withUnsafeMutableBytes {
                        Darwin.read(stdoutFD, $0.baseAddress, $0.count)
                    }
                    if count > 0 {
                        totalStdoutBytes += count
                        lineBuffer.append(contentsOf: buffer[0..<count])
                        try extractLines()
                        if totalStdoutBytes > Self.maxStdoutBytes {
                            throw PluginTesterError.outputTooLarge(
                                "Plugin '\(pluginID)' wrote more than \(Self.maxStdoutBytes) bytes to stdout"
                            )
                        }
                        if !pending.isEmpty {
                            return pending.removeFirst()
                        }
                        continue
                    }
                    if count == 0 {
                        eof = true
                        try finalizeTrailingLine()
                        if !pending.isEmpty {
                            return pending.removeFirst()
                        }
                        throw closedError(stage: stage)
                    }
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    throw PluginTesterError.protocolError(
                        "Plugin '\(pluginID)' protocol error: stdout read failed: \(String(cString: strerror(errno)))"
                    )
                }
            }
        }
    }

    private func extractLines() throws {
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let line = Array(lineBuffer[..<newline])
            lineBuffer.removeFirst(newline + 1)
            lineNumber += 1
            if let message = try decodeLine(line, number: lineNumber) {
                pending.append(message)
            }
        }
        if lineBuffer.count > JSONRPCCodec.maxFrameBytes {
            throw protocolError(
                "stdout line \(lineNumber + 1): JSON-RPC frame too large: exceeds \(JSONRPCCodec.maxFrameBytes) bytes"
            )
        }
    }

    private func finalizeTrailingLine() throws {
        guard !lineBuffer.isEmpty else { return }
        let line = lineBuffer
        lineBuffer.removeAll(keepingCapacity: false)
        lineNumber += 1
        if let message = try decodeLine(line, number: lineNumber) {
            pending.append(message)
        }
    }

    private func decodeLine(_ bytes: [UInt8], number: Int) throws -> JSONRPCMessage? {
        var line = bytes
        if line.last == 0x0D {
            line.removeLast()
        }
        if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
            return nil
        }
        if line.count > JSONRPCCodec.maxFrameBytes {
            throw protocolError(
                "stdout line \(number): JSON-RPC frame too large: exceeds \(JSONRPCCodec.maxFrameBytes) bytes"
            )
        }
        switch JSONRPCCodec.decode(Data(line)) {
        case .message(let message):
            return message
        case .failure(let error, _):
            throw protocolError("stdout line \(number): \(error.message)")
        }
    }

    // MARK: Writing

    func send(_ message: JSONRPCMessage) {
        guard stdinFD >= 0, let data = try? JSONRPCCodec.encode(message) else { return }
        _ = ProcessRunner.writeAll(data, to: stdinFD)
    }

    func sendError(id: JSONRPCID?, error: JSONRPCError) {
        guard stdinFD >= 0 else { return }
        let data = JSONRPCCodec.encodeError(id: id, error: error)
        _ = ProcessRunner.writeAll(data, to: stdinFD)
    }

    func closeStdin() {
        guard stdinFD >= 0 else { return }
        Darwin.close(stdinFD)
        stdinFD = -1
    }

    func finish() {
        closeStdin()
        let until = Date().addingTimeInterval(0.25)
        while Date() < until {
            if reapOnce() { return }
            usleep(10_000)
        }
    }

    func cleanup() {
        closeStdin()
        if !reaped && pid > 0 {
            kill(-pid, SIGTERM)
            let until = Date().addingTimeInterval(0.2)
            while Date() < until {
                if reapOnce() { break }
                usleep(10_000)
            }
            if !reaped {
                kill(-pid, SIGKILL)
                var status: Int32 = 0
                while true {
                    let result = waitpid(pid, &status, 0)
                    if result == pid {
                        reaped = true
                        exitStatus = status
                        break
                    }
                    if result == -1 && errno == EINTR { continue }
                    if result == -1 && errno == ECHILD {
                        reaped = true
                    }
                    break
                }
            }
        }
        if stdoutFD >= 0 {
            Darwin.close(stdoutFD)
            stdoutFD = -1
        }
        pending.removeAll()
    }

    // MARK: Errors and diagnostics

    private func protocolError(_ detail: String) -> PluginTesterError {
        PluginTesterError.protocolError("Plugin '\(pluginID)' protocol error: \(detail)\(stderrSuffix())")
    }

    private func timeoutError(stage: String) -> PluginTesterError {
        PluginTesterError.timedOut(
            "Plugin '\(pluginID)' timed out after \(formatSeconds(timeout))s waiting for \(stage)\(stderrSuffix())"
        )
    }

    private func closedError(stage: String) -> PluginTesterError {
        if reapBriefly() {
            return PluginTesterError.pluginExited(
                "Plugin '\(pluginID)' \(exitDescription()) before completing \(stage)\(stderrSuffix())"
            )
        }
        return PluginTesterError.protocolError(
            "Plugin '\(pluginID)' closed stdout before completing \(stage)\(stderrSuffix())"
        )
    }

    private func exitDescription() -> String {
        let signalBits = exitStatus & 0x7F
        if signalBits == 0 {
            return "exited with status \((exitStatus >> 8) & 0xFF)"
        }
        return "terminated by signal \(signalBits)"
    }

    private func reapOnce() -> Bool {
        if reaped { return true }
        guard pid > 0 else { return true }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            reaped = true
            exitStatus = status
            return true
        }
        if result == -1 && errno == ECHILD {
            reaped = true
            return true
        }
        return false
    }

    private func reapBriefly() -> Bool {
        if reaped { return true }
        let until = Date().addingTimeInterval(0.05)
        while Date() < until {
            if reapOnce() { return true }
            usleep(5_000)
        }
        return reapOnce()
    }

    private func stderrTail() -> String {
        guard !stderrPath.isEmpty,
              let attributes = try? FileManager.default.attributesOfItem(atPath: stderrPath),
              let sizeNumber = attributes[.size] as? NSNumber else { return "" }
        let size = sizeNumber.intValue
        guard size > 0, let handle = FileHandle(forReadingAtPath: stderrPath) else { return "" }
        defer { try? handle.close() }
        let offset = UInt64(max(0, size - Self.maxStderrBytes))
        try? handle.seek(toOffset: offset)
        let data = (try? handle.read(upToCount: Self.maxStderrBytes)) ?? Data()
        let raw = String(decoding: data, as: UTF8.self)
        let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if collapsed.isEmpty { return "" }
        if collapsed.count > 500 {
            return String(collapsed.prefix(500)) + "..."
        }
        return collapsed
    }

    private func stderrSuffix() -> String {
        let tail = stderrTail()
        return tail.isEmpty ? "" : "; stderr: \(tail)"
    }

    private func formatSeconds(_ seconds: TimeInterval) -> String {
        let rounded = (seconds * 100).rounded() / 100
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(rounded)
    }
}
