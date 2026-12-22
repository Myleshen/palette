import AppKit
import Combine
import PaletteCore
import PalettePlatform
import SwiftUI

/// The effective alphas the deck draws its labels with. The catalogue repair
/// only guarantees 4.5:1 at full opacity, so secondary text is never dimmed:
/// anything on a picture gets a solid scrim instead.
enum ThemeDeckInk {
    static let labelAlpha: Double = 1
    static func label(_ color: Color) -> Color { color.opacity(labelAlpha) }
    /// `elevated` layered over the deck background.
    static let fieldFill: Double = 0.65
    static let chipFill: Double = 0.6
    /// The bar a colour card's labels sit on, over its palette gradient. Solid:
    /// the theme's own fg/accent pairs are only guaranteed against its bg.
    static let cardScrim: Double = 1
    /// Black label bar over a wallpaper card or preview image.
    static let wallpaperScrim: Double = 0.72
    /// The section/video/counter line on that bar.
    static let wallpaperSecondary: Double = 0.75
    /// The preview-wallpaper counter.
    static let wallpaperCounter: Double = 0.7
}

/// Count bounds for the gallery's in-memory caches. Pictures and parsed
/// themes are large; a long browsing session must not keep every one alive.
enum ThemeGalleryCachePolicy {
    static let paletteLimit = 120
    static let thumbnailLimit = 80
    static let previewThemeLimit = 80
    static let vividLimit = 80

    static func trim(_ order: inout [String], limit: Int, evict: (String) -> Void) {
        while order.count > max(0, limit) {
            evict(order.removeFirst())
        }
    }
}

/// The gallery shows both halves of an apply: what happened, and whether it
/// failed, so an error is red instead of looking like success.
struct ThemeGalleryApplyOutcome: Sendable {
    var message: String
    var failed: Bool
}

/// The gallery draws from this. Palettes and thumbnails arrive one card at a
/// time from a background parse, so a flip only reads a dictionary.
@MainActor
final class ThemeGalleryModel: ObservableObject {
    @Published var deck: ThemeCardDeck
    @Published var palettes: [String: ThemeCardPalette] = [:]
    @Published var thumbnails: [String: NSImage] = [:]
    @Published var wallpaperImage: NSImage?
    @Published var wallpaperUnavailable = false
    /// The focused full-screen preview. The fan keeps its selection, so
    /// collapsing returns to the card that was in front.
    @Published var previewing = false
    /// Full themes from the same off-main parse as the palettes, so the
    /// launcher mock inside the preview uses the card's real typography.
    @Published var previewThemes: [String: Theme] = [:]
    @Published var status: String?
    @Published var statusFailed = false
    @Published var applying = false
    /// Bumped on every show so the view can re-deal the hand.
    @Published var dealID = 0
    /// Bumped on every apply so the chosen card can rise before the status.
    @Published var celebration = 0
    /// The layout of the screen the deck opened on: frame, card size, arc and
    /// reach. Rebuilt on every show and every display change.
    @Published var layout = ThemeGalleryLayout.metrics(
        in: NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
    )
    /// Script hook: freeze the deal at a progress so a snapshot can catch the
    /// hand mid-open.
    @Published var dealOverride: Double?
    /// Dismiss animates the hand back out before the panel orders off.
    @Published var closing = false
    /// The user's saved palette source, refreshed on every config reload so a
    /// source flip re-enables theme cards while the deck is open.
    @Published var paletteSource: ThemingSource = .theme
    /// True while the header's source control is applying; the control is
    /// disabled and a second press is ignored.
    @Published var switchingSource = false
    /// The wallpaper card waiting for the user to pick a variant. Nil means no
    /// chooser; a fresh value always starts on Faithful.
    @Published var choosingCard: ThemeCard?
    @Published var choice = WallpaperChoice()
    /// Both variants per wallpaper card, and the current desktop picture's
    /// pair. `palettes` stays Faithful so the card dots never change.
    @Published var vividPalettes: [String: ThemeCardPalette] = [:]
    @Published var wallpaperPalettes: [WallpaperVariant: ThemeCardPalette] = [:]

    init(deck: ThemeCardDeck = ThemeCardDeck()) {
        self.deck = deck
    }

    /// Why the card in front refuses Apply, nil when it can apply. Derived from
    /// the live source and card kind, so it stays true while the state holds
    /// instead of being a status message another action can overwrite.
    var blockedApplyReason: String? {
        guard deck.count > 0 else { return nil }
        return ThemingSourceGuard.blockedReason(source: paletteSource, target: deck.current.target)
    }

    /// Pressing Apply on a refused card shows the hint and nothing else: no
    /// apply starts and no celebration fires. Returns whether it was refused.
    @discardableResult
    func showApplyRefusal() -> Bool {
        guard let reason = blockedApplyReason else { return false }
        status = reason
        statusFailed = false
        return true
    }

    func palette(for card: ThemeCard) -> ThemeCardPalette? {
        palettes[card.cacheKey]
    }

    func thumbnail(for card: ThemeCard) -> NSImage? {
        guard let path = card.wallpaperPath else { return wallpaperImage }
        return thumbnails[path]
    }

    func previewTheme(for card: ThemeCard, fallback: Theme) -> Theme {
        previewThemes[card.cacheKey] ?? fallback
    }

    /// The chooser's two palettes for one wallpaper card. The desktop card
    /// carries its own pair; a file card's Vivid palette is extracted from the
    /// same thumbnail its dots use.
    func variantPalettes(for card: ThemeCard) -> [WallpaperVariant: ThemeCardPalette] {
        guard card.isWallpaper else { return [:] }
        if case .wallpaper = card.kind { return wallpaperPalettes }
        var pair: [WallpaperVariant: ThemeCardPalette] = [:]
        if let faithful = palettes[card.cacheKey] { pair[.faithful] = faithful }
        if let vivid = vividPalettes[card.cacheKey] { pair[.vivid] = vivid }
        return pair
    }

    func showAll() {
        deck.query = ""
        deck.favouritesOnly = false
    }
}

/// The fanned hand of theme and wallpaper cards: one large card at the front,
/// its neighbours angled behind it, driven entirely from the keyboard. It is a
/// non-tracking panel like the status menu, so the app never activates and
/// global hotkeys keep working.
@MainActor
final class ThemeGalleryWindowController: NSWindowController {
    private let model: ThemeGalleryModel
    private let themeManager: ThemeManager
    private let themesDirectory: URL
    private var wallpaperDirectory: URL?
    private let favourites: ThemeCardFavourites
    private let applyTarget: (ThemeCardTarget, WallpaperVariant) async -> ThemeGalleryApplyOutcome
    private let loadWallpaper: () async -> (NSImage?, [WallpaperVariant: ThemeCardPalette])
    /// The deck's source control: flips `[theming] source` and applies the
    /// matching palette without closing.
    private let switchSource: (ThemingSource) async -> ThemeGalleryApplyOutcome
    /// Read at apply time so the guard sees the source the user last saved.
    private let paletteSource: @MainActor () -> ThemingSource

    private var hostingView: NSHostingView<ThemeGalleryView>!
    private let backdrop = NSVisualEffectView()
    private let solid = NSView()
    private var clickMonitors: [Any] = []
    private var appearanceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var themeCancellable: AnyCancellable?
    private var catalog: ThemeBrowserCatalog?
    private var catalogTask: Task<Void, Never>?
    private var wallpapers: [WallpaperFile] = []
    private var loadingPalettes: Set<String> = []
    private var loadingThumbnails: Set<String> = []
    /// Pictures that cannot be decoded; they count as settled so a broken file
    /// never holds the "thumbnails ready" flag.
    private var failedThumbnails: Set<String> = []
    private var thumbnailBatchStart: DispatchTime?
    private var loadingWallpaperPalettes: Set<String> = []
    private var wallpaperLoading = false
    private var wallpaperLoaded = false
    private var lastScrollTime: TimeInterval = 0
    /// Bumped on close/reconfigure so loads that finish late cannot write into
    /// a newer open or a cleared cache.
    private var loadGeneration = 0
    private var paletteOrder: [String] = []
    private var thumbnailOrder: [String] = []
    private var previewThemeOrder: [String] = []
    private var vividOrder: [String] = []

