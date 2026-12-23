import Foundation
import Darwin

// MARK: - Errors

public enum PaletteSocketServerError: Error, LocalizedError, Equatable {
    case alreadyRunning(String)
    case pathExists(String)
    case pathTooLong(String)
    case system(String, Int32)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning(let path):
            return "A Palette socket server is already running at \(path)"
        case .pathExists(let path):
            return "Refusing to replace non-socket path: \(path)"
        case .pathTooLong(let path):
            return "Socket path is too long for sockaddr_un: \(path)"
        case .system(let operation, let code):
            return "Socket \(operation) failed: \(String(cString: strerror(code))) (\(code))"
        }
    }
}

// MARK: - Server

/// Minimal Unix-domain socket server speaking the NDJSON JSON-RPC 2.0 client
/// protocol (ARCHITECTURE-PLUGINS.md §8).
public final class PaletteSocketServer: @unchecked Sendable {
    public let path: String
    private let backend: PaletteSocketBackend

    private let lock = NSLock()
    private var listenerFD: Int32 = -1
    private var running = false
    private var stopRequested = false
    private var connections: [Int: ClientConnection] = [:]
    private var nextConnectionID = 0
    private var acceptSource: DispatchSourceRead?
    private var acceptCloseSignal: DispatchSemaphore?

    private let acceptQueue = DispatchQueue(label: "palette.socket.accept")
    private let acceptQueueKey = DispatchSpecificKey<Void>()

    public init(path: URL, backend: PaletteSocketBackend) {
        self.path = path.path
        self.backend = backend
        acceptQueue.setSpecific(key: acceptQueueKey, value: ())
    }

    public init(path: String, backend: PaletteSocketBackend) {
        self.path = path
        self.backend = backend
        acceptQueue.setSpecific(key: acceptQueueKey, value: ())
    }

    public convenience init(backend: PaletteSocketBackend, paths: PalettePaths = .resolve()) {
        self.init(path: paths.socketFile, backend: backend)
    }

    deinit {
        stop()
    }

    /// Binds the socket, removes a stale socket file, and starts accepting
    /// clients. Throws `alreadyRunning` when a live server owns the path.
    public func start() throws {
        lock.lock()
        if running || acceptSource != nil {
            lock.unlock()
            throw PaletteSocketServerError.alreadyRunning(path)
        }
        lock.unlock()

        guard let parent = parentDirectory(of: path) else {
            throw PaletteSocketServerError.pathTooLong(path)
        }
        try prepareParentDirectory(parent)
        try removeStaleSocketIfNeeded()

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw PaletteSocketServerError.system("socket", errno)
        }
        configureSocket(fd)

        var bound = false
        do {
            var address = try makeUnixSockaddr(path: path)
            let bindResult = withUnixSockaddr(&address) { pointer, length in
                Darwin.bind(fd, pointer, length)
            }
            guard bindResult == 0 else {
                throw PaletteSocketServerError.system("bind", errno)
            }
            bound = true
            guard chmod(path, 0o600) == 0 else {
                throw PaletteSocketServerError.system("chmod", errno)
            }
            guard listen(fd, 64) == 0 else {
                throw PaletteSocketServerError.system("listen", errno)
            }
            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
        } catch {
            Darwin.close(fd)
            if bound {
                unlink(path)
            }
            throw error
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        let closeSignal = DispatchSemaphore(value: 0)
        source.setEventHandler { [weak self] in
            self?.drainAccept(fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
            closeSignal.signal()
        }

        lock.lock()
        listenerFD = fd
        running = true
        stopRequested = false
        acceptSource = source
        acceptCloseSignal = closeSignal
        source.resume()
        lock.unlock()
    }

    /// Closes the listener and all clients, then unlinks this server's socket
    /// file. Safe to call more than once.
    public func stop() {
        lock.lock()
        stopRequested = true
        guard let source = acceptSource else {
            lock.unlock()
            return
        }
        let closeSignal = acceptCloseSignal
        acceptSource = nil
        acceptCloseSignal = nil
        let active = Array(connections.values)
        lock.unlock()

        for connection in active {
            connection.shutdown()
        }
        source.cancel()
        if let closeSignal,
           DispatchQueue.getSpecific(key: acceptQueueKey) == nil {
            _ = closeSignal.wait(timeout: .now() + .seconds(1))
        }
        unlink(path)

        lock.lock()
        let remaining = Array(connections.values)
        connections.removeAll()
        listenerFD = -1
        running = false
        lock.unlock()
        for connection in remaining {
            connection.shutdown()
        }
    }

    // MARK: Setup helpers

    private func parentDirectory(of path: String) -> String? {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        return parent.isEmpty ? "/" : parent
    }

    private func prepareParentDirectory(_ parent: String) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: parent, isDirectory: &isDirectory)
        if !exists {
            try fm.createDirectory(
                atPath: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(parent, 0o700)
            return
        }
        guard isDirectory.boolValue else {
            throw PaletteSocketServerError.system("prepare parent directory", ENOTDIR)
        }
        // Never tighten shared system directories such as /tmp.
        let standardized = URL(fileURLWithPath: parent).standardizedFileURL.path
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path
        let protected: Set<String> = ["/", "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", tempRoot]
        if !protected.contains(standardized) {
            _ = chmod(parent, 0o700)
        }
    }

