import XCTest
import Foundation
import PaletteCore

private func decodeResponse(_ data: Data?, file: StaticString = #filePath, line: UInt = #line) throws -> JSONRPCResponse {
    let unwrapped = try XCTUnwrap(data, "expected a response frame", file: file, line: line)
    let trimmed = unwrapped.last == 0x0A ? Data(unwrapped.dropLast()) : unwrapped
    switch JSONRPCCodec.decode(trimmed) {
    case .message(.response(let response)):
        return response
    case .failure(let error, _):
        XCTFail("expected response, got failure \(error)", file: file, line: line)
        throw error
    default:
        XCTFail("expected response frame", file: file, line: line)
        throw JSONRPCError(code: .internalError, message: "not a response")
    }
}

private final class InvokerRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(method: String, params: JSONValue)] = []
    private let handler: @Sendable (String, JSONValue) async throws -> JSONValue

    init(_ handler: @escaping @Sendable (String, JSONValue) async throws -> JSONValue) {
        self.handler = handler
    }

    var calls: [(method: String, params: JSONValue)] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func invoke(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        lock.lock()
        _calls.append((method: method, params: params))
        lock.unlock()
        return try await handler(method, params)
    }
}

final class PaletteMCPTests: XCTestCase {
    private func makeHandler(
        recorder: InvokerRecorder? = nil,
        log: (@Sendable (String) -> Void)? = nil
    ) -> MCPHandler {
        let invoker: MCPToolInvoker
        if let recorder {
            invoker = { method, params in try await recorder.invoke(method, params) }
        } else {
            invoker = { method, _ in
                .object(["method": .string(method), "ok": .bool(true)])
            }
        }
        return MCPHandler(invoker: invoker, serverVersion: "3.1.0-beta.1-test", log: log)
    }

    private func request(
        id: JSONRPCID = "m1",
        method: String,
        params: JSONValue? = nil
    ) throws -> Data {
        try JSONRPCCodec.encode(JSONRPCRequest(id: id, method: method, params: params))
    }

    private func callTool(
        _ handler: MCPHandler,
        name: String,
        arguments: JSONValue
    ) async throws -> JSONRPCResponse {
        let frame = try request(
            method: "tools/call",
            params: .object(["name": .string(name), "arguments": arguments])
        )
        return try await decodeResponse(await handler.handle(frame: frame))
    }

