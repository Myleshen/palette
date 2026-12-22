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

    public init(inputFD: Int32 = STDIN_FILENO, outputFD: Int32 = STDOUT_FILENO, ownsDescriptors: Bool = false) {
        self.inputFD = inputFD
        self.outputFD = outputFD
        self.ownsDescriptors = ownsDescriptors
        _ = Self.ignoreSIGPIPE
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
        if !alreadyClosed {
            onClose?()
        }
        if ownsDescriptors {
            _ = Darwin.close(inputFD)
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

    private func resolve(_ response: JSONRPCResponse) {
        guard let id = response.id else { return }
        lock.lock()
        let continuation = pending.removeValue(forKey: id)
        lock.unlock()
        guard let continuation else { return }
        if let error = response.error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(returning: response.result ?? .null)
        }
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
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: ConnectionError.closed)
                return
            }
            pending[id] = continuation
            lock.unlock()
            write(data)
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
        lock.lock()
        let isClosed = closed
        lock.unlock()
        guard !isClosed else { return }
        let fd = outputFD
        writeQueue.async {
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
        FileHandle.standardError.write(Data("[palette-plugin] \(message)\n".utf8))
    }
}