    private func removeStaleSocketIfNeeded() throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw PaletteSocketServerError.system("lstat", errno)
        }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else {
            throw PaletteSocketServerError.pathExists(path)
        }

        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else {
            throw PaletteSocketServerError.system("socket", errno)
        }
        configureSocket(probe)
        defer { Darwin.close(probe) }

        var address = try makeUnixSockaddr(path: path)
        let result = withUnixSockaddr(&address) { pointer, length in
            Darwin.connect(probe, pointer, length)
        }
        if result == 0 {
            throw PaletteSocketServerError.alreadyRunning(path)
        }
        let code = errno
        switch code {
        case ECONNREFUSED, ENOENT, ENOTSOCK:
            guard unlink(path) == 0 || errno == ENOENT else {
                throw PaletteSocketServerError.system("unlink", errno)
            }
        default:
            throw PaletteSocketServerError.system("connect", code)
        }
    }

    // MARK: Accept

    private func drainAccept(_ listenFD: Int32) {
        while true {
            lock.lock()
            let shouldStop = stopRequested
            lock.unlock()
            if shouldStop { return }

            let clientFD = accept(listenFD, nil, nil)
            if clientFD >= 0 {
                // The listener is nonblocking; clear the inherited flag so the
                // per-client reader and writer stay blocking.
                let flags = fcntl(clientFD, F_GETFL, 0)
                if flags >= 0 {
                    _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
                }
                guard isSameUserPeer(clientFD) else {
                    Darwin.close(clientFD)
                    continue
                }
                configureSocket(clientFD)
                register(clientFD: clientFD)
                continue
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            if errno == ECONNABORTED { continue }
            return
        }
    }

    /// Only same-user peers may talk to the Palette socket.
    private func isSameUserPeer(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return false }
        return uid == geteuid()
    }

    private func register(clientFD: Int32) {
        lock.lock()
        nextConnectionID += 1
        let id = nextConnectionID
        let connection = ClientConnection(id: id, fd: clientFD, backend: backend)
        connections[id] = connection
        lock.unlock()

        connection.start { [weak self] in
            self?.removeConnection(id: id)
        }
    }

    private func removeConnection(id: Int) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
    }
}

// MARK: - POSIX helpers

func configureSocket(_ fd: Int32) {
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

func makeUnixSockaddr(path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [0]
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count <= capacity else {
        throw PaletteSocketServerError.pathTooLong(path)
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
            for (index, byte) in bytes.enumerated() {
                destination[index] = CChar(bitPattern: byte)
            }
        }
    }
    return address
}

func withUnixSockaddr<R>(
    _ address: inout sockaddr_un,
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R
) rethrows -> R {
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    return try withUnsafePointer(to: &address) { pointer in
        try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            try body(sockaddrPointer, length)
        }
    }
}

// MARK: - Connection

private final class WatchSubscription: @unchecked Sendable {
    let watchId: String
    let requestQuery: String
    let lock = NSLock()
    var task: Task<Void, Never>?
    var finished = false
    var cancelled = false
    var lastItems: [JSONValue] = []
    var lastParsed: PaletteParsedQuery?

