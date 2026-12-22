import XCTest
import Foundation
import PaletteCore
@testable import PalettePluginSDK
@testable import PaletteRuntime

/// Host-side peer over pipes for exercising `PluginServer` and the SDK wire
/// encoding without spawning a separate executable.
private final class SDKTestHostPeer: @unchecked Sendable {
    let server: PluginServer
    let connection: PluginConnection
    private let toServer = Pipe()
    private let fromServer = Pipe()
    private let lock = NSLock()
    private var initializeNotification: JSONRPCNotification?
    private var initializeWaiter: CheckedContinuation<JSONRPCNotification, Never>?
    var onHostRequest: (@Sendable (JSONRPCRequest) async -> JSONRPCResponse)?

    init(declaration: PluginDeclaration, handlers: PluginHandlers) {
        server = PluginServer(
            declaration: declaration,
            handlers: handlers,
            inputFD: toServer.fileHandleForReading.fileDescriptor,
            outputFD: fromServer.fileHandleForWriting.fileDescriptor
        )
        connection = PluginConnection(
            inputFD: fromServer.fileHandleForReading.fileDescriptor,
            outputFD: toServer.fileHandleForWriting.fileDescriptor
        )
        connection.onMessage = { [weak self] message in
            guard let self else { return }
            switch message {
            case .notification(let notification):
                if notification.method == "initialize" {
                    self.deliverInitialize(notification)
                }
            case .request(let request):
                Task { [weak self] in
                    guard let self else { return }
                    if let handler = self.onHostRequest {
                        let response = await handler(request)
                        if let error = response.error {
                            self.connection.sendError(id: request.id, error: error)
                        } else {
                            self.connection.sendResponse(id: request.id, result: response.result ?? .null)
                        }
                    } else {
                        self.connection.sendError(
                            id: request.id,
                            error: JSONRPCError(code: .methodNotFound, message: "no host handler")
                        )
                    }
                }
            case .response:
                break
            }
        }
    }

    private func deliverInitialize(_ notification: JSONRPCNotification) {
        lock.lock()
        if let waiter = initializeWaiter {
            initializeWaiter = nil
            lock.unlock()
            waiter.resume(returning: notification)
        } else {
            initializeNotification = notification
            lock.unlock()
        }
    }

    func start() {
        Task { [server] in
            _ = try? await server.run()
        }
        connection.start()
    }

    func waitForInitialize() async -> JSONRPCNotification {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let initializeNotification {
                lock.unlock()
                continuation.resume(returning: initializeNotification)
            } else {
                initializeWaiter = continuation
                lock.unlock()
            }
        }
    }

    func handshake() async throws -> JSONValue {
        start()
        _ = await waitForInitialize()
        return try await connection.sendRequest(method: "initialize", params: .object([
            "protocol": .int(1),
            "host": .object(["version": .string("3.0.0-test")]),
            "granted": .array([.string("clipboard"), .string("notify")]),
            "capabilities": .array([.string("snippets")]),
            "triggers": .array([
                .object(["trigger": .string("snip"), "capability": .string("snippets")]),
            ]),
            "settings": .object([:]),
        ]))
    }

    func closeInput() {
        try? toServer.fileHandleForWriting.close()
    }
}

private final class SDKRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var methodsStorage: [String] = []
    private var paramsStorage: [JSONValue?] = []

    func record(_ request: JSONRPCRequest) {
        lock.lock()
        methodsStorage.append(request.method)
        paramsStorage.append(request.params)
        lock.unlock()
    }

    var methods: [String] {
        lock.lock()
        defer { lock.unlock() }
        return methodsStorage
    }

    var params: [JSONValue?] {
        lock.lock()
        defer { lock.unlock() }
        return paramsStorage
    }
}

final class PluginSDKRowExtrasTests: XCTestCase {
    private let declaration = PluginDeclaration(
        id: "sdk.extras",
        name: "SDK Extras",
        version: "1.0.0",
        capabilities: ["snippets", "theme"],
        triggers: [PluginTriggerDeclaration(trigger: "snip", capability: "snippets", label: "Snippets")]
    )

