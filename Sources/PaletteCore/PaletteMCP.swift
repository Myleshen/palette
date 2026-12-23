import Foundation
import Darwin

public typealias MCPToolInvoker = @Sendable (_ method: String, _ params: JSONValue) async throws -> JSONValue

public struct MCPToolResult: Equatable, Sendable {
    public var content: [JSONValue]
    public var isError: Bool

    public init(text: String, isError: Bool = false) {
        self.content = [.object(["type": .string("text"), "text": .string(text)])]
        self.isError = isError
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["content": .array(content)]
        if isError {
            object["isError"] = .bool(true)
        }
        return .object(object)
    }
}

public struct MCPToolDefinition: Equatable, Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue
    public var annotations: JSONValue? = nil

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
        ]
        if let annotations {
            object["annotations"] = annotations
        }
        return .object(object)
    }
}

private enum MCPToolError: Error {
    case invalid(String)

    var message: String {
        switch self {
        case .invalid(let message): return message
        }
    }
}

/// MCP JSON-RPC handler. Maps the four Palette tools onto socket methods
/// through `invoker`; no Palette logic lives here.
public final class MCPHandler: @unchecked Sendable {
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static let latestProtocolVersion = "2025-11-25"

    private let invoker: MCPToolInvoker
    private let serverName: String
    private let serverVersion: String
    private let supportedProtocolVersions: [String]
    private let log: (@Sendable (String) -> Void)?
    private let onClientInfo: (@Sendable (PaletteClientInfo) -> Void)?

    public init(
        invoker: @escaping MCPToolInvoker,
        serverName: String = "palette",
        serverVersion: String = "3.2.0-beta.2",
        supportedProtocolVersions: [String] = MCPHandler.supportedProtocolVersions,
        log: (@Sendable (String) -> Void)? = nil,
        onClientInfo: (@Sendable (PaletteClientInfo) -> Void)? = nil
    ) {
        self.invoker = invoker
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.supportedProtocolVersions = supportedProtocolVersions
        self.log = log
        self.onClientInfo = onClientInfo
    }

    // MARK: Tools