    init(
        themeManager: ThemeManager,
        themesDirectory: URL,
        wallpaperDirectory: URL?,
        favourites: ThemeCardFavourites = ThemeCardFavourites(),
        apply: @escaping (ThemeCardTarget, WallpaperVariant) async -> ThemeGalleryApplyOutcome,
        wallpaper: @escaping () async -> (NSImage?, [WallpaperVariant: ThemeCardPalette]),
        paletteSource: @escaping @MainActor () -> ThemingSource,
        setSource: @escaping (ThemingSource) async -> ThemeGalleryApplyOutcome
    ) {
        self.model = ThemeGalleryModel()
        self.themeManager = themeManager
        self.themesDirectory = themesDirectory
        self.wallpaperDirectory = wallpaperDirectory
        self.favourites = favourites
        self.applyTarget = apply
        self.loadWallpaper = wallpaper
        self.paletteSource = paletteSource
        self.switchSource = setSource

        let panel = ThemeGalleryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        super.init(window: panel)

        let view = ThemeGalleryView(
            model: model,
            themeManager: themeManager,
            applyCurrent: { [weak self] in self?.applyCurrent() },
            selectRelative: { [weak self] in self?.select(relative: $0) },
            toggleFavouritesView: { [weak self] in self?.toggleFavouritesView() },
            toggleFavourite: { [weak self] in self?.toggleFavourite() },
            showAll: { [weak self] in self?.showAll() },
            setSource: { [weak self] source in self?.setPaletteSource(source) },
            chooseVariant: { [weak self] variant in self?.applyChoice(variant) },
            cancelChoice: { [weak self] in self?.cancelChoice() },
            close: { [weak self] in self?.hide() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hostingView = hosting

        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 16
        backdrop.layer?.masksToBounds = true

        solid.wantsLayer = true
        solid.layer?.cornerRadius = 16
        solid.layer?.masksToBounds = true

        panel.contentView = backdrop
        backdrop.addSubview(solid)
        backdrop.addSubview(hosting)
        panel.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
        panel.onScroll = { [weak self] delta in self?.scroll(delta) }

        appearanceObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateAppearance() }
        }
        // Replugging a monitor or changing a display's resolution must not
        // leave a hand sized for the old frame.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOpen else { return }
                self.relayout()
                self.loadVisibleCards()
            }
        }
        themeCancellable = themeManager.$theme.sink { [weak self] _ in
            Task { @MainActor in self?.updateAppearance() }
        }
        model.deck.favourites = favourites.keys
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        catalogTask?.cancel()
        for observer in [appearanceObserver, screenObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var isOpen: Bool { window?.isVisible == true }

    // MARK: - Catalogue

    /// catalogue headers and the wallpaper folder, read once at launch so the first
    /// hotkey press is instant. No TOML body is parsed here; palettes and
    /// thumbnails load for the cards the fan shows.
    func preload() {
        guard catalog == nil, catalogTask == nil else { return }
        let directory = themesDirectory
        let wallpaperPath = wallpaperDirectory
        catalogTask = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) {
                let clock = ContinuousClock()
                var catalog: ThemeBrowserCatalog?
                var wallpapers: [WallpaperFile] = []
                let elapsed = clock.measure {
                    catalog = ThemeBrowserCatalog(themes: ThemeLoader.catalog(themesDirectory: directory))
                    wallpapers = WallpaperLibrary.files(in: wallpaperPath)
                }
                return (catalog, wallpapers, elapsed)
            }.value
            guard let self, let catalog = built.0 else { return }
            self.catalog = catalog
            self.wallpapers = built.1
            self.catalogTask = nil
            self.rebuildDeck(keepSelection: false)
            Log.shared.info(
                "Theme cards catalogue: \(catalog.count) cards + \(built.1.count) wallpapers "
                    + "in \(Self.milliseconds(built.2)) ms",
                source: "theme"
            )
            if self.isOpen {
                self.loadVisibleCards()
            }
        }
    }

    /// A config reload can point the cards at a different folder. Rescan now
    /// instead of waiting for the next launch. The same reload carries the
    /// palette source, so sync that before the folder comparison returns.
    func updateWallpaperDirectory(_ url: URL?) {
        model.paletteSource = paletteSource()
        guard url != wallpaperDirectory else { return }
        wallpaperDirectory = url
        wallpapers = []
        clearCaches()
        guard catalog != nil else { return }
        // Drop the old folder's cards now; an empty new folder has nothing to
        // compare against, so waiting for the rescan would keep them.
        rebuildDeck(keepSelection: false)
        refreshWallpapers()
    }

    /// A folder can gain files between opens; rescan and only rebuild when the
    /// list actually changed, so an open hand does not jump for nothing.
    private func refreshWallpapers() {
        guard catalog != nil else { return }
        let directory = wallpaperDirectory
        Task { [weak self] in
            let files = await Task.detached(priority: .utility) {
                WallpaperLibrary.files(in: directory)
            }.value
            guard let self, files != self.wallpapers else { return }
            self.wallpapers = files
            self.rebuildDeck(keepSelection: true)
            if self.isOpen { self.loadVisibleCards() }
        }
    }

    private var currentDesktopURL: URL? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        return NSWorkspace.shared.desktopImageURL(for: screen)
    }

    private func rebuildDeck(keepSelection: Bool) {
        guard let catalog else { return }
        let desktop = currentDesktopURL
        let selectedKey = keepSelection ? model.deck.current.cacheKey : nil
        var deck = ThemeCardDeck(
            catalog: catalog,
            currentTheme: themeManager.currentThemeID,
            wallpapers: wallpapers.map(\.url),
            currentDesktop: desktop,
            mode: model.deck.mode
        )
        deck.favourites = favourites.keys
        deck.currentDesktopPath = desktop?.standardizedFileURL.path
        if let selectedKey, let index = deck.visible.firstIndex(where: { $0.cacheKey == selectedKey }) {
            deck.selected = index
        }
        model.deck = deck
    }

    // MARK: - Presentation

    /// Script-only visible-frame override, so the wide deck can be rendered
    /// for a display size the harness machine does not have.
    private var scriptedVisibleFrame: NSRect?

    /// The pointer's screen, resolved now — never a remembered one.
    private func deckMetrics() -> ThemeDeckMetrics? {
        if let scriptedVisibleFrame { return ThemeGalleryLayout.metrics(in: scriptedVisibleFrame) }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let fallback = screens.firstIndex(where: { $0 == NSScreen.main }) ?? 0
        let index = ThemeGalleryLayout.screenIndex(
            for: NSEvent.mouseLocation,
            screens: screens.map(\.frame),
            fallback: fallback
        )
        let chosen = index ?? fallback
        guard screens.indices.contains(chosen) else { return nil }
        return ThemeGalleryLayout.metrics(in: screens[chosen].visibleFrame)
    }

    /// Sizes the open panel to the display under the pointer and hands the same
    /// numbers to the view. Called on show and on every display change.
    private func relayout() {
        guard let window, let metrics = deckMetrics() else { return }
        model.layout = metrics
        window.setFrame(metrics.frame, display: true)
        layoutContent()
    }

    func show(mode: ThemeCardMode? = nil) {
        preload()
        if let mode { model.deck.mode = mode }
        model.showAll()
        model.previewing = false
        refreshWallpapers()
        if catalog != nil {
            rebuildDeck(keepSelection: false)
        }
        model.dealID += 1
        model.status = nil
        model.statusFailed = false
        model.applying = false
        model.choosingCard = nil
        model.choice = WallpaperChoice()
        model.wallpaperUnavailable = false
        model.paletteSource = paletteSource()
        updateAppearance()
        installClickMonitors()
        guard let window else { return }
        model.dealOverride = nil
        model.closing = false
        relayout()
        loadVisibleCards()
        if WindowPresentation.isScripted {
            // A scripted run must leave focus alone; the panel still renders.
            window.orderFront(nil)
            Log.shared.info(
                "Script mode: theme cards shown without activation (appActive=\(NSApp.isActive))",
                source: "app"
            )
        } else {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
        // Leave the window as first responder so arrow keys and typing reach
        // the panel instead of SwiftUI's focus system.
        window.makeFirstResponder(nil)
        Log.shared.info(
            "Theme cards showing \(model.deck.count) \(model.deck.mode.title.lowercased()) "
                + "at \(model.deck.current.displayName) (\(wallpapers.count) wallpapers)",
            source: "app"
        )
    }

    func hide() {
        model.previewing = false
        model.choosingCard = nil
        removeClickMonitors()
        guard let window else { return }
        guard !model.closing else { return }
        // Close by reversing the deal, then order the panel off; a scripted
        // snapshot run has no user watching the animation.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !WindowPresentation.isScripted else {
            window.orderOut(nil)
            clearCaches()
            return
        }
        model.closing = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, self.model.closing else { return }
            self.model.closing = false
            self.window?.orderOut(nil)
            self.clearCaches()
        }
    }

    /// Drops decoded pictures and parsed themes when the deck closes, and
    /// invalidates any in-flight load so it cannot repopulate the cache.
    private func clearCaches() {
        loadGeneration += 1
        loadingPalettes.removeAll()
        loadingThumbnails.removeAll()
        loadingWallpaperPalettes.removeAll()
        failedThumbnails.removeAll()
        paletteOrder.removeAll()
        thumbnailOrder.removeAll()
        previewThemeOrder.removeAll()
        vividOrder.removeAll()
        model.palettes.removeAll()
        model.thumbnails.removeAll()
        model.previewThemes.removeAll()
        model.vividPalettes.removeAll()
        model.wallpaperPalettes.removeAll()
        model.wallpaperImage = nil
        model.wallpaperUnavailable = false
        wallpaperLoading = false
        wallpaperLoaded = false
        thumbnailBatchStart = nil
    }

    private func storePalette(_ palette: ThemeCardPalette, for key: String) {
        if model.palettes[key] == nil { paletteOrder.append(key) }
        model.palettes[key] = palette
        ThemeGalleryCachePolicy.trim(&paletteOrder, limit: ThemeGalleryCachePolicy.paletteLimit) {
            self.model.palettes.removeValue(forKey: $0)
        }
    }

    private func storePreviewTheme(_ theme: Theme, for key: String) {
        if model.previewThemes[key] == nil { previewThemeOrder.append(key) }
        model.previewThemes[key] = theme
        ThemeGalleryCachePolicy.trim(&previewThemeOrder, limit: ThemeGalleryCachePolicy.previewThemeLimit) {
            self.model.previewThemes.removeValue(forKey: $0)
        }
    }

    private func storeThumbnail(_ image: NSImage, for path: String) {
        if model.thumbnails[path] == nil { thumbnailOrder.append(path) }
        model.thumbnails[path] = image
        ThemeGalleryCachePolicy.trim(&thumbnailOrder, limit: ThemeGalleryCachePolicy.thumbnailLimit) {
            self.model.thumbnails.removeValue(forKey: $0)
        }
    }

    private func storeVividPalette(_ palette: ThemeCardPalette, for key: String) {
        if model.vividPalettes[key] == nil { vividOrder.append(key) }
        model.vividPalettes[key] = palette
        ThemeGalleryCachePolicy.trim(&vividOrder, limit: ThemeGalleryCachePolicy.vividLimit) {
            self.model.vividPalettes.removeValue(forKey: $0)
        }
    }

    func toggle() {
        if isOpen { hide() } else { show() }
    }

    // MARK: - Movement

    private func select(relative: Int) {
        guard relative != 0 else {
            applyCurrent()
            return
        }
        move(relative)
    }

    private func move(_ delta: Int) {
        let start = DispatchTime.now()
        model.deck.move(by: delta)
        finishMove(start)
    }

    private func moveToFirst() {
        let start = DispatchTime.now()
        model.deck.jumpToFirst()
        finishMove(start)
    }

    private func moveToLast() {
        let start = DispatchTime.now()
        model.deck.jumpToLast()
        finishMove(start)
    }

    /// Deck movement and the palette lookup are synchronous; only a cache miss
    /// schedules a background parse. This is the number to keep small.
    private func finishMove(_ start: DispatchTime) {
        loadVisibleCards()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        let cached = model.palette(for: model.deck.current) != nil
            || model.thumbnail(for: model.deck.current) != nil
        let stage = model.previewing ? "preview flip" : "flip"
        Log.shared.info(
            "Theme cards \(stage) → \(model.deck.current.displayName) "
                + "(\(elapsed / 1_000) µs, \(cached ? "cached" : "loading")), "
                + "\(model.deck.count) visible",
            source: "theme"
        )
    }

    // MARK: - Filter and favourites

    private func setQuery(_ text: String) {
        let start = DispatchTime.now()
        model.deck.query = text
        finishMove(start)
    }

    private func appendFilter(_ text: String) {
        setQuery(model.deck.query + text)
    }

    private func deleteFilterCharacter() {
        guard !model.deck.query.isEmpty else { return }
        setQuery(String(model.deck.query.dropLast()))
    }

    private func toggleFavouritesView() {
        let start = DispatchTime.now()
        model.deck.favouritesOnly.toggle()
        finishMove(start)
    }

    private func showAll() {
        let start = DispatchTime.now()
        model.deck.query = ""
        model.deck.favouritesOnly = false
        finishMove(start)
    }

    private func toggleFavourite() {
        guard model.deck.count > 0 else { return }
        let key = model.deck.current.cacheKey
        model.deck.favourites = favourites.toggle(key)
        let on = model.deck.favourites.contains(key)
        Log.shared.info(
            "Theme cards \(on ? "favourited" : "unfavourited") \(model.deck.current.displayName)",
            source: "theme"
        )
        if model.deck.favouritesOnly && !on {
            // The card just left the favourites view; keep the deck coherent.
            model.deck.selected = min(model.deck.selected, max(0, model.deck.count - 1))
            loadVisibleCards()
        }
    }

    // MARK: - Palettes and thumbnails

    /// Only the fanned window is decoded: the selected card and at most
    /// `reach` neighbours on each side.
    private func visibleCards() -> [ThemeCard] {
        model.deck.fanWindow(reach: reach).map(\.card)
    }

    private var reach: Int { model.layout.reach }

    private func loadVisibleCards() {
        let cards = visibleCards()
        if model.deck.mode == .wallpapers, cardThumbnailPaths(cards).contains(where: {
            model.thumbnails[$0] == nil && !failedThumbnails.contains($0)
        }) {
            if thumbnailBatchStart == nil { thumbnailBatchStart = DispatchTime.now() }
        }
        for card in cards {
            switch card.kind {
            case .wallpaper:
                loadWallpaperIfNeeded()
            case .wallpaperFile(let url):
                loadThumbnail(for: url)
                loadWallpaperPalette(for: url)
            case .theme:
                loadPalette(for: card)
            }
        }
    }

    /// The visible window's picture paths, in fan order.
    private func cardThumbnailPaths(_ cards: [ThemeCard]) -> [String] {
        cards.compactMap { $0.wallpaperPath }
    }

    /// Script/dump hooks: has every picture in the visible window finished
    /// decoding (or failed)? A broken file counts as settled.
    var scriptThumbsReady: Bool {
        let paths = cardThumbnailPaths(visibleCards())
        return paths.allSatisfy { model.thumbnails[$0] != nil || failedThumbnails.contains($0) }
    }

    var scriptThumbsLoaded: Int {
        cardThumbnailPaths(visibleCards()).filter { model.thumbnails[$0] != nil }.count
    }

    var scriptThumbsTotal: Int {
        cardThumbnailPaths(visibleCards()).count
    }

    private func loadPalette(for card: ThemeCard) {
        guard case .theme(let info) = card.kind,
              model.palette(for: card) == nil,
              !loadingPalettes.contains(card.cacheKey) else { return }
        loadingPalettes.insert(card.cacheKey)
        let directory = themesDirectory
        let token = loadGeneration
        Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                let theme = ThemeLoader.load(name: info.name, themesDirectory: directory).theme
                return (ThemeCardPalette(theme: theme), theme)
            }.value
            guard let self, token == self.loadGeneration, !Task.isCancelled else { return }
            self.loadingPalettes.remove(card.cacheKey)
            self.storePalette(loaded.0, for: card.cacheKey)
            self.storePreviewTheme(loaded.1, for: card.cacheKey)
        }
    }

    private func loadThumbnail(for url: URL) {
        let path = url.standardizedFileURL.path
        guard model.thumbnails[path] == nil,
              !loadingThumbnails.contains(path),
              !failedThumbnails.contains(path) else { return }
        loadingThumbnails.insert(path)
        let token = loadGeneration
        Task { @MainActor [weak self] in
            let thumbnail = await CardImageLoader.shared.thumbnail(for: url)
            guard let self, token == self.loadGeneration, !Task.isCancelled else { return }
            self.loadingThumbnails.remove(path)
            if let thumbnail {
                self.storeThumbnail(thumbnail.image, for: path)
            } else {
                if self.failedThumbnails.count > 500 { self.failedThumbnails.removeAll() }
                self.failedThumbnails.insert(path)
            }
            self.logThumbnailBatchIfReady()
        }
    }

    /// One line per window load, so a slow folder is visible in the log instead
    /// of only looking like empty cards.
    private func logThumbnailBatchIfReady() {
        guard let start = thumbnailBatchStart, scriptThumbsReady else { return }
        thumbnailBatchStart = nil
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        Log.shared.info(
            "Theme cards wallpaper thumbnails ready: \(scriptThumbsLoaded)/\(scriptThumbsTotal) "
                + "in \(elapsed / 1_000_000) ms",
            source: "theme"
        )
    }

    /// The card's own dots. The picture is decoded small off-main, then only
    /// the 64×64 sample and k-means cross to the background. The same sample
    /// yields the Vivid palette the chooser offers.
    private func loadWallpaperPalette(for url: URL) {
        let key = ThemeCard.wallpaperFile(url).cacheKey
        guard model.palettes[key] == nil, !loadingWallpaperPalettes.contains(key) else { return }
        loadingWallpaperPalettes.insert(key)
        let appearance = themeManager.theme.appearance
        let token = loadGeneration
        Task { @MainActor [weak self] in
            // Same downsample the card draws, so this is a cache hit, not a
            // second decode of the original.
            let small = await CardImageLoader.shared.thumbnail(for: url)
            guard let self, token == self.loadGeneration, !Task.isCancelled else { return }
            guard let small else {
                self.loadingWallpaperPalettes.remove(key)
                return
            }
            // Pixel sampling and k-means both run off the main thread.
            let extracted = await Task.detached(priority: .utility) {
                () -> (ThemeCardPalette?, ThemeCardPalette?)? in
                guard let pixels = WallpaperPalette.pixels(from: small.image) else { return nil }
                let faithful = WallpaperPalette.extract(pixels: pixels, appearance: appearance)
                    .map { ThemeCardPalette(palette: $0) }
                let vivid = WallpaperPalette.extract(
                    pixels: pixels,
                    appearance: appearance,
                    variant: .vivid
                ).map { ThemeCardPalette(palette: $0) }
                return (faithful, vivid)
            }.value
            guard token == self.loadGeneration, !Task.isCancelled else { return }
            self.loadingWallpaperPalettes.remove(key)
            guard let extracted else { return }
            if let faithful = extracted.0 { self.storePalette(faithful, for: key) }
            if let vividPalette = extracted.1 { self.storeVividPalette(vividPalette, for: key) }
        }
    }

    private func loadWallpaperIfNeeded() {
        guard !wallpaperLoaded, !wallpaperLoading, !model.wallpaperUnavailable else { return }
        wallpaperLoading = true
        let token = loadGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let (image, palettes) = await self.loadWallpaper()
            guard token == self.loadGeneration, !Task.isCancelled else { return }
            self.wallpaperLoading = false
            self.wallpaperLoaded = image != nil || !palettes.isEmpty
            self.model.wallpaperImage = image
            self.model.wallpaperPalettes = palettes
            if let faithful = palettes[.faithful] {
                self.storePalette(faithful, for: ThemeCard.wallpaper.cacheKey)
            } else if image == nil {
                // The configured desktop picture can point at a deleted file;
                // say so instead of showing "Loading palette…" forever.
                self.model.wallpaperUnavailable = true
            }
        }
    }

    // MARK: - Preview

    /// The preview renders the card already in front, so opening costs one
    /// state change plus the palette lookup the fan has already made.
    private func openPreview() {
        guard !model.previewing, model.deck.count > 0 else { return }
        let start = DispatchTime.now()
        model.previewing = true
        loadVisibleCards()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        let cached = model.palette(for: model.deck.current) != nil
            || model.thumbnail(for: model.deck.current) != nil
        Log.shared.info(
            "Theme cards preview open → \(model.deck.current.displayName) "
                + "(\(elapsed / 1_000) µs, \(cached ? "cached" : "loading"))",
            source: "theme"
        )
        announcePreview()
    }

    private func closePreview() {
        guard model.previewing else { return }
        model.previewing = false
        Log.shared.info(
            "Theme cards preview closed → \(model.deck.current.displayName)",
            source: "theme"
        )
    }

    private func togglePreview() {
        if model.previewing { closePreview() } else { openPreview() }
    }

    /// VoiceOver gets the card name; the view carries the same label so focus
    /// lands on a control with a readable name.
    private func announcePreview() {
        guard let element = window?.contentView else { return }
        let name = model.deck.current.displayName
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [
                .announcement: "Preview: \(name)",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    // MARK: - Apply

    private func applyCurrent() {
        guard model.deck.count > 0 else {
            model.status = "Nothing matches “\(model.deck.query)”"
            model.statusFailed = false
            return
        }
        guard !model.showApplyRefusal() else { return }
        let card = model.deck.current
        // A picture has two palettes to choose from. The chooser always starts
        // on Faithful, for every card and every open: nothing is remembered.
        guard card.isWallpaper else {
            apply(card, variant: .faithful)
            return
        }
        model.choosingCard = card
        model.choice = WallpaperChoice()
        model.status = nil
        model.statusFailed = false
    }

    private func cancelChoice() {
        model.choosingCard = nil
    }

    private func applyChoice(_ variant: WallpaperVariant) {
        guard let card = model.choosingCard else { return }
        model.choosingCard = nil
        apply(card, variant: variant)
    }

    private func apply(_ card: ThemeCard, variant: WallpaperVariant) {
        guard !model.applying else { return }
        if let reason = ThemingSourceGuard.blockedReason(
            source: paletteSource(),
            target: card.target
        ) {
            model.paletteSource = paletteSource()
            model.status = reason
            model.statusFailed = false
            return
        }
        let target = card.target
        model.applying = true
        model.celebration += 1
        model.statusFailed = false
        model.status = "Applying…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.applyTarget(target, variant)
            if !outcome.failed, case .wallpaperFile(let path) = target {
                self.model.deck.currentDesktopPath = path
            }
            self.model.applying = false
            self.model.paletteSource = self.paletteSource()
            self.model.status = outcome.message.isEmpty ? "Applied" : outcome.message
            self.model.statusFailed = outcome.failed
        }
    }

    // MARK: - Source switch

    /// The header's `Wallpaper colours | Theme colours` control: flips the
    /// source, applies the matching palette and keeps the deck open so theme
    /// cards become applicable at once. Errors land in the status line.
    private func setPaletteSource(_ source: ThemingSource) {
        guard !model.switchingSource, source != model.paletteSource else { return }
        model.switchingSource = true
        model.statusFailed = false
        model.status = source == .wallpaper
            ? "Extracting wallpaper colours…"
            : "Applying theme colours…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.switchSource(source)
            self.model.switchingSource = false
            self.model.paletteSource = self.paletteSource()
            if !outcome.message.isEmpty {
                self.model.status = outcome.message
                self.model.statusFailed = outcome.failed
            }
        }
    }

    // MARK: - Dismissal

    private func installClickMonitors() {
        removeClickMonitors()
        let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            if event.window !== self.window {
                self.hide()
            }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
        if let local { clickMonitors.append(local) }
        if let global { clickMonitors.append(global) }
    }

    private func removeClickMonitors() {
        for monitor in clickMonitors {
            NSEvent.removeMonitor(monitor)
        }
        clickMonitors.removeAll()
    }

    // MARK: - Appearance

    private func updateAppearance() {
        let theme = themeManager.theme
        window?.appearance = theme.nsAppearance
        // A themed sheet, not a vibrancy panel: the deck spans the whole
        // screen width, so a blur would sample the desktop unevenly and the
        // card colours would sit on a shifting backdrop.
        // The capture hook renders `contentView`, so the backdrop stays in the
        // hierarchy; the opaque sheet on top is what the user sees.
        backdrop.isHidden = false
        solid.isHidden = false
        solid.layer?.backgroundColor = theme.nsColor(theme.palette.bg).cgColor
        for layer in [backdrop.layer, solid.layer] {
            layer?.borderWidth = 1
            layer?.borderColor = theme.nsColor(theme.palette.border).cgColor
        }
        layoutContent()
    }

    private func layoutContent() {
        guard let window else { return }
        let bounds = NSRect(origin: .zero, size: window.frame.size)
        backdrop.frame = bounds
        solid.frame = bounds
        hostingView.frame = bounds
    }

    // MARK: - Keys

    func scriptKey(_ event: NSEvent) -> Bool { handleKey(event) }

    func scriptMove(_ delta: Int) { move(delta) }
    func scriptJumpToFirst() { moveToFirst() }
    func scriptJumpToLast() { moveToLast() }
    func scriptFilter(_ text: String) { setQuery(text) }
    func scriptToggleFavouritesView() { toggleFavouritesView() }
    func scriptToggleFavourite() { toggleFavourite() }
    func scriptApply() { applyCurrent() }
    func scriptPreview() { openPreview() }
    func scriptPreviewClose() { closePreview() }

    /// Script hook: `theme_cards_select=<index>` focuses the nth card in the
    /// current filtered list.
    func scriptSelect(_ index: Int) {
        let start = DispatchTime.now()
        model.deck.selected = min(max(0, index), max(0, model.deck.count - 1))
        finishMove(start)
    }

    /// Script hook: `theme_cards_choose` is Return on a wallpaper card — it
    /// opens the chooser and never applies. Returns whether the chooser opened.
    @discardableResult
    func scriptChoose() -> Bool {
        guard model.deck.count > 0, model.deck.current.isWallpaper else { return false }
        applyCurrent()
        return model.choosingCard != nil
    }

    /// Script hook: `themecards_deal=0.5` freezes the open animation halfway so
    /// a snapshot can show the hand mid-deal.
    func scriptDeal(_ progress: Double) {
        model.dealOverride = min(max(progress, 0), 1)
        model.dealID += 1
    }

    /// Script hook: `themecards_size=1710x1073` lays the deck out for a display
    /// of that usable size and resizes the open panel to match.
    func scriptSize(_ spec: String) {
        let parts = spec.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return }
        scriptedVisibleFrame = NSRect(x: 0, y: 0, width: parts[0], height: parts[1])
        relayout()
        loadVisibleCards()
    }

    /// Script hook: `themecards_mode=colors|wallpapers`. Switching while open
    /// keeps the panel up; a closed deck is opened in that mode.
    func scriptMode(_ mode: ThemeCardMode) {
        setMode(mode)
        if !isOpen { show(mode: mode) }
    }

    private func setMode(_ mode: ThemeCardMode) {
        guard mode != model.deck.mode else { return }
        model.deck.mode = mode
        model.deck.query = ""
        model.deck.favouritesOnly = false
        model.paletteSource = paletteSource()
        rebuildDeck(keepSelection: false)
        loadVisibleCards()
        Log.shared.info("Theme cards mode → \(mode.title)", source: "theme")
    }

    /// Wheel and trackpad flip one card per gesture direction. Momentum keeps
    /// sending events after the fingers stop, so ignore the burst.
    private func scroll(_ delta: CGFloat) {
        guard abs(delta) > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollTime > 0.12 else { return }
        lastScrollTime = now
        move(delta > 0 ? -1 : 1)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // The chooser owns the keyboard while it is open: Escape returns to
        // the cards, Return applies the focused palette.
        if model.choosingCard != nil {
            return handleChoiceKey(event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command) {
            switch event.keyCode {
            case 123: // ⌘←
                moveToFirst()
                return true
            case 124: // ⌘→
                moveToLast()
                return true
            default:
                return false
            }
        }

        if flags.contains(.control) {
            if event.charactersIgnoringModifiers?.lowercased() == "f" {
                toggleFavourite()
            }
            return false
        }

        if flags.contains(.option) { return false }

        let text = event.charactersIgnoringModifiers
        let printable = text.map { value in
            !value.isEmpty
                && value.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0xF700 }
        } ?? false

        guard let command = ThemeCardKeyRoute.command(
            keyCode: event.keyCode,
            characters: printable ? text : nil,
            filterEmpty: model.deck.query.isEmpty,
            previewing: model.previewing
        ) else { return false }
        perform(command)
        return true
    }

    /// Chooser keys: Escape cancels, Return applies what is focused, Tab and
    /// the arrows move between the two palettes.
    private func handleChoiceKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // esc
            cancelChoice()
            return true
        case 36, 76: // return, keypad enter
            applyChoice(model.choice.focused)
            return true
        case 48, 124: // tab, right
            model.choice.move(by: 1)
            return true
        case 123: // left
            model.choice.move(by: -1)
            return true
        default:
            return false
        }
    }

    private func perform(_ command: ThemeCardCommand) {
        switch command {
        case .closeDeck: hide()
        case .closePreview: closePreview()
        case .openPreview: openPreview()
        case .apply: applyCurrent()
        case .flip(let delta): move(delta)
        case .toggleFavouritesView: toggleFavouritesView()
        case .toggleFavourite: toggleFavourite()
        case .jumpFirst: moveToFirst()
        case .jumpLast: moveToLast()
        case .deleteFilterCharacter: deleteFilterCharacter()
        case .appendFilter(let text): appendFilter(text)
        }
    }

    private static func milliseconds(_ duration: Duration) -> String {
        let parts = duration.components
        let value = Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        return String(format: "%.1f", value)
    }
}

