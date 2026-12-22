import AppKit
import Combine
import CoreText
import Foundation
import PaletteCore
import PalettePlatform

@MainActor
public final class ThemeManager: ObservableObject {
    @Published public private(set) var theme: Theme
    @Published public private(set) var diagnostics: [Diagnostic] = []
    @Published public private(set) var overrideName: String?
    /// The theme being loaded, once that has taken longer than 100 ms, so a
    /// visible UI can say "Applying theme…" instead of looking stuck.
    @Published public private(set) var applyingTheme: String?
    /// Called the same way as `applyingTheme`, for surfaces without a binding.
    public var onSlowApply: ((String) -> Void)?

    public let paths: PalettePaths
    public var selection: ThemeSelection
    public var typography = TypographyConfig()
    public var searchPlaceholder = ""
    public var onChange: ((Theme) -> Void)?
    /// Injected so a test can change the system appearance without touching
    /// the machine's setting.
    var appearanceIsDark: () -> Bool = { ThemeManager.systemAppearanceIsDark }

    private let store: PaletteStore?
    private var applyTask: Task<Void, Never>?
    private var slowApplyTask: Task<Void, Never>?
    private var generation = 0
    /// Colours with no theme file of their own, set by a wallpaper-backed apply.
    private var derivedTheme: Theme?

    public init(paths: PalettePaths, selection: ThemeSelection, store: PaletteStore?) {
        self.paths = paths
        self.selection = selection
        self.store = store
        let appearanceDark = ThemeManager.systemAppearanceIsDark
        let fallback = appearanceDark ? Theme.defaultDark : Theme.defaultLight
        let name: String
        switch selection.mode {
        case .dark: name = selection.dark
        case .light: name = selection.light
        case .auto: name = appearanceDark ? selection.dark : selection.light
        }
        let result = ThemeLoader.load(name: name, themesDirectory: paths.themesDir, fallback: fallback)
        self.theme = result.theme
        self.diagnostics = result.diagnostics
        // Register the font-change observer on the main thread before first use.
        _ = ThemeFontCatalog.shared
    }

    /// The file id of the theme on screen, not its display name: `.auto` and a
    /// live preview resolve to the id a config write or another app can load.
    public var currentThemeID: String {
        let reference: String
        if let overrideName {
            reference = overrideName
        } else {
            switch selection.mode {
            case .dark: reference = selection.dark
            case .light: reference = selection.light
            case .auto: reference = appearanceIsDark() ? selection.dark : selection.light
            }
        }
        return ThemeLoader.themeID(for: reference, themesDirectory: paths.themesDir) ?? reference
    }

    public func restore() async {
        guard let store else { return }
        // Older builds used this meta key for a preview. The `/theme` pick is
        // persisted into config now, so drop the stale key and leave config as
        // the only source of truth.
        if (try? await store.metaValue("theme.override")) != nil {
            overrideName = nil
            try? await store.setMeta("theme.override", value: nil)
        }
    }

    /// Applies a picked theme. `completion` runs after the load finishes, on
    /// the main actor, so a caller that needs the resolved appearance (the
    /// `/theme` config write) does not have to load the theme twice.
    public func select(_ name: String, completion: ((Theme) -> Void)? = nil) {
        derivedTheme = nil
        overrideName = name
        apply(completion: completion)
    }

    /// Shows a palette with no theme file (a wallpaper extraction) until the
    /// next real theme pick replaces it.
    public func applyPalette(_ palette: PalettePalette) {
        derivedTheme = Theme(palette: palette)
        apply()
    }

    public var hasDerivedPalette: Bool { derivedTheme != nil }

    public func resetToConfig() {
        derivedTheme = nil
        overrideName = nil
        apply()
    }

    /// A config save is authoritative: a live `/theme` pick must not shadow it.
    public func updateSelection(_ selection: ThemeSelection) {
        let changed = selection != self.selection
        self.selection = selection
        if changed {
            derivedTheme = nil
        }
        if changed, overrideName != nil {
            resetToConfig()
        } else {
            apply()
        }
    }

