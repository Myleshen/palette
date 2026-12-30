import AppKit
import Foundation
import TOMLKit

// MARK: - Config

public enum ThemingSource: String, Sendable, Equatable, CaseIterable {
    case theme
    case wallpaper
}

/// Wallpaper colours own the palette until the user switches the source
/// explicitly (Settings → Theming or the deck's source control). Every theme
/// apply asks here first, and a refusal means the caller writes nothing.
public enum ThemingSourceGuard {
    public static let refusalMessage =
        "Wallpaper colours are enabled — switch Palette source to Theme "
        + "(Settings → Theming, or the Wallpaper deck toggle) to pick a theme."

    /// Non-nil while a theme apply must be refused.
    public static func refusal(source: ThemingSource) -> String? {
        source == .wallpaper ? refusalMessage : nil
    }

    /// The deck's card guard: only a theme card is blocked by wallpaper colours.
    public static func blockedReason(source: ThemingSource, target: ThemeCardTarget) -> String? {
        guard source == .wallpaper, case .theme = target else { return nil }
        return refusalMessage
    }
}

/// Which controls the palette-source toggle leaves live. One place so the
/// greyed rows in Settings and the tests agree; a source that is off must be
/// disabled, not merely hidden, or a stale click could still apply it.
public struct ThemingSourceControls: Sendable, Equatable {
    public var themeEnabled: Bool
    public var wallpaperEnabled: Bool
    public var themeDisabledReason: String?
    public var wallpaperDisabledReason: String?

    public init(source: ThemingSource) {
        themeEnabled = source == .theme
        wallpaperEnabled = source == .wallpaper
        themeDisabledReason = themeEnabled
            ? nil
            : "Wallpaper drives the palette — switch source to pick a theme."
        wallpaperDisabledReason = wallpaperEnabled
            ? nil
            : "Theme drives the palette — switch source to follow the wallpaper."
    }
}

public enum ThemingTransparency: String, Sendable, Equatable, CaseIterable {
    case auto
    case on
    case off
}

/// `[theming]` drives the cross-app palette files under
/// `~/.config/palette/theme/`. `follow_wallpaper` only means anything when the
/// source is the wallpaper.
public struct ThemingConfig: Sendable, Equatable {
    public var enabled: Bool
    public var source: ThemingSource
    /// Empty means the theme Palette is currently showing.
    public var theme: String
    public var followWallpaper: Bool
    public var targets: [String]
    /// auto | dark | light. `auto` follows the palette's own appearance;
    /// dark and light force both the palette variant and macOS appearance.
    public var darkMode: String
    /// Pictures the theme cards' leading wallpaper group is built from.
    public var wallpaperDirectory: String
    /// Rotate the wallpaper folder's images on a timer. Forces source = wallpaper.
    public var autoWallpaper: Bool
    /// Minutes between auto wallpaper rotations, clamped to 10...1440.
    public var autoWallpaperInterval: Int
    public var autoWallpaperOrder: AutoWallpaperOrder
    /// Wallpaper extraction algorithm. Only pywal's pipeline ships: 16 sampled
    /// colours, adjusted and ordered the way pywal writes `colors.json`.
    public var extraction: String
    /// pywal `--saturate`: -1...1, 0 leaves colours alone.
    public var saturation: Double
    /// pywal `--contrast`: 1...21, 0 disables. 1.5–4.5 is the useful range.
    public var contrast: Double
    /// Keep terminal/Neovide translucency: `auto` detects it, `on` and `off`
    /// force it.
    public var transparent: ThemingTransparency

    public init(
        enabled: Bool = false,
        source: ThemingSource = .theme,
        theme: String = "",
        followWallpaper: Bool = false,
        targets: [String] = ThemingTarget.phaseOne.map(\.rawValue),
        darkMode: String = "auto",
        wallpaperDirectory: String = WallpaperLibrary.defaultDirectory,
        extraction: String = ThemingConfig.pywal,
        saturation: Double = 0,
        contrast: Double = 0,
        transparent: ThemingTransparency = .auto,
        autoWallpaper: Bool = false,
        autoWallpaperInterval: Int = 60,
        autoWallpaperOrder: AutoWallpaperOrder = .sequential
    ) {
        self.enabled = enabled
        self.source = source
        self.theme = theme
        self.followWallpaper = followWallpaper
        self.targets = targets
        self.darkMode = darkMode
        self.wallpaperDirectory = wallpaperDirectory
        self.autoWallpaper = autoWallpaper
        self.autoWallpaperInterval = autoWallpaperInterval
        self.autoWallpaperOrder = autoWallpaperOrder
        self.extraction = extraction
        self.saturation = saturation
        self.contrast = contrast
        self.transparent = transparent
    }

    public static let pywal = "pywal"

    public static let defaults = ThemingConfig()

    public func normalized() -> ThemingConfig {
        var value = self
        let known = Set(ThemingTarget.allCases.map(\.rawValue))
        var seen = Set<String>()
        value.targets = targets.filter { known.contains($0) && seen.insert($0).inserted }
        if !["auto", "dark", "light"].contains(value.darkMode) {
            value.darkMode = "auto"
        }
        if value.autoWallpaper {
            value.source = .wallpaper
        }
        value.autoWallpaperInterval = AutoWallpaperPlanner.clampedInterval(value.autoWallpaperInterval)
        // An empty wallpaper folder is a valid answer: the theme cards show the
        // desktop card only. Returning a missing default here silently hid the
        // user's choice.
        value.wallpaperDirectory = value.wallpaperDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.extraction.lowercased() != ThemingConfig.pywal {
            value.extraction = ThemingConfig.pywal
        }
        value.saturation = min(1, max(-1, value.saturation))
        if value.contrast != 0 && !(1...21).contains(value.contrast) {
            value.contrast = 0
        }
        return value
    }
    public static func parse(_ table: TOMLTable) -> ThemingConfig {
        var config = ThemingConfig()
        config.enabled = table.bool("enabled") ?? config.enabled
        if let raw = table.str("source")?.lowercased(), let source = ThemingSource(rawValue: raw) {
            config.source = source
        }
        config.theme = table.str("theme") ?? config.theme
        config.followWallpaper = table.bool("follow_wallpaper") ?? config.followWallpaper
        if let targets = table.strArray("targets") {
            config.targets = targets
        }
        config.darkMode = (table.str("dark_mode") ?? config.darkMode).lowercased()
        config.wallpaperDirectory = table.str("wallpaper_directory") ?? config.wallpaperDirectory
        config.autoWallpaper = table.bool("auto_wallpaper") ?? config.autoWallpaper
        config.autoWallpaperInterval = table.int("auto_wallpaper_interval") ?? config.autoWallpaperInterval
        if let raw = table.str("auto_wallpaper_order")?.lowercased(),
           let order = AutoWallpaperOrder(rawValue: raw) {
            config.autoWallpaperOrder = order
        }
        config.extraction = table.str("extraction") ?? config.extraction
        config.saturation = table.number("saturation") ?? config.saturation
        config.contrast = table.number("contrast") ?? config.contrast
        if let raw = table.str("transparent")?.lowercased(),
           let transparent = ThemingTransparency(rawValue: raw) {
            config.transparent = transparent
        }
        return config.normalized()
    }

    /// Written back by `ConfigWriter.render`, comments included so hand-editing
    /// the file is self-explanatory.
    public func render() -> String {
        let value = normalized()
        var out: [String] = []
        out.append("[theming]")
        out.append("# One palette for the terminal and editor files listed in targets.")
        out.append("# source = \"theme\" follows the theme picker; \"wallpaper\" samples the desktop.")
        out.append("enabled = \(value.enabled)")
        out.append("source = \"\(value.source.rawValue)\"")
        out.append("theme = \(ThemingConfig.quote(value.theme))")
        out.append("# Only with source = \"wallpaper\": re-apply when the desktop image changes.")
        // A leftover true on a theme source would make the next load look like
        // wallpaper following is on; the setting only means anything for
        // source = "wallpaper".
        out.append("follow_wallpaper = \(value.source == .wallpaper ? value.followWallpaper : false)")
        out.append("# auto follows the wallpaper or theme; dark | light force palette and macOS appearance")
        out.append("dark_mode = \"\(value.darkMode)\"")
        out.append("# Pictures the theme cards' Wallpapers group is built from.")
        out.append("wallpaper_directory = \(ThemingConfig.quote(value.wallpaperDirectory))")
        out.append("# Rotate the folder's images on a timer; enables source = \"wallpaper\".")
        out.append("auto_wallpaper = \(value.autoWallpaper)")
        out.append("# Minutes between rotations, 10...1440.")
        out.append("auto_wallpaper_interval = \(value.autoWallpaperInterval)")
        out.append("# sequential | shuffled | shuffle_each_cycle")
        out.append("auto_wallpaper_order = \"\(value.autoWallpaperOrder.rawValue)\"")
        out.append("# Wallpaper colours use pywal's 16-colour pipeline.")
        out.append("extraction = \"\(value.extraction)\"")
        out.append("# pywal --saturate: -1.0...1.0 adds saturation, 0 leaves colours alone.")
        out.append("saturation = \(value.saturation)")
        out.append("# pywal --contrast: 0 disables; 1.5...4.5 guarantees readable ANSI colours.")
        out.append("contrast = \(value.contrast)")
        out.append("# auto keeps terminal/Neovide transparency per host; on | off force stripping.")
        out.append("transparent = \"\(value.transparent.rawValue)\"")
        out.append("targets = [\(value.targets.map(ThemingConfig.quote).joined(separator: ", "))]")
        return out.joined(separator: "\n")
    }

    static func quote(_ value: String) -> String {
        TOMLQuoting.quote(value)
    }

    /// Values a hand-edited file got wrong. `parse` has to keep going with
    /// safe defaults, but silently dropping a typo made the config look like it
    /// applied. Reported once at load.
    public static func diagnostics(for table: TOMLTable) -> [Diagnostic] {
        var diagnostics: [Diagnostic] = []
        if let targets = table.strArray("targets") {
            let known = Set(ThemingTarget.allCases.map(\.rawValue))
            for id in targets where !known.contains(id) {
                diagnostics.append(Diagnostic(
                    .warning,
                    "Unknown theming target '\(id)'; ignored.",
                    source: "config"
                ))
            }
        }
        if let raw = table.str("dark_mode"),
           !["auto", "dark", "light"].contains(raw.lowercased()) {
            diagnostics.append(Diagnostic(
                .warning,
                "Unknown theming dark_mode '\(raw)'; using auto.",
                source: "config"
            ))
        }
        if let raw = table.str("extraction"), raw.lowercased() != ThemingConfig.pywal {
            diagnostics.append(Diagnostic(
                .warning,
                "Unknown theming extraction '\(raw)'; using pywal.",
                source: "config"
            ))
        }
        if let value = table.int("auto_wallpaper_interval"),
           !AutoWallpaperPlanner.intervalRange.contains(value) {
            diagnostics.append(Diagnostic(
                .warning,
                "theming auto_wallpaper_interval \(value) is outside 10...1440; clamped.",
                source: "config"
            ))
        } else if table.int("auto_wallpaper_interval") == nil,
                  let raw = table.str("auto_wallpaper_interval") {
            diagnostics.append(Diagnostic(
                .warning,
                "theming auto_wallpaper_interval '\(raw)' is not a number of minutes; using 60.",
                source: "config"
            ))
        }
        if let raw = table.str("auto_wallpaper_order"),
           AutoWallpaperOrder(rawValue: raw.lowercased()) == nil {
            diagnostics.append(Diagnostic(
                .warning,
                "Unknown theming auto_wallpaper_order '\(raw)'; using sequential.",
                source: "config"
            ))
        }
        if let raw = table.str("transparent"),
           ThemingTransparency(rawValue: raw.lowercased()) == nil {
            diagnostics.append(Diagnostic(
                .warning,
                "Unknown theming transparent '\(raw)'; using auto.",
                source: "config"
            ))
        }
        if let value = table.number("saturation"),
           !(value == 0 || (-1...1).contains(value)) {
            diagnostics.append(Diagnostic(
                .warning,
                "theming saturation \(value) is outside -1...1; using 0.",
                source: "config"
            ))
        }
        if let value = table.number("contrast"),
           value != 0, !(1...21).contains(value) {
            diagnostics.append(Diagnostic(
                .warning,
                "theming contrast \(value) is outside 1...21; using 0.",
                source: "config"
            ))
        }
        return diagnostics
    }
}

public extension ThemingConfig {
    /// Older builds saved the theme picker's display name, which
    /// `ThemeLoader.load` cannot find. Rewrite it to the catalogue id, falling
    /// back to the caller's current theme so Apply cannot silently write
    /// Default Dark.
    func resolvingThemeID(fallback: String, themesDirectory: URL) -> ThemingConfig {
        var value = self
        guard !value.theme.isEmpty else { return value }
        value.theme = ThemeLoader.themeID(for: value.theme, themesDirectory: themesDirectory)
            ?? ThemeLoader.themeID(for: fallback, themesDirectory: themesDirectory)
            ?? (fallback.isEmpty ? value.theme : fallback)
        return value
    }
}

// MARK: - Targets

public enum ThemingTarget: String, CaseIterable, Sendable, Equatable, Identifiable {
    case kitty
    case ghostty
    case zellij
    case nvim
    case fish
    case zsh
    case starship
    case bat
    case delta
    case btop
    case yazi
    case vscode
    case zed
    case intellij
    case librewolf

    public var id: String { rawValue }

    public static let phaseOne: [ThemingTarget] = [.kitty, .ghostty, .zellij, .nvim, .fish, .zsh, .starship]

    /// Manual targets: Palette writes and links a theme file, but the app's own
    /// config is never edited. The user points the app at the file once.
    public var isManual: Bool { self == .btop || self == .yazi }
    public var isIntegration: Bool { installKind == .integration }

    public var title: String {
        switch self {
        case .kitty: return "kitty"
        case .ghostty: return "Ghostty"
        case .zellij: return "zellij"
        case .nvim: return "Neovim"
        case .fish: return "fish"
        case .zsh: return "zsh"
        case .starship: return "Starship"
        case .bat: return "bat"
        case .delta: return "delta"
        case .btop: return "btop"
        case .yazi: return "yazi"
        case .vscode: return "VS Code"
        case .zed: return "Zed"
        case .intellij: return "IntelliJ"
        case .librewolf: return "LibreWolf"
        }
    }

    public var fileName: String {
        switch self {
        case .kitty: return "kitty.conf"
        case .ghostty: return "ghostty.conf"
        case .zellij: return "zellij.kdl"
        case .nvim: return "nvim.lua"
        case .fish: return "fish.fish"
        case .zsh: return "zsh.zsh"
        case .starship: return StarshipTheme.fileName
        case .bat: return "bat.tmTheme"
        case .delta: return "gitconfig-delta"
        case .btop: return "btop.theme"
        case .yazi: return "yazi.toml"
        case .vscode: return "vscode.json"
        case .zed: return "zed.json"
        case .intellij: return "intellij.json"
        case .librewolf: return "librewolf.json"
        }
    }

    /// Files the renderer owns for this target. IntelliJ needs both a UI theme
    /// JSON and an editor colour scheme XML, so one generated file is not enough.
    public var generatedFileNames: [String] {
        self == .intellij ? [fileName, "intellij.icls"] : [fileName]
    }

    public var isImplemented: Bool { true }

    /// Why a target cannot be generated, or nil when it can.
    public var unavailableReason: String? { nil }

    public var statusLabel: String {
        unavailableReason ?? "Ready"
    }

    /// What the app's own config needs to read the generated file. Zellij,
    /// Starship and Neovim have no include directive, so the hint says what to
    /// do instead of inventing syntax.
    public var includeHint: String {
        switch self {
        case .kitty:
            return "include ~/.config/palette/theme/kitty.conf"
        case .ghostty:
            return "config-file = ~/.config/palette/theme/ghostty.conf"
        case .zellij:
            return "Paste the theme block from ~/.config/palette/theme/zellij.kdl into ~/.config/zellij/config.kdl"
        case .nvim:
            return "dofile(vim.fn.expand(\"~/.config/palette/theme/nvim.lua\")) — also covers Neovide"
        case .fish:
            return "source ~/.config/palette/theme/fish.fish"
        case .zsh:
            return "source ~/.config/palette/theme/zsh.zsh"
        case .starship:
            // Palette writes a colour-remapped copy and points Starship at it
            // through STARSHIP_CONFIG, so the user's starship.toml is never
            // edited. Fish gets this automatically; other shells set it.
            return "export STARSHIP_CONFIG=~/.config/palette/theme/starship-theme.toml (Palette does this in fish)"
        case .bat:
            return "Symlink ~/.config/palette/theme/bat.tmTheme into $(bat --config-dir)/themes/, set BAT_THEME=\"palette\" (Palette links it and runs bat cache --build)"
        case .delta:
            return "[include]\n    path = ~/.config/palette/theme/gitconfig-delta"
        case .btop:
            return "Palette links ~/.config/palette/theme/btop.theme into ~/.config/btop/themes/palette.theme; set color_theme = \"palette\" in ~/.config/btop/btop.conf once"
        case .yazi:
            return "Merge ~/.config/palette/theme/yazi.toml into ~/.config/yazi/theme.toml (copy it only if you have no theme.toml; never overwrite an existing one)"
        case .vscode:
            return "Palette installs its Palette Theme extension and selects Palette Dark or Light. Reload a window that was already open once."
        case .zed:
            return "Palette installs the Zed theme 'Palette' and selects it; Zed watches the theme file for changes."
        case .intellij:
            return "Palette installs the Palette Theme Sync plugin and watches its theme directory. Restart the IDE once after installing the plugin."
        case .librewolf:
            return "Install Palette Theme manually in LibreWolf: open about:addons → gear icon → Install Add-on From File… → ~/.config/palette/palette-theme@palette.dev.xpi, then restart LibreWolf. Apply installs the native host and signature prefs."
        }
    }