/// A nonactivating panel that can still take arrow keys, typing and the wheel,
/// like the status menu.
final class ThemeGalleryWindow: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onScroll: ((CGFloat) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The deck is exactly the usable width of its display. AppKit's default
    /// constraining would leave a margin on a shared edge, so it is disabled.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let onScroll else {
            super.scrollWheel(with: event)
            return
        }
        onScroll(event.scrollingDeltaY)
    }
}

// MARK: - View

private struct ThemeGalleryView: View {
    @ObservedObject var model: ThemeGalleryModel
    @ObservedObject var themeManager: ThemeManager
    var applyCurrent: () -> Void
    var selectRelative: (Int) -> Void
    var toggleFavouritesView: () -> Void
    var toggleFavourite: () -> Void
    var showAll: () -> Void
    var setSource: (ThemingSource) -> Void
    var chooseVariant: (WallpaperVariant) -> Void
    var cancelChoice: () -> Void
    var close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var deal: Double = 0
    @State private var pulse = false
    /// Cards do not take clicks while the hand is still moving.
    @State private var transitioning = false
    @State private var hoveredKey: String?
    /// The focused preview's grow-from-the-card progress, and whether the layer
    /// is mounted for the collapse animation.
    @State private var previewProgress: Double = 0
    @State private var previewMounted = false