    public func reload() {
        apply()
    }

    public func systemAppearanceChanged() {
        guard selection.mode == .auto else { return }
        // A pick the config also selects is no longer an override; clearing it
        // lets Auto follow the system again instead of staying pinned.
        reconcileOverride()
        guard overrideName == nil else { return }
        apply()
    }

    private func reconcileOverride() {
        guard let overrideName else { return }
        let reference: String
        switch selection.mode {
        case .dark: reference = selection.dark
        case .light: reference = selection.light
        case .auto: reference = appearanceIsDark() ? selection.dark : selection.light
        }
        let referenceID = ThemeLoader.themeID(for: reference, themesDirectory: paths.themesDir) ?? reference
        let overrideID = ThemeLoader.themeID(for: overrideName, themesDirectory: paths.themesDir) ?? overrideName
        if referenceID == overrideID {
            self.overrideName = nil
        }
    }

    /// Parsing runs off the main actor; the resolved theme is applied back on
    /// it. A newer call wins over an older one that finishes late, so typing in
    /// a typography field cannot apply themes out of order.
    private func apply(completion: ((Theme) -> Void)? = nil) {
        if let derivedTheme {
            applyTask?.cancel()
            slowApplyTask?.cancel()
            generation += 1
            applyingTheme = nil
            finish(
                ThemeLoadResult(theme: derivedTheme, diagnostics: []),
                typography: typography,
                placeholder: searchPlaceholder,
                completion: completion,
                uiFontInstalled: typography.uiFamily.isEmpty
                    || ThemeFontCatalog.shared.cachedContains(typography.uiFamily),
                monoFontInstalled: typography.monoFamily.isEmpty
                    || ThemeFontCatalog.shared.cachedContains(typography.monoFamily)
            )
            return
        }
        let appearanceDark = appearanceIsDark()
        let name: String
        if let overrideName {
            name = overrideName
        } else {
            switch selection.mode {
            case .dark: name = selection.dark
            case .light: name = selection.light
            case .auto: name = appearanceDark ? selection.dark : selection.light
            }
        }
        let fallback = appearanceDark ? Theme.defaultDark : Theme.defaultLight
        let directory = paths.themesDir
        let typography = self.typography
        let placeholder = searchPlaceholder
        generation += 1
        let token = generation
        applyTask?.cancel()
        slowApplyTask?.cancel()
        applyTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                () -> (ThemeLoadResult, Bool, Bool) in
                let result = ThemeLoader.load(name: name, themesDirectory: directory, fallback: fallback)
                let uiInstalled = typography.uiFamily.isEmpty
                    ? true
                    : ThemeFontCatalog.shared.contains(typography.uiFamily)
                let monoInstalled = typography.monoFamily.isEmpty
                    ? true
                    : ThemeFontCatalog.shared.contains(typography.monoFamily)
                return (result, uiInstalled, monoInstalled)
            }.value
            guard !Task.isCancelled, let self, token == self.generation else { return }
            self.slowApplyTask?.cancel()
            self.slowApplyTask = nil
            self.applyingTheme = nil
            self.finish(
                loaded.0,
                typography: typography,
                placeholder: placeholder,
                completion: completion,
                uiFontInstalled: loaded.1,
                monoFontInstalled: loaded.2
            )
        }
        slowApplyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let self, token == self.generation else { return }
            self.applyingTheme = name
            self.onSlowApply?(name)
        }
    }

    private func finish(
        _ result: ThemeLoadResult,
        typography: TypographyConfig,
        placeholder: String,
        completion: ((Theme) -> Void)?,
        uiFontInstalled: Bool = true,
        monoFontInstalled: Bool = true
    ) {
        var resolved = result.theme
        var diagnostics = result.diagnostics
        if !typography.uiFamily.isEmpty {
            resolved.typography.family = typography.uiFamily
            if !uiFontInstalled {
                diagnostics.append(Diagnostic(.warning, "Font '\(typography.uiFamily)' is not installed; using the system font.", source: "theme"))
            }
        }
        if !typography.monoFamily.isEmpty {
            resolved.typography.mono = typography.monoFamily
            if !monoFontInstalled {
                diagnostics.append(Diagnostic(.warning, "Mono font '\(typography.monoFamily)' is not installed; using the system font.", source: "theme"))
            }
        }
        if !placeholder.isEmpty {
            resolved.search.placeholder = placeholder
        }
        if typography.uiSize > 0 {
            resolved.typography.size = typography.uiSize
            resolved.typography.subtitleSize = max(9, typography.uiSize - 2)
        }
        if typography.monoSize > 0 {
            resolved.typography.monoSize = typography.monoSize
        }
        if typography.previewSize > 0 {
            resolved.typography.previewSize = typography.previewSize
        }
        theme = resolved
        self.diagnostics = diagnostics
        // The config already names this theme, so the pick needs no override.
        reconcileOverride()
        // The status-bar and main menus have no palette, so AppKit only gets the
        // theme's light/dark. Panels keep their own per-window appearance.
        NSApp.appearance = NSAppearance(named: resolved.appearance == "light" ? .aqua : .darkAqua)
        for diagnostic in diagnostics where diagnostic.level != .info {
            Log.shared.warn(diagnostic.message, source: "theme")
        }
        onChange?(theme)
        completion?(theme)
    }

    /// `apply()` pins `NSApp.appearance` to the theme, so the system pref has to
    /// be read directly or auto mode would freeze on the last applied theme.
    private static var systemAppearanceIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?.lowercased() == "dark"
    }
}

