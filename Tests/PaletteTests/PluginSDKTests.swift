import XCTest
import Foundation
import PaletteCore
@testable import PalettePluginSDK

/// Minimal test-side host that speaks NDJSON to an in-process `PluginServer`.
private final class PluginSDKPeer: @unchecked Sendable {
    let server: PluginServer
    private let toServer = Pipe()
    private let fromServer = Pipe()
    private let lock = NSLock()
    private let writeQueue = DispatchQueue(label: "sdk-peer-write")
    private var pending: [JSONRPCID: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextSequence = 1
    private var initContinuation: CheckedContinuation<JSONRPCNotification, Error>?
    private var initialization: JSONRPCNotification?
    private var notificationContinuation: AsyncStream<JSONRPCNotification>.Continuation?
    let notifications: AsyncStream<JSONRPCNotification>
    var onHostRequest: (@Sendable (JSONRPCRequest) async -> JSONRPCResponse)?

    init(declaration: PluginDeclaration, handlers: PluginHandlers) {
        var continuation: AsyncStream<JSONRPCNotification>.Continuation!
        notifications = AsyncStream { continuation = $0 }
        notificationContinuation = continuation
        server = PluginServer(
            declaration: declaration,
            handlers: handlers,
            inputFD: toServer.fileHandleForReading.fileDescriptor,
            outputFD: fromServer.fileHandleForWriting.fileDescriptor
        )
        let readFD = fromServer.fileHandleForReading.fileDescriptor
        let inputHandle = toServer.fileHandleForWriting
        let outHandle = fromServer.fileHandleForWriting
        _ = inputHandle
        _ = outHandle
        self.toServerHandle = toServer.fileHandleForWriting
        self.fromServerHandle = fromServer.fileHandleForReading
        DispatchQueue(label: "sdk-peer-read").async { [weak self] in
            guard let self else { return }
            var decoder = JSONRPCStreamDecoder()
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(readFD, $0.baseAddress, $0.count) }
                if count > 0 {
                    for frame in decoder.append(Data(buffer[0..<count])) { self.handle(frame) }
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            self.closePending()
        }
    }

    private let toServerHandle: FileHandle
    private let fromServerHandle: FileHandle

    func start() {
        Task { [server] in
            _ = try? await server.run()
        }
    }

    func closeInput() {
        try? toServerHandle.close()
    }

    private func handle(_ frame: JSONRPCDecodedFrame) {
        switch frame {
        case .failure:
            break
        case .message(let message):
            switch message {
            case .response(let response):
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
            case .notification(let notification):
                lock.lock()
                if notification.method == "initialize", initContinuation != nil {
                    let continuation = initContinuation
                    initContinuation = nil
                    initialization = notification
                    lock.unlock()
                    continuation?.resume(returning: notification)
                } else {
                    lock.unlock()
                }
                notificationContinuation?.yield(notification)
            case .request(let request):
                Task { [weak self] in
                    guard let self else { return }
                    let response: JSONRPCResponse
                    if let handler = self.onHostRequest {
                        response = await handler(request)
                    } else {
                        response = JSONRPCResponse(
                            id: request.id,
                            error: JSONRPCError(code: .methodNotFound, message: "no test handler")
                        )
                    }
                    self.write(.response(response))
                }
            }
        }
    }

    private func closePending() {
        lock.lock()
        let all = pending
        pending.removeAll()
        let initWait = initContinuation
        initContinuation = nil
        lock.unlock()
        for (_, continuation) in all {
            continuation.resume(throwing: JSONRPCExtra.closed)
        }
        if let initWait {
            initWait.resume(throwing: JSONRPCExtra.closed)
        }
        notificationContinuation?.finish()
    }

    func waitForInitialize(timeout: TimeInterval = 3) async throws -> JSONRPCNotification {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let initialization {
                lock.unlock()
                continuation.resume(returning: initialization)
                return
            }
            initContinuation = continuation
            lock.unlock()
        }
    }

    func request(method: String, params: JSONValue? = nil, id: JSONRPCID? = nil) async throws -> JSONValue {
        let requestID = id ?? nextID()
        let request = JSONRPCRequest(id: requestID, method: method, params: params)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            pending[requestID] = continuation
            lock.unlock()
            write(.request(request))
        }
    }

    func notify(method: String, params: JSONValue? = nil) {
        write(.notification(JSONRPCNotification(method: method, params: params)))
    }

    private func nextID() -> JSONRPCID {
        lock.lock()
        defer { lock.unlock() }
        let id = JSONRPCID.string("h\(nextSequence)")
        nextSequence += 1
        return id
    }

    private func write(_ message: JSONRPCMessage) {
        guard let data = try? JSONRPCCodec.encode(message) else { return }
        let fd = toServerHandle.fileDescriptor
        writeQueue.async {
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
        }
    }

    /// Launch a real host process-style connection and complete the handshake.
    func handshake(granted: [String] = ["clipboard", "notify", "terminal", "network"], settings: [String: JSONValue] = [:]) async throws -> PluginHostInfo {
        start()
        _ = try await waitForInitialize()
        let params: JSONValue = .object([
            "protocol": .int(1),
            "host": .object(["version": .string("3.0.0-test")]),
            "granted": .array(granted.map { .string($0) }),
            "capabilities": .array([.string("passwords")]),
            "triggers": .array([
                .object(["trigger": .string("pw"), "capability": .string("passwords")]),
            ]),
            "settings": .object(settings),
        ])
        let result = try await request(method: "initialize", params: params, id: "h0")
        XCTAssertEqual(result["protocol"]?.intValue, 1)
        XCTAssertEqual(result["ok"]?.boolValue, true)
        return PluginHostInfo.parse(params)
    }
}

