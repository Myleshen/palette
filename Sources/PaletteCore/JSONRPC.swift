import Foundation

// MARK: - JSON value

/// A JSON value with no AppKit or platform dependencies.
///
/// Encodes through `JSONEncoder` as a plain JSON value (not a tagged object).
public enum JSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        get {
            guard case .object(let object) = self else { return nil }
            return object[key]
        }
        set {
            guard case .object(var object) = self else { return }
            if let newValue {
                object[key] = newValue
            } else {
                object.removeValue(forKey: key)
            }
            self = .object(object)
        }
    }

    public subscript(index: Int) -> JSONValue? {
        get {
            guard case .array(let array) = self, array.indices.contains(index) else { return nil }
            return array[index]
        }
        set {
            guard case .array(var array) = self, array.indices.contains(index), let newValue else { return }
            array[index] = newValue
            self = .array(array)
        }
    }
}

// MARK: - Ids, errors and messages

/// A JSON-RPC id. String and integer ids stay distinct so responses echo the
/// same JSON type that the request used.
public enum JSONRPCID: Hashable, Equatable, Sendable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, CustomStringConvertible {
    case string(String)
    case int(Int)

    public init(stringLiteral value: String) {
        self = .string(value)
    }

    public init(integerLiteral value: Int) {
        self = .int(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "JSON-RPC id must be a string or integer")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        }
    }

    public var description: String {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        }
    }

    init?(jsonValue: JSONValue) {
        switch jsonValue {
        case .string(let value):
            self = .string(value)
        case .int(let value):
            self = .int(value)
        default:
            return nil
        }
    }

    public var jsonValue: JSONValue {
        switch self {
        case .string(let value): return .string(value)
        case .int(let value): return .int(value)
        }
    }
}

/// Error codes from ARCHITECTURE-PLUGINS.md §3.6.
public enum JSONRPCErrorCode: Int, Equatable, Hashable, Sendable, Codable, CaseIterable {
    case parseError = -32700
    case invalidRequest = -32600
    case methodNotFound = -32601
    case invalidParams = -32602
    case internalError = -32603
    case permissionDenied = -32001
    case unsupportedCapability = -32002
    case locked = -32003
    case cancelled = -32004
    case timeout = -32005
    case notReady = -32006
    case unsupportedProtocolVersion = -32007
}

public struct JSONRPCError: Error, Equatable, Sendable, Codable, LocalizedError {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public init(code: JSONRPCErrorCode, message: String, data: JSONValue? = nil) {
        self.code = code.rawValue
        self.message = message
        self.data = data
    }

    public var errorDescription: String? { message }

    private enum CodingKeys: String, CodingKey {
        case code, message, data
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(message, forKey: .message)
        if let data {
            try container.encode(data, forKey: .data)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try container.decode(Int.self, forKey: .code)
        self.message = try container.decode(String.self, forKey: .message)
        self.data = try container.decodeIfPresent(JSONValue.self, forKey: .data)
    }
}

public struct JSONRPCRequest: Equatable, Sendable {
    public var id: JSONRPCID
    public var method: String
    public var params: JSONValue?

    public init(id: JSONRPCID, method: String, params: JSONValue? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct JSONRPCNotification: Equatable, Sendable {
    public var method: String
    public var params: JSONValue?

    public init(method: String, params: JSONValue? = nil) {
        self.method = method
        self.params = params
    }
}

public struct JSONRPCResponse: Equatable, Sendable {
    /// `nil` is encoded as `"id": null` (valid for parse-error responses).
    public var id: JSONRPCID?
    public var result: JSONValue?
    public var error: JSONRPCError?

    public init(id: JSONRPCID?, result: JSONValue? = nil, error: JSONRPCError? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }
}

public enum JSONRPCMessage: Equatable, Sendable {
    case request(JSONRPCRequest)
    case notification(JSONRPCNotification)
    case response(JSONRPCResponse)
}

/// One decoded line from `JSONRPCStreamDecoder` / `JSONRPCCodec.decode`.
///
/// A `.failure` corresponds to an invalid or oversized frame; the caller can
/// answer with `JSONRPCCodec.encodeError(id:error:)`. Parse errors and
/// malformed frames that carry no usable id have `id == nil`.
public enum JSONRPCDecodedFrame: Equatable, Sendable {
    case message(JSONRPCMessage)
    case failure(JSONRPCError, id: JSONRPCID?)

    public var message: JSONRPCMessage? {
        if case .message(let message) = self { return message }
        return nil
    }

    public var error: JSONRPCError? {
        if case .failure(let error, _) = self { return error }
        return nil
    }
}

// MARK: - Codec

public enum JSONRPCCodec {
    /// Maximum frame size excluding the line terminator (`\n` or `\r\n`).
    public static let maxFrameBytes = 1_048_576

    // MARK: Encoding

    public static func encode(_ message: JSONRPCMessage) throws -> Data {
        switch message {
        case .request(let request): return try encode(request)
        case .notification(let notification): return try encode(notification)
        case .response(let response): return try encode(response)
        }
    }

    public static func encode(_ request: JSONRPCRequest) throws -> Data {
        guard !request.method.isEmpty else {
            throw JSONRPCError(code: .invalidRequest, message: "method must not be empty")
        }
        var object: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": request.id.jsonValue,
            "method": .string(request.method),
        ]
        if let params = request.params {
            object["params"] = params
        }
        return try encodeLine(.object(object))
    }

    public static func encode(_ notification: JSONRPCNotification) throws -> Data {
        guard !notification.method.isEmpty else {
            throw JSONRPCError(code: .invalidRequest, message: "method must not be empty")
        }
        var object: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "method": .string(notification.method),
        ]
        if let params = notification.params {
            object["params"] = params
        }
        return try encodeLine(.object(object))
    }

