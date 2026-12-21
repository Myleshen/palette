import Foundation
import PaletteCore

/// Translates the §3.5 row JSON shared by plugins and the legacy command shim
/// into the kernel's `PaletteItem` / `PaletteAction` model.
enum PluginRowCodec {
    static func items(
        from raw: JSONValue?,
        providerID: String,
        providerName: String,
        defaultIcon: IconSpec? = nil
    ) -> [PaletteItem] {
        guard case .array(let values)? = raw else { return [] }
        return values.compactMap {
            item(from: $0, providerID: providerID, providerName: providerName, defaultIcon: defaultIcon)
        }
    }

    static func item(
        from value: JSONValue,
        providerID: String,
        providerName: String,
        defaultIcon: IconSpec? = nil
    ) -> PaletteItem? {
        guard case .object(let object) = value,
              let id = object["id"]?.stringValue,
              !id.isEmpty else { return nil }
        let title = object["title"]?.stringValue ?? id
        let actions = (object["actions"]?.arrayValue ?? []).compactMap(action(from:))
        let copyable = object["copyable"]?.arrayValue?.compactMap(\.stringValue)
        let trouble = trouble(from: object["trouble"])
        return PaletteItem(
            id: id,
            title: title,
            subtitle: object["subtitle"]?.stringValue,
            icon: icon(from: object["icon"]) ?? defaultIcon,
            badge: object["badge"]?.stringValue,
            group: object["group"]?.stringValue,
            accent: object["accent"]?.stringValue,
            score: object["score"]?.doubleValue ?? 0,
            actions: actions,
            preview: preview(from: object["preview"]),
            trouble: trouble,
            selectable: object["selectable"]?.boolValue,
            copyable: copyable?.isEmpty == true ? nil : copyable,
            payload: object["payload"],
            providerID: providerID,
            providerName: providerName,
            repo: object["repo"],
            ref: object["ref"],
            state: object["state"]?.stringValue,
            path: object["path"]?.stringValue,
            isDirectory: object["isDirectory"]?.boolValue ?? object["is_directory"]?.boolValue,
            size: object["size"]?.intValue,
            modified: object["modified"]?.doubleValue,
            kind: object["kind"]?.stringValue,
            durationMs: object["durationMs"]?.intValue ?? object["duration_ms"]?.intValue,
            body: object["body"]?.stringValue,
            language: object["language"]?.stringValue,
            placeholders: object["placeholders"]?.arrayValue?.compactMap(\.stringValue),
            palette: object["palette"]?.arrayValue?.compactMap(\.stringValue),
            appearance: object["appearance"]?.stringValue
        )
    }

    static func preview(from raw: JSONValue?) -> ItemPreview? {
        guard case .object(let object)? = raw,
              let type = object["type"]?.stringValue else { return nil }
        switch type {
        case "text":
            guard let text = object["value"]?.stringValue else { return nil }
            return .text(text)
        case "image":
            guard let base64 = object["value"]?.stringValue,
                  let width = object["width"]?.intValue,
                  let height = object["height"]?.intValue else { return nil }
            return .image(base64: base64, width: width, height: height)
        case "files":
            guard let files = object["value"]?.arrayValue?.compactMap(\.stringValue) else { return nil }
            return .files(paths: files)
        case "document":
            guard let url = object["value"]?.stringValue,
                  let kind = object["kind"]?.stringValue else { return nil }
            return .document(url: url, kind: kind)
        default:
            return nil
        }
    }

    static func trouble(from raw: JSONValue?) -> ItemTrouble? {
        guard case .object(let object)? = raw,
              let title = object["title"]?.stringValue else { return nil }
        let anchor = object["settingsAnchor"]?.stringValue ?? object["settings_anchor"]?.stringValue
        return ItemTrouble(
            title: title,
            detail: object["detail"]?.stringValue,
            settingsAnchor: anchor
        )
    }

    static func action(from value: JSONValue) -> PaletteAction? {
        guard case .object(let object) = value,
              let id = object["id"]?.stringValue else { return nil }
        let rawKind = object["kind"]?.stringValue ?? "custom"
        let kind = ActionKind(rawValue: rawKind) ?? .custom
        return PaletteAction(
            id: id,
            title: object["title"]?.stringValue ?? id,
            kind: kind,
            value: actionValue(from: object["value"]),
            concealed: object["concealed"]?.boolValue ?? false,
            clearAfterMs: object["clear_after_ms"]?.intValue,
            shortcut: object["shortcut"]?.stringValue
        )
    }