private enum JSONRPCExtra: Error {
    case closed
}

final class PluginSDKTests: XCTestCase {
    private let declaration = PluginDeclaration(
        id: "sdk.test",
        name: "SDK Test",
        version: "1.0.0",
        capabilities: ["passwords"],
        triggers: [PluginTriggerDeclaration(trigger: "pw", capability: "passwords", label: "Passwords")]
    )

    func testHandshakeSearchAndRowsEncode() async throws {
        let handlers = PluginHandlers(
            onInitialize: { _ in },
            onSearch: { request, _ in
                XCTAssertEqual(request.query, "hello")
                XCTAssertEqual(request.trigger, "pw")
                XCTAssertEqual(request.capability, "passwords")
                XCTAssertEqual(request.limit, 7)
                return .rows([
                    PluginRow(
                        id: "row-1",
                        title: "Row",
                        subtitle: "Sub",
                        icon: .symbol("key.fill"),
                        badge: "B",
                        score: 1.5,
                        trouble: PluginTrouble(title: "T", detail: "D", settingsAnchor: "anchor"),
                        actions: [PluginAction(id: "copy", title: "Copy", kind: "copy_text", value: .string("x"), concealed: true, clearAfterMs: 30_000)]
                    ),
                ])
            }
        )
        let peer = PluginSDKPeer(declaration: declaration, handlers: handlers)
        _ = try await peer.handshake()
        let result = try await peer.request(method: "search", params: .object([
            "id": .string("h1"),
            "query": .string("hello"),
            "hints": .object([
                "trigger": .string("pw"),
                "capability": .string("passwords"),
                "bound": .bool(true),
            ]),
            "limit": .int(7),
        ]), id: "h1")
        let rows = result["items"]?.arrayValue ?? []
        XCTAssertEqual(rows.count, 1)
        let row = rows[0]
        XCTAssertEqual(row["id"]?.stringValue, "row-1")
        XCTAssertEqual(row["icon"]?["type"]?.stringValue, "symbol")
        XCTAssertEqual(row["icon"]?["value"]?.stringValue, "key.fill")
        XCTAssertEqual(row["actions"]?.arrayValue?.first?["clear_after_ms"]?.intValue, 30000)
        XCTAssertEqual(row["trouble"]?["settingsAnchor"]?.stringValue, "anchor")
        XCTAssertEqual(result["partial"]?.boolValue, false)
        peer.closeInput()
    }

