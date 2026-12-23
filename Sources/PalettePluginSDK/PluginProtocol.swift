import Foundation
import PaletteCore

// MARK: - Plugin declaration and handshake

public struct PluginTriggerDeclaration: Equatable, Sendable {
    public var trigger: String
    public var capability: String
    public var label: String?

    public init(trigger: String, capability: String, label: String? = nil) {
        self.trigger = trigger
        self.capability = capability
        self.label = label
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "trigger": .string(trigger),
            "capability": .string(capability),
        ]
        if let label { object["label"] = .string(label) }
        return .object(object)
    }
}

public struct PluginDeclaration: Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var protocolVersion: Int
    public var capabilities: [String]
    public var triggers: [PluginTriggerDeclaration]

    public init(
        id: String,
        name: String,
        version: String,
        protocolVersion: Int = 1,
        capabilities: [String],
        triggers: [PluginTriggerDeclaration]
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
        self.triggers = triggers
    }

    public func initializeParams() -> JSONValue {
        .object([
            "protocol": .int(protocolVersion),
            "plugin": .object([
                "id": .string(id),
                "name": .string(name),
                "version": .string(version),
            ]),
            "capabilities": .array(capabilities.map { .string($0) }),
            "triggers": .array(triggers.map(\.jsonValue)),
        ])
    }
}

public struct PluginHostTrigger: Equatable, Sendable {
    public var trigger: String
    public var capability: String
    public var label: String?

    public init(trigger: String, capability: String, label: String? = nil) {
        self.trigger = trigger
        self.capability = capability
        self.label = label
    }
}

public struct PluginHostInfo: Equatable, Sendable {
    public var hostVersion: String?
    public var granted: [String]
    public var capabilities: [String]
    public var triggers: [PluginHostTrigger]
    public var settings: [String: JSONValue]
    public var raw: JSONValue

    public init(
        hostVersion: String? = nil,
        granted: [String] = [],
        capabilities: [String] = [],
        triggers: [PluginHostTrigger] = [],
        settings: [String: JSONValue] = [:],
        raw: JSONValue = .object([:])
    ) {
        self.hostVersion = hostVersion
        self.granted = granted
        self.capabilities = capabilities
        self.triggers = triggers
        self.settings = settings
        self.raw = raw
    }

    public func isGranted(_ permission: String) -> Bool {
        granted.contains(permission)
    }

    /// Parse the host's `initialize` request params.
    public static func parse(_ params: JSONValue?) -> PluginHostInfo {
        let object = params?.objectValue ?? [:]
        let hostVersion = object["host"]?.objectValue?["version"]?.stringValue
        let granted = (object["granted"]?.arrayValue ?? []).compactMap(\.stringValue)
        let capabilities = (object["capabilities"]?.arrayValue ?? []).compactMap(\.stringValue)
        let triggers = (object["triggers"]?.arrayValue ?? []).compactMap { raw -> PluginHostTrigger? in
            guard let trigger = raw.objectValue?["trigger"]?.stringValue,
                  let capability = raw.objectValue?["capability"]?.stringValue else { return nil }
            return PluginHostTrigger(
                trigger: trigger,
                capability: capability,
                label: raw.objectValue?["label"]?.stringValue
            )
        }
        let settings = object["settings"]?.objectValue ?? [:]
        return PluginHostInfo(
            hostVersion: hostVersion,
            granted: granted,
            capabilities: capabilities,
            triggers: triggers,
            settings: settings,
            raw: params ?? .null
        )
    }
}

// MARK: - Rows and actions

public enum PluginIcon: Equatable, Sendable {
    case symbol(String)
    case file(String)
    case url(String)
    case base64(String)

    public var jsonValue: JSONValue {
        switch self {
        case .symbol(let value): return .object(["type": .string("symbol"), "value": .string(value)])
        case .file(let value): return .object(["type": .string("file"), "value": .string(value)])
        case .url(let value): return .object(["type": .string("url"), "value": .string(value)])
        case .base64(let value): return .object(["type": .string("base64"), "value": .string(value)])
        }
    }
}