/// Off-main installed-font check shared by every theme apply. CoreText's family
/// list is read once, cached, and invalidated by the system font-change
/// notification; an ordinary apply only checks the cached answer.
final class ThemeFontCatalog: NSObject, @unchecked Sendable {
    static let shared = ThemeFontCatalog()

    private let lock = NSLock()
    private var families: Set<String>?
    private var checks: [String: Bool] = [:]
    private var generation = 0

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(fontsChanged),
            name: Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String),
            object: nil
        )
    }

    @objc private func fontsChanged() {
        lock.lock()
        generation += 1
        families = nil
        checks.removeAll()
        lock.unlock()
    }

    /// Use from background tasks only: the first call enumerates font families.
    func contains(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != "System", name != "SF Pro Text" else { return true }
        lock.lock()
        if let cached = checks[name] {
            lock.unlock()
            return cached
        }
        let token = generation
        lock.unlock()

        let loaded = loadFamilies(token: token)
        let font = CTFontCreateWithName(name as CFString, 14, nil)
        let family = CTFontCopyFamilyName(font) as String
        let postscript = CTFontCopyPostScriptName(font) as String
        let installed = loaded.contains(name)
            || family.caseInsensitiveCompare(name) == .orderedSame
            || postscript.caseInsensitiveCompare(name) == .orderedSame

        lock.lock()
        if token == generation { checks[name] = installed }
        lock.unlock()
        return installed
    }

    /// Sync cache-only lookup for the derived-palette path. Unknown names are
    /// treated as installed instead of enumerating fonts on the main actor.
    func cachedContains(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != "System", name != "SF Pro Text" else { return true }
        lock.lock()
        defer { lock.unlock() }
        return checks[name] ?? true
    }

    private func loadFamilies(token: Int) -> Set<String> {
        lock.lock()
        if let families {
            lock.unlock()
            return families
        }
        lock.unlock()
        let names = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        let loaded = Set(names)
        lock.lock()
        if token == generation, families == nil {
            families = loaded
        }
        let result = families ?? loaded
        lock.unlock()
        return result
    }
}