    func testPreHandshakeRequestReturnsNotReadyAndUnknownMethod() async throws {
        let peer = PluginSDKPeer(declaration: declaration, handlers: PluginHandlers(onRequest: { method, params, _ in
            if method == "custom.echo" { return params ?? .null }
            throw JSONRPCError(code: .methodNotFound, message: "nope")
        }))
        peer.start()
        _ = try await peer.waitForInitialize()
        do {
            _ = try await peer.request(method: "search", params: .object(["query": .string("x")]), id: "h1")
            XCTFail("expected not ready")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.notReady.rawValue)
        }
        _ = try await peer.handshake()
        let echoed = try await peer.request(method: "custom.echo", params: .object(["v": .string("ok")]))
        XCTAssertEqual(echoed["v"]?.stringValue, "ok")
        do {
            _ = try await peer.request(method: "missing")
            XCTFail("expected method not found")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.methodNotFound.rawValue)
        }
        // Invalid protocol version is refused.
        let other = PluginSDKPeer(declaration: declaration, handlers: PluginHandlers())
        other.start()
        _ = try await other.waitForInitialize()
        do {
            _ = try await other.request(method: "initialize", params: .object([
                "protocol": .int(2),
                "host": .object(["version": .string("x")]),
            ]), id: "h1")
            XCTFail("expected protocol error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.unsupportedProtocolVersion.rawValue)
        }
        peer.closeInput()
        other.closeInput()
    }

    func testPluginInitiatedHostRequestsAndNotifications() async throws {
        let recorded = RecordedHostCalls()
        let handlers = PluginHandlers(
            onSearch: { _, context in
                let value = try await context.prompt(kind: "secure_text", title: "Password", placeholder: "pw")
                try await context.writeClipboard(text: value ?? "", concealed: true, clearAfterMs: 30000)
                try await context.notify("done")
                _ = try await context.openTerminal(command: ["echo", "hi"])
                context.sendAction(state: "running", message: "working")
                return .rows([PluginRow(id: "ok", title: value ?? "nil")])
            }
        )
        let peer = PluginSDKPeer(declaration: declaration, handlers: handlers)
        peer.onHostRequest = { request in
            Task { await recorded.append(request) }
            switch request.method {
            case "prompt":
                return JSONRPCResponse(id: request.id, result: .object([
                    "value": .string("s3cret"),
                    "cancelled": .bool(false),
                ]))
            case "openTerminal":
                return JSONRPCResponse(id: request.id, result: .object(["ok": .bool(true)]))
            default:
                return JSONRPCResponse(id: request.id, result: .object([:]))
            }
        }
        _ = try await peer.handshake()
        let result = try await peer.request(method: "search", params: .object([
            "id": .string("h5"), "query": .string("q"), "hints": .object([:]), "limit": .int(5),
        ]), id: "h5")
        XCTAssertEqual(result["items"]?.arrayValue?.first?["title"]?.stringValue, "s3cret")
        let calls = await recorded.methods
        XCTAssertEqual(calls, ["prompt", "writeClipboard", "notify", "openTerminal"])
        let callsValues = await recorded.values
        XCTAssertEqual(callsValues[0]["kind"]?.stringValue, "secure_text")
        XCTAssertEqual(callsValues[1]["concealed"]?.boolValue, true)
        XCTAssertEqual(callsValues[1]["clearAfterMs"]?.intValue, 30000)
        peer.closeInput()
    }

    func testStreamingSearchAcknowledgementAndNotifications() async throws {
        let handlers = PluginHandlers(
            onSearch: { request, context in
                context.acknowledgeSearchStreaming()
                context.sendSearch(rows: [PluginRow(id: "s1", title: "One")], partial: true)
                try? await Task.sleep(nanoseconds: 20_000_000)
                context.sendSearch(rows: [PluginRow(id: "s2", title: "Two")], partial: false)
                _ = request
                return .acknowledged
            }
        )
        let peer = PluginSDKPeer(declaration: declaration, handlers: handlers)
        let collector = NotificationCollector()
        let consumer = Task {
            for await notification in peer.notifications {
                await collector.append(notification)
            }
        }
        _ = try await peer.handshake()
        let result = try await peer.request(method: "search", params: .object([
            "id": .string("h9"), "query": .string("q"), "hints": .object([:]), "limit": .int(5),
        ]), id: "h9")
        XCTAssertEqual(result["partial"]?.boolValue, true)
        for _ in 0..<50 where await collector.searchNotifications.count < 2 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let searches = await collector.searchNotifications
        XCTAssertEqual(searches.count, 2)
        XCTAssertEqual(searches[0]["id"]?.stringValue, "h9")
        XCTAssertEqual(searches[0]["items"]?.arrayValue?.first?["id"]?.stringValue, "s1")
        XCTAssertEqual(searches[0]["partial"]?.boolValue, true)
        XCTAssertEqual(searches[1]["partial"]?.boolValue, false)
        consumer.cancel()
        peer.closeInput()
    }

    func testConcurrentRequestsAreIndependent() async throws {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                if request.query == "slow" {
                    try await Task.sleep(nanoseconds: 150_000_000)
                    return .rows([PluginRow(id: "slow", title: "Slow")])
                }
                return .rows([PluginRow(id: "fast", title: "Fast")])
            }
        )
        let peer = PluginSDKPeer(declaration: declaration, handlers: handlers)
        _ = try await peer.handshake()
        async let slow = peer.request(method: "search", params: .object([
            "id": .string("h1"), "query": .string("slow"), "hints": .object([:]), "limit": .int(5),
        ]), id: "h1")
        try await Task.sleep(nanoseconds: 20_000_000)
        let fast = try await peer.request(method: "search", params: .object([
            "id": .string("h2"), "query": .string("fast"), "hints": .object([:]), "limit": .int(5),
        ]), id: "h2")
        XCTAssertEqual(fast["items"]?.arrayValue?.first?["id"]?.stringValue, "fast")
        let slowResult = try await slow
        XCTAssertEqual(slowResult["items"]?.arrayValue?.first?["id"]?.stringValue, "slow")
        peer.closeInput()
    }
}

private actor RecordedHostCalls {
    private(set) var methods: [String] = []
    private(set) var values: [JSONValue] = []
    func append(_ request: JSONRPCRequest) {
        methods.append(request.method)
        values.append(request.params ?? .null)
    }
}

private actor NotificationCollector {
    private(set) var all: [JSONRPCNotification] = []
    func append(_ notification: JSONRPCNotification) { all.append(notification) }
    var searchNotifications: [JSONValue] {
        all.filter { $0.method == "search" }.compactMap { $0.params }
    }
}
