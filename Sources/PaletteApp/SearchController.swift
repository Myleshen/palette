import AppKit
import Combine
import Foundation
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime
import UniformTypeIdentifiers

public struct PromptState: Identifiable, Equatable {
    public var id = UUID()
    public var kind: PromptKind
    public var title: String
    public var placeholder: String?
    public var validation: PromptValidation = .none
    public var options: [String] = []
}

@MainActor
public final class SearchController: ObservableObject, HostBridge {
    @Published public var query = "" {
        didSet { queryDidChange(from: oldValue) }
    }
    @Published public private(set) var items: [PaletteItem] = []
    /// Row ids toggled on with Space in a selectable provider scope.
    @Published public private(set) var selectedIDs: Set<String> = []
    @Published public var selectionIndex = 0
    /// Bumped whenever the selection resets so the list scrolls back to the top.
    @Published public private(set) var scrollToTopToken = 0
    @Published public private(set) var scopeLabel: String?
    @Published public private(set) var highlightTerms: [String] = []
    @Published public private(set) var isSearching = false
    @Published public private(set) var statusMessage: String?
    /// The global deadline hint is shown once per session, not on every keystroke.
    private var reportedSlowProviders = false
    @Published public private(set) var actionsMode = false
    @Published public private(set) var actionItems: [PaletteAction] = []
    private var actionsOwnerID: String?
    private var actionsOwner: PaletteItem?
    private var allActions: [PaletteAction] = []
    private var queryBeforeActions = ""
    /// Bumped on every scratchpad open/close so an in-flight load cannot write
    /// over newer text.
    private var scratchpadGeneration = 0
    /// The close-path save; the next open waits for it so it cannot read the
    /// snapshot from before the save.
    private var scratchpadSaveTask: Task<Void, Never>?
    @Published public var actionIndex = 0
    /// Which zone Tab, the arrows, Enter and Esc act on. The search field keeps
    /// the real keyboard focus in every zone so typing never stops working.
    @Published public var focusZone: LauncherZone = .search
    /// Derived views for the script dump and the older click handlers.
    public var railFocused: Bool {
        get { focusZone == .rail }
        set { focusZone = newValue ? .rail : (focusZone == .rail ? .search : focusZone) }
    }
    /// The secondary strip has keyboard focus; arrows switch group children.
    public var stripFocused: Bool {
        get { focusZone == .strip }
        set { focusZone = newValue ? .strip : (focusZone == .strip ? .search : focusZone) }
    }
    /// A provider opened without a trigger (the Apps rail row); plain text
    /// keeps filtering that provider until another scope is chosen.
    @Published public private(set) var scopeProviderID: String?
    @Published public private(set) var prompt: PromptState?
    @Published public var promptValue = ""
    @Published public private(set) var focusToken = 0
    /// Wider layout with a live preview pane; used by the clipboard hotkey.
    @Published public private(set) var previewEnabled = false
    @Published public private(set) var previewFocused = false
    @Published public private(set) var scratchpadActive = false
    @Published public private(set) var scratchpadNoteID: String?
    @Published public var scratchpadTitle = ""
    @Published public private(set) var terminalActive = false
    @Published public private(set) var terminalInitialCommand: String?
    /// Exit status of the pane's child; nil while it is running. Drives the end
    /// card so a finished session never looks like a hung one.
    @Published public private(set) var terminalExitCode: Int32?
    /// Bumped by Restart; the pane starts a fresh process when it changes.
    @Published public private(set) var terminalRestartToken = 0
    @Published public var scratchpadText = ""
    public var searchPosition: SearchPosition { configuration.searchPosition }
    /// Per-invocation multiplexer session name (e.g. `ssh-host`); nil uses the
    /// configured session.
    private var terminalSessionName: String?
    public var terminalSession: TerminalSessionConfig {
        var session = configuration.terminalSession
        if let terminalSessionName { session.name = terminalSessionName }
        return session
    }

    public var panel: PanelController?
    public var onReload: (() -> Void)?
    public var onOpenConfig: (() -> Void)?
    /// Opens Settings already scrolled to a search anchor, for trouble rows.
    public var onOpenSettingsAnchor: ((String) -> Void)?
    public var onOpenProviders: (() -> Void)?
    public var onQuit: (() -> Void)?
    /// Fired once after the first search has rows ready, so launch maintenance
    /// can stay off the store until the first query's reads are done.
    public var onFirstSearchCompleted: (() -> Void)?
    /// Applies a `theme.apply` row action through the app's theme picker.
    public var onApplyTheme: ((String) -> Void)?
    /// Opens the theme cards gallery from a `/theme` row action.
    public var onShowThemeCards: (() -> Void)?
    /// Applies a `/theme` palette to other apps through the theming engine.
    public var onApplyPaletteToApps: ((String) async -> Void)?
    /// Kernel capture services used by the bundled capture plugins.
    public var onCaptureState: (() -> CaptureHostState?)?
    public var onBeginCapture: ((String, Bool) async -> Bool)?
    public var onStopCaptureRecording: (() async -> String?)?
    public var onRecognizeLastScreenshot: ((Bool) async -> String?)?
    /// Captures the frontmost selection again for `/selection` retries.
    public var onReadSelection: (() -> Void)?
    /// Opens Ask with the selected text as the question.
    public var onAskSelection: ((String) -> Void)?
    private(set) var registry: ProviderRegistry
    private(set) var configuration: PaletteConfig
    private let paths: PalettePaths
    private let store: PaletteStore
    private let launcher: LauncherService
    private let pasteboard: PasteboardService
    private let themeManager: ThemeManager
    private let clipboardMonitor: ClipboardMonitor?

    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var partialSnapshots: [String: [PaletteItem]] = [:]
    private var previewTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var providerUpdateObserver: NSObjectProtocol?
    private var promptContinuation: CheckedContinuation<String?, Never>?
    private var resetting = false
    private var suppressSelectionReset = false
    /// Query plus rail scope the visible selection belongs to. A result refresh
    /// with the same key keeps the selected row; a changed key starts at row 0.
    private struct SearchKey: Equatable {
        var raw: String
        var scope: String?
    }
    private var selectionKey: SearchKey?
    private var hasShown = false
    private var hasCompletedFirstSearch = false

    public init(
        registry: ProviderRegistry,
        configuration: PaletteConfig,
        paths: PalettePaths,
        store: PaletteStore,
        launcher: LauncherService,
        pasteboard: PasteboardService,
        themeManager: ThemeManager,
        clipboardMonitor: ClipboardMonitor?
    ) {
        self.registry = registry
        self.configuration = configuration
        self.paths = paths
        self.store = store
        self.launcher = launcher
        self.pasteboard = pasteboard
        self.themeManager = themeManager
        self.clipboardMonitor = clipboardMonitor
        // A finished background walk re-runs the current query, so the
        // "Indexing files…" row is replaced without retyping.
        providerUpdateObserver = NotificationCenter.default.addObserver(
            forName: PluginHost.providerUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let id = note.object as? String else { return }
            Task { @MainActor in self?.providerDidUpdate(id) }
        }
    }

    private func providerDidUpdate(_ providerID: String) {
        guard panel?.isVisible == true else { return }
        let bound = registry.parser.parse(query).providerID == providerID
        guard bound || scopeProviderID == providerID else { return }
        scheduleSearch(debounce: false)
    }

    /// The text field's contents: `query` minus the `"/trigger "` token when
    /// the user is already typing inside a provider.
    public var visibleQuery: String {
        QueryDisplay(parser: registry.parser).visible(for: query)
    }

    /// True while the field is showing a resolved provider without its prefix.
    public var queryIsBound: Bool {
        registry.parser.parse(query).isBound
    }

    /// Backspace on the empty visible field drops the provider binding.
    public func clearBoundTrigger() {
        guard queryIsBound else { return }
        selectedIDs = []
        resetting = true
        query = ""
        resetting = false
        previewEnabled = false
        previewFocused = false
        scopeProviderID = nil
        resetSelection()
        scheduleSearch(debounce: false)
    }

    /// Applies an edit made in the text field to the internal query.
    public func editVisibleQuery(_ visible: String) {
        let next = QueryDisplay(parser: registry.parser)
            .query(forVisible: visible, previous: query)
        guard next != query else { return }
        query = next
    }

    public var selectedItem: PaletteItem? {
        guard items.indices.contains(selectionIndex) else { return nil }
        return items[selectionIndex]
    }

    public func isSelected(_ item: PaletteItem) -> Bool {
        item.isSelectable && selectedIDs.contains(item.id)
    }

    /// What the footer says Return will do; nil when Return does nothing.
    public var returnHint: String? {
        switch selectedItem?.returnRoute {
        case .settings: return "Fix in Settings"
        case .action(let action): return action.title
        case nil: return nil
        }
    }

    /// The pane only exists when there is a row and that row has preview
    /// content; setup and empty rows are not worth widening the panel for.
    public var previewVisible: Bool {
        previewEnabled && !items.isEmpty && selectedItem?.preview != nil
    }

    public func replace(registry: ProviderRegistry, configuration: PaletteConfig) {
        self.registry = registry
        self.configuration = configuration
        scheduleSearch()
    }

    // MARK: - Panel lifecycle

    public func panelDidShow() {
        focusToken += 1
        focusZone = .search
        hasShown = true
        scheduleSearch()
    }

    /// The dedicated clipboard hotkey opens straight into `/clip`, with the
    /// wide preview layout and no typing required.
    private var windowConfig: WindowConfig { configuration.window }

    public var previewLayout: PreviewPlacement {
        configuration.window.resolvedPreviewLayout(
            frameWidth: Double(configuration.window.launcherSize(for: screenSize).width)
        )
    }

    /// Top strip, left rail, or no provider switcher at all.
    public var providerBar: ProviderBarPlacement { configuration.window.providerBar }