    private func toolText(_ response: JSONRPCResponse) throws -> String {
        let content = try XCTUnwrap(response.result?["content"]?.arrayValue)
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content.first?["type"]?.stringValue, "text")
        return try XCTUnwrap(content.first?["text"]?.stringValue)
    }

    // MARK: Initialize / notifications

    func testInitializeNegotiatesProtocolVersion() async throws {
        let handler = makeHandler()
        let known = try await decodeResponse(await handler.handle(frame: try request(
            method: "initialize",
            params: .object([
                "protocolVersion": .string("2025-06-18"),
                "capabilities": .object([:]),
                "clientInfo": .object(["name": .string("test"), "version": .string("1")]),
            ])
        )))
        XCTAssertEqual(known.result?["protocolVersion"]?.stringValue, "2025-06-18")
        XCTAssertEqual(known.result?["capabilities"], .object(["tools": .object([:])]))
        XCTAssertEqual(known.result?["serverInfo"]?["name"]?.stringValue, "palette")
        XCTAssertEqual(known.result?["serverInfo"]?["version"]?.stringValue, "3.1.0-beta.1-test")

        let legacy = try await decodeResponse(await handler.handle(frame: try request(
            id: "m2",
            method: "initialize",
            params: .object(["protocolVersion": .string("2024-11-05")])
        )))
        XCTAssertEqual(legacy.result?["protocolVersion"]?.stringValue, "2024-11-05")

        let latest = try await decodeResponse(await handler.handle(frame: try request(
            id: "m3",
            method: "initialize",
            params: .object(["protocolVersion": .string("2025-11-25")])
        )))
        XCTAssertEqual(latest.result?["protocolVersion"]?.stringValue, "2025-11-25")

        let unknown = try await decodeResponse(await handler.handle(frame: try request(
            id: "m4",
            method: "initialize",
            params: .object(["protocolVersion": .string("1999-01-01")])
        )))
        XCTAssertEqual(unknown.result?["protocolVersion"]?.stringValue, "2025-11-25")

        let invalid = try await decodeResponse(await handler.handle(frame: try request(
            id: "m5",
            method: "initialize",
            params: .object(["protocolVersion": .int(1)])
        )))
        XCTAssertEqual(invalid.error?.code, JSONRPCErrorCode.invalidParams.rawValue)
    }

    func testNotificationsProduceNoResponseAndAreLogged() async throws {
        let logs = TestBox<[String]>([])
        let handler = makeHandler(log: { message in
            logs.withLock { $0.append(message) }
        })

        let initialized = try JSONRPCCodec.encode(JSONRPCNotification(method: "notifications/initialized"))
        let result = await handler.handle(frame: initialized)
        XCTAssertNil(result)

        let other = try JSONRPCCodec.encode(JSONRPCNotification(method: "notifications/whatever", params: .object([:])))
        let otherResult = await handler.handle(frame: other)
        XCTAssertNil(otherResult)

        XCTAssertEqual(logs.current, [
            "MCP notification: notifications/initialized",
            "MCP notification: notifications/whatever",
        ])
    }

    // MARK: tools/list

    func testToolsListExactNamesAndSchemas() async throws {
        let handler = makeHandler()
        let response = try await decodeResponse(await handler.handle(frame: try request(method: "tools/list")))
        let tools = try XCTUnwrap(response.result?["tools"]?.arrayValue)
        XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue }, [
            "palette_search",
            "palette_action",
            "palette_clipboard",
            "palette_theme",
            "palette_snippets",
            "palette_bookmarks",
            "palette_webapps",
            "palette_cron",
            "palette_agent",
        ])

        for tool in tools {
            XCTAssertFalse(tool["description"]?.stringValue?.isEmpty ?? true)
            let schema = try XCTUnwrap(tool["inputSchema"]?.objectValue)
            XCTAssertEqual(schema["type"]?.stringValue, "object")
            XCTAssertNotNil(schema["properties"]?.objectValue)
            XCTAssertNotNil(schema["required"]?.arrayValue)
            XCTAssertEqual(schema["additionalProperties"]?.boolValue, false)
        }

        let search = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_search" })
        XCTAssertEqual(search["inputSchema"]?["required"], .array([.string("query")]))
        XCTAssertEqual(Set(search["inputSchema"]?["properties"]?.objectValue?.keys.map { $0 } ?? []), ["query", "limit", "bound"])
        XCTAssertEqual(search["inputSchema"]?["properties"]?["limit"]?["type"]?.stringValue, "integer")
        XCTAssertEqual(search["inputSchema"]?["properties"]?["limit"]?["minimum"]?.intValue, 1)

        let action = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_action" })
        XCTAssertEqual(action["inputSchema"]?["required"], .array([.string("item")]))
        XCTAssertNotNil(action["inputSchema"]?["properties"]?["item"]?["oneOf"]?.arrayValue)
        XCTAssertEqual(action["inputSchema"]?["properties"]?["action"]?["type"]?.stringValue, "string")

        let clipboard = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_clipboard" })
        XCTAssertEqual(clipboard["inputSchema"]?["required"], .array([.string("op")]))
        let clipboardProps = try XCTUnwrap(clipboard["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(clipboardProps["op"]?["enum"], .array([.string("read"), .string("write")]))
        XCTAssertEqual(clipboardProps["kind"]?["enum"], .array([.string("text"), .string("image")]))
        for key in ["kind", "concealedOk", "text", "base64", "concealed", "clearAfterMs"] {
            XCTAssertNotNil(clipboardProps[key], "missing clipboard property \(key)")
        }
        XCTAssertEqual(clipboardProps["clearAfterMs"]?["minimum"]?.intValue, 0)

        let theme = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_theme" })
        XCTAssertEqual(theme["inputSchema"]?["required"], .array([.string("op")]))
        let themeProps = try XCTUnwrap(theme["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(themeProps["op"]?["enum"], .array([.string("current"), .string("list"), .string("apply")]))
        XCTAssertEqual(themeProps["id"]?["type"]?.stringValue, "string")

        let snippets = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_snippets" })
        XCTAssertEqual(snippets["inputSchema"]?["required"], .array([.string("op")]))
        let snippetProps = try XCTUnwrap(snippets["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(snippetProps["op"]?["enum"], .array([.string("list"), .string("get"), .string("save"), .string("delete")]))
        for key in ["id", "title", "text", "keywords", "language"] {
            XCTAssertNotNil(snippetProps[key], "missing snippet property \(key)")
        }
        XCTAssertEqual(snippetProps["keywords"]?["type"]?.stringValue, "array")
        XCTAssertEqual(snippets["annotations"]?["readOnlyHint"]?.boolValue, false)
        XCTAssertEqual(snippets["annotations"]?["destructiveHint"]?.boolValue, true)

        let bookmarks = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_bookmarks" })
        XCTAssertEqual(bookmarks["inputSchema"]?["required"], .array([.string("op")]))
        let bookmarkProps = try XCTUnwrap(bookmarks["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(bookmarkProps["op"]?["enum"], .array([.string("list"), .string("add"), .string("remove")]))
        for key in ["name", "url", "browser", "keywords"] {
            XCTAssertNotNil(bookmarkProps[key], "missing bookmark property \(key)")
        }
        XCTAssertEqual(bookmarks["annotations"]?["readOnlyHint"]?.boolValue, false)
        XCTAssertEqual(bookmarks["annotations"]?["destructiveHint"]?.boolValue, true)

        let webapps = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_webapps" })
        XCTAssertEqual(webapps["inputSchema"]?["required"], .array([.string("op")]))
        let webappProps = try XCTUnwrap(webapps["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(webappProps["op"]?["enum"], .array([.string("list"), .string("add"), .string("remove")]))
        for key in ["id", "name", "url", "shortcut"] {
            XCTAssertNotNil(webappProps[key], "missing webapp property \(key)")
        }
        XCTAssertEqual(webapps["annotations"]?["readOnlyHint"]?.boolValue, false)
        XCTAssertEqual(webapps["annotations"]?["destructiveHint"]?.boolValue, true)

        let cron = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_cron" })
        XCTAssertEqual(cron["inputSchema"]?["required"], .array([.string("op")]))
        let cronProps = try XCTUnwrap(cron["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(cronProps["op"]?["enum"], .array([
            .string("list"), .string("run"), .string("enable"), .string("disable"), .string("remove"),
        ]))
        XCTAssertEqual(cronProps["id"]?["type"]?.stringValue, "string")
        XCTAssertEqual(cron["annotations"]?["readOnlyHint"]?.boolValue, false)
        XCTAssertEqual(cron["annotations"]?["destructiveHint"]?.boolValue, true)

        let agent = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "palette_agent" })
        XCTAssertEqual(agent["inputSchema"]?["required"], .array([.string("op")]))
        let agentProps = try XCTUnwrap(agent["inputSchema"]?["properties"]?.objectValue)
        XCTAssertEqual(agentProps["op"]?["enum"], .array([.string("list"), .string("audit")]))
        XCTAssertEqual(agentProps["limit"]?["type"]?.stringValue, "integer")
        XCTAssertEqual(agentProps["limit"]?["minimum"]?.intValue, 1)
        XCTAssertEqual(agent["annotations"]?["readOnlyHint"]?.boolValue, true)
        XCTAssertEqual(agent["annotations"]?["destructiveHint"]?.boolValue, false)
        // Policy mutation is never exposed over MCP.
        for tool in tools {
            let name = tool["name"]?.stringValue ?? ""
            XCTAssertFalse(name.contains("allow") || name.contains("deny") || name.contains("revoke"))
            let enumValues = (tool["inputSchema"]?["properties"]?["op"]?["enum"]?.arrayValue ?? []).compactMap(\.stringValue)
            for value in enumValues {
                XCTAssertFalse(["allow", "deny", "revoke"].contains(value), "\(name) exposes policy mutation op \(value)")
            }
        }
        for tool in tools where ["palette_snippets", "palette_bookmarks", "palette_webapps", "palette_cron", "palette_agent"].contains(tool["name"]?.stringValue ?? "") {
            let description = try XCTUnwrap(tool["description"]?.stringValue)
            XCTAssertTrue(description.contains("-32001"), "\(tool["name"]?.stringValue ?? "") should explain -32001")
            XCTAssertTrue(description.contains("palette agent allow"), "\(tool["name"]?.stringValue ?? "") should name local CLI recovery")
            XCTAssertTrue(description.lowercased().contains("never change policy") || description.lowercased().contains("never expose"))
        }
    }

    // MARK: tools/call mapping

    func testToolsCallMapsOntoSocketMethods() async throws {
        let recorder = InvokerRecorder { method, _ in
            .object(["method": .string(method), "ok": .bool(true)])
        }
        let handler = makeHandler(recorder: recorder)

        func check(
            _ name: String,
            _ arguments: JSONValue,
            method: String,
            params: JSONValue,
            file: StaticString = #filePath,
            line: UInt = #line
        ) async throws {
            let response = try await callTool(handler, name: name, arguments: arguments)
            XCTAssertNil(response.error, file: file, line: line)
            XCTAssertNotEqual(response.result?["isError"]?.boolValue, true, file: file, line: line)
            let text = try toolText(response)
            let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
            XCTAssertEqual(decoded, .object(["method": .string(method), "ok": .bool(true)]), file: file, line: line)
            let call = try XCTUnwrap(recorder.calls.last, file: file, line: line)
            XCTAssertEqual(call.method, method, file: file, line: line)
            XCTAssertEqual(call.params, params, file: file, line: line)
        }

        try await check(
            "palette_search",
            .object(["query": .string("github pr"), "limit": .int(20), "bound": .string("ghp")]),
            method: "search",
            params: .object(["query": .string("github pr"), "limit": .int(20), "bound": .string("ghp")])
        )
        try await check(
            "palette_search",
            .object(["query": .string("plain")]),
            method: "search",
            params: .object(["query": .string("plain")])
        )
        try await check(
            "palette_action",
            .object(["item": .string("gh:pr:1842"), "action": .string("open")]),
            method: "action",
            params: .object(["item": .string("gh:pr:1842"), "action": .string("open")])
        )
        let row: JSONValue = .object(["id": .string("row-1"), "title": .string("Row")])
        try await check(
            "palette_action",
            .object(["item": row]),
            method: "action",
            params: .object(["item": row])
        )
        try await check(
            "palette_clipboard",
            .object(["op": .string("read")]),
            method: "clipboard.read",
            params: .object([:])
        )
        try await check(
            "palette_clipboard",
            .object(["op": .string("read"), "kind": .string("image"), "concealedOk": .bool(true)]),
            method: "clipboard.read",
            params: .object(["kind": .string("image"), "concealedOk": .bool(true)])
        )
        try await check(
            "palette_clipboard",
            .object([
                "op": .string("write"),
                "text": .string("secret"),
                "concealed": .bool(true),
                "clearAfterMs": .int(30_000),
            ]),
            method: "clipboard.write",
            params: .object([
                "text": .string("secret"),
                "concealed": .bool(true),
                "clearAfterMs": .int(30_000),
            ])
        )
        try await check(
            "palette_clipboard",
            .object(["op": .string("write"), "base64": .string("aW1hZ2U=")]),
            method: "clipboard.write",
            params: .object(["base64": .string("aW1hZ2U=")])
        )
        try await check(
            "palette_theme",
            .object(["op": .string("current")]),
            method: "theme.current",
            params: .object([:])
        )
        try await check(
            "palette_theme",
            .object(["op": .string("list")]),
            method: "theme.list",
            params: .object([:])
        )
        try await check(
            "palette_theme",
            .object(["op": .string("apply"), "id": .string("solarized")]),
            method: "theme.apply",
            params: .object(["id": .string("solarized")])
        )
        try await check(
            "palette_snippets",
            .object(["op": .string("list")]),
            method: "snippets.list",
            params: .object([:])
        )
        try await check(
            "palette_snippets",
            .object(["op": .string("get"), "id": .string("0-Deploy")]),
            method: "snippets.get",
            params: .object(["id": .string("0-Deploy")])
        )
        try await check(
            "palette_snippets",
            .object([
                "op": .string("save"),
                "title": .string("Deploy"),
                "text": .string("make deploy"),
                "keywords": .array([.string("ci"), .string("ops")]),
            ]),
            method: "snippets.save",
            params: .object([
                "title": .string("Deploy"),
                "text": .string("make deploy"),
                "keywords": .array([.string("ci"), .string("ops")]),
            ])
        )
        try await check(
            "palette_snippets",
            .object([
                "op": .string("save"),
                "id": .string("0-Deploy"),
                "title": .string("Deploy"),
                "language": .string("sh"),
            ]),
            method: "snippets.save",
            params: .object([
                "id": .string("0-Deploy"),
                "title": .string("Deploy"),
                "language": .string("sh"),
            ])
        )
        try await check(
            "palette_snippets",
            .object(["op": .string("delete"), "id": .string("0-Deploy")]),
            method: "snippets.delete",
            params: .object(["id": .string("0-Deploy")])
        )
        try await check(
            "palette_bookmarks",
            .object(["op": .string("list")]),
            method: "bookmarks.list",
            params: .object([:])
        )
        try await check(
            "palette_bookmarks",
            .object([
                "op": .string("add"),
                "name": .string("Docs"),
                "url": .string("https://example.com"),
                "browser": .string("safari"),
                "keywords": .array([.string("docs")]),
            ]),
            method: "bookmarks.add",
            params: .object([
                "name": .string("Docs"),
                "url": .string("https://example.com"),
                "browser": .string("safari"),
                "keywords": .array([.string("docs")]),
            ])
        )
        try await check(
            "palette_bookmarks",
            .object(["op": .string("remove"), "url": .string("https://example.com")]),
            method: "bookmarks.remove",
            params: .object(["url": .string("https://example.com")])
        )
        try await check(
            "palette_webapps",
            .object(["op": .string("list")]),
            method: "webapps.list",
            params: .object([:])
        )
        try await check(
            "palette_webapps",
            .object([
                "op": .string("add"),
                "url": .string("https://example.com"),
                "name": .string("Example"),
                "shortcut": .string("ctrl+alt+e"),
            ]),
            method: "webapps.add",
            params: .object([
                "url": .string("https://example.com"),
                "name": .string("Example"),
                "shortcut": .string("ctrl+alt+e"),
            ])
        )
        try await check(
            "palette_webapps",
            .object(["op": .string("remove"), "id": .string("w1")]),
            method: "webapps.remove",
            params: .object(["id": .string("w1")])
        )
        try await check(
            "palette_cron",
            .object(["op": .string("list")]),
            method: "cron.list",
            params: .object([:])
        )
        try await check(
            "palette_cron",
            .object(["op": .string("run"), "id": .string("backup")]),
            method: "cron.run",
            params: .object(["id": .string("backup")])
        )
        try await check(
            "palette_cron",
            .object(["op": .string("enable"), "id": .string("backup")]),
            method: "cron.enable",
            params: .object(["id": .string("backup")])
        )
        try await check(
            "palette_cron",
            .object(["op": .string("disable"), "id": .string("backup")]),
            method: "cron.disable",
            params: .object(["id": .string("backup")])
        )
        try await check(
            "palette_cron",
            .object(["op": .string("remove"), "id": .string("backup")]),
            method: "cron.remove",
            params: .object(["id": .string("backup")])
        )
        try await check(
            "palette_agent",
            .object(["op": .string("list")]),
            method: "agent.list",
            params: .object([:])
        )
        try await check(
            "palette_agent",
            .object(["op": .string("audit"), "limit": .int(10)]),
            method: "agent.audit",
            params: .object(["limit": .int(10)])
        )
        try await check(
            "palette_agent",
            .object(["op": .string("audit")]),
            method: "agent.audit",
            params: .object([:])
        )
    }

    func testToolErrorsReturnIsErrorContent() async throws {
        let recorder = InvokerRecorder { _, _ in
            throw JSONRPCError(code: .permissionDenied, message: "denied by user")
        }
        let handler = makeHandler(recorder: recorder)

        let denied = try await callTool(
            handler,
            name: "palette_clipboard",
            arguments: .object(["op": .string("read")])
        )
        XCTAssertNil(denied.error)
        XCTAssertEqual(denied.result?["isError"]?.boolValue, true)
        let deniedText = try toolText(denied)
        XCTAssertTrue(deniedText.contains("-32001"))
        XCTAssertTrue(deniedText.contains("denied by user"))

        let notRunning = InvokerRecorder { _, _ in
            throw PaletteSocketClientError.notRunning
        }
        let notRunningHandler = makeHandler(recorder: notRunning)
        let stopped = try await callTool(
            notRunningHandler,
            name: "palette_theme",
            arguments: .object(["op": .string("list")])
        )
        XCTAssertEqual(stopped.result?["isError"]?.boolValue, true)
        XCTAssertTrue(try toolText(stopped).contains("Palette is not running"))

        // Invalid arguments are readable tool errors and never reach the socket.
        let untouched = InvokerRecorder { _, _ in
            XCTFail("invalid arguments must not invoke the socket")
            return .object([:])
        }
        let invalidHandler = makeHandler(recorder: untouched)
        let invalidCalls: [(String, JSONValue)] = [
            ("palette_search", .object([:])),
            ("palette_search", .object(["query": .string("x"), "limit": .int(0)])),
            ("palette_search", .object(["query": .string("x"), "bound": .string("")])),
            ("palette_action", .object([:])),
            ("palette_action", .object(["item": .int(1)])),
            ("palette_action", .object(["item": .string("x"), "action": .string("")])),
            ("palette_clipboard", .object([:])),
            ("palette_clipboard", .object(["op": .string("bogus")])),
            ("palette_clipboard", .object(["op": .string("read"), "kind": .string("files")])),
            ("palette_clipboard", .object(["op": .string("write")])),
            ("palette_clipboard", .object(["op": .string("write"), "text": .string("a"), "base64": .string("b")])),
            ("palette_clipboard", .object(["op": .string("write"), "text": .string("a"), "clearAfterMs": .int(-1)])),
            ("palette_theme", .object([:])),
            ("palette_theme", .object(["op": .string("bogus")])),
            ("palette_theme", .object(["op": .string("apply")])),
            ("palette_snippets", .object([:])),
            ("palette_snippets", .object(["op": .string("bogus")])),
            ("palette_snippets", .object(["op": .string("get")])),
            ("palette_snippets", .object(["op": .string("get"), "id": .int(1)])),
            ("palette_snippets", .object(["op": .string("delete")])),
            ("palette_snippets", .object(["op": .string("save")])),
            ("palette_snippets", .object(["op": .string("save"), "title": .string("")])),
            ("palette_snippets", .object(["op": .string("save"), "title": .string("T"), "id": .string("")])),
            ("palette_snippets", .object(["op": .string("save"), "title": .string("T"), "text": .int(1)])),
            ("palette_snippets", .object(["op": .string("save"), "title": .string("T"), "keywords": .string("a,b")])),
            ("palette_snippets", .object(["op": .string("save"), "title": .string("T"), "keywords": .array([.int(1)])])),
            ("palette_snippets", .object(["op": .string("save"), "title": .string("T"), "language": .int(1)])),
            ("palette_bookmarks", .object([:])),
            ("palette_bookmarks", .object(["op": .string("bogus")])),
            ("palette_bookmarks", .object(["op": .string("add")])),
            ("palette_bookmarks", .object(["op": .string("add"), "name": .string("Docs")])),
            ("palette_bookmarks", .object(["op": .string("add"), "name": .string(""), "url": .string("https://example.com")])),
            ("palette_bookmarks", .object(["op": .string("add"), "name": .string("Docs"), "url": .string("https://example.com"), "browser": .int(1)])),
            ("palette_bookmarks", .object(["op": .string("add"), "name": .string("Docs"), "url": .string("https://example.com"), "keywords": .string("docs")])),
            ("palette_bookmarks", .object(["op": .string("remove")])),
            ("palette_bookmarks", .object(["op": .string("remove"), "url": .string("")])),
            ("palette_webapps", .object([:])),
            ("palette_webapps", .object(["op": .string("bogus")])),
            ("palette_webapps", .object(["op": .string("add")])),
            ("palette_webapps", .object(["op": .string("add"), "url": .string("https://example.com"), "name": .int(1)])),
            ("palette_webapps", .object(["op": .string("add"), "url": .string("https://example.com"), "shortcut": .int(1)])),
            ("palette_webapps", .object(["op": .string("remove")])),
            ("palette_webapps", .object(["op": .string("remove"), "id": .string("")])),
            ("palette_cron", .object([:])),
            ("palette_cron", .object(["op": .string("bogus")])),
            ("palette_cron", .object(["op": .string("run")])),
            ("palette_cron", .object(["op": .string("enable")])),
            ("palette_cron", .object(["op": .string("disable"), "id": .int(1)])),
            ("palette_cron", .object(["op": .string("remove")])),
            ("palette_agent", .object([:])),
            ("palette_agent", .object(["op": .string("bogus")])),
            ("palette_agent", .object(["op": .string("allow")])),
            ("palette_agent", .object(["op": .string("deny"), "capability": .string("snippets.write")])),
            ("palette_agent", .object(["op": .string("revoke"), "capability": .string("snippets.write")])),
            ("palette_agent", .object(["op": .string("audit"), "limit": .int(0)])),
            ("palette_agent", .object(["op": .string("audit"), "limit": .string("10")])),
        ]
        for (name, arguments) in invalidCalls {
            let response = try await callTool(invalidHandler, name: name, arguments: arguments)
            XCTAssertNil(response.error, "\(name) \(arguments)")
            XCTAssertEqual(response.result?["isError"]?.boolValue, true, "\(name) \(arguments)")
            XCTAssertFalse(try toolText(response).isEmpty)
        }
        XCTAssertTrue(untouched.calls.isEmpty)
    }

    func testAgentToolDenialReturnsPermissionDeniedError() async throws {
        let recorder = InvokerRecorder { _, _ in
            throw JSONRPCError(
                code: .permissionDenied,
                message: "Permission denied; approve in Palette or run `palette agent allow cron.run`"
            )
        }
        let handler = makeHandler(recorder: recorder)
        let denied = try await callTool(
            handler,
            name: "palette_cron",
            arguments: .object(["op": .string("run"), "id": .string("backup")])
        )
        XCTAssertNil(denied.error)
        XCTAssertEqual(denied.result?["isError"]?.boolValue, true)
        let text = try toolText(denied)
        XCTAssertTrue(text.contains("-32001"))
        XCTAssertTrue(text.contains("palette agent allow cron.run"))
        XCTAssertEqual(recorder.calls.last?.method, "cron.run")

        let snippetsDenied = try await callTool(
            handler,
            name: "palette_snippets",
            arguments: .object(["op": .string("save"), "title": .string("T"), "text": .string("x")])
        )
        XCTAssertEqual(snippetsDenied.result?["isError"]?.boolValue, true)
        XCTAssertTrue(try toolText(snippetsDenied).contains("-32001"))
    }

    func testUnknownToolMethodPingAndParseError() async throws {
        let handler = makeHandler()

        let unknownTool = try await decodeResponse(await handler.handle(frame: try request(
            method: "tools/call",
            params: .object(["name": .string("palette_nope"), "arguments": .object([:])])
        )))
        XCTAssertEqual(unknownTool.error?.code, JSONRPCErrorCode.invalidParams.rawValue)
        XCTAssertNil(unknownTool.result)

        let missingName = try await decodeResponse(await handler.handle(frame: try request(
            method: "tools/call",
            params: .object(["arguments": .object([:])])
        )))
        XCTAssertEqual(missingName.error?.code, JSONRPCErrorCode.invalidParams.rawValue)

        let badArguments = try await decodeResponse(await handler.handle(frame: try request(
            method: "tools/call",
            params: .object(["name": .string("palette_theme"), "arguments": .string("nope")])
        )))
        XCTAssertEqual(badArguments.error?.code, JSONRPCErrorCode.invalidParams.rawValue)

        let badParams = try await decodeResponse(await handler.handle(frame: try request(
            method: "tools/list",
            params: .array([])
        )))
        XCTAssertEqual(badParams.error?.code, JSONRPCErrorCode.invalidParams.rawValue)

        let unknownMethod = try await decodeResponse(await handler.handle(frame: try request(method: "prompts/list")))
        XCTAssertEqual(unknownMethod.error?.code, JSONRPCErrorCode.methodNotFound.rawValue)

        let ping = try await decodeResponse(await handler.handle(frame: try request(method: "ping")))
        XCTAssertEqual(ping.result, .object([:]))

        let parseErrorData = await handler.handle(frame: Data("not json".utf8))
        let parseError = try decodeResponse(parseErrorData)
        XCTAssertNil(parseError.id)
        XCTAssertEqual(parseError.error?.code, JSONRPCErrorCode.parseError.rawValue)

        // Client responses are ignored without a reply.
        let clientResponse = try JSONRPCCodec.encode(JSONRPCResponse(id: "x", result: .object([:])))
        let ignored = await handler.handle(frame: clientResponse)
        XCTAssertNil(ignored)
    }

    // MARK: Stdio server

    func testStdioServerWritesOnlyProtocolFrames() async throws {
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let logs = TestBox<[String]>([])
        let recorder = InvokerRecorder { method, _ in
            .object(["method": .string(method), "ok": .bool(true)])
        }
        let handler = makeHandler(recorder: recorder, log: { message in
            logs.withLock { $0.append(message) }
        })
        let server = MCPServer(
            handler: handler,
            input: inputPipe.fileHandleForReading,
            output: outputPipe.fileHandleForWriting,
            log: { message in
                logs.withLock { $0.append(message) }
            }
        )

        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            server.run()
            done.signal()
        }

        let initializeLine = String(data: try request(
            id: "i1",
            method: "initialize",
            params: .object(["protocolVersion": .string("2025-11-25")])
        ), encoding: .utf8)!
        let splitIndex = initializeLine.index(initializeLine.startIndex, offsetBy: initializeLine.count / 2)
        let firstHalf = String(initializeLine[..<splitIndex])
        let secondHalf = String(initializeLine[splitIndex...])
        let writeHandle = inputPipe.fileHandleForWriting
        writeHandle.write(Data(firstHalf.utf8))
        writeHandle.write(Data(secondHalf.utf8))
        writeHandle.write(try JSONRPCCodec.encode(JSONRPCNotification(method: "notifications/initialized")))
        writeHandle.write(try request(id: 2, method: "tools/list"))
        writeHandle.write(try request(
            id: 3,
            method: "tools/call",
            params: .object([
                "name": .string("palette_theme"),
                "arguments": .object(["op": .string("current")]),
            ])
        ))
        writeHandle.write(Data("not json\n".utf8))
        writeHandle.write(try request(id: 4, method: "bogus/method"))
        writeHandle.write(try request(id: 5, method: "ping"))
        try writeHandle.close()

        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        try? outputPipe.fileHandleForWriting.close()
        let output = try outputPipe.fileHandleForReading.readToEnd() ?? Data()
        let text = try XCTUnwrap(String(data: output, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("\n"))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        XCTAssertEqual(lines.count, 6, "stdout must contain only protocol frames: \(text)")

        var responseIDs = Set<String>()
        var sawParseError = false
        for line in lines {
            let frame = JSONRPCCodec.decode(Data(line.utf8))
            guard case .message(.response(let response)) = frame else {
                XCTFail("non-response frame on stdout: \(line)")
                continue
            }
            if let id = response.id {
                responseIDs.insert(id.description)
            } else if response.error?.code == JSONRPCErrorCode.parseError.rawValue {
                sawParseError = true
            }
        }
        XCTAssertEqual(responseIDs, ["i1", "2", "3", "4", "5"])
        XCTAssertTrue(sawParseError)
        XCTAssertTrue(logs.current.contains("MCP notification: notifications/initialized"))
        XCTAssertEqual(recorder.calls.count, 1)
        XCTAssertEqual(recorder.calls.first?.method, "theme.current")
    }

    func testStdioServerRespondsWithoutWaitingForInputEOF() throws {
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let handler = makeHandler(recorder: InvokerRecorder { _, _ in .object([:]) })
        let server = MCPServer(
            handler: handler,
            input: inputPipe.fileHandleForReading,
            output: outputPipe.fileHandleForWriting
        )
        let running = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            server.run()
            running.signal()
        }
        let responseBox = TestBox<Data>(Data())
        let received = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var data = Data()
            while !data.contains(UInt8(ascii: "\n")) {
                let chunk = outputPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
            }
            responseBox.withLock { $0 = data }
            received.signal()
        }
        defer {
            try? inputPipe.fileHandleForWriting.close()
            try? outputPipe.fileHandleForReading.close()
        }

        inputPipe.fileHandleForWriting.write(try request(
            id: "live",
            method: "initialize",
            params: .object(["protocolVersion": .string("2025-11-25")])
        ))
        XCTAssertEqual(received.wait(timeout: .now() + 3), .success, "interactive client saw no response")
        let response = try decodeResponse(responseBox.current)
        XCTAssertEqual(response.id, .string("live"))
        XCTAssertEqual(response.result?["protocolVersion"], .string("2025-11-25"))

        try inputPipe.fileHandleForWriting.close()
        XCTAssertEqual(running.wait(timeout: .now() + 3), .success)
    }
}

