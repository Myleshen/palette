import Foundation

/// Shared decoding for plugin / legacy command rows (§3.5) and socket rows.
/// Both wire spellings of optional action fields (`clear_after_ms` and
/// `clearAfterMs`) and bare-string icons are accepted here so callers cannot
/// drift from one another.
public enum PluginRowCodec {
    public typealias ActionFilter = (PaletteAction) -> Bool

    public static func items(
        from raw: JSONValue?,
        providerID: String,
        providerName: String,
        defaultIcon: IconSpec? = nil,
        allowsAction: ActionFilter? = nil
    ) -> [PaletteItem] {
        guard case .array(let values)? = raw else { return [] }
        return values.compactMap {
            item(
                from: $0,
                providerID: providerID,
                providerName: providerName,
                defaultIcon: defaultIcon,
                allowsAction: allowsAction
            )
        }
    }

    /// Decodes a plugin row whose provider id/name come from the host side.
    public static func item(
        from value: JSONValue,
        providerID: String,
        providerName: String,
        defaultIcon: IconSpec? = nil,
        allowsAction: ActionFilter? = nil
    ) -> PaletteItem? {
        guard case .object(let object) = value,
              let id = object["id"]?.stringValue,
              !id.isEmpty else { return nil }
        return decode(
            object: object,
            id: id,
            providerID: providerID,
            providerName: providerName,
            defaultIcon: defaultIcon,
            allowsAction: allowsAction
        )
    }

    /// Decodes a row object whose stable id has already been resolved by the
    /// caller (the socket codec's provider-prefix resolution).
    public static func decodedItem(
        from value: JSONValue,
        itemID: String,
        providerID: String,
        defaultIcon: IconSpec? = nil,
        allowsAction: ActionFilter? = nil
    ) -> PaletteItem? {
        guard case .object(let object) = value, !itemID.isEmpty else { return nil }
        return decode(
            object: object,
            id: itemID,
            providerID: providerID,
            providerName: object["providerName"]?.stringValue,
            defaultIcon: defaultIcon,
            allowsAction: allowsAction
        )
    }

    private static func decode(
        object: [String: JSONValue],
        id: String,
        providerID: String,
        providerName: String?,
        defaultIcon: IconSpec?,
        allowsAction: ActionFilter?
    ) -> PaletteItem {
        let title = object["title"]?.stringValue ?? id
        let rawActions = object["actions"]?.arrayValue ?? []
        let actions = rawActions.compactMap { raw -> PaletteAction? in
            guard let action = action(from: raw) else { return nil }
            if let allowsAction, !allowsAction(action) { return nil }
            return action
        }
        let copyable = object["copyable"]?.arrayValue?.compactMap(\.stringValue)
        let isDirectory = object["isDirectory"]?.boolValue ?? object["is_directory"]?.boolValue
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
            trouble: trouble(from: object["trouble"]),
            selectable: object["selectable"]?.boolValue,
            copyable: copyable?.isEmpty == true ? nil : copyable,
            payload: object["payload"],
            providerID: providerID,
            providerName: providerName,
            repo: object["repo"],
            ref: object["ref"],
            state: object["state"]?.stringValue,
            path: object["path"]?.stringValue,
            isDirectory: isDirectory,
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

    public static func preview(from raw: JSONValue?) -> ItemPreview? {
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

    public static func trouble(from raw: JSONValue?) -> ItemTrouble? {
        guard case .object(let object)? = raw,
              let title = object["title"]?.stringValue else { return nil }
        let anchor = object["settingsAnchor"]?.stringValue ?? object["settings_anchor"]?.stringValue
        return ItemTrouble(
            title: title,
            detail: object["detail"]?.stringValue,
            settingsAnchor: anchor
        )
    }

    public static func action(from value: JSONValue) -> PaletteAction? {
        guard case .object(let object) = value,
              let id = object["id"]?.stringValue,
              !id.isEmpty else { return nil }
        let rawKind = object["kind"]?.stringValue ?? ActionKind.custom.rawValue
        let kind = ActionKind(rawValue: rawKind) ?? .custom
        let clearAfterMs = object["clear_after_ms"]?.intValue ?? object["clearAfterMs"]?.intValue
        return PaletteAction(
            id: id,
            title: object["title"]?.stringValue ?? id,
            kind: kind,
            value: actionValue(from: object["value"]),
            concealed: object["concealed"]?.boolValue ?? false,
            clearAfterMs: clearAfterMs,
            shortcut: object["shortcut"]?.stringValue
        )
    }

    public static func actionValue(from raw: JSONValue?) -> ActionValue {
        guard let raw else { return .none }
        switch raw {
        case .string(let string):
            return .text(string)
        case .array(let array):
            return .list(array.compactMap(\.stringValue))
        case .object(let object):
            var result: [String: String] = [:]
            for key in object.keys.sorted() {
                guard let value = object[key] else { continue }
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

    public static func actionValueJSON(_ value: ActionValue) -> JSONValue {
        switch value {
        case .none: return .null
        case .text(let string): return .string(string)
        case .object(let object):
            return .object(object.mapValues { JSONValue.string($0) })
        case .list(let list):
            return .array(list.map { JSONValue.string($0) })
        }
    }

    public static func icon(from raw: JSONValue?) -> IconSpec? {
        guard let raw else { return nil }
        if case .string(let value) = raw {
            return value.isEmpty ? nil : .symbol(value)
        }
        guard case .object(let object) = raw,
              let value = object["value"]?.stringValue else { return nil }
        switch object["type"]?.stringValue ?? "symbol" {
        case "symbol": return .symbol(value)
        case "file": return .file(value)
        case "url": return .url(value)
        case "base64": return .base64(value)
        default: return nil
        }
    }

    /// Legacy `provider.toml` icon strings: `symbol:x`, `file:x`, URLs, or a
    /// bare SF Symbol name.
    public static func defaultIcon(_ raw: String?) -> IconSpec? {
        guard let raw else { return nil }
        if raw.hasPrefix("symbol:") { return .symbol(String(raw.dropFirst(7))) }
        if raw.hasPrefix("file:") { return .file(String(raw.dropFirst(5))) }
        if raw.hasPrefix("http") { return .url(raw) }
        return .symbol(raw)
    }
}