    public static func encode(_ response: JSONRPCResponse) throws -> Data {
        guard (response.result != nil) != (response.error != nil) else {
            throw JSONRPCError(code: .invalidRequest, message: "response must carry exactly one of result or error")
        }
        var object: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": response.id?.jsonValue ?? .null,
        ]
        if let result = response.result {
            object["result"] = result
        }
        if let error = response.error {
            var errorObject: [String: JSONValue] = [
                "code": .int(error.code),
                "message": .string(error.message),
            ]
            if let data = error.data {
                errorObject["data"] = data
            }
            object["error"] = .object(errorObject)
        }
        return try encodeLine(.object(object))
    }

    /// Encodes a JSON-RPC error response frame. `id == nil` produces `"id": null`.
    public static func encodeError(id: JSONRPCID?, error: JSONRPCError) -> Data {
        if let data = try? encode(JSONRPCResponse(id: id, error: error)) {
            return data
        }
        // The only realistic failure is a non-finite number in `data`.
        let fallback = JSONRPCError(code: error.code, message: error.message)
        if let data = try? encode(JSONRPCResponse(id: id, error: fallback)) {
            return data
        }
        return Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"internal error\"}}\n".utf8)
    }

    private static func encodeLine(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    // MARK: Decoding

    /// Decodes one JSON-RPC frame (line terminator already removed).
    public static func decode(_ frame: Data) -> JSONRPCDecodedFrame {
        decode(frame, maxBytes: maxFrameBytes)
    }

    static func decode(_ frame: Data, maxBytes: Int) -> JSONRPCDecodedFrame {
        guard frame.count <= maxBytes else {
            return .failure(oversizeError(maxBytes), id: nil)
        }
        if frame.count >= 3, frame[frame.startIndex] == 0xEF, frame[frame.startIndex + 1] == 0xBB, frame[frame.startIndex + 2] == 0xBF {
            return .failure(JSONRPCError(code: .parseError, message: "Parse error: UTF-8 BOM is not allowed"), id: nil)
        }
        guard String(data: frame, encoding: .utf8) != nil else {
            return .failure(JSONRPCError(code: .parseError, message: "Parse error: invalid UTF-8"), id: nil)
        }

        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: frame)
        } catch {
            return .failure(JSONRPCError(code: .parseError, message: "Parse error: invalid JSON"), id: nil)
        }

        guard case .object(let object) = value else {
            let reason = value.arrayValue != nil ? "JSON-RPC batches are not supported" : "JSON-RPC message must be an object"
            return .failure(JSONRPCError(code: .invalidRequest, message: reason), id: nil)
        }

        let rawID = object["id"]
        let echoedID = rawID.flatMap { JSONRPCID(jsonValue: $0) }

        guard case .string(let version)? = object["jsonrpc"], version == "2.0" else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "Invalid or missing jsonrpc version (expected \"2.0\")"), id: echoedID)
        }

        if object["method"] != nil {
            guard case .string(let method)? = object["method"], !method.isEmpty else {
                return .failure(JSONRPCError(code: .invalidRequest, message: "method must be a non-empty string"), id: echoedID)
            }
            guard object["result"] == nil, object["error"] == nil else {
                return .failure(JSONRPCError(code: .invalidRequest, message: "method cannot be combined with result or error"), id: echoedID)
            }
            var params: JSONValue?
            if let rawParams = object["params"] {
                switch rawParams {
                case .object, .array:
                    params = rawParams
                default:
                    return .failure(JSONRPCError(code: .invalidRequest, message: "params must be an object or array"), id: echoedID)
                }
            }
            if object.keys.contains("id") {
                guard let id = JSONRPCID(jsonValue: rawID ?? .null) else {
                    return .failure(JSONRPCError(code: .invalidRequest, message: "request id must be a string or integer"), id: nil)
                }
                return .message(.request(JSONRPCRequest(id: id, method: method, params: params)))
            }
            return .message(.notification(JSONRPCNotification(method: method, params: params)))
        }

        // Response: id key required (null allowed for parse-error responses).
        guard let rawID else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "response must include an id"), id: nil)
        }
        let responseID: JSONRPCID?
        if rawID == .null {
            responseID = nil
        } else if let id = JSONRPCID(jsonValue: rawID) {
            responseID = id
        } else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "response id must be a string, integer, or null"), id: nil)
        }

        let hasResult = object.keys.contains("result")
        let hasError = object.keys.contains("error")
        guard hasResult != hasError else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "response must carry exactly one of result or error"), id: responseID)
        }

        if hasResult {
            return .message(.response(JSONRPCResponse(id: responseID, result: object["result"], error: nil)))
        }

        guard case .object(let errorObject)? = object["error"] else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "response error must be an object"), id: responseID)
        }
        guard case .int(let code)? = errorObject["code"] else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "response error code must be an integer"), id: responseID)
        }
        guard case .string(let message)? = errorObject["message"] else {
            return .failure(JSONRPCError(code: .invalidRequest, message: "response error message must be a string"), id: responseID)
        }
        let error = JSONRPCError(code: code, message: message, data: errorObject["data"])
        return .message(.response(JSONRPCResponse(id: responseID, result: nil, error: error)))
    }

    static func oversizeError(_ maxBytes: Int) -> JSONRPCError {
        JSONRPCError(code: .invalidRequest, message: "JSON-RPC frame too large: exceeds \(maxBytes) bytes")
    }
}