    init(watchId: String, query: String) {
        self.watchId = watchId
        self.requestQuery = query
    }
}

private final class ClientConnection: @unchecked Sendable {
    private let id: Int
    private var fd: Int32
    private let backend: PaletteSocketBackend
    private let lock = NSLock()
    private let writeLock = NSLock()
    private let readQueue: DispatchQueue
    private let decoder = JSONRPCStreamDecoder()

    private var closed = false
    private var handshaked = false
    private var clientInfo: PaletteClientInfo?
    private var activeWriters = 0
    private var closePending = false
    private var watches: [String: WatchSubscription] = [:]
    private var inFlight: [JSONRPCID: InFlightRequest] = [:]
    private var nextRequestToken = 0
    private var onClose: (@Sendable () -> Void)?

    private struct InFlightRequest {
        let token: Int
        let task: Task<Void, Never>
    }

    init(id: Int, fd: Int32, backend: PaletteSocketBackend) {
        self.id = id
        self.fd = fd
        self.backend = backend
        self.readQueue = DispatchQueue(label: "palette.socket.client.\(id)")
    }

    func start(onClose: @escaping @Sendable () -> Void) {
        lock.lock()
        self.onClose = onClose
        lock.unlock()
        readQueue.async { [weak self] in
            self?.readLoop()
        }
    }

