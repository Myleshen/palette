import Foundation
import PaletteCore

/// Encodes `PaletteItem` rows to the socket JSON shape (ARCHITECTURE-PLUGINS.md
/// §3.5) and decodes client-supplied row objects back for `action` resolution.
///
/// The wire `id` is `item.stableID` (`providerID:itemID`) so a row returned by
/// `search` can be passed straight back to `action`; `providerID` is also
/// included explicitly so decoding does not have to guess.
public enum PaletteSocketRowCodec {
    public static let fallbackProviderID = "external"

    // MARK: Rows

    public static func rows(_ items: [PaletteItem]) -> [JSONValue] {
        items.map(encode)
    }

    public static func encode(_ item: PaletteItem) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(item.stableID),
            "title": .string(item.title),
            "score": .double(item.score),
            "providerID": .string(item.providerID),
        ]
        if let subtitle = item.subtitle { object["subtitle"] = .string(subtitle) }
        if let icon = item.icon { object["icon"] = encodeIcon(icon) }
        if let badge = item.badge { object["badge"] = .string(badge) }
        if let group = item.group { object["group"] = .string(group) }
        if let accent = item.accent { object["accent"] = .string(accent) }
        if let providerName = item.providerName { object["providerName"] = .string(providerName) }
        if let copyable = item.copyable { object["copyable"] = .array(copyable.map { .string($0) }) }
        if let selectable = item.selectable { object["selectable"] = .bool(selectable) }
        if let preview = item.preview { object["preview"] = encodePreview(preview) }
        if let trouble = item.trouble { object["trouble"] = encodeTrouble(trouble) }
        if let payload = item.payload { object["payload"] = payload }
        if let repo = item.repo { object["repo"] = repo }
        if let ref = item.ref { object["ref"] = ref }
        if let state = item.state { object["state"] = .string(state) }
        if let path = item.path { object["path"] = .string(path) }
        if let isDirectory = item.isDirectory { object["isDirectory"] = .bool(isDirectory) }
        if let size = item.size { object["size"] = .int(size) }
        if let modified = item.modified { object["modified"] = .double(modified) }
        if let kind = item.kind { object["kind"] = .string(kind) }
        if let durationMs = item.durationMs { object["durationMs"] = .int(durationMs) }
        if let body = item.body { object["body"] = .string(body) }
        if let language = item.language { object["language"] = .string(language) }
        if let placeholders = item.placeholders {
            object["placeholders"] = .array(placeholders.map { .string($0) })
        }
        if let palette = item.palette { object["palette"] = .array(palette.map { .string($0) }) }
        if let appearance = item.appearance { object["appearance"] = .string(appearance) }
        object["actions"] = .array(item.actions.map(encodeAction))
        return .object(object)
    }

    // MARK: Actions

    public static func encodeAction(_ action: PaletteAction) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(action.id),
            "title": .string(action.title),
            "kind": .string(action.kind.rawValue),
        ]
        switch action.value {
        case .none:
            break
        case .text, .object, .list:
            object["value"] = encodeActionValue(action.value)
        }
        if action.concealed { object["concealed"] = .bool(true) }
        if let clearAfterMs = action.clearAfterMs { object["clear_after_ms"] = .int(clearAfterMs) }
        if let shortcut = action.shortcut { object["shortcut"] = .string(shortcut) }
        return .object(object)
    }

    public static func encodeActionValue(_ value: ActionValue) -> JSONValue {
        switch value {
        case .none: return .null
        case .text(let string): return .string(string)
        case .object(let object):
            return .object(object.mapValues { .string($0) })
        case .list(let list):
            return .array(list.map { .string($0) })
        }
    }

    public static func decodeAction(from value: JSONValue) -> PaletteAction? {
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
            value: decodeActionValue(from: object["value"]),
            concealed: object["concealed"]?.boolValue ?? false,
            clearAfterMs: clearAfterMs,
            shortcut: object["shortcut"]?.stringValue
        )
    }

    public static func decodeActionValue(from raw: JSONValue?) -> ActionValue {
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

    // MARK: Decode rows

    public static func decodeItem(
        from value: JSONValue,
        knownProviderIDs: [String] = []
    ) -> PaletteItem? {
        guard case .object(let object) = value,
              let rawID = object["id"]?.stringValue,
              !rawID.isEmpty else { return nil }

        let explicitProvider = (object["providerID"]?.stringValue
            ?? object["provider_id"]?.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = resolveID(rawID, explicitProvider: explicitProvider, knownProviderIDs: knownProviderIDs)
        let providerID = resolved.providerID
        let itemID = resolved.itemID
        let title = object["title"]?.stringValue ?? rawID
        let actions = (object["actions"]?.arrayValue ?? []).compactMap(decodeAction(from:))
        let copyable = object["copyable"]?.arrayValue?.compactMap(\.stringValue)
        let isDirectory = object["isDirectory"]?.boolValue ?? object["is_directory"]?.boolValue
        return PaletteItem(
            id: itemID,
            title: title,
            subtitle: object["subtitle"]?.stringValue,
            icon: decodeIcon(from: object["icon"]),
            badge: object["badge"]?.stringValue,
            group: object["group"]?.stringValue,
            accent: object["accent"]?.stringValue,
            score: object["score"]?.doubleValue ?? 0,
            actions: actions,
            preview: decodePreview(from: object["preview"]),
            trouble: decodeTrouble(from: object["trouble"]),
            selectable: object["selectable"]?.boolValue,
            copyable: copyable?.isEmpty == true ? nil : copyable,
            payload: object["payload"],
            providerID: providerID,
            providerName: object["providerName"]?.stringValue,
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

    private static func resolveID(
        _ rawID: String,
        explicitProvider: String?,
        knownProviderIDs: [String]
    ) -> (providerID: String, itemID: String) {
        if let explicit = explicitProvider, !explicit.isEmpty {
            let prefix = explicit + ":"
            if rawID.count > prefix.count, rawID.lowercased().hasPrefix(prefix.lowercased()) {
                return (explicit, String(rawID.dropFirst(prefix.count)))
            }
            return (explicit, rawID)
        }
        let unique = Array(Set(knownProviderIDs.filter { !$0.isEmpty }))
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0 < $1
            }
        let loweredID = rawID.lowercased()
        for providerID in unique {
            let prefix = providerID.lowercased() + ":"
            if loweredID.hasPrefix(prefix), rawID.count > prefix.count {
                return (providerID, String(rawID.dropFirst(prefix.count)))
            }
        }
        if let colon = rawID.firstIndex(of: ":"),
           colon != rawID.startIndex,
           rawID.index(after: colon) != rawID.endIndex {
            let provider = String(rawID[..<colon])
            let rest = String(rawID[rawID.index(after: colon)...])
            return (provider, rest)
        }
        return (fallbackProviderID, rawID)
    }

    // MARK: Field codecs

    private static func encodeIcon(_ icon: IconSpec) -> JSONValue {
        let pair: (String, String)
        switch icon {
        case .symbol(let value): pair = ("symbol", value)
        case .file(let value): pair = ("file", value)
        case .url(let value): pair = ("url", value)
        case .base64(let value): pair = ("base64", value)
        }
        return .object(["type": .string(pair.0), "value": .string(pair.1)])
    }

    private static func decodeIcon(from raw: JSONValue?) -> IconSpec? {
        guard let raw else { return nil }
        if case .string(let value) = raw, !value.isEmpty {
            return .symbol(value)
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

    private static func encodePreview(_ preview: ItemPreview) -> JSONValue {
        switch preview {
        case .text(let text):
            return .object(["type": .string("text"), "value": .string(text)])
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

    private static func decodePreview(from raw: JSONValue?) -> ItemPreview? {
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

    private static func encodeTrouble(_ trouble: ItemTrouble) -> JSONValue {
        var object: [String: JSONValue] = ["title": .string(trouble.title)]
        if let detail = trouble.detail { object["detail"] = .string(detail) }
        if let anchor = trouble.settingsAnchor { object["settingsAnchor"] = .string(anchor) }
        return .object(object)
    }

    private static func decodeTrouble(from raw: JSONValue?) -> ItemTrouble? {
        guard case .object(let object)? = raw,
              let title = object["title"]?.stringValue else { return nil }
        let anchor = object["settingsAnchor"]?.stringValue ?? object["settings_anchor"]?.stringValue
        return ItemTrouble(
            title: title,
            detail: object["detail"]?.stringValue,
            settingsAnchor: anchor
        )
    }
}