public struct PluginAction: Equatable, Sendable {
    public var id: String
    public var title: String
    public var kind: String
    public var value: JSONValue?
    public var concealed: Bool?
    public var clearAfterMs: Int?
    public var shortcut: String?

    public init(
        id: String,
        title: String,
        kind: String = "custom",
        value: JSONValue? = nil,
        concealed: Bool? = nil,
        clearAfterMs: Int? = nil,
        shortcut: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.value = value
        self.concealed = concealed
        self.clearAfterMs = clearAfterMs
        self.shortcut = shortcut
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "kind": .string(kind),
        ]
        if let value { object["value"] = value }
        if let concealed { object["concealed"] = .bool(concealed) }
        if let clearAfterMs { object["clear_after_ms"] = .int(clearAfterMs) }
        if let shortcut { object["shortcut"] = .string(shortcut) }
        return .object(object)
    }
}

public struct PluginTrouble: Equatable, Sendable {
    public var title: String
    public var detail: String?
    public var settingsAnchor: String?

    public init(title: String, detail: String? = nil, settingsAnchor: String? = nil) {
        self.title = title
        self.detail = detail
        self.settingsAnchor = settingsAnchor
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["title": .string(title)]
        if let detail { object["detail"] = .string(detail) }
        if let settingsAnchor { object["settingsAnchor"] = .string(settingsAnchor) }
        return .object(object)
    }
}

/// Rich row preview carried on the wire as `{type, value, …}`. Mirrors the
/// kernel's `ItemPreview` without requiring AppKit in plugins.
public enum PluginPreview: Equatable, Sendable {
    case text(String)
    case image(base64: String, width: Int, height: Int)
    case files([String])
    case document(url: String, kind: String)

    public var jsonValue: JSONValue {
        switch self {
        case .text(let text):
            return .object([
                "type": .string("text"),
                "value": .string(text),
            ])
        case .image(let base64, let width, let height):
            return .object([
                "type": .string("image"),
                "value": .string(base64),
                "width": .int(width),
                "height": .int(height),
            ])
        case .files(let paths):
            return .object([
                "type": .string("files"),
                "value": .array(paths.map { .string($0) }),
            ])
        case .document(let url, let kind):
            return .object([
                "type": .string("document"),
                "value": .string(url),
                "kind": .string(kind),
            ])
        }
    }
}