    /// The strip only occupies height in top mode and only while it has chips.
    public var showsProviderBar: Bool {
        providerBar == .top && !railEntries.isEmpty
    }

    private var timerObserver: NSObjectProtocol?

    private var screenSize: CGSize {
        if let override = panel?.screenSizeOverride { return override }
        return (PanelController.screenUnderPointer() ?? panel?.panel.screen)?.visibleFrame.size
            ?? CGSize(width: 1440, height: 900)
    }

    public func openClipboard() {
        if terminalActive { closeTerminalPanel() }
        if scratchpadActive { closeScratchpad(save: true) }
        previewEnabled = true
        actionsMode = false
        actionItems = []
        selectedIDs = []
        query = "\(configuration.providerPrefix)clip "
        panelDidShow()
    }

    /// The Actions-for-selection hotkey captures context first, then opens
    /// straight into `/selection` with the compact list layout.
    public func openSelection() {
        if terminalActive { closeTerminalPanel() }
        if scratchpadActive { closeScratchpad(save: true) }
        previewEnabled = false
        actionsMode = false
        actionItems = []
        selectedIDs = []
        query = "\(configuration.providerPrefix)selection"
        panelDidShow()
    }

    /// A `palette://` link opens the launcher pre-filled with a query.
    public func openPalette(query newQuery: String) {
        if terminalActive { closeTerminalPanel() }
        if scratchpadActive { closeScratchpad(save: true) }
        previewEnabled = false
        actionsMode = false
        actionItems = []
        selectedIDs = []
        query = newQuery
        panelDidShow()
    }

    public func panelDidHide() {
        // The panel auto-hides when another app takes focus; that must keep a
        // half-written draft, not throw it away.
        if scratchpadActive {
            saveScratchpad()
        }
        searchTask?.cancel()
        previewTask?.cancel()
        isSearching = false
        cancelPrompt()
        actionsMode = false
        actionItems = []
        if !query.isEmpty {
            resetting = true
            query = ""
            resetting = false
        }
        // A fresh open starts at the top: dropping the list also drops the
        // scroll offset and any row restored by stableID.
        items = []
        partialSnapshots = [:]
        resetSelection()
        selectedIDs = []
        scopeLabel = nil
        highlightTerms = []
        previewEnabled = false
        previewFocused = false
        focusZone = .search
        scopeProviderID = nil
        terminalActive = false
        terminalSessionName = nil
        panel?.suppressAutoHide = false
    }

    public func requestFocus() {
        focusToken += 1
    }

    /// Refresh the visible list when the clipboard monitor records a new item.
    /// Re-run the current query, used after a forced vault refresh.
    public func refreshResults() {
        scheduleSearch(debounce: false)
    }

    public func clipboardDidChange() {
        guard !resetting, registry.parser.parse(query).providerID == "clip" else { return }
        scheduleSearch(debounce: false)
    }

    // MARK: - Searching

    private func queryDidChange(from oldValue: String) {
        guard !resetting, !scratchpadActive else { return }
        if actionsMode {
            applyActionFilter()
            return
        }
        if oldValue != query, !suppressSelectionReset {
            resetSelection()
        }

        // Bound searches can take a moment (Bitwarden, external processes).
        // Show the target provider immediately instead of stale global rows.
        let parsed = registry.parser.parse(query)
        if !parsed.isBound || parsed.providerID != items.first?.providerID {
            selectedIDs = []
        }
        if parsed.providerID != nil { setScopeProvider(nil) }
        // Preview is useful wherever a row has something worth showing:
        // clipboard, snippets, and path/project providers.
        let previewProvider = ["clip", "snip", "recent", "neo", "neof", "proj", "shots", "cheat", "atlas", "cron", "port"]
            .contains(parsed.providerID ?? "")
        if previewProvider {
            if !previewEnabled {
                previewEnabled = true
            }
        } else if previewEnabled {
            previewEnabled = false
            previewFocused = false
            panel?.suppressAutoHide = false
        }
        if parsed.isBound {
            // Keep the previous rows visible while the next query runs: clearing
            // on each keystroke made the list (and its preview) blink empty.
            if !parsed.keepsPreviousRows(previousProviderID: items.first?.providerID) {
                items = []
                selectionIndex = 0
                actionIndex = 0
            }
            highlightTerms = parsed.text
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
                .filter { !$0.isEmpty }
            if let providerID = parsed.providerID,
               let provider = registry.providers.first(where: { $0.descriptor.id == providerID }) {
                scopeLabel = provider.descriptor.name
            } else {
                scopeLabel = nil
            }
        } else {
            scopeLabel = nil
        }
        scheduleSearch()
    }

    /// Query or scope changed: start again on the first row and drop the key
    /// that would otherwise preserve a row across an asynchronous refresh.
    private func resetSelection() {
        selectionIndex = 0
        actionIndex = 0
        scrollToTopToken += 1
        selectionKey = nil
    }