// MARK: - Stream decoder

/// Incremental NDJSON frame decoder.
///
/// `append(_:)` accepts byte chunks split anywhere (mid-line, mid-multibyte
/// UTF-8). Complete lines terminated by `\n` are decoded and returned; a
/// trailing `\r` is stripped for CRLF input. An oversized line yields one
/// `.failure` with `-32600` and is discarded through its newline so following
/// frames stay synchronised. Call `finish()` to decode a final unterminated
/// line when the stream closes.
public final class JSONRPCStreamDecoder {
    private var buffer = Data()
    private let maxFrameBytes: Int
    private var discardingOversizeLine = false

    public init(maxFrameBytes: Int = JSONRPCCodec.maxFrameBytes) {
        self.maxFrameBytes = maxFrameBytes
    }

    public func append(_ chunk: Data) -> [JSONRPCDecodedFrame] {
        var frames: [JSONRPCDecodedFrame] = []
        var cursor = chunk.startIndex
        while cursor < chunk.endIndex {
            guard let newline = chunk[cursor...].firstIndex(of: 0x0A) else {
                let tail = chunk[cursor...]
                if !discardingOversizeLine {
                    buffer.append(tail)
                    if buffer.count > maxFrameBytes + 1 {
                        discardingOversizeLine = true
                        buffer.removeAll(keepingCapacity: true)
                        frames.append(.failure(JSONRPCCodec.oversizeError(maxFrameBytes), id: nil))
                    }
                }
                break
            }

            let piece = chunk[cursor..<newline]
            if discardingOversizeLine {
                discardingOversizeLine = false
                buffer.removeAll(keepingCapacity: true)
            } else if buffer.count + piece.count > maxFrameBytes + 1 {
                buffer.removeAll(keepingCapacity: true)
                frames.append(.failure(JSONRPCCodec.oversizeError(maxFrameBytes), id: nil))
            } else {
                buffer.append(piece)
                if buffer.last == 0x0D {
                    buffer.removeLast()
                }
                let line = buffer
                buffer.removeAll(keepingCapacity: true)
                frames.append(JSONRPCCodec.decode(line, maxBytes: maxFrameBytes))
            }
            cursor = chunk.index(after: newline)
        }
        return frames
    }

    public func finish() -> [JSONRPCDecodedFrame] {
        if discardingOversizeLine {
            discardingOversizeLine = false
            buffer.removeAll(keepingCapacity: true)
            return []
        }
        guard !buffer.isEmpty else { return [] }
        if buffer.last == 0x0D {
            buffer.removeLast()
        }
        let line = buffer
        buffer.removeAll(keepingCapacity: true)
        return [JSONRPCCodec.decode(line, maxBytes: maxFrameBytes)]
    }
}