    func testRowExtrasAndPreviewsEncodeAtTopLevelAndRoundTrip() throws {
        let row = PluginRow(
            id: "row-1",
            title: "Row",
            subtitle: "Sub",
            icon: .symbol("doc.text"),
            badge: "SNIPPET",
            group: "Snippets",
            accent: "#89b4fa",
            score: 12.5,
            preview: .text("expanded body"),
            copyable: ["body", "raw"],
            selectable: true,
            payload: .object(["id": .string("payload-1")]),
            trouble: PluginTrouble(title: "T", detail: "D", settingsAnchor: "anchor"),
            body: "raw {{date}}",
            language: "swift",
            placeholders: ["date", "clipboard"],
            palette: ["#000000", "#ffffff"],
            appearance: "dark",
            actions: [
                PluginAction(id: "copy", title: "Copy", kind: "copy_text", value: .string("x"), concealed: true, clearAfterMs: 30_000),
            ]
        )
        let value = row.jsonValue
        XCTAssertEqual(value["id"]?.stringValue, "row-1")
        XCTAssertEqual(value["preview"]?["type"]?.stringValue, "text")
        XCTAssertEqual(value["preview"]?["value"]?.stringValue, "expanded body")
        XCTAssertEqual(value["selectable"]?.boolValue, true)
        XCTAssertEqual(value["copyable"]?.arrayValue?.compactMap(\.stringValue), ["body", "raw"])
        XCTAssertEqual(value["payload"]?["id"]?.stringValue, "payload-1")
        XCTAssertEqual(value["body"]?.stringValue, "raw {{date}}")
        XCTAssertEqual(value["language"]?.stringValue, "swift")
        XCTAssertEqual(value["placeholders"]?.arrayValue?.compactMap(\.stringValue), ["date", "clipboard"])
        XCTAssertEqual(value["palette"]?.arrayValue?.compactMap(\.stringValue), ["#000000", "#ffffff"])
        XCTAssertEqual(value["appearance"]?.stringValue, "dark")
        XCTAssertEqual(value["actions"]?.arrayValue?.first?["clear_after_ms"]?.intValue, 30_000)

        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        XCTAssertEqual(decoded, value)

        // Minimal rows keep the old shape: nil extras are omitted.
        let minimal = PluginRow(id: "min", title: "Min").jsonValue
        XCTAssertNil(minimal["preview"])
        XCTAssertNil(minimal["selectable"])
        XCTAssertNil(minimal["body"])
        XCTAssertNil(minimal["palette"])
    }

    func testRowCodecMapsPluginRowExtrasAndSDKPreviews() throws {
        let row = PluginRow(
            id: "row-extras",
            title: "Extras",
            subtitle: "sub",
            icon: .symbol("star"),
            badge: "NEW",
            group: "Group",
            accent: "#89b4fa",
            score: 12.5,
            preview: .image(base64: "AAAA", width: 2, height: 3),
            copyable: ["body"],
            selectable: true,
            payload: .object(["k": .string("v")]),
            body: "raw {{date}}",
            language: "swift",
            placeholders: ["date"],
            palette: ["#000000", "#ffffff"],
            appearance: "dark",
            path: "/tmp/shot.png",
            kind: "screenshot",
            durationMs: 1500,
            actions: [
                PluginAction(id: "copy", title: "Copy", kind: "copy_text", value: .string("x")),
            ]
        )
        let items = PluginRowCodec.items(
            from: .array([row.jsonValue]),
            providerID: "cap",
            providerName: "Capture"
        )
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.id, "row-extras")
        XCTAssertEqual(item.providerID, "cap")
        XCTAssertEqual(item.providerName, "Capture")
        XCTAssertEqual(item.icon, .symbol("star"))
        XCTAssertEqual(item.badge, "NEW")
        XCTAssertEqual(item.group, "Group")
        XCTAssertEqual(item.score, 12.5)
        XCTAssertEqual(item.selectable, true)
        XCTAssertEqual(item.copyable, ["body"])
        XCTAssertEqual(item.payload?["k"]?.stringValue, "v")
        XCTAssertEqual(item.preview, .image(base64: "AAAA", width: 2, height: 3))
        XCTAssertEqual(item.body, "raw {{date}}")
        XCTAssertEqual(item.language, "swift")
        XCTAssertEqual(item.placeholders, ["date"])
        XCTAssertEqual(item.palette, ["#000000", "#ffffff"])
        XCTAssertEqual(item.appearance, "dark")
        XCTAssertEqual(item.path, "/tmp/shot.png")
        XCTAssertEqual(item.kind, "screenshot")
        XCTAssertEqual(item.durationMs, 1500)
        XCTAssertEqual(item.actions.map(\.id), ["copy"])

