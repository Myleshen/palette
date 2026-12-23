import Foundation

/// Pure drag-out resolver for launcher rows. Only existing absolute local
/// paths become file drags: the primary action must be a path-opening action,
/// or the row payload itself must be a path.
public enum FileDragPayload {
    public static func path(for item: PaletteItem) -> String? {
        path(for: item, fileExists: { FileManager.default.fileExists(atPath: $0) })
    }

    public static func path(
        for item: PaletteItem,
        fileExists: (String) -> Bool
    ) -> String? {
        if let primary = primaryPath(for: item) {
            if let valid = existingPath(primary, fileExists: fileExists) { return valid }
        }
        if let payload = payloadPath(item.payload) {
            return existingPath(payload, fileExists: fileExists)
        }
        return nil
    }

    private static func primaryPath(for item: PaletteItem) -> String? {
        guard let action = item.primaryAction else { return nil }
        switch action.kind {
        case .openPath, .reveal:
            return action.value.text
        case .openPathWith:
            return action.value.object?["path"]
        default:
            return nil
        }
    }

    private static func payloadPath(_ payload: JSONValue?) -> String? {
        guard let payload else { return nil }
        if let string = payload.stringValue { return string }
        if let object = payload.objectValue, let path = object["path"]?.stringValue {
            return path
        }
        return nil
    }

    private static func existingPath(_ raw: String, fileExists: (String) -> Bool) -> String? {
        guard !raw.isEmpty, raw.hasPrefix("/"), !raw.contains("\0") else { return nil }
        if fileExists(raw) { return raw }
        let standardized = (raw as NSString).standardizingPath
        if standardized != raw, standardized != "/", fileExists(standardized) {
            return standardized
        }
        return nil
    }
}
