import Darwin
import Foundation
import PaletteCore

/// NDJSON JSON-RPC transport over two raw file descriptors. Handles framing,
/// serialized writes, outgoing request correlation and peer-close cleanup.
public final class PluginConnection: @unchecked Sendable {
    public enum ConnectionError: Error, LocalizedError, Equatable {
        case closed
        case transport(String)

        public var errorDescription: String? {
            switch self {
            case .closed: return "Plugin connection closed"
            case .transport(let message): return message
            }
        }
    }

    /// Called for incoming requests/notifications and malformed frames. Response
    /// frames resolve pending outgoing requests inside the connection.
    public var onMessage: (@Sendable (JSONRPCMessage) -> Void)?
    public var onFailure: (@Sendable (JSONRPCError, JSONRPCID?) -> Void)?
    public var onClose: (@Sendable () -> Void)?

    private let inputFD: Int32
    private let outputFD: Int32
    private let ownsDescriptors: Bool
    private let readQueue = DispatchQueue(label: "dev.myleshen.palette.plugin.read")
    private let writeQueue = DispatchQueue(label: "dev.myleshen.palette.plugin.write")
    private let lock = NSLock()
    private var decoder = JSONRPCStreamDecoder()
    private var pending: [JSONRPCID: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextRequestSequence = 1
    private var closed = false
    private var started = false
    private var inputClosed = false
    private var outputClosed = false

    public init(inputFD: Int32 = STDIN_FILENO, outputFD: Int32 = STDOUT_FILENO, ownsDescriptors: Bool = false) {
        self.inputFD = inputFD
        self.outputFD = outputFD
        self.ownsDescriptors = ownsDescriptors
        _ = Self.ignoreSIGPIPE
    }

    deinit {
        guard ownsDescriptors else { return }
        let (closeInput, closeOutput) = withLock { () -> (Bool, Bool) in
            var closeInput = false
            var closeOutput = false
            if !inputClosed {
                inputClosed = true
                closeInput = true
            }
            if !outputClosed {
                outputClosed = true
                closeOutput = true
            }
            return (closeInput, closeOutput)
        }
        if closeInput { Darwin.close(inputFD) }
        if closeOutput { Darwin.close(outputFD) }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Plugin processes must ignore SIGPIPE so a closed host stdin yields EPIPE
    /// instead of terminating the process.
    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    public func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        readQueue.async { [weak self] in self?.readLoop() }
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    // MARK: Reading

    private func readLoop() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(inputFD, $0.baseAddress, $0.count) }
            if count > 0 {
                let chunk = Data(buffer[0..<count])
                deliver(chunk)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        lock.lock()
        let frames = decoder.finish()
        let alreadyClosed = closed
        closed = true
        let continuations = pending
        pending.removeAll()
        lock.unlock()
        for frame in frames { handle(frame) }
        for (_, continuation) in continuations {
            continuation.resume(throwing: ConnectionError.closed)
        }
        closeOwnedDescriptors()
        if !alreadyClosed {
            onClose?()
        }
    }

    private func closeOwnedDescriptors() {
        guard ownsDescriptors else { return }
        let closeInput = withLock { () -> Bool in
            guard !inputClosed else { return false }
            inputClosed = true
            return true
        }
        if closeInput { Darwin.close(inputFD) }
        let closeOutput = withLock { () -> Bool in
            guard !outputClosed else { return false }
            outputClosed = true
            return true
        }
        if closeOutput {
            let fd = outputFD
            writeQueue.async { Darwin.close(fd) }
        }
    }

    private func deliver(_ chunk: Data) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        let frames = decoder.append(chunk)
        lock.unlock()
        for frame in frames { handle(frame) }
    }

    private func handle(_ frame: JSONRPCDecodedFrame) {
        switch frame {
        case .failure(let error, let id):
            onFailure?(error, id)
        case .message(let message):
            if case .response(let response) = message {
                resolve(response)
            } else {
                onMessage?(message)
            }
        }
    }

    private func takePending(_ id: JSONRPCID) -> CheckedContinuation<JSONValue, Error>? {
        withLock { pending.removeValue(forKey: id) }
    }

    private func resolve(_ response: JSONRPCResponse) {
        guard let id = response.id, let continuation = takePending(id) else { return }
        if let error = response.error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(returning: response.result ?? .null)
        }
    }

    private func failPending(id: JSONRPCID, error: Error) {
        guard let continuation = takePending(id) else { return }
        continuation.resume(throwing: error)
    }

    // MARK: Writing

    public func send(_ message: JSONRPCMessage) {
        do {
            write(try JSONRPCCodec.encode(message))
        } catch {
            logStderr("could not encode outgoing frame: \(error.localizedDescription)")
        }
    }

    public func sendRequest(method: String, params: JSONValue? = nil) async throws -> JSONValue {
        let id = nextOutgoingID()
        let request = JSONRPCRequest(id: id, method: method, params: params)
        let data: Data
        do {
            data = try JSONRPCCodec.encode(request)
        } catch {
            throw ConnectionError.transport("could not encode request: \(error.localizedDescription)")
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome = withLock { () -> (accepted: Bool, closed: Bool) in
                    if closed { return (false, true) }
                    if Task.isCancelled { return (false, false) }
                    pending[id] = continuation
                    return (true, false)
                }
                guard outcome.accepted else {
                    continuation.resume(
                        throwing: outcome.closed ? ConnectionError.closed : CancellationError()
                    )
                    return
                }
                write(data)
            }
        } onCancel: {
            failPending(id: id, error: CancellationError())
        }
    }

    public func sendNotification(method: String, params: JSONValue? = nil) {
        send(.notification(JSONRPCNotification(method: method, params: params)))
    }

    public func sendResponse(id: JSONRPCID?, result: JSONValue) {
        send(.response(JSONRPCResponse(id: id, result: result)))
    }

    public func sendError(id: JSONRPCID?, error: JSONRPCError) {
        write(JSONRPCCodec.encodeError(id: id, error: error))
    }

    private func nextOutgoingID() -> JSONRPCID {
        lock.lock()
        defer { lock.unlock() }
        let id = JSONRPCID.string("p\(nextRequestSequence)")
        nextRequestSequence += 1
        return id
    }

    private func write(_ data: Data) {
        guard !isClosed else { return }
        let fd = outputFD
        writeQueue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            _ = Self.writeAll(data, to: fd)
        }
    }

    private static func writeAll(_ data: Data, to fd: Int32) -> Int {
        var offset = 0
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while offset < buffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
        return offset
    }

    private func logStderr(_ message: String) {
        _ = Self.writeAll(Data("[palette-plugin] \(message)\n".utf8), to: STDERR_FILENO)
    }
}