    /// Exactly what Palette installs for the target, so the footer and the
    /// rows cannot describe the same target differently.
    public enum InstallKind: String, Sendable, Equatable {
        case markerBlock = "marker block"
        case generated = "generated copy"
        case integration = "app integration"
        case manual = "manual"
    }

    public var installKind: InstallKind {
        switch self {
        case .starship: return .generated
        case .btop, .yazi: return .manual
        case .vscode, .zed, .intellij, .librewolf: return .integration
        default: return .markerBlock
        }
    }
}

// MARK: - Palette

public struct PalettePalette: Equatable, Sendable {
    public var name: String
    public var appearance: String
    public var background: String
    public var foreground: String
    public var cursor: String
    public var cursorText: String
    public var selectionBackground: String
    public var selectionForeground: String
    public var surface: String
    public var elevated: String
    public var border: String
    public var muted: String
    /// Exactly 16 entries, ANSI 0...15.
    public var ansi: [String]

    public init(
        name: String,
        appearance: String,
        background: String,
        foreground: String,
        cursor: String,
        cursorText: String,
        selectionBackground: String,
        selectionForeground: String,
        surface: String,
        elevated: String,
        border: String,
        muted: String,
        ansi: [String]
    ) {
        self.name = name
        self.appearance = appearance
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.cursorText = cursorText
        self.selectionBackground = selectionBackground
        self.selectionForeground = selectionForeground
        self.surface = surface
        self.elevated = elevated
        self.border = border
        self.muted = muted
        self.ansi = Self.sixteen(ansi)
    }

    public init(theme: Theme) {
        let background = RGBA(hex: theme.palette.bg) ?? RGBA(red: 0.12, green: 0.12, blue: 0.15)
        let foreground = RGBA(hex: theme.palette.fg) ?? RGBA(red: 0.86, green: 0.88, blue: 0.92)
        let accent = RGBA(hex: theme.palette.accent) ?? foreground
        let accentFg = RGBA(hex: theme.palette.accentFg) ?? PalettePalette.bestText(on: accent)
        let danger = RGBA(hex: theme.palette.danger) ?? RGBA(red: 0.85, green: 0.35, blue: 0.38)
        let warning = RGBA(hex: theme.palette.warning) ?? RGBA(red: 0.87, green: 0.75, blue: 0.40)
        let success = RGBA(hex: theme.palette.success) ?? RGBA(red: 0.45, green: 0.76, blue: 0.52)
        let info = RGBA(hex: theme.palette.info) ?? RGBA(red: 0.40, green: 0.62, blue: 0.95)
        let cyan = success.mixed(with: info, amount: 0.5)
        let selectionBg = RGBA(hex: theme.palette.selectionBg) ?? RGBA(hex: theme.palette.elevated) ?? background
        let selectionFg = RGBA(hex: theme.palette.selectionFg) ?? foreground
        let muted = RGBA(hex: theme.palette.fgMuted) ?? foreground.mixed(with: background, amount: 0.35)

        let base = PalettePalette.ansi(
            background: background,
            foreground: foreground,
            appearance: theme.appearance,
            colors: [danger, success, warning, info, accent, cyan]
        )
        self.init(
            name: theme.name,
            appearance: theme.appearance,
            background: PalettePalette.hex(background),
            foreground: PalettePalette.hex(foreground),
            cursor: PalettePalette.hex(accent),
            cursorText: PalettePalette.hex(accentFg),
            selectionBackground: PalettePalette.hex(selectionBg),
            selectionForeground: PalettePalette.hex(selectionFg),
            surface: theme.palette.surface,
            elevated: theme.palette.elevated,
            border: theme.palette.border,
            muted: PalettePalette.hex(muted),
            ansi: base
        )
    }

    public static func from(theme: Theme) -> PalettePalette { PalettePalette(theme: theme) }

    /// Dark or light appearance resolved from the config and the system.
    public static func appearance(darkMode: String, systemIsDark: Bool = {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?.lowercased() == "dark"
    }()) -> String {
        switch darkMode.lowercased() {
        case "dark": return "dark"
        case "light": return "light"
        default: return systemIsDark ? "dark" : "light"
        }
    }

    // MARK: Colour helpers

    public static func hex(_ color: RGBA) -> String {
        func channel(_ value: Double) -> Int {
            Int((min(1, max(0, value)) * 255).rounded())
        }
        return String(format: "#%02x%02x%02x", channel(color.red), channel(color.green), channel(color.blue))
    }

    public static func bestText(on background: RGBA) -> RGBA {
        let dark = RGBA(red: 17.0 / 255, green: 17.0 / 255, blue: 17.0 / 255)
        let light = RGBA(red: 1, green: 1, blue: 1)
        return light.contrast(with: background) >= dark.contrast(with: background) ? light : dark
    }

    public static func readable(_ color: RGBA, on background: RGBA, minimum: Double) -> RGBA {
        guard color.contrast(with: background) < minimum else { return color }
        let target = bestText(on: background)
        var value = color
        for _ in 0..<24 {
            value = value.mixed(with: target, amount: 0.14)
            if value.contrast(with: background) >= minimum { return value }
        }
        return target
    }

    /// The six semantic hues plus black/white and their bright half. Every hue
    /// is nudged until it can be read on the chosen background.
    static func ansi(
        background: RGBA,
        foreground: RGBA,
        appearance: String,
        colors: [RGBA]
    ) -> [String] {
        let hues = colors.map { readable($0, on: background, minimum: 3.0) }
        let bright = hues.map { $0.mixed(with: foreground, amount: 0.3) }
        let black = readable(background.mixed(with: foreground, amount: 0.12), on: background, minimum: 1.4)
        let brightBlack = readable(background.mixed(with: foreground, amount: 0.38), on: background, minimum: 1.7)
        let white = readable(foreground.mixed(with: background, amount: 0.14), on: background, minimum: 3)
        let brightWhite = readable(foreground, on: background, minimum: 4.5)
        var values = [black] + hues + [white, brightBlack] + bright + [brightWhite]
        values = values.enumerated().map { index, color in
            // Black slots are supposed to be dim; text slots must stay legible.
            index == 0 || index == 8 ? color : readable(color, on: background, minimum: 3.0)
        }
        return values.map(hex)
    }

    /// Wallpaper palettes come from pywal, which can return the same colour in
    /// two ANSI slots. The bright half repeats the base half in pywal, so a
    /// colliding bright slot is separated by lightness, keeping its hue. Other
    /// collisions rotate in OKLCH as before. A scheme that already separates is
    /// returned untouched, so pywal parity holds. `minimumContrast` is the
    /// floor separation must keep (vivid passes its background floor).
    static func distinctANSI(
        _ colors: [RGBA],
        background: RGBA,
        minimumContrast: Double = 2.5,
        maximumContrast: Double? = nil,
        contrastBackgrounds: [RGBA] = []
    ) -> [RGBA] {
        guard colors.count >= 16 else { return colors }
        let slots = [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14]
        let contrastFloor = max(2.5, minimumContrast)
        let backgrounds = contrastBackgrounds.isEmpty ? [background] : contrastBackgrounds
        var values = colors
        for _ in 0..<64 {
            guard let pair = firstANSICollision(values, slots: slots) else { return values }
            if separated(
                &values,
                pair: pair,
                slots: slots,
                background: background,
                backgrounds: backgrounds,
                contrastFloor: contrastFloor,
                maximumContrast: maximumContrast
            ) {
                continue
            }
            if maximumContrast != nil, separated(
                &values,
                pair: pair,
                slots: slots,
                background: background,
                backgrounds: backgrounds,
                contrastFloor: contrastFloor,
                maximumContrast: nil
            ) {
                continue
            }
            return values
        }
        return values
    }

    /// Tries every repair for one colliding slot pair, preferring hue-preserving
    /// lightness for a bright half in vivid mode and never exceeding
    /// `maximumContrast` while a bounded candidate exists.
    private static func separated(
        _ values: inout [RGBA],
        pair: (Int, Int),
        slots: [Int],
        background: RGBA,
        backgrounds: [RGBA],
        contrastFloor: Double,
        maximumContrast: Double?
    ) -> Bool {
        let vivid = contrastFloor > 2.5
        if pair.1 - pair.0 == 8,
           let adjusted = lightnessAway(
            values[pair.1],
            otherSlots: slots.filter { $0 != pair.1 }.map { values[$0] },
            backgrounds: backgrounds,
            contrastFloor: contrastFloor,
            maximumContrast: maximumContrast
           ) {
            values[pair.1] = adjusted
            return true
        }
        if vivid,
           let bright = [pair.1, pair.0].first(where: { $0 >= 9 }),
           let adjusted = lightnessAway(
            values[bright],
            otherSlots: slots.filter { $0 != bright }.map { values[$0] },
            backgrounds: backgrounds,
            contrastFloor: contrastFloor,
            maximumContrast: maximumContrast
           ) {
            values[bright] = adjusted
            return true
        }
        if vivid {
            for slot in [pair.1, pair.0] {
                if let adjusted = lightnessAway(
                    values[slot],
                    otherSlots: slots.filter { $0 != slot }.map { values[$0] },
                    backgrounds: backgrounds,
                    contrastFloor: contrastFloor,
                    maximumContrast: maximumContrast
                ) {
                    values[slot] = adjusted
                    return true
                }
            }
        }
        if let adjusted = rotatedAway(
            values[pair.1],
            otherSlots: slots.filter { $0 != pair.1 }.map { values[$0] },
            backgrounds: backgrounds,
            contrastFloor: contrastFloor,
            maximumContrast: maximumContrast
        ) {
            values[pair.1] = adjusted
            return true
        }
        if let adjusted = rotatedAway(
            values[pair.0],
            otherSlots: slots.filter { $0 != pair.0 }.map { values[$0] },
            backgrounds: backgrounds,
            contrastFloor: contrastFloor,
            maximumContrast: maximumContrast
        ) {
            values[pair.0] = adjusted
            return true
        }
        return false
    }

    private static func firstANSICollision(_ values: [RGBA], slots: [Int]) -> (Int, Int)? {
        for (offset, first) in slots.enumerated() {
            for second in slots[(offset + 1)...] where deltaE(values[first], values[second]) < 5 {
                return (first, second)
            }
        }
        return nil
    }

    /// Moves a bright slot away from its base by lightness alone. Rotating the
    /// hue far enough to reach ΔE 5 turns a pastel magenta green; the bright
    /// half is a brightness variant, not a different colour.
    private static func lightnessAway(
        _ color: RGBA,
        otherSlots: [RGBA],
        backgrounds: [RGBA],
        contrastFloor: Double,
        maximumContrast: Double? = nil
    ) -> RGBA? {
        let lab = ThemeContrastRepair.oklab(color)
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        let hue = atan2(lab.b, lab.a)
        let background = backgrounds[0]
        let worst = backgrounds.map { color.contrast(with: $0) }.min() ?? 0
        let margin = backgrounds.count > 1 ? 0.02 : 0
        let floor = min(contrastFloor, worst) + margin
        // Away from the background keeps a dark theme's bright half brighter
        // and a light theme's darker.
        let away = lab.l < ThemeContrastRepair.oklab(background).l ? 1.0 : -1.0
        for step in 1...30 {
            for direction in [away, -away] {
                let lightness = min(1, max(0, lab.l + Double(step) * 0.02 * direction))
                let mapped = ThemeContrastRepair.gamutMapped(ThemeContrastRepair.OKLab(
                    l: lightness, a: cos(hue) * chroma, b: sin(hue) * chroma
                ))
                let candidate = RGBA(hex: hex(mapped)) ?? mapped
                guard backgrounds.allSatisfy({ candidate.contrast(with: $0) >= floor }) else { continue }
                if let maximumContrast, candidate.contrast(with: background) > maximumContrast { continue }
                if otherSlots.allSatisfy({ deltaE(candidate, $0) >= 5 }) { return candidate }
            }
        }
        return nil
    }

    private static func rotatedAway(
        _ color: RGBA,
        otherSlots: [RGBA],
        backgrounds: [RGBA],
        contrastFloor: Double,
        maximumContrast: Double? = nil
    ) -> RGBA? {
        let lab = ThemeContrastRepair.oklab(color)
        let chroma = max((lab.a * lab.a + lab.b * lab.b).squareRoot(), 0.04)
        let hue = atan2(lab.b, lab.a)
        let background = backgrounds[0]
        let worst = backgrounds.map { color.contrast(with: $0) }.min() ?? 0
        let margin = backgrounds.count > 1 ? 0.02 : 0
        let floor = min(contrastFloor, worst) + margin
        for step in 1...36 {
            let offset = Double(step) * 5 * Double.pi / 180
            for direction in [1.0, -1.0] {
                let angle = hue + offset * direction
                let mapped = ThemeContrastRepair.gamutMapped(ThemeContrastRepair.OKLab(
                    l: lab.l, a: cos(angle) * chroma, b: sin(angle) * chroma
                ))
                let candidate = RGBA(hex: hex(mapped)) ?? mapped
                guard backgrounds.allSatisfy({ candidate.contrast(with: $0) >= floor }) else { continue }
                if let maximumContrast, candidate.contrast(with: background) > maximumContrast { continue }
                if otherSlots.allSatisfy({ deltaE(candidate, $0) >= 5 }) { return candidate }
            }
        }
        return nil
    }

    private static func deltaE(_ first: RGBA, _ second: RGBA) -> Double {
        let a = ThemeContrastRepair.oklab(first)
        let b = ThemeContrastRepair.oklab(second)
        return 100 * sqrt(pow(a.l - b.l, 2) + pow(a.a - b.a, 2) + pow(a.b - b.b, 2))
    }

    static func sixteen(_ values: [String]) -> [String] {
        var values = values
        while values.count < 16 {
            values.append(values.last ?? "#ffffff")
        }
        return Array(values.prefix(16))
    }
}

extension Theme {
    /// The launcher view of a palette that has no theme file of its own — a
    /// wallpaper extraction, or the palette another app was just given. Keeps
    /// the launcher, the embedded terminal and cross-app targets on one palette
    /// instead of two.
    public init(palette source: PalettePalette) {
        self.init()
        name = source.name.isEmpty ? "Wallpaper" : source.name
        appearance = source.appearance
        palette.bg = source.background
        palette.surface = source.surface
        palette.elevated = source.elevated
        palette.fg = source.foreground
        palette.fgMuted = source.muted
        palette.accent = source.cursor
        palette.accentFg = source.cursorText
        palette.selectionBg = source.selectionBackground
        palette.selectionFg = source.selectionForeground
        palette.border = source.border
        palette.separator = source.border
        palette.matchFg = source.ansi[5]
        // ANSI red/green/yellow/blue are the semantic hues every theme uses, so
        // a theme built here re-renders the same terminal palette.
        palette.danger = source.ansi[1]
        palette.success = source.ansi[2]
        palette.warning = source.ansi[3]
        palette.info = source.ansi[4]
        palette.badgeBg = source.elevated
        palette.badgeFg = source.foreground
        states.selected = ThemeState(bg: source.selectionBackground, fg: source.selectionForeground)
        states.hover = ThemeState(bg: source.surface)
        states.disabled = ThemeState(fg: source.muted)
        footer.hintColor = source.muted
        window.material = appearance == "light" ? "popover" : "hudWindow"
    }
}

// MARK: - Wallpaper extraction

/// The two palettes a picture can produce, offered at apply time. No mode is
/// stored: every apply picks again, and internal callers (follow, launch
/// re-derive, repair) take Faithful.
public enum WallpaperVariant: String, Sendable, Equatable, Hashable, CaseIterable {
    /// pywal-accurate: exactly the configured `saturation` and `contrast`.
    case faithful
    case vivid

    public var title: String {
        switch self {
        case .faithful: return "Faithful"
        case .vivid: return "Vivid"
        }
    }

    /// Vivid's saturation floor. A smoked-black picture otherwise stays a grey
    /// wash.
    public static let vividSaturation = 0.4
    /// Vivid's minimum contrast ratio against the extracted background for
    /// ANSI slots 1...6, 8 and 9...14.
    public static let vividContrast = 4.5
    /// Vivid's upper contrast bound against the background: a slot stays a
    /// readable colour instead of washing out to near-white.
    public static let vividContrastCeiling = 12.0

    /// The pywal `--saturate`/`--contrast` knobs this variant feeds the
    /// extraction pipeline. Faithful keeps both exactly as configured. Vivid
    /// raises saturation to at least 0.4 and leaves pywal's `--contrast` off:
    /// its contrast floor is applied afterwards against the actual background,
    /// so an explicit user contrast only drives Faithful.
    public func resolve(
        saturation: Double,
        contrast: Double
    ) -> (saturation: Double, contrast: Double) {
        guard self == .vivid else { return (saturation, contrast) }
        return (max(saturation, Self.vividSaturation), 0)
    }
}