    /// Interrupts blocking reads/writes without closing the descriptor; the
    /// read loop owns the final close once writers drain.
    func shutdown() {
        lock.lock()
        if !closed, fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
        }
        lock.unlock()
    }

    // MARK: Reader

    private func readLoop() {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            lock.lock()
            let currentFD = fd
            let isClosed = closed
            lock.unlock()
            if isClosed || currentFD < 0 { break }

            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                recv(currentFD, pointer.baseAddress, pointer.count, 0)
            }
            if count > 0 {
                let frames = decoder.append(Data(buffer[0..<Int(count)]))
                for frame in frames {
                    handle(frame)
                }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        for frame in decoder.finish() {
            handle(frame)
        }
        finish()
    }

    private func finish() {
        lock.lock()
        closed = true
        let currentFD = fd
        if currentFD >= 0 {
            Darwin.shutdown(currentFD, SHUT_RDWR)
        }
        let subscriptions = Array(watches.values)
        watches.removeAll()
        let requests = Array(inFlight.values)
        inFlight.removeAll()
        var fdToClose: Int32 = -1
        if activeWriters == 0, fd >= 0 {
            fdToClose = fd
            fd = -1
            closePending = false
        } else if fd >= 0 {
            closePending = true
        }
        let callback = onClose
        onClose = nil
        lock.unlock()

        for subscription in subscriptions {
            subscription.lock.lock()
            subscription.cancelled = true
            let task = subscription.task
            subscription.lock.unlock()
            task?.cancel()
        }
        for request in requests {
            request.task.cancel()
        }
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
        callback?()
    }

    // MARK: Framing

    private func handle(_ frame: JSONRPCDecodedFrame) {
        switch frame {
        case .failure(let error, let id):
            respondError(id, error)
        case .message(let message):
            switch message {
            case .request(let request):
                handleRequest(request)
            case .notification(let notification):
                handleNotification(notification)
            case .response:
                break
            }
        }
    }

    private func send(_ data: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }

        lock.lock()
        if closed || fd < 0 {
            lock.unlock()
            return
        }
        activeWriters += 1
        let currentFD = fd
        lock.unlock()

        var failed = false
        var offset = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < data.count {
                let written = Darwin.send(currentFD, base.advanced(by: offset), data.count - offset, 0)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    failed = true
                    break
                }
            }
        }

        lock.lock()
        activeWriters -= 1
        var fdToClose: Int32 = -1
        if failed {
            closed = true
            Darwin.shutdown(currentFD, SHUT_RDWR)
        }
        if closePending && activeWriters == 0 && fd >= 0 {
            fdToClose = fd
            fd = -1
            closePending = false
        }
        lock.unlock()

        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    private func respond(_ id: JSONRPCID, result: JSONValue) {
        guard let data = try? JSONRPCCodec.encode(JSONRPCResponse(id: id, result: result)) else { return }
        send(data)
    }

    private func respondError(_ id: JSONRPCID?, _ error: JSONRPCError) {
        send(JSONRPCCodec.encodeError(id: id, error: error))
    }

    private func markHandshaked(client: PaletteClientInfo) {
        lock.lock()
        handshaked = true
        clientInfo = client
        lock.unlock()
    }

    private func isHandshaked() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handshaked && !closed
    }

    private func currentClient() -> PaletteClientInfo? {
        lock.lock()
        defer { lock.unlock() }
        return clientInfo
    }

    // MARK: Dispatch

    private func handleRequest(_ request: JSONRPCRequest) {
        switch request.method {
        case PaletteSocketProtocol.initializeMethod:
            launchRequest(id: request.id) { [weak self] in
                await self?.handleInitialize(request)
            }
        case PaletteSocketProtocol.watchMethod:
            handleWatch(request)
        case PaletteSocketProtocol.cancelMethod:
            handleCancel(request: request)
        default:
            guard isHandshaked() else {
                respondError(request.id, JSONRPCError(code: .notReady, message: "Not ready: send initialize first"))
                return
            }
            launchRequest(id: request.id) { [weak self] in
                await self?.handleOrdinaryRequest(request)
            }
        }
    }

    private func launchRequest(id: JSONRPCID, _ operation: @escaping @Sendable () async -> Void) {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        nextRequestToken += 1
        let token = nextRequestToken
        let task = Task { [weak self] in
            await operation()
            self?.requestFinished(id: id, token: token)
        }
        inFlight[id] = InFlightRequest(token: token, task: task)
        lock.unlock()
    }

    private func requestFinished(id: JSONRPCID, token: Int) {
        lock.lock()
        if inFlight[id]?.token == token {
            inFlight.removeValue(forKey: id)
        }
        lock.unlock()
    }

    private func cancelInFlight(id: JSONRPCID) -> Bool {
        lock.lock()
        let request = inFlight.removeValue(forKey: id)
        lock.unlock()
        guard let request else { return false }
        request.task.cancel()
        return true
    }

    private func handleNotification(_ notification: JSONRPCNotification) {
        if notification.method == PaletteSocketProtocol.cancelMethod {
            handleCancel(notification: notification)
        }
        // Notifications never get a response; unknown ones are ignored.
    }

    private func handleInitialize(_ request: JSONRPCRequest) async {
        do {
            let object = try paramsObject(request.params)
            var client = PaletteClientInfo(
                name: PaletteSocketProtocol.defaultClientName,
                version: PaletteSocketProtocol.defaultClientVersion
            )
            if let rawClient = object["client"] {
                guard let parsed = PaletteClientInfo(jsonValue: rawClient) else {
                    throw JSONRPCError(code: .invalidParams, message: "initialize client must be {name, version}")
                }
                client = parsed
            }
            if let rawProtocol = object["protocol"] {
                guard let value = rawProtocol.intValue else {
                    throw JSONRPCError(code: .invalidParams, message: "initialize protocol must be an integer")
                }
                guard value == PaletteSocketProtocol.version else {
                    throw JSONRPCError(
                        code: .unsupportedProtocolVersion,
                        message: "Unsupported protocol version \(value) (expected \(PaletteSocketProtocol.version))"
                    )
                }
            }
            let result = try await backend.initialize(client: client)
            markHandshaked(client: client)
            respond(request.id, result: result.jsonValue)
        } catch {
            respondError(request.id, rpcError(error))
        }
    }

    private func handleOrdinaryRequest(_ request: JSONRPCRequest) async {
        do {
            let result = try await dispatch(request)
            respond(request.id, result: result)
        } catch {
            respondError(request.id, rpcError(error))
        }
    }

    private func dispatch(_ request: JSONRPCRequest) async throws -> JSONValue {
        switch request.method {
        case PaletteSocketProtocol.searchMethod:
            let object = try paramsObject(request.params)
            let parsed = try parseSearchRequest(object)
            return try await backend.search(parsed).jsonValue

        case PaletteSocketProtocol.actionMethod:
            let object = try paramsObject(request.params)
            guard let item = object["item"] else {
                throw JSONRPCError(code: .invalidParams, message: "action requires item")
            }
            switch item {
            case .string(let value) where !value.isEmpty:
                break
            case .object:
                break
            default:
                throw JSONRPCError(code: .invalidParams, message: "item must be a non-empty id string or a row object")
            }
            var action: String?
            if let rawAction = object["action"] {
                guard let value = rawAction.stringValue, !value.isEmpty else {
                    throw JSONRPCError(code: .invalidParams, message: "action must be a non-empty string")
                }
                action = value
            }
            return try await backend.action(item: item, action: action).jsonValue

        case PaletteSocketProtocol.pluginsListMethod:
            _ = try paramsObject(request.params)
            return try await backend.pluginsList().jsonValue

        case PaletteSocketProtocol.pluginsEnableMethod:
            let object = try paramsObject(request.params)
            let id = try requiredString(object, key: "id", method: request.method)
            return try await backend.pluginsEnable(id: id).jsonValue

        case PaletteSocketProtocol.pluginsDisableMethod:
            let object = try paramsObject(request.params)
            let id = try requiredString(object, key: "id", method: request.method)
            return try await backend.pluginsDisable(id: id).jsonValue

        case PaletteSocketProtocol.pluginsValidateMethod:
            let object = try paramsObject(request.params)
            var path: String?
            if let raw = object["path"] {
                guard let value = raw.stringValue, !value.isEmpty else {
                    throw JSONRPCError(code: .invalidParams, message: "path must be a non-empty string")
                }
                path = value
            }
            return try await backend.pluginsValidate(path: path).jsonValue

        case PaletteSocketProtocol.clipboardReadMethod:
            let object = try paramsObject(request.params)
            var kind: String?
            if let rawKind = object["kind"] {
                guard let value = rawKind.stringValue, value == "text" || value == "image" else {
                    throw JSONRPCError(code: .invalidParams, message: "kind must be \"text\" or \"image\"")
                }
                kind = value
            }
            var concealedOk = false
            if let raw = object["concealedOk"] {
                guard let value = raw.boolValue else {
                    throw JSONRPCError(code: .invalidParams, message: "concealedOk must be a boolean")
                }
                concealedOk = value
            }
            let result = try await backend.clipboardRead(kind: kind, concealedOk: concealedOk)
            var payload: [String: JSONValue] = ["concealed": .bool(result.concealed)]
            if let text = result.text {
                payload["text"] = .string(text)
            }
            if let base64 = result.base64 {
                payload["base64"] = .string(base64)
            }
            return .object(payload)

        case PaletteSocketProtocol.clipboardWriteMethod:
            let object = try paramsObject(request.params)
            var text: String?
            if let raw = object["text"] {
                guard let value = raw.stringValue else {
                    throw JSONRPCError(code: .invalidParams, message: "text must be a string")
                }
                text = value
            }
            var base64: String?
            if let raw = object["base64"] {
                guard let value = raw.stringValue else {
                    throw JSONRPCError(code: .invalidParams, message: "base64 must be a string")
                }
                base64 = value
            }
            guard (text != nil) != (base64 != nil) else {
                throw JSONRPCError(code: .invalidParams, message: "clipboard.write requires exactly one of text or base64")
            }
            var concealed = false
            if let raw = object["concealed"] {
                guard let value = raw.boolValue else {
                    throw JSONRPCError(code: .invalidParams, message: "concealed must be a boolean")
                }
                concealed = value
            }
            var clearAfterMs: Int?
            if let raw = object["clearAfterMs"] {
                guard let value = raw.intValue, value >= 0 else {
                    throw JSONRPCError(code: .invalidParams, message: "clearAfterMs must be a non-negative integer")
                }
                clearAfterMs = value
            }
            try await backend.clipboardWrite(
                text: text,
                base64: base64,
                concealed: concealed,
                clearAfterMs: clearAfterMs
            )
            return .object([:])

        case PaletteSocketProtocol.themeCurrentMethod:
            _ = try paramsObject(request.params)
            if let id = try await backend.themeCurrent() {
                return .object(["id": .string(id)])
            }
            return .object([:])

        case PaletteSocketProtocol.themeListMethod:
            _ = try paramsObject(request.params)
            let themes = try await backend.themeList()
            return .object(["themes": .array(themes.map { .string($0) })])

        case PaletteSocketProtocol.themeApplyMethod:
            let object = try paramsObject(request.params)
            let id = try requiredString(object, key: "id", method: request.method)
            let ok = try await backend.themeApply(id: id)
            return .object(["ok": .bool(ok)])

        default:
            guard let agentBackend = backend as? PaletteAgentSocketBackend else {
                throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(request.method)")
            }
            let object = try paramsObject(request.params)
            return try await agentBackend.handleAgentMethod(
                request.method,
                params: .object(object),
                client: currentClient()
            )
        }
    }

    // MARK: Watch

    private func handleWatch(_ request: JSONRPCRequest) {
        guard isHandshaked() else {
            respondError(request.id, JSONRPCError(code: .notReady, message: "Not ready: send initialize first"))
            return
        }
        let parsed: PaletteSearchRequest
        do {
            let object = try paramsObject(request.params)
            parsed = try parseSearchRequest(object)
        } catch {
            respondError(request.id, rpcError(error))
            return
        }

        let watchId = request.id.description
        cancelWatch(watchId: watchId, emitCancelled: false)

        let subscription = WatchSubscription(watchId: watchId, query: parsed.query)
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        watches[watchId] = subscription
        lock.unlock()

        respond(request.id, result: .object(["ok": .bool(true), "watchId": .string(watchId)]))

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.backend.watch(parsed) { update in
                    self.emitWatch(update, subscription: subscription)
                }
                self.finishWatch(subscription: subscription, error: nil)
            } catch {
                self.finishWatch(subscription: subscription, error: error)
            }
        }

        subscription.lock.lock()
        subscription.task = task
        let shouldCancel = subscription.cancelled
        subscription.lock.unlock()
        if shouldCancel {
            task.cancel()
        }
    }

    private func emitWatch(_ update: PaletteWatchUpdate, subscription: WatchSubscription) {
        subscription.lock.lock()
        if subscription.finished || subscription.cancelled {
            subscription.lock.unlock()
            return
        }
        subscription.lastItems = update.items
        if let parsed = update.parsed {
            subscription.lastParsed = parsed
        }
        let isFinal = update.isFinal
        if isFinal {
            subscription.finished = true
        }
        let watchId = subscription.watchId
        let requestQuery = subscription.requestQuery
        subscription.lock.unlock()

        var forwarded = update
        forwarded.watchId = watchId
        if forwarded.query == nil {
            forwarded.query = requestQuery
        }
        if let data = try? JSONRPCCodec.encode(
            JSONRPCNotification(
                method: PaletteSocketProtocol.searchNotificationMethod,
                params: forwarded.jsonValue
            )
        ) {
            send(data)
        }
        if isFinal {
            removeWatch(watchId: watchId, subscription: subscription)
        }
    }

    private func finishWatch(subscription: WatchSubscription, error: Error?) {
        let watchId = subscription.watchId
        subscription.lock.lock()
        if subscription.finished || subscription.cancelled {
            subscription.lock.unlock()
            removeWatch(watchId: watchId, subscription: subscription)
            return
        }
        if Task.isCancelled || error is CancellationError {
            subscription.cancelled = true
            subscription.lock.unlock()
            removeWatch(watchId: watchId, subscription: subscription)
            return
        }
        subscription.finished = true
        let items = subscription.lastItems
        let parsed = subscription.lastParsed
        let query = subscription.requestQuery
        subscription.lock.unlock()

        let update = PaletteWatchUpdate(
            watchId: watchId,
            items: items,
            partial: false,
            parsed: parsed,
            error: error.map { rpcError($0) },
            query: query
        )
        if let data = try? JSONRPCCodec.encode(
            JSONRPCNotification(
                method: PaletteSocketProtocol.searchNotificationMethod,
                params: update.jsonValue
            )
        ) {
            send(data)
        }
        removeWatch(watchId: watchId, subscription: subscription)
    }

    private func handleCancel(request: JSONRPCRequest) {
        guard isHandshaked() else {
            respondError(request.id, JSONRPCError(code: .notReady, message: "Not ready: send initialize first"))
            return
        }
        do {
            let object = try paramsObject(request.params)
            try cancelTarget(in: object)
            respond(request.id, result: .object(["ok": .bool(true)]))
        } catch {
            respondError(request.id, rpcError(error))
        }
    }

    private func handleCancel(notification: JSONRPCNotification) {
        guard isHandshaked() else { return }
        guard let object = try? paramsObject(notification.params) else { return }
        try? cancelTarget(in: object)
    }

    private func cancelTarget(in object: [String: JSONValue]) throws {
        if let watchId = object["watchId"]?.stringValue, !watchId.isEmpty {
            cancelWatch(watchId: watchId, emitCancelled: true)
            return
        }
        guard let raw = object["id"] else {
            throw JSONRPCError(code: .invalidParams, message: "cancel requires watchId (or id)")
        }
        guard let requestID = JSONRPCID(jsonValue: raw) else {
            throw JSONRPCError(code: .invalidParams, message: "cancel requires watchId (or id)")
        }
        if !cancelInFlight(id: requestID) {
            cancelWatch(watchId: requestID.description, emitCancelled: true)
        }
    }

    private func cancelWatch(watchId: String, emitCancelled: Bool) {
        lock.lock()
        let subscription = watches.removeValue(forKey: watchId)
        lock.unlock()
        guard let subscription else { return }

        subscription.lock.lock()
        let alreadyDone = subscription.finished || subscription.cancelled
        subscription.cancelled = true
        let task = subscription.task
        let items = subscription.lastItems
        let parsed = subscription.lastParsed
        let query = subscription.requestQuery
        subscription.lock.unlock()
        task?.cancel()

        guard emitCancelled, !alreadyDone else { return }
        let update = PaletteWatchUpdate(
            watchId: watchId,
            items: items,
            partial: false,
            parsed: parsed,
            error: JSONRPCError(code: .cancelled, message: "Cancelled"),
            query: query
        )
        if let data = try? JSONRPCCodec.encode(
            JSONRPCNotification(
                method: PaletteSocketProtocol.searchNotificationMethod,
                params: update.jsonValue
            )
        ) {
            send(data)
        }
    }

    private func removeWatch(watchId: String, subscription: WatchSubscription) {
        lock.lock()
        if watches[watchId] === subscription {
            watches.removeValue(forKey: watchId)
        }
        lock.unlock()
    }
}

