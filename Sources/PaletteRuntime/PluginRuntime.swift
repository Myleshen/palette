import Foundation
import PaletteCore
import PalettePlatform

public enum PluginReloadReason: String, Equatable, Sendable {
    case settings
    case config
    case manual
}

struct PluginInitializePayload {
    var protocolVersion: Int
    var pluginID: String?
    var pluginName: String?
    var version: String?
    var capabilities: [String]
    var triggers: [PluginTrigger]
}

/// One plugin's process lifecycle and JSON-RPC session. Manifest discovery,
/// grants and diagnostics live in `PluginHost`; this actor owns stdin/stdout,
/// handshake state, request timeouts and restart bookkeeping.
actor PluginRuntime {
    private struct PendingRequest {
        var continuation: CheckedContinuation<JSONRPCResponse, Error>
        var timeoutTask: Task<Void, Never>
        var method: String
    }

    private struct ActiveSearch {
        var id: JSONRPCID
        var continuation: CheckedContinuation<[PaletteItem], Error>
        var onPartial: @Sendable ([PaletteItem]) -> Void
        var rows: [PaletteItem]
        var timeoutTask: Task<Void, Never>
    }

    private enum Phase: Equatable {
        case stopped
        case awaitingInitialize
        case handshaking
        case ready
    }

    private var manifest: PluginManifest
    private let paths: PalettePaths
    private let store: PluginStore
    private let bridge: HostBridge
    private let consent: PluginConsentHandler?
    private let options: PluginHostOptions
    private let hostVersion: String
    private var configuredSettings: [String: JSONValue]
    private let onDiagnostic: @Sendable (Diagnostic) -> Void
    private let onStatusChange: @Sendable (PluginStatus) -> Void
    private let onProviderUpdated: @Sendable () -> Void

    private var phase: Phase = .stopped
    private var process: Process?
    private var inputHandle: FileHandle?
    private var inputFD: Int32 = -1
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private let writeQueue: DispatchQueue
    private var frameTask: Task<Void, Never>?
    private var frameContinuation: AsyncStream<JSONRPCDecodedFrame>.Continuation?

    private var nextRequestSequence = 1
    private var pendingRequests: [JSONRPCID: PendingRequest] = [:]
    private var activeSearches: [String: ActiveSearch] = [:]
    private var startupTask: Task<Void, Error>?
    private var handshakeContinuation: CheckedContinuation<Void, Error>?
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var initializedPayload: PluginInitializePayload?
    private var hostCapabilities: [String] = []
    private var hostTriggers: [PluginTrigger] = []
    private var grantedPermissions: [String] = []

    private var intentionalStop = false
    private var shuttingDown = false
    private var incompatibleReason: String?
    private var degradedReason: String?
    private var consecutiveFailures = 0
    private var consecutiveFrameRejections = 0
    private var crashedAt: Date?
    private var restartDelay: TimeInterval = 0
    private var actionStates: [String: (state: String, message: String?)] = [:]

    init(
        manifest: PluginManifest,
        paths: PalettePaths,
        store: PluginStore,
        bridge: HostBridge,
        consent: PluginConsentHandler?,
        options: PluginHostOptions,
        hostVersion: String,
        settings: [String: JSONValue],
        onDiagnostic: @escaping @Sendable (Diagnostic) -> Void,
        onStatusChange: @escaping @Sendable (PluginStatus) -> Void,
        onProviderUpdated: @escaping @Sendable () -> Void = {}
    ) {
        self.manifest = manifest
        self.paths = paths
        self.store = store
        self.bridge = bridge
        self.consent = consent
        self.options = options
        self.hostVersion = hostVersion
        self.configuredSettings = settings
        self.onDiagnostic = onDiagnostic
        self.onStatusChange = onStatusChange
        self.onProviderUpdated = onProviderUpdated
        self.writeQueue = DispatchQueue(label: "dev.myleshen.palette.plugin.\(manifest.id)")
        _ = Self.ignoreSIGPIPE
    }

    /// Raw writes to a child that exited raise EPIPE; ignoring SIGPIPE keeps a
    /// dead plugin from killing the host process.
    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    // MARK: - Public API

    func updateManifest(_ newManifest: PluginManifest, reloadReason: PluginReloadReason) async {
        manifest = newManifest
        await reload(reason: reloadReason)
    }

    /// Updates the settings delivered to the plugin. Running plugins receive
    /// them with the next `reload`; stopped ones get them on `initialize`.
    func updateSettings(_ settings: [String: JSONValue]) {
        configuredSettings = settings
    }

    func reload(reason: PluginReloadReason) async {
        guard phase == .ready, process?.isRunning == true else { return }
        do {
            let response = try await sendRequest(
                method: "reload",
                params: .object([
                    "reason": .string(reason.rawValue),
                    "settings": .object(mergedSettings()),
                ]),
                timeout: options.requestTimeout
            )
            if let ok = response.result?.objectValue?["ok"]?.boolValue, !ok {
                recordDiagnostic(.warning, "Plugin '\(manifest.id)' refused reload.")
            }
        } catch {
            recordDiagnostic(.warning, "Plugin '\(manifest.id)' reload failed: \(error.localizedDescription)")
        }
    }

    func shutdown() async {
        shuttingDown = true
        startupTask?.cancel()
        startupTask = nil
        stopProcess()
        onStatusChange(.notStarted)
    }

    func isRunning() -> Bool {
        process?.isRunning == true
    }

    func search(
        _ request: SearchRequest,
        onPartial: @escaping @Sendable ([PaletteItem]) -> Void
    ) async throws -> [PaletteItem] {
        try Task.checkCancellation()
        try await ensureReady()
        try Task.checkCancellation()
        idleTask?.cancel()
        idleTask = nil

        let requestID = JSONRPCID.string(nextRequestID())
        let key = requestID.description
        do {
            let items = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[PaletteItem], Error>) in
                    let seconds = options.requestTimeout.seconds
                    let timeoutTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                        guard !Task.isCancelled else { return }
                        await self?.timeoutSearch(key)
                    }
                    activeSearches[key] = ActiveSearch(
                        id: requestID,
                        continuation: continuation,
                        onPartial: onPartial,
                        rows: [],
                        timeoutTask: timeoutTask
                    )
                    sendSearchRequest(id: requestID, request: request)
                }
            } onCancel: {
                Task { await self.cancelSearch(key) }
            }
            recordQuerySuccess()
            scheduleIdleIfNeeded()
            return items
        } catch {
            if error is CancellationError || (error as? ProviderError) == .cancelled {
                scheduleIdleIfNeeded()
                throw ProviderError.cancelled
            }
            recordQueryFailure(reason: error.localizedDescription)
            scheduleIdleIfNeeded()
            throw error
        }
    }

    func invoke(item: PaletteItem, action: PaletteAction) async throws -> PluginInvokeResult {
        try Task.checkCancellation()
        try await ensureReady()
        try Task.checkCancellation()
        idleTask?.cancel()
        idleTask = nil

        let requestID = JSONRPCID.string(nextRequestID())
        var itemObject: [String: JSONValue] = [
            "id": .string(item.id),
            "title": .string(item.title),
            "subtitle": item.subtitle.map(JSONValue.string) ?? .string(""),
        ]
        if let payload = item.payload {
            itemObject["payload"] = payload
        }
        let actionObject: JSONValue = .object([
            "id": .string(action.id),
            "kind": .string(action.kind.rawValue),
            "value": PluginRowCodec.actionValueJSON(action.value),
        ])
        let params: JSONValue = .object([
            "id": requestID.jsonValue,
            "action": actionObject,
            "item": .object(itemObject),
        ])
        do {
            let response = try await sendRequest(
                id: requestID,
                method: "invoke",
                params: params,
                timeout: options.requestTimeout
            )
            let result = response.result?.objectValue ?? [:]
            let ok = result["ok"]?.boolValue ?? true
            let message = result["message"]?.stringValue
            recordQuerySuccess()
            scheduleIdleIfNeeded()
            return PluginInvokeResult(ok: ok, message: message)
        } catch {
            if error is CancellationError || (error as? ProviderError) == .cancelled {
                scheduleIdleIfNeeded()
                throw ProviderError.cancelled
            }
            recordQueryFailure(reason: error.localizedDescription)
            scheduleIdleIfNeeded()
            throw error
        }
    }

    /// Issue a capability operation such as `codehost.pullRequests` to the
    /// plugin and return its raw JSON result.
    func capabilityRequest(method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try Task.checkCancellation()
        try await ensureReady()
        try Task.checkCancellation()
        idleTask?.cancel()
        idleTask = nil
        do {
            let response = try await sendRequest(
                method: method,
                params: params,
                timeout: options.requestTimeout
            )
            recordQuerySuccess()
            scheduleIdleIfNeeded()
            return response.result ?? .null
        } catch {
            if error is CancellationError || (error as? ProviderError) == .cancelled {
                scheduleIdleIfNeeded()
                throw ProviderError.cancelled
            }
            recordQueryFailure(reason: error.localizedDescription)
            scheduleIdleIfNeeded()
            throw error
        }
    }

    // MARK: - Lifecycle

    private func ensureReady() async throws {
        if let reason = incompatibleReason {
            throw ProviderError.failed("Plugin '\(manifest.id)' is incompatible: \(reason)")
        }
        if phase == .ready, let process, process.isRunning { return }
        if shuttingDown {
            throw ProviderError.cancelled
        }
        if let existing = startupTask {
            try await existing.value
            return
        }
        if let crashedAt, restartDelay > 0 {
            let elapsed = Date().timeIntervalSince(crashedAt)
            if elapsed < restartDelay {
                let remaining = restartDelay - elapsed
                try? await Task.sleep(nanoseconds: UInt64(max(0, remaining) * 1_000_000_000))
                try Task.checkCancellation()
            }
        }
        if let existing = startupTask {
            try await existing.value
            return
        }
        let task = Task { try await self.startProcess() }
        startupTask = task
        do {
            try await task.value
            startupTask = nil
        } catch {
            startupTask = nil
            throw error
        }
    }

    private func startProcess() async throws {
        if phase == .ready, let process, process.isRunning { return }
        let granted = await ensurePermissions()
        grantedPermissions = granted

        let arguments = manifest.resolvedEntryArguments()
        guard let executable = arguments.first else {
            throw ProviderError.failed("Plugin '\(manifest.id)' has no entry command")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(arguments.dropFirst())
        process.currentDirectoryURL = manifest.directoryURL

        var environment = ProcessRunner.sanitizedEnvironment(ProcessInfo.processInfo.environment)
        environment.removeValue(forKey: "PALETTE_SOCKET")
        environment["PALETTE_PLUGIN_ID"] = manifest.id
        environment["PALETTE_CONFIG_DIR"] = paths.configDir.path
        // Plugins that keep app-owned reports (dedupe) resolve the same state
        // directory as the host, including the debug bundle's isolated dir.
        environment["PALETTE_STATE_DIR"] = paths.stateDir.path
        for (name, target) in manifest.env where granted.contains(target) {
            let key = String(target.dropFirst(PluginPermissions.secretPrefix.count))
            if let value = try? await store.secret(pluginID: manifest.id, key: key) {
                environment[name] = value
            }
        }
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let (frames, continuation) = AsyncStream<JSONRPCDecodedFrame>.makeStream(bufferingPolicy: .unbounded)
        frameContinuation = continuation
        frameTask = Task { [weak self] in
            for await frame in frames {
                guard let self else { break }
                await self.handleFrame(frame)
            }
        }
        let reader = JSONRPCStreamReader { frame in continuation.yield(frame) }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                reader.finish()
                return
            }
            reader.append(data)
        }
        let pluginID = manifest.id
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(whereSeparator: \.isNewline) {
                Log.shared.warn(String(line), source: "plugin:\(pluginID)")
            }
        }
        process.terminationHandler = { [weak self] finished in
            let pid = finished.processIdentifier
            let status = finished.terminationStatus
            Task { await self?.processExited(pid: pid, status: status) }
        }

        intentionalStop = false
        phase = .awaitingInitialize
        initializedPayload = nil
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading
        inputHandle = stdinPipe.fileHandleForWriting
        inputFD = stdinPipe.fileHandleForWriting.fileDescriptor
        self.process = process
        lastStderrLine = nil

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                handshakeContinuation = continuation
                do {
                    try process.run()
                } catch {
                    handshakeContinuation = nil
                    self.process = nil
                    phase = .stopped
                    continuation.resume(
                        throwing: ProviderError.failed("Could not start '\(executable)': \(error.localizedDescription)")
                    )
                    return
                }
                handshakeTimeoutTask?.cancel()
                let seconds = options.handshakeTimeout.seconds
                handshakeTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.handshakeTimedOut()
                }
            }
        } catch {
            stopProcess()
            if incompatibleReason == nil {
                recordDiagnostic(.error, "Plugin '\(manifest.id)' failed to start: \(error.localizedDescription)")
                onStatusChange(.failed(error.localizedDescription))
            }
            throw error
        }

        guard let payload = initializedPayload else {
            stopProcess()
            throw ProviderError.failed("Plugin '\(manifest.id)' did not initialize")
        }

        do {
            let response = try await sendRequest(
                method: "initialize",
                params: hostInitializeParams(payload),
                timeout: options.handshakeTimeout
            )
            guard let resultObject = response.result?.objectValue else {
                throw ProviderError.failed("Plugin '\(manifest.id)' answered initialize without a result")
            }
            if let protocolVersion = resultObject["protocol"]?.intValue, protocolVersion != 1 {
                let reason = "requires protocol \(protocolVersion); Palette supports protocol 1"
                incompatibleReason = reason
                sendErrorResponse(
                    id: nil,
                    error: JSONRPCError(code: .unsupportedProtocolVersion, message: "unsupported protocol version \(protocolVersion)")
                )
                recordDiagnostic(.error, "Plugin '\(manifest.id)' is incompatible: \(reason)")
                onStatusChange(.incompatible(reason))
                stopProcess()
                throw ProviderError.failed("Plugin '\(manifest.id)' is incompatible: \(reason)")
            }
            if resultObject["ok"]?.boolValue == false {
                let message = resultObject["message"]?.stringValue ?? "initialize refused"
                throw ProviderError.failed(message)
            }
        } catch {
            if incompatibleReason == nil {
                stopProcess()
                recordDiagnostic(.error, "Plugin '\(manifest.id)' initialize failed: \(error.localizedDescription)")
                onStatusChange(.failed(error.localizedDescription))
            }
            throw error
        }

        phase = .ready
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        initializedPayload = nil
        if let degradedReason {
            onStatusChange(.degraded(degradedReason))
        } else {
            onStatusChange(.ready)
        }
        scheduleIdleIfNeeded()
    }

    private func ensurePermissions() async -> [String] {
        var declared: [String] = []
        var seen = Set<String>()
        for permission in manifest.permissions where seen.insert(permission).inserted {
            declared.append(permission)
        }
        var undecided: [String] = []
        for permission in declared {
            if (try? await store.decision(
                pluginID: manifest.id,
                version: manifest.version,
                permission: permission
            )) == nil {
                undecided.append(permission)
            }
        }
        if !undecided.isEmpty {
            let request = PluginConsentRequest(
                pluginID: manifest.id,
                pluginName: manifest.name,
                version: manifest.version,
                permissions: undecided
            )
            let decision: PermissionDecision
            if let consent {
                decision = await consent(request)
            } else {
                decision = .deny
            }
            for permission in undecided {
                try? await store.setDecision(
                    decision,
                    pluginID: manifest.id,
                    version: manifest.version,
                    permission: permission
                )
            }
        }
        var granted: [String] = []
        for permission in declared {
            if (try? await store.isGranted(
                pluginID: manifest.id,
                version: manifest.version,
                permission: permission
            )) == true {
                granted.append(permission)
            }
        }
        return granted
    }

    private static let shellCustomActionIDs: Set<String> = [
        "term-open", "cmd-run-panel", "connect-panel", "term-here", "run",
    ]

    /// Executing actions are only honored when the plugin declared and was
    /// granted the terminal permission on this version.
    private static func allowsPluginAction(_ action: PaletteAction, terminalGranted: Bool) -> Bool {
        switch action.kind {
        case .run, .openPathWith:
            return terminalGranted
        case .custom:
            return terminalGranted || !shellCustomActionIDs.contains(action.id)
        default:
            return true
        }
    }

    private func requirePermission(_ permission: String) async throws {
        guard manifest.permissions.contains(permission) else {
            throw JSONRPCError(
                code: .permissionDenied,
                message: "Permission '\(permission)' is not declared in the plugin manifest"
            )
        }
        var decision = try? await store.decision(
            pluginID: manifest.id,
            version: manifest.version,
            permission: permission
        )
        if decision == nil {
            let request = PluginConsentRequest(
                pluginID: manifest.id,
                pluginName: manifest.name,
                version: manifest.version,
                permissions: [permission]
            )
            let answer: PermissionDecision
            if let consent {
                answer = await consent(request)
            } else {
                answer = .deny
            }
            try? await store.setDecision(
                answer,
                pluginID: manifest.id,
                version: manifest.version,
                permission: permission
            )
            try? await store.decision(pluginID: manifest.id, version: manifest.version, permission: permission)
            decision = answer
        }
        switch decision {
        case .allow, .allowOnce:
            return
        case .deny, .none:
            throw JSONRPCError(
                code: .permissionDenied,
                message: "Permission '\(permission)' was denied"
            )
        }
    }

    private func handshakeTimedOut() {
        guard let continuation = handshakeContinuation else { return }
        handshakeContinuation = nil
        continuation.resume(throwing: ProviderError.timedOut)
    }

    private func scheduleIdleIfNeeded() {
        idleTask?.cancel()
        idleTask = nil
        guard phase == .ready, process?.isRunning == true,
              pendingRequests.isEmpty, activeSearches.isEmpty, startupTask == nil else { return }
        let seconds = options.idleTimeout.seconds
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.idleExitIfNeeded()
        }
    }

    private func idleExitIfNeeded() {
        guard phase == .ready, process?.isRunning == true,
              pendingRequests.isEmpty, activeSearches.isEmpty, startupTask == nil else { return }
        stopProcess()
        if incompatibleReason == nil, degradedReason == nil {
            onStatusChange(.notStarted)
        }
    }

    private func stopProcess() {
        intentionalStop = true
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        idleTask?.cancel()
        idleTask = nil
        frameContinuation?.finish()
        frameContinuation = nil
        frameTask?.cancel()
        frameTask = nil
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdoutHandle = nil
        stderrHandle = nil
        if let inputHandle {
            try? inputHandle.close()
        }
        inputHandle = nil
        inputFD = -1
        let current = process
        process = nil
        current?.terminationHandler = nil
        if let current, current.isRunning {
            current.terminate()
        }
        phase = .stopped
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, request) in pending {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: ProviderError.failed("Plugin '\(manifest.id)' stopped"))
        }
        let searches = activeSearches
        activeSearches.removeAll()
        for (_, search) in searches {
            search.timeoutTask.cancel()
            search.continuation.resume(throwing: ProviderError.failed("Plugin '\(manifest.id)' stopped"))
        }
        if let continuation = handshakeContinuation {
            handshakeContinuation = nil
            continuation.resume(throwing: ProviderError.failed("Plugin '\(manifest.id)' stopped"))
        }
    }

    private func processExited(pid: Int32, status: Int32) {
        guard let current = process, current.processIdentifier == pid else { return }
        process = nil
        inputHandle = nil
        inputFD = -1
        frameContinuation?.finish()
        frameContinuation = nil
        frameTask?.cancel()
        frameTask = nil
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdoutHandle = nil
        stderrHandle = nil
        phase = .stopped
        let failure = ProviderError.failed("Plugin '\(manifest.id)' exited with status \(status)")
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, request) in pending {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: failure)
        }
        let searches = activeSearches
        activeSearches.removeAll()
        for (_, search) in searches {
            search.timeoutTask.cancel()
            search.continuation.resume(throwing: failure)
        }
        if let continuation = handshakeContinuation {
            handshakeContinuation = nil
            continuation.resume(throwing: failure)
        }
        if intentionalStop || shuttingDown {
            intentionalStop = false
            return
        }
        crashedAt = Date()
        restartDelay = restartDelay <= 0
            ? options.initialRestartDelay
            : min(options.maxRestartDelay, restartDelay * 2)
        let message: String
        if let lastStderrLine, !lastStderrLine.isEmpty {
            message = "Plugin '\(manifest.id)' exited with status \(status): \(lastStderrLine)"
        } else {
            message = "Plugin '\(manifest.id)' exited with status \(status)"
        }
        recordDiagnostic(.warning, "\(message). Next start waits \(String(format: "%.2f", restartDelay))s.")
        onStatusChange(.failed(message))
    }

    private var lastStderrLine: String?

    // MARK: - Frame handling

    private func handleFrame(_ frame: JSONRPCDecodedFrame) {
        switch frame {
        case .failure(let error, let id):
            if error.code == JSONRPCErrorCode.invalidRequest.rawValue {
                sendErrorResponse(id: id, error: error)
                recordFrameRejection(reason: error.message)
            } else {
                Log.shared.warn(
                    "Dropped non-protocol output: \(error.message)",
                    source: "plugin:\(manifest.id)"
                )
            }
        case .message(let message):
            consecutiveFrameRejections = 0
            switch message {
            case .notification(let notification):
                handleNotification(notification)
            case .request(let request):
                handlePluginRequest(request)
            case .response(let response):
                handleResponse(response)
            }
        }
    }

    private func recordFrameRejection(reason: String) {
        consecutiveFrameRejections += 1
        if consecutiveFrameRejections >= 3 {
            consecutiveFrameRejections = 0
            markDegraded(reason: "rejected 3 frames in a row (\(reason))")
        }
    }

    private func handleNotification(_ notification: JSONRPCNotification) {
        if notification.method != "initialize", phase != .ready {
            sendErrorResponse(
                id: nil,
                error: JSONRPCError(code: .notReady, message: "not ready (no handshake yet)")
            )
            return
        }
        switch notification.method {
        case "initialize":
            if phase == .awaitingInitialize {
                receiveInitialize(notification.params)
            } else {
                Log.shared.warn("Ignored duplicate initialize", source: "plugin:\(manifest.id)")
            }
        case "search":
            handleSearchNotification(notification.params)
        case "action":
            handleActionNotification(notification.params)
        case "log":
            logNotification(notification.params)
        case "changed":
            onProviderUpdated()
        default:
            Log.shared.warn(
                "Unknown plugin notification '\(notification.method)'",
                source: "plugin:\(manifest.id)"
            )
        }
    }

    private func receiveInitialize(_ params: JSONValue?) {
        guard let object = params?.objectValue else {
            failHandshake(
                error: ProviderError.failed("Plugin '\(manifest.id)' sent invalid initialize params"),
                code: .invalidParams,
                message: "initialize params must be an object"
            )
            return
        }
        let protocolVersion = object["protocol"]?.intValue ?? 0
        guard protocolVersion == 1 else {
            let reason = "requires protocol \(protocolVersion); Palette supports protocol 1"
            incompatibleReason = reason
            sendErrorResponse(
                id: nil,
                error: JSONRPCError(
                    code: .unsupportedProtocolVersion,
                    message: "unsupported protocol version \(protocolVersion)"
                )
            )
            recordDiagnostic(.error, "Plugin '\(manifest.id)' is incompatible: \(reason)")
            onStatusChange(.incompatible(reason))
            failHandshake(
                error: ProviderError.failed("Plugin '\(manifest.id)' is incompatible: \(reason)"),
                respond: false
            )
            return
        }

        let pluginObject = object["plugin"]?.objectValue
        let declaredCapabilities = (object["capabilities"]?.arrayValue ?? []).compactMap(\.stringValue)
        var declaredTriggers: [PluginTrigger] = []
        if let rawTriggers = object["triggers"]?.arrayValue {
            for raw in rawTriggers {
                guard let triggerObject = raw.objectValue,
                      let word = triggerObject["trigger"]?.stringValue,
                      let capability = triggerObject["capability"]?.stringValue else { continue }
                declaredTriggers.append(PluginTrigger(
                    trigger: word,
                    capability: capability,
                    label: triggerObject["label"]?.stringValue
                ))
            }
        }

        let manifestCapabilities = Set(manifest.capabilities)
        var capabilities: [String] = []
        for capability in declaredCapabilities {
            guard manifestCapabilities.contains(capability) else {
                recordDiagnostic(
                    .warning,
                    "Plugin '\(manifest.id)' declared capability '\(capability)' not in its manifest; dropped."
                )
                continue
            }
            if !capabilities.contains(capability) { capabilities.append(capability) }
        }
        var triggers: [PluginTrigger] = []
        for trigger in declaredTriggers {
            guard let match = manifest.triggers.first(where: {
                $0.trigger == trigger.trigger && $0.capability == trigger.capability
            }) else {
                recordDiagnostic(
                    .warning,
                    "Plugin '\(manifest.id)' declared trigger '\(trigger.trigger)' not in its manifest; dropped."
                )
                continue
            }
            if !triggers.contains(where: { $0.trigger == match.trigger }) {
                triggers.append(PluginTrigger(
                    trigger: match.trigger,
                    capability: match.capability,
                    label: match.label ?? trigger.label
                ))
            }
        }

        hostCapabilities = capabilities
        hostTriggers = triggers
        initializedPayload = PluginInitializePayload(
            protocolVersion: protocolVersion,
            pluginID: pluginObject?["id"]?.stringValue,
            pluginName: pluginObject?["name"]?.stringValue,
            version: pluginObject?["version"]?.stringValue,
            capabilities: declaredCapabilities,
            triggers: declaredTriggers
        )
        phase = .handshaking
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        let continuation = handshakeContinuation
        handshakeContinuation = nil
        continuation?.resume()
    }

    private func failHandshake(error: ProviderError, respond: Bool = true, code: JSONRPCErrorCode = .invalidParams, message: String = "") {
        if respond {
            sendErrorResponse(id: nil, error: JSONRPCError(code: code, message: message))
        }
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        let continuation = handshakeContinuation
        handshakeContinuation = nil
        continuation?.resume(throwing: error)
    }

    private func mergedSettings() -> [String: JSONValue] {
        var settings: [String: JSONValue] = [:]
        for (name, definition) in manifest.settingsSchema {
            if let defaultValue = definition.defaultValue {
                settings[name] = defaultValue
            }
        }
        for (key, value) in configuredSettings {
            settings[key] = value
        }
        return settings
    }

    private func hostInitializeParams(_ payload: PluginInitializePayload) -> JSONValue {
        let settings = mergedSettings()
        let triggerValues: [JSONValue] = hostTriggers.map { trigger in
            .object([
                "trigger": .string(trigger.trigger),
                "capability": .string(trigger.capability),
            ])
        }
        return .object([
            "protocol": .int(1),
            "host": .object(["version": .string(hostVersion)]),
            "granted": .array(grantedPermissions.map { .string($0) }),
            "capabilities": .array(hostCapabilities.map { .string($0) }),
            "triggers": .array(triggerValues),
            "settings": .object(settings),
        ])
    }

    private func handlePluginRequest(_ request: JSONRPCRequest) {
        guard phase == .ready else {
            let error = JSONRPCError(code: .notReady, message: "not ready (no handshake yet)")
            sendErrorResponse(id: request.id, error: error)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let response = await self.serviceResponse(for: request)
            await self.write(response: response)
        }
    }

    private func handleResponse(_ response: JSONRPCResponse) {
        guard let id = response.id else { return }
        let key = id.description
        if activeSearches[key] != nil {
            handleSearchResponse(key: key, response: response)
            return
        }
        guard let pending = pendingRequests.removeValue(forKey: id) else {
            Log.shared.warn("Ignored response for unknown id \(key)", source: "plugin:\(manifest.id)")
            return
        }
        pending.timeoutTask.cancel()
        if let error = response.error {
            pending.continuation.resume(throwing: mapRPCError(error))
        } else {
            pending.continuation.resume(returning: response)
        }
    }

    // MARK: - Host → plugin requests

    private func nextRequestID() -> String {
        let id = "h\(nextRequestSequence)"
        nextRequestSequence += 1
        return id
    }

    private func sendRequest(
        id explicitID: JSONRPCID? = nil,
        method: String,
        params: JSONValue?,
        timeout: Duration
    ) async throws -> JSONRPCResponse {
        let id = explicitID ?? JSONRPCID.string(nextRequestID())
        let request = JSONRPCRequest(id: id, method: method, params: params)
        let seconds = timeout.seconds
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONRPCResponse, Error>) in
                let timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.timeoutRequest(id: id)
                }
                pendingRequests[id] = PendingRequest(
                    continuation: continuation,
                    timeoutTask: timeoutTask,
                    method: method
                )
                write(request: request)
            }
        } onCancel: {
            Task { await self.cancelPendingRequest(id: id) }
        }
    }

    private func timeoutRequest(id: JSONRPCID) {
        guard let pending = pendingRequests.removeValue(forKey: id) else { return }
        pending.timeoutTask.cancel()
        if pending.method != "initialize" {
            write(notification: JSONRPCNotification(method: "cancel", params: .object(["id": id.jsonValue])))
        }
        pending.continuation.resume(throwing: ProviderError.timedOut)
    }

    private func cancelPendingRequest(id: JSONRPCID) {
        guard let pending = pendingRequests.removeValue(forKey: id) else { return }
        pending.timeoutTask.cancel()
        write(notification: JSONRPCNotification(method: "cancel", params: .object(["id": id.jsonValue])))
        pending.continuation.resume(throwing: ProviderError.cancelled)
    }

    private func sendSearchRequest(id: JSONRPCID, request: SearchRequest) {
        let triggerWord = request.trigger ?? manifest.triggers.first?.trigger
        var hints: [String: JSONValue] = [
            "trigger": .string(triggerWord ?? ""),
            "bound": .bool(request.isBound),
        ]
        if let prefix = request.prefix {
            hints["prefix"] = .string(prefix)
        }
        let capability = request.capability
            ?? triggerWord.flatMap { manifest.capability(forTrigger: $0) }
        if let capability {
            hints["capability"] = .string(capability)
        }
        var paramsObject: [String: JSONValue] = [
            "id": id.jsonValue,
            "query": .string(request.text),
            "hints": .object(hints),
            "limit": .int(request.limit),
        ]
        if !request.selectedIDs.isEmpty {
            paramsObject["selectedIDs"] = .array(request.selectedIDs.sorted().map { .string($0) })
        }
        write(request: JSONRPCRequest(id: id, method: "search", params: .object(paramsObject)))
    }

    private func handleSearchResponse(key: String, response: JSONRPCResponse) {
        guard var search = activeSearches[key] else { return }
        if let error = response.error {
            finishSearchError(key: key, error: error)
            return
        }
        let result = response.result?.objectValue
        let executingAllowed = manifest.permissions.contains("terminal") && grantedPermissions.contains("terminal")
        let rows = PluginRowCodec.items(
            from: result?["items"],
            providerID: manifest.id,
            providerName: manifest.name,
            allowsAction: { Self.allowsPluginAction($0, terminalGranted: executingAllowed) }
        )
        let partial = result?["partial"]?.boolValue ?? false
        if !rows.isEmpty {
            search.rows = mergeRows(search.rows, rows)
            activeSearches[key] = search
            search.onPartial(search.rows)
        }
        if !partial {
            finishSearchSuccess(key: key, rows: search.rows)
        }
    }

    private func handleSearchNotification(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              let rawID = object["id"],
              let requestID = rpcID(from: rawID) else { return }
        let key = requestID.description
        guard var search = activeSearches[key] else { return }
        if let rawError = object["error"]?.objectValue {
            let code = rawError["code"]?.intValue ?? JSONRPCErrorCode.internalError.rawValue
            let message = rawError["message"]?.stringValue ?? "Plugin search failed"
            let error = JSONRPCError(code: code, message: message)
            finishSearchError(key: key, error: error)
            return
        }
        let executingAllowed = manifest.permissions.contains("terminal") && grantedPermissions.contains("terminal")
        let rows = PluginRowCodec.items(
            from: object["items"],
            providerID: manifest.id,
            providerName: manifest.name,
            allowsAction: { Self.allowsPluginAction($0, terminalGranted: executingAllowed) }
        )
        let partial = object["partial"]?.boolValue ?? false
        if !rows.isEmpty {
            search.rows = mergeRows(search.rows, rows)
            activeSearches[key] = search
            search.onPartial(search.rows)
        }
        if !partial {
            finishSearchSuccess(key: key, rows: search.rows)
        }
    }

    private func finishSearchSuccess(key: String, rows: [PaletteItem]) {
        guard let search = activeSearches.removeValue(forKey: key) else { return }
        search.timeoutTask.cancel()
        search.continuation.resume(returning: rows)
    }

    private func finishSearchError(key: String, error: JSONRPCError) {
        guard let search = activeSearches.removeValue(forKey: key) else { return }
        search.timeoutTask.cancel()
        let rows = search.rows
        if error.code == JSONRPCErrorCode.permissionDenied.rawValue {
            recordDiagnostic(.warning, "Plugin '\(manifest.name)': \(error.message)")
            let row = permissionErrorRow(message: error.message)
            let visible = rows + [row]
            search.onPartial(visible)
            search.continuation.resume(throwing: ProviderError.partial(visible, error.message))
        } else if !rows.isEmpty {
            search.continuation.resume(throwing: ProviderError.partial(rows, error.message))
        } else {
            search.continuation.resume(throwing: mapRPCError(error))
        }
    }

    private func timeoutSearch(_ key: String) {
        guard let search = activeSearches.removeValue(forKey: key) else { return }
        search.timeoutTask.cancel()
        write(notification: JSONRPCNotification(method: "cancel", params: .object(["id": search.id.jsonValue])))
        search.continuation.resume(throwing: ProviderError.timedOut)
    }

    private func cancelSearch(_ key: String) {
        guard let search = activeSearches.removeValue(forKey: key) else { return }
        search.timeoutTask.cancel()
        write(notification: JSONRPCNotification(method: "cancel", params: .object(["id": search.id.jsonValue])))
        search.continuation.resume(throwing: ProviderError.cancelled)
    }

    private func handleActionNotification(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              let rawID = object["id"],
              let id = rpcID(from: rawID),
              let state = object["state"]?.stringValue else { return }
        let message = object["message"]?.stringValue
        actionStates[id.description] = (state, message)
        if state == "running", let message, !message.isEmpty {
            Task { [bridge] in
                await bridge.beginProgress(message)
            }
        }
    }

    private func mergeRows(_ existing: [PaletteItem], _ incoming: [PaletteItem]) -> [PaletteItem] {
        var result = existing
        var indexByID: [String: Int] = Dictionary(uniqueKeysWithValues: existing.enumerated().map { ($0.element.id, $0.offset) })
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

    private func rpcID(from value: JSONValue) -> JSONRPCID? {
        switch value {
        case .string(let string): return .string(string)
        case .int(let int): return .int(int)
        default: return nil
        }
    }

    // MARK: - Plugin → host methods

    private func serviceResponse(for request: JSONRPCRequest) async -> JSONRPCResponse {
        do {
            let result = try await dispatchHostRequest(request)
            return JSONRPCResponse(id: request.id, result: result)
        } catch let error as JSONRPCError {
            return JSONRPCResponse(id: request.id, error: error)
        } catch {
            return JSONRPCResponse(
                id: request.id,
                error: JSONRPCError(code: .internalError, message: error.localizedDescription)
            )
        }
    }

    private func dispatchHostRequest(_ request: JSONRPCRequest) async throws -> JSONValue {
        switch request.method {
        case "health":
            let params = try requireParams(request.params)
            guard let state = params["state"]?.stringValue, ["ready", "degraded"].contains(state) else {
                throw invalidParams("health.state must be 'ready' or 'degraded'")
            }
            let panelOpen = await bridge.isPanelOpen()
            return .object([
                "ok": .bool(true),
                "panelOpen": .bool(panelOpen),
                "granted": .array(grantedPermissions.map { .string($0) }),
            ])
        case "log":
            logNotification(request.params)
            return .object([:])
        case "notify":
            try await requirePermission("notify")
            let params = try requireParams(request.params)
            guard let message = params["message"]?.stringValue else {
                throw invalidParams("notify.message must be a string")
            }
            if let level = params["level"]?.stringValue, !["info", "warning", "error"].contains(level) {
                throw invalidParams("notify.level must be info, warning or error")
            }
            await bridge.notify(message)
            return .object([:])
        case "prompt":
            let params = try requireParams(request.params)
            guard let rawKind = params["kind"]?.stringValue,
                  let kind = PromptKind(rawValue: rawKind),
                  kind != .choice else {
                throw invalidParams("prompt.kind must be text, secure_text or confirm")
            }
            guard let title = params["title"]?.stringValue else {
                throw invalidParams("prompt.title must be a string")
            }
            let placeholder = params["placeholder"]?.stringValue
            let validation: PromptValidation
            if params["validation"]?.stringValue == "branchName" {
                validation = .branchName
            } else {
                validation = .none
            }
            let value = await bridge.prompt(
                kind: kind,
                title: title,
                placeholder: placeholder,
                validation: validation
            )
            return .object([
                "value": .string(value ?? ""),
                "cancelled": .bool(value == nil),
            ])
        case "pickFiles":
            let params = request.params?.objectValue ?? [:]
            let title = params["title"]?.stringValue ?? "Choose Files"
            let multiple = params["multiple"]?.boolValue ?? false
            var extensions: [String] = []
            if let raw = params["extensions"] {
                guard let array = raw.arrayValue else {
                    throw invalidParams("pickFiles.extensions must be an array of strings")
                }
                for item in array {
                    guard let value = item.stringValue else {
                        throw invalidParams("pickFiles.extensions must be an array of strings")
                    }
                    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        .lowercased()
                    if !normalized.isEmpty { extensions.append(normalized) }
                }
            }
            let paths = await bridge.pickFiles(title: title, multiple: multiple, extensions: extensions) ?? []
            return .object([
                "paths": .array(paths.map { .string($0) }),
                "cancelled": .bool(paths.isEmpty),
            ])
        case "pickDirectory":
            let params = request.params?.objectValue ?? [:]
            let title = params["title"]?.stringValue ?? "Choose Folder"
            let path = await bridge.pickDirectory(title: title)
            var object: [String: JSONValue] = ["cancelled": .bool(path == nil || path?.isEmpty == true)]
            if let path, !path.isEmpty { object["path"] = .string(path) }
            return .object(object)
        case "confirm":
            let params = try requireParams(request.params)
            guard let title = params["title"]?.stringValue else {
                throw invalidParams("confirm.title must be a string")
            }
            let confirmed = await bridge.confirm(
                title: title,
                message: params["message"]?.stringValue,
                confirmTitle: params["confirmTitle"]?.stringValue,
                destructive: params["destructive"]?.boolValue ?? false
            )
            return .object(["confirmed": .bool(confirmed)])
        case "readClipboard":
            try await requirePermission("clipboard")
            let params = try requireParams(request.params)
            guard let rawKind = params["kind"]?.stringValue,
                  let kind = ClipboardKind(rawValue: rawKind),
                  kind == .text || kind == .image else {
                throw invalidParams("readClipboard.kind must be text or image")
            }
            let concealedOk = params["concealedOk"]?.boolValue ?? false
            let result = await bridge.readClipboard(kind: kind, concealedOk: concealedOk)
            var object: [String: JSONValue] = ["concealed": .bool(result?.concealed ?? false)]
            if let text = result?.text { object["text"] = .string(text) }
            if let base64 = result?.base64 { object["base64"] = .string(base64) }
            return .object(object)
        case "writeClipboard":
            try await requirePermission("clipboard")
            let params = try requireParams(request.params)
            let text = params["text"]?.stringValue
            let base64 = params["base64"]?.stringValue
            guard (text != nil) != (base64 != nil) else {
                throw invalidParams("writeClipboard needs exactly one of text or base64")
            }
            let concealed = params["concealed"]?.boolValue ?? false
            let clearAfterMs = params["clearAfterMs"]?.intValue
            if let text {
                await bridge.writeClipboardText(text, concealed: concealed, clearAfterMs: clearAfterMs)
                return .object([:])
            }
            if let base64 {
                guard Data(base64Encoded: base64) != nil else {
                    throw invalidParams("writeClipboard.base64 is not valid base64")
                }
                let ok = await bridge.writeClipboardImage(base64, concealed: concealed, clearAfterMs: clearAfterMs)
                if !ok {
                    throw JSONRPCError(code: .internalError, message: "Could not write the clipboard image")
                }
                return .object([:])
            }
            throw invalidParams("writeClipboard needs text or base64")
        case "openTerminal":
            try await requirePermission("terminal")
            let params = try requireParams(request.params)
            guard let command = params["command"]?.arrayValue?.compactMap(\.stringValue), !command.isEmpty else {
                throw invalidParams("openTerminal.command must be a non-empty array of strings")
            }
            let opened = await bridge.openTerminal(
                command: command,
                cwd: params["cwd"]?.stringValue,
                title: params["title"]?.stringValue
            )
            return .object(["ok": .bool(opened)])
        case "openPath":
            try await requirePermission("files.read")
            let params = try requireParams(request.params)
            guard let path = params["path"]?.stringValue, !path.isEmpty else {
                throw invalidParams("openPath.path must be a non-empty string")
            }
            let opened = await bridge.openPath(path)
            return .object(["ok": .bool(opened)])
        case "revealPath":
            try await requirePermission("files.read")
            let params = try requireParams(request.params)
            guard let path = params["path"]?.stringValue, !path.isEmpty else {
                throw invalidParams("revealPath.path must be a non-empty string")
            }
            let revealed = await bridge.revealPath(path)
            return .object(["ok": .bool(revealed)])
        case "capture":
            guard manifest.capabilities.contains("capture") else {
                throw JSONRPCError(
                    code: .permissionDenied,
                    message: "Plugin '\(manifest.id)' does not declare the 'capture' capability"
                )
            }
            let params = try requireParams(request.params)
            guard let op = params["op"]?.stringValue else {
                throw invalidParams("capture.op is required")
            }
            switch op {
            case "state":
                guard let state = await bridge.captureState() else { return .object([:]) }
                return state.jsonValue
            case "begin":
                try await requirePermission("notify")
                guard let mode = params["mode"]?.stringValue,
                      ["screen", "region", "window", "recording"].contains(mode) else {
                    throw invalidParams("capture.begin mode must be screen, region, window or recording")
                }
                let annotate = params["annotate"]?.boolValue ?? false
                let ok = await bridge.beginCapture(mode: mode, annotate: annotate)
                return .object(["ok": .bool(ok)])
            case "stop":
                try await requirePermission("notify")
                if let path = await bridge.stopCaptureRecording() {
                    return .object(["ok": .bool(true), "path": .string(path)])
                }
                return .object(["ok": .bool(false)])
            case "recognize":
                try await requirePermission("notify")
                let openLink = params["openLink"]?.boolValue ?? false
                if let message = await bridge.recognizeLastScreenshot(openLink: openLink) {
                    return .object(["message": .string(message)])
                }
                return .object([:])
            default:
                throw invalidParams("capture.op must be state, begin, stop or recognize")
            }
        case "theme":
            let params = try requireParams(request.params)
            guard let op = params["op"]?.stringValue, ["current", "list"].contains(op) else {
                throw invalidParams("theme.op must be current or list")
            }
            if op == "current" {
                if let id = await bridge.currentTheme() {
                    return .object(["id": .string(id)])
                }
                return .object([:])
            }
            let themes = await bridge.listThemes()
            return .object(["themes": .array(themes.map { .string($0) })])
        case "secret":
            let params = try requireParams(request.params)
            guard let op = params["op"]?.stringValue, ["get", "set", "delete"].contains(op) else {
                throw invalidParams("secret.op must be get, set or delete")
            }
            guard let key = params["key"]?.stringValue, !key.isEmpty else {
                throw invalidParams("secret.key must be a non-empty string")
            }
            let permission = PluginPermissions.secretPrefix + key
            guard PluginPermissions.isValid(permission) else {
                throw invalidParams("secret.key is not valid")
            }
            try await requirePermission(permission)
            switch op {
            case "get":
                if let value = try await store.secret(pluginID: manifest.id, key: key) {
                    return .object(["value": .string(value)])
                }
                return .object([:])
            case "set":
                guard let value = params["value"]?.stringValue else {
                    throw invalidParams("secret.set needs a string value")
                }
                try await store.setSecret(value, pluginID: manifest.id, key: key)
                return .object([:])
            default:
                try await store.deleteSecret(pluginID: manifest.id, key: key)
                return .object([:])
            }
        default:
            if let prefix = request.method.split(separator: ".").first,
               PluginCapabilities.supported.contains(String(prefix)) {
                throw JSONRPCError(
                    code: .unsupportedCapability,
                    message: "Unsupported capability method '\(request.method)'"
                )
            }
            throw JSONRPCError(
                code: .methodNotFound,
                message: "Method not found: \(request.method)"
            )
        }
    }

    private func requireParams(_ params: JSONValue?) throws -> [String: JSONValue] {
        guard case .object(let object)? = params else {
            throw invalidParams("params must be an object")
        }
        return object
    }

    private func invalidParams(_ message: String) -> JSONRPCError {
        JSONRPCError(code: .invalidParams, message: message)
    }

    private func logNotification(_ params: JSONValue?) {
        guard let object = params?.objectValue,
              let message = object["message"]?.stringValue else {
            Log.shared.warn("Malformed log notification", source: "plugin:\(manifest.id)")
            return
        }
        let level = object["level"]?.stringValue ?? "info"
        let mapped: String
        switch level {
        case "error": mapped = "error"
        case "warning", "warn": mapped = "warn"
        default: mapped = "info"
        }
        Log.shared.write(mapped, message, source: "plugin:\(manifest.id)")
    }

    private func permissionErrorRow(message: String) -> PaletteItem {
        PaletteItem(
            id: "permission-denied",
            title: "Permission required",
            subtitle: message,
            icon: .symbol("lock.fill"),
            badge: "PERMISSION",
            actions: [PaletteAction(
                id: "open-settings",
                title: "Open Settings",
                kind: .custom,
                value: .text("plugins")
            )],
            providerID: manifest.id,
            providerName: manifest.name
        )
    }

    // MARK: - Failure bookkeeping

    private func recordQuerySuccess() {
        consecutiveFailures = 0
        restartDelay = 0
        crashedAt = nil
        if phase == .ready, degradedReason == nil, incompatibleReason == nil {
            onStatusChange(.ready)
        }
    }

    private func recordQueryFailure(reason: String) {
        consecutiveFailures += 1
        if consecutiveFailures >= 3 {
            consecutiveFailures = 0
            markDegraded(reason: reason)
        }
    }

    private func markDegraded(reason: String) {
        degradedReason = reason
        recordDiagnostic(
            .error,
            "Plugin '\(manifest.id)' is degraded after 3 consecutive failures: \(reason)"
        )
        onStatusChange(.degraded(reason))
    }

    private func recordDiagnostic(_ level: DiagnosticLevel, _ message: String) {
        onDiagnostic(Diagnostic(level, message, source: "plugins"))
    }

    private func mapRPCError(_ error: JSONRPCError) -> ProviderError {
        switch error.code {
        case JSONRPCErrorCode.cancelled.rawValue:
            return .cancelled
        case JSONRPCErrorCode.timeout.rawValue:
            return .timedOut
        case JSONRPCErrorCode.permissionDenied.rawValue:
            return .unauthorized
        default:
            return .failed("\(error.message) (code \(error.code))")
        }
    }

    // MARK: - Writing

    private func write(request: JSONRPCRequest) {
        do {
            write(try JSONRPCCodec.encode(request))
        } catch {
            Log.shared.warn("Could not encode request: \(error.localizedDescription)", source: "plugin:\(manifest.id)")
        }
    }

    private func write(notification: JSONRPCNotification) {
        do {
            write(try JSONRPCCodec.encode(notification))
        } catch {
            Log.shared.warn("Could not encode notification: \(error.localizedDescription)", source: "plugin:\(manifest.id)")
        }
    }

    private func write(response: JSONRPCResponse) {
        do {
            write(try JSONRPCCodec.encode(response))
        } catch {
            Log.shared.warn("Could not encode response: \(error.localizedDescription)", source: "plugin:\(manifest.id)")
        }
    }

    private func sendErrorResponse(id: JSONRPCID?, error: JSONRPCError) {
        write(JSONRPCCodec.encodeError(id: id, error: error))
    }

    private func write(_ data: Data) {
        let fd = inputFD
        guard fd >= 0 else { return }
        let pluginID = manifest.id
        writeQueue.async {
            let written = ProcessRunner.writeAll(data, to: fd)
            if written < data.count {
                Log.shared.warn(
                    "Plugin '\(pluginID)' closed stdin; dropped \(data.count - written) bytes",
                    source: "plugin:\(pluginID)"
                )
            }
        }
    }
}

/// Thread-safe NDJSON frame decoder used by the stdout readability handler.
private final class JSONRPCStreamReader: @unchecked Sendable {
    private let lock = NSLock()
    private let decoder = JSONRPCStreamDecoder()
    private let onFrame: @Sendable (JSONRPCDecodedFrame) -> Void
    private var finished = false

    init(onFrame: @escaping @Sendable (JSONRPCDecodedFrame) -> Void) {
        self.onFrame = onFrame
    }

    func append(_ data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        let frames = decoder.append(data)
        lock.unlock()
        for frame in frames { onFrame(frame) }
    }

    func finish() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let frames = decoder.finish()
        lock.unlock()
        for frame in frames { onFrame(frame) }
    }
}

extension Duration {
    var seconds: TimeInterval {
        let components = components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