        XCTAssertEqual(PluginRowCodec.preview(from: PluginPreview.text("hello").jsonValue), .text("hello"))
        XCTAssertEqual(PluginRowCodec.preview(from: PluginPreview.files(["/a", "/b"]).jsonValue), .files(paths: ["/a", "/b"]))
        XCTAssertEqual(
            PluginRowCodec.preview(from: PluginPreview.document(url: "/tmp/doc.html", kind: "html").jsonValue),
            .document(url: "/tmp/doc.html", kind: "html")
        )
    }

    func testPreviewWireShapes() {
        XCTAssertEqual(
            PluginPreview.image(base64: "AAAA", width: 2, height: 3).jsonValue,
            .object([
                "type": .string("image"),
                "value": .string("AAAA"),
                "width": .int(2),
                "height": .int(3),
            ])
        )
        XCTAssertEqual(
            PluginPreview.files(["/a", "/b"]).jsonValue,
            .object([
                "type": .string("files"),
                "value": .array([.string("/a"), .string("/b")]),
            ])
        )
        XCTAssertEqual(
            PluginPreview.document(url: "/tmp/doc.html", kind: "html").jsonValue,
            .object([
                "type": .string("document"),
                "value": .string("/tmp/doc.html"),
                "kind": .string("html"),
            ])
        )
    }

    func testCapabilityHandlersDispatchBeforeOnRequestAndKeepLegacyHandlers() async throws {
        let log = SDKRequestLog()
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows([PluginRow(id: "found", title: request.query)])
            },
            onInvoke: { _, _ in PluginInvokeResult(ok: true, message: "legacy invoke") },
            onRequest: { method, params, _ in
                if method == "legacy.echo" { return params ?? .null }
                throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
            },
            capabilityHandlers: [
                "snippets.list": { params, context in
                    try await context.notify("listed")
                    return .object([
                        "items": .array([]),
                        "query": params?["query"] ?? .null,
                    ])
                },
                "snippets.expand": { params, _ in
                    .object(["text": .string(params?["text"]?.stringValue ?? "")])
                },
            ]
        )
        let peer = SDKTestHostPeer(declaration: declaration, handlers: handlers)
        peer.onHostRequest = { request in
            log.record(request)
            return JSONRPCResponse(id: request.id, result: .object([:]))
        }
        defer { peer.closeInput() }

        let initResult = try await peer.handshake()
        XCTAssertEqual(initResult["ok"]?.boolValue, true)

        let list = try await peer.connection.sendRequest(method: "snippets.list", params: .object([
            "query": .string("mail"),
        ]))
        XCTAssertEqual(list["query"]?.stringValue, "mail")
        XCTAssertEqual(list["items"]?.arrayValue?.count, 0)

        let expanded = try await peer.connection.sendRequest(method: "snippets.expand", params: .object([
            "text": .string("hi {{clipboard}}"),
        ]))
        XCTAssertEqual(expanded["text"]?.stringValue, "hi {{clipboard}}")

        let legacy = try await peer.connection.sendRequest(method: "legacy.echo", params: .object([
            "value": .string("ok"),
        ]))
        XCTAssertEqual(legacy["value"]?.stringValue, "ok")

        let search = try await peer.connection.sendRequest(method: "search", params: .object([
            "id": .string("h9"),
            "query": .string("hello"),
            "hints": .object([:]) as JSONValue,
            "limit": .int(5),
        ]))
        XCTAssertEqual(search["items"]?.arrayValue?.first?["id"]?.stringValue, "found")

        let invoke = try await peer.connection.sendRequest(method: "invoke", params: .object([
            "id": .string("h10"),
            "action": .object(["id": .string("x"), "kind": .string("custom")]),
            "item": .object(["id": .string("found"), "title": .string("found")]),
        ]))
        XCTAssertEqual(invoke["message"]?.stringValue, "legacy invoke")

        do {
            _ = try await peer.connection.sendRequest(method: "snippets.missing")
            XCTFail("unknown capability method must reach onRequest and fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.methodNotFound.rawValue)
        }

        XCTAssertEqual(log.methods, ["notify"])
    }
}
