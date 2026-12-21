import Foundation
import PaletteCore
import PalettePluginSDK

/// Theme catalogue and rows for the bundled theme plugin. Actual theme
/// application is a kernel action (`theme.apply`); the plugin only reads.
public struct ThemeCore: Sendable {
    public static let paletteRoles: [String] = [
        "bg", "surface", "elevated", "fg", "fg_muted", "accent", "accent_fg",
        "selection_bg", "selection_fg", "match_fg", "border", "separator",
        "danger", "warning", "success", "info", "badge_bg", "badge_fg",
    ]

    /// Custom action ids intercepted by the host before plugin invoke; the
    /// ActionRouting scanner uses these to keep emitted ids routed.
    public static let handledCustomActions: Set<String> = []
    public static let hostHandledCustomActions: Set<String> = ["cards", "apply-palette"]

    private struct Entry: Sendable {
        var info: ThemeInfo
        var palette: [String]
    }

    private final class BuildCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.lock()
            value += 1
            lock.unlock()
        }

        var current: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    public let themesDirectory: URL
    public let bundledThemesDirectory: URL?
    private let cache: ShortCache<[Entry]>
    private let counter = BuildCounter()

    public init(
        themesDirectory: URL,
        bundledThemesDirectory: URL?,
        cacheTTL: TimeInterval = 30
    ) {
        self.themesDirectory = themesDirectory
        self.bundledThemesDirectory = bundledThemesDirectory
        self.cache = ShortCache<[Entry]>(ttl: cacheTTL)
    }

    /// Number of full catalogue builds; tests use it to verify mtime/TTL caching.
    public var catalogBuildCount: Int { counter.current }

    // MARK: - Search

    public func search(
        query: String,
        currentThemeID: String?,
        themingEnabled: Bool
    ) async -> [PluginRow] {
        let entries = await catalog()
        let current = currentThemeID ?? ""
        var rows: [PluginRow] = entries.compactMap { entry in
            let info = entry.info
            let isCurrent = info.name == current || info.displayName == current
            let port: String
            switch info.section {
            case .ghostty: port = "Ghostty port"
            case .omarchy: port = "Omarchy port"
            case .builtIn, .custom: port = ""
            }
            let score: Double
            if query.isEmpty {
                score = isCurrent ? 100 : 0
            } else if let value = Ranking.score(
                query: query,
                candidate: "\(info.displayName) \(info.name) \(info.appearance) \(port)"
            ) {
                score = value + (isCurrent ? 50 : 0)
            } else {
                return nil
            }
            var actions = [
                // The pick is written into `[theme]`, so it survives relaunch.
                PluginAction(id: "select", title: "Use Theme", kind: "theme.apply", value: .string(info.name)),
            ]
            if themingEnabled {
                actions.append(PluginAction(
                    id: "apply-palette",
                    title: "Apply Palette",
                    kind: "custom",
                    value: .string(info.name)
                ))
            }
            return PluginRow(
                id: info.name,
                title: info.displayName,
                subtitle: "\(info.isBuiltin ? "Built-in" : "User theme")\(port.isEmpty ? "" : " · \(port)") · \(info.appearance)\(isCurrent ? " · current" : "")",
                icon: .symbol(info.appearance == "light" ? "sun.max" : "moon"),
                badge: isCurrent ? "ACTIVE" : nil,
                score: score,
                palette: entry.palette,
                appearance: info.appearance,
                actions: actions
            )
        }

        if query.isEmpty {
            rows.append(cardsRow(score: 10))
        } else if let score = Ranking.score(query: query, candidate: "theme cards gallery") {
            rows.append(cardsRow(score: score + 5))
        }

        if !query.isEmpty,
           let score = Ranking.score(query: query, candidate: "themes folder custom create edit") {
            rows.append(PluginRow(
                id: "open-folder",
                title: "Open Themes Folder",
                subtitle: themesDirectory.path,
                icon: .symbol("folder"),
                score: score - 20,
                actions: [
                    PluginAction(
                        id: "open-folder",
                        title: "Open Themes Folder",
                        kind: "open_path",
                        value: .string(themesDirectory.path)
                    ),
                ]
            ))
        }
        return rows
    }

    private func cardsRow(score: Double) -> PluginRow {
        PluginRow(
            id: "theme-cards",
            title: "Theme Cards",
            subtitle: "Large card gallery · wallpaper palette first",
            icon: .symbol("rectangle.on.rectangle"),
            score: score,
            actions: [
                PluginAction(id: "cards", title: "Open Theme Cards", kind: "custom", value: .string("cards")),
            ]
        )
    }

    // MARK: - Capability operations

    public func listPayload() async -> JSONValue {
        let entries = await catalog()
        let themes = entries.map { entry -> JSONValue in
            let info = entry.info
            return .object([
                "id": .string(info.name),
                "name": .string(info.name),
                "title": .string(info.displayName),
                "displayName": .string(info.displayName),
                "appearance": .string(info.appearance),
                "palette": .array(entry.palette.map { .string($0) }),
                "isBuiltin": .bool(info.isBuiltin),
            ])
        }
        return .object(["themes": .array(themes)])
    }

    public func currentPayload(currentThemeID: String?) async -> JSONValue {
        guard let id = currentThemeID, !id.isEmpty else { return .object([:]) }
        let entries = await catalog()
        guard let entry = entries.first(where: { $0.info.name == id || $0.info.displayName == id }) else {
            return .object(["id": .string(id)])
        }
        let info = entry.info
        return .object([
            "id": .string(info.name),
            "name": .string(info.name),
            "title": .string(info.displayName),
            "displayName": .string(info.displayName),
            "appearance": .string(info.appearance),
            "palette": .array(entry.palette.map { .string($0) }),
            "isBuiltin": .bool(info.isBuiltin),
        ])
    }

    // MARK: - Invoke

    public func invoke(actionID: String, actionValue: JSONValue?) -> PluginInvokeResult {
        switch actionID {
        case "cards":
            return PluginInvokeResult(ok: false, message: "Theme Cards needs the Palette app")
        case "apply-palette":
            return PluginInvokeResult(ok: false, message: "Apply Palette needs the Palette theming engine")
        default:
            return PluginInvokeResult()
        }
    }

    // MARK: - Catalog cache

    /// Parsing hundreds of theme files per keystroke is the cost being avoided;
    /// the key is both directories' mtimes, and the TTL bounds content edits
    /// (which do not move a directory's mtime).
    private func catalog() async -> [Entry] {
        let key = [
            Self.modified(themesDirectory),
            bundledThemesDirectory.map(Self.modified) ?? "-",
        ].joined(separator: "|")
        if let cached = await cache.get(key) { return cached }
        let infos = ThemeLoader.catalog(
            themesDirectory: themesDirectory,
            bundledThemesDirectory: bundledThemesDirectory
        )
        let entries = infos.map { info -> Entry in
            let loaded = ThemeLoader.load(
                name: info.name,
                themesDirectory: themesDirectory,
                bundledThemesDirectory: bundledThemesDirectory,
                fallback: .defaultDark
            )
            return Entry(info: info, palette: Self.paletteValues(loaded.theme.palette))
        }
        await cache.set(entries, key: key)
        counter.increment()
        return entries
    }

    private static func paletteValues(_ palette: ThemePalette) -> [String] {
        [
            palette.bg, palette.surface, palette.elevated, palette.fg, palette.fgMuted,
            palette.accent, palette.accentFg, palette.selectionBg, palette.selectionFg,
            palette.matchFg, palette.border, palette.separator, palette.danger,
            palette.warning, palette.success, palette.info, palette.badgeBg, palette.badgeFg,
        ]
    }

    private static func modified(_ directory: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path),
              let date = attributes[.modificationDate] as? Date else { return "-" }
        return "\(directory.path)|\(Int(date.timeIntervalSince1970))"
    }
}