    private var theme: Theme { themeManager.theme }
    private var muted: Color { theme.color(theme.palette.fgMuted) }
    private var metrics: ThemeDeckMetrics { model.layout }
    private var arc: ThemeCardFanGeometry { metrics.arc }
    private var reach: Int { metrics.reach }
    private var motion: ThemeDeckMotion { .standard }

    var body: some View {
        ZStack {
            // Only the hand and its header take the side padding: the preview
            // is a full-deck layer underneath.
            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
                fan
                    .padding(.bottom, metrics.bottomInset)
                footer
            }
            .padding(.horizontal, metrics.sideInset)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityHidden(model.previewing || model.choosingCard != nil)

            previewLayer

            if let card = model.choosingCard {
                chooserLayer(card)
            }
        }
        // Pin the root to the deck's exact frame: no child's ideal width may
        // push the fan off-centre, and the panel is always the full width.
        .frame(width: metrics.frame.width, height: metrics.frame.height, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme cards")
        .onAppear { dealIn() }
        .onChange(of: model.dealID) { _, _ in dealIn() }
        .onChange(of: model.closing) { _, closing in
            guard closing else { return }
            if reduceMotion {
                deal = 0
            } else {
                withAnimation(.easeIn(duration: 0.18)) { deal = 0 }
            }
        }
        .onChange(of: model.deck.selected) { _, _ in markTransitioning() }
        .onChange(of: model.celebration) { _, _ in pulseApply() }
        .onChange(of: model.previewing) { _, open in
            if open {
                previewMounted = true
                previewProgress = reduceMotion ? 1 : 0
                guard !reduceMotion else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    previewProgress = 1
                }
            } else {
                guard !reduceMotion else {
                    previewProgress = 0
                    previewMounted = false
                    return
                }
                withAnimation(.easeIn(duration: 0.16)) { previewProgress = 0 }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    if !model.previewing { previewMounted = false }
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Text("THEME CARDS")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(muted)
                .accessibilityHidden(true)

            Text(model.deck.mode.title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(theme.color(theme.palette.bg))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(theme.color(theme.palette.accent)))
                .accessibilityLabel("Mode \(model.deck.mode.title)")

            filterField

            sourceControl

            chip(
                model.deck.query.isEmpty && !model.deck.favouritesOnly ? "All" : "All themes",
                lit: model.deck.query.isEmpty && !model.deck.favouritesOnly,
                hint: "Show every card",
                action: showAll
            )
            chip(
                "♥ Favourites \(model.deck.favourites.count)",
                lit: model.deck.favouritesOnly,
                hint: "Show favourite cards only",
                action: toggleFavouritesView
            )

            Spacer(minLength: 8)

            Text(positionLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(muted)
                .monospacedDigit()
                .accessibilityLabel("Card \(positionLabel)")
        }
    }

    private var positionLabel: String {
        let count = model.deck.count
        guard count > 0 else { return "0 / 0" }
        return "\(min(model.deck.selected + 1, count)) / \(count)"
    }

    /// A theme card cannot change the source itself, so the deck carries the
    /// explicit switch from Settings: wallpaper colours or theme colours.
    private var sourceControl: some View {
        HStack(spacing: 2) {
            sourceSegment("Wallpaper colours", .wallpaper)
            sourceSegment("Theme colours", .theme)
        }
        .padding(2)
        .frame(height: 24)
        .background(
            Capsule().fill(theme.color(theme.palette.elevated).opacity(ThemeDeckInk.chipFill))
        )
        .overlay(
            Capsule().strokeBorder(theme.color(theme.palette.border).opacity(0.8), lineWidth: 1)
        )
        .disabled(model.switchingSource)
        .opacity(model.switchingSource ? 0.55 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Palette source")
    }

    private func sourceSegment(_ label: String, _ source: ThemingSource) -> some View {
        let active = model.paletteSource == source
        return Button { setSource(source) } label: {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(active ? theme.color(theme.palette.bg) : theme.color(theme.palette.fg))
                .padding(.horizontal, 9)
                .frame(maxHeight: .infinity)
                .background(Capsule().fill(active ? theme.color(theme.palette.accent) : .clear))
        }
        .buttonStyle(.plain)
        .help(active ? "\(label) are in use" : "Switch to \(label.lowercased())")
        .accessibilityLabel(label)
        .accessibilityValue(active ? "Selected" : "Not selected")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Typing is handled by the panel, so this is a field the keyboard drives
    /// rather than a focusable NSTextField that would steal the arrow keys.
    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(muted)
            Text(model.deck.query.isEmpty ? "Type to filter" : model.deck.query)
                .font(.system(size: 11))
                .foregroundStyle(ThemeDeckInk.label(theme.color(theme.palette.fg)))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .frame(minWidth: 180, maxWidth: 360, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.color(theme.palette.elevated).opacity(ThemeDeckInk.fieldFill))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(theme.color(theme.palette.border).opacity(0.8), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Filter themes")
        .accessibilityValue(model.deck.query.isEmpty ? "Empty" : model.deck.query)
    }

    private func chip(
        _ label: String,
        lit: Bool,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(lit ? theme.color(theme.palette.bg) : theme.color(theme.palette.fg))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    Capsule().fill(
                        lit
                            ? theme.color(theme.palette.accent)
                            : theme.color(theme.palette.elevated).opacity(ThemeDeckInk.chipFill)
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        theme.color(theme.palette.border).opacity(lit ? 0 : 0.8),
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
        .help(hint)
        .accessibilityLabel(label)
    }

    // MARK: - Fan

    private var fan: some View {
        let slots = model.deck.fanWindow(reach: reach)
        // Rest the lowest card of *this* hand on the bottom edge; a full hand
        // already reaches it, a three-card hand would otherwise float.
        let settle = metrics.restingOffset(relatives: slots.map(\.relative)) * deal
        return ZStack(alignment: .bottom) {
            if slots.isEmpty {
                Text(model.deck.favouritesOnly && model.deck.query.isEmpty
                    ? "No favourites yet · Tab shows all · ⌃F marks the card in front"
                    : "Nothing matches “\(model.deck.query)”")
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
                    .accessibilityLabel("No matching cards")
            }
            ForEach(slots, id: \.card.id) { slot in
                cardView(slot, settle: settle)
            }
        }
        .frame(maxWidth: .infinity)
        // The hand rises out of the deck's bottom edge; on a screen too short
        // for it the header wins and the card tops are cropped.
        .frame(height: metrics.handHeight, alignment: .bottom)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fanned hand of cards")
    }

    private func cardView(_ slot: FanSlot, settle: CGFloat) -> some View {
        let card = slot.card
        let selected = slot.relative == 0
        let placement = arc.placement(
            relative: slot.relative,
            progress: motion.progress(for: slot.relative, deal: deal)
        )
        let hovered = hoveredKey == card.cacheKey && !model.previewing
        let cardScale = metrics.scale * placement.scale * (selected && pulse ? 1.06 : 1)
            * (hovered ? motion.hoverScale : 1)
        let pivotLift = -(placement.y - settle) - (hovered ? motion.hoverLift : 0)
        // Reduce Motion never slides the hand: the cards keep their positions
        // and the change of front card reads as a short crossfade instead.
        let selectionAnimation: Animation? = reduceMotion
            ? nil
            : .spring(response: motion.response, dampingFraction: motion.damping)
                .delay(Double(abs(slot.relative)) * 0.004)
        let fanOpacity = deal * (selected ? 1 : 0.9)
        let palette = model.palette(for: card)
        let background = color(palette?.background, fallback: theme.palette.surface)
        let foreground = color(palette?.foreground, fallback: theme.palette.fg)

        return cardBody(card, palette: palette, foreground: foreground, selected: selected)
            .frame(width: metrics.cardWidth, height: metrics.cardHeight)
            .opacity(fanOpacity)
            // Scoped before the transforms, so Reduce Motion fades the dim
            // without animating the position.
            .animation(
                reduceMotion ? .easeInOut(duration: motion.crossfade) : nil,
                value: model.deck.selected
            )
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        selected
                            ? accentColor(palette, foreground: foreground).opacity(0.85)
                            : foreground.opacity(0.14),
                        lineWidth: selected ? 1.5 : 1
                    )
            )
            .overlay(
                // Side cards are shaded; the selected card stays at full light.
                Color.black.opacity(placement.dim)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .allowsHitTesting(false)
            )
            .overlay(alignment: .topLeading) {
                if isDesktopCard(card) { currentDot }
            }
            .overlay(alignment: .topTrailing) {
                if model.deck.favourites.contains(card.cacheKey) { favouriteBadge }
            }
            .overlay(alignment: .bottomTrailing) {
                if isVideoCard(card) { videoBadge }
            }
            .shadow(
                color: .black.opacity(selected ? 0.4 : 0.2),
                radius: selected ? 22 : 8,
                y: selected ? 12 : 5
            )
            .scaleEffect(cardScale, anchor: .bottom)
            .rotationEffect(.degrees(placement.rotation), anchor: .bottom)
            // The pivot rides the arc: `placement.y` is its height above the
            // canvas bottom.
            .offset(x: placement.x, y: pivotLift)
            .animation(
                reduceMotion ? nil : .easeOut(duration: motion.crossfade),
                value: hoveredKey
            )
            .animation(selectionAnimation, value: model.deck.selected)
            .zIndex(placement.zIndex)
            // Hit testing follows the rotated, offset frame: the content shape
            // is declared after the transform.
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .allowsHitTesting(!transitioning && !model.previewing)
            .onHover { inside in
                let key = card.cacheKey
                if inside {
                    hoveredKey = key
                } else if hoveredKey == key {
                    hoveredKey = nil
                }
            }
            .onTapGesture { selectRelative(slot.relative) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(cardLabel(card, selected: selected))
            .accessibilityValue(accessibilityValue(card, palette: palette))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction(named: "Apply") {
                if selected { applyCurrent() }
            }
    }

    @ViewBuilder
    private func cardBody(
        _ card: ThemeCard,
        palette: ThemeCardPalette?,
        foreground: Color,
        selected: Bool
    ) -> some View {
        switch card.kind {
        case .wallpaper, .wallpaperFile:
            wallpaperBody(card, palette: palette, foreground: foreground, selected: selected)
        case .theme:
            themeBody(card, palette: palette, foreground: foreground, selected: selected)
        }
    }

    private func themeBody(
        _ card: ThemeCard,
        palette: ThemeCardPalette?,
        foreground: Color,
        selected: Bool
    ) -> some View {
        // Full bleed: the palette's gradient is the card, edge to edge. Every
        // label sits on a solid bar of the card's own background, never on the
        // gradient itself.
        let art = (palette?.brightestANSI ?? []).compactMap { RGBA(hex: $0)?.color }
        let scrim = color(palette?.background, fallback: theme.palette.bg)
            .opacity(ThemeDeckInk.cardScrim)
        let accent = accentColor(palette, foreground: foreground)
        return ZStack {
            LinearGradient(
                colors: art.isEmpty
                    ? [foreground.opacity(0.10), foreground.opacity(0.22)]
                    : art,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: selected ? 8 : 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(card.displayName)
                            .font(.system(size: selected ? 17 : 12, weight: .semibold))
                            .foregroundStyle(ThemeDeckInk.label(foreground))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if selected {
                            Spacer(minLength: 4)
                            Text(card.sectionTitle.uppercased())
                                .font(.system(size: 9, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .overlay(
                                    Capsule().strokeBorder(accent.opacity(0.7), lineWidth: 1)
                                )
                                // Leave the heart badge its corner.
                                .padding(.trailing, model.deck.favourites.contains(card.cacheKey) ? 18 : 0)
                        }
                    }

                    HStack(spacing: selected ? 6 : 4) {
                        cardSwatch("BG", palette?.background, foreground: foreground, selected: selected)
                        cardSwatch("FG", palette?.foreground, foreground: foreground, selected: selected)
                        cardSwatch("ACCENT", palette?.accent, foreground: foreground, selected: selected)
                        if selected {
                            cardSwatch("SELECT", palette?.selection, foreground: foreground, selected: true)
                        }
                    }
                }
                .padding(.horizontal, selected ? 13 : 9)
                .padding(.vertical, selected ? 11 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(scrim)

                Spacer(minLength: 0)

                if selected {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 4) {
                            ForEach(Array((palette?.brightestANSI ?? []).prefix(8).enumerated()), id: \.offset) { _, hex in
                                Circle()
                                    .fill(color(hex, fallback: theme.palette.fgMuted))
                                    .frame(width: 11, height: 11)
                                    .overlay(Circle().strokeBorder(foreground.opacity(0.22), lineWidth: 0.5))
                            }
                            Spacer(minLength: 4)
                            let appearance = displayAppearance(card, palette: palette)
                            if !appearance.isEmpty {
                                Text(appearance.uppercased())
                                    .font(.system(size: 9, weight: .medium))
                                    .tracking(0.5)
                                    .foregroundStyle(ThemeDeckInk.label(foreground))
                            }
                        }
                        Text(paletteSummary(card, palette: palette))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(ThemeDeckInk.label(foreground))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(scrim)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func wallpaperBody(
        _ card: ThemeCard,
        palette: ThemeCardPalette?,
        foreground: Color,
        selected: Bool
    ) -> some View {
        let image = model.thumbnail(for: card)
        let video = isVideoCard(card)
        // Full bleed: the picture is the card, corner to corner. The name sits
        // on a scrim over it, with no inner frame or inset thumbnail. The
        // GeometryReader gives the label a real width to truncate in.
        return GeometryReader { proxy in
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        // Progressive paint: the card is never a blank tile. The
                        // palette's own background is the picture's average
                        // colour, so the swap to the image does not flash.
                        Rectangle()
                            .fill(color(palette?.background, fallback: theme.palette.surface))
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.8)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    // A solid bar, not the gradient alone: the labels must stay
                    // readable over any picture, including a white one.
                    VStack(alignment: .leading, spacing: selected ? 7 : 4) {
                        Text(card.displayName)
                            .font(.system(size: selected ? 16 : 11, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(
                                width: proxy.size.width - 2 * (selected ? 15 : 11),
                                alignment: .leading
                            )
                        if selected {
                            HStack(spacing: 5) {
                                Text(card.sectionTitle.uppercased())
                                    .font(.system(size: 9, weight: .semibold))
                                    .tracking(0.6)
                                    .foregroundStyle(Color.white.opacity(ThemeDeckInk.wallpaperSecondary))
                                if video {
                                    Text("VIDEO")
                                        .font(.system(size: 9, weight: .semibold))
                                        .tracking(0.6)
                                        .foregroundStyle(Color.white.opacity(ThemeDeckInk.wallpaperSecondary))
                                }
                                Spacer(minLength: 4)
                                ForEach(Array((palette?.brightestANSI ?? []).prefix(8).enumerated()), id: \.offset) { _, hex in
                                    Circle()
                                        .fill(color(hex, fallback: theme.palette.fgMuted))
                                        .frame(width: 9, height: 9)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(selected ? 15 : 11)
                    .frame(width: proxy.size.width, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.black.opacity(ThemeDeckInk.wallpaperScrim))
                    )
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomLeading)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    // MARK: - Focused preview

    private var previewLayer: some View {
        let card = model.deck.current
        let motion = ThemeCardPreviewMotion.visual(
            progress: previewProgress,
            reduceMotion: reduceMotion
        )
        return ZStack {
            if previewMounted {
                previewCard(card)
                    .id(card.id)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: card.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(motion.scale, anchor: UnitPoint(x: 0.5, y: 0.72))
        .opacity(motion.opacity)
        .allowsHitTesting(model.previewing)
        .accessibilityHidden(!model.previewing || model.choosingCard != nil)
    }

    // MARK: - Wallpaper palette chooser

    /// Two palettes for the picture in front. Keyboard owns it (Faithful
    /// focused first, arrows/Tab switch, Return applies, Escape returns); the
    /// buttons do the same for the mouse.
    private func chooserLayer(_ card: ThemeCard) -> some View {
        let palettes = model.variantPalettes(for: card)
        let foreground = ThemeDeckInk.label(theme.color(theme.palette.fg))
        let muted = ThemeDeckInk.label(theme.color(theme.palette.fgMuted))
        return ZStack {
            // Absorb clicks aimed at the cards underneath.
            Color.black.opacity(0.72)
                .contentShape(Rectangle())

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CHOOSE A PALETTE")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(muted)
                    Text(card.displayName)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("Same picture, same pipeline. Faithful is pywal-accurate; Vivid lifts saturation and contrast. Esc returns without applying.")
                        .font(.system(size: 11))
                        .foregroundStyle(muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(alignment: .top, spacing: 14) {
                    ForEach(WallpaperVariant.allCases, id: \.self) { variant in
                        chooserColumn(
                            variant,
                            palette: palettes[variant],
                            focused: model.choice.focused == variant,
                            foreground: foreground,
                            muted: muted
                        )
                    }
                }

                Text("← → or Tab switches · ↩ applies · esc returns")
                    .font(.system(size: 10))
                    .foregroundStyle(muted)
                    .accessibilityHidden(true)
            }
            .padding(22)
            .frame(maxWidth: 760)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(theme.color(theme.palette.bg))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(theme.color(theme.palette.border), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose a palette for \(card.displayName)")
    }

    private func chooserColumn(
        _ variant: WallpaperVariant,
        palette: ThemeCardPalette?,
        focused: Bool,
        foreground: Color,
        muted: Color
    ) -> some View {
        let accent = theme.color(theme.palette.accent)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(variant.title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.9)
                    .foregroundStyle(foreground)
                Spacer(minLength: 4)
                Text("FOCUSED")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(muted)
                    .opacity(focused ? 1 : 0)
            }
            .accessibilityHidden(true)

            // Two rows of eight, ANSI order, so the two variants line up.
            VStack(spacing: 4) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(0..<8, id: \.self) { column in
                            let index = row * 8 + column
                            let hex = palette?.ansi.indices.contains(index) == true
                                ? palette?.ansi[index]
                                : nil
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(color(hex, fallback: theme.palette.elevated))
                                .frame(height: 22)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(foreground.opacity(0.14), lineWidth: 1)
                                )
                        }
                    }
                }
            }
            .accessibilityHidden(true)

            Text(palette.map { "\($0.background) on \($0.foreground)" } ?? "Extracting…")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(muted)
                .lineLimit(1)

            Button { chooseVariant(variant) } label: {
                Text("Apply \(variant.title)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.color(theme.palette.bg))
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(accent)
                    )
            }
            .buttonStyle(.plain)
            .help("Set the picture and apply the \(variant.title.lowercased()) palette")
            .accessibilityLabel("Apply \(variant.title)")
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.color(theme.palette.surface))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    focused ? accent.opacity(0.9) : foreground.opacity(0.16),
                    lineWidth: focused ? 2 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { model.choice.focus(variant) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(variant.title) palette")
        .accessibilityValue(focused ? "Focused" : "Not focused")
    }

    private func previewCard(_ card: ThemeCard) -> some View {
        let palette = model.palette(for: card)
        let background = color(palette?.background, fallback: theme.palette.surface)
        let foreground = color(palette?.foreground, fallback: theme.palette.fg)
        let accent = accentColor(palette, foreground: foreground)
        return VStack(alignment: .leading, spacing: 12) {
            previewHeader(card, palette: palette, foreground: foreground, accent: accent)
            if ThemeCardPreviewContent(card: card) == .picture {
                wallpaperPreview(card, palette: palette)
            } else {
                themePreview(card, palette: palette, foreground: foreground)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(accent.opacity(0.8), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview: \(card.displayName)")
    }

    private func previewHeader(
        _ card: ThemeCard,
        palette: ThemeCardPalette?,
        foreground: Color,
        accent: Color
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("PREVIEW")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(ThemeDeckInk.label(foreground))
                .accessibilityHidden(true)
            Text(card.displayName)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
            previewChip(card.sectionTitle.uppercased(), foreground: accent)
            if !displayAppearance(card, palette: palette).isEmpty {
                previewChip(displayAppearance(card, palette: palette).uppercased(), foreground: foreground)
            }
            if model.deck.favourites.contains(card.cacheKey) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.49))
                    .accessibilityLabel("Favourite")
            }
            Spacer(minLength: 8)
            Text(positionLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ThemeDeckInk.label(foreground))
                .monospacedDigit()
                .accessibilityLabel("Card \(positionLabel)")
            Text("← → flip · ↩ apply · Space/P/esc back")
                .font(.system(size: 10))
                .foregroundStyle(ThemeDeckInk.label(foreground))
                .lineLimit(1)
                .accessibilityHidden(true)
        }
    }

    private func previewChip(_ label: String, foreground: Color) -> some View {
        Text(label)
            .font(.system(size: 9, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(
                Capsule().strokeBorder(foreground.opacity(0.6), lineWidth: 1)
            )
    }

    private func themePreview(
        _ card: ThemeCard,
        palette: ThemeCardPalette?,
        foreground: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                previewSwatch("BG", palette?.background, foreground: foreground)
                previewSwatch("FG", palette?.foreground, foreground: foreground)
                previewSwatch("ACCENT", palette?.accent, foreground: foreground)
                previewSwatch("SELECT", palette?.selection, foreground: foreground)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("ANSI 0–15")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(ThemeDeckInk.label(foreground))
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(0..<8, id: \.self) { column in
                            ansiSwatch(
                                index: row * 8 + column,
                                hex: ansiHex(palette, row * 8 + column),
                                foreground: foreground
                            )
                        }
                    }
                }
            }
            HStack {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    Text("LIVE LAUNCHER")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(ThemeDeckInk.label(foreground))
                    LauncherThemeSample(theme: model.previewTheme(for: card, fallback: theme))
                        .frame(width: 600)
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Live launcher preview in \(card.displayName)")
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            Text(paletteSummary(card, palette: palette))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(ThemeDeckInk.label(foreground))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func previewSwatch(
        _ title: String,
        _ hex: String?,
        foreground: Color
    ) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color(hex, fallback: theme.palette.elevated))
                .frame(height: 84)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(foreground.opacity(0.14), lineWidth: 1)
                )
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(ThemeDeckInk.label(foreground))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(hex ?? "loading")")
    }

    private func ansiSwatch(index: Int, hex: String?, foreground: Color) -> some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(color(hex, fallback: theme.palette.elevated))
                .frame(height: 30)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(foreground.opacity(0.14), lineWidth: 1)
                )
            Text("\(index)")
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(ThemeDeckInk.label(foreground))
            Text(hex ?? "—")
                .font(.system(size: 7, design: .monospaced))
                .foregroundStyle(ThemeDeckInk.label(foreground))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ANSI \(index), \(hex ?? "loading")")
    }

    private func wallpaperPreview(
        _ card: ThemeCard,
        palette: ThemeCardPalette?
    ) -> some View {
        let image = model.thumbnail(for: card)
        let video = isVideoCard(card)
        return GeometryReader { proxy in
            ZStack(alignment: .bottomLeading) {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [theme.color(theme.palette.elevated), theme.color(theme.palette.surface)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    Image(systemName: video ? "film" : "photo")
                        .font(.system(size: 76, weight: .ultraLight))
                        .foregroundStyle(theme.color(theme.palette.fgMuted).opacity(0.5))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                LinearGradient(
                    colors: [.clear, .black.opacity(0.82)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: 8) {
                    Text(card.displayName)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(card.sectionTitle.uppercased())
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.white.opacity(ThemeDeckInk.wallpaperSecondary))
                        if video {
                            Text("VIDEO")
                                .font(.system(size: 9, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(.white.opacity(ThemeDeckInk.wallpaperSecondary))
                        }
                        Spacer(minLength: 8)
                        ForEach(Array((palette?.ansi ?? []).enumerated()), id: \.offset) { _, hex in
                            Circle()
                                .fill(color(hex, fallback: theme.palette.fgMuted))
                                .frame(width: 12, height: 12)
                                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                        }
                        Spacer(minLength: 8)
                        Text(positionLabel)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(ThemeDeckInk.wallpaperCounter))
                            .monospacedDigit()
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(ThemeDeckInk.wallpaperScrim))
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "\(card.displayName), \(card.sectionTitle), "
                        + "\(palette?.ansi.count ?? 0) palette dots"
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
            )
        }
    }

    // MARK: - Card pieces

    private var currentDot: some View {
        Circle()
            .fill(theme.color(theme.palette.accent))
            .frame(width: 10, height: 10)
            .overlay(Circle().strokeBorder(.black.opacity(0.45), lineWidth: 1))
            .padding(14)
            .accessibilityHidden(true)
    }

    private var favouriteBadge: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.49))
            .padding(6)
            .background(Circle().fill(.black.opacity(0.55)))
            .padding(12)
            .accessibilityHidden(true)
    }

    private var videoBadge: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .padding(7)
            .background(Circle().fill(.black.opacity(0.55)))
            .padding(12)
            .accessibilityHidden(true)
    }

    /// A swatch chip that sits on the card's scrim rather than on a block of
    /// padding, so the palette itself stays full bleed.
    private func cardSwatch(
        _ title: String,
        _ hex: String?,
        foreground: Color,
        selected: Bool
    ) -> some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: selected ? 5 : 3, style: .continuous)
                .fill(color(hex, fallback: theme.palette.elevated))
                .frame(height: selected ? 30 : 18)
                .overlay(
                    RoundedRectangle(cornerRadius: selected ? 5 : 3, style: .continuous)
                        .strokeBorder(foreground.opacity(0.22), lineWidth: 1)
                )
            if selected {
                Text(title)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(ThemeDeckInk.label(foreground))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    // MARK: - Footer

    private var footer: some View {
        let blocked = model.blockedApplyReason
        return HStack(spacing: 10) {
            Button("Apply", action: applyCurrent)
                .buttonStyle(.borderedProminent)
                .tint(theme.color(theme.palette.accent))
                .disabled(blocked != nil)
                .opacity(blocked == nil ? 1 : 0.45)
                .help(blocked ?? "Apply the card in front")
                .accessibilityLabel(
                    blocked.map { "Apply unavailable: \($0)" } ?? "Apply the card in front"
                )

            if let blocked {
                Text(blocked)
                    .font(.caption)
                    .foregroundStyle(theme.color(theme.palette.warning))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(blocked)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Apply unavailable: \(blocked)")
            }

            if model.applying {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Applying")
            } else if let status = model.status, status != ThemingSourceGuard.refusalMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(model.statusFailed
                        ? theme.color(theme.palette.danger)
                        : theme.color(theme.palette.success))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(status)
                    .accessibilityLabel(model.statusFailed ? "Apply failed: \(status)" : status)
            }

            Spacer(minLength: 8)

            Text(model.deck.favouritesOnly
                ? "Favourites view · Tab shows all"
                : "← → choose · ↩ apply · Space/P preview · type filter · Tab favourites · ⌃F ♥ · esc close")
                .font(.system(size: 10))
                .foregroundStyle(muted)
                .lineLimit(1)
                .accessibilityHidden(true)

            Button("Close", action: close)
                .accessibilityLabel("Close theme cards")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Animation

    private func dealIn() {
        markTransitioning()
        if let override = model.dealOverride {
            deal = override
            return
        }
        deal = 0
        guard !reduceMotion else {
            deal = 1
            return
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 16_000_000)
            withAnimation(.spring(response: motion.response, dampingFraction: motion.damping)) {
                deal = 1
            }
        }
    }

    /// Clicks and hovers are off until the hand has settled.
    private func markTransitioning() {
        transitioning = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 420_000_000)
            transitioning = false
        }
    }

    private func pulseApply() {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) {
            pulse = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            withAnimation(.easeOut(duration: 0.24)) {
                pulse = false
            }
        }
    }

    // MARK: - Helpers

    private func isDesktopCard(_ card: ThemeCard) -> Bool {
        guard let path = card.wallpaperPath else {
            if case .wallpaper = card.kind { return true }
            return false
        }
        return path == model.deck.currentDesktopPath
    }

    private func isVideoCard(_ card: ThemeCard) -> Bool {
        guard let path = card.wallpaperPath else { return false }
        return WallpaperLibrary.videoExtensions.contains(
            URL(fileURLWithPath: path).pathExtension.lowercased()
        )
    }

    private func color(_ hex: String?, fallback: String) -> Color {
        if let hex, let value = RGBA(hex: hex) {
            return value.color
        }
        if let value = RGBA(hex: fallback) {
            return value.color
        }
        return theme.color(theme.palette.fgMuted)
    }

    private func ansiHex(_ palette: ThemeCardPalette?, _ index: Int) -> String? {
        guard let palette, palette.ansi.indices.contains(index) else { return nil }
        return palette.ansi[index]
    }

    private func accentColor(_ palette: ThemeCardPalette?, foreground: Color) -> Color {
        guard let accent = palette?.accent else { return foreground }
        return color(accent, fallback: theme.palette.accent)
    }

    private func displayAppearance(_ card: ThemeCard, palette: ThemeCardPalette?) -> String {
        let appearance = palette?.appearance ?? card.appearance
        return appearance.isEmpty ? "" : appearance.capitalized
    }

    private func paletteSummary(_ card: ThemeCard, palette: ThemeCardPalette?) -> String {
        guard let palette else {
            if case .wallpaper = card.kind, model.wallpaperUnavailable {
                return "Desktop picture unavailable"
            }
            return "Loading palette…"
        }
        return "\(palette.background) · \(palette.foreground) · \(palette.accent)"
    }

    private func cardLabel(_ card: ThemeCard, selected: Bool) -> String {
        let kind = card.isWallpaper ? "Wallpaper card" : "Theme card"
        let suffix = selected ? ", in front" : ""
        return "\(kind): \(card.displayName), \(card.sectionTitle)\(suffix)"
    }

    private func accessibilityValue(_ card: ThemeCard, palette: ThemeCardPalette?) -> String {
        var parts: [String] = []
        if isDesktopCard(card) { parts.append("On the desktop") }
        if model.deck.favourites.contains(card.cacheKey) { parts.append("Favourite") }
        if isVideoCard(card) { parts.append("Video") }
        if let palette {
            parts.append("Background \(palette.background), foreground \(palette.foreground), "
                + "accent \(palette.accent), selection \(palette.selection)")
        } else if card.wallpaperPath != nil {
            parts.append("Preview loading")
        } else {
            parts.append("Palette loading")
        }
        return parts.joined(separator: ". ")
    }
}