    private func scheduleSearch(debounce: Bool = true) {
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        partialSnapshots = [:]
        let raw = query
        let scope = scopeProviderID
        let parsed = registry.parser.parse(raw)
        let pathQuery = scope != nil || parsed.isBound
        // Disk- and process-backed scopes need the long debounce; a cached
        // database or the in-memory catalogue answers in a few milliseconds,
        // and 120 ms there was most of the perceived latency.
        let instant: Set<String> = ["clip", "theme", "calc", "emoji", "snip", "cheat"]
        let delay: UInt64
        if !debounce {
            delay = 0
        } else if pathQuery {
            delay = instant.contains(parsed.providerID ?? "") ? 24_000_000 : 120_000_000
        } else {
            delay = 12_000_000
        }
        searchTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.performSearch(raw: raw, scope: scope, generation: generation)
        }
    }

    /// Publish a streaming provider's partial rows while the query is still
    /// running. Only the current query generation may update the visible list,
    /// and selection stays on the same stable id.
    private func applyPartial(
        _ update: RegistryPartialUpdate,
        raw: String,
        scope: String?,
        generation: Int
    ) {
        guard generation == searchGeneration, !actionsMode, isSearching else { return }
        let searchKey = SearchKey(raw: raw, scope: scope)
        let parsed = registry.parser.parse(raw)
        let bound = scope != nil || parsed.isBound
        let previousID = selectedItem?.stableID
        let keepsSelection = selectionKey == searchKey
        if bound {
            let rows = update.items
            guard !rows.isEmpty else { return }
            items = rows
            if keepsSelection, let previousID, let index = rows.firstIndex(where: { $0.stableID == previousID }) {
                selectionIndex = index
            } else if selectionKey == nil {
                selectionIndex = 0
                actionIndex = 0
            } else if !rows.isEmpty {
                selectionIndex = min(selectionIndex, rows.count - 1)
            }
            selectionKey = searchKey
            if let providerID = update.providerID.isEmpty ? (parsed.providerID ?? scope) : update.providerID,
               let provider = registry.providers.first(where: { $0.descriptor.id == providerID }) {
                scopeLabel = provider.descriptor.name
            }
            highlightTerms = parsed.text
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
                .filter { !$0.isEmpty }
            fillPreview()
        } else {
            partialSnapshots[update.providerID] = update.items
            let others = items.filter { $0.providerID != update.providerID }
            var rows = others + update.items
            rows.sort {
                if abs($0.score - $1.score) > 0.0001 { return $0.score > $1.score }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            guard !rows.isEmpty else { return }
            items = rows
            if keepsSelection, let previousID, let index = rows.firstIndex(where: { $0.stableID == previousID }) {
                selectionIndex = index
            } else if selectionKey == nil {
                selectionIndex = 0
                actionIndex = 0
            } else {
                selectionIndex = min(selectionIndex, max(0, rows.count - 1))
            }
            selectionKey = searchKey
            fillPreview()
        }
    }

    private func performSearch(raw: String, scope: String?, generation: Int) async {
        isSearching = true
        // `!keyword query` goes straight to a search engine; providers never
        // see it, and the list is the bang row (or the matching engines).
        let searchKey = SearchKey(raw: raw, scope: scope)
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("!") {
            let previousID = selectedItem?.stableID
            let rows = BangResolver.items(for: raw, engines: configuration.webSearchEngines)
            items = rows
            highlightTerms = raw.dropFirst()
                .split(whereSeparator: \.isWhitespace)
                .dropFirst()
                .map(String.init)
            let keepsSelection = actionsMode || selectionKey == searchKey
            if keepsSelection, let previousID, let index = rows.firstIndex(where: { $0.stableID == previousID }) {
                selectionIndex = index
            } else {
                resetSelection()
            }
            selectionKey = searchKey
            actionIndex = 0
            isSearching = false
            noteFirstSearchCompleted()
            return
        }
        let onPartial: @Sendable (RegistryPartialUpdate) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applyPartial(update, raw: raw, scope: scope, generation: generation)
            }
        }
        let result: RegistrySearchResult
        if let scope {
            result = await registry.search(providerID: scope, text: raw, selectedIDs: selectedIDs, onPartial: onPartial)
        } else {
            result = await registry.search(raw: raw, selectedIDs: selectedIDs, onPartial: onPartial)
        }
        guard !Task.isCancelled, generation == searchGeneration else { return }
        partialSnapshots = [:]

        let previousID = selectedItem?.stableID
        var boosts = (try? await store.frecencyBoosts(for: result.items.map(\.stableID))) ?? [:]
        // Learned ordering is a tie-breaker for a short plain query only; a
        // bound /trigger search or a scoped provider never learns or boosts.
        if scope == nil, !result.parsed.isBound, configuration.learningEnabled,
           let prefix = QueryMemory.learnablePrefix(result.parsed.text),
           let learned = try? await store.learnedBoosts(
                prefixHash: QueryMemory.digest(prefix),
                itemKeys: result.items.map(\.stableID)
           ) {
            for (stableID, boost) in learned { boosts[stableID, default: 0] += boost }
        }
        guard !Task.isCancelled else { return }
        let merged: [PaletteItem]
        if result.parsed.isBound {
            merged = result.items.map { item in
                var copy = item
                copy.score += boosts[item.stableID] ?? 0
                return copy
            }
        } else {
            merged = Ranking.merge(result.items, boosts: boosts)
        }

        // The empty-query screen is the app list: only apps and pinned items,
        // never unpinned web apps, sessions, or search suggestions. The Apps
        // rail row is the same list on purpose.
        let appOnly = result.parsed.providerID == "apps"
        let isEmptySearch = (!result.parsed.isBound || appOnly)
            && result.parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var visible: [PaletteItem]
        if isEmptySearch {
            // Pinned snapshots keep their original provider id (so their
            // normal actions still work); the unpin action marks them.
            let pins = merged.filter { item in
                item.actions.contains { $0.id == "unpin-item" }
            }
            let pinnedIDs = Set(pins.map(\.stableID))
            var apps = merged.filter {
                $0.providerID == "apps" && !pinnedIDs.contains($0.stableID)
            }
            switch configuration.appSort {
            case .alphabetical:
                apps.sort {
                    $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            case .frequent:
                let counts = (try? await store.useCounts(for: apps.map(\.stableID))) ?? [:]
                apps.sort {
                    let lhs = counts[$0.stableID] ?? 0
                    let rhs = counts[$1.stableID] ?? 0
                    if lhs != rhs { return lhs > rhs }
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            }
            visible = pins + apps
        } else {
            visible = merged
        }

        // Provider discovery belongs to plain searches only: typing "atlas"
        // should offer the Atlas source instead of a similarly named app.
        if !result.parsed.isBound {
            let providerRows = providerMatches(query: result.parsed.text)
            if !providerRows.isEmpty {
                visible = (visible + providerRows).sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
            }
        }

        items = visible
        selectedIDs.formIntersection(Set(visible.filter(\.isSelectable).map(\.id)))
        highlightTerms = result.parsed.text
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
        let keepsSelection = actionsMode || selectionKey == searchKey
        if keepsSelection, let previousID, let index = visible.firstIndex(where: { $0.stableID == previousID }) {
            selectionIndex = index
        } else {
            resetSelection()
        }
        selectionKey = searchKey
        if actionsMode {
            if !items.indices.contains(selectionIndex) {
                // An external refresh can empty the list while ⌘K is open.
                actionsMode = false
                actionItems = []
                allActions = []
                actionsOwner = nil
                actionsOwnerID = nil
                queryBeforeActions = ""
                actionIndex = 0
            } else if let owner = actionsOwnerID, items[selectionIndex].stableID != owner {
                actionsMode = false
                actionItems = []
                actionIndex = 0
            }
        } else {
            actionIndex = 0
        }
        isSearching = false

        if let providerID = result.parsed.providerID,
           let provider = registry.providers.first(where: { $0.descriptor.id == providerID }) {
            scopeLabel = provider.descriptor.name
        } else {
            scopeLabel = nil
        }

        if let diagnostic = result.diagnostics.first(where: { $0.level != .info }) {
            setStatus(diagnostic.message, duration: 6)
        }
        if !result.timedOutProviders.isEmpty, !reportedSlowProviders {
            reportedSlowProviders = true
            setStatus("Some sources are still loading — use a /trigger for the slow one", duration: 5)
        }
        noteFirstSearchCompleted()
        fillPreview()
    }

    private func noteFirstSearchCompleted() {
        guard !hasCompletedFirstSearch else { return }
        hasCompletedFirstSearch = true
        onFirstSearchCompleted?()
    }

    /// A preview that costs a process call (git status, a file digest) is
    /// fetched for the selected row only, after its list is already on screen.
    private func fillPreview() {
        previewTask?.cancel()
        guard previewEnabled, items.indices.contains(selectionIndex) else { return }
        let item = items[selectionIndex]
        guard let provider = registry.providers.first(where: { $0.descriptor.id == item.providerID })
            as? AsyncPreviewProviding else { return }
        let index = selectionIndex
        let stableID = item.stableID
        previewTask = Task { [weak self] in
            let preview = await provider.preview(for: item)
            guard let preview, let self, !Task.isCancelled,
                  self.items.indices.contains(index),
                  self.items[index].stableID == stableID else { return }
            self.items[index].preview = preview
        }
    }

    /// The bound provider has nothing to show because a tool is missing.
    public var missingToolHint: String? {
        let parsed = registry.parser.parse(query)
        guard parsed.isBound,
              let id = parsed.providerID,
              let provider = registry.providers.first(where: { $0.descriptor.id == id }),
              let missing = ProviderRequirements.missing(
                ProviderToolRequirements.requirements(for: provider)
              ).first else { return nil }
        return "\(provider.descriptor.name) needs \(missing.tool) — \(missing.install)"
    }

    // MARK: - Keyboard

    public func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let option = flags.contains(.option)
        let control = flags.contains(.control)
        let keyCode = event.keyCode
        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if terminalActive {
            if command, keyCode == 13 {
                closeTerminalPanel()
                panel?.hide(activatePrevious: false)
                return true
            }
            // Esc belongs to the running program; once the child is gone it
            // closes the pane like the end card's Close button.
            if keyCode == 53, terminalExitCode != nil {
                closeTerminalPanel()
                panel?.hide(activatePrevious: false)
                return true
            }
            return false
        }

        if scratchpadActive {
            if keyCode == 53 {
                closeScratchpad(save: true)
                return true
            }
            if command, keyCode == 36 || keyCode == 76 {
                copyScratchpad()
                return true
            }
            if command, characters == "s" {
                closeScratchpad(save: true)
                return true
            }
            return false
        }

        if option, characters == "p", previewEnabled {
            previewFocused.toggle()
            panel?.suppressAutoHide = previewFocused
            return true
        }
        if previewFocused {
            if keyCode == 53 {
                previewFocused = false
                panel?.suppressAutoHide = false
                return true
            }
            if control {
                switch characters {
                case "j": postPreviewScroll(dy: 40); return true
                case "k": postPreviewScroll(dy: -40); return true
                case "d": postPreviewScroll(dy: 300); return true
                case "u": postPreviewScroll(dy: -300); return true
                case "f": postPreviewScroll(dy: 600); return true
                case "b": postPreviewScroll(dy: -600); return true
                case "h": postPreviewScroll(dx: -60); return true
                case "l": postPreviewScroll(dx: 60); return true
                case "g":
                    postPreviewScroll(dy: flags.contains(.shift) ? .greatestFiniteMagnitude : -.greatestFiniteMagnitude)
                    return true
                default: break
                }
            }
        }

        // A prompt is modal: it owns Enter and Esc ahead of any focus zone.
        if prompt != nil {
            switch keyCode {
            case 53:
                cancelPrompt()
                return true
            case 36, 76:
                submitPrompt()
                return true
            default:
                return false
            }
        }

        let shift = flags.contains(.shift)
        // Plain keys belong to the zone; ⌘ combos (⌘⏎, ⌘K, ⌘1…9, ⌘Tab) stay
        // with the command block below.
        if !command {
            switch focusZone {
            case .strip:
                switch keyCode {
                case 123, 126:
                    moveGroupChild(by: -1)
                    return true
                case 124, 125:
                    moveGroupChild(by: 1)
                    return true
                case 36, 76:
                    // Enter confirms the child and hands the list the keyboard.
                    focusZone = .list
                    fillPreview()
                    return true
                case 48:
                    focusTab(forward: !shift)
                    return true
                case 53:
                    focusZone = .search
                    return true
                default:
                    break
                }
            case .rail:
                switch keyCode {
                case 125:
                    moveRail(by: 1)
                    return true
                case 126:
                    moveRail(by: -1)
                    return true
                case 36, 76:
                    focusZone = .list
                    fillPreview()
                    return true
                case 48:
                    focusTab(forward: !shift)
                    return true
                case 53:
                    focusZone = .search
                    return true
                default:
                    break
                }
            case .list:
                switch keyCode {
                case 125:
                    moveSelection(by: 1)
                    return true
                case 126:
                    moveSelection(by: -1)
                    return true
                case 36, 76:
                    if actionsMode { executeAction() } else { executePrimary() }
                    return true
                case 49:
                    if !actionsMode { toggleSelection(at: selectionIndex) }
                    return true
                case 48:
                    focusTab(forward: !shift)
                    return true
                case 53:
                    if actionsMode {
                        closeActions()
                    } else {
                        focusZone = .search
                    }
                    return true
                default:
                    break
                }
            case .search:
                break
            }
        }

        if command {
            switch keyCode {
            case 36, 76:
                executeSecondary()
                return true
            case 40:
                toggleActions()
                return true
            case 15:
                onReload?()
                setStatus("Reloaded configuration", duration: 2)
                return true
            case 43:
                onOpenConfig?()
                panel?.hide()
                return true
            case 13:
                panel?.hide()
                return true
            case 123:
                panel?.hide()
                return true
            case 48:
                cycleScope()
                return true
            default:
                if let number = Int(characters), (1...9).contains(number) {
                    let index = number - 1
                    if items.indices.contains(index) {
                        selectionIndex = index
                        executePrimary()
                    }
                    return true
                }
            }
            return false
        }

        switch keyCode {
        case 125:
            moveSelection(by: 1)
            return true
        case 126:
            moveSelection(by: -1)
            return true
        case 36, 76:
            if actionsMode { executeAction() } else { executePrimary() }
            return true
        case 48:
            focusTab(forward: !shift)
            return true
        case 53:
            if actionsMode {
                closeActions()
            } else if !query.isEmpty || scopeProviderID != nil {
                resetToPlainQuery()
                setScopeProvider(nil)
                scheduleSearch(debounce: false)
            } else {
                panel?.hide()
            }
            return true
        default:
            return false
        }
    }

    private func moveSelection(by delta: Int) {
        if actionsMode {
            guard !actionItems.isEmpty else { return }
            actionIndex = (actionIndex + delta + actionItems.count) % actionItems.count
            return
        }
        guard !items.isEmpty else { return }
        selectionIndex = (selectionIndex + delta + items.count) % items.count
        fillPreview()
    }

    /// Tab never changes the provider: it walks the focus zones and wraps.
    public func focusTab(forward: Bool) {
        guard !actionsMode else { return }
        focusZone = LauncherFocus.tab(
            from: focusZone,
            forward: forward,
            hasStrip: activeGroupEntry != nil
        )
        if focusZone == .list { fillPreview() }
    }

    // MARK: - Provider rail

    /// Everything, Apps, one row per group, then ungrouped providers.
    public var railEntries: [ProviderRailEntry] {
        ProviderRail.entries(for: registry.providers.map(\.descriptor))
    }

    /// The rail row for the current scope; a plain query is Everything.
    public var activeRailID: String {
        if let scopeProviderID { return scopeProviderID }
        guard let providerID = registry.parser.parse(query).providerID else {
            return ProviderRail.everythingID
        }
        return ProviderRail.railID(for: providerID, in: railEntries)
    }

    /// The group whose secondary strip belongs above the list, if any.
    public var activeGroupEntry: ProviderRailEntry? {
        let id = activeRailID
        return railEntries.first { $0.id == id && $0.isGroup }
    }

    public func selectRail(_ id: String) {
        guard let entry = railEntries.first(where: { $0.id == id }) else { return }
        stripFocused = false
        if entry.isGroup {
            setScopeProvider(nil)
            guard let first = entry.children.first else { return }
            resetToPlainQuery()
            query = registry.parser.prefix + first.trigger + " "
            scheduleSearch(debounce: false)
            return
        }
        if let scope = entry.scopeProviderID {
            resetToPlainQuery()
            setScopeProvider(scope)
            scheduleSearch(debounce: false)
            return
        }
        setScopeProvider(nil)
        if let trigger = entry.trigger {
            query = registry.parser.prefix + trigger + " "
        } else {
            resetToPlainQuery()
            scheduleSearch(debounce: false)
        }
    }

    private func setScopeProvider(_ next: String?) {
        guard scopeProviderID != next else { return }
        scopeProviderID = next
        resetSelection()
    }

    /// Switch inside the group strip, keeping whatever text follows the trigger.
    public func selectGroupChild(_ child: ProviderRailChild) {
        let text = registry.parser.parse(query).text
        setScopeProvider(nil)
        query = registry.parser.prefix + child.trigger + (text.isEmpty ? " " : " " + text)
    }

    public func moveGroupChild(by delta: Int) {
        guard let group = activeGroupEntry, !group.children.isEmpty else { return }
        let current = group.children.firstIndex { $0.id == activeProviderID } ?? 0
        let count = group.children.count
        let next = ((current + delta) % count + count) % count
        selectGroupChild(group.children[next])
    }

    private func resetToPlainQuery() {
        selectedIDs = []
        resetting = true
        query = ""
        resetting = false
        previewEnabled = false
        previewFocused = false
        resetSelection()
    }

    public func moveRail(by delta: Int) {
        let entries = railEntries
        guard !entries.isEmpty else { return }
        let current = entries.firstIndex(where: { $0.id == activeRailID }) ?? 0
        let next = ((current + delta) % entries.count + entries.count) % entries.count
        selectRail(entries[next].id)
    }

    public var activeTabID: String {
        activeRailID == ProviderRail.everythingID ? "apps" : activeProviderID
    }

    public var activeProviderID: String {
        if let scopeProviderID { return scopeProviderID }
        let parsed = registry.parser.parse(query)
        guard let providerID = parsed.providerID else { return "apps" }
        // A multi-trigger group highlights and scrolls its active child row.
        if let trigger = parsed.trigger,
           let child = railEntries
            .filter(\.isGroup)
            .flatMap(\.children)
            .first(where: { $0.providerID == providerID && $0.trigger.lowercased() == trigger.lowercased() }) {
            return child.id
        }
        return providerID
    }

    private func cycleScope() {
        let bound = registry.providers.filter {
            $0.descriptor.trigger != nil && !registry.globalProviderIDs.contains($0.descriptor.id)
        }
        guard !bound.isEmpty else { return }
        let parser = registry.parser
        let current = parser.parse(query).providerID
        let index = bound.firstIndex(where: { $0.descriptor.id == current }) ?? -1
        let next = bound[(index + 1) % bound.count]
        guard let trigger = next.descriptor.trigger else { return }
        let text = parser.parse(query).text
        query = parser.prefix + trigger + (text.isEmpty ? " " : " " + text)
    }

    // MARK: - Activation

    public func select(_ index: Int) {
        guard actionsMode == false, items.indices.contains(index) else { return }
        focusZone = .list
        selectionIndex = index
        fillPreview()
    }

    /// Space in the list and a click on the row's checkbox both land here.
    public func toggleSelection(at index: Int) {
        guard !actionsMode, items.indices.contains(index) else { return }
        let item = items[index]
        guard item.isSelectable else { return }
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
        scheduleSearch(debounce: false)
    }

    public func activate(_ index: Int) {
        select(index)
        executePrimary()
    }

    public func executePrimary() {
        guard let item = selectedItem else { return }
        switch item.returnRoute {
        case .settings(let anchor):
            if let onOpenSettingsAnchor {
                onOpenSettingsAnchor(anchor)
            } else {
                onOpenConfig?()
            }
            panel?.hide()
        case .action(let action):
            execute(item: item, action: action, learnQuery: learnableQuery)
        case nil:
            setStatus(item.noActionHint, duration: 3)
        }
    }

    public func executeSecondary() {
        guard let item = selectedItem, let action = item.secondaryAction else {
            setStatus("No secondary action", duration: 2)
            return
        }
        execute(item: item, action: action, learnQuery: learnableQuery)
    }

    /// The plain query text this activation may be learned under, if any.
    private var learnableQuery: String? {
        let parsed = registry.parser.parse(query)
        guard !actionsMode, scopeProviderID == nil, !parsed.isBound else { return nil }
        return QueryMemory.learnablePrefix(parsed.text)
    }

    /// The same list ⌘K shows, also used by a row's right-click menu.
    public func actions(for item: PaletteItem) -> [PaletteAction] {
        var actions = item.actions
        let pinID = item.providerID == "pins" ? "unpin-item" : "pin-item"
        if !actions.contains(where: { $0.id == "pin-item" || $0.id == "unpin-item" }) {
            actions.append(PaletteAction(
                id: pinID,
                title: pinID == "pin-item" ? "Pin to Palette" : "Unpin from Palette",
                kind: .custom,
                value: .text(item.stableID)
            ))
        }
        return actions
    }

    /// Runs an action for a row that is not the ⌘K owner (context menu).
    public func run(_ action: PaletteAction, on item: PaletteItem) {
        execute(item: item, action: action)
    }

    public func toggleActions() {
        if actionsMode {
            closeActions()
            return
        }
        guard let item = selectedItem else { return }
        actionsMode = true
        focusZone = .list
        actionsOwner = item
        actionsOwnerID = item.stableID
        allActions = actions(for: item)
        queryBeforeActions = query
        query = ""
        applyActionFilter()
    }

    /// Typing while the action list is open narrows that list.
    private func applyActionFilter() {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        actionItems = needle.isEmpty
            ? allActions
            : allActions.filter { Ranking.score(query: needle, candidate: $0.title) != nil }
        actionIndex = 0
    }

    private func closeActions() {
        actionsMode = false
        actionItems = []
        allActions = []
        actionsOwner = nil
        actionsOwnerID = nil
        actionIndex = 0
        let restored = queryBeforeActions
        queryBeforeActions = ""
        // Returning from actions restores the same query; keep its selected row.
        suppressSelectionReset = true
        query = restored
        suppressSelectionReset = false
    }

    public func executeAction() {
        guard actionsMode, actionItems.indices.contains(actionIndex), let item = actionsOwner else { return }
        let action = actionItems[actionIndex]
        closeActions()
        execute(item: item, action: action)
    }

    private func isTransientAction(_ action: PaletteAction) -> Bool {
        ["install", "login", "unlock", "add", "remove", "shortcut", "clear-shortcut", "pin-item", "unpin-item"].contains(action.id)
    }

    /// Socket-facing action runner: same side effects as the panel plus
    /// frecency only for a successful non-transient action.
    public func runSocketAction(item: PaletteItem, action: PaletteAction) async -> PaletteActionResult {
        let result = await perform(item: item, action: action)
        if result.ok {
            await registry.didPerform(item: item, action: action)
            if !isTransientAction(action) {
                try? await store.recordUse(stableID: item.stableID, provider: item.providerID)
            }
        }
        return result
    }

    private func execute(item: PaletteItem, action: PaletteAction, learnQuery: String? = nil) {
        let isTransient = isTransientAction(action)
        // Digest before the task runs: the query may change while it waits.
        let prefixHash = learnQuery.map(QueryMemory.digest)
        Task { [weak self] in
            guard let self else { return }
            // Act first: the frecency write must not sit between Enter and the
            // window opening or the clipboard being written.
            let result = await self.perform(item: item, action: action)
            if result.ok {
                await self.registry.didPerform(item: item, action: action)
            }
            if !isTransient {
                try? await self.store.recordUse(stableID: item.stableID, provider: item.providerID)
                if let prefixHash, self.configuration.learningEnabled {
                    try? await self.store.recordLearnedChoice(
                        prefixHash: prefixHash,
                        itemKey: item.stableID
                    )
                }
            }
        }
    }

    @discardableResult
    func perform(item: PaletteItem, action: PaletteAction) async -> PaletteActionResult {
        do {
            switch action.kind {
            case .openPath:
                guard let path = action.value.text else {
                    return PaletteActionResult(ok: false, message: "Action is missing a path")
                }
                let expanded = PathExpansion.expand(path)
                if case let .missing(message) = OpenPathPlan.plan(
                    path: path,
                    exists: FileManager.default.fileExists(atPath: expanded),
                    create: false
                ) {
                    setStatus(message, duration: 5)
                    return PaletteActionResult(ok: false, message: message)
                }
                launcher.openPath(path)
                panel?.hide(activatePrevious: false)
                return PaletteActionResult(ok: true)

            case .openPathWith:
                guard let value = action.value.object, let path = value["path"] else {
                    let message = "Action is missing a path"
                    setStatus(message, duration: 3)
                    return PaletteActionResult(ok: false, message: message)
                }
                let app = value["app"] ?? configuration.editorOpenWith
                let plan = OpenPathPlan.plan(
                    path: path,
                    exists: FileManager.default.fileExists(
                        atPath: PathExpansion.expand(path)
                    ),
                    create: value["create"] == "true"
                )
                switch plan {
                case .missing(let message):
                    setStatus(message, duration: 5)
                    return PaletteActionResult(ok: false, message: message)
                case .createAndOpen:
                    ensureFileExists(at: path)
                case .open:
                    break
                }
                let attempt: OpenAttempt
                do {
                    try launcher.openPath(path, with: app)
                    attempt = .succeeded
                } catch {
                    attempt = .failed(error.localizedDescription)
                }
                if attempt.hidesPanel {
                    panel?.hide(activatePrevious: false)
                    return PaletteActionResult(ok: true)
                } else if case let .failed(message) = attempt {
                    setStatus(message, duration: 8)
                    return PaletteActionResult(ok: false, message: message)
                }
                return PaletteActionResult(ok: true)

            case .openURL:
                let object = action.value.object
                guard let url = object?["url"] ?? action.value.text else {
                    return PaletteActionResult(ok: false, message: "Action is missing a URL")
                }
                let outcome: URLOpenOutcome
                if object?["mode"] == "app" {
                    outcome = await launcher.openWebApp(
                        url,
                        browser: object?["browser"] ?? configuration.webAppBrowser
                    )
                } else {
                    outcome = await launcher.openURL(url, with: object?["browser"])
                }
                // Hide only after something opened. A fallback keeps the panel up
                // long enough to say which browser took the link instead.
                switch outcome {
                case .opened:
                    panel?.hide(activatePrevious: false)
                    return PaletteActionResult(ok: true)
                case .failed:
                    let message = outcome.status ?? "Could not open the link"
                    setStatus(message, duration: 8)
                    return PaletteActionResult(ok: false, message: message)
                case .openedInDefault, .openedAsTab:
                    let message = outcome.status
                    if let message { setStatus(message, duration: 8) }
                    return PaletteActionResult(ok: true, message: message)
                }

            case .reveal:
                guard let path = action.value.text else {
                    return PaletteActionResult(ok: false, message: "Action is missing a path")
                }
                panel?.hide(activatePrevious: false)
                launcher.reveal(path)
                return PaletteActionResult(ok: true)

            case .copyText:
                guard let text = action.value.text else {
                    return PaletteActionResult(ok: false, message: "Action is missing text")
                }
                pasteboard.write(text: text, concealed: action.concealed, clearAfterMs: action.clearAfterMs ?? (action.concealed ? configuration.clipboard.clearAfterMs : nil))
                panel?.hide()
                return PaletteActionResult(ok: true)

            case .pasteText:
                guard let text = action.value.text else {
                    return PaletteActionResult(ok: false, message: "Action is missing text")
                }
                let previous = panel?.previousApplication
                let clearAfterMs = action.clearAfterMs ?? (action.concealed ? configuration.clipboard.clearAfterMs : nil)
                let plain = action.id == "paste-plain"
                let restore = configuration.clipboard.restoreAfterPaste
                await performPaste(into: previous) { route in
                    if plain {
                        return await pasteboard.pastePlain(
                            text: text,
                            concealed: action.concealed,
                            clearAfterMs: clearAfterMs,
                            restoreAfterPaste: restore,
                            into: previous,
                            route: route
                        )
                    }
                    return await pasteboard.paste(
                        text: text,
                        concealed: action.concealed,
                        clearAfterMs: clearAfterMs,
                        restoreAfterPaste: restore,
                        into: previous,
                        route: route
                    )
                }
                return PaletteActionResult(ok: true)

            case .copyImage:
                if let id = action.value.text, let image = try await store.clipboardImage(id: id) {
                    await pasteboard.writeAsync(image: image, concealed: action.concealed, clearAfterMs: action.clearAfterMs)
                    panel?.hide()
                    return PaletteActionResult(ok: true)
                } else {
                    let message = "That image is no longer stored"
                    setStatus(message, duration: 4)
                    return PaletteActionResult(ok: false, message: message)
                }

            case .pasteImage:
                // Clipboard rows carry a DB id; /shots rows pass a file path.
                if let id = action.value.text,
                   let image = try await store.clipboardImage(id: id) ?? NSImage(contentsOfFile: id)?.pngData() {
                    let previous = panel?.previousApplication
                    let clearAfterMs = action.clearAfterMs ?? (action.concealed ? configuration.clipboard.clearAfterMs : nil)
                    let restore = configuration.clipboard.restoreAfterPaste
                    await performPaste(into: previous, image: true) { route in
                        await pasteboard.paste(
                            image: image,
                            concealed: action.concealed,
                            clearAfterMs: clearAfterMs,
                            restoreAfterPaste: restore,
                            into: previous,
                            route: route
                        )
                    }
                    return PaletteActionResult(ok: true)
                } else {
                    let message = "That image is no longer stored"
                    setStatus(message, duration: 4)
                    return PaletteActionResult(ok: false, message: message)
                }

            case .copyFiles:
                guard let paths = action.value.list, !paths.isEmpty else {
                    return PaletteActionResult(ok: false, message: "Action is missing files")
                }
                pasteboard.write(files: paths, concealed: action.concealed, clearAfterMs: action.clearAfterMs)
                panel?.hide()
                return PaletteActionResult(ok: true)

            case .pasteFiles:
                guard let paths = action.value.list, !paths.isEmpty else {
                    return PaletteActionResult(ok: false, message: "Action is missing files")
                }
                let previous = panel?.previousApplication
                let clearAfterMs = action.clearAfterMs ?? (action.concealed ? configuration.clipboard.clearAfterMs : nil)
                let restore = configuration.clipboard.restoreAfterPaste
                await performPaste(into: previous) { route in
                    await pasteboard.paste(
                        files: paths,
                        concealed: action.concealed,
                        clearAfterMs: clearAfterMs,
                        restoreAfterPaste: restore,
                        into: previous,
                        route: route
                    )
                }
                return PaletteActionResult(ok: true)

            case .run:
                guard let argv = action.value.list, !argv.isEmpty else {
                    return PaletteActionResult(ok: false, message: "Action is missing a command")
                }
                try launcher.run(argv)
                panel?.hide(activatePrevious: false)
                return PaletteActionResult(ok: true)

            case .themeApply:
                guard let name = action.value.text, !name.isEmpty else {
                    let message = "Theme action is missing a theme id"
                    setStatus(message, duration: 3)
                    return PaletteActionResult(ok: false, message: message)
                }
                guard let onApplyTheme else {
                    let message = "Themes are not available"
                    setStatus(message, duration: 3)
                    return PaletteActionResult(ok: false, message: message)
                }
                onApplyTheme(name)
                if item.providerID == "theme" {
                    // Keep the browser open so the ACTIVE badge moves.
                    scheduleSearch(debounce: false)
                } else {
                    panel?.hide(activatePrevious: false)
                }
                return PaletteActionResult(ok: true)

            case .custom:
                if action.id == "term-open" {
                    openTerminalPanel()
                } else if action.id == "cmd-run-panel" || action.id == "connect-panel" {
                    guard let value = action.value.object,
                          let executable = value["executable"] else {
                        return PaletteActionResult(ok: false, message: "Action is missing an executable")
                    }
                    let parts = [executable] + (value["args"] ?? "").split(separator: "\u{1F}").map(String.init)
                    let line = parts.map(Self.shellQuote).joined(separator: " ")
                    let cwd = value["cwd"].flatMap { $0.isEmpty ? nil : $0 }
                    openTerminalPanel(
                        command: cwd.map { "cd \(Self.shellQuote($0)) && \(line)" } ?? line,
                        sessionName: value["session"]
                    )
                } else if action.id == "scratch-open" {
                    openScratchpad(noteID: nil, seed: action.value.text == "new" ? "" : nil)
                } else if action.id == "scratch-edit" {
                    guard let noteID = action.value.object?["id"] else {
                        return PaletteActionResult(ok: false, message: "Scratch note is missing an id")
                    }
                    openScratchpad(noteID: noteID, seed: nil)
                } else if action.id == "scratch-delete" {
                    try await registry.activate(item: item, action: action)
                    scheduleSearch(debounce: false)
                } else if action.id == "scratch-entry" {
                    guard let entryID = action.value.text,
                          let entry = try await store.clipboardEntry(id: entryID) else {
                        return PaletteActionResult(ok: false, message: "That clipboard entry is no longer stored")
                    }
                    openScratchpad(noteID: nil, seed: entry.text)
                } else if action.id == "snippet-scratch" {
                    guard let raw = action.value.text else {
                        return PaletteActionResult(ok: false, message: "Action is missing snippet text")
                    }
                    let expanded = SnippetExpansion.expand(
                        raw,
                        clipboard: NSPasteboard.general.string(forType: .string) ?? ""
                    )
                    openScratchpad(noteID: nil, seed: expanded)
                } else if action.id == "term-here" {
                    guard let path = action.value.object?["path"], !path.isEmpty else {
                        return PaletteActionResult(ok: false, message: "Action is missing a path")
                    }
                    openTerminalPanel(command: "cd \(Self.shellQuote(path))")
                } else if action.id == "cron-view-output" {
                    guard let scriptID = action.value.text,
                          let run = try await store.latestCronRun(scriptID: scriptID) else {
                        let message = "No runs recorded for \(item.title)"
                        setStatus(message, duration: 4)
                        return PaletteActionResult(ok: false, message: message)
                    }
                    let body = run.output.isEmpty ? "(no output)" : run.output
                    openScratchpad(noteID: nil, seed: "\(item.title) · \(run.summary)\n\n\(body)")
                } else if action.id == "clip-transform" {
                    guard let entryID = action.value.text else {
                        return PaletteActionResult(ok: false, message: "Clipboard action is missing an entry id")
                    }
                    query = registry.parser.prefix + "clip transform:" + entryID
                } else if action.id == "selection-retry" {
                    onReadSelection?()
                } else if action.id == "selection-ask" {
                    guard let question = action.value.text, !question.isEmpty else {
                        return PaletteActionResult(ok: false, message: "Selection is missing")
                    }
                    guard let onAskSelection else {
                        return PaletteActionResult(ok: false, message: "Ask is not available")
                    }
                    onAskSelection(question)
                } else if action.id == "quicklink-prompt" {
                    guard let template = action.value.object?["template"], !template.isEmpty else {
                        return PaletteActionResult(ok: false, message: "Quicklink is missing its URL template")
                    }
                    let linkTitle = action.value.object?["title"] ?? "Quicklink"
                    guard let input = await prompt(
                        kind: .text,
                        title: "Arguments for \(linkTitle)",
                        placeholder: "Arguments"
                    ) else {
                        return PaletteActionResult(ok: false, message: "Cancelled")
                    }
                    let clipboardText = await readClipboard(kind: .text, concealedOk: false)?.text ?? ""
                    let expanded = QuicklinkTemplate.expand(
                        template,
                        arguments: input,
                        context: QuicklinkExpansion(clipboard: clipboardText)
                    )
                    guard let expanded,
                          let url = URL(string: expanded),
                          let scheme = url.scheme?.lowercased(),
                          QuicklinkTemplate.allowedSchemes.contains(scheme) else {
                        let message = "Quicklink URL is not valid"
                        setStatus(message, duration: 6)
                        return PaletteActionResult(ok: false, message: message)
                    }
                    let outcome = await launcher.openURL(expanded, with: nil)
                    switch outcome {
                    case .opened:
                        panel?.hide(activatePrevious: false)
                        return PaletteActionResult(ok: true)
                    case .failed:
                        let message = outcome.status ?? "Could not open the link"
                        setStatus(message, duration: 8)
                        return PaletteActionResult(ok: false, message: message)
                    case .openedInDefault, .openedAsTab:
                        if let message = outcome.status { setStatus(message, duration: 8) }
                        return PaletteActionResult(ok: true, message: outcome.status)
                    }
                } else if action.id == "ask-settings" {
                    onOpenConfig?()
                    panel?.hide()
                } else if action.id == "open-settings" {
                    onOpenConfig?()
                    panel?.hide()
                } else if action.id == "retry" {
                    // Re-run the current query, e.g. after a dropped
                    // connection; the panel stays where it is.
                    scheduleSearch(debounce: false)
                } else if action.id == "enter-provider" {
                    guard let trigger = action.value.text else {
                        return PaletteActionResult(ok: false, message: "Action is missing a provider trigger")
                    }
                    query = registry.parser.prefix + trigger + " "
                } else if action.id == "pin-item" {
                    try await store.pinItem(item)
                    setStatus("Pinned \(item.title)", duration: 2)
                    scheduleSearch(debounce: false)
                } else if action.id == "ocr-pin-copy" || action.id == "ocr-pin-open" {
                    return await runPinnedImageOCR(item: item, openLink: action.id == "ocr-pin-open")
                } else if action.id == "unpin-item" {
                    try await store.unpinItem(id: item.stableID)
                    setStatus("Unpinned \(item.title)", duration: 2)
                    scheduleSearch(debounce: false)
                } else if item.providerID == "theme", action.id == "cards", let onShowThemeCards {
                    onShowThemeCards()
                    scheduleSearch(debounce: false)
                } else if item.providerID == "theme", action.id == "apply-palette", let onApplyPaletteToApps {
                    if let name = action.value.text { await onApplyPaletteToApps(name) }
                    scheduleSearch(debounce: false)
                } else {
                    try await registry.activate(item: item, action: action)
                    if ["review-selected", "review-all", "trash-selected", "move-selected", "copy-selected"].contains(action.id) {
                        selectedIDs = []
                    }
                    if keepsPanelOpen(item: item, action: action) {
                        scheduleSearch(debounce: false)
                    } else if action.id.contains("copy") {
                        panel?.hide()
                    } else {
                        panel?.hide(activatePrevious: false)
                    }
                }
                return PaletteActionResult(ok: true)
            }
        } catch let error as ProviderError where error == .cancelled {
            // Confirmation dismissed: keep the list and selection as they were.
            return PaletteActionResult(ok: false, message: "Cancelled")
        } catch is CancellationError {
            return PaletteActionResult(ok: false, message: "Cancelled")
        } catch {
            let message = error.localizedDescription
            setStatus(message, duration: 8)
            return PaletteActionResult(ok: false, message: message)
        }
    }

    /// One row per provider whose name or trigger matches the query. Bound
    /// searches never see these.
    private func providerMatches(query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return registry.providers.compactMap { provider in
            let descriptor = provider.descriptor
            guard let trigger = descriptor.trigger,
                  let score = Ranking.score(query: trimmed, candidate: "\(descriptor.name) \(trigger)")
            else { return nil }
            let icon = descriptor.icon.flatMap { raw -> IconSpec? in
                guard raw.hasPrefix("symbol:") else { return nil }
                return .symbol(String(raw.dropFirst("symbol:".count)))
            }
            return PaletteItem(
                id: "provider:\(descriptor.id)",
                title: descriptor.name,
                subtitle: "/\(trigger)",
                icon: icon ?? .symbol("square.grid.2x2"),
                badge: "PROVIDER",
                group: "Providers",
                score: score,
                actions: [PaletteAction(
                    id: "enter-provider",
                    title: "Open \(descriptor.name)",
                    kind: .custom,
                    value: .text(trigger)
                )],
                providerID: "providers",
                providerName: "Palette"
            )
        }
    }

    /// OCR for a pinned image. Pinned items keep the provider they came from,
    /// so the host reads the best available pixels instead of dispatching to a
    /// provider that may no longer have the row.
    private func runPinnedImageOCR(item: PaletteItem, openLink: Bool) async -> PaletteActionResult {
        guard let data = await pinnedImageData(for: item) else {
            let message = "No text found"
            setStatus(message, duration: 3)
            return PaletteActionResult(ok: false, message: message)
        }
        guard let recognition = try? await ImageTextRecognition.recognize(pngData: data) else {
            let message = "Text recognition failed"
            setStatus(message, duration: 3)
            return PaletteActionResult(ok: false, message: message)
        }
        if openLink {
            guard let raw = recognition.firstLink,
                  ImageTextRecognition.isOpenable(raw),
                  let url = URL(string: raw) else {
                let message = "No link found"
                setStatus(message, duration: 3)
                return PaletteActionResult(ok: false, message: message)
            }
            panel?.hide(activatePrevious: false)
            NSWorkspace.shared.open(url)
            return PaletteActionResult(ok: true)
        } else {
            let text = recognition.text
            guard !text.isEmpty else {
                let message = "No text found"
                setStatus(message, duration: 3)
                return PaletteActionResult(ok: false, message: message)
            }
            pasteboard.write(text: text)
            setStatus("Text copied (\(text.count) chars)", duration: 3)
            return PaletteActionResult(ok: true)
        }
    }

    private func pinnedImageData(for item: PaletteItem) async -> Data? {
        if item.providerID == "shots", item.id.hasPrefix("shot:") {
            let path = String(item.id.dropFirst("shot:".count))
            return try? Data(contentsOf: URL(fileURLWithPath: path))
        }
        if item.providerID == "clip", let data = try? await store.clipboardImage(id: item.id) {
            return data
        }
        if case let .image(base64, _, _) = item.preview {
            return Data(base64Encoded: base64)
        }
        return nil
    }

    private func keepsPanelOpen(item: PaletteItem, action: PaletteAction) -> Bool {
        switch item.providerID {
        case "theme", "clip", "ocr", "timer", "color":
            return true
        case "shots":
            // Copy and OCR report their outcome in the status line; capture
            // rows still hide.
            return action.id == "copy" || action.id.hasPrefix("ocr-")
        case "awake":
            return true
        case "web":
            return ["add", "remove", "shortcut", "clear-shortcut"].contains(action.id)
        case "cron":
            return ["add", "run", "toggle", "remove"].contains(action.id)
        case "bw", "bwu", "bwt", "bwn", "bwo":
            return ["install", "login", "unlock", "retry"].contains(action.id)
        case "lw", "lwc", "lwt":
            // Writes and creates report through notify; keep the list visible.
            return true
        case "atlas":
            return ["review", "review-selected", "review-all", "copy-path", "open-index"].contains(action.id)
        case "git":
            return ["status", "log", "stage", "commit", "pull", "push", "clear-output"].contains(action.id)
        case "proj":
            // Keep the list open so the new project or worktree shows up
            // immediately and its status/error stays readable.
            return ["clone-repo", "new-project", "new-worktree"].contains(action.id)
        case "github":
            if item.id.hasPrefix("ghb:"),
               ["fetch", "checkout", "create-worktree"].contains(action.id) {
                return true
            }
            return ["rerun", "cancel", "mark-done"].contains(action.id)
        default:
            return false
        }
    }

    // MARK: - Host bridge

    public func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        await presentPrompt(kind: kind, title: title, placeholder: placeholder, validation: .none)
    }

    public func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation
    ) async -> String? {
        await presentPrompt(kind: kind, title: title, placeholder: placeholder, validation: validation)
    }

    public func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        options: [String]
    ) async -> String? {
        await presentPrompt(
            kind: kind,
            title: title,
            placeholder: placeholder,
            validation: .none,
            options: options
        )
    }

    private func presentPrompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation,
        options: [String] = []
    ) async -> String? {
        if promptContinuation != nil {
            promptContinuation?.resume(returning: nil)
            promptContinuation = nil
        }
        return await withCheckedContinuation { continuation in
            promptContinuation = continuation
            if kind == .choice {
                if let placeholder, options.contains(placeholder) {
                    promptValue = placeholder
                } else {
                    promptValue = options.first ?? ""
                }
            } else {
                promptValue = ""
            }
            prompt = PromptState(
                kind: kind,
                title: title,
                placeholder: placeholder,
                validation: validation,
                options: options
            )
            panel?.suppressAutoHide = true
            focusToken += 1
        }
    }

    /// Inline reason the prompt cannot be accepted, read as the field changes.
    public var promptValidationMessage: String? {
        guard let prompt else { return nil }
        switch prompt.validation {
        case .none: return nil
        case .branchName: return BranchName.error(for: promptValue)
        }
    }

    public var canSubmitPrompt: Bool {
        guard let prompt else { return false }
        if prompt.kind == .confirm { return true }
        if prompt.kind == .choice { return !promptValue.isEmpty }
        return promptValidationMessage == nil
    }

    public func submitPrompt() {
        guard let prompt, canSubmitPrompt else { return }
        let value = prompt.kind == .confirm ? "true" : promptValue
        finishPrompt(value)
    }

    public func cancelPrompt() {
        guard prompt != nil else { return }
        finishPrompt(nil)
    }

    private func finishPrompt(_ value: String?) {
        let continuation = promptContinuation
        promptContinuation = nil
        prompt = nil
        promptValue = ""
        focusZone = .search
        panel?.suppressAutoHide = false
        panel?.activatePreviousOnHide = true
        continuation?.resume(returning: value)
        requestFocus()
    }

    public func notify(_ message: String) async {
        setStatus(message, duration: 4)
        await MainActor.run {
            if let panel, !panel.isVisible {
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
    }

    public func beginProgress(_ message: String) async {
        setStatus(message, duration: nil)
    }

    /// Setup rows opt in with `create: true`; create the empty file so the
    /// editor opens instead of the panel closing on a missing path.
    private func ensureFileExists(at path: String) {
        PathExpansion.ensureFileExists(at: path)
    }

    public func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        pasteboard.write(
            text: text,
            concealed: concealed,
            clearAfterMs: clearAfterMs ?? (concealed ? configuration.clipboard.clearAfterMs : nil)
        )
        setStatus(concealed ? "Copied securely (clears automatically)" : "Copied to clipboard", duration: 2)
        // Anything Palette copies on the user's behalf belongs in our own
        // history too (OCR, preview buttons, copy actions). Concealed copies
        // are deliberately never stored.
        if !concealed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try? await store.insertClipboard(text: text, maxEntries: configuration.clipboard.maxText)
        }
    }

    // MARK: - Host bridge plugin services

    public func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        if let message, !message.isEmpty { alert.informativeText = message }
        alert.addButton(withTitle: confirmTitle ?? "Continue")
        alert.addButton(withTitle: "Cancel")
        if destructive {
            alert.alertStyle = .warning
        }
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = multiple
        panel.canCreateDirectories = false
        let types = extensions.compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty { panel.allowedContentTypes = types }
        guard panel.runModal() == .OK else { return nil }
        let paths = panel.urls.map(\.path)
        return paths.isEmpty ? nil : paths
    }

    public func pickDirectory(title: String) async -> String? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK else { return nil }
        guard let path = panel.url?.path, !path.isEmpty else { return nil }
        return path
    }

    public func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult? {
        let pasteboard = NSPasteboard.general
        let concealed = pasteboard.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) != nil
        switch kind {
        case .text:
            let text = pasteboard.string(forType: .string)
            return ClipboardReadResult(
                text: concealed && !concealedOk ? nil : text,
                concealed: concealed
            )
        case .image:
            guard let data = pasteboard.data(forType: .png) ?? Self.pngData(from: pasteboard) else {
                return ClipboardReadResult(concealed: concealed)
            }
            return ClipboardReadResult(
                base64: concealed && !concealedOk ? nil : data.base64EncodedString(),
                concealed: concealed
            )
        case .files:
            return ClipboardReadResult(concealed: concealed)
        }
    }

    private static func pngData(from pasteboard: NSPasteboard) -> Data? {
        guard let tiff = pasteboard.data(forType: .tiff),
              let image = NSImage(data: tiff) else { return nil }
        return image.pngData()
    }

    public func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        let clear = clearAfterMs ?? (concealed ? configuration.clipboard.clearAfterMs : nil)
        pasteboard.write(text: text, concealed: concealed, clearAfterMs: clear)
        if !concealed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try? await store.insertClipboard(text: text, maxEntries: configuration.clipboard.maxText)
        }
    }

    public func writeClipboardImage(_ base64: String, concealed: Bool, clearAfterMs: Int?) async -> Bool {
        guard let data = Data(base64Encoded: base64) else { return false }
        let clear = clearAfterMs ?? (concealed ? configuration.clipboard.clearAfterMs : nil)
        await pasteboard.writeAsync(image: data, concealed: concealed, clearAfterMs: clear)
        return true
    }

    public func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        guard !command.isEmpty else { return false }
        let line = command.map(Self.shellQuote).joined(separator: " ")
        let full = cwd.flatMap { $0.isEmpty ? nil : "cd \(Self.shellQuote($0)) && \(line)" } ?? line
        do {
            try launcher.openTerminal(command: full, app: configuration.terminalApp)
            return true
        } catch {
            setStatus(error.localizedDescription, duration: 5)
            return false
        }
    }

    public func openPath(_ path: String) async -> Bool {
        let expanded = PathExpansion.expand(path)
        guard FileManager.default.fileExists(atPath: expanded) else {
            setStatus("No longer exists at \(path)", duration: 5)
            return false
        }
        launcher.openPath(path)
        return true
    }

    public func revealPath(_ path: String) async -> Bool {
        let expanded = PathExpansion.expand(path)
        guard FileManager.default.fileExists(atPath: expanded) else {
            setStatus("No longer exists at \(path)", duration: 5)
            return false
        }
        launcher.reveal(path)
        return true
    }

    public func currentTheme() async -> String? {
        themeManager.currentThemeID
    }

    public func listThemes() async -> [String] {
        ThemeLoader.catalog(
            themesDirectory: paths.themesDir,
            bundledThemesDirectory: ThemeLoader.bundledThemesDirectory
        ).map(\.name)
    }

    public func applyTheme(_ id: String) async -> Bool {
        guard let onApplyTheme else { return false }
        onApplyTheme(id)
        return true
    }

    public func isPanelOpen() async -> Bool {
        panel?.isVisible == true
    }

    public func captureState() async -> CaptureHostState? {
        onCaptureState?()
    }

    public func beginCapture(mode: String, annotate: Bool) async -> Bool {
        await onBeginCapture?(mode, annotate) ?? false
    }

    public func stopCaptureRecording() async -> String? {
        await onStopCaptureRecording?()
    }

    public func recognizeLastScreenshot(openLink: Bool) async -> String? {
        await onRecognizeLastScreenshot?(openLink)
    }

    // MARK: - Presentation support

    /// Picks the paste route, hides the panel only when the paste is
    /// automatic, and reports what the user must do otherwise. The panel stays
    /// up for a copy-only outcome so the status line is visible.
    private func performPaste(
        into app: NSRunningApplication?,
        image: Bool = false,
        deliver: (PasteTarget.Route?) async -> PasteOutcome
    ) async {
        let route = pasteboard.isAccessibilityTrusted
            ? PasteTarget.route(
                bundleID: app?.bundleIdentifier,
                menuAvailable: pasteboard.canPasteViaMenu(into: app),
                image: image
            )
            : nil
        // The target takes key while activation is polled; without this the
        // panel would auto-hide before a failed paste can report.
        panel?.suppressAutoHide = true
        let outcome = await deliver(route)
        panel?.suppressAutoHide = false
        if let message = outcome.fallbackStatus {
            // Nothing reached the target: keep the panel up so the user can
            // see what to do with the copy.
            setStatus(message, duration: 5)
        } else {
            panel?.hide(activatePrevious: false)
        }
    }

    public func setStatus(_ message: String, duration: TimeInterval? = nil) {
        statusTask?.cancel()
        statusMessage = message
        guard let duration else { return }
        statusTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self?.statusMessage == message { self?.statusMessage = nil }
            }
        }
    }

    /// Re-render the timer tab once a second so the countdown moves.
    public func observeTimerTicks() {
        guard timerObserver == nil else { return }
        timerObserver = NotificationCenter.default.addObserver(
            forName: TimerService.tickNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeTabID == "timer" else { return }
                self.scheduleSearch(debounce: true)
            }
        }
    }

    /// Width left for a result title after the rail, card/row insets, icon,
    /// badge and spacer. Err narrow so a long title is predicted to wrap.
    private var titleColumnWidth: CGFloat {
        let panelWidth = CGFloat(windowConfig.launcherSize(for: screenSize).width)
        let rail: CGFloat = providerBar == .left ? LauncherMetrics.railWidth : 0
        return max(120, panelWidth - LauncherMetrics.outerInset * 2 - rail
            - LauncherMetrics.cardGap - LauncherMetrics.innerPadding * 4 - 20 - 10 - 8 - 80)
    }

    /// True when the title cannot fit on one line at the current width; the
    /// row then renders two lines and reserves the extra height.
    public func titleWraps(_ item: PaletteItem) -> Bool {
        let width = (item.title as NSString).size(
            withAttributes: [.font: themeManager.theme.nsFont(size: themeManager.theme.typography.size)]
        ).width
        return width > titleColumnWidth
    }

    /// Width of the beside-list preview pane. ⌥P grows the pane, which takes
    /// the extra width out of the list area; the window itself never changes.
    public var previewPaneWidth: CGFloat {
        guard previewLayout == .beside, previewFocused else { return 300 }
        return max(300, min(640, windowConfig.launcherSize(for: screenSize).width - 420))
    }

    /// Height of the below-list preview pane. It hugs the selected preview's
    /// content up to a panel-relative cap; ⌥P expands it to the focused maximum
    /// inside the fixed frame, shrinking the list card instead of the window.
    public var previewPaneHeight: CGFloat {
        guard previewLayout == .below else { return 220 }
        let frame = windowConfig.launcherSize(for: screenSize)
        let desired = Self.desiredBelowPreviewHeight(
            for: selectedItem,
            contentWidth: belowPreviewContentWidth(for: frame),
            font: themeManager.theme.previewFont()
        )
        return PreviewLayoutMetrics.belowHeight(
            desired: desired,
            panelHeight: frame.height,
            focused: previewFocused
        )
    }

    private func belowPreviewContentWidth(for frame: CGSize) -> CGFloat {
        let rail: CGFloat = providerBar == .left
            ? LauncherMetrics.railWidth + LauncherMetrics.cardGap
            : 0
        return max(
            120,
            frame.width - LauncherMetrics.outerInset * 2 - rail - LauncherMetrics.innerPadding * 2
        )
    }

    /// Desired card height for a below-list preview before the panel-relative
    /// clamp. Kept pure and internal so unit tests can pin the content rules.
    static func desiredBelowPreviewHeight(
        for item: PaletteItem?,
        contentWidth: CGFloat,
        font: NSFont
    ) -> CGFloat {
        guard let item, let preview = item.preview else {
            return PreviewLayoutMetrics.minBelowHeight
        }
        let header = ClipboardPreviewPane.header(for: item)
        let chrome = PreviewLayoutMetrics.cardPadding * 2
            + PreviewLayoutMetrics.headerChrome(
                showsTitle: header.title != nil,
                showsSubtitle: header.subtitle != nil
            )
        switch preview {
        case .text(let value):
            let textWidth = max(60, contentWidth - PreviewLayoutMetrics.textInset * 2)
            // shortcut: measure only the first 2,000 characters; longer text already clamps to the max height.
            let sample = String(value.prefix(2_000))
            let bounds = (sample as NSString).boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            let body = ceil(bounds.height) + PreviewLayoutMetrics.textInset * 2 + 2
            return chrome + body
        case .image(_, let width, let height):
            let fit = PreviewLayoutMetrics.imageFitHeight(
                imageWidth: width,
                imageHeight: height,
                contentWidth: contentWidth
            )
            let body = fit > 0
                ? fit + PreviewLayoutMetrics.captionSpacing + PreviewLayoutMetrics.captionLineHeight
                : PreviewLayoutMetrics.singleFileBodyHeight
            return chrome + body
        case .document:
            return chrome + PreviewLayoutMetrics.documentBodyHeight
        case .files(let paths):
            if paths.count == 1, let path = paths.first {
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                if exists, !isDirectory.boolValue {
                    return chrome + PreviewLayoutMetrics.singleFileBodyHeight
                }
            }
            return chrome + PreviewLayoutMetrics.fileListBodyHeight(count: paths.count)
        }
    }

    public func openTerminalPanel(command: String? = nil, sessionName: String? = nil) {
        // A half-written note must survive the mode switch, not be dropped.
        if scratchpadActive { closeScratchpad(save: true) }
        scratchpadGeneration += 1
        terminalInitialCommand = command
        terminalSessionName = sessionName
        terminalExitCode = nil
        terminalActive = true
        scratchpadActive = false
        previewEnabled = false
        previewFocused = false
        actionsMode = false
        actionItems = []
        panel?.show()
        requestFocus()
    }

    public func closeTerminalPanel() {
        guard terminalActive else { return }
        terminalActive = false
        terminalExitCode = nil
        terminalSessionName = nil
        NotificationCenter.default.post(name: .paletteTerminalStop, object: nil)
        focusZone = .search
        resetting = true
        query = ""
        resetting = false
        resetSelection()
        scheduleSearch(debounce: false)
    }

    /// Called by the terminal pane when its child exits. The pane stays open so
    /// the last output can still be read.
    public func noteTerminalExited(_ code: Int32?) {
        guard terminalActive else { return }
        terminalExitCode = code
    }

    /// Runs the pane's initial command again after the child exited.
    public func restartTerminal() {
        guard terminalActive, terminalExitCode != nil else { return }
        terminalExitCode = nil
        terminalRestartToken += 1
    }

    /// True while the list (not the editor) is the visible scratchpad surface.
    public var scratchpadListActive: Bool {
        !scratchpadActive
            && registry.parser.parse(query).providerID == HotkeyTargets.scratchpadListTrigger
    }

    /// The ⌘⌥S target: the scratchpad provider's list, New Scratch Note first.
    public func openScratchpadList() {
        if terminalActive { closeTerminalPanel() }
        if scratchpadActive { closeScratchpad(save: true) }
        setScopeProvider(nil)
        resetToPlainQuery()
        resetting = true
        query = HotkeyTargets.scratchpadListQuery(prefix: registry.parser.prefix)
        resetting = false
        resetSelection()
        focusZone = .search
        panel?.show()
        requestFocus()
        scheduleSearch(debounce: false)
    }

    public func openScratchpad(noteID: String? = nil, seed: String? = nil) {        if terminalActive { closeTerminalPanel() }
        scratchpadGeneration += 1
        let generation = scratchpadGeneration
        panel?.show()
        scratchpadActive = true
        previewEnabled = false
        previewFocused = false
        scratchpadNoteID = noteID
        scratchpadTitle = ""
        scratchpadText = seed ?? ""
        previewFocused = false
        actionsMode = false
        actionItems = []

        if let noteID {
            Task { [weak self] in
                guard let self else { return }
                await self.scratchpadSaveTask?.value
                guard let note = try? await self.store.scratchNote(id: noteID) else { return }
                guard self.scratchpadGeneration == generation, self.scratchpadNoteID == noteID else { return }
                self.scratchpadTitle = note.title
                self.scratchpadText = note.text
            }
        } else if seed == nil {
            Task { [weak self] in
                guard let self else { return }
                await self.scratchpadSaveTask?.value
                if let note = try? await self.store.scratchNotes(limit: 1).first {
                    guard self.scratchpadGeneration == generation else { return }
                    self.scratchpadNoteID = note.id
                    self.scratchpadTitle = note.title
                    self.scratchpadText = note.text
                } else if let legacy = try? await self.store.metaValue("scratchpad.text"),
                          !legacy.isEmpty {
                    guard self.scratchpadGeneration == generation else { return }
                    self.scratchpadText = legacy
                }
            }
        }
        requestFocus()
    }

    public func closeScratchpad(save: Bool) {
        guard scratchpadActive else { return }
        scratchpadGeneration += 1
        let generation = scratchpadGeneration
        if save {
            let title = scratchpadTitle
            let text = scratchpadText
            let noteID = scratchpadNoteID
            if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                scratchpadSaveTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let note = try await self.store.saveScratchNote(
                            id: noteID,
                            title: title,
                            text: text
                        )
                        guard self.scratchpadGeneration == generation else { return }
                        self.scratchpadNoteID = note.id
                    } catch {
                        guard self.scratchpadGeneration == generation else { return }
                        // The close already happened, so bring the editor back
                        // rather than losing the unsaved draft.
                        self.setStatus(ScratchpadSave.failureStatus(for: error), duration: 6)
                        self.scratchpadActive = true
                        self.focusZone = .search
                        self.requestFocus()
                    }
                }
            }
        }
        scratchpadActive = false
        focusZone = .search
        panel?.suppressAutoHide = false
        resetting = true
        query = ""
        resetting = false
        resetSelection()
        scheduleSearch(debounce: false)
        requestFocus()
    }

    /// Saves the open draft under the note it was opened from, so reopening
    /// restores it instead of creating a duplicate note.
    private func saveScratchpad() {
        let title = scratchpadTitle
        let text = scratchpadText
        let noteID = scratchpadNoteID
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let note = try await self.store.saveScratchNote(
                    id: noteID,
                    title: title,
                    text: text
                )
                self.scratchpadNoteID = note.id
            } catch {
                self.setStatus(ScratchpadSave.failureStatus(for: error), duration: 6)
            }
        }
    }

    /// `applicationWillTerminate` cannot await, so block briefly on a detached
    /// save (the store actor is not main-actor bound) before the process exits.
    public func saveScratchpadOnTerminate() {
        let title = scratchpadTitle
        let text = scratchpadText
        let noteID = scratchpadNoteID
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let store = self.store
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            _ = try? await store.saveScratchNote(id: noteID, title: title, text: text)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    public func copyScratchpad() {
        pasteboard.write(text: scratchpadText)
        setStatus("Scratchpad copied", duration: 2)
        panel?.suppressAutoHide = false
    }

    public func pasteIntoScratchpad() {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            if scratchpadText.isEmpty {
                scratchpadText = text
            } else {
                scratchpadText += "\n" + text
            }
        }
    }

    public func clearScratchpad() {
        scratchpadText = ""
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func postPreviewScroll(dy: CGFloat = 0, dx: CGFloat = 0) {
        NotificationCenter.default.post(
            name: .palettePreviewScroll,
            object: nil,
            userInfo: ["dx": dx, "dy": dy]
        )
    }
}

enum ScratchpadSave {
    static func failureStatus(for error: Error) -> String {
        "Could not save the note: \(error.localizedDescription)"
    }
}