public struct WallpaperPixels: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// Row-major.
    public var pixels: [RGBA]

    public init(width: Int, height: Int, pixels: [RGBA]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

/// The wallpaper itself as seen through a translucent window: the average
/// colour behind the app and the most demanding active host opacity.
public struct TransparencyBackdrop: Sendable, Equatable {
    public var wallpaperAverage: RGBA
    /// Opacity of the most transparent active host (0...1).
    public var opacity: Double

    public init(wallpaperAverage: RGBA, opacity: Double) {
        self.wallpaperAverage = wallpaperAverage
        self.opacity = min(1, max(0, opacity))
    }

    /// The colour actually visible where the palette paints its background.
    public func effectiveBackground(for background: RGBA) -> RGBA {
        WallpaperPalette.effectiveBackground(background, over: wallpaperAverage, opacity: opacity)
    }
}

/// Readability floors applied when transparency is active. Every text role
/// must clear its floor against both the opaque palette background and the
/// blended backdrop.
public struct WallpaperContrastFloors: Sendable, Equatable {
    public var foreground: Double
    public var muted: Double
    public var accent: Double
    public var cursor: Double
    public var ansi: Double
    public var selection: Double
    public var selectionBackground: Double
    public var ansiCeiling: Double?

    public static let transparent = WallpaperContrastFloors(
        foreground: 4.5,
        muted: ThemeContrastThresholds.muted,
        accent: ThemeContrastThresholds.accent,
        cursor: ThemeContrastThresholds.accent,
        ansi: WallpaperVariant.vividContrast,
        selection: ThemeContrastThresholds.selection,
        selectionBackground: ThemeContrastThresholds.selectionBackground,
        ansiCeiling: nil
    )

    public func withANSICeiling(_ ceiling: Double?) -> WallpaperContrastFloors {
        var copy = self
        copy.ansiCeiling = ceiling
        return copy
    }
}

public enum WallpaperPalette {
    /// Pure: compound the palette background over the wallpaper average at the
    /// host opacity (`1 - opacity` wallpaper, `opacity` palette background).
    public static func effectiveBackground(
        _ background: RGBA,
        over wallpaperAverage: RGBA,
        opacity: Double
    ) -> RGBA {
        let clamped = min(1, max(0, opacity))
        return background.mixed(with: wallpaperAverage, amount: 1 - clamped)
    }

    /// Average colour of the opaque pixels, the backdrop a translucent window
    /// blends with.
    public static func averageColor(of pixels: WallpaperPixels) -> RGBA {
        average(pixels.pixels.filter { $0.alpha > 0.5 })
    }

    public static func transparencyBackdrop(
        pixels: WallpaperPixels,
        opacity: Double
    ) -> TransparencyBackdrop {
        TransparencyBackdrop(wallpaperAverage: averageColor(of: pixels), opacity: opacity)
    }

    /// Downscales with AppKit so a 6K wallpaper costs the same as a thumbnail.
    public static func pixels(from image: NSImage, maxDimension: Int = 64) -> WallpaperPixels? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maxDimension) / max(size.width, size.height))
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(x: 0, y: 0, width: width, height: height),
            from: NSRect(origin: .zero, size: size),
            operation: .copy,
            fraction: 1
        )

        var pixels: [RGBA] = []
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    pixels.append(RGBA(red: 0, green: 0, blue: 0, alpha: 0))
                    continue
                }
                pixels.append(RGBA(
                    red: Double(color.redComponent),
                    green: Double(color.greenComponent),
                    blue: Double(color.blueComponent),
                    alpha: Double(color.alphaComponent)
                ))
            }
        }
        return WallpaperPixels(width: width, height: height, pixels: pixels)
    }

    public static func extract(
        from image: NSImage,
        appearance: String = "dark",
        saturation: Double = 0,
        contrast: Double = 0,
        variant: WallpaperVariant = .faithful,
        backdrop: TransparencyBackdrop? = nil
    ) -> PalettePalette? {
        guard let pixels = pixels(from: image) else { return nil }
        return extract(
            pixels: pixels,
            appearance: appearance,
            saturation: saturation,
            contrast: contrast,
            variant: variant,
            backdrop: backdrop
        )
    }

    /// `auto` appearance for a picture: a light image gets pywal's light
    /// ordering, a dark image the dark one. Average relative luminance over a
    /// sparse sample, so a 6K file costs a few thousand reads.
    public static func suggestedAppearance(pixels: WallpaperPixels) -> String {
        luminanceAppearance(pixels: pixels)
    }

    /// `auto` appearance with transparency: compare the dark and light
    /// palettes' worst-case contrast against the blended backdrop and pick the
    /// stronger one (mean breaks a tie, then luminance). Explicit appearances
    /// never call this.
    public static func suggestedAppearance(
        pixels: WallpaperPixels,
        variant: WallpaperVariant,
        saturation: Double,
        contrast: Double,
        backdrop: TransparencyBackdrop?
    ) -> String {
        guard let backdrop, backdrop.opacity < 1 else {
            return luminanceAppearance(pixels: pixels)
        }
        let dark = extract(
            pixels: pixels,
            appearance: "dark",
            saturation: saturation,
            contrast: contrast,
            variant: variant,
            backdrop: backdrop
        )
        let light = extract(
            pixels: pixels,
            appearance: "light",
            saturation: saturation,
            contrast: contrast,
            variant: variant,
            backdrop: backdrop
        )
        guard let dark, let light else { return luminanceAppearance(pixels: pixels) }
        let darkScore = worstCaseContrast(dark, backdrop: backdrop)
        let lightScore = worstCaseContrast(light, backdrop: backdrop)
        if abs(darkScore.worst - lightScore.worst) > 0.05 {
            return darkScore.worst > lightScore.worst ? "dark" : "light"
        }
        if abs(darkScore.mean - lightScore.mean) > 0.05 {
            return darkScore.mean > lightScore.mean ? "dark" : "light"
        }
        return luminanceAppearance(pixels: pixels)
    }

    /// The minimum contrast among the text roles and ANSI 1...14 against the
    /// blended backdrop, plus their mean as a deterministic tie-break.
    private static func worstCaseContrast(
        _ palette: PalettePalette,
        backdrop: TransparencyBackdrop
    ) -> (worst: Double, mean: Double) {
        guard let background = RGBA(hex: palette.background) else { return (0, 0) }
        let effective = backdrop.effectiveBackground(for: background)
        let colours = [palette.foreground, palette.muted, palette.cursor]
            + palette.ansi[1...14]
        let ratios = colours.compactMap { RGBA(hex: $0)?.contrast(with: effective) }
        guard !ratios.isEmpty else { return (0, 0) }
        let worst = ratios.min() ?? 0
        return (worst, ratios.reduce(0, +) / Double(ratios.count))
    }

    private static func luminanceAppearance(pixels: WallpaperPixels) -> String {
        let stride = max(1, pixels.pixels.count / 512)
        var total = 0.0
        var count = 0
        var index = 0
        while index < pixels.pixels.count {
            let pixel = pixels.pixels[index]
            if pixel.alpha > 0.5 {
                func linear(_ value: Double) -> Double {
                    value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                total += 0.2126 * linear(pixel.red)
                    + 0.7152 * linear(pixel.green)
                    + 0.0722 * linear(pixel.blue)
                count += 1
            }
            index += stride
        }
        guard count > 0 else { return "dark" }
        return total / Double(count) > 0.35 ? "light" : "dark"
    }

    /// Pure: pywal's pipeline. Quantize to 16 colours (ascending luminance, the
    /// order its ImageMagick backend returns), pour them into pywal's
    /// `color0...color15` slots, then run its dark/light adjustment, `--saturate`
    /// and `--contrast` steps. Palette's contrast clamp only touches the UI
    /// roles, never the terminal's 16 colours. Vivid keeps the pywal pipeline
    /// for its saturation lift and then replaces `--contrast` with a
    /// lightness-only pass on the actual background.
    public static func extract(
        pixels: WallpaperPixels,
        appearance: String = "dark",
        saturation: Double = 0,
        contrast: Double = 0,
        variant: WallpaperVariant = .faithful,
        backdrop: TransparencyBackdrop? = nil
    ) -> PalettePalette? {
        let opaque = pixels.pixels.filter { $0.alpha > 0.5 }
        let knobs = variant.resolve(saturation: saturation, contrast: contrast)
        // Vivid lifts achromatic slots with the picture's dominant chromatic
        // hue (or a cool default when the picture is truly grey) instead of
        // HLS hue 0's invented red. Faithful keeps pywal's exact behaviour.
        let dominant = dominantHue(in: opaque)
        let neutralHue: Double? = variant == .vivid
            ? (dominant ?? 210.0 / 360.0)
            : nil
        guard var scheme = pywalScheme(
            opaque,
            light: appearance == "light",
            saturation: min(1, max(-1, knobs.saturation)),
            contrast: (1...21).contains(knobs.contrast) ? knobs.contrast : 0,
            neutralHue: neutralHue
        ) else { return nil }
        if variant == .vivid, dominant == nil {
            scheme = seedCoolMonochromeScheme(scheme, explicitSaturation: saturation)
        }
        let background = scheme[0]

        if let backdrop, backdrop.opacity < 1 {
            return extractTransparent(
                scheme: scheme,
                background: background,
                appearance: appearance,
                variant: variant,
                backdrop: backdrop
            )
        }

        let resolvedScheme = variant == .vivid
            ? vividANSI(scheme, background: background)
            : scheme

        let foreground = readable(resolvedScheme[15], on: background, minimum: 4.5)
        // pywal's `special.cursor` is the foreground. Palette draws its caret and
        // its whole UI accent from this slot, so it takes the most saturated
        // terminal colour that reads on the background instead.
        let accent = readable(accentColor(in: resolvedScheme, on: background) ?? foreground, on: background, minimum: 3)
        let surface = background.mixed(with: foreground, amount: 0.06)
        let elevated = background.mixed(with: foreground, amount: 0.12)
        let border = readable(background.mixed(with: foreground, amount: 0.24), on: background, minimum: 1.8)
        let muted = readable(foreground.mixed(with: background, amount: 0.32), on: background, minimum: 3)
        let selectionBackground = selectionBackground(from: elevated, toward: foreground, on: background)
        let selectionForeground = readable(foreground, on: selectionBackground, minimum: 4.5)
        let cursorText = readable(bestText(on: accent), on: accent, minimum: 4.5)

        return PalettePalette(
            name: "Wallpaper",
            appearance: appearance,
            background: hex(background),
            foreground: hex(foreground),
            cursor: hex(accent),
            cursorText: hex(cursorText),
            selectionBackground: hex(selectionBackground),
            selectionForeground: hex(selectionForeground),
            surface: hex(surface),
            elevated: hex(elevated),
            border: hex(border),
            muted: hex(muted),
            ansi: PalettePalette.distinctANSI(
                resolvedScheme,
                background: background,
                minimumContrast: variant == .vivid ? WallpaperVariant.vividContrast : 2.5,
                maximumContrast: variant == .vivid ? WallpaperVariant.vividContrastCeiling : nil
            ).map(hex)
        )
    }

    /// Transparent extraction: every text role clears its floor against the
    /// opaque palette background and the blended backdrop, so the palette
    /// stays readable when the host shows the wallpaper through it.
    private static func extractTransparent(
        scheme: [RGBA],
        background: RGBA,
        appearance: String,
        variant: WallpaperVariant,
        backdrop: TransparencyBackdrop
    ) -> PalettePalette {
        let effective = backdrop.effectiveBackground(for: background)
        let backgrounds = [background, effective]
        let floors = WallpaperContrastFloors.transparent.withANSICeiling(
            variant == .vivid ? WallpaperVariant.vividContrastCeiling : nil
        )
        var resolvedScheme = variant == .vivid
            ? vividANSI(scheme, backgrounds: backgrounds, ceilingBackground: background)
            : scheme
        resolvedScheme = enforceANSIFloors(
            resolvedScheme,
            backgrounds: backgrounds,
            minimum: floors.ansi,
            ceilingBackground: floors.ansiCeiling == nil ? nil : background,
            maximum: floors.ansiCeiling
        )

        let foreground = readable(resolvedScheme[15], on: backgrounds, minimum: floors.foreground)
        let accent = readable(
            accentColor(in: resolvedScheme, on: backgrounds) ?? foreground,
            on: backgrounds,
            minimum: floors.accent
        )
        let surface = background.mixed(with: foreground, amount: 0.06)
        let elevated = background.mixed(with: foreground, amount: 0.12)
        let border = readable(background.mixed(with: foreground, amount: 0.24), on: backgrounds, minimum: 1.8)
        let muted = readable(foreground.mixed(with: background, amount: 0.32), on: backgrounds, minimum: floors.muted)
        let selectionBackground = selectionBackground(
            from: elevated,
            toward: foreground,
            on: backgrounds,
            floor: floors.selectionBackground
        )
        let selectionForeground = readable(foreground, on: [selectionBackground], minimum: floors.selection)
        let cursorText = readable(bestText(on: accent), on: [accent], minimum: 4.5)
        let ansi = PalettePalette.distinctANSI(
            resolvedScheme,
            background: background,
            minimumContrast: floors.ansi,
            maximumContrast: floors.ansiCeiling,
            contrastBackgrounds: backgrounds
        ).map(hex)

        return PalettePalette(
            name: "Wallpaper",
            appearance: appearance,
            background: hex(background),
            foreground: hex(foreground),
            cursor: hex(accent),
            cursorText: hex(cursorText),
            selectionBackground: hex(selectionBackground),
            selectionForeground: hex(selectionForeground),
            surface: hex(surface),
            elevated: hex(elevated),
            border: hex(border),
            muted: hex(muted),
            ansi: ansi
        )
    }

    /// Lifts the selection band from elevated toward the foreground just far
    /// enough to separate it from the body background.
    private static func selectionBackground(from elevated: RGBA, toward foreground: RGBA, on background: RGBA) -> RGBA {
        let floor = ThemeContrastThresholds.selectionBackground
        guard elevated.contrast(with: background) < floor else { return elevated }
        var value = elevated
        for _ in 0..<24 {
            value = value.mixed(with: foreground, amount: 0.08)
            if value.contrast(with: background) >= floor { return value }
        }
        return foreground
    }

    private static func selectionBackground(
        from elevated: RGBA,
        toward foreground: RGBA,
        on backgrounds: [RGBA],
        floor: Double
    ) -> RGBA {
        let required = floor + 0.02
        let textFloor = ThemeContrastThresholds.selection + 0.02
        func acceptable(_ color: RGBA) -> Bool {
            backgrounds.allSatisfy { color.contrast(with: $0) >= required }
                && bestExtreme(for: [color]).contrast(with: color) >= textFloor
        }
        guard !acceptable(elevated) else { return elevated }
        var value = elevated
        for _ in 0..<40 {
            value = value.mixed(with: foreground, amount: 0.08)
            if acceptable(value) { return value }
        }
        return foreground
    }

    /// Most saturated colour in slots 1...14 that stands off the background.
    private static func accentColor(in scheme: [RGBA], on background: RGBA) -> RGBA? {
        scheme[1...14]
            .filter { $0.contrast(with: background) >= 2 }
            .max { $0.saturation < $1.saturation }
    }

    private static func accentColor(in scheme: [RGBA], on backgrounds: [RGBA]) -> RGBA? {
        scheme[1...14]
            .filter { colour in backgrounds.allSatisfy { colour.contrast(with: $0) >= 2 } }
            .max { $0.saturation < $1.saturation }
    }

    /// Multi-background `readable`: mixes toward whichever extreme maximizes
    /// the worst-case contrast until every background clears `minimum`, with a
    /// small margin so 8-bit rounding cannot dip under the floor.
    private static func readable(_ color: RGBA, on backgrounds: [RGBA], minimum: Double) -> RGBA {
        let required = minimum + 0.02
        guard backgrounds.contains(where: { color.contrast(with: $0) < required }) else { return color }
        let target = bestExtreme(for: backgrounds)
        guard backgrounds.allSatisfy({ target.contrast(with: $0) >= required }) else {
            return target
        }
        var value = color
        for _ in 0..<32 {
            value = value.mixed(with: target, amount: 0.14)
            if backgrounds.allSatisfy({ value.contrast(with: $0) >= required }) { return value }
        }
        return target
    }

    private static func bestExtreme(for backgrounds: [RGBA]) -> RGBA {
        let dark = RGBA(red: 17.0 / 255, green: 17.0 / 255, blue: 17.0 / 255)
        let light = RGBA(red: 1, green: 1, blue: 1)
        func worst(_ color: RGBA) -> Double {
            backgrounds.map { color.contrast(with: $0) }.min() ?? 0
        }
        return worst(light) >= worst(dark) ? light : dark
    }

    private static func bestLightenDirection(for backgrounds: [RGBA]) -> Bool {
        let white = RGBA(red: 1, green: 1, blue: 1)
        let black = RGBA(red: 0, green: 0, blue: 0)
        func worst(_ color: RGBA) -> Double {
            backgrounds.map { color.contrast(with: $0) }.min() ?? 0
        }
        return worst(white) >= worst(black)
    }

    /// Raises only the ANSI slots 1...14 that fail the floor on any background
    /// (and caps them when a ceiling is set) by moving HSL lightness while
    /// keeping hue and saturation.
    private static func enforceANSIFloors(
        _ colors: [RGBA],
        backgrounds: [RGBA],
        minimum: Double,
        ceilingBackground: RGBA?,
        maximum: Double?
    ) -> [RGBA] {
        guard colors.count >= 16 else { return colors }
        var values = colors
        for index in 1...14 {
            values[index] = bandedLightness(
                values[index],
                backgrounds: backgrounds,
                minimum: minimum,
                ceilingBackground: ceilingBackground,
                maximum: maximum
            )
        }
        return values
    }

    /// Closest HSL lightness to the original that clears `minimum` on every
    /// background and, when possible, stays under `maximum` against
    /// `ceilingBackground`. Floor wins if the two cannot both be met.
    private static func bandedLightness(
        _ color: RGBA,
        backgrounds: [RGBA],
        minimum: Double,
        ceilingBackground: RGBA?,
        maximum: Double?
    ) -> RGBA {
        let (hue, lightness, saturation) = color.hls
        let epsilon = 0.000_001
        let floorTarget = minimum + 0.02
        let ceilingTarget = maximum.map { $0 - 0.02 } ?? .infinity
        func clearsFloor(_ candidate: RGBA) -> Bool {
            backgrounds.allSatisfy { candidate.contrast(with: $0) >= floorTarget - epsilon }
        }
        func underCeiling(_ candidate: RGBA) -> Bool {
            guard let ceilingBackground, maximum != nil else { return true }
            return candidate.contrast(with: ceilingBackground) <= ceilingTarget + epsilon
        }
        if clearsFloor(color), underCeiling(color) { return color }

        var bestBanded: RGBA?
        var bestBandedDistance = Double.infinity
        var bestFloor: RGBA?
        var bestFloorDistance = Double.infinity
        var fallback = color
        var fallbackWorst = -1.0
        let steps = 200
        for step in 0...steps {
            let candidateLightness = Double(step) / Double(steps)
            let candidate = fromHLS(hue, candidateLightness, saturation)
            let worst = backgrounds.map { candidate.contrast(with: $0) }.min() ?? 0
            if worst > fallbackWorst {
                fallbackWorst = worst
                fallback = candidate
            }
            guard clearsFloor(candidate) else { continue }
            let distance = abs(candidateLightness - lightness)
            if underCeiling(candidate) {
                if distance < bestBandedDistance - epsilon {
                    bestBandedDistance = distance
                    bestBanded = candidate
                }
            } else if distance < bestFloorDistance - epsilon {
                bestFloorDistance = distance
                bestFloor = candidate
            }
        }
        return bestBanded ?? bestFloor ?? fallback
    }

    /// Vivid's ANSI pass, replacing pywal's `--contrast`. Each hue slot keeps
    /// its HSL hue and saturation and moves lightness only as far as needed to
    /// clear `vividContrast` and stay under `vividContrastCeiling` against the
    /// actual background, toward whichever extreme reads better there (white
    /// on dark backgrounds, black on light ones). Bright slots 9...14 then
    /// move a further lightness step away from the background so they never
    /// collapse onto their base slot. The background, black/white and
    /// foreground roles stay pywal's and are handled by `extract`'s readability
    /// pass.
    static func vividANSI(_ colors: [RGBA], backgrounds: [RGBA], ceilingBackground: RGBA) -> [RGBA] {
        guard backgrounds.count > 1 else {
            return vividANSI(colors, background: backgrounds.first ?? ceilingBackground)
        }
        guard colors.count >= 16 else { return colors }
        let floor = WallpaperVariant.vividContrast
        let ceiling = WallpaperVariant.vividContrastCeiling
        let margin = 0.06
        let lighten = bestLightenDirection(for: backgrounds)
        var values = colors
        values[8] = bandedLightness(
            colors[8],
            backgrounds: backgrounds,
            minimum: floor,
            ceilingBackground: ceilingBackground,
            maximum: ceiling
        )
        for index in 1...6 {
            let base = bandedLightness(
                colors[index],
                backgrounds: backgrounds,
                minimum: floor,
                ceilingBackground: ceilingBackground,
                maximum: ceiling
            )
            values[index] = base
            let (hue, lightness, saturation) = base.hls
            let shifted = lightness + (lighten ? margin : -margin)
            let bright = fromHLS(hue, min(1, max(0, shifted)), saturation)
            values[index + 8] = bandedLightness(
                bright,
                backgrounds: backgrounds,
                minimum: floor,
                ceilingBackground: ceilingBackground,
                maximum: ceiling
            )
        }
        return values
    }

    static func vividANSI(_ colors: [RGBA], background: RGBA) -> [RGBA] {
        guard colors.count >= 16 else { return colors }
        let white = RGBA(red: 1, green: 1, blue: 1)
        let black = RGBA(red: 0, green: 0, blue: 0)
        let lighten = background.contrast(with: white) >= background.contrast(with: black)
        let floor = WallpaperVariant.vividContrast
        let ceiling = WallpaperVariant.vividContrastCeiling
        let margin = 0.06
        var values = colors
        // Bright black is comments/dim text in many editors; Vivid lifts it
        // with the hue slots instead of leaving it at pywal's dim value.
        values[8] = lightnessCapped(
            lightnessAdjusted(colors[8], on: background, minimum: floor, lighten: lighten),
            on: background,
            maximum: ceiling,
            lighten: lighten
        )
        for index in 1...6 {
            let base = lightnessCapped(
                lightnessAdjusted(colors[index], on: background, minimum: floor, lighten: lighten),
                on: background,
                maximum: ceiling,
                lighten: lighten
            )
            values[index] = base
            let (hue, lightness, saturation) = base.hls
            let shifted = lightness + (lighten ? margin : -margin)
            let bright = fromHLS(hue, min(1, max(0, shifted)), saturation)
            values[index + 8] = lightnessCapped(bright, on: background, maximum: ceiling, lighten: lighten)
        }
        return values
    }

    /// Smallest HSL-lightness move toward the readable extreme that clears
    /// `minimum` on `background`; an already readable colour is untouched.
    private static func lightnessAdjusted(
        _ color: RGBA,
        on background: RGBA,
        minimum: Double,
        lighten: Bool
    ) -> RGBA {
        guard color.contrast(with: background) < minimum else { return color }
        let (hue, lightness, saturation) = color.hls
        let extreme = lighten ? 1.0 : 0.0
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let candidate = fromHLS(hue, lightness + (extreme - lightness) * mid, saturation)
            if candidate.contrast(with: background) >= minimum {
                high = mid
            } else {
                low = mid
            }
        }
        return fromHLS(hue, lightness + (extreme - lightness) * high, saturation)
    }

    /// Smallest HSL-lightness move toward the background that brings a slot
    /// back under `maximum` on `background`; a colour already inside the
    /// bound is untouched.
    private static func lightnessCapped(
        _ color: RGBA,
        on background: RGBA,
        maximum: Double,
        lighten: Bool
    ) -> RGBA {
        guard color.contrast(with: background) > maximum else { return color }
        let (hue, lightness, saturation) = color.hls
        let extreme = lighten ? 0.0 : 1.0
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let candidate = fromHLS(hue, lightness + (extreme - lightness) * mid, saturation)
            if candidate.contrast(with: background) <= maximum {
                high = mid
            } else {
                low = mid
            }
        }
        return fromHLS(hue, lightness + (extreme - lightness) * high, saturation)
    }

    // MARK: pywal pipeline

    /// pywal's `wal` backend quantizes with ImageMagick, whose unique-colour
    /// output is ordered dark to light. We quantize with the deterministic
    /// k-means below and sort by luminance, then use pywal's own slot layout and
    /// adjustments unchanged. With the same 16 input colours this matches
    /// pywal's `colors.json` exactly.
    /// For a truly achromatic picture, seed Vivid's hue slots with a cool
    /// ~210° accent hue, small hue/saturation variation so twelve slots can
    /// stay distinct inside the contrast band, and leave lightness to the
    /// vivid pass. Explicit saturation above the floor wins.
    private static func seedCoolMonochromeScheme(_ colors: [RGBA], explicitSaturation: Double) -> [RGBA] {
        guard colors.count >= 16 else { return colors }
        let offsets: [Double] = [-32, -19, -6, 7, 20, 33]
        let saturations: [Double] = [0.45, 0.88, 0.55, 0.90, 0.48, 0.85]
        let baseHue = 210.0 / 360.0
        var values = colors
        for (offset, slot) in [1, 2, 3, 4, 5, 6].enumerated() {
            let (_, lightness, existingSaturation) = values[slot].hls
            let hue = baseHue + offsets[offset] / 360
            let saturation = max(existingSaturation, saturations[offset], explicitSaturation > 0 ? explicitSaturation : 0)
            let seeded = fromHLS(hue, lightness, min(1, saturation))
            values[slot] = seeded
            values[slot + 8] = seeded
        }
        return values
    }

    /// Dominant chromatic hue in the picture (HLS 0...1), weighted by
    /// saturation. Nil when every pixel is effectively achromatic.
    static func dominantHue(in pixels: [RGBA]) -> Double? {
        var x = 0.0
        var y = 0.0
        var total = 0.0
        for pixel in pixels where pixel.alpha > 0.5 {
            let (hue, lightness, saturation) = pixel.hls
            guard saturation >= 0.08, lightness > 0.02, lightness < 0.98 else { continue }
            let weight = saturation * saturation
            let angle = hue * 2 * Double.pi
            x += cos(angle) * weight
            y += sin(angle) * weight
            total += weight
        }
        guard total > 0.001, x != 0 || y != 0 else { return nil }
        var angle = atan2(y, x)
        if angle < 0 { angle += 2 * Double.pi }
        return angle / (2 * Double.pi)
    }

    static func pywalScheme(
        _ pixels: [RGBA],
        light: Bool,
        saturation: Double,
        contrast: Double,
        neutralHue: Double? = nil
    ) -> [RGBA]? {
        guard !pixels.isEmpty else { return nil }
        var cols = kmeans(pixels, k: 16)
            .map { quantized($0.center) }
            .sorted { $0.luminance < $1.luminance }
        // A low-colour image cannot fill 16 slots. pywal16 doubles the list in
        // that case (`extend(hex_colors)`), so keep its colours instead of
        // repeating only the brightest one.
        while cols.count < 16 {
            cols.append(contentsOf: cols)
        }
        cols = Array(cols.prefix(16))

        // wal.py: raw = colors[:1] + colors[8:16] + colors[8:-1]
        var scheme = [cols[0]] + Array(cols[8..<16]) + Array(cols[8..<15])
        pywalAdjust(&scheme, light: light, neutralHue: neutralHue)
        pywalSaturate(&scheme, amount: saturation, neutralHue: neutralHue)
        pywalContrast(&scheme, ratio: contrast, light: light, average: average(pixels))
        return scheme
    }

    /// colors.py `generic_adjust` (pywal16 3.8.15, the maintained pywal on
    /// PyPI; dylanaraps' 3.3.1 differs only in its light loop, which assigns to
    /// a local and therefore does nothing).
    static func pywalAdjust(_ colors: inout [RGBA], light: Bool, neutralHue: Double? = nil) {
        if light {
            colors[0] = lighten(colors[0], 0.95)
            colors[7] = darken(colors[0], 0.75)
            colors[8] = darken(colors[0], 0.25)
            colors[15] = colors[7]
        } else {
            // colors[0][1] is the red channel's high hex digit.
            if redByte(colors[0]) >= 16 {
                colors[0] = darken(colors[0], 0.40)
            }
            // A near-black background loses all hue; pywal lifts it first.
            if redByte(colors[0]) < 16 || greenByte(colors[0]) < 16 || blueByte(colors[0]) < 16 {
                colors[0] = saturate(lighten(colors[0], 0.03), to: 0.40, neutralHue: neutralHue)
            }
            colors[7] = lighten(colors[0], 0.75)
            colors[8] = saturate(lighten(colors[0], 0.35), to: 0.10, neutralHue: neutralHue)
            colors[15] = colors[7]
        }
    }

    /// colors.py `saturate_colors`: `--saturate` adds to every slot except the
    /// foreground pair, so text never turns neon.
    static func pywalSaturate(_ colors: inout [RGBA], amount: Double, neutralHue: Double? = nil) {
        guard amount != 0, (-1...1).contains(amount) else { return }
        for index in colors.indices where index != 7 && index != 15 {
            colors[index] = addSaturation(colors[index], amount, neutralHue: neutralHue)
        }
    }

    /// colors.py `ensure_contrast`: `--contrast` pushes slots 1...14 past the
    /// requested W3 ratio against the image's average luminance. pywal16's
    /// light branch is unreachable (both conditions skip every colour), so the
    /// light path here does what that branch intended: darkens colours that are
    /// too light.
    static func pywalContrast(_ colors: inout [RGBA], ratio: Double, light: Bool, average: RGBA) {
        guard ratio != 0, (1...21).contains(ratio) else { return }
        let mean = quantized(average)
        let desired = light
            ? (pywalLuminance(mean) + 0.05) / ratio - 0.05
            : (pywalLuminance(mean) + 0.05) * ratio - 0.05
        guard desired < 0.99, desired > 0.01 else { return }
        for index in 1...14 {
            let luminance = pywalLuminance(colors[index])
            if light ? luminance <= desired : luminance >= desired { continue }
            colors[index] = contrastAdjusted(colors[index], luminance: desired, light: light)
        }
    }

    /// util.py `Color.w3_luminance`: the hex channel is read back as a
    /// three-decimal string (`"%.3f" % (v / 255)`), so reproduce that rounding.
    static func pywalLuminance(_ color: RGBA) -> Double {
        let (r, g, b) = bytes(color)
        func linear(_ byte: Int) -> Double {
            let value = (Double(byte) / 255 * 1000).rounded() / 1000
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// colorsys.rgb_to_hsv over the same three-decimal channels pywal's
    /// `ensure_contrast` feeds it.
    static func pywalHSV(_ color: RGBA) -> (hue: Double, saturation: Double, value: Double) {
        let (r, g, b) = bytes(color)
        func channel(_ byte: Int) -> Double { (Double(byte) / 255 * 1000).rounded() / 1000 }
        return RGBA(red: channel(r), green: channel(g), blue: channel(b)).hsv
    }

    /// colors.py `binary_luminance_adjust`, ten bisections over saturation and
    /// value in HSV.
    static func contrastAdjusted(_ color: RGBA, luminance desired: Double, light: Bool) -> RGBA {
        let (h, s, v) = pywalHSV(color)
        var sMin = s
        var sMax = s
        var vMin = v
        var vMax = v
        if light {
            sMin = s
            sMax = 1
            vMin = 0
            vMax = v
        } else if pywalLuminance(hsv(h, s, 1)) >= desired {
            vMax = 1
        } else {
            sMin = 0
            vMin = 1
            vMax = 1
        }
        var result = color
        for _ in 0..<10 {
            let midS = (sMin + sMax) / 2
            let midV = (vMin + vMax) / 2
            let candidate = hsv(h, midS, midV)
            if pywalLuminance(candidate) >= desired {
                sMin = midS
                vMax = midV
            } else {
                sMax = midS
                vMin = midV
            }
            result = candidate
        }
        return result
    }

    static func average(_ pixels: [RGBA]) -> RGBA {
        guard !pixels.isEmpty else { return RGBA(red: 0, green: 0, blue: 0) }
        let total = Double(pixels.count)
        let sums = pixels.reduce(into: (red: 0.0, green: 0.0, blue: 0.0)) { sums, pixel in
            sums.red += pixel.red
            sums.green += pixel.green
            sums.blue += pixel.blue
        }
        return RGBA(red: sums.red / total, green: sums.green / total, blue: sums.blue / total)
    }

    // MARK: pywal colour math (8-bit, truncating, as util.py does)

    private static func redByte(_ color: RGBA) -> Int { bytes(color).red }
    private static func greenByte(_ color: RGBA) -> Int { bytes(color).green }
    private static func blueByte(_ color: RGBA) -> Int { bytes(color).blue }

    static func bytes(_ color: RGBA) -> (red: Int, green: Int, blue: Int) {
        func byte(_ value: Double) -> Int {
            Int((min(1, max(0, value)) * 255).rounded())
        }
        return (byte(color.red), byte(color.green), byte(color.blue))
    }

    static func quantized(_ color: RGBA) -> RGBA {
        let (r, g, b) = bytes(color)
        return fromBytes(r, g, b)
    }

    static func fromBytes(_ red: Int, _ green: Int, _ blue: Int) -> RGBA {
        func channel(_ value: Int) -> Double { Double(min(255, max(0, value))) / 255 }
        return RGBA(red: channel(red), green: channel(green), blue: channel(blue))
    }

    /// util.py `darken_color`.
    static func darken(_ color: RGBA, _ amount: Double) -> RGBA {
        let (r, g, b) = bytes(color)
        return fromBytes(Int(Double(r) * (1 - amount)), Int(Double(g) * (1 - amount)), Int(Double(b) * (1 - amount)))
    }

    /// util.py `lighten_color`.
    static func lighten(_ color: RGBA, _ amount: Double) -> RGBA {
        let (r, g, b) = bytes(color)
        func channel(_ value: Int) -> Int { Int(Double(value) + (255 - Double(value)) * amount) }
        return fromBytes(channel(r), channel(g), channel(b))
    }

    /// util.py `saturate_color`: set saturation to an absolute value in HLS.
    /// `neutralHue` replaces the meaningless hue 0 of an achromatic colour.
    static func saturate(_ color: RGBA, to amount: Double, neutralHue: Double? = nil) -> RGBA {
        let (h, l, s) = color.hls
        let hue = s < 0.01 ? (neutralHue ?? h) : h
        return fromHLS(hue, l, amount)
    }

    /// util.py `add_saturation`: add to saturation in HLS. pywal clamps only at
    /// ±1, so a negative result is fed to colorsys (channels can invert).
    static func addSaturation(_ color: RGBA, _ amount: Double, neutralHue: Double? = nil) -> RGBA {
        let (h, l, s) = color.hls
        let hue = s < 0.01 ? (neutralHue ?? h) : h
        return fromHLS(hue, l, min(1, max(-1, s + amount)))
    }

    // colorsys.hls_to_rgb / hsv_to_rgb, truncated to 8 bits like rgb_to_hex.
    static func fromHLS(_ hue: Double, _ lightness: Double, _ saturation: Double) -> RGBA {
        let m2 = lightness <= 0.5
            ? lightness * (1 + saturation)
            : lightness + saturation - lightness * saturation
        let m1 = 2 * lightness - m2
        func channel(_ offset: Double) -> Double {
            var hue = (hue + offset).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            if hue < 1.0 / 6 { return m1 + (m2 - m1) * hue * 6 }
            if hue < 0.5 { return m2 }
            if hue < 2.0 / 3 { return m1 + (m2 - m1) * (2.0 / 3 - hue) * 6 }
            return m1
        }
        return fromUnit(channel(1.0 / 3), channel(0), channel(-1.0 / 3))
    }

    static func hsv(_ hue: Double, _ saturation: Double, _ value: Double) -> RGBA {
        guard saturation > 0 else { return fromUnit(value, value, value) }
        let sector = hue * 6
        let index = Int(sector) % 6
        let fraction = sector - Double(Int(sector))
        let p = value * (1 - saturation)
        let q = value * (1 - saturation * fraction)
        let t = value * (1 - saturation * (1 - fraction))
        switch index {
        case 0: return fromUnit(value, t, p)
        case 1: return fromUnit(q, value, p)
        case 2: return fromUnit(p, value, t)
        case 3: return fromUnit(p, q, value)
        case 4: return fromUnit(t, p, value)
        default: return fromUnit(value, p, q)
        }
    }

    private static func fromUnit(_ red: Double, _ green: Double, _ blue: Double) -> RGBA {
        func byte(_ value: Double) -> Int {
            Int((min(1, max(0, value)) * 255).rounded(.down))
        }
        return fromBytes(byte(red), byte(green), byte(blue))
    }

    private static func hex(_ color: RGBA) -> String { PalettePalette.hex(color) }

    private static func readable(_ color: RGBA, on background: RGBA, minimum: Double) -> RGBA {
        PalettePalette.readable(color, on: background, minimum: minimum)
    }

    private static func bestText(on background: RGBA) -> RGBA {
        PalettePalette.bestText(on: background)
    }

    struct Cluster {
        var center: RGBA
    }

    /// Deterministic k-means: seeds are picked farthest-first in RGB, so a
    /// dark wallpaper still contributes its small bright accents instead of
    /// collapsing into empty clusters. Same wallpaper, same palette.
    static func kmeans(_ pixels: [RGBA], k: Int, iterations: Int = 10) -> [Cluster] {
        guard !pixels.isEmpty, k > 0 else { return [] }
        let first = pixels.min { $0.luminance < $1.luminance } ?? pixels[0]
        var centers: [RGBA] = [first]
        while centers.count < k {
            var farthest = pixels[0]
            var farthestDistance = -1.0
            for pixel in pixels {
                let distance = centers.reduce(Double.infinity) { best, center in
                    min(best, squaredDistance(pixel, center))
                }
                if distance > farthestDistance {
                    farthestDistance = distance
                    farthest = pixel
                }
            }
            centers.append(farthest)
        }
        var assignments = [Int](repeating: 0, count: pixels.count)

        for _ in 0..<iterations {
            var moved = false
            for (index, pixel) in pixels.enumerated() {
                var best = 0
                var bestDistance = Double.infinity
                for (centerIndex, center) in centers.enumerated() {
                    let distance = squaredDistance(pixel, center)
                    if distance < bestDistance {
                        bestDistance = distance
                        best = centerIndex
                    }
                }
                if assignments[index] != best {
                    assignments[index] = best
                    moved = true
                }
            }
            var sums = [RGBA](repeating: RGBA(red: 0, green: 0, blue: 0), count: k)
            var counts = [Int](repeating: 0, count: k)
            for (index, pixel) in pixels.enumerated() {
                let slot = assignments[index]
                sums[slot].red += pixel.red
                sums[slot].green += pixel.green
                sums[slot].blue += pixel.blue
                counts[slot] += 1
            }
            for index in 0..<k where counts[index] > 0 {
                let count = Double(counts[index])
                centers[index] = RGBA(
                    red: sums[index].red / count,
                    green: sums[index].green / count,
                    blue: sums[index].blue / count
                )
            }
            if !moved { break }
        }

        var counts = [Int](repeating: 0, count: k)
        for slot in assignments { counts[slot] += 1 }
        return centers.enumerated().compactMap { index, center in
            counts[index] > 0 ? Cluster(center: center) : nil
        }
    }

    private static func squaredDistance(_ lhs: RGBA, _ rhs: RGBA) -> Double {
        let red = lhs.red - rhs.red
        let green = lhs.green - rhs.green
        let blue = lhs.blue - rhs.blue
        return red * red + green * green + blue * blue
    }
}

// MARK: - Renderers

public struct PaletteMetadata: Sendable, Equatable {
    public var source: String
    /// The catalogue file id, so a later apply can load the same theme again.
    public var themeID: String
    public var theme: String
    public var appearance: String
    public var generatedAt: Date
    public var targets: [String]
    /// The nvim file drops panel backgrounds in a translucent terminal.
    public var terminalTransparent: Bool
    /// Neovide strips panels only for whole-window opacity or forced
    /// transparency; normal-background opacity keeps Normal's bg.
    public var neovideTransparent: Bool
    /// Which apply-time variant produced a wallpaper palette. Diagnostics
    /// only: nothing reads it back to choose a later apply.
    public var wallpaperVariant: WallpaperVariant?

    /// True if either host drops panels.
    public var transparentBackgrounds: Bool {
        get { terminalTransparent || neovideTransparent }
        set {
            terminalTransparent = newValue
            neovideTransparent = newValue
        }
    }

    public init(
        source: String,
        theme: String,
        appearance: String,
        themeID: String = "",
        generatedAt: Date = Date(),
        targets: [String] = [],
        transparentBackgrounds: Bool = false,
        terminalTransparent: Bool? = nil,
        neovideTransparent: Bool? = nil,
        wallpaperVariant: WallpaperVariant? = nil
    ) {
        self.source = source
        self.theme = theme
        self.themeID = themeID
        self.appearance = appearance
        self.generatedAt = generatedAt
        self.targets = targets
        self.terminalTransparent = terminalTransparent ?? transparentBackgrounds
        self.neovideTransparent = neovideTransparent ?? transparentBackgrounds
        self.wallpaperVariant = wallpaperVariant
    }

    public var header: String { header(comment: "#") }

    /// Each target's real comment marker: `#` for shell/conf/TOML, `//` for
    /// KDL, `--` for Lua. Writing `#` into Lua/KDL made those files invalid.
    public func header(comment: String) -> String {
        let stamp = ISO8601DateFormatter().string(from: generatedAt)
        let name = theme.isEmpty ? "" : " · \(theme)\(themeID.isEmpty ? "" : " (\(themeID))")"
        return [
            "\(comment) generated by Palette — do not edit",
            "\(comment) source: \(source)\(name) · \(appearance) · \(stamp)",
        ].joined(separator: "\n")
    }
}

/// One row of the generated nvim highlight table. Colours are role names that
/// the Lua table resolves to `p.<role>`, so no group can carry a hex value
/// outside the palette.
struct NvimHighlight {
    let group: String
    var fg: String?
    var bg: String?
    var attrs: String?
    /// Panels and full-window surfaces drop their background when the editor
    /// is transparent. Floating windows keep theirs for separation.
    var panel = false
}

public enum ThemingRenderer {
    public static let paletteJSONName = "palette.json"
    /// The same palette in two shapes other tools already read, so a new app
    /// costs a file read instead of an adapter. Written on every apply.
    public static let base16Name = "palette.yaml"
    public static let terminalSexyName = "palette.terminal-sexy.json"
    /// Both standard files, in the order they are written and listed.
    public static let standardExportNames = [base16Name, terminalSexyName]

    /// Text for an ANSI-coloured chip or diff emphasis. The softer #111 wins
    /// when it clears 4.5:1; otherwise pure black/white always can.
    static func readableChipText(on background: String) -> String {
        let color = RGBA(hex: background) ?? RGBA(red: 0, green: 0, blue: 0)
        let soft = PalettePalette.bestText(on: color)
        if soft.contrast(with: color) >= 4.5 {
            return PalettePalette.hex(soft)
        }
        let black = RGBA(red: 0, green: 0, blue: 0)
        let white = RGBA(red: 1, green: 1, blue: 1)
        return PalettePalette.hex(black.contrast(with: color) >= white.contrast(with: color) ? black : white)
    }

    /// Text colour that still clears `minimum` after the value is rounded to
    /// the 8-bit hex that actually lands in the file. `readable` checks the
    /// unrounded colour, which can lose a hair in the last iteration.
    static func readableHex(_ color: String, on background: String, minimum: Double) -> String {
        let bg = RGBA(hex: background) ?? RGBA(red: 0, green: 0, blue: 0)
        let chosen = PalettePalette.hex(
            PalettePalette.readable(RGBA(hex: color) ?? bg, on: bg, minimum: minimum)
        )
        if let rounded = RGBA(hex: chosen), rounded.contrast(with: bg) >= minimum {
            return chosen
        }
        return PalettePalette.hex(PalettePalette.bestText(on: bg))
    }

    /// nil for targets that are not configured yet, so phase two cannot
    /// silently write a half-guessed format. Built-in modules only: the app
    /// path passes a templates directory and gets validation errors back.
    public static func contents(
        for target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> String? {
        try? contents(
            for: target,
            palette: palette,
            metadata: metadata,
            templatesDirectory: nil
        )
    }

    public static func contents(
        for target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata,
        templatesDirectory: URL?
    ) throws -> String? {
        guard target.isImplemented else { return nil }
        if let contents = integrationContents(for: target, palette: palette, metadata: metadata) {
            return contents
        }
        return try ThemingTemplates.render(
            for: target,
            palette: palette,
            metadata: metadata,
            directory: templatesDirectory
        )
    }

    /// App-integration targets own their JSON shapes rather than a user-edited
    /// template; the existing terminal targets keep the template path.
    static func integrationContents(
        for target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> String? {
        switch target {
        case .vscode: return vscodeTheme(palette)
        case .zed: return zedTheme(palette)
        case .intellij: return intellijTheme(palette)
        case .librewolf: return firefoxTheme(palette)
        default: return nil
        }
    }

    /// Every generated file for a target. IntelliJ needs a UI theme JSON and a
    /// separate editor colour scheme XML; the other targets write one file.
    public static func generatedFiles(
        for target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata,
        templatesDirectory: URL? = nil
    ) throws -> [(name: String, contents: String)] {
        guard target.isImplemented else { return [] }
        if target == .intellij {
            return [
                (target.fileName, intellijTheme(palette)),
                ("intellij.icls", intellijScheme(palette, metadata: metadata)),
            ]
        }
        if let contents = integrationContents(for: target, palette: palette, metadata: metadata) {
            return [(target.fileName, contents)]
        }
        guard target != .starship,
              let contents = try contents(
                for: target,
                palette: palette,
                metadata: metadata,
                templatesDirectory: templatesDirectory
              ) else { return [] }
        return [(target.fileName, contents)]
    }

    /// Every placeholder a built-in template can use. Derived values are
    /// computed once here so a user template and the built-in cannot disagree
    /// about contrast-corrected chips or zellij's UI roles.
    static func templateValues(
        for target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> [String: String] {
        var values: [String: String] = [
            "background": palette.background,
            "foreground": palette.foreground,
            "cursor": palette.cursor,
            "cursor_text": palette.cursorText,
            "selection_background": palette.selectionBackground,
            "selection_foreground": palette.selectionForeground,
            "surface": palette.surface,
            "elevated": palette.elevated,
            "border": palette.border,
            "muted": palette.muted,
            "accent": palette.cursor,
            "appearance": palette.appearance,
            "theme_name": metadata.theme,
            "theme_id": metadata.themeID,
            "generated_at": ISO8601DateFormatter().string(from: metadata.generatedAt),
        ]
        for (index, color) in palette.ansi.enumerated() {
            values["ansi\(index)"] = color
            values["chip_text_ansi\(index)"] = readableChipText(on: color)
        }
        values["chip_text_muted"] = readableChipText(on: palette.muted)

        if target == .fish {
            // fish reads a leading # as a comment, so colour directives take
            // the value without it.
            for (key, value) in values where value.hasPrefix("#") {
                values[key] = String(value.dropFirst())
            }
        }

        switch target {
        case .nvim:
            let terminal = metadata.terminalTransparent
            let neovide = metadata.neovideTransparent
            values["nvim_groups"] = nvimGroupLines(
                terminalTransparent: terminal,
                neovideTransparent: neovide
            )
            // Legacy templates without {{nvim_groups}} stay valid and never
            // cause the Neovide normal-opacity stripping bug: only strip when
            // both hosts agree.
            values["nvim_highlights"] = nvimHighlightLines(transparent: terminal && neovide)
                .joined(separator: "\n")
            values["nvim_links"] = nvimLinkLines.joined(separator: "\n")
        case .zellij:
            values["zellij_roles"] = zellijRoleLines(palette).joined(separator: "\n")
        default:
            break
        }
        return values
    }

    public static func paletteJSON(palette: PalettePalette, metadata: PaletteMetadata) -> String {
        let formatter = ISO8601DateFormatter()
        var payload: [String: Any] = [
            "source": metadata.source,
            "theme": metadata.theme,
            "theme_id": metadata.themeID,
            "appearance": metadata.appearance,
            "generated_at": formatter.string(from: metadata.generatedAt),
            "targets": metadata.targets,
            "background": palette.background,
            "foreground": palette.foreground,
            "accent": palette.cursor,
            "ansi": palette.ansi,
        ]
        if let variant = metadata.wallpaperVariant {
            payload["wallpaper_variant"] = variant.rawValue
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// The standard exports, in write order. One palette, two files: every
    /// target below still exists for live reload, these are for everything else.
    public static func standardExports(
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> [(name: String, contents: String)] {
        [
            (base16Name, base16(palette, header: metadata.header)),
            (terminalSexyName, terminalSexy(palette)),
        ]
    }

    private static func jsonString(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    // MARK: - VS Code

    private static func vscodeTheme(_ palette: PalettePalette) -> String {
        let background = palette.background
        let foreground = palette.foreground
        var colors: [String: String] = [
            "editor.background": background,
            "editor.foreground": foreground,
            "foreground": foreground,
            "focusBorder": palette.border,
            "selection.background": palette.selectionBackground,
            "editor.selectionBackground": palette.selectionBackground,
            "editor.selectionForeground": palette.selectionForeground,
            "editor.inactiveSelectionBackground": palette.surface,
            "editor.lineHighlightBackground": palette.elevated,
            "editor.lineHighlightBorder": palette.elevated,
            "editorLineNumber.foreground": palette.muted,
            "editorLineNumber.activeForeground": palette.cursor,
            "editorCursor.foreground": palette.cursor,
            "editorWhitespace.foreground": palette.border,
            "editorIndentGuide.background1": palette.border,
            "editorIndentGuide.activeBackground1": palette.muted,
            "editorBracketMatch.background": palette.surface,
            "editorBracketMatch.border": palette.cursor,
            "editor.findMatchBackground": palette.selectionBackground,
            "editor.findMatchBorder": palette.cursor,
            "editor.findMatchHighlightBackground": palette.elevated,
            "editorGutter.background": background,
            "editorWidget.background": palette.surface,
            "editorWidget.foreground": foreground,
            "editorWidget.border": palette.border,
            "editorSuggestWidget.background": palette.surface,
            "editorSuggestWidget.border": palette.border,
            "editorSuggestWidget.selectedBackground": palette.elevated,
            "editorSuggestWidget.highlightForeground": palette.cursor,
            "editorError.foreground": palette.ansi[1],
            "editorWarning.foreground": palette.ansi[3],
            "editorInfo.foreground": palette.ansi[4],
            "editorHint.foreground": palette.muted,
            "editorGutter.addedBackground": palette.ansi[2],
            "editorGutter.modifiedBackground": palette.ansi[3],
            "editorGutter.deletedBackground": palette.ansi[1],
            "editorGroupHeader.tabsBackground": palette.surface,
            "editorGroupHeader.tabsBorder": palette.border,
            "tab.activeBackground": background,
            "tab.inactiveBackground": palette.surface,
            "tab.activeForeground": foreground,
            "tab.inactiveForeground": palette.muted,
            "tab.border": palette.border,
            "tab.activeBorderTop": palette.cursor,
            "activityBar.background": palette.surface,
            "activityBar.foreground": foreground,
            "activityBar.inactiveForeground": palette.muted,
            "activityBar.border": palette.border,
            "activityBar.activeBorder": palette.cursor,
            "activityBarBadge.background": palette.cursor,
            "activityBarBadge.foreground": palette.cursorText,
            "sideBar.background": palette.surface,
            "sideBar.foreground": foreground,
            "sideBar.border": palette.border,
            "sideBarTitle.foreground": foreground,
            "sideBarSectionHeader.background": palette.elevated,
            "sideBarSectionHeader.foreground": foreground,
            "titleBar.activeBackground": palette.surface,
            "titleBar.activeForeground": foreground,
            "titleBar.inactiveBackground": background,
            "titleBar.inactiveForeground": palette.muted,
            "titleBar.border": palette.border,
            "statusBar.background": palette.surface,
            "statusBar.foreground": foreground,
            "statusBar.border": palette.border,
            "statusBar.noFolderBackground": palette.surface,
            "statusBarItem.hoverBackground": palette.elevated,
            "statusBarItem.remoteBackground": palette.cursor,
            "statusBarItem.remoteForeground": palette.cursorText,
            "panel.background": palette.surface,
            "panel.border": palette.border,
            "panelTitle.activeForeground": foreground,
            "panelTitle.inactiveForeground": palette.muted,
            "panelTitle.activeBorder": palette.cursor,
            "terminal.background": background,
            "terminal.foreground": foreground,
            "terminalCursor.foreground": palette.cursor,
            "terminalCursor.background": palette.cursorText,
            "terminal.selectionBackground": palette.selectionBackground,
            "button.background": palette.cursor,
            "button.foreground": palette.cursorText,
            "button.hoverBackground": palette.ansi[4],
            "button.secondaryBackground": palette.elevated,
            "button.secondaryForeground": foreground,
            "input.background": background,
            "input.foreground": foreground,
            "input.border": palette.border,
            "input.placeholderForeground": palette.muted,
            "inputOption.activeBackground": palette.surface,
            "inputOption.activeBorder": palette.cursor,
            "dropdown.background": palette.surface,
            "dropdown.foreground": foreground,
            "dropdown.border": palette.border,
            "list.activeSelectionBackground": palette.elevated,
            "list.activeSelectionForeground": foreground,
            "list.hoverBackground": palette.surface,
            "list.inactiveSelectionBackground": palette.surface,
            "list.highlightForeground": palette.cursor,
            "list.focusOutline": palette.border,
            "menu.background": palette.surface,
            "menu.foreground": foreground,
            "menu.border": palette.border,
            "menu.selectionBackground": palette.elevated,
            "menu.selectionForeground": foreground,
            "menu.separatorBackground": palette.border,
            "notifications.background": palette.surface,
            "notifications.foreground": foreground,
            "notifications.border": palette.border,
            "notificationCenterHeader.background": palette.elevated,
            "notificationsErrorIcon.foreground": palette.ansi[1],
            "notificationsWarningIcon.foreground": palette.ansi[3],
            "notificationsInfoIcon.foreground": palette.ansi[4],
            "gitDecoration.addedResourceForeground": palette.ansi[2],
            "gitDecoration.modifiedResourceForeground": palette.ansi[3],
            "gitDecoration.deletedResourceForeground": palette.ansi[1],
            "gitDecoration.untrackedResourceForeground": palette.ansi[6],
            "gitDecoration.ignoredResourceForeground": palette.muted,
            "gitDecoration.conflictingResourceForeground": palette.ansi[1],
            "scrollbarSlider.background": palette.border,
            "scrollbarSlider.hoverBackground": palette.muted,
            "scrollbarSlider.activeBackground": palette.muted,
            "minimap.background": background,
            "breadcrumb.background": background,
            "breadcrumb.foreground": palette.muted,
            "breadcrumb.focusForeground": foreground,
            "badge.background": palette.cursor,
            "badge.foreground": palette.cursorText,
            "peekView.border": palette.cursor,
            "peekView.background": palette.surface,
            "peekViewEditor.background": background,
            "peekViewTitle.background": palette.elevated,
            "peekViewResult.background": palette.surface,
            "peekViewResult.selectionBackground": palette.elevated,
            "diffEditor.insertedTextBackground": palette.surface,
            "diffEditor.removedTextBackground": palette.surface,
        ]
        let ansiKeys = [
            "terminal.ansiBlack", "terminal.ansiRed", "terminal.ansiGreen", "terminal.ansiYellow",
            "terminal.ansiBlue", "terminal.ansiMagenta", "terminal.ansiCyan", "terminal.ansiWhite",
            "terminal.ansiBrightBlack", "terminal.ansiBrightRed", "terminal.ansiBrightGreen",
            "terminal.ansiBrightYellow", "terminal.ansiBrightBlue", "terminal.ansiBrightMagenta",
            "terminal.ansiBrightCyan", "terminal.ansiBrightWhite",
        ]
        for (index, key) in ansiKeys.enumerated() where index < palette.ansi.count {
            colors[key] = palette.ansi[index]
        }
        let tokenColors: [[String: Any]] = [
            vscodeToken("Comment", scopes: ["comment", "punctuation.definition.comment"], color: palette.muted, fontStyle: "italic"),
            vscodeToken("String", scopes: ["string", "string.quoted"], color: palette.ansi[2]),
            vscodeToken("String escape", scopes: ["constant.character.escape", "string.regexp"], color: palette.ansi[6]),
            vscodeToken("Number", scopes: ["constant.numeric", "constant.language"], color: palette.ansi[3]),
            vscodeToken("Keyword", scopes: ["keyword", "keyword.control", "storage.type", "storage.modifier"], color: palette.ansi[5]),
            vscodeToken("Function", scopes: ["entity.name.function", "support.function", "meta.function-call"], color: palette.ansi[4]),
            vscodeToken("Type", scopes: ["entity.name.type", "entity.name.class", "support.type", "support.class"], color: palette.ansi[6]),
            vscodeToken("Variable", scopes: ["variable", "variable.other", "meta.definition.variable"], color: foreground),
            vscodeToken("Operator", scopes: ["keyword.operator", "punctuation"], color: palette.muted),
            vscodeToken("Tag", scopes: ["entity.name.tag", "punctuation.definition.tag"], color: palette.ansi[1]),
            vscodeToken("Attribute", scopes: ["entity.other.attribute-name"], color: palette.ansi[3]),
            vscodeToken("Invalid", scopes: ["invalid", "invalid.illegal"], color: palette.ansi[1]),
        ]
        let payload: [String: Any] = [
            "$schema": "vscode://schemas/color-theme",
            "name": "Palette",
            "type": palette.appearance.lowercased() == "light" ? "light" : "dark",
            "semanticHighlighting": true,
            "colors": colors,
            "tokenColors": tokenColors,
        ]
        return jsonString(payload)
    }

    private static func vscodeToken(
        _ name: String,
        scopes: [String],
        color: String,
        fontStyle: String? = nil
    ) -> [String: Any] {
        var settings: [String: Any] = ["foreground": color]
        if let fontStyle { settings["fontStyle"] = fontStyle }
        return ["name": name, "scope": scopes, "settings": settings]
    }

    // MARK: - Zed

    private static func zedTheme(_ palette: PalettePalette) -> String {
        var style: [String: Any] = [
            "background": palette.background,
            "border": palette.border,
            "border.variant": palette.border,
            "border.focused": palette.cursor,
            "border.selected": palette.selectionBackground,
            "elevated_surface.background": palette.elevated,
            "surface.background": palette.surface,
            "element.background": palette.surface,
            "element.hover": palette.elevated,
            "element.active": palette.elevated,
            "element.selected": palette.elevated,
            "element.disabled": palette.surface,
            "ghost_element.background": palette.surface,
            "ghost_element.hover": palette.elevated,
            "ghost_element.active": palette.elevated,
            "ghost_element.selected": palette.elevated,
            "ghost_element.disabled": palette.surface,
            "text": palette.foreground,
            "text.muted": palette.muted,
            "text.placeholder": palette.muted,
            "text.disabled": palette.border,
            "text.accent": palette.cursor,
            "icon": palette.foreground,
            "icon.muted": palette.muted,
            "icon.placeholder": palette.muted,
            "icon.disabled": palette.border,
            "icon.accent": palette.cursor,
            "tab_bar.background": palette.surface,
            "tab.inactive_background": palette.surface,
            "tab.active_background": palette.background,
            "toolbar.background": palette.surface,
            "status_bar.background": palette.surface,
            "title_bar.background": palette.surface,
            "title_bar.inactive_background": palette.background,
            "panel.background": palette.surface,
            "panel.focused_border": palette.cursor,
            "pane.focused_border": palette.selectionBackground,
            "editor.background": palette.background,
            "editor.foreground": palette.foreground,
            "editor.gutter.background": palette.background,
            "editor.subheader.background": palette.elevated,
            "editor.active_line.background": palette.elevated,
            "editor.highlighted_line.background": palette.elevated,
            "editor.line_number": palette.muted,
            "editor.active_line_number": palette.cursor,
            "editor.invisible": palette.border,
            "editor.wrap_guide": palette.border,
            "editor.wrap_guides": palette.border,
            "editor.indent_guide": palette.border,
            "editor.indent_guide_active": palette.muted,
            "editor.document_highlight.read_background": palette.selectionBackground,
            "editor.document_highlight.write_background": palette.cursor,
            "terminal.background": palette.background,
            "terminal.foreground": palette.foreground,
            "terminal.bright_foreground": palette.foreground,
            "terminal.dim_foreground": palette.muted,
            "terminal.ansi.black": palette.ansi[0],
            "terminal.ansi.red": palette.ansi[1],
            "terminal.ansi.green": palette.ansi[2],
            "terminal.ansi.yellow": palette.ansi[3],
            "terminal.ansi.blue": palette.ansi[4],
            "terminal.ansi.magenta": palette.ansi[5],
            "terminal.ansi.cyan": palette.ansi[6],
            "terminal.ansi.white": palette.ansi[7],
            "terminal.ansi.bright_black": palette.ansi[8],
            "terminal.ansi.bright_red": palette.ansi[9],
            "terminal.ansi.bright_green": palette.ansi[10],
            "terminal.ansi.bright_yellow": palette.ansi[11],
            "terminal.ansi.bright_blue": palette.ansi[12],
            "terminal.ansi.bright_magenta": palette.ansi[13],
            "terminal.ansi.bright_cyan": palette.ansi[14],
            "terminal.ansi.bright_white": palette.ansi[15],
            "scrollbar.thumb.background": palette.border,
            "scrollbar.thumb.hover_background": palette.muted,
            "scrollbar.thumb.active_background": palette.muted,
            "scrollbar.track.background": palette.background,
            "scrollbar.track.border": palette.background,
            "minimap.background": palette.background,
        ]
        style["players"] = [
            ["cursor": palette.cursor, "background": palette.surface, "selection": palette.selectionBackground],
            ["cursor": palette.ansi[4], "background": palette.surface, "selection": palette.elevated],
            ["cursor": palette.muted, "background": palette.surface, "selection": palette.border],
        ]
        let syntax: [String: [String: Any]] = [
            "comment": zedSyntax(palette.muted, fontStyle: "italic"),
            "comment.doc": zedSyntax(palette.muted, fontStyle: "italic"),
            "string": zedSyntax(palette.ansi[2]),
            "string.escape": zedSyntax(palette.ansi[6]),
            "string.regex": zedSyntax(palette.ansi[6]),
            "string.special": zedSyntax(palette.ansi[6]),
            "string.special.symbol": zedSyntax(palette.ansi[6]),
            "text.literal": zedSyntax(palette.ansi[2]),
            "number": zedSyntax(palette.ansi[3]),
            "boolean": zedSyntax(palette.ansi[3]),
            "constant": zedSyntax(palette.ansi[5]),
            "variable": zedSyntax(palette.foreground),
            "variable.special": zedSyntax(palette.ansi[6]),
            "property": zedSyntax(palette.foreground),
            "function": zedSyntax(palette.ansi[4]),
            "function.method": zedSyntax(palette.ansi[4]),
            "function.builtin": zedSyntax(palette.ansi[4]),
            "constructor": zedSyntax(palette.ansi[6]),
            "type": zedSyntax(palette.ansi[6]),
            "type.builtin": zedSyntax(palette.ansi[6]),
            "class": zedSyntax(palette.ansi[6]),
            "enum": zedSyntax(palette.ansi[6]),
            "variant": zedSyntax(palette.ansi[6]),
            "keyword": zedSyntax(palette.ansi[5]),
            "operator": zedSyntax(palette.muted),
            "punctuation": zedSyntax(palette.muted),
            "punctuation.bracket": zedSyntax(palette.muted),
            "punctuation.delimiter": zedSyntax(palette.muted),
            "punctuation.list_marker": zedSyntax(palette.cursor),
            "punctuation.special": zedSyntax(palette.ansi[5]),
            "attribute": zedSyntax(palette.ansi[3]),
            "tag": zedSyntax(palette.ansi[1]),
            "label": zedSyntax(palette.cursor),
            "title": zedSyntax(palette.cursor),
            "preproc": zedSyntax(palette.ansi[5]),
            "embedded": zedSyntax(palette.foreground),
            "emphasis": zedSyntax(palette.foreground, fontStyle: "italic"),
            "emphasis.strong": zedSyntax(palette.foreground, weight: 700),
            "link_text": zedSyntax(palette.cursor),
            "link_uri": zedSyntax(palette.ansi[4]),
            "hint": zedSyntax(palette.muted, fontStyle: "italic"),
            "predictive": zedSyntax(palette.muted, fontStyle: "italic"),
            "deleted": zedSyntax(palette.ansi[1]),
            "modified": zedSyntax(palette.ansi[3]),
            "conflict": zedSyntax(palette.ansi[1]),
        ]
        style["syntax"] = syntax
        let payload: [String: Any] = [
            "$schema": "https://zed.dev/schema/themes/v0.2.0.json",
            "name": "Palette",
            "author": "Palette",
            "themes": [[
                "name": "Palette",
                "appearance": palette.appearance.lowercased() == "light" ? "light" : "dark",
                "style": style,
            ]],
        ]
        return jsonString(payload)
    }

    private static func zedSyntax(
        _ color: String,
        fontStyle: String? = nil,
        weight: Int? = nil
    ) -> [String: Any] {
        [
            "color": color,
            "background_color": NSNull(),
            "font_style": fontStyle ?? NSNull(),
            "font_weight": weight ?? NSNull(),
        ]
    }

    // MARK: - LibreWolf (Firefox theme object)

    private static func firefoxTheme(_ palette: PalettePalette) -> String {
        let scheme = palette.appearance.lowercased() == "light" ? "light" : "dark"
        let colors: [String: String] = [
            "frame": palette.surface,
            "frame_inactive": palette.background,
            "toolbar": palette.surface,
            "toolbar_text": palette.foreground,
            "bookmark_text": palette.foreground,
            "toolbar_field": palette.background,
            "toolbar_field_text": palette.foreground,
            "toolbar_field_border": palette.border,
            "toolbar_field_focus": palette.elevated,
            "toolbar_field_text_focus": palette.foreground,
            "toolbar_field_border_focus": palette.cursor,
            "toolbar_field_highlight": palette.selectionBackground,
            "toolbar_field_highlight_text": palette.selectionForeground,
            "toolbar_field_separator": palette.border,
            "tab_background_separator": palette.border,
            "tab_background_text": palette.muted,
            "tab_text": palette.foreground,
            "tab_selected": palette.elevated,
            "tab_line": palette.cursor,
            "tab_loading": palette.cursor,
            "icons": palette.foreground,
            "icons_attention": palette.cursor,
            "button_background_hover": palette.elevated,
            "button_background_active": palette.surface,
            "popup": palette.surface,
            "popup_text": palette.foreground,
            "popup_border": palette.border,
            "popup_highlight": palette.selectionBackground,
            "popup_highlight_text": palette.selectionForeground,
            "sidebar": palette.surface,
            "sidebar_text": palette.foreground,
            "sidebar_border": palette.border,
            "sidebar_highlight": palette.selectionBackground,
            "sidebar_highlight_text": palette.selectionForeground,
            "ntp_background": palette.background,
            "ntp_card_background": palette.surface,
            "ntp_text": palette.foreground,
            "toolbar_top_separator": palette.border,
            "toolbar_bottom_separator": palette.border,
            "toolbar_vertical_separator": palette.border,
        ]
        let properties: [String: String] = [
            "color_scheme": scheme,
            "content_color_scheme": scheme,
        ]
        return jsonString(["colors": colors, "properties": properties])
    }

    // MARK: - IntelliJ

    private static func intellijTheme(_ palette: PalettePalette) -> String {
        let dark = palette.appearance.lowercased() != "light"
        let colors: [String: String] = [
            "bg": palette.background,
            "surface": palette.surface,
            "elevated": palette.elevated,
            "fg": palette.foreground,
            "muted": palette.muted,
            "accent": palette.cursor,
            "accentFg": palette.cursorText,
            "border": palette.border,
            "sel": palette.selectionBackground,
            "selFg": palette.selectionForeground,
            "red": palette.ansi[1],
            "green": palette.ansi[2],
            "yellow": palette.ansi[3],
            "blue": palette.ansi[4],
            "magenta": palette.ansi[5],
            "cyan": palette.ansi[6],
        ]
        let ui: [String: Any] = [
            "*": ["background": "bg", "foreground": "fg", "borderColor": "border"],
            "Panel.background": "bg",
            "Tree.background": "bg",
            "List.background": "bg",
            "TextField.background": "elevated",
            "ComboBox.background": "elevated",
            "Button.default.startBackground": "accent",
            "Button.default.endBackground": "accent",
            "Button.default.foreground": "accentFg",
            "Tree.selectionBackground": "sel",
            "Tree.selectionForeground": "selFg",
            "List.selectionBackground": "sel",
            "List.selectionForeground": "selFg",
            "EditorTabs.background": "surface",
            "StatusBar.background": "surface",
            "ToolWindow.background": "surface",
            "Tree.borderColor": "border",
            "Panel.borderColor": "border",
            "TextField.borderColor": "border",
            "EditorPane.background": "bg",
            "EditorPane.foreground": "fg",
        ]
        let payload: [String: Any] = [
            "name": "Palette",
            "author": "Palette",
            "dark": dark,
            "colors": colors,
            "ui": ui,
        ]
        return jsonString(payload)
    }

    private static func intellijScheme(_ palette: PalettePalette, metadata: PaletteMetadata) -> String {
        func color(_ hex: String) -> String {
            hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        }
        let xmlHeader = metadata.header(comment: "#")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let text = line.hasPrefix("# ") ? String(line.dropFirst(2)) : String(line)
                return "<!-- \(text) -->"
            }
            .joined(separator: "\n")
        let parentScheme = palette.appearance.lowercased() == "light" ? "Default" : "Darcula"
        var out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", xmlHeader]
        out.append("<scheme name=\"Palette\" version=\"142\" parent_scheme=\"\(parentScheme)\">")
        out.append("  <metaInfo>")
        out.append("    <property name=\"originalScheme\">Palette</property>")
        out.append("  </metaInfo>")
        out.append("  <colors>")
        let globalColors: [(String, String)] = [
            ("CARET_COLOR", palette.cursor),
            ("CARET_ROW_COLOR", palette.elevated),
            ("SELECTION_BACKGROUND", palette.selectionBackground),
            ("SELECTION_FOREGROUND", palette.selectionForeground),
            ("GUTTER_BACKGROUND", palette.background),
            ("LINE_NUMBERS_COLOR", palette.muted),
            ("CONSOLE_BACKGROUND_KEY", palette.background),
            ("INDENT_GUIDE", palette.border),
            ("WHITESPACES", palette.border),
            ("ADDED_LINES_COLOR", palette.ansi[2]),
            ("DELETED_LINES_COLOR", palette.ansi[1]),
            ("MODIFIED_LINES_COLOR", palette.ansi[3]),
        ]
        for (name, value) in globalColors {
            out.append("    <option name=\"\(name)\" value=\"\(color(value))\" />")
        }
        out.append("  </colors>")
        out.append("  <attributes>")
        let attributes: [(String, [(String, String)])] = [
            ("TEXT", [("FOREGROUND", palette.foreground), ("BACKGROUND", palette.background)]),
            ("CONSOLE_NORMAL_OUTPUT", [("FOREGROUND", palette.foreground), ("BACKGROUND", palette.background)]),
            ("DEFAULT_LINE_COMMENT", [("FOREGROUND", palette.muted), ("FONT_TYPE", "2")]),
            ("DEFAULT_BLOCK_COMMENT", [("FOREGROUND", palette.muted), ("FONT_TYPE", "2")]),
            ("DEFAULT_DOC_COMMENT", [("FOREGROUND", palette.muted), ("FONT_TYPE", "2")]),
            ("DEFAULT_STRING", [("FOREGROUND", palette.ansi[2])]),
            ("DEFAULT_NUMBER", [("FOREGROUND", palette.ansi[3])]),
            ("DEFAULT_KEYWORD", [("FOREGROUND", palette.ansi[5])]),
            ("DEFAULT_CONSTANT", [("FOREGROUND", palette.ansi[3])]),
            ("DEFAULT_FUNCTION_DECLARATION", [("FOREGROUND", palette.ansi[4])]),
            ("DEFAULT_CLASS_NAME", [("FOREGROUND", palette.ansi[6])]),
            ("DEFAULT_CLASS_REFERENCE", [("FOREGROUND", palette.ansi[6])]),
            ("DEFAULT_PARAMETER", [("FOREGROUND", palette.ansi[1])]),
            ("DEFAULT_LOCAL_VARIABLE", [("FOREGROUND", palette.foreground)]),
            ("DEFAULT_IDENTIFIER", [("FOREGROUND", palette.foreground)]),
            ("DEFAULT_OPERATION_SIGN", [("FOREGROUND", palette.muted)]),
            ("BAD_CHARACTER", [("FOREGROUND", palette.ansi[1]), ("BACKGROUND", palette.elevated)]),
            ("ERRORS_ATTRIBUTES", [("EFFECT_COLOR", palette.ansi[1]), ("EFFECT_TYPE", "2")]),
        ]
        for (name, values) in attributes {
            out.append("    <option name=\"\(name)\">")
            out.append("      <value>")
            for (key, value) in values {
                if key == "FONT_TYPE" || key == "EFFECT_TYPE" {
                    out.append("        <option name=\"\(key)\" value=\"\(value)\" />")
                } else {
                    out.append("        <option name=\"\(key)\" value=\"\(color(value))\" />")
                }
            }
            out.append("      </value>")
            out.append("    </option>")
        }
        out.append("  </attributes>")
        out.append("</scheme>")
        return out.joined(separator: "\n") + "\n"
    }


    /// base16 slots. The palette has one muted and one foreground role, so
    /// base03/base04 both take muted and base05/base06/base07 both take
    /// foreground; base08–base0F are the ANSI hues in base16 order (red,
    /// orange, yellow, green, cyan, blue, magenta, brown), reusing the same
    /// terminal palette so the two files cannot disagree.
    ///
    /// `base01` is the elevated surface (panels, popups) and `base02` the
    /// surface behind the window, so a base16 app keeps the same elevation
    /// order as Palette's own UI.
    private static func base16(_ palette: PalettePalette, header: String) -> String {
        let slots: [(String, String)] = [
            ("base00", palette.background),
            ("base01", palette.elevated),
            ("base02", palette.surface),
            ("base03", palette.muted),
            ("base04", palette.muted),
            ("base05", palette.foreground),
            ("base06", palette.foreground),
            ("base07", palette.foreground),
            ("base08", palette.ansi[1]),
            ("base09", palette.ansi[3]),
            ("base0A", palette.ansi[3]),
            ("base0B", palette.ansi[2]),
            ("base0C", palette.ansi[6]),
            ("base0D", palette.ansi[4]),
            ("base0E", palette.ansi[5]),
            ("base0F", palette.ansi[1]),
        ]
        var out = [header, ""]
        out.append("scheme: \(yamlQuoted(palette.name))")
        out.append("author: \(yamlQuoted("Palette"))")
        for (key, value) in slots {
            out.append("\(key): \(yamlQuoted(value))")
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// terminal.sexy names its slots `color_01`…`color_16` for ANSI 0…15; the
    /// cursor and selection keys are the ones its importer reads.
    private static func terminalSexy(_ palette: PalettePalette) -> String {
        var payload: [String: Any] = [
            "name": palette.name,
            "author": "Palette",
            "foreground": palette.foreground,
            "background": palette.background,
            "cursorColor": palette.cursor,
            "cursorAccentColor": palette.cursorText,
            "selectionColor": palette.selectionBackground,
            "selectionForegroundColor": palette.selectionForeground,
        ]
        for (index, color) in palette.ansi.enumerated() {
            payload[String(format: "color_%02d", index + 1)] = color
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// YAML double-quoted scalar. A theme name with a quote or backslash would
    /// otherwise make the whole scheme unparseable.
    private static func yamlQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    /// Fallbacks for common groups Palette does not paint: linking them to a
    /// painted group is what stops a replaced colorscheme's colours leaking
    /// into small plugin-defined pieces.
    static let nvimLinks: [(String, String)] = [
        ("CursorLineFold", "FoldColumn"),
        ("CursorLineSign", "SignColumn"),
        ("StatusLineTerm", "StatusLine"),
        ("StatusLineTermNC", "StatusLineNC"),
        ("MsgArea", "Normal"),
        ("PmenuKind", "Pmenu"),
        ("PmenuExtra", "Pmenu"),
        ("PmenuKindSel", "PmenuSel"),
        ("PmenuExtraSel", "PmenuSel"),
        ("DiagnosticUnnecessary", "Comment"),
    ]

    /// A LazyVim session uses far more than Vim's built-in groups: treesitter
    /// captures, diagnostics, lualine, neo-tree and the pickers each paint
    /// themselves. One row per group, all in palette roles.
    static func nvimHighlights(transparent: Bool) -> [NvimHighlight] {
        var groups: [NvimHighlight] = []

        // Base UI. Bars and floats keep a surface so they read as chrome, not
        // as the editor; panels give theirs up when the editor is transparent.
        groups += [
            NvimHighlight(group: "Normal", fg: "fg", bg: "bg", panel: true),
            NvimHighlight(group: "NormalNC", fg: "fg", bg: "bg", panel: true),
            NvimHighlight(group: "NormalFloat", fg: "fg", bg: "surface"),
            NvimHighlight(group: "FloatBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "FloatTitle", fg: "fg", bg: "surface", attrs: "bold = true"),
            NvimHighlight(group: "Cursor", fg: "cursorText", bg: "cursor"),
            NvimHighlight(group: "CursorLine", bg: "surface"),
            NvimHighlight(group: "CursorColumn", bg: "surface"),
            NvimHighlight(group: "ColorColumn", bg: "surface"),
            NvimHighlight(group: "LineNr", fg: "muted", bg: "bg", panel: true),
            NvimHighlight(group: "CursorLineNr", fg: "yellow", attrs: "bold = true"),
            NvimHighlight(group: "SignColumn", fg: "muted", bg: "bg", panel: true),
            NvimHighlight(group: "Folded", fg: "muted", bg: "surface"),
            NvimHighlight(group: "FoldColumn", fg: "muted", bg: "bg", panel: true),
            NvimHighlight(group: "WinSeparator", fg: "border"),
            NvimHighlight(group: "StatusLine", fg: "fg", bg: "elevated"),
            NvimHighlight(group: "StatusLineNC", fg: "muted", bg: "surface"),
            NvimHighlight(group: "WinBar", fg: "fg", bg: "surface"),
            NvimHighlight(group: "WinBarNC", fg: "muted", bg: "surface"),
            NvimHighlight(group: "TabLine", fg: "muted", bg: "surface"),
            NvimHighlight(group: "TabLineFill", bg: "surface"),
            NvimHighlight(group: "TabLineSel", fg: "fg", bg: "elevated", attrs: "bold = true"),
            NvimHighlight(group: "Pmenu", fg: "fg", bg: "surface"),
            NvimHighlight(group: "PmenuSel", fg: "cursorText", bg: "cursor"),
            NvimHighlight(group: "PmenuSbar", bg: "surface"),
            NvimHighlight(group: "PmenuThumb", bg: "border"),
            NvimHighlight(group: "Visual", fg: "selectionFg", bg: "selection"),
            NvimHighlight(group: "VisualNOS", fg: "selectionFg", bg: "selection"),
            NvimHighlight(group: "Search", fg: "searchFg", bg: "searchBg"),
            NvimHighlight(group: "IncSearch", fg: "bg", bg: "magenta", attrs: "bold = true"),
            NvimHighlight(group: "CurSearch", fg: "searchFg", bg: "searchBg", attrs: "bold = true"),
            NvimHighlight(group: "MatchParen", fg: "cyan", attrs: "bold = true, underline = true"),
            NvimHighlight(group: "Directory", fg: "blue"),
            NvimHighlight(group: "Title", fg: "blue", attrs: "bold = true"),
            NvimHighlight(group: "NonText", fg: "border"),
            NvimHighlight(group: "SpecialKey", fg: "border"),
            NvimHighlight(group: "Whitespace", fg: "border"),
            NvimHighlight(group: "EndOfBuffer", fg: "bg"),
            NvimHighlight(group: "ErrorMsg", fg: "red", attrs: "bold = true"),
            NvimHighlight(group: "WarningMsg", fg: "yellow"),
            NvimHighlight(group: "MoreMsg", fg: "green"),
            NvimHighlight(group: "Question", fg: "green"),
            NvimHighlight(group: "ModeMsg", fg: "fg", attrs: "bold = true"),
            NvimHighlight(group: "QuickFixLine", fg: "fg", bg: "elevated", attrs: "bold = true"),
            NvimHighlight(group: "Substitute", fg: "bg", bg: "red"),
            NvimHighlight(group: "Conceal", fg: "border"),
        ]

        // Vim syntax groups.
        groups += [
            NvimHighlight(group: "Comment", fg: "muted"),
            NvimHighlight(group: "Constant", fg: "magenta"),
            NvimHighlight(group: "String", fg: "green"),
            NvimHighlight(group: "Character", fg: "green"),
            NvimHighlight(group: "Number", fg: "yellow"),
            NvimHighlight(group: "Boolean", fg: "magenta"),
            NvimHighlight(group: "Float", fg: "magenta"),
            NvimHighlight(group: "Identifier", fg: "fg"),
            NvimHighlight(group: "Function", fg: "blue"),
            NvimHighlight(group: "Statement", fg: "magenta"),
            NvimHighlight(group: "Conditional", fg: "magenta"),
            NvimHighlight(group: "Repeat", fg: "magenta"),
            NvimHighlight(group: "Label", fg: "magenta"),
            NvimHighlight(group: "Operator", fg: "cyan"),
            NvimHighlight(group: "Keyword", fg: "magenta"),
            NvimHighlight(group: "Exception", fg: "magenta"),
            NvimHighlight(group: "PreProc", fg: "cyan"),
            NvimHighlight(group: "Include", fg: "cyan"),
            NvimHighlight(group: "Define", fg: "cyan"),
            NvimHighlight(group: "Macro", fg: "cyan"),
            NvimHighlight(group: "PreCondit", fg: "cyan"),
            NvimHighlight(group: "StorageClass", fg: "cyan"),
            NvimHighlight(group: "Structure", fg: "cyan"),
            NvimHighlight(group: "Typedef", fg: "cyan"),
            NvimHighlight(group: "Special", fg: "cyan"),
            NvimHighlight(group: "SpecialChar", fg: "cyan"),
            NvimHighlight(group: "Tag", fg: "blue"),
            NvimHighlight(group: "Delimiter", fg: "fg"),
            NvimHighlight(group: "SpecialComment", fg: "muted", attrs: "italic = true"),
            NvimHighlight(group: "Debug", fg: "yellow"),
            NvimHighlight(group: "Underlined", fg: "blue", attrs: "underline = true"),
            NvimHighlight(group: "Ignore", fg: "border"),
            NvimHighlight(group: "Error", fg: "red"),
            NvimHighlight(group: "Todo", fg: "yellow", attrs: "bold = true"),
            NvimHighlight(group: "Type", fg: "cyan"),
        ]

        // Treesitter captures. Neovim links many defaults, but a scheme that
        // paints only the legacy groups leaves these to the old scheme.
        groups += [
            NvimHighlight(group: "@variable", fg: "fg"),
            NvimHighlight(group: "@variable.builtin", fg: "magenta"),
            NvimHighlight(group: "@variable.parameter", fg: "fg"),
            NvimHighlight(group: "@variable.member", fg: "blue"),
            NvimHighlight(group: "@constant", fg: "magenta"),
            NvimHighlight(group: "@constant.builtin", fg: "magenta"),
            NvimHighlight(group: "@module", fg: "blue"),
            NvimHighlight(group: "@string", fg: "green"),
            NvimHighlight(group: "@string.escape", fg: "cyan"),
            NvimHighlight(group: "@string.special", fg: "cyan"),
            NvimHighlight(group: "@character", fg: "green"),
            NvimHighlight(group: "@number", fg: "yellow"),
            NvimHighlight(group: "@boolean", fg: "magenta"),
            NvimHighlight(group: "@function", fg: "blue"),
            NvimHighlight(group: "@function.call", fg: "blue"),
            NvimHighlight(group: "@function.builtin", fg: "cyan"),
            NvimHighlight(group: "@function.macro", fg: "cyan"),
            NvimHighlight(group: "@method", fg: "blue"),
            NvimHighlight(group: "@method.call", fg: "blue"),
            NvimHighlight(group: "@constructor", fg: "cyan"),
            NvimHighlight(group: "@keyword", fg: "magenta"),
            NvimHighlight(group: "@keyword.function", fg: "magenta"),
            NvimHighlight(group: "@keyword.return", fg: "magenta"),
            NvimHighlight(group: "@keyword.operator", fg: "magenta"),
            NvimHighlight(group: "@conditional", fg: "magenta"),
            NvimHighlight(group: "@repeat", fg: "magenta"),
            NvimHighlight(group: "@operator", fg: "cyan"),
            NvimHighlight(group: "@type", fg: "cyan"),
            NvimHighlight(group: "@type.builtin", fg: "cyan"),
            NvimHighlight(group: "@type.qualifier", fg: "cyan"),
            NvimHighlight(group: "@attribute", fg: "cyan"),
            NvimHighlight(group: "@property", fg: "blue"),
            NvimHighlight(group: "@field", fg: "blue"),
            NvimHighlight(group: "@parameter", fg: "fg"),
            NvimHighlight(group: "@namespace", fg: "blue"),
            NvimHighlight(group: "@comment", fg: "muted"),
            NvimHighlight(group: "@comment.error", fg: "red"),
            NvimHighlight(group: "@comment.warning", fg: "yellow"),
            NvimHighlight(group: "@punctuation", fg: "fg"),
            NvimHighlight(group: "@punctuation.bracket", fg: "fg"),
            NvimHighlight(group: "@punctuation.delimiter", fg: "fg"),
            NvimHighlight(group: "@punctuation.special", fg: "cyan"),
            NvimHighlight(group: "@tag", fg: "blue"),
            NvimHighlight(group: "@tag.attribute", fg: "cyan"),
            NvimHighlight(group: "@tag.delimiter", fg: "fg"),
            NvimHighlight(group: "@label", fg: "magenta"),
            NvimHighlight(group: "@markup.heading", fg: "blue", attrs: "bold = true"),
            NvimHighlight(group: "@markup.link", fg: "cyan"),
            NvimHighlight(group: "@markup.raw", fg: "green"),
            NvimHighlight(group: "@markup.list", fg: "magenta"),
        ]

        // Diagnostics: plain text, undercurl, inline virtual text, floats,
        // and signs. The undercurl variants need their own `sp` colour.
        for (name, color) in [
            ("Error", "red"), ("Warn", "yellow"), ("Info", "blue"),
            ("Hint", "cyan"), ("Ok", "green"),
        ] {
            groups.append(NvimHighlight(group: "Diagnostic\(name)", fg: color))
            if name != "Ok" {
                groups.append(NvimHighlight(
                    group: "DiagnosticUnderline\(name)",
                    fg: color,
                    attrs: "sp = p.\(color), undercurl = true"
                ))
            }
            groups.append(NvimHighlight(group: "DiagnosticVirtualText\(name)", fg: color, bg: "surface"))
            groups.append(NvimHighlight(group: "DiagnosticFloating\(name)", fg: color, bg: "surface"))
            groups.append(NvimHighlight(group: "DiagnosticSign\(name)", fg: color))
        }

        // Diff and git signs.
        groups += [
            NvimHighlight(group: "DiffAdd", fg: "green", bg: "surface"),
            NvimHighlight(group: "DiffChange", fg: "yellow", bg: "surface"),
            NvimHighlight(group: "DiffDelete", fg: "red", bg: "surface"),
            NvimHighlight(group: "DiffText", fg: "fg", bg: "elevated", attrs: "bold = true"),
            NvimHighlight(group: "Added", fg: "green"),
            NvimHighlight(group: "Removed", fg: "red"),
            NvimHighlight(group: "Changed", fg: "yellow"),
            NvimHighlight(group: "GitSignsAdd", fg: "green"),
            NvimHighlight(group: "GitSignsChange", fg: "yellow"),
            NvimHighlight(group: "GitSignsDelete", fg: "red"),
            NvimHighlight(group: "MiniDiffSignAdd", fg: "green"),
            NvimHighlight(group: "MiniDiffSignChange", fg: "yellow"),
            NvimHighlight(group: "MiniDiffSignDelete", fg: "red"),
            NvimHighlight(group: "diffAdded", fg: "green"),
            NvimHighlight(group: "diffRemoved", fg: "red"),
            NvimHighlight(group: "diffChanged", fg: "yellow"),
        ]

        // lualine: each mode has an accent for its solid segments; the middle
        // sections sit on the palette's surfaces.
        let modes = [
            ("normal", "blue"), ("insert", "green"), ("visual", "magenta"),
            ("replace", "red"), ("command", "yellow"), ("terminal", "cyan"),
        ]
        for (mode, accent) in modes {
            groups += [
                NvimHighlight(group: "lualine_a_\(mode)", fg: "cursorText", bg: accent, attrs: "bold = true"),
                NvimHighlight(group: "lualine_b_\(mode)", fg: "cursorText", bg: accent),
                NvimHighlight(group: "lualine_c_\(mode)", fg: "muted", bg: "surface"),
                NvimHighlight(group: "lualine_x_\(mode)", fg: "muted", bg: "surface"),
                NvimHighlight(group: "lualine_y_\(mode)", fg: "muted", bg: "elevated"),
                NvimHighlight(group: "lualine_z_\(mode)", fg: "muted", bg: "elevated"),
            ]
        }
        groups += [
            NvimHighlight(group: "lualine_a_inactive", fg: "muted", bg: "surface"),
            NvimHighlight(group: "lualine_b_inactive", fg: "muted", bg: "surface"),
            NvimHighlight(group: "lualine_c_inactive", fg: "muted", bg: "surface"),
            NvimHighlight(group: "lualine_x_inactive", fg: "muted", bg: "surface"),
            NvimHighlight(group: "lualine_y_inactive", fg: "muted", bg: "surface"),
            NvimHighlight(group: "lualine_z_inactive", fg: "muted", bg: "surface"),
        ]

        // neo-tree: the tree window is a panel, so its surface follows the
        // editor's transparency; individual rows carry colour only.
        groups += [
            NvimHighlight(group: "NeoTreeNormal", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "NeoTreeNormalNC", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "NeoTreeDirectoryName", fg: "blue"),
            NvimHighlight(group: "NeoTreeDirectoryIcon", fg: "blue"),
            NvimHighlight(group: "NeoTreeFileName", fg: "fg"),
            NvimHighlight(group: "NeoTreeFileNameOpened", fg: "green"),
            NvimHighlight(group: "NeoTreeFileIcon", fg: "fg"),
            NvimHighlight(group: "NeoTreeRootName", fg: "blue", attrs: "bold = true"),
            NvimHighlight(group: "NeoTreeIndentMarker", fg: "border"),
            NvimHighlight(group: "NeoTreeExpander", fg: "muted"),
            NvimHighlight(group: "NeoTreeCursorLine", bg: "surface", attrs: "bold = true", panel: true),
            NvimHighlight(group: "NeoTreeGitAdded", fg: "green"),
            NvimHighlight(group: "NeoTreeGitModified", fg: "yellow"),
            NvimHighlight(group: "NeoTreeGitDeleted", fg: "red"),
            NvimHighlight(group: "NeoTreeGitUntracked", fg: "cyan"),
            NvimHighlight(group: "NeoTreeGitRenamed", fg: "magenta"),
            NvimHighlight(group: "NeoTreeGitIgnored", fg: "muted"),
            NvimHighlight(group: "NeoTreeSymbolicLinkTarget", fg: "cyan"),
        ]

        // Floating pickers keep a surface so they separate from the editor.
        groups += [
            NvimHighlight(group: "TelescopeNormal", fg: "fg", bg: "surface"),
            NvimHighlight(group: "TelescopeBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "TelescopeTitle", fg: "blue", bg: "surface", attrs: "bold = true"),
            NvimHighlight(group: "TelescopePromptNormal", fg: "fg", bg: "surface"),
            NvimHighlight(group: "TelescopePromptBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "TelescopePromptTitle", fg: "blue", bg: "surface", attrs: "bold = true"),
            NvimHighlight(group: "TelescopeResultsNormal", fg: "fg", bg: "surface"),
            NvimHighlight(group: "TelescopeResultsBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "TelescopeResultsTitle", fg: "blue", bg: "surface", attrs: "bold = true"),
            NvimHighlight(group: "TelescopePreviewNormal", fg: "fg", bg: "surface"),
            NvimHighlight(group: "TelescopePreviewBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "TelescopePreviewTitle", fg: "blue", bg: "surface", attrs: "bold = true"),
            NvimHighlight(group: "TelescopeSelection", fg: "cursorText", bg: "cursor"),
            NvimHighlight(group: "TelescopeSelectionCaret", fg: "cursorText", bg: "cursor"),
            NvimHighlight(group: "TelescopeMatching", fg: "green", attrs: "bold = true"),

            NvimHighlight(group: "SnacksPicker", fg: "fg", bg: "surface"),
            NvimHighlight(group: "SnacksPickerBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "SnacksPickerTitle", fg: "blue", bg: "surface", attrs: "bold = true"),
            NvimHighlight(group: "SnacksPickerListCursorLine", fg: "cursorText", bg: "cursor"),
            NvimHighlight(group: "SnacksPickerMatch", fg: "green", attrs: "bold = true"),
            NvimHighlight(group: "SnacksPickerDir", fg: "muted"),
            NvimHighlight(group: "SnacksPickerFile", fg: "fg"),
            NvimHighlight(group: "SnacksPickerIcon", fg: "blue"),

            // The dashboard is a full-window surface, not a float.
            NvimHighlight(group: "SnacksDashboardHeader", fg: "blue", bg: "bg", panel: true),
            NvimHighlight(group: "SnacksDashboardIcon", fg: "cyan"),
            NvimHighlight(group: "SnacksDashboardKey", fg: "yellow"),
            NvimHighlight(group: "SnacksDashboardDesc", fg: "fg"),
            NvimHighlight(group: "SnacksDashboardFooter", fg: "muted"),
            NvimHighlight(group: "SnacksDashboardTitle", fg: "blue", attrs: "bold = true"),
            NvimHighlight(group: "SnacksDashboardTerminal", fg: "fg"),
            NvimHighlight(group: "SnacksDashboardSpecial", fg: "magenta"),

            NvimHighlight(group: "SnacksNotifierInfo", fg: "blue", bg: "surface"),
            NvimHighlight(group: "SnacksNotifierWarn", fg: "yellow", bg: "surface"),
            NvimHighlight(group: "SnacksNotifierError", fg: "red", bg: "surface"),
            NvimHighlight(group: "SnacksNotifierDebug", fg: "muted", bg: "surface"),
            NvimHighlight(group: "SnacksNotifierTrace", fg: "cyan", bg: "surface"),
        ]

        // noice (command line/popups) and nvim-notify.
        groups += [
            NvimHighlight(group: "NoiceCmdline", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "NoiceCmdlineIcon", fg: "blue"),
            NvimHighlight(group: "NoiceCmdlinePopup", fg: "fg", bg: "surface"),
            NvimHighlight(group: "NoiceCmdlinePopupBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "NoicePopup", fg: "fg", bg: "surface"),
            NvimHighlight(group: "NoicePopupBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "NoiceMini", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "NoiceConfirm", fg: "fg", bg: "surface"),
            NvimHighlight(group: "NoiceConfirmBorder", fg: "border", bg: "surface"),
            NvimHighlight(group: "NotifyINFO", fg: "blue", bg: "surface"),
            NvimHighlight(group: "NotifyWARN", fg: "yellow", bg: "surface"),
            NvimHighlight(group: "NotifyERROR", fg: "red", bg: "surface"),
            NvimHighlight(group: "NotifyDEBUG", fg: "muted", bg: "surface"),
            NvimHighlight(group: "NotifyTRACE", fg: "cyan", bg: "surface"),
        ]

        groups += [
            NvimHighlight(group: "LazyNormal", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "LazyButton", fg: "fg", bg: "elevated"),
            NvimHighlight(group: "LazyButtonActive", fg: "cursorText", bg: "cursor"),
            NvimHighlight(group: "LazyH1", fg: "cursorText", bg: "blue", attrs: "bold = true"),
            NvimHighlight(group: "LazySpecial", fg: "blue"),
            NvimHighlight(group: "MasonNormal", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "MasonHeader", fg: "cursorText", bg: "blue", attrs: "bold = true"),
            NvimHighlight(group: "TroubleNormal", fg: "fg", bg: "surface", panel: true),
            NvimHighlight(group: "TroubleText", fg: "fg"),
            NvimHighlight(group: "DapBreakpoint", fg: "red"),
            NvimHighlight(group: "DapStopped", fg: "yellow"),
            // Context headers sit inline in the buffer: tinted, never a solid
            // block that would hide transparency.
            NvimHighlight(group: "TreesitterContext", bg: "surface", attrs: "bold = true", panel: true),
            NvimHighlight(group: "TreesitterContextLineNumber", fg: "muted"),
            NvimHighlight(group: "CmpItemAbbr", fg: "fg"),
            NvimHighlight(group: "CmpItemAbbrMatch", fg: "green", attrs: "bold = true"),
            NvimHighlight(group: "CmpItemKind", fg: "cyan"),
            NvimHighlight(group: "CmpItemMenu", fg: "muted"),
        ]

        if transparent {
            for index in groups.indices where groups[index].panel {
                groups[index].bg = nil
            }
        }
        return groups
    }

    /// The generated nvim table rows, as template content. Keeping them out of
    /// the template makes the user copy readable while a group added here still
    /// reaches every apply.
    static func nvimHighlightLines(transparent: Bool) -> [String] {
        nvimHighlights(transparent: transparent).map { highlight in
            // Lua identifiers stay bare; `@` captures and dotted names need
            // the bracketed form.
            let key = highlight.group.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
                ? highlight.group
                : "[\"\(highlight.group)\"]"
            var parts: [String] = []
            if let fg = highlight.fg { parts.append("fg = p.\(fg)") }
            if let bg = highlight.bg { parts.append("bg = p.\(bg)") }
            if let attrs = highlight.attrs { parts.append(attrs) }
            return "  \(key) = { \(parts.joined(separator: ", ")) },"
        }
    }

    private static func nvimGroupsTable(name: String, transparent: Bool) -> String {
        let rows = nvimHighlightLines(transparent: transparent).joined(separator: "\n")
        return "local \(name) = {\n\(rows)\n}"
    }

    /// Complete Lua group-table setup. `nvim.lua` is shared between terminals
    /// and Neovide, so when only one host strips backgrounds the choice happens
    /// at runtime on `vim.g.neovide` instead of baking one host's opacity into
    /// the other. When both agree the output stays the single table older
    /// files had, so opaque/transparent goldens are unchanged.
    static func nvimGroupLines(terminalTransparent: Bool, neovideTransparent: Bool) -> String {
        if terminalTransparent == neovideTransparent {
            return nvimGroupsTable(name: "groups", transparent: terminalTransparent)
        }
        let opaque = nvimGroupsTable(name: "opaque_groups", transparent: false)
        let transparent = nvimGroupsTable(name: "transparent_groups", transparent: true)
        let select: String
        if neovideTransparent {
            select = "local groups = vim.g.neovide and transparent_groups or opaque_groups"
        } else {
            select = "local groups = vim.g.neovide and opaque_groups or transparent_groups"
        }
        return "\(opaque)\n\(transparent)\n\(select)"
    }

    static var nvimLinkLines: [String] {
        nvimLinks.map { "  { \"\($0)\", \"\($1)\" }," }
    }

    /// zellij derives none of its UI roles from fg/bg; each role's base and
    /// emphasis are contrast-corrected against its own background.
    static func zellijRoleLines(_ palette: PalettePalette) -> [String] {
        zellijRoleBlocks(palette)
    }

    private static func zellijRoleBlocks(_ palette: PalettePalette) -> [String] {
        let emphasis = Array(palette.ansi[1...4])
        var out: [String] = []
        func role(_ name: String, base: String, background: String, minimum: Double) {
            out.append("        \(name) {")
            out.append("            base \"\(readableHex(base, on: background, minimum: minimum))\"")
            out.append("            background \"\(background)\"")
            for (index, color) in emphasis.enumerated() {
                out.append("            emphasis_\(index) \"\(readableHex(color, on: background, minimum: 4.5))\"")
            }
            out.append("        }")
        }
        role("text_unselected", base: palette.foreground, background: palette.background, minimum: 4.5)
        role("text_selected", base: palette.cursorText, background: palette.cursor, minimum: 4.5)
        role("ribbon_unselected", base: palette.muted, background: palette.surface, minimum: 4.5)
        role("ribbon_selected", base: palette.cursorText, background: palette.cursor, minimum: 4.5)
        role("frame_unselected", base: palette.muted, background: palette.background, minimum: 3)
        role("frame_selected", base: palette.cursor, background: palette.background, minimum: 3)
        role("frame_highlight", base: palette.cursorText, background: palette.cursor, minimum: 3)
        role("exit_code_success", base: palette.background, background: palette.ansi[2], minimum: 4.5)
        role("exit_code_error", base: palette.background, background: palette.ansi[1], minimum: 4.5)
        return out
    }

}

// MARK: - Staleness

/// Generated files an older build left wrong. Launch repairs them once, quietly,
/// so an upgrading user's Neovim stops failing on `#` comments in Lua.
public enum ThemingStaleness {
    public static func reasons(
        themeID: String,
        themeDir: URL,
        home: String? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        var reasons: [String] = []
        let paletteJSON = themeDir.appendingPathComponent(ThemingRenderer.paletteJSONName)
        if !themeID.isEmpty,
           let data = fileManager.contents(atPath: paletteJSON.path),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            // A palette.json without theme_id predates the id fix, so the files
            // were generated from an unresolvable display name (Default Dark).
            if let written = object["theme_id"] as? String, written != themeID {
                reasons.append("palette.json theme id '\(written)' does not match '\(themeID)'")
            } else if object["theme_id"] == nil {
                reasons.append("palette.json predates theme ids")
            }
        }
        for target in [ThemingTarget.nvim, .zellij] {
            let url = themeDir.appendingPathComponent(target.fileName)
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  text.first(where: { !$0.isWhitespace }) == "#" else { continue }
            reasons.append("\(target.fileName) still starts with #")
        }
        // 2.20.2 wrote a shell into zellij's managed block. Only a leftover
        // inside Palette's block needs repair; a user's own line is untouched.
        if let home {
            let zellij = URL(fileURLWithPath: home + "/.config/zellij/config.kdl")
            if let text = try? String(contentsOf: zellij, encoding: .utf8),
               let block = managedBlock(in: text, start: "// >>> palette theme >>>", end: "// <<< palette theme <<<"),
               block.contains("default_shell") {
                reasons.append("zellij config still sets default_shell")
            }
        }
        return reasons
    }

    private static func managedBlock(in text: String, start: String, end: String) -> Substring? {
        guard let begin = text.range(of: start),
              let finish = text.range(of: end, range: begin.upperBound..<text.endIndex) else {
            return nil
        }
        return text[begin.lowerBound..<finish.upperBound]
    }
}

// MARK: - Colour math

extension RGBA {
    public var saturation: Double {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        guard maximum > 0 else { return 0 }
        return (maximum - minimum) / maximum
    }

    /// colorsys.rgb_to_hls.
    var hls: (hue: Double, lightness: Double, saturation: Double) {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let lightness = (maximum + minimum) / 2
        guard maximum != minimum else { return (0, lightness, 0) }
        let delta = maximum - minimum
        let saturation = lightness <= 0.5 ? delta / (maximum + minimum) : delta / (2 - maximum - minimum)
        let redPart = (maximum - red) / delta
        let greenPart = (maximum - green) / delta
        let bluePart = (maximum - blue) / delta
        var hue: Double
        if red == maximum {
            hue = bluePart - greenPart
        } else if green == maximum {
            hue = 2 + redPart - bluePart
        } else {
            hue = 4 + greenPart - redPart
        }
        hue = (hue / 6).truncatingRemainder(dividingBy: 1)
        if hue < 0 { hue += 1 }
        return (hue, lightness, saturation)
    }

    /// colorsys.rgb_to_hsv.
    var hsv: (hue: Double, saturation: Double, value: Double) {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let saturation = maximum == 0 ? 0 : delta / maximum
        guard delta != 0 else { return (0, saturation, maximum) }
        let redPart = (maximum - red) / delta
        let greenPart = (maximum - green) / delta
        let bluePart = (maximum - blue) / delta
        var hue: Double
        if red == maximum {
            hue = bluePart - greenPart
        } else if green == maximum {
            hue = 2 + redPart - bluePart
        } else {
            hue = 4 + greenPart - redPart
        }
        hue = (hue / 6).truncatingRemainder(dividingBy: 1)
        if hue < 0 { hue += 1 }
        return (hue, saturation, maximum)
    }

    func mixed(with other: RGBA, amount: Double) -> RGBA {
        let amount = min(1, max(0, amount))
        return RGBA(
            red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount,
            alpha: alpha + (other.alpha - alpha) * amount
        )
    }
}