public struct PluginRow: Equatable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: PluginIcon?
    public var badge: String?
    public var group: String?
    public var accent: String?
    public var score: Double?
    public var preview: PluginPreview?
    public var copyable: [String]?
    public var selectable: Bool?
    public var payload: JSONValue?
    public var trouble: PluginTrouble?
    /// Snippet capability extra: the raw snippet body.
    public var body: String?
    /// Snippet capability extra: language hint, e.g. `swift`.
    public var language: String?
    /// Snippet capability extra: placeholder names found in `body`.
    public var placeholders: [String]?
    /// Theme capability extra: palette swatches in the theme's role order.
    public var palette: [String]?
    /// Theme capability extra: `dark` or `light`.
    public var appearance: String?
    /// CodeHost capability extra: `{owner, name}`.
    public var repo: JSONValue?
    /// CodeHost capability extra: `{kind, number?, sha?, branch?}`.
    public var ref: JSONValue?
    /// CodeHost capability extra: `open`, `draft`, `merged` or `closed`.
    public var state: String?
    /// Files capability extra: absolute path of the row.
    public var path: String?
    /// Files capability extra: whether the path is a directory.
    public var isDirectory: Bool?
    /// Files capability extra: file size in bytes, when known.
    public var size: Int?
    /// Files capability extra: modification time as Unix epoch seconds.
    public var modified: Double?
    /// Capture capability extra: `screenshot` or `recording`.
    public var kind: String?
    /// Capture capability extra: video duration in milliseconds.
    public var durationMs: Int?
    public var actions: [PluginAction]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: PluginIcon? = nil,
        badge: String? = nil,
        group: String? = nil,
        accent: String? = nil,
        score: Double? = nil,
        preview: PluginPreview? = nil,
        copyable: [String]? = nil,
        selectable: Bool? = nil,
        payload: JSONValue? = nil,
        trouble: PluginTrouble? = nil,
        body: String? = nil,
        language: String? = nil,
        placeholders: [String]? = nil,
        palette: [String]? = nil,
        appearance: String? = nil,
        repo: JSONValue? = nil,
        ref: JSONValue? = nil,
        state: String? = nil,
        path: String? = nil,
        isDirectory: Bool? = nil,
        size: Int? = nil,
        modified: Double? = nil,
        kind: String? = nil,
        durationMs: Int? = nil,
        actions: [PluginAction] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.badge = badge
        self.group = group
        self.accent = accent
        self.score = score
        self.preview = preview
        self.copyable = copyable
        self.selectable = selectable
        self.payload = payload
        self.trouble = trouble
        self.body = body
        self.language = language
        self.placeholders = placeholders
        self.palette = palette
        self.appearance = appearance
        self.repo = repo
        self.ref = ref
        self.state = state
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.kind = kind
        self.durationMs = durationMs
        self.actions = actions
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
        ]
        if let subtitle { object["subtitle"] = .string(subtitle) }
        if let icon { object["icon"] = icon.jsonValue }
        if let badge { object["badge"] = .string(badge) }
        if let group { object["group"] = .string(group) }
        if let accent { object["accent"] = .string(accent) }
        if let score { object["score"] = .double(score) }
        if let preview { object["preview"] = preview.jsonValue }
        if let copyable, !copyable.isEmpty {
            object["copyable"] = .array(copyable.map { .string($0) })
        }
        if let selectable { object["selectable"] = .bool(selectable) }
        if let payload { object["payload"] = payload }
        if let trouble { object["trouble"] = trouble.jsonValue }
        if let body { object["body"] = .string(body) }
        if let language { object["language"] = .string(language) }
        if let placeholders {
            object["placeholders"] = .array(placeholders.map { .string($0) })
        }
        if let palette {
            object["palette"] = .array(palette.map { .string($0) })
        }
        if let appearance { object["appearance"] = .string(appearance) }
        if let repo { object["repo"] = repo }
        if let ref { object["ref"] = ref }
        if let state { object["state"] = .string(state) }
        if let path { object["path"] = .string(path) }
        if let isDirectory { object["isDirectory"] = .bool(isDirectory) }
        if let size { object["size"] = .int(size) }
        if let modified { object["modified"] = .double(modified) }
        if let kind { object["kind"] = .string(kind) }
        if let durationMs { object["durationMs"] = .int(durationMs) }
        if !actions.isEmpty {
            object["actions"] = .array(actions.map(\.jsonValue))
        }
        return .object(object)
    }
}

// MARK: - Requests and replies

public struct PluginSearchRequest: Equatable, Sendable {
    /// Correlation id used for `search` notifications back to the host.
    public var requestID: JSONRPCID
    public var query: String
    public var trigger: String?
    public var capability: String?
    public var bound: Bool
    public var limit: Int
    /// Row ids the user multi-selected with Space, for selectable rows.
    public var selectedIDs: Set<String>
    public var raw: JSONValue

    public init(
        requestID: JSONRPCID,
        query: String,
        trigger: String? = nil,
        capability: String? = nil,
        bound: Bool = false,
        limit: Int = 20,
        raw: JSONValue = .object([:])
    ) {
        self.init(
            requestID: requestID,
            query: query,
            trigger: trigger,
            capability: capability,
            bound: bound,
            limit: limit,
            selectedIDs: [],
            raw: raw
        )
    }