// MARK: - Param parsing helpers

private func paramsObject(_ params: JSONValue?) throws -> [String: JSONValue] {
    guard let params else { return [:] }
    guard case .object(let object) = params else {
        throw JSONRPCError(code: .invalidParams, message: "params must be an object")
    }
    return object
}

private func requiredString(_ object: [String: JSONValue], key: String, method: String) throws -> String {
    guard let value = object[key]?.stringValue, !value.isEmpty else {
        throw JSONRPCError(code: .invalidParams, message: "\(method) requires \(key) (non-empty string)")
    }
    return value
}

private func parseSearchRequest(_ object: [String: JSONValue]) throws -> PaletteSearchRequest {
    guard let query = object["query"]?.stringValue else {
        throw JSONRPCError(code: .invalidParams, message: "query is required (string)")
    }
    var limit: Int?
    if let raw = object["limit"] {
        guard let value = raw.intValue, value >= 1 else {
            throw JSONRPCError(code: .invalidParams, message: "limit must be a positive integer")
        }
        limit = value
    }
    var bound: String?
    if let raw = object["bound"] {
        guard let value = raw.stringValue, !value.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "bound must be a non-empty string")
        }
        bound = value
    }
    return PaletteSearchRequest(query: query, limit: limit, bound: bound)
}

private func rpcError(_ error: Error) -> JSONRPCError {
    if let rpc = error as? JSONRPCError {
        return rpc
    }
    if error is CancellationError {
        return JSONRPCError(code: .cancelled, message: "Cancelled")
    }
    return JSONRPCError(code: .internalError, message: error.localizedDescription)
}
