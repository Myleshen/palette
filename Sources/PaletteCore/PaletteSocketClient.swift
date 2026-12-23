import Foundation
import Darwin

// MARK: - Errors

public enum PaletteSocketClientError: Error, LocalizedError, Equatable, Sendable {
    case notRunning
    case timeout
    case connectionClosed
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return PaletteSocketProtocol.notRunningMessage
        case .timeout:
            return "Connection timed out"
        case .connectionClosed:
            return "Connection closed"
        case .connectionFailed(let message):
            return "Connection failed: \(message)"
        }
    }
}

// MARK: - Watch state

private final class WatchState: @unchecked Sendable {
    let watchId: String
    let onUpdate: @Sendable (PaletteWatchUpdate) -> Void
    private let lock = NSLock()
    private var completed = false
    private var completion: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?

    init(watchId: String, onUpdate: @escaping @Sendable (PaletteWatchUpdate) -> Void) {
        self.watchId = watchId
        self.onUpdate = onUpdate
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var isCompleted: Bool {
        withLock { completed }
    }

    func complete(_ result: Result<Void, Error>) {
        let pendingWaiter = withLock { () -> CheckedContinuation<Void, Error>? in
            guard !completed else { return nil }
            completed = true
            completion = result
            let pending = waiter
            waiter = nil
            return pending
        }
        pendingWaiter?.resume(with: result)
    }

    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let immediate = withLock { () -> Result<Void, Error>? in
                    if completed { return completion ?? .success(()) }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiter = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            let pending = withLock { () -> CheckedContinuation<Void, Error>? in
                let pending = waiter
                waiter = nil
                return pending
            }
            pending?.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Pending requests


private final class PendingRequest: @unchecked Sendable {
    let continuation: CheckedContinuation<JSONValue, Error>

    init(continuation: CheckedContinuation<JSONValue, Error>) {
        self.continuation = continuation
    }
}

// MARK: - Watch handle

public final class PaletteSocketWatchHandle: @unchecked Sendable {
    private let client: PaletteSocketClient
    public let watchId: String
    private let state: WatchState
    private let cancelLock = NSLock()
    private var cancelled = false

    fileprivate init(client: PaletteSocketClient, watchId: String, state: WatchState) {
        self.client = client
        self.watchId = watchId
        self.state = state
    }

    /// Sends the `cancel` notification and finishes the local stream. Safe to
    /// call from a signal handler or another thread.
    public func cancel() {
        cancelLock.lock()
        if cancelled {
            cancelLock.unlock()
            return
        }
        cancelled = true
        cancelLock.unlock()
        client.cancelWatch(state, watchId: watchId)
        state.complete(.success(()))
    }

    /// Waits until the backend sends a final update, the watch is cancelled,
    /// or the connection closes.
    public func wait() async throws {
        try await state.wait()
    }
}

// MARK: - Client

/// Unix-domain socket client for the Palette socket protocol.
public final class PaletteSocketClient: @unchecked Sendable {
    public let path: String
    public let timeout: TimeInterval

    private let lock = NSLock()
    private let writeLock = NSLock()
    private var fd: Int32 = -1
    private var closed = true
    private var activeWriters = 0
    private var closePending = false
    private var nextID = 0
    private var pending: [JSONRPCID: PendingRequest] = [:]
    private var activeWatch: WatchState?

    public init(path: URL, timeout: TimeInterval = 5) {
        self.path = path.path
        self.timeout = timeout
    }

    public init(path: String, timeout: TimeInterval = 5) {
        self.path = path
        self.timeout = timeout
    }

    public convenience init(paths: PalettePaths = .resolve(), timeout: TimeInterval = 5) {
        self.init(path: paths.socketFile, timeout: timeout)
    }

    deinit {
        close()
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Connect

    /// Connects to the socket. Throws `.notRunning` when the socket is missing
    /// or refuses connections.
    public func connect() throws {
        lock.lock()
        if !closed {
            lock.unlock()
            return
        }
        lock.unlock()

        let descriptor = try Self.connectSocket(path: path, timeout: timeout)
        configureSocket(descriptor)

        lock.lock()
        fd = descriptor
        closed = false
        nextID = 0
        pending.removeAll()
        activeWatch = nil
        lock.unlock()

        DispatchQueue(label: "palette.socket.client.reader").async { [weak self] in
            self?.readLoop(descriptor: descriptor)
        }
    }

    /// Sends `initialize` and validates protocol version 1.
    public func handshake(client: PaletteClientInfo = .paletteCLI) async throws -> PaletteSocketInitializeResult {
        let params = JSONValue.object(["client": client.jsonValue])
        let raw = try await request(method: PaletteSocketProtocol.initializeMethod, params: params)
        guard let result = PaletteSocketInitializeResult(jsonValue: raw) else {
            throw JSONRPCError(code: .internalError, message: "Invalid initialize result")
        }
        guard result.protocolVersion == PaletteSocketProtocol.version else {
            close()
            throw JSONRPCError(
                code: .unsupportedProtocolVersion,
                message: "Unsupported protocol version \(result.protocolVersion) (expected \(PaletteSocketProtocol.version))"
            )
        }
        return result
    }

    public func close() {
        lock.lock()
        let currentFD = fd
        if currentFD >= 0 {
            Darwin.shutdown(currentFD, SHUT_RDWR)
        }
        closed = true
        lock.unlock()
    }

    // MARK: Requests and notifications

    public func notify(method: String, params: JSONValue? = nil) throws {
        let data = try JSONRPCCodec.encode(JSONRPCNotification(method: method, params: params))
        try writeFrame(data)
    }

    public func request(method: String, params: JSONValue? = nil, timeout: TimeInterval? = nil) async throws -> JSONValue {
        let id = nextRequestID()
        return try await request(id: id, method: method, params: params, timeout: timeout)
    }

    /// Raw request helper for agent methods; defaults to an empty params object.
    public func request(_ method: String, params: JSONValue = .object([:])) async throws -> JSONValue {
        try await request(method: method, params: params, timeout: nil)
    }

    private func nextRequestID() -> JSONRPCID {
        lock.lock()
        defer { lock.unlock() }
        nextID += 1
        return .string("c\(nextID)")
    }

    private func request(id: JSONRPCID, method: String, params: JSONValue?, timeout: TimeInterval? = nil) async throws -> JSONValue {
        let data = try JSONRPCCodec.encode(JSONRPCRequest(id: id, method: method, params: params))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                let outcome = withLock { () -> (accepted: Bool, closed: Bool) in
                    if closed { return (false, true) }
                    if Task.isCancelled { return (false, false) }
                    pending[id] = PendingRequest(continuation: continuation)
                    return (true, false)
                }
                guard outcome.accepted else {
                    continuation.resume(
                        throwing: outcome.closed ? PaletteSocketClientError.connectionClosed : CancellationError()
                    )
                    return
                }

                do {
                    try writeFrame(data)
                } catch {
                    resolvePending(id: id, result: .failure(error))
                    return
                }

                let limit = timeout ?? (PaletteSocketProtocol.agentApprovalMethods.contains(method)
                    ? PaletteSocketProtocol.agentApprovalTimeout
                    : self.timeout)
                DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [weak self] in
                    guard let self else { return }
                    self.resolvePending(
                        id: id,
                        result: .failure(JSONRPCError(code: .timeout, message: "Request timed out: \(method)")),
                        cancelServer: true
                    )
                }
            }
        } onCancel: {
            resolvePending(id: id, result: .failure(CancellationError()), cancelServer: true)
        }
    }

    /// Starts a watch. Returns after the server acknowledges the subscription;
    /// updates arrive through `onUpdate` until a final update or `cancel()`.
    public func watch(
        query: String,
        limit: Int? = nil,
        bound: String? = nil,
        onUpdate: @escaping @Sendable (PaletteWatchUpdate) -> Void
    ) async throws -> PaletteSocketWatchHandle {
        let id = nextRequestID()
        let state = WatchState(watchId: id.description, onUpdate: onUpdate)

        let previous = try withLock { () -> WatchState? in
            if closed { throw PaletteSocketClientError.connectionClosed }
            let previous = activeWatch
            activeWatch = state
            return previous
        }

        if let previous {
            previous.complete(.failure(JSONRPCError(code: .cancelled, message: "Replaced by a newer watch")))
            try? notify(
                method: PaletteSocketProtocol.cancelMethod,
                params: .object(["watchId": .string(previous.watchId)])
            )
        }

        do {
            let params = PaletteSearchRequest(query: query, limit: limit, bound: bound).jsonValue
            let result = try await request(id: id, method: PaletteSocketProtocol.watchMethod, params: params)
            guard let object = result.objectValue, object["ok"]?.boolValue == true else {
                throw JSONRPCError(code: .internalError, message: "Invalid watch response")
            }
            let watchId = object["watchId"]?.stringValue ?? id.description
            return PaletteSocketWatchHandle(client: self, watchId: watchId, state: state)
        } catch {
            withLock {
                if activeWatch === state {
                    activeWatch = nil
                }
            }
            state.complete(.failure(error))
            throw error
        }
    }

    fileprivate func cancelWatch(_ state: WatchState, watchId: String) {
        lock.lock()
        if activeWatch === state {
            activeWatch = nil
        }
        lock.unlock()
        try? notify(
            method: PaletteSocketProtocol.cancelMethod,
            params: .object(["watchId": .string(watchId)])
        )
    }

    private func resolvePending(
        id: JSONRPCID,
        result: Result<JSONValue, Error>,
        cancelServer: Bool = false
    ) {
        lock.lock()
        let pendingRequest = pending.removeValue(forKey: id)
        let shouldCancel = cancelServer && !closed
        lock.unlock()
        guard let pendingRequest else { return }
        if shouldCancel {
            // A timed-out or cancelled waiter must not let late consent execute
            // work; tell the server to cancel the in-flight request.
            try? notify(
                method: PaletteSocketProtocol.cancelMethod,
                params: .object(["id": id.jsonValue])
            )
        }
        switch result {
        case .success(let value):
            pendingRequest.continuation.resume(returning: value)
        case .failure(let error):
            pendingRequest.continuation.resume(throwing: error)
        }
    }

    // MARK: Reader

    private func readLoop(descriptor: Int32) {
        let decoder = JSONRPCStreamDecoder()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                recv(descriptor, pointer.baseAddress, pointer.count, 0)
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
        handleDisconnect()
    }

    private func handle(_ frame: JSONRPCDecodedFrame) {
        switch frame {
        case .failure:
            break
        case .message(let message):
            switch message {
            case .response(let response):
                guard let id = response.id else { return }
                if let error = response.error {
                    resolvePending(id: id, result: .failure(error))
                } else {
                    resolvePending(id: id, result: .success(response.result ?? .null))
                }
            case .notification(let notification):
                handleNotification(notification)
            case .request:
                break
            }
        }
    }

    private func handleNotification(_ notification: JSONRPCNotification) {
        guard notification.method == PaletteSocketProtocol.searchNotificationMethod,
              let params = notification.params,
              let update = PaletteWatchUpdate(jsonValue: params) else {
            return
        }
        deliverWatch(update)
    }

    private func deliverWatch(_ update: PaletteWatchUpdate) {
        lock.lock()
        guard let state = activeWatch else {
            lock.unlock()
            return
        }
        if !state.watchId.isEmpty, !update.watchId.isEmpty, update.watchId != state.watchId {
            lock.unlock()
            return
        }
        if state.isCompleted {
            lock.unlock()
            return
        }
        let isFinal = update.isFinal
        if isFinal {
            activeWatch = nil
        }
        lock.unlock()

        state.onUpdate(update)

        if isFinal {
            if let error = update.error {
                state.complete(.failure(error))
            } else {
                state.complete(.success(()))
            }
        }
    }

    private func handleDisconnect() {
        lock.lock()
        closed = true
        let currentFD = fd
        if currentFD >= 0 {
            Darwin.shutdown(currentFD, SHUT_RDWR)
        }
        var fdToClose: Int32 = -1
        if activeWriters == 0, fd >= 0 {
            fdToClose = fd
            fd = -1
            closePending = false
        } else if fd >= 0 {
            closePending = true
        }
        let requests = pending
        pending.removeAll()
        let watch = activeWatch
        activeWatch = nil
        lock.unlock()

        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
        for (_, request) in requests {
            request.continuation.resume(throwing: PaletteSocketClientError.connectionClosed)
        }
        watch?.complete(.failure(PaletteSocketClientError.connectionClosed))
    }

    // MARK: Writer

    private func writeFrame(_ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }

        lock.lock()
        if closed || fd < 0 {
            lock.unlock()
            throw PaletteSocketClientError.connectionClosed
        }
        activeWriters += 1
        let currentFD = fd
        lock.unlock()

        var failure: Int32 = 0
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
                    failure = errno
                    break
                }
            }
        }

        lock.lock()
        activeWriters -= 1
        var fdToClose: Int32 = -1
        if failure != 0 {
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
        if failure != 0 {
            // The reader loop wakes from the shutdown and fails pending
            // requests and watches through handleDisconnect().
            throw PaletteSocketClientError.connectionFailed(String(cString: strerror(failure)))
        }
    }

    // MARK: POSIX connect

    private static func connectSocket(path: String, timeout: TimeInterval) throws -> Int32 {
        var info = stat()
        guard stat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                throw PaletteSocketClientError.notRunning
            }
            throw PaletteSocketClientError.connectionFailed(String(cString: strerror(code)))
        }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else {
            throw PaletteSocketClientError.notRunning
        }
        guard path.utf8.count + 1 <= MemoryLayout<sockaddr_un>.size else {
            throw PaletteSocketClientError.connectionFailed("Socket path is too long")
        }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw PaletteSocketClientError.connectionFailed(String(cString: strerror(errno)))
        }
        configureSocket(descriptor)

        var address: sockaddr_un
        do {
            address = try makeUnixSockaddr(path: path)
        } catch {
            Darwin.close(descriptor)
            throw PaletteSocketClientError.connectionFailed("Socket path is too long")
        }

        let flags = fcntl(descriptor, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        }

        let result = withUnixSockaddr(&address) { pointer, length in
            Darwin.connect(descriptor, pointer, length)
        }
        if result != 0 {
            let code = errno
            if code == EINPROGRESS {
                var descriptorState = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                let milliseconds = Int32(max(1, min(timeout * 1000, Double(Int32.max))))
                let ready = poll(&descriptorState, 1, milliseconds)
                if ready == 0 {
                    Darwin.close(descriptor)
                    throw PaletteSocketClientError.timeout
                }
                if ready < 0 {
                    let pollError = errno
                    Darwin.close(descriptor)
                    throw PaletteSocketClientError.connectionFailed(String(cString: strerror(pollError)))
                }
                var socketError: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length) != 0 {
                    let optionError = errno
                    Darwin.close(descriptor)
                    throw PaletteSocketClientError.connectionFailed(String(cString: strerror(optionError)))
                }
                if socketError != 0 {
                    Darwin.close(descriptor)
                    throw mapConnectError(socketError)
                }
            } else {
                Darwin.close(descriptor)
                throw mapConnectError(code)
            }
        }
        if flags >= 0 {
            _ = fcntl(descriptor, F_SETFL, flags)
        }
        return descriptor
    }

    private static func mapConnectError(_ code: Int32) -> Error {
        switch code {
        case ECONNREFUSED, ENOENT, ENOTSOCK:
            return PaletteSocketClientError.notRunning
        case ETIMEDOUT:
            return PaletteSocketClientError.timeout
        default:
            return PaletteSocketClientError.connectionFailed(String(cString: strerror(code)))
        }
    }
}