    public init(
        requestID: JSONRPCID,
        query: String,
        trigger: String? = nil,
        capability: String? = nil,
        bound: Bool = false,
        limit: Int = 20,
        selectedIDs: Set<String>,
        raw: JSONValue = .object([:])
    ) {
        self.requestID = requestID
        self.query = query
        self.trigger = trigger
        self.capability = capability
        self.bound = bound
        self.limit = limit
        self.selectedIDs = selectedIDs
        self.raw = raw
    }

    public static func parse(requestID: JSONRPCID, params: JSONValue?) -> PluginSearchRequest {
        let object = params?.objectValue ?? [:]
        let hints = object["hints"]?.objectValue ?? [:]
        let correlationID = object["id"].flatMap(rpcID) ?? requestID
        return PluginSearchRequest(
            requestID: correlationID,
            query: object["query"]?.stringValue ?? "",
            trigger: hints["trigger"]?.stringValue,
            capability: hints["capability"]?.stringValue,
            bound: hints["bound"]?.boolValue ?? false,
            limit: object["limit"]?.intValue ?? 20,
            selectedIDs: Set((object["selectedIDs"]?.arrayValue ?? []).compactMap(\.stringValue)),
            raw: params ?? .null
        )
    }
}

public enum PluginSearchOutcome: Equatable, Sendable {
    /// One-shot result; the server responds with `{items, partial: false}`.
    case rows([PluginRow])
    /// The handler already acknowledged the stream and sent notifications.
    case acknowledged
}

public struct PluginInvokeAction: Equatable, Sendable {
    public var id: String
    public var kind: String
    public var value: JSONValue?

    public init(id: String, kind: String, value: JSONValue? = nil) {
        self.id = id
        self.kind = kind
        self.value = value
    }

    public var stringValue: String? { value?.stringValue }
}

public struct PluginInvokeItem: Equatable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var payload: JSONValue?

    public init(id: String, title: String, subtitle: String = "", payload: JSONValue? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.payload = payload
    }
}

public struct PluginInvokeRequest: Equatable, Sendable {
    public var requestID: JSONRPCID
    public var action: PluginInvokeAction
    public var item: PluginInvokeItem
    public var raw: JSONValue

    public init(requestID: JSONRPCID, action: PluginInvokeAction, item: PluginInvokeItem, raw: JSONValue = .object([:])) {
        self.requestID = requestID
        self.action = action
        self.item = item
        self.raw = raw
    }

    public static func parse(requestID: JSONRPCID, params: JSONValue?) -> PluginInvokeRequest {
        let object = params?.objectValue ?? [:]
        let actionObject = object["action"]?.objectValue ?? [:]
        let itemObject = object["item"]?.objectValue ?? [:]
        let correlationID = object["id"].flatMap(rpcID) ?? requestID
        return PluginInvokeRequest(
            requestID: correlationID,
            action: PluginInvokeAction(
                id: actionObject["id"]?.stringValue ?? "",
                kind: actionObject["kind"]?.stringValue ?? "custom",
                value: actionObject["value"]
            ),
            item: PluginInvokeItem(
                id: itemObject["id"]?.stringValue ?? "",
                title: itemObject["title"]?.stringValue ?? "",
                subtitle: itemObject["subtitle"]?.stringValue ?? "",
                payload: itemObject["payload"]
            ),
            raw: params ?? .null
        )
    }
}

public struct PluginInvokeResult: Equatable, Sendable {
    public var ok: Bool
    public var message: String?

    public init(ok: Bool = true, message: String? = nil) {
        self.ok = ok
        self.message = message
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["ok": .bool(ok)]
        if let message { object["message"] = .string(message) }
        return .object(object)
    }
}

func rpcID(_ value: JSONValue) -> JSONRPCID? {
    switch value {
    case .string(let string): return .string(string)
    case .int(let int): return .int(int)
    default: return nil
    }
}