    public static let tools: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "palette_search",
            description: "Search Palette through the running app. Returns the same rows, in the same order, as the panel.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object([
                        "type": .string("string"),
                        "description": .string("Search query"),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "minimum": .int(1),
                        "description": .string("Maximum number of rows"),
                    ]),
                    "bound": .object([
                        "type": .string("string"),
                        "description": .string("Provider trigger to bind the search to"),
                    ]),
                ]),
                "required": .array([.string("query")]),
                "additionalProperties": .bool(false),
            ])
        ),
        MCPToolDefinition(
            name: "palette_action",
            description: "Run an action on a Palette row. `item` is a stable item id or a row object from palette_search.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "item": .object([
                        "description": .string("Stable item id or full row object"),
                        "oneOf": .array([
                            .object(["type": .string("string")]),
                            .object(["type": .string("object")]),
                        ]),
                    ]),
                    "action": .object([
                        "type": .string("string"),
                        "description": .string("Action id; omit for the primary action"),
                    ]),
                ]),
                "required": .array([.string("item")]),
                "additionalProperties": .bool(false),
            ])
        ),
        MCPToolDefinition(
            name: "palette_clipboard",
            description: "Read from or write to the Palette host clipboard.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string("read"), .string("write")]),
                        "description": .string("Clipboard operation"),
                    ]),
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("text"), .string("image")]),
                        "description": .string("Read kind (default text)"),
                    ]),
                    "concealedOk": .object([
                        "type": .string("boolean"),
                        "description": .string("Allow reading concealed content"),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("Text to write"),
                    ]),
                    "base64": .object([
                        "type": .string("string"),
                        "description": .string("Base64-encoded image to write"),
                    ]),
                    "concealed": .object([
                        "type": .string("boolean"),
                        "description": .string("Mark a write as concealed"),
                    ]),
                    "clearAfterMs": .object([
                        "type": .string("integer"),
                        "minimum": .int(0),
                        "description": .string("Clear the clipboard after this many milliseconds"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ])
        ),
        MCPToolDefinition(
            name: "palette_theme",
            description: "Read or apply Palette themes.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string("current"), .string("list"), .string("apply")]),
                        "description": .string("Theme operation"),
                    ]),
                    "id": .object([
                        "type": .string("string"),
                        "description": .string("Theme id (required for apply)"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ])
        ),
        MCPToolDefinition(
            name: "palette_snippets",
            description: "List, read, save or delete Palette snippets (snippets.toml). list/get need snippets.read; save/delete need snippets.write. A -32001 error means the user has not approved the capability: ask the user to approve in Palette or run `palette agent allow <capability>` locally; never change policy via MCP.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string("list"), .string("get"), .string("save"), .string("delete")]),
                        "description": .string("Snippet operation"),
                    ]),
                    "id": .object([
                        "type": .string("string"),
                        "description": .string("Snippet id (required for get and delete; optional for save)"),
                    ]),
                    "title": .object([
                        "type": .string("string"),
                        "description": .string("Snippet title (required for save)"),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("Snippet text (save)"),
                    ]),
                    "keywords": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Snippet keywords (save)"),
                    ]),
                    "language": .object([
                        "type": .string("string"),
                        "description": .string("Snippet language (save)"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ]),
            annotations: .object([
                "readOnlyHint": .bool(false),
                "destructiveHint": .bool(true),
            ])
        ),
        MCPToolDefinition(
            name: "palette_bookmarks",
            description: "List, add or remove Palette bookmarks (bookmarks.toml). list needs bookmarks.read; add/remove need bookmarks.write. A -32001 error means the user has not approved the capability: ask the user to approve in Palette or run `palette agent allow <capability>` locally; never change policy via MCP.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string("list"), .string("add"), .string("remove")]),
                        "description": .string("Bookmark operation"),
                    ]),
                    "name": .object([
                        "type": .string("string"),
                        "description": .string("Bookmark name (required for add)"),
                    ]),
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Bookmark URL (required for add and remove)"),
                    ]),
                    "browser": .object([
                        "type": .string("string"),
                        "description": .string("Browser override (add)"),
                    ]),
                    "keywords": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("Bookmark keywords (add)"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ]),
            annotations: .object([
                "readOnlyHint": .bool(false),
                "destructiveHint": .bool(true),
            ])
        ),
        MCPToolDefinition(
            name: "palette_webapps",
            description: "List, add or remove Palette web apps. list needs webapps.read; add/remove need webapps.write. A -32001 error means the user has not approved the capability: ask the user to approve in Palette or run `palette agent allow <capability>` locally; never change policy via MCP.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string("list"), .string("add"), .string("remove")]),
                        "description": .string("Web app operation"),
                    ]),
                    "id": .object([
                        "type": .string("string"),
                        "description": .string("Web app id (required for remove)"),
                    ]),
                    "name": .object([
                        "type": .string("string"),
                        "description": .string("Web app name (add)"),
                    ]),
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Web app URL (required for add)"),
                    ]),
                    "shortcut": .object([
                        "type": .string("string"),
                        "description": .string("Keyboard shortcut (add)"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ]),
            annotations: .object([
                "readOnlyHint": .bool(false),
                "destructiveHint": .bool(true),
            ])
        ),
        MCPToolDefinition(
            name: "palette_cron",
            description: "List, run, enable, disable or remove Palette scheduled scripts (cron.toml). list needs cron.read; enable/disable/remove need cron.write; run needs cron.run. A -32001 error means the user has not approved the capability: ask the user to approve in Palette or run `palette agent allow <capability>` locally; never change policy via MCP.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([
                            .string("list"), .string("run"), .string("enable"), .string("disable"), .string("remove"),
                        ]),
                        "description": .string("Scheduled script operation"),
                    ]),
                    "id": .object([
                        "type": .string("string"),
                        "description": .string("Scheduled script id (required for run, enable, disable and remove)"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ]),
            annotations: .object([
                "readOnlyHint": .bool(false),
                "destructiveHint": .bool(true),
            ])
        ),
        MCPToolDefinition(
            name: "palette_agent",
            description: "Read-only Palette agent policy and audit inspection: list capabilities and their policy status, or read audit entries. Policy mutation (allow, deny, revoke) is local CLI only and is never exposed over MCP. A -32001 error means the user has not approved a capability: ask the user to approve in Palette or run `palette agent allow <capability>` locally; never change policy via MCP.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string("list"), .string("audit")]),
                        "description": .string("Agent inspection operation"),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "minimum": .int(1),
                        "description": .string("Maximum audit entries to return (audit)"),
                    ]),
                ]),
                "required": .array([.string("op")]),
                "additionalProperties": .bool(false),
            ]),
            annotations: .object([
                "readOnlyHint": .bool(true),
                "destructiveHint": .bool(false),
            ])
        ),
    ]

    // MARK: Frame entry points

    /// Decodes and handles one NDJSON frame. Returns an encoded response line
    /// (including trailing newline), or nil for notifications and responses.
    public func handle(frame: Data) async -> Data? {
        switch JSONRPCCodec.decode(frame) {
        case .failure(let error, let id):
            return JSONRPCCodec.encodeError(id: id, error: error)
        case .message(let message):
            return await handle(message: message)
        }
    }

    public func handle(message: JSONRPCMessage) async -> Data? {
        switch message {
        case .request(let request):
            let response = await response(for: request)
            return try? JSONRPCCodec.encode(response)
        case .notification(let notification):
            log?("MCP notification: \(notification.method)")
            return nil
        case .response:
            return nil
        }
    }

    public func response(for request: JSONRPCRequest) async -> JSONRPCResponse {
        do {
            switch request.method {
            case "initialize":
                let result = try initializeResult(params: request.params)
                return JSONRPCResponse(id: request.id, result: result)
            case "ping":
                return JSONRPCResponse(id: request.id, result: .object([:]))
            case "tools/list":
                _ = try paramsObject(request.params)
                return JSONRPCResponse(
                    id: request.id,
                    result: .object(["tools": .array(MCPHandler.tools.map(\.jsonValue))])
                )
            case "tools/call":
                let result = try await callTool(params: request.params)
                return JSONRPCResponse(id: request.id, result: result.jsonValue)
            default:
                throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(request.method)")
            }
        } catch {
            return JSONRPCResponse(id: request.id, error: asJSONRPCError(error))
        }
    }

    // MARK: Methods

    private func initializeResult(params: JSONValue?) throws -> JSONValue {
        let object = try paramsObject(params)
        let requested: String?
        if let raw = object["protocolVersion"] {
            guard let value = raw.stringValue else {
                throw JSONRPCError(code: .invalidParams, message: "protocolVersion must be a string")
            }
            requested = value
        } else {
            requested = nil
        }
        let negotiated: String
        if let requested, supportedProtocolVersions.contains(requested) {
            negotiated = requested
        } else {
            negotiated = supportedProtocolVersions.first ?? MCPHandler.latestProtocolVersion
        }
        var clientInfo = PaletteClientInfo(name: "mcp", version: serverVersion)
        if let rawClient = object["clientInfo"], let objectClient = rawClient.objectValue {
            if let name = objectClient["name"]?.stringValue, !name.isEmpty {
                let version = objectClient["version"]?.stringValue ?? "unknown"
                clientInfo = PaletteClientInfo(name: name, version: version)
            }
        }
        onClientInfo?(clientInfo)
        return .object([
            "protocolVersion": .string(negotiated),
            "capabilities": .object(["tools": .object([:])]),
            "serverInfo": .object([
                "name": .string(serverName),
                "version": .string(serverVersion),
            ]),
        ])
    }

    private func callTool(params: JSONValue?) async throws -> MCPToolResult {
        let object = try paramsObject(params)
        guard let name = object["name"]?.stringValue, !name.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "tools/call requires name")
        }
        let arguments: [String: JSONValue]
        if let raw = object["arguments"] {
            guard let value = raw.objectValue else {
                throw JSONRPCError(code: .invalidParams, message: "arguments must be an object")
            }
            arguments = value
        } else {
            arguments = [:]
        }

        switch name {
        case "palette_search":
            return await callSearch(arguments)
        case "palette_action":
            return await callAction(arguments)
        case "palette_clipboard":
            return await callClipboard(arguments)
        case "palette_theme":
            return await callTheme(arguments)
        case "palette_snippets":
            return await callSnippets(arguments)
        case "palette_bookmarks":
            return await callBookmarks(arguments)
        case "palette_webapps":
            return await callWebapps(arguments)
        case "palette_cron":
            return await callCron(arguments)
        case "palette_agent":
            return await callAgent(arguments)
        default:
            throw JSONRPCError(code: .invalidParams, message: "Unknown tool: \(name)")
        }
    }

    private func callSearch(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let query = try requireString(arguments, "query")
            var limit: Int?
            if let raw = arguments["limit"] {
                guard let value = raw.intValue, value >= 1 else {
                    throw MCPToolError.invalid("limit must be a positive integer")
                }
                limit = value
            }
            var bound: String?
            if let raw = arguments["bound"] {
                guard let value = raw.stringValue, !value.isEmpty else {
                    throw MCPToolError.invalid("bound must be a non-empty string")
                }
                bound = value
            }
            let params = PaletteSearchRequest(query: query, limit: limit, bound: bound).jsonValue
            let result = try await invoker(PaletteSocketProtocol.searchMethod, params)
            return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))
        } catch {
            return toolError(error)
        }
    }

    private func callAction(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            guard let item = arguments["item"] else {
                throw MCPToolError.invalid("item is required")
            }
            switch item {
            case .string(let value) where !value.isEmpty:
                break
            case .object:
                break
            default:
                throw MCPToolError.invalid("item must be a non-empty string or an object")
            }
            var params: [String: JSONValue] = ["item": item]
            if let raw = arguments["action"] {
                guard let value = raw.stringValue, !value.isEmpty else {
                    throw MCPToolError.invalid("action must be a non-empty string")
                }
                params["action"] = .string(value)
            }
            let result = try await invoker(PaletteSocketProtocol.actionMethod, .object(params))
            return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))
        } catch {
            return toolError(error)
        }
    }

    private func callClipboard(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "read":
                var params: [String: JSONValue] = [:]
                if let raw = arguments["kind"] {
                    guard let kind = raw.stringValue, kind == "text" || kind == "image" else {
                        throw MCPToolError.invalid("kind must be \"text\" or \"image\"")
                    }
                    params["kind"] = .string(kind)
                }
                if let raw = arguments["concealedOk"] {
                    guard let value = raw.boolValue else {
                        throw MCPToolError.invalid("concealedOk must be a boolean")
                    }
                    params["concealedOk"] = .bool(value)
                }
                let result = try await invoker(PaletteSocketProtocol.clipboardReadMethod, .object(params))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "write":
                var text: String?
                if let raw = arguments["text"] {
                    guard let value = raw.stringValue else {
                        throw MCPToolError.invalid("text must be a string")
                    }
                    text = value
                }
                var base64: String?
                if let raw = arguments["base64"] {
                    guard let value = raw.stringValue else {
                        throw MCPToolError.invalid("base64 must be a string")
                    }
                    base64 = value
                }
                guard (text != nil) != (base64 != nil) else {
                    throw MCPToolError.invalid("write requires exactly one of text or base64")
                }
                var params: [String: JSONValue] = [:]
                if let text {
                    params["text"] = .string(text)
                }
                if let base64 {
                    params["base64"] = .string(base64)
                }
                if let raw = arguments["concealed"] {
                    guard let value = raw.boolValue else {
                        throw MCPToolError.invalid("concealed must be a boolean")
                    }
                    params["concealed"] = .bool(value)
                }
                if let raw = arguments["clearAfterMs"] {
                    guard let value = raw.intValue, value >= 0 else {
                        throw MCPToolError.invalid("clearAfterMs must be a non-negative integer")
                    }
                    params["clearAfterMs"] = .int(value)
                }
                let result = try await invoker(PaletteSocketProtocol.clipboardWriteMethod, .object(params))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            default:
                throw MCPToolError.invalid("op must be \"read\" or \"write\"")
            }
        } catch {
            return toolError(error)
        }
    }

    private func callTheme(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "current":
                let result = try await invoker(PaletteSocketProtocol.themeCurrentMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))
            case "list":
                let result = try await invoker(PaletteSocketProtocol.themeListMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))
            case "apply":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.themeApplyMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))
            default:
                throw MCPToolError.invalid("op must be \"current\", \"list\" or \"apply\"")
            }
        } catch {
            return toolError(error)
        }
    }

    private func callSnippets(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "list":
                let result = try await invoker(PaletteSocketProtocol.snippetsListMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "get":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.snippetsGetMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "delete":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.snippetsDeleteMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "save":
                let title = try requireString(arguments, "title")
                var params: [String: JSONValue] = ["title": .string(title)]
                if let raw = arguments["id"] {
                    guard let value = raw.stringValue, !value.isEmpty else {
                        throw MCPToolError.invalid("id must be a non-empty string")
                    }
                    params["id"] = .string(value)
                }
                if let raw = arguments["text"] {
                    guard let value = raw.stringValue else {
                        throw MCPToolError.invalid("text must be a string")
                    }
                    params["text"] = .string(value)
                }
                if let keywords = try optionalStringArray(arguments, "keywords") {
                    params["keywords"] = .array(keywords)
                }
                if let language = try optionalString(arguments, "language") {
                    params["language"] = .string(language)
                }
                let result = try await invoker(PaletteSocketProtocol.snippetsSaveMethod, .object(params))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            default:
                throw MCPToolError.invalid("op must be \"list\", \"get\", \"save\" or \"delete\"")
            }
        } catch {
            return toolError(error)
        }
    }

    private func callBookmarks(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "list":
                let result = try await invoker(PaletteSocketProtocol.bookmarksListMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "add":
                let name = try requireString(arguments, "name")
                let url = try requireString(arguments, "url")
                var params: [String: JSONValue] = [
                    "name": .string(name),
                    "url": .string(url),
                ]
                if let browser = try optionalString(arguments, "browser") {
                    params["browser"] = .string(browser)
                }
                if let keywords = try optionalStringArray(arguments, "keywords") {
                    params["keywords"] = .array(keywords)
                }
                let result = try await invoker(PaletteSocketProtocol.bookmarksAddMethod, .object(params))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "remove":
                let url = try requireString(arguments, "url")
                let result = try await invoker(PaletteSocketProtocol.bookmarksRemoveMethod, .object(["url": .string(url)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            default:
                throw MCPToolError.invalid("op must be \"list\", \"add\" or \"remove\"")
            }
        } catch {
            return toolError(error)
        }
    }

    private func callWebapps(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "list":
                let result = try await invoker(PaletteSocketProtocol.webappsListMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "add":
                let url = try requireString(arguments, "url")
                var params: [String: JSONValue] = ["url": .string(url)]
                if let name = try optionalString(arguments, "name") {
                    params["name"] = .string(name)
                }
                if let shortcut = try optionalString(arguments, "shortcut") {
                    params["shortcut"] = .string(shortcut)
                }
                let result = try await invoker(PaletteSocketProtocol.webappsAddMethod, .object(params))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "remove":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.webappsRemoveMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            default:
                throw MCPToolError.invalid("op must be \"list\", \"add\" or \"remove\"")
            }
        } catch {
            return toolError(error)
        }
    }

    private func callCron(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "list":
                let result = try await invoker(PaletteSocketProtocol.cronListMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "run":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.cronRunMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "enable":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.cronEnableMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "disable":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.cronDisableMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "remove":
                let id = try requireString(arguments, "id")
                let result = try await invoker(PaletteSocketProtocol.cronRemoveMethod, .object(["id": .string(id)]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            default:
                throw MCPToolError.invalid("op must be \"list\", \"run\", \"enable\", \"disable\" or \"remove\"")
            }
        } catch {
            return toolError(error)
        }
    }

    private func callAgent(_ arguments: [String: JSONValue]) async -> MCPToolResult {
        do {
            let op = try requireString(arguments, "op")
            switch op {
            case "list":
                let result = try await invoker(PaletteSocketProtocol.agentListMethod, .object([:]))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            case "audit":
                var params: [String: JSONValue] = [:]
                if let raw = arguments["limit"] {
                    guard let value = raw.intValue, value >= 1 else {
                        throw MCPToolError.invalid("limit must be a positive integer")
                    }
                    params["limit"] = .int(value)
                }
                let result = try await invoker(PaletteSocketProtocol.agentAuditMethod, .object(params))
                return MCPToolResult(text: PaletteJSON.string(result, sortedKeys: true))

            default:
                throw MCPToolError.invalid("op must be \"list\" or \"audit\"")
            }
        } catch {
            return toolError(error)
        }
    }

    // MARK: Helpers

    private func optionalString(_ arguments: [String: JSONValue], _ key: String) throws -> String? {
        guard let raw = arguments[key] else { return nil }
        guard let value = raw.stringValue, !value.isEmpty else {
            throw MCPToolError.invalid("\(key) must be a non-empty string")
        }
        return value
    }

    private func optionalStringArray(_ arguments: [String: JSONValue], _ key: String) throws -> [JSONValue]? {
        guard let raw = arguments[key] else { return nil }
        guard let array = raw.arrayValue, array.allSatisfy({ $0.stringValue != nil }) else {
            throw MCPToolError.invalid("\(key) must be an array of strings")
        }
        return array
    }

    private func paramsObject(_ params: JSONValue?) throws -> [String: JSONValue] {
        guard let params else { return [:] }
        guard case .object(let object) = params else {
            throw JSONRPCError(code: .invalidParams, message: "params must be an object")
        }
        return object
    }

    private func requireString(_ arguments: [String: JSONValue], _ key: String) throws -> String {
        guard let value = arguments[key]?.stringValue, !value.isEmpty else {
            throw MCPToolError.invalid("\(key) is required (non-empty string)")
        }
        return value
    }

    private func toolError(_ error: Error) -> MCPToolResult {
        if let toolError = error as? MCPToolError {
            return MCPToolResult(text: toolError.message, isError: true)
        }
        if let rpc = error as? JSONRPCError {
            return MCPToolResult(text: "Error \(rpc.code): \(rpc.message)", isError: true)
        }
        return MCPToolResult(text: error.localizedDescription, isError: true)
    }

    private func asJSONRPCError(_ error: Error) -> JSONRPCError {
        if let rpc = error as? JSONRPCError {
            return rpc
        }
        if error is CancellationError {
            return JSONRPCError(code: .cancelled, message: "Cancelled")
        }
        return JSONRPCError(code: .internalError, message: error.localizedDescription)
    }
}

/// Newline-delimited JSON-RPC server over stdio. Only protocol frames are
/// written to `output`; diagnostics go through `log` (stderr in the CLI).
public final class MCPServer: @unchecked Sendable {
    private let handler: MCPHandler
    private let input: FileHandle
    private let output: FileHandle
    private let log: (@Sendable (String) -> Void)?
    private let writeLock = NSLock()

    public init(
        handler: MCPHandler,
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput,
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.handler = handler
        self.input = input
        self.output = output
        self.log = log
    }

    public func run() {
        let decoder = JSONRPCStreamDecoder()
        let group = DispatchGroup()
        // FileHandle.read(upToCount:) waits for a full buffer on an open pipe;
        // POSIX read returns the current line immediately for interactive MCP clients.
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(input.fileDescriptor, raw.baseAddress, raw.count)
            }
            if count > 0 {
                let chunk = Data(buffer[0..<count])
                for frame in decoder.append(chunk) {
                    process(frame, group: group)
                }
                continue
            }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { log?("MCP input error: \(String(cString: strerror(errno)))") }
            break
        }
        for frame in decoder.finish() {
            process(frame, group: group)
        }
        group.wait()
    }

    private func process(_ frame: JSONRPCDecodedFrame, group: DispatchGroup) {
        switch frame {
        case .failure(let error, let id):
            write(JSONRPCCodec.encodeError(id: id, error: error))
        case .message(let message):
            group.enter()
            let handler = self.handler
            Task { [weak self] in
                let data = await handler.handle(message: message)
                if let data {
                    self?.write(data)
                }
                group.leave()
            }
        }
    }

    private func write(_ data: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        output.write(data)
    }
}
