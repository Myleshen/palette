import Foundation
import PaletteCore

/// Server-side plugin runtime: performs the RFC §3.2 handshake, dispatches
/// host requests concurrently and keeps the process alive until stdin closes.
public final class PluginServer: @unchecked Sendable {
    private enum Phase {
        case stopped
        case waitingHostInitialize
        case ready
    }

    public let declaration: PluginDeclaration
    private let handlers: PluginHandlers
    public let connection: PluginConnection
    private let inboundQueue = DispatchQueue(label: "dev.myleshen.palette.plugin.inbound")
    private let stateLock = NSLock()
    private var phase: Phase = .stopped
    private var hostInfo: PluginHostInfo?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var closeContinuation: CheckedContinuation<Void, Never>?
    private var didClose = false
    private var tasks: [JSONRPCID: Task<Void, Never>] = [:]

    public init(
        declaration: PluginDeclaration,
        handlers: PluginHandlers = PluginHandlers(),
        inputFD: Int32 = STDIN_FILENO,
        outputFD: Int32 = STDOUT_FILENO,
        ownsDescriptors: Bool = false
    ) {
        self.declaration = declaration
        self.handlers = handlers
        self.connection = PluginConnection(
            inputFD: inputFD,
            outputFD: outputFD,
            ownsDescriptors: ownsDescriptors
        )
    }