    static func actionValue(from raw: JSONValue?) -> ActionValue {
        guard let raw else { return .none }
        switch raw {
        case .string(let string):
            return .text(string)
        case .array(let array):
            return .list(array.compactMap(\.stringValue))
        case .object(let object):
            var result: [String: String] = [:]
            for (key, value) in object {
                switch value {
                case .string(let string): result[key] = string
                case .int(let int): result[key] = String(int)
                case .double(let double): result[key] = String(double)
                case .bool(let bool): result[key] = bool ? "true" : "false"
                default: break
                }
            }
            return .object(result)
        default:
            return .none
        }
    }

    static func actionValueJSON(_ value: ActionValue) -> JSONValue {
        switch value {
        case .none: return .null
        case .text(let string): return .string(string)
        case .object(let object):
            return .object(object.mapValues { JSONValue.string($0) })
        case .list(let list):
            return .array(list.map { JSONValue.string($0) })
        }
    }

    static func icon(from raw: JSONValue?) -> IconSpec? {
        guard case .object(let object)? = raw,
              let type = object["type"]?.stringValue,
              let value = object["value"]?.stringValue else { return nil }
        switch type {
        case "symbol": return .symbol(value)
        case "file": return .file(value)
        case "url": return .url(value)
        case "base64": return .base64(value)
        default: return nil
        }
    }

    /// Legacy `provider.toml` icon strings: `symbol:x`, `file:x`, URLs, or a
    /// bare SF Symbol name.
    static func defaultIcon(_ raw: String?) -> IconSpec? {
        guard let raw else { return nil }
        if raw.hasPrefix("symbol:") { return .symbol(String(raw.dropFirst(7))) }
        if raw.hasPrefix("file:") { return .file(String(raw.dropFirst(5))) }
        if raw.hasPrefix("http") { return .url(raw) }
        return .symbol(raw)
    }
}

public struct PluginInvokeResult: Equatable, Sendable {
    public var ok: Bool
    public var message: String?

    public init(ok: Bool, message: String? = nil) {
        self.ok = ok
        self.message = message
    }
}

/// A provider backed by a discovered `plugin.toml` plugin through `PluginHost`.
public final class PluginProvider: StreamingPaletteProvider, @unchecked Sendable {
    public let descriptor: ProviderDescriptor
    private let runtime: PluginRuntime
    private let host: PluginHost

    init(manifest: PluginManifest, runtime: PluginRuntime, host: PluginHost) {
        self.descriptor = PluginDescriptorFactory.descriptor(for: manifest)
        self.runtime = runtime
        self.host = host
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        try await searchStream(request) { _ in }
    }

    public func searchStream(
        _ request: SearchRequest,
        onPartial: @escaping @Sendable ([PaletteItem]) -> Void
    ) async throws -> [PaletteItem] {
        try await runtime.search(request, onPartial: onPartial)
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        if action.kind == .themeApply {
            if let id = action.value.text, !id.isEmpty {
                _ = await host.bridge.applyTheme(id)
            }
            return
        }
        let result = try await invoke(item: item, action: action)
        if !result.ok {
            throw ProviderError.failed(result.message ?? "Plugin action failed")
        }
        if let message = result.message, !message.isEmpty {
            await host.bridge.notify(message)
        }
    }

    public func invoke(item: PaletteItem, action: PaletteAction) async throws -> PluginInvokeResult {
        try await runtime.invoke(item: item, action: action)
    }

    /// Calls a capability operation on this plugin, e.g. `codehost.issues`.
    public func capabilityRequest(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try await runtime.capabilityRequest(method: method, params: params)
    }

    public func prewarm() async {}

    /// The live status of the plugin, for diagnostics and tests.
    public var status: PluginStatus {
        host.status(for: descriptor.id)
    }
}

enum PluginDescriptorFactory {
    static func descriptor(for manifest: PluginManifest) -> ProviderDescriptor {
        let triggers = manifest.triggers.map(\.trigger)
        let triggerDescriptors = manifest.triggers.map { trigger in
            ProviderTriggerDescriptor(
                id: trigger.trigger,
                trigger: trigger.trigger,
                title: trigger.shortName ?? trigger.label ?? manifest.name,
                icon: trigger.descriptorIcon
            )
        }
        let first = manifest.triggers.first
        let group: ProviderGroup? = manifest.triggers.count > 1
            ? ProviderGroup(id: manifest.id, name: manifest.name, order: manifest.groupOrder)
            : nil
        return ProviderDescriptor(
            id: manifest.id,
            name: manifest.name,
            trigger: triggers.first,
            isGlobal: false,
            priority: manifest.priority,
            icon: first?.descriptorIcon,
            keywords: manifest.triggers.compactMap(\.label),
            group: group,
            shortName: first?.shortName ?? first?.label,
            extraTriggers: Array(triggers.dropFirst()),
            capabilities: manifest.capabilities,
            triggerDescriptors: triggerDescriptors
        )
    }
}