    /// Runs the plugin until stdin closes or the host stops it.
    public func run() async throws {
        stateLock.lock()
        guard phase == .stopped else {
            stateLock.unlock()
            return
        }
        phase = .waitingHostInitialize
        stateLock.unlock()

        connection.onMessage = { [weak self] message in
            guard let self else { return }
            self.inboundQueue.async { self.route(message) }
        }
        connection.onFailure = { [weak self] error, id in
            guard let self else { return }
            switch error.code {
            case JSONRPCErrorCode.invalidRequest.rawValue, JSONRPCErrorCode.parseError.rawValue:
                self.connection.sendError(id: id, error: error)
            default:
                break
            }
        }
        connection.onClose = { [weak self] in
            guard let self else { return }
            self.inboundQueue.async { self.finish() }
        }

        connection.start()
        connection.send(.notification(JSONRPCNotification(
            method: "initialize",
            params: declaration.initializeParams()
        )))

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stateLock.lock()
                if didClose {
                    stateLock.unlock()
                    continuation.resume(throwing: PluginConnection.ConnectionError.closed)
                    return
                }
                readyContinuation = continuation
                stateLock.unlock()
            }
        } catch {
            throw error
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stateLock.lock()
            if didClose {
                stateLock.unlock()
                continuation.resume()
                return
            }
            closeContinuation = continuation
            stateLock.unlock()
        }
    }

    public func stop() {
        finish()
    }

    // MARK: Routing

    private func route(_ message: JSONRPCMessage) {
        switch message {
        case .notification(let notification):
            handleNotification(notification)
        case .request(let request):
            handleRequest(request)
        case .response:
            break
        }
    }

    private func handleNotification(_ notification: JSONRPCNotification) {
        guard notification.method == "cancel" else { return }
        let object = notification.params?.objectValue ?? [:]
        guard let rawID = object["id"], let id = rpcID(rawID) else { return }
        let key = id.description
        stateLock.lock()
        let task = tasks[id]
        stateLock.unlock()
        task?.cancel()
        Task { [handlers] in
            await handlers.onCancel(key)
        }
    }

    private func handleRequest(_ request: JSONRPCRequest) {
        stateLock.lock()
        let currentPhase = phase
        let info = hostInfo
        stateLock.unlock()

        if request.method == "initialize" {
            guard currentPhase == .waitingHostInitialize else {
                connection.sendError(
                    id: request.id,
                    error: JSONRPCError(code: .invalidRequest, message: "duplicate initialize")
                )
                return
            }
            let task = Task { [weak self] in
                guard let self else { return }
                await self.handleHostInitialize(request)
            }
            stateLock.lock()
            tasks[request.id] = task
            stateLock.unlock()
            return
        }

        guard currentPhase == .ready, let info else {
            connection.sendError(
                id: request.id,
                error: JSONRPCError(code: .notReady, message: "not ready (no handshake yet)")
            )
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.dispatch(request: request, hostInfo: info)
        }
        stateLock.lock()
        tasks[request.id] = task
        stateLock.unlock()
    }

    private func handleHostInitialize(_ request: JSONRPCRequest) async {
        let params = request.params?.objectValue ?? [:]
        let protocolVersion = params["protocol"]?.intValue ?? 0
        guard protocolVersion == declaration.protocolVersion else {
            connection.sendError(
                id: request.id,
                error: JSONRPCError(
                    code: .unsupportedProtocolVersion,
                    message: "unsupported protocol version \(protocolVersion)"
                )
            )
            failReady(JSONRPCError(
                code: .unsupportedProtocolVersion,
                message: "unsupported host protocol version \(protocolVersion)"
            ))
            return
        }
        let info = PluginHostInfo.parse(request.params)
        stateLock.lock()
        hostInfo = info
        stateLock.unlock()
        await handlers.onInitialize(info)
        await handlers.onSettings(info)
        connection.sendResponse(id: request.id, result: .object([
            "protocol": .int(declaration.protocolVersion),
            "ok": .bool(true),
        ]))
        stateLock.lock()
        phase = .ready
        let continuation = readyContinuation
        readyContinuation = nil
        stateLock.unlock()
        continuation?.resume()
    }

    private func dispatch(request: JSONRPCRequest, hostInfo: PluginHostInfo) async {
        let correlationID = (request.params?.objectValue?["id"]).flatMap(rpcID)
        let context = PluginContext(
            connection: connection,
            hostInfo: hostInfo,
            requestID: request.id,
            correlationID: correlationID
        )
        do {
            let result: JSONValue
            switch request.method {
            case "search":
                let searchRequest = PluginSearchRequest.parse(requestID: request.id, params: request.params)
                let outcome = try await handlers.onSearch(searchRequest, context)
                if context.isSearchAcknowledged() {
                    // Already replied with the streaming acknowledgement.
                    finishTask(request.id)
                    return
                }
                let rows: [PluginRow]
                if case .rows(let items) = outcome { rows = items } else { rows = [] }
                result = .object([
                    "items": .array(rows.map(\.jsonValue)),
                    "partial": .bool(false),
                ])
            case "invoke":
                let invokeRequest = PluginInvokeRequest.parse(requestID: request.id, params: request.params)
                let reply = try await handlers.onInvoke(invokeRequest, context)
                result = reply.jsonValue
            case "reload":
                let params = request.params?.objectValue ?? [:]
                let reason = params["reason"]?.stringValue ?? "manual"
                if let settings = params["settings"]?.objectValue {
                    let updated = PluginHostInfo(
                        hostVersion: hostInfo.hostVersion,
                        granted: hostInfo.granted,
                        capabilities: hostInfo.capabilities,
                        triggers: hostInfo.triggers,
                        settings: settings,
                        raw: hostInfo.raw
                    )
                    stateLock.lock()
                    self.hostInfo = updated
                    stateLock.unlock()
                    await handlers.onSettings(updated)
                }
                await handlers.onReload(reason)
                result = .object(["ok": .bool(true)])
            default:
                if let handler = handlers.capabilityHandlers[request.method] {
                    result = try await handler(request.params, context)
                } else {
                    result = try await handlers.onRequest(request.method, request.params, context)
                }
            }
            if !context.hasResponded() {
                connection.sendResponse(id: request.id, result: result)
            }
        } catch let error as JSONRPCError {
            if !context.hasResponded() {
                connection.sendError(id: request.id, error: error)
            }
        } catch {
            if !context.hasResponded() {
                connection.sendError(
                    id: request.id,
                    error: JSONRPCError(code: .internalError, message: error.localizedDescription)
                )
            }
        }
        finishTask(request.id)
    }

    private func finishTask(_ id: JSONRPCID) {
        stateLock.lock()
        tasks.removeValue(forKey: id)
        stateLock.unlock()
    }

    private func failReady(_ error: Error) {
        stateLock.lock()
        let continuation = readyContinuation
        readyContinuation = nil
        stateLock.unlock()
        continuation?.resume(throwing: error)
    }

    private func finish() {
        stateLock.lock()
        guard !didClose else {
            stateLock.unlock()
            return
        }
        didClose = true
        phase = .stopped
        let ready = readyContinuation
        readyContinuation = nil
        let close = closeContinuation
        closeContinuation = nil
        let running = tasks
        tasks.removeAll()
        stateLock.unlock()
        for (_, task) in running { task.cancel() }
        ready?.resume(throwing: PluginConnection.ConnectionError.closed)
        close?.resume()
        Task { [handlers] in
            await handlers.onClose()
        }
    }
}
