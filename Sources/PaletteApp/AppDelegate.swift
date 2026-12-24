import AppKit
import Combine
import Foundation
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime
import ServiceManagement
import SwiftUI

final class HostBridgeProxy: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private weak var target: SearchController?

    func setTarget(_ target: SearchController) {
        lock.lock()
        self.target = target
        lock.unlock()
    }

    private func current() -> SearchController? {
        lock.lock()
        defer { lock.unlock() }
        return target
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        guard let target = current() else { return nil }
        return await target.prompt(kind: kind, title: title, placeholder: placeholder)
    }

    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation
    ) async -> String? {
        guard let target = current() else { return nil }
        return await target.prompt(
            kind: kind,
            title: title,
            placeholder: placeholder,
            validation: validation
        )
    }

    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        options: [String]
    ) async -> String? {
        guard let target = current() else { return nil }
        return await target.prompt(
            kind: kind,
            title: title,
            placeholder: placeholder,
            options: options
        )
    }

    func notify(_ message: String) async {
        guard let target = current() else { return }
        await target.notify(message)
    }

    func beginProgress(_ message: String) async {
        guard let target = current() else { return }
        await target.beginProgress(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        guard let target = current() else { return }
        await target.copyToClipboard(text, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        guard let target = current() else { return false }
        return await target.confirm(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            destructive: destructive
        )
    }

    func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult? {
        guard let target = current() else { return nil }
        return await target.readClipboard(kind: kind, concealedOk: concealedOk)
    }

    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        guard let target = current() else { return }
        await target.writeClipboardText(text, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    func writeClipboardImage(_ base64: String, concealed: Bool, clearAfterMs: Int?) async -> Bool {
        guard let target = current() else { return false }
        return await target.writeClipboardImage(base64, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        guard let target = current() else { return false }
        return await target.openTerminal(command: command, cwd: cwd, title: title)
    }

    func openPath(_ path: String) async -> Bool {
        guard let target = current() else { return false }
        return await target.openPath(path)
    }

    func revealPath(_ path: String) async -> Bool {
        guard let target = current() else { return false }
        return await target.revealPath(path)
    }

    func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]? {
        guard let target = current() else { return nil }
        return await target.pickFiles(title: title, multiple: multiple, extensions: extensions)
    }

    func pickDirectory(title: String) async -> String? {
        guard let target = current() else { return nil }
        return await target.pickDirectory(title: title)
    }

    func currentTheme() async -> String? {
        guard let target = current() else { return nil }
        return await target.currentTheme()
    }

    func listThemes() async -> [String] {
        guard let target = current() else { return [] }
        return await target.listThemes()
    }

    func applyTheme(_ id: String) async -> Bool {
        guard let target = current() else { return false }
        return await target.applyTheme(id)
    }

    func isPanelOpen() async -> Bool {
        guard let target = current() else { return false }
        return await target.isPanelOpen()
    }

    func captureState() async -> CaptureHostState? {
        guard let target = current() else { return nil }
        return await target.captureState()
    }

    func beginCapture(mode: String, annotate: Bool) async -> Bool {
        guard let target = current() else { return false }
        return await target.beginCapture(mode: mode, annotate: annotate)
    }

    func stopCaptureRecording() async -> String? {
        guard let target = current() else { return nil }
        return await target.stopCaptureRecording()
    }

    func recognizeLastScreenshot(openLink: Bool) async -> String? {
        guard let target = current() else { return nil }
        return await target.recognizeLastScreenshot(openLink: openLink)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var paths: PalettePaths!
    private var configuration: PaletteConfig!
    private var store: PaletteStore!
    private var themeManager: ThemeManager!
    private var themingEngine: ThemingEngine!
    private var restartPromptController: RestartPromptController?
    private var restartPromptCancellable: AnyCancellable?
    private var themingTimer: Timer?
    private var wallpaperFollow = WallpaperFollowState()
    private var autoWallpaperTimer: Timer?
    private var autoWallpaperTickInFlight = false
    /// Saves started by manual picks; the tick skips while one is pending so
    /// it cannot read the old rotation and restart it again.
    private var pendingManualResets = 0
    /// The picture Palette last put on the desktop; new Spaces/displays are
    /// re-spread to this one.
    private var intendedWallpaper: URL?
    private var wallpaperObservers: [NSObjectProtocol] = []
    private var respreadWorkItem: DispatchWorkItem?
    /// The deck's source toggle: explicit, one at a time, and the only place a
    /// theme apply runs while wallpaper colours are being switched off.
    private let paletteSourceSwitcher = ThemingSourceSwitcher()
    private var launcher: LauncherService!
    private var pasteboard: PasteboardService!
    private var clipboardMonitor: ClipboardMonitor?
    private var snippetExpander: SnippetAutoExpander?
    private var lastSnippetsModification: Date?
    private var registry: ProviderRegistry!
    /// Every loaded provider, including disabled ones, so Settings can edit
    /// their aliases and show their real names and triggers.
    private var allProviderInfo: [ProviderSettingsInfo] = []
    private let keepAwake = KeepAwakeService()
    private let timerService = TimerService()
    private var cronScheduler: CronScheduler?
    private var lastCronModification: Date?
    private let captureService = CaptureService()
    private var clamshellObserver: NSObjectProtocol?
    private var searchController: SearchController!
    private var panel: PanelController!
    /// Every live manager, keyed by the row id Settings uses.
    private var hotkeyManagers: [String: HotKeyManager] = [:]
    private var currentHotKey: HotKeySpec?
    private var hotKeyInstallTask: Task<Void, Never>?
    private var statusItem: NSStatusItem!
    private var statusPanel: StatusPanelController!
    private var themeGallery: ThemeGalleryWindowController?
    /// Cached so a panel render is synchronous; the countdown itself is
    /// computed from `endsAt`, and every panel open re-reads the service.
    private var keepAwakeStatus = KeepAwakeStatus()
    private var hostProxy: HostBridgeProxy!
    private var pluginStore: PluginStore?
    private var pluginHost: PluginHost?
    private var socketServer: PaletteSocketServer?
    private var pluginDiagnostics: [Diagnostic] = []
    private var allPluginInfos: [PluginInfo] = []
    private var lastPluginsSignature: Date?
    private var pluginChangeTask: DispatchWorkItem?
    private var appIndex: AppIndex!
    /// Bindable catalogue, rebuilt with the registry so provider ids never lie.
    private var catalogCommands: [CatalogCommand] = []
    private var recordingOptionsPanel: RecordingOptionsPanelController?
    private lazy var captureDisplayChooser: CaptureDisplayChooserController = {
        let controller = CaptureDisplayChooserController()
        controller.displayProvider = { [weak self] in
            self?.availableCaptureDisplays() ?? CaptureDisplays.active()
        }
        return controller
    }()
    /// Script-only fake display list so the multi-display chooser can be
    /// rendered and driven on a single-display machine.
    private var scriptCaptureDisplays: [CaptureDisplay]?
    /// Last device lists handed to the options panel. AVFoundation discovery is
    /// what makes the first press slow, so a recent list is reused for a few
    /// seconds and a stale one is filled in off-main.
    private struct RecordingDeviceSnapshot {
        var displays: [CaptureDisplay]
        var microphones: [(id: String, name: String)]
        var loadedAt: Date
    }
    private var recordingDevices: RecordingDeviceSnapshot?
    private var recordingDevicesTask: Task<Void, Never>?
    private let regionSelector = RegionSelectorController()
    private let recordingBoundaryCoordinator = RecordingBoundaryCoordinator()
    private let recordingBoundaryOverlay = RecordingBoundaryOverlay()
    private let recordingControlCoordinator = RecordingControlCoordinator()
    private let recordingControlBar = RecordingControlBar()
    private var recordingStatusTask: Task<Void, Never>?
    private var menuBarFlashActive = false
    private var lastCaptureURL: URL?
    private var lastRecordingURL: URL?
    private var lastScreenshotURL: URL?
    private var menuBarFlashTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private let screenshotHUD = ScreenshotHUD()
    private var annotateWindows: [AnnotateWindowController] = []
    private var mediaPreviews: [MediaPreviewWindowController] = []
    private let pinnedScreenshots = PinnedScreenshotManager()
    private var askWindow: AskWindowController?
    private var aboutWindow: AboutWindowController?
    private var systemIsShuttingDown = false
    private var askService: AskService?
    private var startupDiagnostics: [Diagnostic] = []
    /// Set when config.toml cannot be parsed; auto-apply must not overwrite it.
    private var configErrorMessage: String?
    /// The last parse error surfaced by a reload, so a watcher burst says it once.
    private var lastReportedConfigError: String?
    private var themeObserver: NSObjectProtocol?
    private var fileWatchers: [FSEventsWatcher] = []
    private var watcherSetupTask: Task<Void, Never>?
    private var autoWallpaperGeneration = 0
    private var updateInFlight = false
    private var maintenanceTimer: Timer?
    private var configChangeTask: DispatchWorkItem?
    private var maintenanceRunning = false
    private var launchMaintenanceTask: Task<Void, Never>?
    private let launchMaintenance = LaunchMaintenanceGate()
    /// Context captured by the Actions-for-selection hotkey; read by `/selection`.
    private let selectionBox = SelectionContextBox()
    /// `palette://` links that arrived before the panel existed.
    private var pendingPaletteURLs: [URL] = []
    private var pendingLaunchStatus: String?
    private var lastConfigModification: Date?
    private var lastThemesSignature: Date?
    private var lastProvidersSignature: Date?
    private var reloadInFlight = false
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var shouldShowOnboarding = false
    private enum LaunchPrompt { case homeIndexing, missingTools }
    private struct MissingToolNeed {
        let providerID: String
        let providerName: String
        let missing: [ProviderRequirement]
    }
    private var pendingLaunchPrompts: [LaunchPrompt] = []
    private var presentingLaunchPrompt = false
    private let updates = UpdateService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Shutdown and logout must never be blocked by the ⌘Q guard below.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        // Dock/undock or a resolution change must re-apply auto width and rows
        // immediately, not on the next open.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        // Finder launches inherit launchd's minimal PATH. Give child CLIs
        // (devx, bw, zellij) the Homebrew directories without changing tools
        // that already use absolute paths.
        let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let toolPath = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/opt/local/bin"]
            .filter { !existingPath.split(separator: ":").map(String.init).contains($0) }
        if !toolPath.isEmpty {
            setenv("PATH", (toolPath + [existingPath]).joined(separator: ":"), 1)
        }
        paths = PalettePaths.resolve()
        do {
            try paths.createDirectories()
        } catch {
            fputs("Palette: could not create directories: \(error)\n", stderr)
        }
        Log.shared.configure(url: paths.logFile)
        Log.shared.info("Palette launching from \(Bundle.main.bundlePath)", source: "app")
        let legacyBrowserFiles = ThemingEngine.removeLegacyBrowserThemeFiles(themeDir: paths.themeDir)
        if !legacyBrowserFiles.isEmpty {
            Log.shared.info(
                "Removed \(legacyBrowserFiles.count) leftover browser theming file(s): "
                    + legacyBrowserFiles.joined(separator: ", "),
                source: "theming"
            )
        }
        CrashReporter.install(url: paths.stateDir.appendingPathComponent("crash.log"))

        // One Palette at a time. A stale build or a second installed copy must
        // not leave two owners fighting over the global hotkeys.
        if ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] == nil,
           let bundleID = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != getpid() }) {
            Log.shared.warn("Another Palette is already running; activating it instead", source: "app")
            other.activate(options: [])
            NSApp.terminate(nil)
            return
        }

        let configResult = ConfigLoader.load(paths: paths)
        configuration = configResult.config
        startupDiagnostics = configResult.diagnostics
        startupDiagnostics.append(contentsOf: CronConfigLoader.load(from: paths.cronFile).diagnostics)
        configErrorMessage = configResult.parseError
        // The 2.20.0 catalogue cut pruned 793 theme files. A stored reference
        // to one is rewritten once here, so a picker choice, a theming theme or
        // a card favourite never points at a theme that no longer loads.
        let curationNotes = ThemeCuration.migrate(&configuration, themesDirectory: paths.themesDir)
        if !curationNotes.isEmpty {
            for note in curationNotes { Log.shared.warn(note, source: "theme") }
            pendingLaunchStatus = curationNotes.joined(separator: " ")
            do {
                try writeConfig(configuration)
            } catch {
                Log.shared.error(
                    "Could not save the migrated theme choice: \(error.localizedDescription)",
                    source: "theme"
                )
            }
        }
        captureService.stateFile = paths.stateDir.appendingPathComponent("recording.json")
        let recordingAdoption = captureService.adoptPendingRecording()
        let forceOnboarding = ProcessInfo.processInfo.environment["PALETTE_FORCE_ONBOARDING"] == "1"
        shouldShowOnboarding = (configResult.createdDefault || forceOnboarding)
            && (forceOnboarding || !UserDefaults.standard.bool(forKey: "onboardingCompleted"))
        if isScriptMode && !forceOnboarding {
            // A scripted run must never open a focus-stealing window or touch
            // the real onboarding flag. Forcing onboarding explicitly still
            // renders it so the harness can snapshot it.
            shouldShowOnboarding = false
        }
        ToolLocator.shared.configure(extraPaths: configuration.toolsPath)

        let fallbackDatabase = paths.stateDir.appendingPathComponent("palette-fallback.sqlite")
        do {
            store = try PaletteStore(path: paths.databaseFile.path)
            // A fallback from an old failed launch is stale once the real file
            // opens. Keep it, renamed, rather than merging histories (out of
            // scope for this release) or deleting user data silently.
            if FileManager.default.fileExists(atPath: fallbackDatabase.path) {
                let kept = fallbackDatabase.appendingPathExtension("bak")
                try? FileManager.default.removeItem(at: kept)
                do {
                    try FileManager.default.moveItem(at: fallbackDatabase, to: kept)
                    Log.shared.warn("Recovered from a fallback database; old file kept at \(kept.path)", source: "storage")
                    pendingLaunchStatus = "Recovered from a fallback database; the old file is kept at \(kept.path)"
                } catch {
                    Log.shared.warn("Could not archive the fallback database: \(error.localizedDescription)", source: "storage")
                }
            }
        } catch {
            Log.shared.error("Database failed: \(error.localizedDescription)", source: "app")
            do {
                store = try PaletteStore(path: fallbackDatabase.path)
                startupDiagnostics.append(Diagnostic(.warning, "Primary database unavailable; using \(fallbackDatabase.lastPathComponent).", source: "storage"))
            } catch {
                fputs("Palette: database unavailable: \(error)\n", stderr)
                NSApp.terminate(nil)
                return
            }
        }

        retireLegacySeededNeofProvider()
        seedCommandsFile()
        seedBookmarksFile()
        seedQuicklinksFile()
        launcher = LauncherService()
        pasteboard = PasteboardService()
        pasteboard.stateFile = paths.stateDir.appendingPathComponent("clipboard-clear.json")
        pasteboard.autoClearAfterMs = configuration.clipboard.autoClearSeconds * 1_000
        pasteboard.onPermissionPrompt = { SystemPermissionPromptGuard.shared.begin() }
        pasteboard.resumePendingClear()

        Log.shared.info("Accessibility trusted=\(pasteboard.isAccessibilityTrusted)", source: "app")
        if !pasteboard.isAccessibilityTrusted, !isScriptMode {
            // Make the permission gap visible instead of silently copying. A
            // scripted run must not raise a TCC prompt over the user's screen.
            pasteboard.requestAccessibility()
        }
        appIndex = AppIndex()
        hostProxy = HostBridgeProxy()

        let pluginsDatabase = paths.pluginsDatabaseFile
        do {
            pluginStore = try PluginStore(path: pluginsDatabase.path)
        } catch {
            startupDiagnostics.append(Diagnostic(
                .warning,
                "Plugin database unavailable: \(error.localizedDescription)",
                source: "plugins"
            ))
            let fallback = paths.stateDir.appendingPathComponent("plugins-fallback.sqlite")
            if let fallbackStore = try? PluginStore(path: fallback.path) {
                pluginStore = fallbackStore
                startupDiagnostics.append(Diagnostic(
                    .warning,
                    "Using \(fallback.lastPathComponent) for plugin grants.",
                    source: "plugins"
                ))
            }
        }
        if let pluginStore {
            let consent: PluginConsentHandler = { request in
                // Unattended runs can preseed the consent answer; script mode
                // never blocks on a modal sheet.
                switch ProcessInfo.processInfo.environment["PALETTE_PLUGIN_CONSENT"]?.lowercased() {
                case "allow", "allow_once", "allow-once":
                    return .allow
                case "deny":
                    return .deny
                default:
                    if ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] != nil {
                        return .deny
                    }
                }
                return await PluginPermissionPrompt.ask(request)
            }
            let host = PluginHost(
                bundledDirectory: paths.bundledResources()?.appendingPathComponent("Plugins", isDirectory: true),
                userDirectory: paths.pluginsDir,
                paths: paths,
                configuration: configuration.plugins,
                store: pluginStore,
                bridge: hostProxy,
                consent: consent,
                settings: pluginSettings()
            )
            pluginHost = host
            pluginDiagnostics = host.diagnostics
            allPluginInfos = host.pluginInfos()
        }

        cronScheduler = CronScheduler(
            configURL: paths.cronFile,
            store: store,
            executor: ShellCronExecutor(),
            notifier: SystemCronNotifier(),
            home: paths.home
        )

        themeManager = ThemeManager(paths: paths, selection: configuration.theme, store: store)
        themingEngine = ThemingEngine(
            paths: paths,
            themesDirectory: paths.themesDir,
            kitty: KittyRemoteControl(binary: ProcessInfo.processInfo.environment["PALETTE_KITTY"] ?? "kitty"),
            setSystemAppearance: { dark in await SystemAppearance.set(dark: dark) }
        )
        themingEngine.onAppliedPalette = { [weak self] palette, metadata in
            self?.paletteAppliedToOwnTheme(palette, metadata: metadata)
        }
        intendedWallpaper = themingEngine.wallpaperURLs.first
        restartPromptController = RestartPromptController(
            themeManager: themeManager,
            onRestart: { [weak self] in
                Task { @MainActor in await self?.themingEngine.restartAppsNow() }
            },
            onLater: { [weak self] in self?.themingEngine.dismissRestartPrompt() }
        )
        restartPromptCancellable = themingEngine.$restartPrompt
            .removeDuplicates()
            .sink { [weak self] prompt in
                Task { @MainActor in
                    guard let self else { return }
                    if let prompt {
                        self.restartPromptController?.show(prompt)
                    } else {
                        self.restartPromptController?.hide()
                    }
                }
            }
        // A display name saved by an older build never loads; rewrite it to the
        // theme file id now and persist so the next apply uses the real theme.
        migrateThemingThemeID()
        // Config overrides must apply on launch, not only after a reload.
        themeManager.typography = configuration.typography
        themeManager.searchPlaceholder = configuration.searchPlaceholder
        timerService.configure(sound: configuration.timer.sound, notifications: configuration.timer.notify)
        captureService.requestsPermission = !isScriptMode
        captureService.onPermissionPrompt = { SystemPermissionPromptGuard.shared.begin() }
        captureService.config = configuration.capture
        // A timer that outlived a quit resumes here; one that expired while the
        // app was closed announces itself once and is cleared.
        let timerAdoption = timerService.adopt(stateDir: paths.stateDir)
        captureService.onConfigChanged = { [weak self] capture in
            guard let self, self.configuration.capture != capture else { return }
            self.configuration.capture = capture
            do {
                try self.writeConfig(self.configuration)
            } catch {
                Log.shared.warn("Could not save the recording target: \(error.localizedDescription)", source: "capture")
            }
        }
        themeManager.reload()
        themeManager.onChange = { [weak self] theme in
            guard let self else { return }
            self.panel?.apply(theme: theme)
            self.applyThemeToCaptureWindows(theme)
        }
        themeManager.onSlowApply = { [weak self] _ in
            self?.searchController?.setStatus("Applying theme…")
        }

        let builtRegistry = buildRegistry()
        registry = builtRegistry
        // A badge left by an answer that landed while Palette was quitting
        // comes back with the chat that owns it.
        Task { [weak self] in
            guard let self, let askService = self.askService,
                  await askService.unseenChatID() != nil else { return }
            NSApp.dockTile.badgeLabel = "1"
        }
        // Warm `/edit` and `/neo` off the main thread: the walk is cached to
        // disk, so the first bound query after this launch is instant. The
        // whole-home walk waits for the one-time consent below.
        _ = askForHomeIndexingConsent(registry: builtRegistry)
        if ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] == nil {
            Task.detached(priority: .utility) {
                // Bound providers that shell out (Bitwarden's status probe)
                // warm once here so the first query does not pay for it. The
                // files plugins stay lazy so first launch never raises their
                // permission prompt before the user asks for /edit or /files.
                await builtRegistry.prewarm()
            }
        }
        searchController = SearchController(
            registry: registry,
            configuration: configuration,
            paths: paths,
            store: store,
            launcher: launcher,
            pasteboard: pasteboard,
            themeManager: themeManager,
            clipboardMonitor: nil
        )
        hostProxy.setTarget(searchController)
        searchController.onApplyTheme = { [weak self] name in
            self?.pickTheme(name)
        }
        searchController.onShowThemeCards = { [weak self] in
            self?.showThemeGallery()
        }
        searchController.onApplyPaletteToApps = { [weak self] name in
            guard let self else { return }
            let result = await self.applyPaletteToAppsNow(name)
            self.searchController?.setStatus(result.status, duration: 6)
            await self.pluginHost?.waitForBackgroundTasks()
        }
        searchController.onCaptureState = { [weak self] in
            self?.captureHostState()
        }
        searchController.onBeginCapture = { [weak self] mode, annotate in
            await self?.captureHostBeginCapture(mode: mode, annotate: annotate) ?? false
        }
        searchController.onStopCaptureRecording = { [weak self] in
            await self?.captureHostStopRecording()
        }
        searchController.onRecognizeLastScreenshot = { [weak self] openLink in
            await self?.captureHostRecognizeLastScreenshot(openLink: openLink)
        }
        searchController.onReadSelection = { [weak self] in
            self?.showSelectionActions()
        }
        searchController.onAskSelection = { [weak self] question in
            guard let self else { return }
            self.panel?.hide(activatePrevious: false)
            self.showAskWindow(question: question)
        }
        searchController.observeTimerTicks()
        searchController.onFirstSearchCompleted = { [weak self] in
            self?.launchMaintenance.markFirstSearchCompleted()
        }
        if case .expired = timerAdoption {
            searchController.setStatus("Timer finished while Palette was closed", duration: 8)
        }
        captureService.onStatus = { [weak self] message in
            self?.captureFeedback(message)
        }
        recordingBoundaryCoordinator.present = { [weak self] options in
            guard let self else { return }
            if let options {
                self.recordingBoundaryOverlay.show(options: options)
            } else {
                self.recordingBoundaryOverlay.hide()
            }
        }
        recordingControlCoordinator.present = { [weak self] _ in
            guard let self else { return }
            self.recordingControlBar.show(theme: self.themeManager.theme) { [weak self] in
                self?.stopRecording()
            }
        }
        recordingControlCoordinator.dismiss = { [weak self] in
            self?.recordingControlBar.hide()
        }
        captureService.onFailure = { [weak self] message in
            guard let self else { return }
            self.recordingBoundaryCoordinator.failed()
            self.recordingControlCoordinator.failed()
            self.stopRecordingStatusUpdates()
            self.captureService.annotateNextCapture = false
            self.statusPanel?.refreshSoon()
            self.captureFeedback(message)
        }
        captureService.onCopiedToPasteboard = { [weak self] copy in
            self?.recordPaletteCopy(copy)
        }
        captureService.onScreenshot = { [weak self] url in
            guard let self else { return }
            self.rememberCapture(url, recording: false)
            let forced = self.captureService.annotateNextCapture
            self.captureService.annotateNextCapture = false
            if forced || self.configuration.capture.editAfterCapture {
                self.openAnnotator(url)
                return
            }
            self.confirmCapture(url)
        }
        captureService.onRecordingStopped = { [weak self] stopped in
            guard let self else { return }
            self.recordingBoundaryCoordinator.stopped()
            self.recordingControlCoordinator.stopped()
            self.stopRecordingStatusUpdates()
            self.rememberCapture(stopped.url, recording: true)
            guard self.configuration.capture.previewRecording else { return }
            self.openMediaPreview(stopped.url, conversionPending: stopped.conversionPending)
        }
        captureService.onRecordingConversion = { [weak self] outcome in
            guard let self else { return }
            if case .converted(_, let final) = outcome {
                self.rememberCapture(final, recording: true)
            }
            for controller in self.mediaPreviews {
                controller.updateConversion(outcome)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .paletteAnnotateRequest,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let path = note.object as? String else { return }
            Task { @MainActor in self?.openAnnotator(URL(fileURLWithPath: path)) }
        }
        NotificationCenter.default.addObserver(
            forName: .palettePinRequest,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let path = note.object as? String else { return }
            Task { @MainActor in self?.pinScreenshot(URL(fileURLWithPath: path)) }
        }
        clamshellObserver = NotificationCenter.default.addObserver(
            forName: .paletteClamshellDropped,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.searchController.setStatus("Clamshell mode stopped; lid sleep is back on", duration: 6)
                self.searchController.refreshResults()
                await self.refreshKeepAwakeState()
            }
        }
        wireControllerCallbacks()
        buildPanel()
        startSocketServer()
        buildThemeGallery()
        buildMainMenu()
        installHotKey()
        checkDefaultProviderTools()
        configureClipboard()
        configureSnippetExpansion()
        buildStatusItem()
        updates.onAvailabilityChange = { [weak self] in self?.statusPanel?.refreshSoon() }
        updates.start(
            automatic: !isScriptMode && configuration.updates.automatic,
            configuredChannel: configuration.updates.channel
        )
        if case .adopted = recordingAdoption {
            statusPanel?.refreshSoon()
            searchController?.setStatus("Recording in progress", duration: nil)
        }
        if captureService.isRecording {
            startRecordingStatusUpdates()
        }

        installThemeObserver()
        installWallpaperObservers()
        configureWatchers()
        Task { [weak self] in await self?.cronScheduler?.start() }
        scheduleDatabaseMaintenance()
        showOnboardingIfNeeded()
        repairStaleThemingOnLaunch()
        restoreWallpaperOwnTheme()
        // Launching straight into follow mode must poll too; reload() alone
        // would leave desktop changes unseen until a settings change.
        configureThemingPolling()
        configureAutoWallpaper()

        if let firstError = startupDiagnostics.first(where: { $0.level == .error }) {
            searchController.setStatus(firstError.message, duration: nil)
        } else if let warning = startupDiagnostics.first(where: { $0.level == .warning }) {
            Log.shared.warn(warning.message, source: warning.source ?? "app")
        }
        if let pendingLaunchStatus {
            searchController.setStatus(pendingLaunchStatus, duration: nil)
        }

        Task { [weak self] in
            await self?.themeManager.restore()
        }
        // Adopt a caffeinate session and a clamshell guard that outlived the
        // last run, so Settings and the panel show what is really on.
        Task { [weak self] in
            await self?.keepAwake.restore()
            await self?.refreshKeepAwakeState()
            self?.searchController.refreshResults()
        }

        // Login-item and LaunchServices reconciliation shells out; keep it off
        // launch and the hotkey path, after the panel and first search are up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            Task.detached(priority: .utility) {
                await LoginItemReconciler.registerOnFirstLaunch()
            }
        }

        if !pendingPaletteURLs.isEmpty {
            let queued = pendingPaletteURLs
            pendingPaletteURLs = []
            for url in queued { handlePaletteURL(url) }
        }

        if ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.runScriptIfRequested()
            }
        } else if ProcessInfo.processInfo.environment["PALETTE_SHOW_ON_LAUNCH"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.panel.show()
                self?.captureSnapshotIfRequested()
            }
        }
    }

    /// Drives the real controller with synthetic key events for unattended
    /// smoke tests. Format: steps separated by ';', e.g.
    /// `show; query=/calc 2+2*3; wait=0.4; key=enter; wait=1; snapshot=/tmp/a.png`.
    /// `assert=`/`wait_until=`/`dump=`/`exit` make a run verifiable: the process
    /// exits non-zero when any assertion or step fails.
    private func runScriptIfRequested() {
        guard let script = ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] else { return }
        var steps = script.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        // `wait_until=<cond>;timeout=<s>` carries its own semicolon.
        var merged: [String] = []
        for step in steps {
            if let last = merged.last,
               last.hasPrefix("wait_until=") || last.hasPrefix("wait_file="),
               step.hasPrefix("timeout=") {
                merged[merged.count - 1] = last + ";" + step
            } else if !step.isEmpty {
                merged.append(step)
            }
        }
        steps = merged
        Log.shared.info(
            "Script mode: \(steps.count) steps, activation policy \(NSApp.activationPolicy() == .accessory ? "accessory" : "other"), appActive=\(NSApp.isActive)",
            source: "app"
        )
        Task { @MainActor [weak self] in
            for step in steps {
                guard let self else { return }
                if step == "show" {
                    self.panel.show()
                } else if step == "hide" {
                    self.panel.hide()
                } else if step == "toggle" {
                    self.panel.toggle()
                } else if step == "actions" {
                    self.searchController.toggleActions()
                } else if step == "shot" {
                    self.captureScreenshot()
                } else if step == "shot_region" {
                    self.captureScreenshot(mode: .region)
                } else if step == "rec" {
                    self.toggleRecording()
                } else if step == "clamshell" {
                    try? await self.keepAwake.setClamshell(true)
                } else if step == "awake_stop" {
                    await self.keepAwake.stop()
                } else if let value = step.dropPrefix("awake=") {
                    try? await self.keepAwake.start(duration: Double(value))
                } else if let value = step.dropPrefix("annotate=") {
                    self.openAnnotator(URL(fileURLWithPath: value))
                } else if let value = step.dropPrefix("annotate_export=") {
                    self.annotateExport(value)
                } else if let value = step.dropPrefix("cue=") {
                    self.confirmCapture(URL(fileURLWithPath: value))
                    try? await Task.sleep(nanoseconds: 400_000_000)
                } else if let value = step.dropPrefix("preview=") {
                    self.openMediaPreview(URL(fileURLWithPath: value))
                } else if let value = step.dropPrefix("ui_drag=") {
                    _ = await self.simulateDrag(value)
                } else if step == "close_windows" {
                    self.annotateWindows.forEach { $0.close() }
                    self.mediaPreviews.forEach { $0.close() }
                    self.pinnedScreenshots.closeAll()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                } else if step == "settings" {
                    self.showSettings()
                } else if step == "about" {
                    self.showAboutWindow()
                } else if let value = step.dropPrefix("settings_tab="), let index = Int(value) {
                    self.showSettings()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    NotificationCenter.default.post(name: .paletteSettingsTab, object: index)
                } else if let value = step.dropPrefix("settings_size=") {
                    let parts = value.lowercased().split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2 {
                        self.showSettings()
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        self.settingsWindow?.setContentSize(NSSize(width: parts[0], height: parts[1]))
                        self.settingsWindow?.center()
                    }
                } else if let value = step.dropPrefix("settings_jump=") {
                    self.showSettings()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    NotificationCenter.default.post(name: .paletteSettingsJump, object: value)
                } else if let value = step.dropPrefix("settings_search=") {
                    self.showSettings()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    NotificationCenter.default.post(name: .paletteSettingsSearch, object: value)
                } else if let value = step.dropPrefix("config=") {
                    let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2, var updated: PaletteConfig = self.configuration {
                        switch parts[0] {
                        case "provider_bar":
                            updated.window.providerBar = ProviderBarPlacement(rawValue: parts[1])
                                ?? updated.window.providerBar
                        default:
                            break
                        }
                        _ = self.applySettings(updated)
                    }
                } else if let value = step.dropPrefix("capability_select=") {
                    let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    if parts.count == 2, var updated: PaletteConfig = self.configuration {
                        let capability = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                        let id = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
                        if !capability.isEmpty {
                            if id.isEmpty {
                                updated.capabilitySelection.removeValue(forKey: capability)
                            } else {
                                updated.capabilitySelection[capability] = id
                            }
                            if let error = self.applySettings(updated) {
                                self.recordScriptFailure("capability_select: \(error)")
                            }
                        }
                    } else {
                        self.recordScriptFailure("capability_select expects <capability>=<plugin>")
                    }
                } else if let value = step.dropPrefix("plugin_toggle=") {
                    let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2, var updated: PaletteConfig = self.configuration {
                        let id = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                        var disabled = Set(updated.plugins.disabled.map { $0.lowercased() })
                        let enabled = ["on", "1", "true", "enable"].contains(parts[1].lowercased())
                        if enabled { disabled.remove(id) } else { disabled.insert(id) }
                        updated.plugins.disabled = disabled.sorted()
                        if let error = self.applySettings(updated) {
                            self.recordScriptFailure("plugin_toggle: \(error)")
                        }
                    } else {
                        self.recordScriptFailure("plugin_toggle expects <id>=<on|off>")
                    }
                } else if let value = step.dropPrefix("plugin_permissions=") {
                    let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2, let store = self.pluginStore {
                        let id = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                        let action = parts[1].lowercased()
                        let infos = self.pluginHost?.pluginInfos() ?? []
                        if let info = infos.first(where: { $0.id.lowercased() == id }),
                           let version = info.version {
                            do {
                                if action == "allow" {
                                    for permission in info.permissions {
                                        try await store.setDecision(
                                            .allow,
                                            pluginID: info.id,
                                            version: version,
                                            permission: permission
                                        )
                                    }
                                } else if action == "reset" {
                                    try await store.clearDecisions(pluginID: info.id, version: version)
                                } else {
                                    self.recordScriptFailure("plugin_permissions expects allow or reset")
                                }
                                NotificationCenter.default.post(
                                    name: .palettePluginPermissionsChanged,
                                    object: nil
                                )
                            } catch {
                                self.recordScriptFailure("plugin_permissions: \(error.localizedDescription)")
                            }
                        } else {
                            self.recordScriptFailure("plugin_permissions: unknown plugin '\(id)'")
                        }
                    } else {
                        self.recordScriptFailure("plugin_permissions expects <id>=<allow|reset>")
                    }
                } else if let value = step.dropPrefix("export_backup=") {
                    if !(await self.writeBackup(to: URL(fileURLWithPath: value))) {
                        self.recordScriptFailure("backup export failed")
                    }
                } else if let value = step.dropPrefix("screen_override=") {
                    let parts = value.lowercased().split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2 {
                        self.panel?.screenSizeOverride = CGSize(width: parts[0], height: parts[1])
                        NotificationCenter.default.post(
                            name: NSApplication.didChangeScreenParametersNotification,
                            object: nil
                        )
                    }
                } else if let value = step.dropPrefix("settings_edit=") {
                    let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    if parts.count == 2 {
                        NotificationCenter.default.post(
                            name: .paletteSettingsEdit,
                            object: [parts[0]: parts[1]]
                        )
                    }
                } else if step == "settings_clear_search" {
                    NotificationCenter.default.post(name: .paletteSettingsClearSearch, object: nil)
                } else if step == "clipboard" {
                    self.showClipboard()
                } else if step == "selection" {
                    self.showSelectionActions()
                } else if let value = step.dropPrefix("palette_url="), let url = URL(string: value) {
                    self.handlePaletteURL(url)
                } else if let value = step.dropPrefix("clipboard_test=") {
                    // Script-only: exercises the persisted clear window.
                    let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
                    let clearAfterMs = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
                    self.pasteboard.write(text: parts[0], concealed: true, clearAfterMs: clearAfterMs)
                } else if step == "scratchpad" {
                    self.searchController.openScratchpad()
                } else if step == "scratchlist" {
                    self.toggleScratchpad()
                } else if let value = step.dropPrefix("focus=") {
                    if let zone = LauncherZone(rawValue: value) {
                        self.searchController.focusZone = zone
                    } else {
                        self.recordScriptFailure("unknown focus zone '\(value)'")
                    }
                } else if let question = step.dropPrefix("askwindow=") {
                    self.showAskWindow(question: question)
                } else if step == "chatwindow" {
                    self.showAskWindow(question: "")
                } else if let value = step.dropPrefix("chatopen="), let index = Int(value) {
                    self.openSavedChat(at: index)
                } else if step == "ask_cancel" {
                    self.askWindow?.cancelRequest()
                } else if step == "asktoggle" {
                    self.toggleAskWindow()
                } else if step == "askclose" {
                    self.askWindow?.window?.close()
                } else if step == "quit" {
                    NSApp.terminate(nil)
                } else if step == "exit" {
                    self.finishScript()
                } else if let value = step.dropPrefix("theming_apply=") {
                    _ = await self.applyPaletteToAppsNow(value)
                } else if let value = step.dropPrefix("theming_wallpaper=") {
                    let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
                    guard let variant = WallpaperVariant(rawValue: parts[0]) else {
                        self.recordScriptFailure("theming_wallpaper: unknown variant '\(parts[0])'")
                        continue
                    }
                    if parts.count == 2, !parts[1].isEmpty {
                        self.themingEngine.wallpaperURLOverride = URL(fileURLWithPath: parts[1])
                    }
                    _ = await self.applyWallpaperPaletteNow(variant: variant)
                } else if let value = step.dropPrefix("live_capture_screen=") {
                    await self.liveCaptureScreen(to: value)
                } else if let value = step.dropPrefix("live_capture_window=") {
                    await self.liveCaptureWindow(spec: value)
                } else if let value = step.dropPrefix("wait_file=") {
                    let parts = value.split(separator: ";").map(String.init)
                    let path = parts.first ?? ""
                    let timeout = parts.dropFirst()
                        .first { $0.hasPrefix("timeout=") }
                        .flatMap { Double($0.dropFirst("timeout=".count)) } ?? 120
                    let deadline = Date().addingTimeInterval(timeout)
                    while !FileManager.default.fileExists(atPath: path), Date() < deadline {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                    if !FileManager.default.fileExists(atPath: path) {
                        self.recordScriptFailure("wait_file '\(path)' timed out after \(timeout)s")
                    }
                } else if let value = step.dropPrefix("dump=") {
                    self.writeScriptDump(to: value)
                } else if let value = step.dropPrefix("assert=") {
                    self.recordScriptFailure(self.scriptConditionFailure(value))
                } else if let value = step.dropPrefix("wait_until=") {
                    let parts = value.split(separator: ";").map(String.init)
                    let condition = parts.first ?? ""
                    let timeout = parts.dropFirst()
                        .first { $0.hasPrefix("timeout=") }
                        .flatMap { Double($0.dropFirst("timeout=".count)) } ?? 5
                    let deadline = Date().addingTimeInterval(timeout)
                    var failure = self.scriptConditionFailure(condition)
                    while failure != nil, Date() < deadline {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        failure = self.scriptConditionFailure(condition)
                    }
                    self.recordScriptFailure(
                        failure.map { "wait_until '\(condition)' timed out after \(timeout)s: \($0)" }
                    )
                } else if let value = step.dropPrefix("binding=") {
                    self.fireBinding(keys: value)
                } else if let value = step.dropPrefix("query=") {
                    self.searchController.query = value
                } else if let value = step.dropPrefix("rail=") {
                    self.searchController.selectRail(value)
                } else if step == "railfocus" {
                    self.searchController.railFocused = true
                } else if step == "refresh" {
                    self.searchController.refreshResults()
                } else if let value = step.dropPrefix("snapshot=") {
                    self.writeSnapshot(to: value)
                } else if let value = step.dropPrefix("probe=") {
                    self.scriptProbeResult = self.probeShortcut(value)
                } else if step == "record_options" || step == "recording_options" {
                    self.presentRecordingOptions()
                } else if let value = step.dropPrefix("recording_area=") {
                    guard let panel = self.recordingOptionsPanel else {
                        self.recordScriptFailure("recording_area: options panel is not open")
                        continue
                    }
                    switch value.lowercased() {
                    case "screen", "full": panel.scriptSetTarget(.screen)
                    case "display": panel.scriptSetTarget(.display)
                    case "selection", "region": panel.scriptSetTarget(.region)
                    default: self.recordScriptFailure("recording_area: unknown area '\(value)'")
                    }
                } else if let value = step.dropPrefix("recording_display=") {
                    if let panel = self.recordingOptionsPanel, let display = Int(value) {
                        panel.scriptSetDisplay(display)
                    } else {
                        self.recordScriptFailure("recording_display: options panel is not open")
                    }
                } else if let value = step.dropPrefix("recording_region=") {
                    if let panel = self.recordingOptionsPanel {
                        panel.scriptSetRegion(value)
                    } else {
                        self.recordScriptFailure("recording_region: options panel is not open")
                    }
                } else if let value = step.dropPrefix("recording_options_snapshot=") {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    if let view = self.recordingOptionsPanel?.snapshotView {
                        view.layoutSubtreeIfNeeded()
                        self.write(view: view, to: value)
                    } else {
                        self.recordScriptFailure("recording_options_snapshot: options panel is not open")
                    }
                } else if step == "region_selector" {
                    self.regionSelector.showScripted(
                        existing: self.recordingOptionsPanel?.scriptOptions.parsedRegion
                    )
                } else if let value = step.dropPrefix("region_selector_drag=") {
                    let numbers = value.split(separator: ",").compactMap { Double($0) }
                    if numbers.count == 4 {
                        self.regionSelector.scriptDrag(
                            from: CGPoint(x: numbers[0], y: numbers[1]),
                            to: CGPoint(x: numbers[2], y: numbers[3])
                        )
                    } else {
                        self.recordScriptFailure("region_selector_drag: expected x1,y1,x2,y2")
                    }
                } else if let value = step.dropPrefix("region_selector_snapshot=") {
                    if let view = self.regionSelector.snapshotView {
                        view.layoutSubtreeIfNeeded()
                        self.write(view: view, to: value)
                    } else {
                        self.recordScriptFailure("region_selector_snapshot: selector is not open")
                    }
                } else if step == "region_selector_confirm" {
                    if let region = self.regionSelector.scriptedRegion, let panel = self.recordingOptionsPanel {
                        panel.scriptSetRegion(region.formatted)
                    } else {
                        self.recordScriptFailure("region_selector_confirm: no selection")
                    }
                    self.regionSelector.scriptCancel()
                } else if step == "region_selector_cancel" {
                    self.regionSelector.scriptCancel()
                } else if step == "recording_control_show" {
                    self.recordingControlBar.show(
                        theme: self.themeManager.theme,
                        elapsed: 0,
                        onStop: {}
                    )
                } else if step == "recording_control_hide" {
                    self.recordingControlBar.hide()
                } else if let value = step.dropPrefix("recording_control_elapsed="), let seconds = Double(value) {
                    self.recordingControlBar.scriptSetElapsed(seconds)
                } else if let value = step.dropPrefix("recording_control_snapshot=") {
                    if let view = self.recordingControlBar.snapshotView {
                        view.layoutSubtreeIfNeeded()
                        self.write(view: view, to: value)
                    } else {
                        self.recordScriptFailure("recording_control_snapshot: control bar is not shown")
                    }
                } else if let value = step.dropPrefix("recording_boundary_snapshot=") {
                    let options = self.recordingOptionsPanel?.scriptOptions
                        ?? RecordingOptions(capture: self.captureService.config)
                    let screens = NSScreen.screens.map { screen in
                        BoundaryScreen(
                            frame: screen.frame,
                            displayID: (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                                .uint32Value
                        )
                    }
                    let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
                    let views = self.recordingBoundaryOverlay.scriptViews(
                        options: options,
                        screens: screens,
                        mainDisplayHeight: mainHeight,
                        selectedDisplayID: screens.first?.displayID
                    )
                    if let view = views.first {
                        view.layoutSubtreeIfNeeded()
                        self.write(view: view, to: value)
                    } else {
                        self.recordScriptFailure("recording_boundary_snapshot: no boundary for target")
                    }
                } else if let value = step.dropPrefix("capture_displays=") {
                    if value.isEmpty {
                        self.scriptCaptureDisplays = nil
                    } else {
                        let displays = self.parseScriptCaptureDisplays(value)
                        if displays.isEmpty {
                            self.recordScriptFailure("capture_displays: empty list")
                        }
                        self.scriptCaptureDisplays = displays
                    }
                } else if let value = step.dropPrefix("capture_chooser_snapshot=") {
                    if let view = self.captureDisplayChooser.snapshotView {
                        self.write(view: view, to: value)
                    } else {
                        self.recordScriptFailure("capture_chooser_snapshot: chooser is not open")
                    }
                } else if let value = step.dropPrefix("capture_chooser_select=") {
                    if let index = Int(value), self.captureDisplayChooser.scriptSelect(displayIndex: index) {
                        // Highlight moved.
                    } else {
                        self.recordScriptFailure("capture_chooser_select: no display \(value) in open chooser")
                    }
                } else if step == "capture_chooser_confirm" {
                    if !self.captureDisplayChooser.scriptConfirm() {
                        self.recordScriptFailure("capture_chooser_confirm: chooser is not open")
                    }
                } else if step == "capture_chooser_cancel" {
                    if !self.captureDisplayChooser.scriptCancel() {
                        self.recordScriptFailure("capture_chooser_cancel: chooser is not open")
                    }
                } else if let value = step.dropPrefix("last_capture=") {
                    let url = URL(fileURLWithPath: value)
                    self.rememberCapture(
                        url,
                        recording: ["mov", "mp4"].contains(url.pathExtension.lowercased())
                    )
                } else if let value = step.dropPrefix("capture_menu=") {
                    self.writeCaptureMenu(to: value)
                } else if let value = step.dropPrefix("window_snapshot=") {
                    if let ask = self.askWindow?.window {
                        // Include the titlebar: it is transparent, so only the
                        // frame view shows whether the title is legible.
                        self.write(view: ask.contentView?.superview ?? NSView(), to: value)
                    } else if let options = self.recordingOptionsPanel?.window {
                        self.write(view: options.contentView ?? NSView(), to: value)
                    } else if let hud = self.annotateWindows.last?.window
                        ?? self.mediaPreviews.last?.window {
                        self.write(view: hud.contentView ?? NSView(), to: value)
                    } else if let hudView = self.screenshotHUD.view {
                        self.write(view: hudView, to: value)
                    } else if let about = self.aboutWindow?.window {
                        // Include the titlebar, as the ask window does above.
                        self.write(view: about.contentView?.superview ?? NSView(), to: value)
                    } else if let other = NSApp.keyWindow ?? NSApp.windows.last(where: { $0.isVisible }) {
                        self.write(view: other.contentView ?? NSView(), to: value)
                    }
                } else if step == "statuspanel" {
                    self.statusPanel.show()
                } else if step == "statuspanelclose" {
                    self.statusPanel.hide()
                } else if let value = step.dropPrefix("statuspanel_snapshot=") {
                    self.writeStatusPanelSnapshot(to: value)
                } else if step == "themecards" {
                    self.showThemeGallery(mode: .colors)
                } else if let value = step.dropPrefix("themecards_size=") {
                    self.themeGallery?.scriptSize(value)
                } else if let value = step.dropPrefix("themecards_deal="), let progress = Double(value) {
                    self.themeGallery?.scriptDeal(progress)
                } else if let value = step.dropPrefix("themecards_mode=") {
                    self.themeGallery?.scriptMode(ThemeCardMode(rawValue: value) ?? .colors)
                } else if step == "themecardsclose" {
                    self.themeGallery?.hide()
                } else if step == "themecards_first" {
                    self.themeGallery?.scriptJumpToFirst()
                } else if step == "themecards_last" {
                    self.themeGallery?.scriptJumpToLast()
                } else if step == "themecards_next" {
                    self.themeGallery?.scriptMove(1)
                } else if step == "themecards_prev" {
                    self.themeGallery?.scriptMove(-1)
                } else if let value = step.dropPrefix("themecards_filter=") {
                    self.themeGallery?.scriptFilter(value)
                } else if step == "themecards_tab" {
                    self.themeGallery?.scriptToggleFavouritesView()
                } else if step == "themecards_favourite" {
                    self.themeGallery?.scriptToggleFavourite()
                } else if step == "themecards_apply" {
                    self.themeGallery?.scriptApply()
                } else if step == "themecards_preview" {
                    self.themeGallery?.scriptPreview()
                } else if step == "themecards_previewclose" {
                    self.themeGallery?.scriptPreviewClose()
                } else if let value = step.dropPrefix("themecards_snapshot=") {
                    self.writeThemeDeckSnapshot(to: value)
                } else if step == "theme_cards" {
                    self.showThemeGallery(mode: .colors)
                } else if let value = step.dropPrefix("theme_cards_mode="), let mode = ThemeCardMode(rawValue: value) {
                    self.themeGallery?.scriptMode(mode)
                } else if let value = step.dropPrefix("theme_cards_select="), let index = Int(value) {
                    self.themeGallery?.scriptSelect(index)
                } else if step == "theme_cards_choose" {
                    if self.themeGallery?.scriptChoose() != true {
                        self.recordScriptFailure("theme_cards_choose: no wallpaper card in front")
                    }
                } else if let value = step.dropPrefix("theme_cards_snapshot=") {
                    self.writeThemeDeckSnapshot(to: value)
                } else if step == "palettemenu" {
                    self.showPaletteMenuProbe()
                } else if step == "palettemenu_long" {
                    self.showPaletteMenuProbe(long: true)
                } else if let value = step.dropPrefix("palette_menu=") {
                    self.showScriptedPaletteMenu(value)
                } else if step == "palettemenu_stress" {
                    self.showPaletteMenuProbe(rows: 942)
                } else if let value = step.dropPrefix("palettemenu_rows="), let rows = Int(value) {
                    self.showPaletteMenuProbe(rows: rows)
                } else if step == "palettemenu_scroll" {
                    await PaletteMenuController.shared.scriptScrollPage()
                } else if step == "palettemenu_scroll_up" {
                    await PaletteMenuController.shared.scriptScrollPage(up: true)
                } else if let value = step.dropPrefix("palettemenu_key=") {
                    PaletteMenuController.shared.scriptKey(value)
                } else if let value = step.dropPrefix("palettemenu_filter=") {
                    PaletteMenuController.shared.scriptFilter(value)
                } else if step == "palettemenuclose" {
                    PaletteMenuController.shared.hide()
                } else if step == "palettemenu_probe" {
                    self.runPaletteMenuHotkeyProbe()
                } else if let value = step.dropPrefix("palettemenu_snapshot=") {
                    if let view = PaletteMenuController.shared.window?.contentView {
                        self.write(view: view, to: value)
                    }
                } else if let value = step.dropPrefix("settings_snapshot=") {
                    self.writeSettingsSnapshot(to: value)
                } else if let value = step.dropPrefix("onboarding_snapshot=") {
                    self.writeOnboardingSnapshot(to: value)
                } else if step == "onboarding_skip" {
                    self.skipOnboarding()
                } else if let value = step.dropPrefix("term=") {
                    self.searchController.openTerminalPanel(command: value.isEmpty ? nil : value)
                } else if step == "term_restart" {
                    self.searchController.restartTerminal()
                } else if let value = step.dropPrefix("prompt=") {
                    self.searchController.promptValue = value
                } else if let value = step.dropPrefix("wait=") {
                    let seconds = Double(value) ?? 0.3
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                } else if let value = step.dropPrefix("key=") {
                    if let event = self.syntheticKey(value) {
                        // A menu, chooser or the status panel owns the keyboard
                        // while open, like the real non-activating panels do.
                        let handled = (self.captureDisplayChooser.isOpen
                            && self.captureDisplayChooser.scriptKey(event))
                            || (self.recordingOptionsPanel?.isOpen == true
                                && self.recordingOptionsPanel?.scriptKey(event) == true)
                            || (PaletteMenuController.shared.isOpen
                                && PaletteMenuController.shared.scriptKey(event))
                            || (self.statusPanel?.isOpen == true
                                && self.statusPanel.scriptKey(event))
                            || (self.themeGallery?.isOpen == true
                                && self.themeGallery?.scriptKey(event) == true)
                        if !handled {
                            _ = self.searchController.handleKey(event)
                        }
                    }
                } else {
                    Log.shared.warn("Unknown script step: \(step)", source: "app")
                    self.recordScriptFailure("unknown step '\(step)'")
                }
            }
        }
    }

    /// Script hook: fires a configured binding by its key, through the same
    /// `performBinding` path the Carbon hotkey uses.
    /// Script-only: opens a menu panel with fixed rows so a run can prove it
    /// does not activate the app and that work still happens while it is open.
    /// `rows` builds a stress menu larger than the catalogue ever gets.
    private func showPaletteMenuProbe(long: Bool = false, rows: Int = 0) {
        var items: [PaletteMenuItem] = [
            PaletteMenuItem(id: "one", title: "Probe One", shortcut: "⌘1", checked: true),
            .separator("probe-separator"),
            PaletteMenuItem(id: "two", title: "Probe Two"),
            PaletteMenuItem(id: "off", title: "Disabled", enabled: false),
        ]
        if long {
            items = (1...60).map {
                PaletteMenuItem(id: "long-\($0)", title: "Font \($0)", checked: $0 == 50)
            }
        } else if rows > 0 {
            items = (1...rows).map {
                PaletteMenuItem(id: "row-\($0)", title: "Theme \($0)", checked: $0 == rows / 2)
            }
        }
        PaletteMenuController.shared.show(
            items: items,
            at: NSEvent.mouseLocation,
            theme: themeManager.theme
        ) { id in
            Log.shared.info("Palette menu probe selected \(id)", source: "app")
        }
    }

    /// Stands in for a global hotkey callback: a native menu's tracking loop
    /// would hold this until the menu closed.
    private func runPaletteMenuHotkeyProbe() {
        let open = PaletteMenuController.shared.isOpen
        paletteMenuProbeRuns += 1
        Log.shared.info(
            "Hotkey callback ran while palette menu open=\(open), appActive=\(NSApp.isActive)",
            source: "app"
        )
    }

    /// Script-only: opens the same rows a real control builds, so a flow can
    /// count them and drive the arrows. Ids: `probe` (fixed rows with a
    /// separator and a disabled row), `picker` (a PaletteMenuPicker menu) and
    /// `engine_browser` (the web-search engine's browser picker).
    private func showScriptedPaletteMenu(_ id: String) {
        let items: [PaletteMenuItem]
        switch id {
        case "picker":
            items = paletteMenuPickerItems(
                choices: [
                    PaletteMenuChoice(value: "png", label: "PNG", heading: "Images"),
                    PaletteMenuChoice(value: "jpg", label: "JPG"),
                    PaletteMenuChoice(value: "gif", label: "GIF"),
                ],
                selected: "png"
            )
        case "engine_browser":
            items = EngineBrowserMenu.items(
                browser: "",
                browsers: BrowserCatalog.activeBrowsers(),
                appMode: false
            )
        case "probe":
            items = [
                PaletteMenuItem(id: "probe-one", title: "Probe One", checked: true),
                .separator("probe-gap"),
                PaletteMenuItem(id: "probe-off", title: "Disabled", enabled: false),
                PaletteMenuItem(id: "probe-two", title: "Probe Two"),
                PaletteMenuItem(id: "probe-three", title: "Probe Three"),
            ]
        default:
            recordScriptFailure("unknown palette menu '\(id)'")
            return
        }
        PaletteMenuController.shared.show(
            items: items,
            at: NSEvent.mouseLocation,
            theme: themeManager.theme
        ) { selected in
            Log.shared.info("Palette menu probe selected \(selected)", source: "app")
        }
    }

    private func fireBinding(keys: String) {
        let normalized = keys.trimmingCharacters(in: .whitespaces).lowercased()
        guard let binding = configuration.bindings.first(where: {
            $0.keys.trimmingCharacters(in: .whitespaces).lowercased() == normalized
        }) else {
            recordScriptFailure("binding '\(keys)' not found")
            return
        }
        performBinding(binding)
    }

    // MARK: - Script assertions

    private var scriptProbeResult = ""
    private var paletteMenuProbeRuns = 0

    /// Script hook: run the same availability check a recorder uses against
    /// the configured keys, including the nine built-ins.
    private func probeShortcut(_ keys: String) -> String {
        guard let spec = HotKeySpec.parse(keys) else { return "Invalid shortcut" }
        let owned = [
            configuration.hotkey, configuration.clipboardHotkey,
            configuration.terminalHotkey, configuration.themeGalleryHotkey,
            configuration.wallpaperGalleryHotkey,
            configuration.scratchpadHotkey,
            configuration.askHotkey, configuration.screenshotHotkey,
            configuration.regionScreenshotHotkey, configuration.windowScreenshotHotkey,
            configuration.recordingHotkey,
        ] + configuration.bindings.map(\.keys)
            + configuration.shortcuts.map(\.keys)
        return ShortcutAvailability.message(for: spec, ownedKeys: owned) ?? "Available"
    }

    /// Everything an `assert=` or `dump=` can observe, read from the live
    /// controller and panel.
    private struct ScriptObservation {
        var panelVisible: Bool
        var appActive: Bool
        var query: String
        var scopeLabel: String
        var selectionIndex: Int
        var itemCount: Int
        var selectedCount: Int
        var actionsMode: Bool
        var previewEnabled: Bool
        var railFocused: Bool
        var stripFocused: Bool
        var focusZone: String
        var railID: String
        var scratchpadActive: Bool
        var terminalActive: Bool
        var terminalExited: Bool
        var askWindows: Int
        var askStreaming: Bool
        var askTurns: Int
        var askChats: Int
        var askBadge: String
        var statusMessage: String
        var promptTitle: String
        var promptError: String
        var probeResult: String
        var paletteMenuOpen: Bool
        var paletteMenuProbe: Int
        var paletteMenuRows: Int
        var paletteMenuHighlight: String
        var statusPanelOpen: Bool
        var statusPanelRows: Int
        var statusPanelHighlight: String
        var themeMenuRows: Int
        var themeMenuRendered: Int
        var captureChooserOpen: Bool
        var captureChooserSelection: Int
        var thumbsReady: Bool
        var thumbsLoaded: Int
        var thumbsTotal: Int
        var panelHeight: CGFloat
        var panelWidth: CGFloat
        var panelFrame: CGRect
        var panelGeometryOK: Bool
        var registeredHotkeys: Int
        var derivedPanelHeight: CGFloat
        var providerCount: Int
        var providerBarMode: String
        var items: [PaletteItem]
    }

    private var scriptFailure = false
    private var scriptFailureReasons: [String] = []

    private static let scriptKeys = [
        "panelVisible", "appActive", "query", "scopeLabel", "selectionIndex", "itemCount",
        "selectedCount", "actionsMode", "previewEnabled", "railFocused", "stripFocused",
        "focusZone", "railID",
        "scratchpadActive", "terminalActive", "terminalExited", "askWindows",
        "askStreaming", "askTurns", "askChats", "askBadge",
        "firstTitle", "firstProvider", "statusMessage", "probeResult",
        "promptTitle", "promptError",
        "paletteMenuOpen", "paletteMenuProbe",
        "paletteMenuRows", "paletteMenuHighlight",
        "statusPanelOpen", "statusPanelRows", "statusPanelHighlight",
        "themeMenuRows", "themeMenuRendered",
        "captureChooserOpen", "captureChooserSelection",
        "thumbsReady", "thumbsLoaded", "thumbsTotal",
        "panelHeight", "providerCount", "providerBarMode", "panelWidth",
        "panelGeometryOK", "registeredHotkeys",
    ]

    private func scriptObservation() -> ScriptObservation {
        ScriptObservation(
            panelVisible: panel?.isVisible == true,
            appActive: NSApp.isActive,
            query: searchController?.query ?? "",
            scopeLabel: searchController?.scopeLabel ?? "",
            selectionIndex: searchController?.selectionIndex ?? 0,
            itemCount: searchController?.items.count ?? 0,
            selectedCount: searchController?.selectedIDs.count ?? 0,
            actionsMode: searchController?.actionsMode ?? false,
            previewEnabled: searchController?.previewEnabled ?? false,
            railFocused: searchController?.railFocused ?? false,
            stripFocused: searchController?.stripFocused ?? false,
            focusZone: searchController?.focusZone.rawValue ?? "search",
            railID: searchController?.activeRailID ?? "",
            scratchpadActive: searchController?.scratchpadActive ?? false,
            terminalActive: searchController?.terminalActive ?? false,
            terminalExited: searchController?.terminalExitCode != nil,
            askWindows: askWindow == nil ? 0 : 1,
            askStreaming: askWindow?.isStreaming ?? false,
            askTurns: askWindow?.turnCount ?? 0,
            askChats: askWindow?.chatCount ?? 0,
            askBadge: NSApp.dockTile.badgeLabel ?? "",
            statusMessage: searchController?.statusMessage ?? "",
            promptTitle: searchController?.prompt?.title ?? "",
            promptError: searchController?.promptValidationMessage ?? "",
            probeResult: scriptProbeResult,
            paletteMenuOpen: PaletteMenuController.shared.isOpen,
            paletteMenuProbe: paletteMenuProbeRuns,
            paletteMenuRows: PaletteMenuController.shared.scriptRowCount,
            paletteMenuHighlight: PaletteMenuController.shared.scriptHighlightedID ?? "",
            statusPanelOpen: statusPanel?.isOpen ?? false,
            statusPanelRows: statusPanel?.scriptRowCount ?? 0,
            statusPanelHighlight: statusPanel?.scriptHighlightedTitle ?? "",
            themeMenuRows: ThemeBrowserRenderProbe.catalogSize,
            themeMenuRendered: ThemeBrowserRenderProbe.rows,
            captureChooserOpen: captureDisplayChooser.isOpen,
            captureChooserSelection: captureDisplayChooser.selectedDisplayIndex ?? 0,
            thumbsReady: themeGallery?.scriptThumbsReady ?? false,
            thumbsLoaded: themeGallery?.scriptThumbsLoaded ?? 0,
            thumbsTotal: themeGallery?.scriptThumbsTotal ?? 0,
            panelHeight: panel?.panel.frame.height ?? 0,
            panelWidth: panel?.panel.frame.width ?? 0,
            panelFrame: panel?.panel.frame ?? .zero,
            panelGeometryOK: panelGeometryIsCorrect,
            registeredHotkeys: hotkeyManagers.count,
            derivedPanelHeight: panel?.panel.frame.height ?? 0,
            providerCount: searchController?.railEntries.count ?? 0,
            providerBarMode: searchController?.providerBar.rawValue ?? "",
            items: searchController?.items ?? []
        )
    }

    /// The unit tests prove the `launcherSize` rule; only a running bundle can
    /// prove AppKit actually put the window there, inside the active screen.
    private var panelGeometryIsCorrect: Bool {
        guard let window = panel?.panel, window.isVisible else { return false }
        guard let screen = PanelController.screenUnderPointer() ?? window.screen else { return false }
        let visible = screen.visibleFrame
        let expected = configuration.window.launcherSize(for: visible.size)
        let frame = window.frame
        return abs(frame.width - expected.width) < 0.5
            && abs(frame.height - expected.height) < 0.5
            && visible.insetBy(dx: -0.5, dy: -0.5).contains(frame)
    }

    private func scriptValue(_ key: String, _ observation: ScriptObservation) -> String {
        switch key {
        case "panelVisible": return String(observation.panelVisible)
        case "appActive": return String(observation.appActive)
        case "selectionIndex": return String(observation.selectionIndex)
        case "itemCount": return String(observation.itemCount)
        case "selectedCount": return String(observation.selectedCount)
        case "actionsMode": return String(observation.actionsMode)
        case "previewEnabled": return String(observation.previewEnabled)
        case "railFocused": return String(observation.railFocused)
        case "stripFocused": return String(observation.stripFocused)
        case "focusZone": return observation.focusZone
        case "railID": return observation.railID
        case "scratchpadActive": return String(observation.scratchpadActive)
        case "terminalActive": return String(observation.terminalActive)
        case "terminalExited": return String(observation.terminalExited)
        case "askWindows": return String(observation.askWindows)
        case "askStreaming": return String(observation.askStreaming)
        case "askTurns": return String(observation.askTurns)
        case "askChats": return String(observation.askChats)
        case "askBadge": return observation.askBadge
        case "query": return observation.query
        case "scopeLabel": return observation.scopeLabel
        case "firstTitle": return observation.items.first?.title ?? ""
        case "firstProvider": return observation.items.first?.providerID ?? ""
        case "probeResult": return observation.probeResult
        case "paletteMenuOpen": return String(observation.paletteMenuOpen)
        case "paletteMenuProbe": return String(observation.paletteMenuProbe)
        case "paletteMenuRows": return String(observation.paletteMenuRows)
        case "paletteMenuHighlight": return observation.paletteMenuHighlight
        case "statusPanelOpen": return String(observation.statusPanelOpen)
        case "statusPanelRows": return String(observation.statusPanelRows)
        case "statusPanelHighlight": return observation.statusPanelHighlight
        case "themeMenuRows": return String(observation.themeMenuRows)
        case "themeMenuRendered": return String(observation.themeMenuRendered)
        case "captureChooserOpen": return String(observation.captureChooserOpen)
        case "captureChooserSelection": return String(observation.captureChooserSelection)
        case "thumbsReady": return String(observation.thumbsReady)
        case "thumbsLoaded": return String(observation.thumbsLoaded)
        case "thumbsTotal": return String(observation.thumbsTotal)
        case "promptTitle": return observation.promptTitle
        case "promptError": return observation.promptError
        case "panelHeight": return String(format: "%.2f", observation.panelHeight)
        case "panelWidth": return String(format: "%.2f", observation.panelWidth)
        case "panelGeometryOK": return String(observation.panelGeometryOK)
        case "registeredHotkeys": return String(observation.registeredHotkeys)
        case "derivedPanelHeight": return String(format: "%.2f", observation.derivedPanelHeight)
        case "providerCount": return String(observation.providerCount)
        case "providerBarMode": return observation.providerBarMode
        default: return observation.statusMessage
        }
    }

    /// Nil when the condition holds; otherwise why it did not.
    /// Grammar: `<key><op><value>`, op ∈ {=, !=, >, <, ~=}.
    private func scriptConditionFailure(_ condition: String) -> String? {
        let observation = scriptObservation()
        guard let key = Self.scriptKeys.first(where: { condition.hasPrefix($0) }) else {
            return "unknown condition '\(condition)'"
        }
        let rest = condition.dropFirst(key.count)
        guard let op = ["!=", "~=", "=", ">", "<"].first(where: { rest.hasPrefix($0) }) else {
            return "missing operator in '\(condition)'"
        }
        let expected = String(rest.dropFirst(op.count))
        let actual = scriptValue(key, observation)

        switch key {
        case "panelVisible", "appActive", "actionsMode", "previewEnabled", "scratchpadActive", "terminalActive", "terminalExited", "paletteMenuOpen", "statusPanelOpen", "panelGeometryOK", "thumbsReady", "captureChooserOpen":
            guard let want = Bool(expected) else {
                return "\(key) expects true/false, got '\(expected)'"
            }
            let have = actual == "true"
            switch op {
            case "=": return have == want ? nil : "\(key)=\(actual), expected \(want)"
            case "!=": return have != want ? nil : "\(key)=\(actual), expected != \(want)"
            default: return "'\(op)' is not supported for \(key)"
            }
        case "selectionIndex", "itemCount", "selectedCount", "paletteMenuProbe", "paletteMenuRows", "statusPanelRows", "themeMenuRows", "themeMenuRendered", "captureChooserSelection", "thumbsLoaded", "thumbsTotal", "registeredHotkeys":
            guard let want = Int(expected), let have = Int(actual) else {
                return "\(key) expects a number, got '\(expected)'"
            }
            let ok: Bool
            switch op {
            case "=": ok = have == want
            case "!=": ok = have != want
            case ">": ok = have > want
            case "<": ok = have < want
            default: ok = false
            }
            return ok ? nil : "\(key)=\(actual), expected \(op) \(expected)"
        default:
            switch op {
            case "=": return actual == expected ? nil : "\(key)='\(actual)', expected '\(expected)'"
            case "!=": return actual != expected ? nil : "\(key)='\(actual)', expected != '\(expected)'"
            case "~=":
                guard let regex = try? NSRegularExpression(pattern: expected) else {
                    return "invalid regex '\(expected)'"
                }
                let range = NSRange(actual.startIndex..., in: actual)
                return regex.firstMatch(in: actual, range: range) != nil
                    ? nil
                    : "\(key)='\(actual)' does not match /\(expected)/"
            default: return "'\(op)' is not supported for \(key)"
            }
        }
    }

    private func recordScriptFailure(_ reason: String?) {
        guard let reason else { return }
        scriptFailure = true
        scriptFailureReasons.append(reason)
        fputs("SCRIPT: \(reason)\n", stderr)
    }

    /// Script-only live checks: TCC attributes `screencapture` to Palette when
    /// the app is launched through LaunchServices (`open`). Without Screen
    /// Recording, leave a sidecar marker so the harness can report the gap and
    /// fall back instead of failing the script.
    private func liveCaptureScreen(to path: String) async {
        guard CGPreflightScreenCaptureAccess() else {
            liveCaptureBlocked(path)
            return
        }
        if let failure = await runLiveCapture(["/usr/sbin/screencapture", "-x", path], destination: path) {
            recordScriptFailure("live_capture_screen: \(failure)")
        }
    }

    private func liveCaptureWindow(spec: String) async {
        let parts = spec.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty, !parts[2].isEmpty else {
            recordScriptFailure("live_capture_window expects <owner>|<title>|<path>")
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            liveCaptureBlocked(parts[2])
            return
        }
        var owner = parts[0]
        if owner.hasPrefix("pidfile:") {
            let path = String(owner.dropFirst("pidfile:".count))
            guard let raw = try? String(contentsOfFile: path, encoding: .utf8),
                  let pid = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                recordScriptFailure("live_capture_window: unreadable pid file '\(path)'")
                return
            }
            owner = "pid:\(pid)"
        }
        guard let window = Self.windowInfo(owner: owner, titleContains: parts[1]),
              let number = (window[kCGWindowNumber as String] as? NSNumber)?.intValue else {
            recordScriptFailure("live_capture_window: no window for '\(parts[0])' title '\(parts[1])'")
            return
        }
        let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let x = (bounds["X"] as? NSNumber)?.intValue ?? 0
        let y = (bounds["Y"] as? NSNumber)?.intValue ?? 0
        let width = (bounds["Width"] as? NSNumber)?.intValue ?? 0
        let height = (bounds["Height"] as? NSNumber)?.intValue ?? 0
        // `-o` is window mode; the window id form has to be attached. A plain
        // screen rectangle is the fallback if the window server refuses it.
        let attempts: [[String]] = [
            ["/usr/sbin/screencapture", "-x", "-o", "-l\(number)", parts[2]],
            ["/usr/sbin/screencapture", "-x", "-R\(x),\(y),\(width),\(height)", parts[2]],
        ]
        var failures: [String] = []
        for arguments in attempts {
            if let failure = await runLiveCapture(arguments, destination: parts[2]) {
                failures.append(failure)
                continue
            }
            Log.shared.info(
                "live_capture_window \(parts[0]): \(arguments.dropFirst().joined(separator: " "))",
                source: "e2e"
            )
            return
        }
        recordScriptFailure(
            "live_capture_window \(parts[0])/\(parts[1]): " + failures.joined(separator: " · ")
        )
    }

    private func liveCaptureBlocked(_ path: String) {
        Log.shared.warn("live_capture: Screen Recording is not granted; skipped \(path)", source: "e2e")
        try? "TCC screen recording unavailable\n".write(
            toFile: path + ".tcc-blocked",
            atomically: true,
            encoding: .utf8
        )
    }

    private func runLiveCapture(_ arguments: [String], destination: String) async -> String? {
        guard let result = try? await ProcessRunner.run(arguments, timeout: 20) else {
            return "could not run screencapture"
        }
        guard result.status == 0, FileManager.default.fileExists(atPath: destination) else {
            let detail = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            return "screencapture exited \(result.status)" + (detail.isEmpty ? "" : ": \(detail)")
        }
        return nil
    }

    private static func windowInfo(owner: String, titleContains: String) -> [String: Any]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let expectedOwner = owner.lowercased()
        let expectedPID = owner.lowercased().hasPrefix("pid:")
            ? Int(owner.dropFirst(4))
            : nil
        let needle = titleContains.lowercased()
        for info in windows {
            if let expectedPID {
                guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == expectedPID else {
                    continue
                }
            } else {
                guard (info[kCGWindowOwnerName as String] as? String ?? "").lowercased() == expectedOwner else {
                    continue
                }
            }
            let title = (info[kCGWindowName as String] as? String ?? "").lowercased()
            if !needle.isEmpty, !title.contains(needle) { continue }
            let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let width = (bounds["Width"] as? NSNumber)?.doubleValue ?? 0
            let height = (bounds["Height"] as? NSNumber)?.doubleValue ?? 0
            if width > 20, height > 20 { return info }
        }
        return nil
    }

    private func writeScriptDump(to destination: String) {
        let observation = scriptObservation()
        let theming: [String: Any] = themingEngine.lastResult.map { result in
            [
                "status": result.status,
                "error": result.error ?? "",
                "targets": result.targets.map { target in
                    [
                        "id": target.id,
                        "title": target.title,
                        "state": target.state.rawValue,
                        "note": target.note,
                    ]
                },
            ]
        } ?? [:]
        // Scripts check the live embedded terminal: these are read back from
        // the view SwiftTerm is drawing, not recomputed from the theme.
        let terminalColours = TerminalColorProbe.snapshot()
        let activeTheme = themeManager.theme
        let screenFrame = (PanelController.screenUnderPointer() ?? panel?.panel.screen)?.visibleFrame ?? .zero
        let dump: [String: Any] = [
            "panelVisible": observation.panelVisible,
            "appActive": observation.appActive,
            "query": observation.query,
            "scopeLabel": observation.scopeLabel,
            "selectionIndex": observation.selectionIndex,
            "itemCount": observation.itemCount,
            "selectedCount": observation.selectedCount,
            "actionsMode": observation.actionsMode,
            "previewEnabled": observation.previewEnabled,
            "railFocused": observation.railFocused,
            "stripFocused": observation.stripFocused,
            "focusZone": observation.focusZone,
            "railID": observation.railID,
            "scratchpadActive": observation.scratchpadActive,
            "terminalActive": observation.terminalActive,
            "askWindows": observation.askWindows,
            "askStreaming": observation.askStreaming,
            "askTurns": observation.askTurns,
            "askChats": observation.askChats,
            "askBadge": observation.askBadge,
            "statusMessage": observation.statusMessage,
            "promptTitle": observation.promptTitle,
            "promptError": observation.promptError,
            "probeResult": observation.probeResult,
            "paletteMenuOpen": observation.paletteMenuOpen,
            "paletteMenuProbe": observation.paletteMenuProbe,
            "paletteMenuRows": observation.paletteMenuRows,
            "paletteMenuHighlight": observation.paletteMenuHighlight,
            "statusPanelOpen": observation.statusPanelOpen,
            "statusPanelRows": observation.statusPanelRows,
            "statusPanelHighlight": observation.statusPanelHighlight,
            "themeMenuRows": observation.themeMenuRows,
            "themeMenuRendered": observation.themeMenuRendered,
            "thumbsReady": observation.thumbsReady,
            "thumbsLoaded": observation.thumbsLoaded,
            "thumbsTotal": observation.thumbsTotal,
            "panelHeight": observation.panelHeight,
            "panelWidth": observation.panelWidth,
            "panelFrame": [
                "x": observation.panelFrame.origin.x,
                "y": observation.panelFrame.origin.y,
                "width": observation.panelFrame.width,
                "height": observation.panelFrame.height,
            ],
            "panelGeometryOK": observation.panelGeometryOK,
            "registeredHotkeys": observation.registeredHotkeys,
            "panelScreenFrame": [
                "x": screenFrame.origin.x,
                "y": screenFrame.origin.y,
                "width": screenFrame.width,
                "height": screenFrame.height,
            ],
            "derivedPanelHeight": observation.derivedPanelHeight,
            "providerCount": observation.providerCount,
            "providerBarMode": observation.providerBarMode,
            "previewVisible": searchController?.previewVisible ?? false,
            "items": observation.items.map {
                [
                    "id": $0.id,
                    "title": $0.title,
                    "subtitle": $0.subtitle ?? "",
                    "badge": $0.badge ?? "",
                    "group": $0.group ?? "",
                    "providerID": $0.providerID,
                    "actions": $0.actions.map { "\($0.id):\($0.title)" },
                    "hasPreview": $0.preview != nil,
                    "selectable": $0.isSelectable,
                    "selected": searchController?.isSelected($0) ?? false,
                ]
            },
            "firstTitle": observation.items.first?.title ?? "",
            "theming": theming,
            "theme": [
                "id": themeManager.currentThemeID,
                "appearance": activeTheme.appearance,
                "background": activeTheme.palette.bg,
                "foreground": activeTheme.palette.fg,
            ],
            "terminal": terminalColours,
        ]
        do {
            let data = try JSONSerialization.data(
                withJSONObject: dump,
                options: [.prettyPrinted, .sortedKeys]
            )
            try data.write(to: URL(fileURLWithPath: destination))
        } catch {
            recordScriptFailure("dump to \(destination) failed: \(error.localizedDescription)")
        }
    }

    /// NSApp.terminate always exits 0, so a failed script exits directly.
    private func finishScript() -> Never {
        stopSocketServer()
        // `exit(0)` skips `applicationWillTerminate`; stop the PTY tree here so
        // the harness's `no-surviving-children` check sees a clean quit.
        TerminalProcesses.stopAll()
        let reasons = scriptFailureReasons
        Log.shared.info(
            "Script finished: failures=\(reasons.count), appActive=\(NSApp.isActive)",
            source: "app"
        )
        Log.shared.flush()
        if reasons.isEmpty && !scriptFailure {
            print("SCRIPT OK")
        } else {
            print("SCRIPT FAILED: \(reasons.joined(separator: " | "))")
        }
        fflush(stdout)
        fflush(stderr)
        exit(scriptFailure ? 1 : 0)
    }

    private func writeSnapshot(to destination: String) {
        guard let view = panel.panel.contentView else { return }
        write(view: view, to: destination)
    }

    /// The status panel's capture section as text, so a scripted run can prove
    /// the enable/disable rules without opening the panel.
    private func writeCaptureMenu(to destination: String) {
        let states = CaptureMenu.items(
            isRecording: captureService.isRecording,
            elapsed: captureService.recordingElapsed,
            lastCapturePath: lastCaptureURL?.path,
            lastRecordingPath: lastRecordingURL?.path,
            lastScreenshotPath: lastScreenshotURL?.path
        )
        let lines = states.map {
            "\($0.title)|enabled=\($0.enabled)|hidden=\(!$0.visible)"
        }
        try? (lines.joined(separator: "\n") + "\n")
            .write(toFile: destination, atomically: true, encoding: .utf8)
        Log.shared.info("Capture menu written to \(destination)", source: "app")
    }

    private func writeSettingsSnapshot(to destination: String) {
        // Drop the blinking caret: focused text fields made snapshot diffs
        // flicker by a percent between runs.
        settingsWindow?.makeFirstResponder(nil)
        // A key window draws accent controls red and a background one grey;
        // hide the window first so a shell-launched run always captures the
        // same (background) look.
        settingsWindow?.orderOut(nil)
        guard let view = settingsWindow?.contentView else { return }
        write(view: view, to: destination)
        // A scripted run stays off the user's screen; the window was never
        // ordered above other apps, so there is nothing to restore.
        if !isScriptMode { settingsWindow?.orderFrontRegardless() }
    }

    private func writeThemeDeckSnapshot(to destination: String) {
        guard let view = themeGallery?.window?.contentView else {
            recordScriptFailure("theme cards are not open")
            return
        }
        write(view: view, to: destination)
    }

    private func writeStatusPanelSnapshot(to destination: String) {
        guard let window = statusPanel?.window, let view = window.contentView else { return }
        write(view: view, to: destination)
    }

    private func writeOnboardingSnapshot(to destination: String) {
        guard let view = onboardingWindow?.contentView?.superview ?? onboardingWindow?.contentView else { return }
        write(view: view, to: destination)
    }

    private func write(view: NSView, to destination: String) {
        // Snapshots are layout references, so they render at a fixed 2x scale
        // instead of whatever display the run happens to start on (a 1x
        // external monitor would otherwise change every reference).
        let scale: CGFloat = 2
        let pixelsWide = max(1, Int(view.bounds.width * scale))
        let pixelsHigh = max(1, Int(view.bounds.height * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: destination))
            Log.shared.info("Snapshot written to \(destination)", source: "app")
        }
    }

    private func syntheticKey(_ token: String) -> NSEvent? {
        var flags: NSEvent.ModifierFlags = []
        var name = token.lowercased()
        for (prefix, flag) in [("ctrl+", NSEvent.ModifierFlags.control), ("cmd+", NSEvent.ModifierFlags.command), ("opt+", .option), ("shift+", .shift)] {
            if name.hasPrefix(prefix) {
                flags.insert(flag)
                name = String(name.dropFirst(prefix.count))
            }
        }
        let codes: [String: (UInt16, String)] = [
            "up": (126, "\u{F700}"), "down": (125, "\u{F701}"),
            "left": (123, "\u{F702}"), "right": (124, "\u{F703}"),
            "enter": (36, "\r"), "esc": (53, "\u{1B}"), "tab": (48, "\t"),
            "space": (49, " "), "comma": (43, ","), "k": (40, "k"),
            "r": (15, "r"), "w": (13, "w"), "s": (1, "s"), "o": (31, "o"), "c": (8, "c"),
            "p": (35, "p"),
            "f": (3, "f"), "backspace": (51, "\u{8}"),
            "1": (18, "1"), "2": (19, "2"), "3": (20, "3"),
            "4": (21, "4"), "5": (23, "5"), "6": (22, "6"),
            "7": (26, "7"), "8": (28, "8"), "9": (25, "9"),
        ]
        guard let (code, characters) = codes[name] else { return nil }
        return NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.panel.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: code
        )
    }

    private func captureSnapshotIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let destination = environment["PALETTE_SNAPSHOT"] else { return }
        if let query = environment["PALETTE_QUERY"] {
            searchController.query = query
        }
        if environment["PALETTE_ACTIONS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.searchController.toggleActions()
            }
        }
        let delay = Double(environment["PALETTE_SNAPSHOT_DELAY"] ?? "") ?? 1.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.writeSnapshot(to: destination)
            if environment["PALETTE_EXIT_AFTER_SNAPSHOT"] == "1" {
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Hide the recording surface first so it can never linger after the recorder.
        recordingStatusTask?.cancel()
        recordingStatusTask = nil
        recordingBoundaryCoordinator.quit()
        recordingBoundaryOverlay.hide()
        recordingControlCoordinator.quit()
        recordingControlBar.hide()
        // A raw screencapture child outlives us unless we stop it here; SIGINT
        // lets it finalise the file before the app disappears.
        captureService.stopRecordingOnQuit()
        pinnedScreenshots.closeAll()
        watcherSetupTask?.cancel()
        watcherSetupTask = nil
        stopWatchers()
        autoWallpaperTimer?.invalidate()
        autoWallpaperTimer = nil
        themingTimer?.invalidate()
        themingTimer = nil
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        configChangeTask?.cancel()
        pluginChangeTask?.cancel()
        hotKeyInstallTask?.cancel()
        launchMaintenanceTask?.cancel()
        recordingDevicesTask?.cancel()
        menuBarFlashTask?.cancel()
        thumbnailTask?.cancel()
        if let respreadWorkItem { respreadWorkItem.cancel() }
        KittyFontCache.shared.stop()
        cronScheduler?.stop()
        clipboardMonitor?.stop()
        snippetExpander?.stop()
        stopSocketServer()
        hotkeyManagers.values.forEach { $0.unregister() }
        // A draft that was never explicitly closed must survive the quit.
        searchController?.saveScratchpadOnTerminate()
        // The PTY child (shell, zellij client) is not a child of this process
        // after the fork; without this it survives the quit and keeps running.
        TerminalProcesses.stopAll()
        // Keep the clamshell flag: the next launch reads it back and shows the
        // real state. The root guard itself restores normal lid sleep when this
        // process disappears. The caffeinate child is left running on purpose.
        if let themeObserver {
            DistributedNotificationCenter.default().removeObserver(themeObserver)
        }
        let registry = self.registry
        let pluginHost = self.pluginHost
        let group = DispatchGroup()
        group.enter()
        Task.detached {
            await registry?.shutdown()
            await pluginHost?.shutdownAll()
            group.leave()
        }
        _ = group.wait(timeout: .now() + 2)
    }

    @objc private func handleWillPowerOff() {
        systemIsShuttingDown = true
    }

    @objc private func handleSystemWake() {
        Task { @MainActor [weak self] in
            await self?.cronScheduler?.tick()
            self?.autoWallpaperTick()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Spotlight is off for these users, so quitting with the launcher open
        // would leave them with nothing. The first ⌘Q dismisses instead, unless
        // the system is logging out or restarting.
        guard !systemIsShuttingDown,
              panel?.isVisible == true || askWindow?.window?.isVisible == true else {
            return .terminateNow
        }
        panel?.hide(activatePrevious: false)
        askWindow?.close()
        Log.shared.info("Quit intercepted: dismissed the launcher instead", source: "app")
        return .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.show()
        return true
    }

    // MARK: - Socket server

    private func socketDependencies() -> AppPaletteSocketDependencies {
        let agentPolicyStore = AgentPolicyStore(directory: paths.stateDir)
        let agentOperations = AppAgentOperations(
            paths: paths,
            store: store,
            cronScheduler: cronScheduler,
            policyStore: agentPolicyStore,
            approve: { request in
                await AgentConsentPrompt.authorizeAgent(request: request)
            },
            refreshHotKeys: { [weak self] in
                guard let self else { return }
                let apps = (try? await self.store.webApps()) ?? []
                self.applyHotKeys(webApps: apps)
            }
        )
        return AppPaletteSocketDependencies(
            hostVersion: AppPaletteSocketDependencies.defaultHostVersion,
            searchRuntime: { [weak self] in
                guard let self else { return nil }
                return await self.socketSearchRuntime()
            },
            panelItems: { [weak self] in
                guard let self else { return [] }
                return await self.socketPanelItems()
            },
            panelActions: { [weak self] item in
                guard let self else { return [] }
                return await self.socketPanelActions(for: item)
            },
            executeAction: { [weak self] item, action in
                guard let self else {
                    return PaletteActionResult(ok: false, message: "Palette is not ready")
                }
                return await self.socketExecuteAction(item: item, action: action)
            },
            pluginInfos: { [weak self] in
                guard let self else { return [] }
                return await self.socketPluginInfos()
            },
            pluginDiagnostics: { [weak self] in
                guard let self else { return [] }
                return await self.socketPluginDiagnostics()
            },
            pluginConfiguration: { [weak self] in
                guard let self else { return PluginConfiguration() }
                return await self.socketPluginConfiguration()
            },
            pluginDecisions: { [weak self] pluginID, version in
                guard let self else { return [:] }
                return await self.socketPluginDecisions(pluginID: pluginID, version: version)
            },
            enablePlugin: { [weak self] id in
                guard let self else {
                    return PalettePluginMutationResponse(ok: false, message: "Palette is not ready")
                }
                return await self.socketSetPluginEnabled(id: id, enabled: true)
            },
            disablePlugin: { [weak self] id in
                guard let self else {
                    return PalettePluginMutationResponse(ok: false, message: "Palette is not ready")
                }
                return await self.socketSetPluginEnabled(id: id, enabled: false)
            },
            pluginsDirectory: { [weak self] in
                guard let self else { return PalettePaths.resolve().pluginsDir }
                return await self.socketPluginsDirectory()
            },
            readClipboard: { [weak self] kind, concealedOk in
                guard let self else { return ClipboardReadResult(concealed: false) }
                return await self.socketReadClipboard(kind: kind, concealedOk: concealedOk)
            },
            writeClipboard: { [weak self] text, base64, concealed, clearAfterMs in
                guard let self else { return }
                try await self.socketWriteClipboard(
                    text: text,
                    base64: base64,
                    concealed: concealed,
                    clearAfterMs: clearAfterMs
                )
            },
            currentTheme: { [weak self] in
                guard let self else { return nil }
                return await self.socketCurrentTheme()
            },
            listThemes: { [weak self] in
                guard let self else { return [] }
                return await self.socketListThemes()
            },
            applyTheme: { [weak self] id in
                guard let self else { return false }
                return await self.socketApplyTheme(id)
            },
            agentMethodHandler: { method, params, client in
                try await agentOperations.handle(method: method, params: params, client: client)
            }
        )
    }

    private func startSocketServer() {
        let backend = AppPaletteSocketBackend(dependencies: socketDependencies())
        let server = PaletteSocketServer(backend: backend, paths: paths)
        do {
            try server.start()
            socketServer = server
            Log.shared.info("Socket server listening at \(server.path)", source: "socket")
        } catch {
            Log.shared.warn(
                "Could not start socket server: \(error.localizedDescription)",
                source: "socket"
            )
        }
    }

    private func stopSocketServer() {
        socketServer?.stop()
        socketServer = nil
    }

    private func socketSearchRuntime() -> PaletteSearchRuntime? {
        guard let registry, let configuration, let store else { return nil }
        return PaletteSearchRuntime(
            registry: registry,
            configuration: configuration,
            store: store
        )
    }

    private func socketPanelItems() -> [PaletteItem] {
        searchController?.items ?? []
    }

    private func socketPanelActions(for item: PaletteItem) -> [PaletteAction] {
        searchController?.actions(for: item) ?? []
    }

    private func socketExecuteAction(
        item: PaletteItem,
        action: PaletteAction
    ) async -> PaletteActionResult {
        guard let searchController else {
            return PaletteActionResult(ok: false, message: "Palette is not ready")
        }
        return await searchController.runSocketAction(item: item, action: action)
    }

    private func socketPluginInfos() -> [PluginInfo] {
        pluginHost?.pluginInfos() ?? []
    }

    private func socketPluginDiagnostics() -> [Diagnostic] {
        startupDiagnostics + (pluginHost?.diagnostics ?? pluginDiagnostics)
    }

    private func socketPluginConfiguration() -> PluginConfiguration {
        configuration?.plugins ?? PluginConfiguration()
    }

    private func socketPluginDecisions(
        pluginID: String,
        version: String
    ) async -> [String: PermissionDecision] {
        guard let pluginStore else { return [:] }
        return (try? await pluginStore.decisions(pluginID: pluginID, version: version)) ?? [:]
    }

    private func socketSetPluginEnabled(
        id: String,
        enabled: Bool
    ) -> PalettePluginMutationResponse {
        var updated: PaletteConfig = configuration
        let key = id.lowercased()
        var disabled = Set(updated.plugins.disabled.map { $0.lowercased() })
        if enabled {
            disabled.remove(key)
        } else {
            disabled.insert(key)
        }
        updated.plugins.disabled = disabled.sorted()
        if let error = applySettings(updated) {
            return PalettePluginMutationResponse(ok: false, message: error)
        }
        refreshSettingsWindow()
        return PalettePluginMutationResponse(
            ok: true,
            message: enabled ? "Enabled plugin '\(id)'" : "Disabled plugin '\(id)'"
        )
    }

    private func socketPluginsDirectory() -> URL {
        paths.pluginsDir
    }

    private func socketReadClipboard(
        kind: String?,
        concealedOk: Bool
    ) async -> ClipboardReadResult {
        let clipboardKind: ClipboardKind
        switch kind?.lowercased() {
        case nil, "text": clipboardKind = .text
        case "image": clipboardKind = .image
        default: return ClipboardReadResult(concealed: false)
        }
        return await searchController?.readClipboard(kind: clipboardKind, concealedOk: concealedOk)
            ?? ClipboardReadResult(concealed: false)
    }

    private func socketWriteClipboard(
        text: String?,
        base64: String?,
        concealed: Bool,
        clearAfterMs: Int?
    ) async throws {
        if let text {
            await searchController?.writeClipboardText(
                text,
                concealed: concealed,
                clearAfterMs: clearAfterMs
            )
        } else if let base64 {
            let written = await searchController?.writeClipboardImage(
                base64,
                concealed: concealed,
                clearAfterMs: clearAfterMs
            ) ?? false
            if !written {
                throw JSONRPCError(
                    code: .invalidParams,
                    message: "base64 must be valid base64 image data"
                )
            }
        } else {
            throw JSONRPCError(
                code: .invalidParams,
                message: "clipboard.write requires exactly one of text or base64"
            )
        }
    }

    private func socketCurrentTheme() -> String? {
        themeManager?.currentThemeID
    }

    private func socketListThemes() -> [String] {
        ThemeLoader.catalog(
            themesDirectory: paths.themesDir,
            bundledThemesDirectory: ThemeLoader.bundledThemesDirectory
        ).map(\.name)
    }

    private func socketApplyTheme(_ id: String) -> Bool {
        if ThemingSourceGuard.refusal(source: configuration.theming.source) != nil {
            return false
        }
        guard let resolved = ThemeLoader.themeID(
            for: id,
            themesDirectory: paths.themesDir,
            bundledThemesDirectory: ThemeLoader.bundledThemesDirectory
        ) else { return false }
        pickTheme(resolved)
        return true
    }

    // MARK: - Composition

    /// Generic plugin settings derived from config and the resolved paths.
    /// Plugin manifests supply their own defaults in `[settings]`.
    private func pluginSettings() -> [String: JSONValue] {
        var scopes: [String: JSONValue] = [:]
        for (name, scope) in configuration.scopes {
            scopes[name] = .object([
                "roots": .array(scope.roots.map { .string($0) }),
                "exclude": .array(scope.exclude.map { .string($0) }),
                "include": .array(scope.include.map { .string($0) }),
                "include_hidden": .bool(scope.includeHidden),
                "max_depth": .int(scope.maxDepth),
                "respect_gitignore": .bool(scope.respectGitignore),
            ])
        }
        var settings: [String: JSONValue] = [
            "cwd": .string(FileManager.default.currentDirectoryPath),
            "devx_config": .string(PathExpansion.expand("~/.config/devx/config.toml", home: paths.home)),
            "tools_path": .array(configuration.toolsPath.map { .string($0) }),
            "scopes": .object(scopes),
            "editor_open_with": .string(configuration.editorOpenWith),
            "terminal_app": .string(configuration.terminalApp),
            "indexing_home_consent": .bool(configuration.indexingHomeConsent ?? false),
            "cache_dir": .string(paths.cacheDir.path),
            "config_dir": .string(paths.configDir.path),
            "home": .string(paths.home),
            "theming_enabled": .bool(configuration.theming.enabled),
            "themes_directory": .string(paths.themesDir.path),
        ]
        if let bundled = paths.bundledResources()?.appendingPathComponent("Themes", isDirectory: true) {
            settings["bundled_themes_directory"] = .string(bundled.path)
        }
        return settings
    }

    private func buildRegistry() -> ProviderRegistry {
        var diagnostics = startupDiagnostics
        var providers: [any PaletteProvider] = []

        providers.append(AppProvider(index: appIndex, launcher: launcher, bridge: hostProxy))
        providers.append(CalculatorProvider())
        providers.append(EmojiProvider(usageFile: paths.stateDir.appendingPathComponent("emoji-usage.json")))
        providers.append(ScratchpadProvider(store: store, bridge: hostProxy))
        providers.append(TerminalProvider())
        providers.append(KeepAwakeProvider(service: keepAwake, bridge: hostProxy, launcher: launcher))
        providers.append(TimerProvider(service: timerService, presetMinutes: configuration.timer.presets, bridge: hostProxy))
        providers.append(ColorProvider(bridge: hostProxy))
        providers.append(StatsProvider(bridge: hostProxy))
        providers.append(SSHProvider(launcher: launcher, terminalApp: configuration.terminalApp))
        let docker = DockerProvider(launcher: launcher, terminalApp: configuration.terminalApp, bridge: hostProxy)
        docker.onRefresh = { [weak self] in self?.searchController?.refreshResults() }
        providers.append(docker)
        providers.append(WindowProvider(launcher: launcher))
        providers.append(ShotsProvider(service: captureService, bridge: hostProxy))
        providers.append(CheatsheetProvider(config: configuration.cheatsheets))
        providers.append(WebSearchProvider(
            engines: configuration.webSearchEngines,
            enabled: configuration.webSearchEnabled,
            launcher: launcher
        ))
        providers.append(PinProvider(store: store, bridge: hostProxy))
        providers.append(ClipboardProvider(store: store, bridge: hostProxy))
        providers.append(OCRProvider(
            store: store,
            bridge: hostProxy,
            lastScreenshot: { [weak self] in self?.lastScreenshotURL }
        ))
        let askService = AskService(store: store, configuration: configuration.ask)
        self.askService = askService
        providers.append(WebAppProvider(store: store, bridge: hostProxy, browser: configuration.webAppBrowser, favicons: configuration.window.favicons, onChange: { [weak self] in
            await self?.installHotKey()
        }))
        providers.append(CronProvider(
            store: store,
            bridge: hostProxy,
            scheduler: cronScheduler,
            configURL: paths.cronFile,
            home: paths.home,
            shellCache: CronShellCache.shared
        ))
        providers.append(BookmarkProvider())
        providers.append(SelectionProvider(
            box: selectionBox,
            engines: configuration.webSearchEngines,
            webSearchEnabled: configuration.webSearchEnabled
        ))
        providers.append(QuicklinkProvider(fileURL: paths.quicklinksFile, bridge: hostProxy))
        providers.append(AtlasProvider(bridge: hostProxy))
        providers.append(ZellijProvider(terminal: configuration.terminal, launcher: launcher, bridge: hostProxy))
        providers.append(PortProvider(launcher: launcher, bridge: hostProxy))
        providers.append(ProcessProvider(bridge: hostProxy))
        providers.append(DictionaryProvider())
        providers.append(NowPlayingProvider(bridge: hostProxy))
        providers.append(ContactsProvider())
        providers.append(CalendarProvider(bridge: hostProxy))
        providers.append(RemindersProvider(bridge: hostProxy))
        providers.append(MenuProvider(bridge: hostProxy))
        providers.append(CommandProvider(launcher: launcher, bridge: hostProxy, terminal: configuration.terminal))
        providers.append(ProjectProvider(launcher: launcher, bridge: hostProxy, terminal: configuration.terminal))
        providers.append(RecentProvider(store: store, launcher: launcher, editor: configuration.editorOpenWith))
        providers.append(GitProvider(launcher: launcher, bridge: hostProxy))
        let linkwardenClient = LinkwardenClient(
            baseURL: configuration.linkwarden.resolvedBaseURL()
        )
        for kind in LinkwardenKind.allCases {
            providers.append(LinkwardenProvider(kind: kind, client: linkwardenClient, bridge: hostProxy))
        }

        let system = SystemProvider(launcher: launcher, bridge: hostProxy)
        system.onReload = { [weak self] in self?.reload(quiet: false) }
        system.onOpenSettings = { [weak self] in self?.showSettings() }
        system.onOpenConfig = { [weak self] in self?.openConfig() }
        system.onOpenProviders = { [weak self] in self?.openProviders() }
        system.onQuit = { NSApp.terminate(nil) }
        providers.append(system)

        let bundledProviders = paths.bundledResources()?.appendingPathComponent("Providers", isDirectory: true)
        let manifests = ManifestLoader.load(bundled: bundledProviders, user: paths.providersDir)
        diagnostics.append(contentsOf: manifests.diagnostics)
        Log.shared.info("Loaded \(manifests.manifests.count) provider manifest(s): \(manifests.manifests.map(\.id).joined(separator: ", "))", source: "providers")
        for diagnostic in manifests.diagnostics {
            Log.shared.warn(diagnostic.message, source: diagnostic.source ?? "providers")
        }
        pluginHost?.applyLegacyManifests(manifests.manifests)
        if pluginHost == nil {
            for manifest in manifests.manifests {
                if let provider = ManifestProviderFactory.make(
                    manifest: manifest,
                    host: hostProxy,
                    diagnostics: &diagnostics
                ) {
                    providers.append(provider)
                }
            }
        }
        if let pluginHost {
            providers.append(contentsOf: pluginHost.providers)
            let hostDiagnostics = pluginHost.diagnostics
            pluginDiagnostics = hostDiagnostics
            allPluginInfos = pluginHost.pluginInfos()
            diagnostics.append(contentsOf: hostDiagnostics)
        }

        allProviderInfo = providers.map {
            ProviderSettingsInfo(
                id: $0.descriptor.id,
                name: $0.descriptor.name,
                trigger: $0.descriptor.trigger,
                isGlobal: $0.descriptor.isGlobal,
                requirements: ProviderToolRequirements.requirements(for: $0),
                group: $0.descriptor.group
            )
        }
        let pluginStatuses = Dictionary(
            allPluginInfos.map { ($0.id.lowercased(), $0.status.label) },
            uniquingKeysWith: { first, _ in first }
        )
        let registry = ProviderRegistry(
            providers: providers,
            prefix: configuration.providerPrefix,
            aliases: configuration.providerAliases,
            order: configuration.providerOrder,
            disabled: configuration.disabledProviders,
            global: configuration.globalProviders,
            diagnostics: diagnostics,
            prefer: configuration.plugins.prefer,
            capabilitySelection: configuration.capabilitySelection,
            disabledPlugins: configuration.plugins.disabled,
            pluginStatuses: pluginStatuses
        )
        Log.shared.info("Registered providers: \(registry.providers.map { "\($0.descriptor.id)/\($0.descriptor.trigger ?? "-")" }.joined(separator: ", "))", source: "providers")
        for diagnostic in registry.diagnostics where diagnostic.level == .error {
            Log.shared.error(diagnostic.message, source: diagnostic.source ?? "providers")
        }
        catalogCommands = CommandCatalog.commands(
            providers: registry.providers.map {
                CommandCatalog.ProviderEntry(id: $0.descriptor.id, trigger: $0.descriptor.trigger)
            },
            prefix: configuration.providerPrefix
        )
        return registry
    }

    private func buildPanel() {
        let root = LauncherRootView(controller: searchController)
            .environmentObject(themeManager!)
        let hosting = NSHostingView(rootView: root)
        // Without this the hosting view resizes the panel to its content height,
        // which lets a long list grow the window past the bottom of the screen.
        hosting.sizingOptions = []
        let controller = PanelController(theme: themeManager.theme, content: hosting)
        controller.quiet = isScriptMode
        controller.windowConfig = configuration.window
        controller.onKeyDown = { [weak self] event in
            self?.searchController.handleKey(event) ?? false
        }
        controller.onShow = { [weak self] in
            self?.searchController.panelDidShow()
            DispatchQueue.main.async { [weak self] in
                self?.presentPendingLaunchPromptIfNeeded()
            }
        }
        controller.onHide = { [weak self] in
            self?.searchController.panelDidHide()
        }
        panel = controller
        controller.anchorOverride = configuration.searchPosition.rawValue
        searchController.panel = controller
    }

    private func wireControllerCallbacks() {
        searchController.onReload = { [weak self] in self?.reload(quiet: false) }
        searchController.onOpenConfig = { [weak self] in self?.showSettings() }
        searchController.onOpenSettingsAnchor = { [weak self] anchor in
            self?.showSettings()
            // The freshly built hosting view subscribes a beat later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                NotificationCenter.default.post(name: .paletteSettingsJump, object: anchor)
            }
        }
        searchController.onOpenProviders = { [weak self] in self?.openProviders() }
        searchController.onQuit = { NSApp.terminate(nil) }
    }

    /// Scripted runs drive the controller directly; Carbon hotkeys would grab
    /// ⌘⇧3/4/5/6 and fight the test host.
    private var isScriptMode: Bool {
        ProcessInfo.processInfo.environment["PALETTE_SCRIPT"] != nil
    }

    /// Scripted runs skip Carbon by default. The opt-in exists so a snapshot
    /// can prove the unavailable rows Settings draws for a real registration.
    private var registersGlobalHotKeys: Bool {
        !isScriptMode || ProcessInfo.processInfo.environment["PALETTE_FORCE_HOTKEYS"] == "1"
    }

    private func installHotKey() {
        guard registersGlobalHotKeys else { return }
        hotKeyInstallTask?.cancel()
        hotKeyInstallTask = Task { [weak self] in
            guard let self else { return }
            let apps = (try? await self.store.webApps()) ?? []
            guard !Task.isCancelled else { return }
            self.applyHotKeys(webApps: apps)
        }
    }

    /// One ordered pass: built-ins, web apps, `[[binding]]`, catalogue. A later
    /// duplicate loses to the earlier owner, so launch, ⌘R and a web-app change
    /// all resolve the same way. Registration failures (another app owns the
    /// key) land in `HotKeyRegistry` for Settings.
    private func applyHotKeys(webApps: [WebApp]) {
        guard registersGlobalHotKeys else { return }
        hotkeyManagers.values.forEach { $0.unregister() }
        hotkeyManagers.removeAll()
        currentHotKey = nil

        struct Desired {
            var id: String
            var label: String
            var keys: String
            var press: () -> Void
            var isLauncher = false
        }

        var desired: [Desired] = [
            Desired(id: "launcher", label: "Launcher shortcut", keys: configuration.hotkey,
                    press: { [weak self] in self?.togglePalette() }, isLauncher: true),
            Desired(id: "clipboard", label: "Clipboard shortcut", keys: configuration.clipboardHotkey,
                    press: { [weak self] in self?.showClipboard() }),
            Desired(id: "terminal", label: "Terminal shortcut", keys: configuration.terminalHotkey,
                    press: { [weak self] in self?.toggleTerminalPanel() }),
            Desired(id: "theme-gallery", label: "Theme cards shortcut", keys: configuration.themeGalleryHotkey,
                    press: { [weak self] in self?.toggleThemeGallery(mode: .colors) }),
            Desired(id: "wallpaper-gallery", label: "Wallpaper cards shortcut",
                    keys: configuration.wallpaperGalleryHotkey,
                    press: { [weak self] in self?.toggleThemeGallery(mode: .wallpapers) }),
            Desired(id: "scratchpad", label: "Scratchpad list shortcut", keys: configuration.scratchpadHotkey,
                    press: { [weak self] in self?.toggleScratchpad() }),
            Desired(id: "ask", label: "Ask shortcut", keys: configuration.askHotkey,
                    press: { [weak self] in self?.toggleAskWindow() }),
            Desired(id: "screen", label: "Screen shortcut", keys: configuration.screenshotHotkey,
                    press: { [weak self] in self?.captureScreenshot() }),
            Desired(id: "region", label: "Region shortcut", keys: configuration.regionScreenshotHotkey,
                    press: { [weak self] in self?.captureScreenshot(mode: .region) }),
            Desired(id: "window", label: "Window shortcut", keys: configuration.windowScreenshotHotkey,
                    press: { [weak self] in self?.captureScreenshot(mode: .window) }),
            Desired(id: "recording", label: "Recording shortcut", keys: configuration.recordingHotkey,
                    press: { [weak self] in self?.toggleRecording() }),
        ]

        for app in webApps {
            guard let raw = app.shortcut, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let browser = configuration.webAppBrowser
            Log.shared.info("Web app hotkey target: \(app.name) → \(browser.isEmpty ? "system default" : browser)", source: "hotkey")
            desired.append(Desired(id: "web:\(app.id)", label: app.name, keys: raw,
                                   press: { [weak self] in
                                       Task { await self?.launcher.openWebApp(app.url, browser: browser) }
                                   }))
        }

        for (index, binding) in configuration.bindings.enumerated() {
            let keys = binding.keys.trimmingCharacters(in: .whitespaces)
            guard !keys.isEmpty else { continue }
            let value = binding.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty || binding.action == .selection else {
                Log.shared.warn("Binding '\(keys)' skipped: keys and a value are required.", source: "hotkey")
                continue
            }
            desired.append(Desired(id: "binding-\(index)", label: "Custom hotkey \(index + 1)", keys: keys,
                                   press: { [weak self] in self?.performBinding(binding) }))
        }

        let byID = Dictionary(uniqueKeysWithValues: catalogCommands.map { ($0.id, $0) })
        for shortcut in configuration.shortcuts {
            let keys = shortcut.keys.trimmingCharacters(in: .whitespaces)
            guard !keys.isEmpty else { continue }
            guard let command = byID[shortcut.command] else {
                Log.shared.warn("Shortcut '\(shortcut.command)' skipped: unknown command.", source: "hotkey")
                continue
            }
            desired.append(Desired(id: shortcut.command, label: command.title, keys: keys,
                                   press: { [weak self] in self?.performCatalogCommand(command) }))
        }

        let plan = HotKeyPlan.resolve(desired.map {
            HotKeyRequest(id: $0.id, label: $0.label, keys: $0.keys)
        })
        var statuses: [HotKeyStatus] = []
        var nextID: UInt32 = 1
        for (index, result) in plan.enumerated() {
            let item = desired[index]
            guard !result.request.keys.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let unavailable = result.unavailable {
                statuses.append(HotKeyStatus(id: item.id, label: item.label, keys: item.keys, unavailable: unavailable))
                Log.shared.warn("Hotkey \(item.keys) for \(item.label): \(unavailable)", source: "hotkey")
                continue
            }
            let manager = HotKeyManager(hotKeyID: nextID)
            nextID += 1
            manager.onPressed = { item.press() }
            do {
                let spec = try manager.register(item.keys)
                hotkeyManagers[item.id] = manager
                statuses.append(HotKeyStatus(id: item.id, label: item.label, keys: item.keys))
                if item.isLauncher { currentHotKey = spec }
                Log.shared.info("Hotkey registered: \(spec.prettyDisplay) → \(item.label)", source: "hotkey")
            } catch {
                statuses.append(HotKeyStatus(
                    id: item.id, label: item.label, keys: item.keys, unavailable: HotKeyUnavailable.anotherApp
                ))
                Log.shared.warn(
                    "Hotkey \(item.keys) for \(item.label) is unavailable: \(error.localizedDescription)",
                    source: "hotkey"
                )
                if item.isLauncher {
                    startupDiagnostics.append(Diagnostic(.error, error.localizedDescription, source: "hotkey"))
                    searchController?.setStatus("Hotkey unavailable: \(error.localizedDescription)", duration: nil)
                }
            }
        }
        HotKeyRegistry.replaceAll(statuses)
    }

    private func performCatalogCommand(_ command: CatalogCommand) {
        switch command.action {
        case .provider(let trigger):
            let prefix = configuration.providerPrefix
            panel.show()
            searchController.query = trigger.hasPrefix(prefix) ? trigger : prefix + trigger
        case .app(let app):
            switch app {
            case .settings: showSettings()
            case .reload: reload(quiet: false)
            case .quit: NSApp.terminate(nil)
            case .toggleLauncher: togglePalette()
            }
        }
    }

    private func performBinding(_ binding: HotkeyBinding) {
        switch binding.action {
        case .launch:
            launchBindingTarget(binding.value)
        case .command:
            runBindingCommand(binding.value)
        case .provider:
            let prefix = configuration.providerPrefix
            let trigger = binding.value.hasPrefix(prefix) ? binding.value : prefix + binding.value
            panel.show()
            searchController.query = trigger
        case .url:
            if !launcher.openURL(binding.value) {
                reportBindingFailure("Binding URL is not valid: \(binding.value)")
            }
        case .selection:
            showSelectionActions()
        }
    }

    /// Captures the frontmost app's selected text (or Finder's selected files),
    /// then opens `/selection` with those actions. AX is checked before use, and
    /// a missing permission is requested visibly instead of failing silently.
    private func showSelectionActions() {
        guard let searchController else { return }
        let box = selectionBox
        // Retrying while the panel is open must read the app that was
        // frontmost before Palette, not Palette itself.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        let target: NSRunningApplication?
        if let front, front.processIdentifier != ownPID {
            target = front
        } else if let previous = panel?.previousApplication, !previous.isTerminated {
            target = previous
        } else {
            target = front
        }
        let bundleID = target?.bundleIdentifier
        let pid = target?.processIdentifier
        let requestAccessibility = !isScriptMode
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                SelectionCapture.capture(
                    frontmostBundleID: bundleID,
                    frontmostPID: pid,
                    ax: SystemAXReader(),
                    finder: ScriptFinderSelection()
                )
            }.value
            guard let self else { return }
            box.set(result)
            if result == .accessibilityDenied, requestAccessibility {
                self.pasteboard.requestAccessibility()
            }
            self.panel?.show()
            searchController.openSelection()
        }
    }

    /// A hotkey that could not run must not fail silently: the panel status is
    /// shared with captures and also flashes the menu bar when hidden.
    private func reportBindingFailure(_ message: String) {
        Log.shared.warn(message, source: "binding")
        showFeedback(message, logSource: "binding")
    }

    private func launchBindingTarget(_ target: String) {
        if let url = URL(string: target), let scheme = url.scheme, !scheme.isEmpty {
            if !launcher.openURL(target) {
                reportBindingFailure("Binding URL could not be opened: \(target)")
            }
            return
        }
        if target.contains("/") {
            let expanded = PathExpansion.expand(target)
            guard FileManager.default.fileExists(atPath: expanded) else {
                reportBindingFailure("Binding target no longer exists: \(target)")
                return
            }
            launcher.activateApp(path: expanded)
            return
        }
        guard let path = ToolLocator.shared.appPath(named: target) else {
            reportBindingFailure("Binding app is not installed: \(target)")
            return
        }
        launcher.activateApp(path: path)
    }

    /// Runs `/bin/zsh -lc <command>` with no terminal and no inherited pipes.
    /// stderr goes to a temp file so a failed command can be reported in the log
    /// without blocking the child on a full pipe.
    private func runBindingCommand(_ command: String) {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-binding-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        guard let errorLog = try? FileHandle(forWritingTo: logURL) else {
            reportBindingFailure("Binding command could not open its log: \(command)")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        // A binding is an arbitrary command, so it must not inherit vault or
        // Ask credentials from Palette's own environment.
        process.environment = ProcessRunner.sanitizedEnvironment(ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorLog
        process.terminationHandler = { [weak self] finished in
            try? errorLog.close()
            defer { try? FileManager.default.removeItem(at: logURL) }
            guard finished.terminationStatus != 0 else { return }
            let output = (try? String(contentsOf: logURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = output.isEmpty ? command : String(output.suffix(600))
            Log.shared.error(
                "Binding command failed (\(finished.terminationStatus)): \(detail)",
                source: "binding"
            )
            Task { @MainActor [weak self] in
                self?.showFeedback(
                    "Binding command failed (exit \(finished.terminationStatus))",
                    logSource: "binding"
                )
            }
        }
        do {
            try process.run()
        } catch {
            try? errorLog.close()
            try? FileManager.default.removeItem(at: logURL)
            reportBindingFailure("Binding command could not start: \(error.localizedDescription)")
        }
    }

    // MARK: - Capture actions

    /// Runs a capture with the launcher left open and key: the screenshot should
    /// include it, and `screencapture -i` must not look like the user clicked
    /// away. If the capture opens the annotator or a recording preview, that
    /// window keeps the focus instead of the launcher.
    private func captureKeepingPanel(_ body: @MainActor () async -> Void) async {
        let editorsBefore = annotateWindows.count + mediaPreviews.count
        let wasVisible = panel?.isVisible == true
        let previousSuppress = panel?.suppressAutoHide ?? false
        if wasVisible { panel?.suppressAutoHide = true }
        await body()
        if wasVisible,
           annotateWindows.count + mediaPreviews.count == editorsBefore,
           let panel {
            // The capture can trigger a system permission dialog and hide the
            // panel. show() also restores PanelController's own state, which
            // makeKeyAndOrderFront alone does not.
            if panel.isVisible {
                if !panel.quiet, !panel.panel.isKeyWindow { panel.panel.makeKeyAndOrderFront(nil) }
            } else {
                panel.show()
            }
        }
        panel?.suppressAutoHide = previousSuppress
    }

    /// Only full-screen captures ask for a display. Region and window drags
    /// are already interactive on the display where they happen.
    static func runScreenshotCapture(
        mode: CaptureMode,
        displays: [CaptureDisplay],
        pointerDisplayIndex: Int,
        choose: @escaping @MainActor ([CaptureDisplay], Int) async -> Int?,
        capture: @escaping @MainActor (Int?) async -> Void
    ) async -> Bool {
        guard mode.usesDisplayChooser else {
            await capture(nil)
            return true
        }
        return await CaptureDisplayPlan.run(
            displays: displays,
            pointerDisplayIndex: pointerDisplayIndex,
            choose: choose,
            capture: capture
        )
    }

    private func captureScreenshot(mode: CaptureMode = .screen) {
        // A thumbnail from an earlier shot must not end up in this one.
        screenshotHUD.dismiss()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.captureKeepingPanel {
                let displays = self.availableCaptureDisplays()
                let pointer = CaptureDisplays.pointerDefault(in: displays)
                let captured = await Self.runScreenshotCapture(
                    mode: mode,
                    displays: displays,
                    pointerDisplayIndex: pointer,
                    choose: { [weak self] displays, pointer in
                        guard let self else { return nil }
                        return await self.presentCaptureDisplayChooser(
                            displays: displays,
                            pointerDisplayIndex: pointer
                        )
                    },
                    capture: { [weak self] display in
                        guard let self else { return }
                        do {
                            let result = try await self.captureService.screenshot(mode, display: display)
                            // The service reports a saved file itself; a
                            // copy-only shot has nothing on disk to name.
                            if !FileManager.default.fileExists(atPath: result.url.path) {
                                self.captureFeedback("Screenshot copied")
                            }
                        } catch CaptureError.cancelled {
                            self.captureFeedback("Screenshot cancelled")
                        } catch {
                            Log.shared.error("Screenshot failed: \(error.localizedDescription)", source: "capture")
                            self.captureFeedback("Screenshot failed: \(error.localizedDescription)")
                        }
                    }
                )
                if !captured {
                    self.captureFeedback("Screenshot cancelled")
                }
            }
        }
    }

    private func availableCaptureDisplays() -> [CaptureDisplay] {
        if isScriptMode, let scriptCaptureDisplays { return scriptCaptureDisplays }
        return CaptureDisplays.active()
    }

    private func chooseCaptureDisplay() async -> CaptureDisplayPlan {
        let displays = availableCaptureDisplays()
        let pointer = CaptureDisplays.pointerDefault(in: displays)
        return await CaptureDisplayPlan.resolve(
            displays: displays,
            pointerDisplayIndex: pointer,
            choose: { [weak self] displays, pointer in
                guard let self else { return nil }
                return await self.presentCaptureDisplayChooser(
                    displays: displays,
                    pointerDisplayIndex: pointer
                )
            }
        )
    }

    /// Hides the launcher while the chooser is up and restores it afterwards,
    /// as the capture flow expects; the chooser itself is gone before capture.
    private func presentCaptureDisplayChooser(
        displays: [CaptureDisplay],
        pointerDisplayIndex: Int
    ) async -> Int? {
        let wasVisible = panel?.isVisible == true
        if wasVisible { panel?.hide(activatePrevious: false) }
        let selected = await captureDisplayChooser.show(
            displays: displays,
            pointerDisplayIndex: pointerDisplayIndex,
            theme: themeManager.theme
        )
        // Let the window server remove the chooser before the capture or restore.
        try? await Task.sleep(nanoseconds: 100_000_000)
        if wasVisible { panel?.show() }
        return selected
    }

    private func parseScriptCaptureDisplays(_ value: String) -> [CaptureDisplay] {
        if let count = Int(value), count > 0 {
            let real = CaptureDisplays.active()
            return (0..<count).map { position in
                let index = position + 1
                let template = position < real.count ? real[position] : nil
                return CaptureDisplay(
                    index: index,
                    name: template?.name ?? (index == 1 ? "Main display" : "Display \(index)"),
                    width: template?.width ?? (index == 1 ? 1728 : 1440),
                    height: template?.height ?? (index == 1 ? 1117 : 900),
                    displayID: template?.displayID
                )
            }
        }
        return value.split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { position, raw in
                let fields = raw.split(separator: "@", maxSplits: 1).map(String.init)
                let name = fields.first ?? raw
                var width = 1440
                var height = 900
                if fields.count == 2 {
                    let dims = fields[1].lowercased().split(separator: "x").compactMap { Int($0) }
                    if dims.count == 2 {
                        width = dims[0]
                        height = dims[1]
                    }
                }
                return CaptureDisplay(
                    index: position + 1,
                    name: name,
                    width: width,
                    height: height
                )
            }
    }

    /// One place every capture action reports through: the panel when it is
    /// open, a banner and the menu-bar item when it is not.
    private func captureFeedback(_ message: String) {
        showFeedback(message, logSource: "capture")
    }

    /// Shared by captures and hotkey failures so nothing visible is log-only.
    private func showFeedback(_ message: String, logSource: String) {
        guard !message.isEmpty else { return }
        if panel?.isVisible == true {
            searchController.setStatus(message, duration: 4)
        } else {
            SystemNotification.post(title: "Palette", body: message)
            flashMenuBar(message)
        }
        Log.shared.info("Feedback: \(message)", source: logSource)
    }

    /// Keeps a short status visible in the menu bar while the panel is closed.
    private func flashMenuBar(_ message: String) {
        guard let button = statusItem?.button else { return }
        let text = message.count > 40 ? String(message.prefix(39)) + "…" : message
        menuBarFlashTask?.cancel()
        menuBarFlashActive = true
        statusItem.length = NSStatusItem.variableLength
        button.title = " " + text
        button.toolTip = message
        menuBarFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.menuBarFlashActive = false
            self.applyStatusItemPresentation()
        }
    }

    private var statusToolTip: String {
        "Palette — \(currentHotKey?.prettyDisplay ?? configuration.hotkey)"
    }

    /// Menu bar shows the recording indicator and elapsed time while recording,
    /// and the normal palette icon otherwise.
    private func applyStatusItemPresentation() {
        guard let statusItem, let button = statusItem.button, !menuBarFlashActive else { return }
        let state = StatusItemDisplay.state(
            isRecording: captureService.isRecording,
            elapsed: captureService.recordingElapsed,
            baseToolTip: statusToolTip
        )
        if state.isRecording {
            statusItem.length = NSStatusItem.variableLength
            button.image = Self.recordingStatusIcon()
            button.title = state.title
            button.toolTip = state.toolTip
        } else {
            statusItem.length = NSStatusItem.squareLength
            button.image = Self.statusBarIcon()
            button.image?.isTemplate = true
            button.title = ""
            button.toolTip = statusToolTip
        }
    }

    private func startRecordingStatusUpdates() {
        recordingStatusTask?.cancel()
        menuBarFlashTask?.cancel()
        menuBarFlashTask = nil
        menuBarFlashActive = false
        applyStatusItemPresentation()
        recordingStatusTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.captureService.isRecording else { break }
                self.applyStatusItemPresentation()
            }
        }
    }

    private func stopRecordingStatusUpdates() {
        recordingStatusTask?.cancel()
        recordingStatusTask = nil
        applyStatusItemPresentation()
    }

    /// Hotkey and `/rec` both land here: ask for audio, microphone, display and
    /// area before anything is recorded.
    private func presentRecordingOptions() {
        guard !captureService.isRecording else { return }
        if let existing = recordingOptionsPanel {
            recordingOptionsPanel = nil
            existing.discard()
        }
        let capture = captureService.config
        let cached = recordingDevices
        let displays = availableCaptureDisplays()
        let pointerDisplay = CaptureDisplays.pointerDefault(in: displays)
        let controller = RecordingOptionsPanelController(
            options: RecordingOptions(capture: capture, defaultDisplay: pointerDisplay),
            displays: displays,
            microphones: cached?.microphones ?? [],
            format: capture.recordingFormat,
            themeManager: themeManager,
            onRecord: { [weak self] options in self?.beginRecording(options) },
            onCancel: { [weak self] in
                self?.recordingOptionsPanel = nil
                self?.captureFeedback("Recording cancelled")
            }
        )
        controller.displayProvider = { [weak self] in
            self?.availableCaptureDisplays() ?? CaptureDisplays.active()
        }
        controller.chooseRegion = { [weak self] existing in
            guard let self else { return nil }
            return await self.regionSelector.select(existing: existing)
        }
        recordingOptionsPanel = controller
        // The launcher shares the screen with whatever is about to be recorded.
        panel?.hide(activatePrevious: false)
        controller.show()
        refreshRecordingDevices(cached: cached)
    }

    /// Shows the panel first, then fills the device pickers. Displays are cheap
    /// to read on the main thread; microphone discovery starts AVFoundation and
    /// is what used to stall the hotkey.
    private func refreshRecordingDevices(cached: RecordingDeviceSnapshot?) {
        if let cached, Date().timeIntervalSince(cached.loadedAt) < 5 { return }
        let displays = availableCaptureDisplays()
        recordingOptionsPanel?.updateDevices(
            displays: displays,
            microphones: cached?.microphones ?? []
        )
        recordingDevicesTask?.cancel()
        recordingDevicesTask = Task { @MainActor [weak self] in
            let microphones = await Task.detached(priority: .userInitiated, operation: {
                CaptureMicrophones.active()
            }).value
            guard !Task.isCancelled, let self else { return }
            // The display list may have changed while microphones were discovered.
            let latestDisplays = self.availableCaptureDisplays()
            self.recordingDevices = RecordingDeviceSnapshot(
                displays: latestDisplays,
                microphones: microphones,
                loadedAt: Date()
            )
            self.recordingOptionsPanel?.updateDevices(displays: latestDisplays, microphones: microphones)
        }
    }

    private func beginRecording(_ options: RecordingOptions) {
        var capture = captureService.config
        options.apply(to: &capture)
        // Writing through the service persists the choice for the next press.
        captureService.config = capture
        recordingOptionsPanel?.discard()
        recordingOptionsPanel = nil
        // The confirmation thumbnail and the options panel must be gone before
        // screencapture looks at the screen.
        screenshotHUD.dismiss()
        if capture.hidePalette { panel?.hide(activatePrevious: false) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // One turn of the run loop plus a beat: closing a panel is not
            // synchronous with the window server.
            await Task.yield()
            try? await Task.sleep(nanoseconds: 200_000_000)
            do {
                try self.captureService.startRecording()
                self.recordingBoundaryCoordinator.started(options)
                self.recordingControlCoordinator.started(options)
                self.startRecordingStatusUpdates()
            } catch {
                self.recordingBoundaryCoordinator.failed()
                self.recordingControlCoordinator.failed()
                self.stopRecordingStatusUpdates()
                Log.shared.error("Recording failed: \(error.localizedDescription)", source: "capture")
                self.captureFeedback("Recording failed: \(error.localizedDescription)")
            }
            self.statusPanel?.refreshSoon()
        }
    }

    private func toggleRecording() {
        if captureService.isRecording {
            stopRecording()
        } else {
            presentRecordingOptions()
        }
    }

    private func stopRecording() {
        Task { @MainActor [weak self] in
            _ = await self?.captureHostStopRecording()
        }
    }

    // MARK: - Capture plugin host services

    private func captureHostState() -> CaptureHostState {
        let config = captureService.config
        return CaptureHostState(
            delay: config.delay,
            hidePalette: config.hidePalette,
            directory: config.directory,
            gallery: config.gallery,
            screenshotFormat: config.screenshotFormat,
            recording: captureService.isRecording,
            elapsedMs: Int((captureService.recordingElapsed * 1000).rounded()),
            lastScreenshotPath: lastScreenshotURL?.path
        )
    }

    /// Old `ShotProvider`/`RecProvider` action flow, kept here because the
    /// capture plugins only speak JSON-RPC to the kernel.
    private func captureHostBeginCapture(mode rawMode: String, annotate: Bool) async -> Bool {
        if rawMode == "recording" {
            guard !captureService.isRecording else { return false }
            presentRecordingOptions()
            return true
        }
        guard let mode = CaptureMode(rawValue: rawMode) else { return false }
        captureService.annotateNextCapture = annotate
        if captureService.config.hidePalette {
            screenshotHUD.dismiss()
            panel?.hide(activatePrevious: false)
        }
        // Give the panel a beat to leave the screen before capturing.
        try? await Task.sleep(nanoseconds: 180_000_000)
        do {
            if mode.usesDisplayChooser {
                let plan = await chooseCaptureDisplay()
                guard case .capture(let display) = plan else {
                    await searchController?.notify("Screenshot cancelled")
                    return false
                }
                _ = try await captureService.screenshot(mode, display: display)
            } else {
                _ = try await captureService.screenshot(mode, display: nil)
            }
            return true
        } catch {
            searchController?.setStatus(error.localizedDescription, duration: 8)
            return false
        }
    }

    private func captureHostStopRecording() async -> String? {
        do {
            let url = try await captureService.stopRecording()
            statusPanel?.refreshSoon()
            return url.path
        } catch {
            recordingBoundaryCoordinator.stopped()
            recordingControlCoordinator.stopped()
            stopRecordingStatusUpdates()
            Log.shared.error("Recording failed: \(error.localizedDescription)", source: "capture")
            captureFeedback("Recording failed: \(error.localizedDescription)")
            statusPanel?.refreshSoon()
            return nil
        }
    }

    private func captureHostRecognizeLastScreenshot(openLink: Bool) async -> String? {
        guard let url = lastScreenshotURL, let image = NSImage(contentsOf: url) else {
            return "No last screenshot"
        }
        do {
            let recognition = try await ImageTextRecognition.recognize(image)
            if openLink {
                guard let raw = recognition.firstLink,
                      ImageTextRecognition.isOpenable(raw),
                      let link = URL(string: raw) else { return "No link found" }
                guard launcher.openURL(link.absoluteString) else {
                    return "Could not open \(link.host ?? raw)"
                }
                return "Opening \(link.host ?? raw)"
            }
            let text = recognition.text
            guard !text.isEmpty else { return "No text found" }
            await searchController?.copyToClipboard(text, concealed: false, clearAfterMs: nil)
            return "Text copied (\(text.count) chars)"
        } catch {
            return "Text recognition failed"
        }
    }

    // MARK: - Last capture

    private func rememberCapture(_ url: URL, recording: Bool) {
        lastCaptureURL = url
        if recording {
            lastRecordingURL = url
        } else {
            lastScreenshotURL = url
        }
        statusPanel?.refreshSoon()
    }

    private func copyLastPath() {
        guard let url = lastCaptureURL, FileManager.default.fileExists(atPath: url.path) else {
            captureFeedback("No capture to copy")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
        ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
        captureFeedback("Path copied")
    }

    private func revealLastCapture() {
        guard let url = lastCaptureURL else {
            captureFeedback("No capture to reveal")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        captureFeedback("Revealed \(url.lastPathComponent) in Finder")
    }

    private func showLastRecording() {
        guard let url = lastRecordingURL, FileManager.default.fileExists(atPath: url.path) else {
            captureFeedback("The last recording is no longer on disk")
            return
        }
        openMediaPreview(url)
    }

    private func showLastScreenshot() {
        guard let url = lastScreenshotURL, FileManager.default.fileExists(atPath: url.path) else {
            captureFeedback("The last screenshot is no longer on disk")
            return
        }
        openAnnotator(url)
    }

    private func pinLastScreenshot() {
        guard let url = lastScreenshotURL, FileManager.default.fileExists(atPath: url.path) else {
            captureFeedback("The last screenshot is no longer on disk")
            return
        }
        pinScreenshot(url)
    }

    /// Pins the bytes already on disk; the pin is session-only.
    private func pinScreenshot(_ url: URL) {
        guard pinnedScreenshots.pin(url: url) else {
            captureFeedback("Could not pin \(url.lastPathComponent)")
            return
        }
        captureFeedback("Pinned \(url.lastPathComponent) · hold ⌥ to move")
    }

    /// On-device Vision read of the last screenshot, shared by the two menu
    /// commands. Nothing is uploaded.
    private func copyTextFromLastScreenshot() {
        Task { @MainActor in
            guard let recognition = await lastScreenshotText() else { return }
            guard !recognition.text.isEmpty else {
                captureFeedback("No text found")
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(recognition.text, forType: .string)
            ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
            captureFeedback("Text copied (\(recognition.text.count) chars)")
        }
    }

    private func openLastScreenshotLink() {
        Task { @MainActor in
            guard let recognition = await lastScreenshotText() else { return }
            guard let raw = recognition.firstLink,
                  ImageTextRecognition.isOpenable(raw),
                  let url = URL(string: raw) else {
                captureFeedback("No link found")
                return
            }
            if launcher.openURL(url.absoluteString) {
                captureFeedback("Opened \(url.host ?? raw)")
            } else {
                captureFeedback("Could not open \(url.host ?? raw)")
            }
        }
    }

    private func lastScreenshotText() async -> RecognizedImageText? {
        guard let url = lastScreenshotURL, FileManager.default.fileExists(atPath: url.path) else {
            captureFeedback("The last screenshot is no longer on disk")
            return nil
        }
        // Decode ImageIO's source off-main; Vision already runs there too.
        guard let image = await Task.detached(priority: .userInitiated, operation: {
            ScreenshotThumbnail.cgImage(at: url)
        }).value else {
            captureFeedback("Could not read \(url.lastPathComponent)")
            return nil
        }
        do {
            return try await ImageTextRecognition.recognize(image)
        } catch {
            captureFeedback("Text recognition failed")
            return nil
        }
    }

    // MARK: - Annotate and preview

    /// Palette is a menu-bar app. Editing and preview windows need a Dock icon
    /// and a normal app menu, so the policy follows them and nothing else —
    /// scanning NSApp.windows used to leave the Dock icon behind whenever any
    /// other window happened to be visible.
    private func updateActivationPolicy() {
        // Scripted runs stay accessory: no Dock icon and no focus change.
        if isScriptMode {
            if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
            return
        }
        let askNeedsDock = askWindow?.window?.isVisible == true
            || askWindow?.isStreaming == true
            || (NSApp.dockTile.badgeLabel?.isEmpty == false)
        let editing = !annotateWindows.isEmpty || !mediaPreviews.isEmpty || askNeedsDock
        let policy: NSApplication.ActivationPolicy = editing ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        Log.shared.info("Activation policy: \(editing ? "regular" : "accessory")", source: "app")
    }

    private func openAnnotator(_ url: URL) {
        Log.shared.info("Annotator: opening \(url.path)", source: "capture")
        Task { @MainActor [weak self] in
            guard let self else { return }
            // A full-size screenshot decode belongs on a background thread.
            let decoded = await Task.detached(priority: .userInitiated, operation: {
                ScreenshotThumbnail.cgImage(at: url)
            }).value
            guard let decoded else {
                Log.shared.error("Annotator: could not read \(url.path)", source: "capture")
                await self.searchController.notify("Could not open \(url.lastPathComponent) for editing")
                return
            }
            let image = NSImage(
                cgImage: decoded,
                size: NSSize(width: decoded.width, height: decoded.height)
            )
            let controller = AnnotateWindowController(
                image: image,
                url: url,
                themeManager: self.themeManager,
                onCopiedToPasteboard: { [weak self] copy in self?.recordPaletteCopy(copy) }
            )
            controller.onClose = { [weak self, weak controller] in
                guard let self, let controller else { return }
                self.annotateWindows.removeAll { $0 === controller }
                self.updateActivationPolicy()
            }
            self.annotateWindows.append(controller)
            self.updateActivationPolicy()
            Log.shared.info("Annotator: window \(self.annotateWindows.count) open", source: "capture")
            controller.show()
        }
    }

    /// Headless check of the annotator: draws every shape, crops, and writes
    /// the result. Used by the script runner, not by the UI.
    private func annotateExport(_ spec: String) {
        let parts = spec.split(separator: "|").map(String.init)
        guard parts.count == 2, let image = NSImage(contentsOfFile: parts[0]) else {
            Log.shared.error("annotate_export needs source|destination", source: "capture")
            return
        }
        let editor = AnnotationEditor(image: image, url: nil)
        editor.add(.arrow(
            from: CGPoint(x: 0.1, y: 0.1),
            to: CGPoint(x: 0.4, y: 0.35),
            color: .systemRed,
            width: 0.004
        ))
        editor.add(.rectangle(
            rect: CGRect(x: 0.5, y: 0.1, width: 0.3, height: 0.2),
            color: .systemBlue,
            width: 0.004
        ))
        editor.color = .systemYellow
        editor.textSize = 0.06
        editor.addText(at: CGPoint(x: 0.1, y: 0.6), text: "Palette")
        editor.crop(to: CGRect(x: 0.05, y: 0.05, width: 0.8, height: 0.8))
        guard let data = editor.renderedPNG() else {
            Log.shared.error("annotate_export could not encode", source: "capture")
            return
        }
        do {
            try data.write(to: URL(fileURLWithPath: parts[1]))
            Log.shared.info("Annotated sample written to \(parts[1])", source: "capture")
        } catch {
            Log.shared.error("annotate_export failed: \(error.localizedDescription)", source: "capture")
        }
    }

    /// Posts a real mouse drag into the annotator window. System-wide synthetic
    /// input needs Accessibility, but a window can always send itself events,
    /// and SwiftUI handles them exactly like a user's drag.
    private func simulateDrag(_ spec: String) async -> Int {
        let parts = spec.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return 0 }
        guard let window = annotateWindows.last?.window, let view = window.contentView else {
            Log.shared.error("ui_drag: no annotator window", source: "capture")
            return 0
        }
        let size = view.bounds.size
        func point(_ fx: Double, _ fy: Double) -> NSPoint {
            NSPoint(x: fx * size.width, y: (1 - fy) * size.height)
        }
        let start = point(parts[0], parts[1])
        let end = point(parts[2], parts[3])

        func send(_ type: NSEvent.EventType, _ location: NSPoint) {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) else { return }
            // The run loop routes it like a real click; sendEvent alone misses
            // SwiftUI's gesture monitor.
            NSApp.postEvent(event, atStart: false)
        }

        window.makeKey()
        send(.leftMouseDown, start)
        try? await Task.sleep(nanoseconds: 50_000_000)
        for step in 1...10 {
            let t = Double(step) / 10
            send(.leftMouseDragged, NSPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            ))
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        send(.leftMouseUp, end)
        try? await Task.sleep(nanoseconds: 200_000_000)
        let count = annotationShapeCount()
        Log.shared.info("ui_drag: \(spec) -> \(count) shape(s)", source: "capture")
        return count
    }

    private func annotationShapeCount() -> Int {
        annotateWindows.last?.shapeCount ?? 0
    }

    /// Sound plus a brief thumbnail: a capture must never look like nothing
    /// happened.
    private func confirmCapture(_ url: URL) {
        if configuration.capture.captureSound {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }
        guard configuration.capture.captureThumbnail else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        thumbnailTask?.cancel()
        thumbnailTask = Task { @MainActor [weak self] in
            // ImageIO downsamples while reading, so the HUD never decodes the
            // full screenshot on the main thread.
            let image = await Task.detached(priority: .userInitiated, operation: {
                ScreenshotThumbnail.image(at: url, scale: scale)
            }).value
            guard !Task.isCancelled, let self, let image else { return }
            self.screenshotHUD.show(
                image: image,
                title: url.lastPathComponent,
                theme: self.themeManager.theme
            ) { [weak self] in
                self?.openAnnotator(url)
            }
        }
    }

    private func openMediaPreview(_ url: URL, conversionPending: Bool = false) {
        // One preview at a time: a new recording replaces the old window
        // instead of stacking a second player exactly on top of it.
        let previous = mediaPreviews
        mediaPreviews.removeAll()
        for controller in previous { controller.close() }
        let controller = MediaPreviewWindowController(
            url: url,
            conversionPending: conversionPending,
            themeManager: themeManager
        )
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.mediaPreviews.removeAll { $0 === controller }
            self.updateActivationPolicy()
        }
        mediaPreviews.append(controller)
        updateActivationPolicy()
        controller.show()
    }

    /// Opens the single ask chat window. A question starts a fresh chat; an
    /// empty question re-shows the existing transcript.
    private func showAskWindow(question: String, model: AskModel? = nil) {
        guard let askService else { return }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, let existing = askWindow {
            let panelFrame = panel?.isVisible == true ? panel?.panel.frame : nil
            existing.show(below: panelFrame)
            updateActivationPolicy()
            return
        }
        if let existing = askWindow {
            existing.close()
            askWindow = nil
        }
        panel?.suppressAutoHide = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let selected = if let model { model } else { await askService.selectedModel() }
            let controller = AskWindowController(
                service: askService,
                question: trimmed,
                model: selected,
                themeManager: self.themeManager,
                notify: self.configuration.ask.notify,
                webSearch: self.configuration.ask.webSearch,
                onOpenSettings: { [weak self] in self?.openAskSettingsFromWindow() }
            )
            controller.onClose = { [weak self] in
                guard let self else { return }
                self.panel?.suppressAutoHide = self.askWindow?.window?.isVisible == true
                self.updateActivationPolicy()
            }
            controller.onStatusChange = { [weak self] in
                guard let self else { return }
                self.panel?.suppressAutoHide = self.askWindow?.window?.isVisible == true
                self.updateActivationPolicy()
            }
            self.askWindow = controller
            self.updateActivationPolicy()
            let panelFrame = self.panel?.isVisible == true ? self.panel?.panel.frame : nil
            controller.show(below: panelFrame)
            // Reopening with no question restores the last chat instead of an
            // empty transcript.
            if trimmed.isEmpty,
               let lastID = await askService.lastChatID(),
               let chat = (try? await askService.chats(limit: 200))?
                   .first(where: { $0.id == lastID }) {
                controller.open(chat: chat)
            }
        }
    }

    /// ⌘⌥A: show the existing chat or hide it. Hiding never cancels a request.
    private func toggleAskWindow() {
        if let controller = askWindow, let window = controller.window, window.isMiniaturized {
            let panelFrame = panel?.isVisible == true ? panel?.panel.frame : nil
            controller.show(below: panelFrame)
            updateActivationPolicy()
            return
        }
        if let controller = askWindow, let window = controller.window, window.isVisible {
            window.orderOut(nil)
            panel?.suppressAutoHide = false
            updateActivationPolicy()
            return
        }
        if let existing = askWindow {
            let panelFrame = panel?.isVisible == true ? panel?.panel.frame : nil
            existing.show(below: panelFrame)
            updateActivationPolicy()
            return
        }
        showAskWindow(question: "")
    }

    @objc private func showAskWindowFromMenu() {
        toggleAskWindow()
    }

    private func showAboutWindow() {
        if aboutWindow == nil {
            aboutWindow = AboutWindowController(themeManager: themeManager)
        }
        aboutWindow?.show()
    }

    @objc private func showAboutWindowFromMenu() {
        showAboutWindow()
    }

    /// Opens the Nth saved chat in the current ask window. Script-only hook so
    /// the relaunch test can restore a transcript without mouse input.
    private func openSavedChat(at index: Int) {
        guard let askService, let controller = askWindow else { return }
        Task { @MainActor in
            guard let chats = try? await askService.chats(limit: 200),
                  chats.indices.contains(index) else { return }
            controller.open(chat: chats[index])
        }
    }

    /// Capture windows outlive theme changes; their SwiftUI content observes the
    /// theme manager, but the AppKit window chrome needs this nudge.
    private func applyThemeToCaptureWindows(_ theme: Theme) {
        onboardingWindow?.appearance = theme.nsAppearance
        onboardingWindow?.backgroundColor = theme.nsColor(theme.palette.bg)
        for controller in annotateWindows { controller.apply(theme: theme) }
        for controller in mediaPreviews { controller.apply(theme: theme) }
        askWindow?.apply(theme: theme)
        aboutWindow?.apply(theme: theme)
    }

    private func performCapture(_ command: CaptureMenuCommand) {
        switch command {
        case .startRecording:
            presentRecordingOptions()
        case .stopRecording:
            stopRecording()
        case .copyLastPath:
            copyLastPath()
        case .revealLastCapture:
            revealLastCapture()
        case .showLastRecording:
            showLastRecording()
        case .showLastScreenshot:
            showLastScreenshot()
        case .pinLastScreenshot:
            pinLastScreenshot()
        case .copyTextFromLastScreenshot:
            copyTextFromLastScreenshot()
        case .openLastScreenshotLink:
            openLastScreenshotLink()
        }
    }

    private func toggleTerminalPanel() {
        guard let controller = searchController else { return }
        if controller.terminalActive {
            controller.closeTerminalPanel()
            return
        }
        if controller.scratchpadActive {
            controller.closeScratchpad(save: true)
        }
        controller.openTerminalPanel()
    }

    private func toggleScratchpad() {
        guard let controller = searchController else { return }
        switch HotkeyTargets.scratchpadAction(
            panelVisible: panel?.isVisible == true,
            listActive: controller.scratchpadListActive
        ) {
        case .hide:
            panel?.hide()
        case .showList:
            controller.openScratchpadList()
        }
    }

    /// Palette's own copies are skipped by the monitor, so screenshots,
    /// annotated images and recordings are recorded here instead. Path and
    /// reveal copies never reach this. The caller only hands over bytes: the
    /// one decode or icon lookup and the file write happen at utility
    /// priority, so the panel hide and the capture feedback never wait.
    private func recordPaletteCopy(_ copy: PaletteClipboardCopy) {
        guard let store else { return }
        let limits = configuration.clipboard
        let handedOver = Date()
        let controller = searchController
        Task.detached(priority: .utility) {
            let prepared = copy.prepared()
            let inserted = (try? await store.insertPaletteCopy(
                prepared,
                maxImages: limits.maxImages,
                maxFiles: limits.maxFiles
            )) ?? false
            let milliseconds = Int(Date().timeIntervalSince(handedOver) * 1000)
            switch prepared {
            case .image(let image):
                Log.shared.info(
                    "Palette screenshot stored in \(milliseconds) ms (new=\(inserted), \(image.png.count) bytes, \(image.width)x\(image.height), thumb=\(image.thumbnail?.count ?? 0) bytes)",
                    source: "clipboard"
                )
            case .files(let paths, let thumbnail):
                Log.shared.info(
                    "Palette file copy stored in \(milliseconds) ms (new=\(inserted), \(paths.count) file(s), thumb=\(thumbnail?.count ?? 0) bytes)",
                    source: "clipboard"
                )
            }
            await MainActor.run { controller?.clipboardDidChange() }
        }
    }

    private func configureClipboard() {
        pasteboard?.autoClearAfterMs = configuration.clipboard.autoClearSeconds * 1_000
        guard !isScriptMode, configuration.clipboard.enabled else {
            clipboardMonitor?.stop()
            clipboardMonitor = nil
            return
        }
        let store = store!
        let textLimit = configuration.clipboard.maxText
        let imageLimit = configuration.clipboard.maxImages
        let fileLimit = configuration.clipboard.maxFiles
        // A reload (including every Settings keystroke) must not drop a copy
        // that landed while the config was being applied, so an existing
        // monitor keeps its last change count.
        let monitor = clipboardMonitor ?? ClipboardMonitor()
        let controller = searchController
        monitor.setIgnoredApps(configuration.clipboard.ignoredApps)
        monitor.onCapture = { capture in
            Task {
                switch capture {
                case .text(let text):
                    _ = try? await store.insertClipboard(text: text, maxEntries: textLimit)
                case .image(let png, let thumbnail, let width, let height):
                    _ = try? await store.insertClipboardImage(
                        png: png,
                        thumbnail: thumbnail,
                        width: width,
                        height: height,
                        maxEntries: imageLimit
                    )
                case .files(let paths, let thumbnail):
                    _ = try? await store.insertClipboardFiles(
                        paths: paths,
                        thumbnail: thumbnail,
                        maxEntries: fileLimit
                    )
                }
                await MainActor.run {
                    controller?.clipboardDidChange()
                }
            }
        }
        monitor.start(intervalMs: configuration.clipboard.pollMs, preserveChangeCount: clipboardMonitor != nil)
        clipboardMonitor = monitor
    }

    /// Snippet auto-expansion stays off unless `[snippets] auto_expand = true`.
    /// Scripted runs never start the event tap.
    private func configureSnippetExpansion() {
        guard !isScriptMode, configuration.snippets.autoExpand else {
            snippetExpander?.stop()
            return
        }
        let expander: SnippetAutoExpander
        if let existing = snippetExpander {
            expander = existing
        } else {
            let created = SnippetAutoExpander()
            created.onStatus = { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.searchController?.setStatus(message, duration: 8)
                }
            }
            snippetExpander = created
            expander = created
        }
        expander.configure(
            enabled: true,
            snippets: loadSnippetsForExpansion(),
            delimiters: configuration.snippets.delimiters
        )
    }

    private func reloadSnippetsForExpansion() {
        guard !isScriptMode, configuration.snippets.autoExpand, let expander = snippetExpander else { return }
        expander.reload(
            snippets: loadSnippetsForExpansion(),
            delimiters: configuration.snippets.delimiters
        )
    }

    private func loadSnippetsForExpansion() -> [SnippetRecord] {
        let store = SnippetStore(fileURL: paths.configDir.appendingPathComponent("snippets.toml"))
        do {
            return try store.load()
        } catch {
            Log.shared.warn(
                "Could not load snippets for auto-expansion: \(error.localizedDescription)",
                source: "snippets"
            )
            return []
        }
    }

    private func providerSettingsInfo() -> [ProviderSettingsInfo] {
        registry.providers.map {
            ProviderSettingsInfo(
                id: $0.descriptor.id,
                name: $0.descriptor.name,
                trigger: $0.descriptor.trigger,
                isGlobal: $0.descriptor.isGlobal,
                group: $0.descriptor.group
            )
        }
    }

    /// Skip means "Essentials", not "everything": the user declined setup, so
    /// keep the rail to the same small set Finish would.
    private func skipOnboarding() {
        let essentials = OnboardingView.applying(
            .essentials,
            to: configuration,
            providers: providerSettingsInfo()
        )
        var saved = false
        do {
            try writeConfig(essentials)
            saved = true
        } catch {
            Log.shared.warn("Could not save the Essentials preset: \(error.localizedDescription)", source: "onboarding")
        }
        if Self.shouldMarkOnboardingComplete(saved: saved, isScriptMode: isScriptMode) {
            UserDefaults.standard.set(true, forKey: "onboardingCompleted")
        }
        onboardingWindow?.close()
        onboardingWindow = nil
        reload(quiet: false)
    }

    /// The flag only moves after a successful save, so a failed write offers
    /// setup again instead of pretending the user finished it.
    static func shouldMarkOnboardingComplete(saved: Bool, isScriptMode: Bool) -> Bool {
        saved && !isScriptMode
    }

    private func showOnboardingIfNeeded() {
        guard shouldShowOnboarding else { return }
        let view = OnboardingView(
            themeManager: themeManager,
            config: configuration,
            providers: providerSettingsInfo(),
            onFinish: { [weak self] updated in
                guard let self else { return }
                var saved = false
                do {
                    try self.writeConfig(updated)
                    saved = true
                } catch {
                    self.searchController.setStatus("Could not save setup: \(error.localizedDescription)", duration: 4)
                }
                if AppDelegate.shouldMarkOnboardingComplete(saved: saved, isScriptMode: self.isScriptMode) {
                    UserDefaults.standard.set(true, forKey: "onboardingCompleted")
                }
                self.onboardingWindow?.close()
                self.onboardingWindow = nil
                self.reload(quiet: false)
            },
            onSkip: { [weak self] in self?.skipOnboarding() }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Set up Palette"
        window.appearance = themeManager.theme.nsAppearance
        // A clear background left the title bar area blank; match the content.
        window.isOpaque = false
        window.backgroundColor = themeManager.theme.nsColor(themeManager.theme.palette.bg)
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        window.center()
        onboardingWindow = window
        WindowPresentation.present(window)
    }

    private func seedCommandsFile() {
        let file = paths.configDir.appendingPathComponent("commands.toml")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
            try CommandProvider.example.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            Log.shared.warn("Could not seed commands.toml: \(error.localizedDescription)", source: "providers")
        }
    }

    private func seedBookmarksFile() {
        let file = paths.bookmarksFile
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
            try BookmarkProvider.example.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            Log.shared.warn("Could not seed bookmarks.toml: \(error.localizedDescription)", source: "providers")
        }
    }

    private func seedQuicklinksFile() {
        let file = paths.quicklinksFile
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
            try QuicklinkProvider.example.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            Log.shared.warn("Could not seed quicklinks.toml: \(error.localizedDescription)", source: "providers")
        }
    }

    // MARK: - palette:// URLs

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handlePaletteURL(url) }
    }

    /// Applies the explicit `palette://` allowlist (search, provider, quicklink).
    /// Unknown links are refused with visible feedback; nothing runs a shell.
    private func handlePaletteURL(_ url: URL) {
        guard searchController != nil, panel != nil else {
            pendingPaletteURLs.append(url)
            return
        }
        guard let command = PaletteURL.parse(url.absoluteString) else {
            Log.shared.warn("Unsupported palette:// URL rejected: \(url.absoluteString)", source: "url")
            showFeedback("Unsupported palette:// link", logSource: "url")
            return
        }
        let query = PaletteURL.query(for: command, prefix: configuration.providerPrefix)
        panel.show()
        searchController.openPalette(query: query)
    }

    // MARK: - First-run prompts

    /// One-time consent for the whole-home walk. The whole-home walk waits
    /// until the user answers; the narrow scopes still prewarm. The prompt is
    /// a sheet on the panel, never a launch-blocking modal.
    private func askForHomeIndexingConsent(registry: ProviderRegistry) -> Bool {
        if let consent = configuration.indexingHomeConsent { return consent }
        let home = (NSHomeDirectory() as NSString).standardizingPath
        let usesHome = registry.providers.contains { provider in
            guard provider.descriptor.capabilities.contains("files") else { return false }
            let scopeName = pluginHost?
                .manifest(for: provider.descriptor.id)?
                .settingsSchema["scope_name"]?
                .defaultValue?
                .stringValue ?? "home"
            let scope = configuration.scopes[scopeName] ?? (scopeName == "home" ? .home : nil)
            return scope?.expandedRoots.contains(home) == true
        }
        guard usesHome, !isScriptMode, !shouldShowOnboarding else { return false }
        enqueueLaunchPrompt(.homeIndexing)
        return false
    }

    /// One prompt for a tool a default provider cannot run without. The answer
    /// is stored, so it is never asked twice — and never from inside a search.
    private func checkDefaultProviderTools() {
        guard !isScriptMode, !shouldShowOnboarding else { return }
        guard !missingToolNeeds().isEmpty else { return }
        enqueueLaunchPrompt(.missingTools)
    }

    private func missingToolNeeds() -> [MissingToolNeed] {
        let acknowledged = Set(configuration.missingToolAcknowledged)
        let enabled = Set(configuration.globalProviders).union(["apps"])
        return registry.providers.compactMap { provider in
            let id = provider.descriptor.id
            guard enabled.contains(id), !acknowledged.contains(id) else { return nil }
            let missing = ProviderRequirements.missing(ProviderToolRequirements.requirements(for: provider))
            return missing.isEmpty
                ? nil
                : MissingToolNeed(providerID: id, providerName: provider.descriptor.name, missing: missing)
        }
    }

    private func enqueueLaunchPrompt(_ prompt: LaunchPrompt) {
        guard !pendingLaunchPrompts.contains(prompt) else { return }
        pendingLaunchPrompts.append(prompt)
        presentPendingLaunchPromptIfNeeded()
    }

    /// Sheets only ever attach to the visible panel, so a hidden or scripted
    /// launch never waits on an off-screen prompt and the first search runs.
    private func presentPendingLaunchPromptIfNeeded() {
        guard !presentingLaunchPrompt, let panel, panel.isVisible else { return }
        while let prompt = pendingLaunchPrompts.first {
            let alert: NSAlert
            let finish: (NSApplication.ModalResponse) -> Void
            switch prompt {
            case .homeIndexing:
                guard configuration.indexingHomeConsent == nil else {
                    pendingLaunchPrompts.removeFirst()
                    continue
                }
                alert = homeIndexingAlert()
                finish = { [weak self] response in self?.finishHomeIndexingConsent(response) }
            case .missingTools:
                let needs = missingToolNeeds()
                guard !needs.isEmpty else {
                    pendingLaunchPrompts.removeFirst()
                    continue
                }
                alert = missingToolsAlert(needs)
                finish = { [weak self] response in self?.finishMissingTools(needs, response: response) }
            }
            presentingLaunchPrompt = true
            alert.beginSheetModal(for: panel.panel) { [weak self] response in
                Task { @MainActor in
                    guard let self else { return }
                    // Panel closed under the sheet: keep the prompt for next open.
                    guard response != .abort else {
                        self.presentingLaunchPrompt = false
                        return
                    }
                    self.pendingLaunchPrompts.removeFirst()
                    finish(response)
                    self.presentingLaunchPrompt = false
                    self.presentPendingLaunchPromptIfNeeded()
                }
            }
            return
        }
    }

    private func homeIndexingAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Index your home folder for /edit?"
        alert.informativeText = """
        Palette will read file names under ~ so the file picker can find them. \
        macOS may ask for folder access; Desktop, Documents, Downloads, Library \
        and the other system folders are skipped. You can answer again in Settings.
        """
        alert.addButton(withTitle: "Index Home Folder")
        alert.addButton(withTitle: "Not Now")
        return alert
    }

    private func finishHomeIndexingConsent(_ response: NSApplication.ModalResponse) {
        let consent = response == .alertFirstButtonReturn
        configuration.indexingHomeConsent = consent
        do {
            try writeConfig(configuration)
        } catch {
            Log.shared.warn("Could not save the home indexing choice: \(error.localizedDescription)", source: "app")
        }
        pluginHost?.updateConfiguration(configuration.plugins, settings: pluginSettings())
    }

    private func missingToolsAlert(_ needs: [MissingToolNeed]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = needs.count == 1
            ? "A source needs a tool that is not installed"
            : "\(needs.count) sources need tools that are not installed"
        alert.informativeText = needs.map { need in
            "\(need.providerName) needs \(need.missing.map(\.tool).joined(separator: ", ")) — "
                + need.missing.map(\.why).joined(separator: " · ")
                + "\n"
                + need.missing.map(\.install).joined(separator: "\n")
        }.joined(separator: "\n\n")
        alert.addButton(withTitle: "Keep Enabled")
        alert.addButton(withTitle: "Copy Commands")
        alert.addButton(withTitle: "Disable")
        return alert
    }

    private func finishMissingTools(_ needs: [MissingToolNeed], response: NSApplication.ModalResponse) {
        let commands = needs.flatMap { $0.missing.map(\.install) }
        if response == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commands.joined(separator: "\n"), forType: .string)
        }
        configuration.missingToolAcknowledged += needs.map(\.providerID)
        if response == .alertThirdButtonReturn {
            configuration.disabledProviders += needs.map(\.providerID)
            try? writeConfig(configuration)
            reload(quiet: true)
        } else if !commands.isEmpty {
            try? writeConfig(configuration)
        }
    }

    /// Remove the old auto-seeded `neof` paths manifest. Custom user files are
    /// left alone; the bundled `neof` plugin replaces the seed now.
    private func retireLegacySeededNeofProvider() {
        let neof = paths.providersDir.appendingPathComponent("neof", isDirectory: true)
        let manifest = neof.appendingPathComponent("provider.toml")
        let seeded = [
            """
            # Neovide file picker. This is a user-level copy of the bundled neo
            # provider, showing how to add your own provider manifest.
            id = "neof"
            name = "Neovide Files"
            trigger = "neof"
            engine = "paths"
            kind = "files"
            scope = "projects"
            open_with = "neovide"
            secondary = "reveal"
            max_results = 50
            priority = 60
            """,
            """
            # Neovide folder picker: the same provider as the bundled neo, but
            # restricted to directories. Edit this file to make it yours.
            id = "neof"
            name = "Neovide Folders"
            trigger = "neof"
            engine = "paths"
            kind = "directories"
            scope = "home"
            open_with = "neovide"
            secondary = "reveal"
            max_results = 2000
            freeform = true
            priority = 60
            """,
            """
            # Editor folder picker: the same provider as the bundled edit
            # provider, but restricted to directories. Edit this file to make it
            # yours.
            id = "neof"
            name = "Editor Folders"
            trigger = "editf"
            engine = "paths"
            kind = "directories"
            scope = "home"
            open_with = "editor"
            secondary = "reveal"
            max_results = 2000
            freeform = true
            priority = 60
            """,
        ]
        guard let existing = try? String(contentsOf: manifest, encoding: .utf8),
              seeded.contains(existing) else { return }
        let manager = FileManager.default
        try? manager.removeItem(at: manifest)
        if let leftovers = try? manager.contentsOfDirectory(atPath: neof.path), leftovers.isEmpty {
            try? manager.removeItem(at: neof)
        }
        Log.shared.info("Retired the seeded neof paths manifest; the bundled neof plugin replaces it.", source: "providers")
    }

    /// Native by necessity: the app menu bar (App/Edit/Window/Help) and the
    /// Services submenu are macOS-owned. The system draws and drives those, and
    /// they are not opened from Palette's own UI. Every menu Palette itself
    /// opens uses `PaletteMenuController`, because an `NSMenu` tracking loop
    /// would block Palette's global hotkeys.
    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        let about = NSMenuItem(title: "About Palette", action: #selector(showAboutWindowFromMenu), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        let version = "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))"
        let versionItem = NSMenuItem(title: "Version \(version)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        appMenu.addItem(versionItem)
        let update = NSMenuItem(title: "Copy Update Command", action: #selector(copyUpdateCommandFromMenu), keyEquivalent: "")
        update.target = self
        appMenu.addItem(update)
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let askItem = NSMenuItem(title: "Ask…", action: #selector(showAskWindowFromMenu), keyEquivalent: "a")
        askItem.keyEquivalentModifierMask = [.command, .option]
        askItem.target = self
        appMenu.addItem(askItem)
        appMenu.addItem(.separator())

        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu

        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Palette", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(
            withTitle: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Palette", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        let helpItem = NSMenuItem()
        mainMenu.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        helpItem.submenu = helpMenu
        let readme = NSMenuItem(title: "Palette Help", action: #selector(openReadmeFromMenu), keyEquivalent: "?")
        readme.target = self
        helpMenu.addItem(readme)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    /// A monochrome flower-shaped palette, matching the app icon silhouette.
    private static func statusBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let center = NSPoint(x: 9, y: 9)
            NSColor.black.setFill()
            for index in 0..<6 {
                let angle = Double(index) * Double.pi / 3
                let petal = NSRect(
                    x: center.x + CGFloat(cos(angle)) * 4.1 - 3.7,
                    y: center.y + CGFloat(sin(angle)) * 4.1 - 3.7,
                    width: 7.4, height: 7.4
                )
                NSBezierPath(ovalIn: petal).fill()
            }
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: 6.3, y: 6.3, width: 5.4, height: 5.4)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Small red dot shown in the status item while recording.
    private static func recordingStatusIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { _ in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 8, height: 8)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Self.statusBarIcon()
            button.image?.isTemplate = true
            button.toolTip = statusToolTip
            button.target = self
            button.action = #selector(toggleStatusPanelFromButton)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        applyStatusItemPresentation()
        statusPanel = StatusPanelController(
            themeManager: themeManager,
            snapshot: { [weak self] in self?.statusPanelSnapshot() ?? StatusPanelSnapshot() },
            perform: { [weak self] command in self?.performStatusPanel(command) },
            anchor: { [weak self] in
                guard let button = self?.statusItem.button,
                      let window = button.window else { return nil }
                return window.convertToScreen(button.convert(button.bounds, to: nil))
            },
            isAnchorEvent: { [weak self] event in
                guard let window = self?.statusItem.button?.window else { return false }
                return event.window === window
            }
        )
    }

    @objc private func toggleStatusPanelFromButton() {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || event?.type == .rightMouseDown
            || event?.modifierFlags.contains(.control) == true
        switch StatusItemDisplay.click(
            isRecording: captureService.isRecording,
            isRightClick: isRightClick
        ) {
        case .stopRecording:
            statusPanel?.hide()
            stopRecording()
            return
        case .togglePanel:
            break
        }
        statusPanel?.toggle()
        if statusPanel?.isOpen == true {
            Task { @MainActor [weak self] in
                await self?.refreshKeepAwakeState()
            }
        }
    }

    /// The live facts the panel renders. Built here so the panel itself holds no
    /// capture, config or sleep logic.
    private func statusPanelSnapshot() -> StatusPanelSnapshot {
        StatusPanelSnapshot(
            isRecording: captureService.isRecording,
            recordingElapsed: captureService.recordingElapsed,
            lastCapturePath: lastCaptureURL?.path,
            lastRecordingPath: lastRecordingURL?.path,
            lastScreenshotPath: lastScreenshotURL?.path,
            launcherPosition: configuration.searchPosition,
            keepAwakeActive: keepAwakeStatus.active,
            keepAwakeRemaining: keepAwakeStatus.endsAt == nil
                ? nil
                : keepAwakeStatus.remainingLabel,
            keepAwakeClamshell: keepAwakeStatus.clamshell,
            keepAwakeClamshellRequiresPower: keepAwakeStatus.clamshellRequiresPower,
            updateVersion: updates.available?.version,
            updateIsChannelSwitch: updates.available?.isChannelSwitch ?? false,
            updateTargetChannel: updates.available?.channel,
            updateDismissed: updates.isUpdateNoticeDismissed
        )
    }

    /// One switch for every panel row. Each case is the same method the old
    /// menu item called, so there is no second copy of the behaviour.
    private func performStatusPanel(_ command: StatusPanelCommand) {
        switch command {
        case .capture(let capture):
            performCapture(capture)
        case .openPalette:
            togglePalette()
        case .updatePalette:
            updatePalette()
        case .dismissUpdate:
            updates.dismissUpdateNotice()
        case .releaseNotes:
            openReleaseNotes()
        case .reloadConfig:
            reload(quiet: false)
        case .setPosition(let position):
            setLauncherPosition(position)
        case .toggleClamshell:
            toggleClamshell()
        case .stopKeepAwake:
            stopKeepAwake()
        case .startKeepAwake(let seconds):
            startKeepAwake(seconds)
        case .refreshBitwarden:
            refreshBitwarden()
        case .settings:
            showSettings()
        case .openConfig:
            openConfig()
        case .openLog:
            launcher.openPath(paths.logFile.path)
        case .openProviders:
            openProviders()
        case .openThemes:
            launcher.openPath(paths.themesDir.path)
        case .exportBackup:
            exportBackup()
        case .quit:
            NSApp.terminate(nil)
        }
    }

    private func installThemeObserver() {
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.themeManager.systemAppearanceChanged()
            }
        }
    }

    // MARK: - Housekeeping

    /// Every config write goes through here so the watcher can tell our save
    /// from an external edit and never reload in a loop.
    private func writeConfig(_ config: PaletteConfig) throws {
        do {
            try ConfigWriter.write(config, to: paths.configFile, parseError: configErrorMessage)
        } catch {
            // The broken file and its .bak are the user's only copy; say what
            // happened instead of letting a caller swallow a silent failure.
            if searchController != nil {
                searchController.setStatus(error.localizedDescription, duration: 8)
            }
            throw error
        }
        lastConfigModification = Self.modificationDate(paths.configFile)
    }

    private func scheduleDatabaseMaintenance() {
        // The store actor runs synchronous SQLite: launch sweep, VACUUM and
        // retention wait until the first search has its rows, then settle.
        launchMaintenanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.launchMaintenance.waitForLaunchWindow()
            guard !Task.isCancelled, !self.maintenanceRunning else { return }
            self.maintenanceRunning = true
            await self.performDatabaseMaintenance(includeClipboardFiles: true)
        }
        maintenanceTimer?.invalidate()
        let timer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.runDatabaseMaintenance()
                // The 12-hour window and failure backoff live in UpdateService, so
                // a long-running app still checks without a relaunch.
                self?.updates.checkAutomatically()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        maintenanceTimer = timer
    }

    /// Explicit/timer maintenance runs immediately; only launch work is deferred.
    private func runDatabaseMaintenance() {
        guard !maintenanceRunning else { return }
        maintenanceRunning = true
        Task { [weak self] in
            guard let self else { return }
            await self.performDatabaseMaintenance(includeClipboardFiles: false)
        }
    }

    private func performDatabaseMaintenance(includeClipboardFiles: Bool) async {
        defer { maintenanceRunning = false }
        if includeClipboardFiles {
            do {
                _ = try await store.sweepClipboardImages()
                try await store.vacuumAfterClipboardMigration()
            } catch {
                Log.shared.warn("Clipboard image maintenance failed: \(error.localizedDescription)", source: "storage")
            }
        }
        do {
            let report = try await store.maintain(
                clipboardRetentionDays: configuration.clipboard.retentionDays,
                maxImageBytes: configuration.clipboard.maxImageBytes,
                askRetentionDays: configuration.ask.retentionDays
            )
            guard report.clipboardRemoved > 0 || report.chatsRemoved > 0 else { return }
            Log.shared.info(
                "Retention removed \(report.clipboardRemoved) clip(s) and \(report.chatsRemoved) chat(s); \(report.bytesBefore) → \(report.bytesAfter) bytes\(report.vacuumed ? " (vacuumed)" : "")",
                source: "storage"
            )
            searchController?.clipboardDidChange()
        } catch {
            Log.shared.warn("Database maintenance failed: \(error.localizedDescription)", source: "storage")
        }
    }

    /// `/theme` is a real choice: store it in `[theme]` so a relaunch keeps it,
    /// instead of the old meta key that was written and deleted every launch.
    /// While wallpaper colours own the palette the pick is refused and nothing
    /// is written; the source only changes from the deck or Settings control.
    private func pickTheme(_ name: String) {
        if let refusal = ThemingSourceGuard.refusal(source: configuration.theming.source) {
            searchController?.setStatus(refusal, duration: 8)
            return
        }
        // The load is off-main now, so the slot to write comes from the
        // resolved theme rather than the previous one.
        themeManager.select(name) { [weak self] theme in
            guard let self else { return }
            self.configuration.theme = self.configuration.theme.applying(
                themeID: name,
                appearance: theme.appearance
            )
            self.themeManager.updateSelection(self.configuration.theme)
            do {
                try self.writeConfig(self.configuration)
            } catch {
                Log.shared.warn("Could not save the theme choice: \(error.localizedDescription)", source: "theme")
                self.searchController?.setStatus(
                    "Could not save the theme: \(error.localizedDescription)",
                    duration: 6
                )
            }
        }
    }

    /// An engine apply also moves Palette's own surfaces, so the launcher and
    /// the embedded terminal never keep yesterday's palette while other apps
    /// get the new one. Nothing here calls the engine, so a theme apply cannot
    /// loop back into a second apply.
    private func paletteAppliedToOwnTheme(_ palette: PalettePalette, metadata: PaletteMetadata) {
        if metadata.source == "wallpaper" {
            // A wallpaper palette has no theme file; its colours become the
            // launcher theme directly (and survive until the next theme pick).
            themeManager.applyPalette(palette)
            return
        }
        // A "Theme override" for other apps is deliberate divergence; only a
        // stale wallpaper look is cleared when Palette's own theme is applied.
        guard themeManager.hasDerivedPalette,
              !metadata.themeID.isEmpty,
              metadata.themeID == themeManager.currentThemeID else { return }
        themeManager.select(metadata.themeID)
    }

    /// A wallpaper-sourced palette has no theme file of its own, so a relaunch
    /// would otherwise show Palette in the config theme while every other app
    /// keeps the wallpaper colours. Re-extract without touching the files.
    private func restoreWallpaperOwnTheme() {
        let config = configuration.theming
        guard !isScriptMode, config.enabled, config.source == .wallpaper else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let palette = await self.themingEngine.previewWallpaper(config: config) else {
                return
            }
            self.themeManager.applyPalette(palette)
        }
    }

    /// One stored id for every reader: a display name from `/theme`, Settings or
    /// an old config is rewritten to the catalogue id before it is saved.
    private func migrateThemingThemeID() {
        let resolved = configuration.theming.resolvingThemeID(
            fallback: themeManager.currentThemeID,
            themesDirectory: paths.themesDir
        )
        guard resolved.theme != configuration.theming.theme else { return }
        configuration.theming = resolved
        do {
            try writeConfig(configuration)
            Log.shared.info("Theming theme id migrated to '\(resolved.theme)'.", source: "theming")
        } catch {
            Log.shared.warn("Could not save the theming theme id: \(error.localizedDescription)", source: "theming")
        }
    }

    /// An upgrading user can have generated files from a build that wrote `#`
    /// into Lua/KDL. Neovim fails with E5113 on that file, so the launch path
    /// rebuilds the set once, silently, logs what it repaired, and then paints
    /// a running kitty from the file that is now on disk.
    private var didRepairStaleTheming = false

    private func repairStaleThemingOnLaunch() {
        guard !isScriptMode, !didRepairStaleTheming else { return }
        didRepairStaleTheming = true
        let config = configuration.theming
        guard config.enabled else { return }
        let reasons = ThemingStaleness.reasons(
            themeID: config.theme,
            themeDir: paths.themeDir,
            home: paths.home
        )
        let name = config.theme.isEmpty ? themeManager.currentThemeID : config.theme
        if !reasons.isEmpty {
            Log.shared.info(
                "Re-applying theming on launch: \(reasons.joined(separator: "; "))",
                source: "theming"
            )
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !reasons.isEmpty {
                let result = config.source == .wallpaper
                    ? await self.themingEngine.applyWallpaper(config)
                    : await self.themingEngine.applyTheme(named: name, config: config)
                if let error = result.error {
                    Log.shared.warn("Could not repair the generated palette: \(error)", source: "theming")
                    self.searchController?.setStatus(error, duration: 8)
                }
            }
            await self.themingEngine.pushKittyPaletteOnLaunch(config: config)
        }
    }

    @discardableResult
    private func applyPaletteToAppsNow(_ name: String) async -> ThemingEngine.ApplyResult {
        if let refusal = ThemingSourceGuard.refusal(source: configuration.theming.source) {
            return ThemingEngine.ApplyResult(
                status: refusal,
                source: configuration.theming.source.rawValue,
                appearance: "",
                written: [],
                skipped: [],
                includeLines: [],
                notices: [],
                changes: [],
                targets: [],
                error: refusal
            )
        }
        let wasThemingEnabled = configuration.theming.enabled
        configuration.theming.enabled = true
        configuration.theming.theme = name
        configuration.theming = configuration.theming.resolvingThemeID(
            fallback: themeManager.currentThemeID,
            themesDirectory: paths.themesDir
        )
        // An explicit cross-app apply is also Palette's own choice: record the
        // resolved id in `[theme]` and show it here, not only in other apps.
        if themeManager.currentThemeID != configuration.theming.theme {
            pickTheme(configuration.theming.theme)
        }
        do {
            try writeConfig(configuration)
        } catch {
            Log.shared.warn("Could not save the palette source: \(error.localizedDescription)", source: "theming")
        }
        if !wasThemingEnabled {
            // The bundled theme plugin reads `theming_enabled` from settings.
            pluginHost?.updateConfiguration(configuration.plugins, settings: pluginSettings())
        }
        return await themingEngine.applyTheme(named: configuration.theming.theme, config: configuration.theming)
    }

    // MARK: - Theme cards

    private func buildThemeGallery() {
        themeGallery = ThemeGalleryWindowController(
            themeManager: themeManager,
            themesDirectory: paths.themesDir,
            wallpaperDirectory: WallpaperLibrary.directory(
                path: configuration.theming.wallpaperDirectory
            ),
            apply: { [weak self] target, variant in
                guard let self else { return ThemeGalleryApplyOutcome(message: "", failed: true) }
                return await self.applyGalleryTarget(target, variant: variant)
            },
            wallpaper: { [weak self] in
                guard let self else { return (nil, [:]) }
                let urls = self.themingEngine.wallpaperURLs
                let image = await Task.detached(priority: .userInitiated) {
                    urls.first.flatMap { NSImage(contentsOf: $0) }
                }.value
                let palettes = await self.themingEngine.previewWallpaperVariants(
                    config: self.configuration.theming
                )
                return (image, palettes.mapValues(ThemeCardPalette.init(palette:)))
            },
            paletteSource: { [weak self] in self?.configuration.theming.source ?? .theme },
            setSource: { [weak self] source in
                guard let self else {
                    return ThemeGalleryApplyOutcome(
                        message: "Palette is not ready to switch source.",
                        failed: true
                    )
                }
                return await self.applyPaletteSource(source)
            }
        )
        // The catalogue headers are read once now; a hotkey press only renders cards.
        themeGallery?.preload()
    }

    /// The Theming pane's "Open themed session" button. zellij has no runtime
    /// theme switch, so the only way to see the new palette now is a new
    /// session; it goes through the same kitty path as Palette's own terminal
    /// commands.
    private func openThemedZellijSession() {
        let zellij = ToolLocator.shared.path(for: "zellij") ?? "zellij"
        do {
            try launcher.openTerminal(
                command: ZellijLauncher.themedSessionScript(zellij: zellij),
                app: "kitty"
            )
        } catch {
            searchController?.setStatus(
                "Could not open the themed zellij session: \(error.localizedDescription)",
                duration: 8
            )
        }
    }

    private func showThemeGallery(mode: ThemeCardMode = .colors) {
        panel?.hide(activatePrevious: false)
        themeGallery?.show(mode: mode)
    }

    private func toggleThemeGallery(mode: ThemeCardMode = .colors) {
        if themeGallery?.isOpen == true {
            themeGallery?.hide()
        } else {
            showThemeGallery(mode: mode)
        }
    }

    /// The gallery's apply route. Theme cards take the same two paths as the
    /// theme browser: the Palette theme write plus the cross-app engine when
    /// that is enabled. Picking a wallpaper is picking its colours: the picture
    /// changes first, then the palette follows it — other apps only when the
    /// master switch is on. A wallpaper apply carries the variant the chooser
    /// offered; theme cards ignore it.
    private func applyGalleryTarget(
        _ target: ThemeCardTarget,
        variant: WallpaperVariant = .faithful
    ) async -> ThemeGalleryApplyOutcome {
        let message: String
        let failed: Bool
        switch target {
        case .theme(let name):
            pickTheme(name)
            if configuration.theming.enabled {
                let applied = await applyPaletteToAppsNow(name)
                message = applied.error ?? applied.status
                failed = applied.error != nil
            } else {
                message = "Theme applied: \(name)"
                failed = false
            }
        case .wallpaper:
            let applied = await applyWallpaperPaletteNow(variant: variant)
            message = applied.error ?? applied.status
            failed = applied.error != nil
        case .wallpaperFile(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            let flow = await ThemeCardApplyFlow.wallpaperFile(
                path: path,
                name: name,
                config: configuration,
                setDesktopPicture: { [weak self] in self?.setDesktopPicture($0) ?? false },
                saveConfig: { [weak self] updated in
                    guard let self else { return }
                    try self.writeConfig(updated)
                },
                applyPalette: { [weak self] config in
                    guard let self else { return .empty }
                    return await self.themingEngine.applyWallpaper(config, variant: variant)
                }
            )
            configuration = flow.config
            message = flow.outcome.message
            failed = flow.outcome.failed
        }
        searchController?.setStatus(message, duration: 6)
        return ThemeGalleryApplyOutcome(message: message, failed: failed)
    }

    /// Puts one file on every screen. Returns false when macOS rejects it,
    /// which it does for video files: those cards say so instead of claiming
    /// the desktop changed. Every manual apply is also a rotation reset; the
    /// auto-rotation timer calls this with `resettingRotation: false`.
    private func setDesktopPicture(_ path: String, resettingRotation: Bool = true) -> Bool {
        let url = URL(fileURLWithPath: path)
        var applied = false
        for screen in NSScreen.screens {
            do {
                try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
                applied = true
            } catch {
                Log.shared.warn(
                    "Could not set desktop picture \(url.lastPathComponent) on \(screen.localizedName): "
                        + error.localizedDescription,
                    source: "theming"
                )
            }
        }
        if applied {
            intendedWallpaper = url
            spreadWallpaperToAllSpaces(url)
            if resettingRotation {
                resetAutoWallpaperRotation(manualFile: url.lastPathComponent)
            }
        }
        return applied
    }

    /// Copies the picture to every Space after NSWorkspace wrote the active
    /// one. The store can lag a moment behind the API call, so a missing or
    /// unretargetable entry is retried briefly before surfacing the failure.
    private func spreadWallpaperToAllSpaces(_ url: URL, attempt: Int = 0) {
        let spaces: Int?
        let failure: String?
        do {
            spaces = try AllSpacesWallpaper.spread(picture: url)
            failure = spaces == nil
                ? "macOS's wallpaper store has no file-backed Desktop entry to copy yet."
                : nil
        } catch {
            spaces = nil
            failure = error.localizedDescription
        }
        if let spaces {
            Log.shared.info("Wallpaper applied to \(spaces) spaces", source: "theming")
            return
        }
        if attempt < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.intendedWallpaper?.path == url.path else { return }
                self.spreadWallpaperToAllSpaces(url, attempt: attempt + 1)
            }
            return
        }
        let message = "Could not apply the wallpaper to every Space: \(failure ?? "unknown error")"
        Log.shared.warn(message, source: "theming")
        searchController?.setStatus(message, duration: 6)
    }

    /// A manual wallpaper pick becomes the new starting point: new seed and
    /// order, position at the picked file, and a fresh interval before the
    /// timer may rotate again.
    private func resetAutoWallpaperRotation(manualFile: String) {
        let config = configuration.theming
        guard let directoryURL = WallpaperLibrary.directory(path: config.wallpaperDirectory)?
            .standardizedFileURL else { return }
        let directory = directoryURL.path
        let folder = WallpaperLibrary.files(in: directoryURL)
            .filter { !$0.isVideo }
            .map(\.name)
        let state = AutoWallpaperPlanner.manualState(
            directory: directory,
            folder: folder,
            mode: config.autoWallpaperOrder,
            seed: AutoWallpaperPlanner.randomSeed(),
            manualFile: manualFile,
            now: Date(),
            intervalMinutes: config.autoWallpaperInterval
        )
        pendingManualResets += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let store = self.store else {
                self.pendingManualResets -= 1
                return
            }
            do {
                try await store.saveWallpaperRotation(state)
            } catch {
                let message = "Could not save the auto wallpaper rotation: \(error.localizedDescription)"
                Log.shared.warn(message, source: "theming")
                self.searchController?.setStatus(message, duration: 6)
            }
            self.pendingManualResets -= 1
            if self.pendingManualResets == 0 {
                self.configureAutoWallpaper()
            }
        }
    }

    /// The "From wallpaper" card and the wallpaper-follow timer: the same
    /// engine and config write, just triggered by a key instead. The picture
    /// owns the palette, so the source is recorded as wallpaper first even when
    /// no files are written.
    @discardableResult
    private func applyWallpaperPaletteNow(
        variant: WallpaperVariant = .faithful
    ) async -> ThemingEngine.ApplyResult {
        configuration.theming = WallpaperCardPolicy.wallpaperConfig(from: configuration.theming)
        do {
            try writeConfig(configuration)
        } catch {
            Log.shared.warn("Could not save the palette source: \(error.localizedDescription)", source: "theming")
        }
        return await themingEngine.applyWallpaper(configuration.theming, variant: variant)
    }

    /// The deck's `Wallpaper colours | Theme colours` control. Unlike a theme
    /// pick, this is the user switching the source on purpose, so it applies the
    /// palette that matches instead of being refused.
    private func applyPaletteSource(_ source: ThemingSource) async -> ThemeGalleryApplyOutcome {
        guard let switched = await paletteSourceSwitcher.switchSource(
            to: source,
            themeName: themeManager.currentThemeID,
            config: configuration,
            saveConfig: { [weak self] updated in
                guard let self else { return }
                try self.writeConfig(updated)
                self.configuration.theming.source = updated.theming.source
            },
            applyOwnTheme: { [weak self] name in self?.pickTheme(name) },
            applyTheme: { [weak self] name in
                guard let self, self.configuration.theming.enabled else { return .empty }
                return await self.applyPaletteToAppsNow(name)
            },
            applyWallpaper: { [weak self] in
                guard let self else { return .empty }
                return await self.applyWallpaperPaletteNow()
            }
        ) else {
            // A second press while the first is running is not an error.
            return ThemeGalleryApplyOutcome(message: "", failed: false)
        }
        return switched.outcome
    }

    // MARK: - Wallpaper follow

    /// Five seconds only for wallpaper-follow mode, exposed so the launch
    /// path is testable without an AppKit app.
    static func themingPollInterval(_ config: ThemingConfig) -> TimeInterval? {
        ThemingEngine.shouldAutoApply(config) ? 5 : nil
    }

    /// A five-second URL check, and only while the engine is in wallpaper-follow
    /// mode. No daemon, no filesystem watcher, no wake-ups otherwise.
    private func configureThemingPolling() {
        themingTimer?.invalidate()
        themingTimer = nil
        guard let interval = Self.themingPollInterval(configuration.theming) else { return }
        wallpaperFollow.reseed(wallpaperSignature())
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.themingWallpaperTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        themingTimer = timer
    }

    private func wallpaperSignature() -> String {
        themingEngine.wallpaperURLs.map(\.path).joined(separator: "|")
    }

    private func themingWallpaperTick() {
        guard ThemingEngine.shouldAutoApply(configuration.theming) else {
            configureThemingPolling()
            return
        }
        let signature = wallpaperSignature()
        guard wallpaperFollow.begin(signature) else { return }
        let config = configuration.theming
        Task { @MainActor in
            let result = await themingEngine.applyWallpaper(config)
            // A failed read must be retried, so the signature only advances
            // once the palette was actually written.
            wallpaperFollow.finish(signature: signature, succeeded: result.error == nil)
            searchController?.setStatus(result.status, duration: 5)
        }
    }

    // MARK: - Auto wallpaper

    /// Schedules one timer for the persisted `next_due` instead of waking every
    /// second. A config change or a manual pick restarts this schedule.
    private func configureAutoWallpaper() {
        autoWallpaperTimer?.invalidate()
        autoWallpaperTimer = nil
        autoWallpaperGeneration += 1
        let generation = autoWallpaperGeneration
        guard configuration.theming.autoWallpaper else { return }
        Task { @MainActor [weak self] in
            await self?.scheduleNextAutoWallpaper(generation: generation)
        }
    }

    private func scheduleNextAutoWallpaper(generation: Int, now: Date = Date()) async {
        guard generation == autoWallpaperGeneration,
              configuration.theming.autoWallpaper else { return }
        autoWallpaperTimer?.invalidate()
        autoWallpaperTimer = nil
        let config = configuration.theming
        var delay: TimeInterval = 0
        if pendingManualResets > 0 {
            delay = 0.5
        } else if let store = self.store,
                  let directoryURL = WallpaperLibrary.directory(path: config.wallpaperDirectory)?
                      .standardizedFileURL {
            do {
                if let stored = try await store.wallpaperRotation(directory: directoryURL.path),
                   stored.mode == config.autoWallpaperOrder {
                    delay = max(0, stored.nextDue.timeIntervalSince(now))
                }
            } catch {
                // Retry soon rather than waiting a whole interval on a failed read.
                delay = 30
            }
        }
        guard generation == autoWallpaperGeneration,
              configuration.theming.autoWallpaper else { return }
        let timer = Timer(timeInterval: max(0.05, delay), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.autoWallpaperTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoWallpaperTimer = timer
    }

    private func autoWallpaperTick() {
        guard configuration.theming.autoWallpaper else { return }
        if autoWallpaperTickInFlight {
            // A config reload may schedule a fresh one-shot timer while the
            // previous run is still finishing; check again shortly.
            let generation = autoWallpaperGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, generation == self.autoWallpaperGeneration else { return }
                self.autoWallpaperTick()
            }
            return
        }
        autoWallpaperTickInFlight = true
        let generation = autoWallpaperGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.autoWallpaperTickInFlight = false }
            await self.runAutoWallpaperTick(now: Date())
            if generation == self.autoWallpaperGeneration {
                await self.scheduleNextAutoWallpaper(generation: generation)
            }
        }
    }

    private func wallpaperFileNames(in directoryURL: URL) async -> [String] {
        await Task.detached(priority: .utility) {
            WallpaperLibrary.files(in: directoryURL)
                .filter { !$0.isVideo }
                .map(\.name)
        }.value
    }

    private func runAutoWallpaperTick(now: Date) async {
        guard pendingManualResets == 0 else { return }
        let config = configuration.theming
        guard config.autoWallpaper,
              let directoryURL = WallpaperLibrary.directory(path: config.wallpaperDirectory)?
                  .standardizedFileURL,
              let store = self.store else { return }
        let directory = directoryURL.path
        let mode = config.autoWallpaperOrder
        let interval = config.autoWallpaperInterval
        do {
            let stored = try await store.wallpaperRotation(directory: directory)
            guard pendingManualResets == 0 else { return }
            let state: AutoWallpaperState
            var folder: [String] = []
            if let stored {
                if stored.mode != mode {
                    // Changing the order resets the cycle rather than applying
                    // a new order to a half-finished one.
                    folder = await wallpaperFileNames(in: directoryURL)
                    let fresh = AutoWallpaperPlanner.freshState(
                        directory: directory,
                        folder: folder,
                        mode: mode,
                        seed: AutoWallpaperPlanner.randomSeed(),
                        currentFile: stored.currentFile ?? intendedWallpaper?.lastPathComponent,
                        now: now,
                        intervalMinutes: interval
                    )
                    try await store.saveWallpaperRotation(fresh)
                    return
                }
                let desktopURL = themingEngine.wallpaperURLs.first
                let desktopPath = desktopURL?.standardizedFileURL.path
                let directoryPath = directoryURL.standardizedFileURL.path
                let externalLikely: Bool = {
                    guard let desktop = desktopURL?.standardizedFileURL else { return false }
                    if desktop.deletingLastPathComponent().standardizedFileURL.path == directoryPath {
                        return desktop.lastPathComponent != stored.currentFile
                    }
                    let intendedPath = intendedWallpaper?.standardizedFileURL.path
                    return stored.currentFile != nil || intendedPath != desktopPath
                }()
                let due = AutoWallpaperPlanner.isDue(stored, now: now)
                // The folder is not listed on the common not-due tick.
                guard due || externalLikely else { return }
                folder = await wallpaperFileNames(in: directoryURL)
                let reconciled = AutoWallpaperPlanner.reconciled(state: stored, folder: folder)
                if reconciled != stored {
                    try await store.saveWallpaperRotation(reconciled)
                }
                state = reconciled
            } else {
                folder = await wallpaperFileNames(in: directoryURL)
                let fresh = AutoWallpaperPlanner.freshState(
                    directory: directory,
                    folder: folder,
                    mode: mode,
                    seed: AutoWallpaperPlanner.randomSeed(),
                    currentFile: intendedWallpaper?.lastPathComponent
                        ?? themingEngine.wallpaperURLs.first?.lastPathComponent,
                    now: now,
                    intervalMinutes: interval
                )
                try await store.saveWallpaperRotation(fresh)
                return
            }
            let desktopURL = themingEngine.wallpaperURLs.first
            if let external = AutoWallpaperPlanner.externalDesktopState(
                desktopURL: desktopURL,
                directory: directory,
                folder: folder,
                mode: mode,
                state: state,
                lastIntendedPath: intendedWallpaper?.path,
                newSeed: AutoWallpaperPlanner.randomSeed(),
                now: now,
                intervalMinutes: interval
            ), let actualURL = desktopURL?.standardizedFileURL {
                try await store.saveWallpaperRotation(external)
                intendedWallpaper = actualURL
                let name = actualURL.lastPathComponent
                Log.shared.info("Auto wallpaper reset after external desktop change to \(name)", source: "theming")
                searchController?.setStatus(
                    "Desktop changed outside Palette; rotation restarted at \(name)",
                    duration: 5
                )
                spreadWallpaperToAllSpaces(actualURL)
                let result = await applyWallpaperPaletteNow()
                if let error = result.error {
                    let message = "External wallpaper detected, but the palette failed: \(error)"
                    Log.shared.warn(message, source: "theming")
                    searchController?.setStatus(message, duration: 6)
                } else {
                    searchController?.setStatus(result.status, duration: 5)
                }
                return
            }
            guard AutoWallpaperPlanner.isDue(state, now: now) else { return }
            let advanced = AutoWallpaperPlanner.advanced(
                state: state,
                newSeed: AutoWallpaperPlanner.randomSeed(),
                now: now,
                intervalMinutes: interval
            )
            var retry = state
            retry.nextDue = advanced.nextDue
            guard let file = advanced.currentFile else {
                try await store.saveWallpaperRotation(retry)
                return
            }
            let url = directoryURL.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else {
                try await store.saveWallpaperRotation(retry)
                let message = "Auto wallpaper: \(file) is missing; will retry next interval."
                Log.shared.warn(message, source: "theming")
                searchController?.setStatus(message, duration: 6)
                return
            }
            guard setDesktopPicture(url.path, resettingRotation: false) else {
                try await store.saveWallpaperRotation(retry)
                let message = "Auto wallpaper could not set \(file) as the desktop picture."
                Log.shared.warn(message, source: "theming")
                searchController?.setStatus(message, duration: 6)
                return
            }
            try await store.saveWallpaperRotation(advanced)
            let result = await applyWallpaperPaletteNow()
            if let error = result.error {
                let message = "Auto wallpaper set \(file), but the palette failed: \(error)"
                Log.shared.warn(message, source: "theming")
                searchController?.setStatus(message, duration: 6)
            } else {
                Log.shared.info("Auto wallpaper rotated to \(file)", source: "theming")
                searchController?.setStatus(result.status, duration: 5)
            }
        } catch {
            let message = "Auto wallpaper rotation failed: \(error.localizedDescription)"
            Log.shared.warn(message, source: "theming")
            searchController?.setStatus(message, duration: 6)
        }
    }

    // MARK: - Wallpaper across Spaces

    private func installWallpaperObservers() {
        let activeSpace = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleWallpaperRespread() }
        }
        // Display changes are posted on the default center (NSApplication's
        // notification), not NSWorkspace's.
        let displays = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleWallpaperRespread() }
        }
        wallpaperObservers = [activeSpace, displays]
    }

    /// Space switches and display changes arrive in bursts; one debounced
    /// check after they settle keeps them from starting a write per event.
    private func scheduleWallpaperRespread() {
        respreadWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.respreadIntendedWallpaperIfNeeded() }
        }
        respreadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func respreadIntendedWallpaperIfNeeded() {
        guard let intended = intendedWallpaper else { return }
        let storeURL = AllSpacesWallpaper.storeURL
        guard let data = try? Data(contentsOf: storeURL) else { return }
        guard AllSpacesWallpaper.needsSpread(data, picturePath: intended.path) else { return }
        spreadWallpaperToAllSpaces(intended)
    }

    private func configureWatchers() {
        stopWatchers()
        watcherSetupTask?.cancel()
        let configURL = paths.configFile
        let cronURL = paths.cronFile
        let snippetsURL = paths.configDir.appendingPathComponent("snippets.toml")
        let themesURL = paths.themesDir
        let providersURL = paths.providersDir
        let pluginsURL = paths.pluginsDir
        watcherSetupTask = Task { @MainActor [weak self] in
            let baseline = await Task.detached(priority: .utility) {
                (
                    Self.modificationDate(configURL),
                    Self.modificationDate(cronURL),
                    Self.modificationDate(snippetsURL),
                    Self.themesSignature(at: themesURL),
                    Self.providersSignature(at: providersURL),
                    Self.pluginsSignature(at: pluginsURL)
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.lastConfigModification = baseline.0
            self.lastCronModification = baseline.1
            self.lastSnippetsModification = baseline.2
            self.lastThemesSignature = baseline.3
            self.lastProvidersSignature = baseline.4
            self.lastPluginsSignature = baseline.5
            self.startWatchers()
        }
    }

    private func startWatchers() {
        stopWatchers()
        fileWatchers = [
            FSEventsWatcher(paths: [paths.configDir.path], latency: 0.3) { [weak self] in
                Task { @MainActor [weak self] in self?.handleConfigWatch() }
            },
            FSEventsWatcher(paths: [paths.themesDir.path], latency: 0.3) { [weak self] in
                Task { @MainActor [weak self] in self?.handleThemesWatch() }
            },
            FSEventsWatcher(paths: [paths.providersDir.path], latency: 0.3) { [weak self] in
                Task { @MainActor [weak self] in self?.handleProvidersWatch() }
            },
            FSEventsWatcher(paths: [paths.pluginsDir.path], latency: 0.3) { [weak self] in
                Task { @MainActor [weak self] in self?.handlePluginsWatch() }
            },
        ]
    }

    private func stopWatchers() {
        for watcher in fileWatchers {
            watcher.stop()
        }
        fileWatchers.removeAll()
    }

    private func handleConfigWatch() {
        let configURL = paths.configFile
        let cronURL = paths.cronFile
        let snippetsURL = paths.configDir.appendingPathComponent("snippets.toml")
        Task { @MainActor [weak self] in
            let stamps = await Task.detached(priority: .utility) {
                (
                    Self.modificationDate(configURL),
                    Self.modificationDate(cronURL),
                    Self.modificationDate(snippetsURL)
                )
            }.value
            guard let self else { return }
            if stamps.0 != self.lastConfigModification {
                self.lastConfigModification = stamps.0
                self.scheduleConfigReload()
                return
            }
            if stamps.1 != self.lastCronModification {
                self.lastCronModification = stamps.1
                Task { @MainActor [weak self] in await self?.cronScheduler?.reload() }
            }
            if stamps.2 != self.lastSnippetsModification {
                self.lastSnippetsModification = stamps.2
                self.reloadSnippetsForExpansion()
            }
        }
    }

    private func handleThemesWatch() {
        let directory = paths.themesDir
        Task { @MainActor [weak self] in
            let signature = await Task.detached(priority: .utility) {
                Self.themesSignature(at: directory)
            }.value
            guard let self, signature != self.lastThemesSignature else { return }
            self.lastThemesSignature = signature
            self.scheduleConfigReload()
        }
    }

    private func handleProvidersWatch() {
        let directory = paths.providersDir
        Task { @MainActor [weak self] in
            let signature = await Task.detached(priority: .utility) {
                Self.providersSignature(at: directory)
            }.value
            guard let self, signature != self.lastProvidersSignature else { return }
            self.lastProvidersSignature = signature
            self.scheduleConfigReload()
        }
    }

    private func handlePluginsWatch() {
        let directory = paths.pluginsDir
        Task { @MainActor [weak self] in
            let signature = await Task.detached(priority: .utility) {
                Self.pluginsSignature(at: directory)
            }.value
            guard let self, signature != self.lastPluginsSignature else { return }
            self.lastPluginsSignature = signature
            self.schedulePluginRefresh()
        }
    }

    /// Manifest and entry edits debounce like config edits, then rescan the
    /// plugin directories. Unchanged plugins keep their running process.
    private func schedulePluginRefresh() {
        pluginChangeTask?.cancel()
        let directory = paths.pluginsDir
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                guard let pluginHost = self.pluginHost else { return }
                let result = await pluginHost.refreshManifests()
                self.pluginDiagnostics = pluginHost.diagnostics
                self.allPluginInfos = pluginHost.pluginInfos()
                self.lastPluginsSignature = await Task.detached(priority: .utility) {
                    Self.pluginsSignature(at: directory)
                }.value
                if result.providersChanged {
                    self.reload(quiet: true)
                }
            }
        }
        pluginChangeTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private nonisolated static func pluginsSignature(at directory: URL) -> Date? {
        var dates: [Date] = []
        if let date = modificationDate(directory) { dates.append(date) }
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return dates.max() }
        for case let file as URL in enumerator {
            if let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                dates.append(date)
            }
        }
        return dates.max()
    }

    /// Editors touch a file several times per save; wait for the burst to end.
    private func scheduleConfigReload() {
        configChangeTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.reload(quiet: true) }
        }
        configChangeTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private nonisolated static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private nonisolated static func themesSignature(at directory: URL) -> Date? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return nil }
        return files.compactMap { file in
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }.max()
    }

    private nonisolated static func providersSignature(at directory: URL) -> Date? {
        var dates: [Date] = []
        if let date = modificationDate(directory) { dates.append(date) }
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return dates.max() }
        for case let file as URL in enumerator {
            if let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                dates.append(date)
            }
        }
        return dates.max()
    }

    // MARK: - Reload

    /// Dock/undock or a resolution change: the fixed frame follows the screen
    /// under the pointer, so reposition even if the panel is already open.
    @objc private func screenParametersChanged() {
        guard let panel else { return }
        panel.windowConfig = configuration.window
    }

    func reload(quiet: Bool, refreshSettings: Bool = true) {
        guard !reloadInFlight else { return }
        reloadInFlight = true
        defer { reloadInFlight = false }

        let result = ConfigLoader.load(paths: paths)
        configuration = result.config
        updates.setAutomatic(isScriptMode ? false : configuration.updates.automatic)
        updates.setChannel(configuration.updates.channel)
        startupDiagnostics = result.diagnostics
        startupDiagnostics.append(contentsOf: CronConfigLoader.load(from: paths.cronFile).diagnostics)
        configErrorMessage = result.parseError
        ToolLocator.shared.configure(extraPaths: configuration.toolsPath)
        themeManager.typography = configuration.typography
        themeManager.searchPlaceholder = configuration.searchPlaceholder
        timerService.configure(sound: configuration.timer.sound, notifications: configuration.timer.notify)
        captureService.config = configuration.capture
        themeManager.updateSelection(configuration.theme)
        migrateThemingThemeID()
        panel?.anchorOverride = configuration.searchPosition.rawValue
        panel?.windowConfig = configuration.window
        statusPanel?.refreshSoon()
        configureThemingPolling()
        configureAutoWallpaper()
        themeGallery?.updateWallpaperDirectory(
            WallpaperLibrary.directory(path: configuration.theming.wallpaperDirectory)
        )
        Task { [weak self] in await self?.cronScheduler?.reload() }
        pluginHost?.updateConfiguration(configuration.plugins, settings: pluginSettings())

        let oldRegistry = registry
        let newRegistry = buildRegistry()
        registry = newRegistry
        searchController.replace(registry: newRegistry, configuration: configuration)
        // An open chat must follow the new config, not keep the old service.
        if let askService, let askWindow {
            askWindow.reconfigure(
                service: askService,
                notify: configuration.ask.notify,
                webSearch: configuration.ask.webSearch
            )
            Log.shared.info("Ask window reconfigured after reload", source: "ask")
        }

        // Rebuild every global key in one pass: built-ins, web apps (which also
        // picks up a changed `web_app_browser`), bindings and the catalogue.
        // Scripted runs leave Carbon alone.
        installHotKey()
        configureClipboard()
        configureSnippetExpansion()
        if refreshSettings { refreshSettingsWindow() }
        if let parseError = configErrorMessage {
            // Never say "reloaded" when defaults were substituted for a file
            // that did not parse. The watcher reports each new error once.
            if parseError != lastReportedConfigError {
                lastReportedConfigError = parseError
                searchController.setStatus(parseError, duration: 8)
            }
        } else {
            lastReportedConfigError = nil
            if !quiet {
                searchController.setStatus("Configuration reloaded", duration: 2)
            }
        }
        if let oldRegistry {
            Task { await oldRegistry.shutdown() }
        }
    }

    // MARK: - Actions

    @objc private func togglePalette() {
        panel.toggle()
    }

    private func showClipboard() {
        if panel.isVisible, searchController.previewEnabled {
            panel.hide()
            return
        }
        if !panel.isVisible {
            panel.show()
        }
        searchController.openClipboard()
    }

    private func setLauncherPosition(_ position: SearchPosition) {
        configuration.searchPosition = position
        panel?.anchorOverride = position.rawValue
        do {
            try writeConfig(configuration)
        } catch {
            Log.shared.warn("Could not save launcher position: \(error.localizedDescription)", source: "app")
        }
        statusPanel?.refreshSoon()
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    @objc private func openReadmeFromMenu() {
        guard let url = URL(string: "https://github.com/Myleshen/palette/blob/main/README.md") else { return }
        if !launcher.openURL(url.absoluteString) {
            searchController.setStatus("Could not open the README.", duration: 5)
        }
    }

    @objc private func copyUpdateCommandFromMenu() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(updates.copyUpdateCommand, forType: .string) else {
            searchController.setStatus("Could not copy the update command.", duration: 4)
            return
        }
        ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
        searchController.setStatus("Update command copied", duration: 2)
    }

    /// Homebrew does the install in a detached background script, outside the
    /// app and its embedded terminal: the cask removes Palette (and would kill
    /// any PTY child) before the replacement install finishes.
    private func updatePalette() {
        guard let release = updates.available else { return }
        guard !updateInFlight else {
            searchController.setStatus("An update is already running in the background…", duration: 5)
            return
        }
        let previousPin = configuration.updates.channel
        if UpdateChannelPin.apply(
            configured: &configuration.updates.channel,
            isChannelSwitch: release.isChannelSwitch,
            target: release.channel
        ) {
            do {
                try writeConfig(configuration)
            } catch {
                configuration.updates.channel = previousPin
                let message = "Could not save the release channel: \(error.localizedDescription)"
                Log.shared.warn(message, source: "updates")
                searchController.setStatus(message, duration: 8)
                return
            }
        }
        do {
            let log = try UpdateRunner.launch(
                command: updates.updateCommand,
                stateDir: paths.stateDir
            )
            updateInFlight = true
            let action = release.isChannelSwitch
                ? "Switching to \(release.channel.title) \(release.version)"
                : "Updating Palette to \(release.version)"
            searchController.setStatus(
                "\(action) in the background… Log: \(UpdateRunner.displayPath(log))",
                duration: 10
            )
        } catch {
            let message = "Could not start the update: \(error.localizedDescription)"
            Log.shared.error(message, source: "updates")
            searchController.setStatus(message, duration: 8)
        }
    }

    private func openReleaseNotes() {
        guard let release = updates.available else { return }
        if !launcher.openURL(release.url.absoluteString) {
            searchController.setStatus(
                "Could not open the release notes for \(release.version).",
                duration: 5
            )
        }
    }

    @objc private func openAskSettingsFromWindow() {
        showSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotificationCenter.default.post(name: .paletteSettingsTab, object: SettingsTab.ask.rawValue)
        }
    }

    /// Same space behaviour as the launcher and other Palette panels so Settings
    /// follows the user across Spaces and full-screen apps.
    static let settingsWindowCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary,
    ]

    private func showSettings() {
        panel?.hide(activatePrevious: false)
        if let settingsWindow {
            // A closed window keeps its old SwiftUI state; rebuild it so the
            // values reflect config.toml after a reload or manual edit.
            if !settingsWindow.isVisible {
                settingsWindow.contentView = makeSettingsHostingView()
            }
            WindowPresentation.present(settingsWindow)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Palette Settings"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.contentMinSize = NSSize(width: 820, height: 560)
        window.collectionBehavior = Self.settingsWindowCollectionBehavior
        // A scripted run must not persist a test frame into the user's prefs.
        if !isScriptMode { window.setFrameAutosaveName("PaletteSettings") }
        // A themed (not transparent) titlebar keeps AppKit's native window drag.
        window.backgroundColor = themeManager.theme.nsColor(themeManager.theme.palette.bg)
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: themeManager.theme.appearance == "light" ? .aqua : .darkAqua)
        window.contentView = makeSettingsHostingView()
        if !window.setFrameUsingName("PaletteSettings") {
            window.center()
        }
        settingsWindow = window
        WindowPresentation.present(window)
    }

    private func makeSettingsHostingView() -> NSView {
        let host = NSHostingView(rootView: makeSettingsView())
        // Keep the window at its own size instead of the SwiftUI content height.
        host.sizingOptions = []
        return host
    }

    private func exportBackup() {
        // Native by necessity: a system-modal confirmation before writing a zip.
        let confirm = NSAlert()
        confirm.messageText = "Export a backup without clipboard text?"
        confirm.informativeText = """
        The backup includes config.toml, themes, providers, history and the sealed Ask key blob; the key that unlocks it stays on this Mac. \
        Plain-text clipboard entries are removed before zipping because they can hold pasted secrets. \
        Image and file entries stay because they hold paths and pictures, not the text you typed.
        """
        confirm.addButton(withTitle: "Export")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        // Native by necessity: the file browser is macOS-owned.
        let panel = NSSavePanel()
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "Palette-Backup-\(stamp).zip"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        // Staging copies the database and zipping shells out to ditto; both
        // stay off the main thread so Settings never freezes.
        Task { [weak self] in
            _ = await self?.writeBackup(to: destination)
        }
    }

    /// The full user state: config, themes, providers, database and the small
    /// TOML files that used to be left out. The Ask blob travels without the
    /// key that opens it.
    @discardableResult
    private func writeBackup(to destination: URL) async -> Bool {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("Palette-Backup-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temp) }
        let paths: PalettePaths = self.paths
        searchController?.setStatus("Preparing backup…")
        do {
            try await Task.detached(priority: .userInitiated) {
                _ = try BackupExporter.stage(paths: paths, into: temp)
            }.value
            searchController?.setStatus("Zipping backup…")
            try await Task.detached(priority: .userInitiated) {
                try BackupExporter.zip(temp, to: destination)
            }.value
            showFeedback("Backup exported to \(destination.lastPathComponent)", logSource: "backup")
            return true
        } catch {
            showFeedback("Backup failed: \(error.localizedDescription)", logSource: "backup")
            return false
        }
    }

    private func makeSettingsView() -> SettingsView {
        if let pluginHost {
            pluginDiagnostics = pluginHost.diagnostics
            allPluginInfos = pluginHost.pluginInfos()
        }
        return SettingsView(
            config: configuration,
            keepAwake: keepAwake,
            themeManager: themeManager,
            theming: themingEngine,
            themesDirectory: paths.themesDir,
            accessibilityTrusted: pasteboard.isAccessibilityTrusted,
            providers: allProviderInfo,
            commands: catalogCommands,
            diagnostics: startupDiagnostics.map { "\($0.level.rawValue): \($0.message)" },
            plugins: allPluginInfos,
            pluginDiagnostics: pluginDiagnostics.map { "\($0.level.rawValue): \($0.message)" },
            updates: updates,
            onApply: { [weak self] updated in
                self?.applySettings(updated)
            },
            onOpen: { [weak self] url in
                guard let self else { return }
                if url.isFileURL {
                    self.launcher.openPath(url.path)
                } else {
                    _ = self.launcher.openURL(url.absoluteString)
                }
            },
            onThemeCards: { [weak self] in
                self?.showThemeGallery()
            },
            onOpenThemedZellij: { [weak self] in
                self?.openThemedZellijSession()
            },
            onExportBackup: { [weak self] in
                self?.exportBackup()
            },
            onForgetLearned: { [weak self] in
                guard let store = self?.store else { return "The Palette database is not open." }
                do {
                    try await store.clearLearnedRanking()
                    return nil
                } catch {
                    return error.localizedDescription
                }
            },
            onCronChanged: { [weak self] in
                guard let self else { return }
                self.lastCronModification = Self.modificationDate(self.paths.cronFile)
                Task { @MainActor in await self.cronScheduler?.reload() }
            },
            onLoadCronRun: { [weak self] scriptID in
                guard let store = self?.store else { return nil }
                return try? await store.latestCronRun(scriptID: scriptID)
            },
            onUpdatePalette: { [weak self] in
                self?.updatePalette()
            },
            onRefreshPlugins: { [weak self] in
                guard let self, let pluginHost = self.pluginHost else {
                    let infos = self?.allPluginInfos ?? []
                    let diagnostics = (self?.pluginDiagnostics ?? []).map { "\($0.level.rawValue): \($0.message)" }
                    return (infos, diagnostics)
                }
                let infos = pluginHost.pluginInfos()
                let diagnostics = pluginHost.diagnostics
                self.allPluginInfos = infos
                self.pluginDiagnostics = diagnostics
                return (infos, diagnostics.map { "\($0.level.rawValue): \($0.message)" })
            },
            onFetchPluginDecisions: { [weak self] pluginID, version in
                guard let self, let store = self.pluginStore else { return [:] }
                return (try? await store.decisions(pluginID: pluginID, version: version)) ?? [:]
            },
            onPluginPermissions: { [weak self] pluginID, version, permissions, allow in
                guard let store = self?.pluginStore else { return "The plugin database is not open." }
                do {
                    if allow {
                        for permission in permissions {
                            try await store.setDecision(
                                .allow,
                                pluginID: pluginID,
                                version: version,
                                permission: permission
                            )
                        }
                    } else {
                        try await store.clearDecisions(pluginID: pluginID, version: version)
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        )
    }

    /// Keep an open Settings window in sync when config.toml is reloaded.
    private func refreshSettingsWindow() {
        guard let settingsWindow, settingsWindow.isVisible else { return }
        // Re-hosting a window mid-render makes AppKit lay the old NSHostingView
        // out reentrantly; the swap itself is cheap on the next runloop turn.
        DispatchQueue.main.async { [weak self, weak settingsWindow] in
            guard let self, let settingsWindow, settingsWindow.isVisible else { return }
            settingsWindow.contentView = self.makeSettingsHostingView()
        }
    }

    /// Settings saves everything live, so a changed `[theme]` selection is a
    /// theme apply and obeys the same rule as `/theme` and the deck. Refused
    /// before anything is written; the caller shows the message.
    static func settingsThemeApplyRefusal(current: PaletteConfig, updated: PaletteConfig) -> String? {
        guard current.theme != updated.theme else { return nil }
        return ThemingSourceGuard.refusal(source: updated.theming.source)
    }

    /// Auto-apply writes the same canonical file the old Save button wrote, then
    /// reloads the app in place. The Settings view is not rebuilt, so the field
    /// the user is typing in keeps focus.
    private func applySettings(_ updated: PaletteConfig) -> String? {
        // A file Palette cannot parse is the user's, not ours: writing defaults
        // over it would erase comments and every unknown key.
        if let configErrorMessage {
            return configErrorMessage
        }
        if let refusal = Self.settingsThemeApplyRefusal(current: configuration, updated: updated) {
            return refusal
        }
        let updatesAutomaticChanged = configuration.updates.automatic != updated.updates.automatic
        let updatesChannelChanged = configuration.updates.channel != updated.updates.channel
        do {
            try writeConfig(updated)
        } catch {
            return "Could not save settings: \(error.localizedDescription)"
        }
        reload(quiet: true, refreshSettings: false)
        if updatesAutomaticChanged {
            updates.setAutomatic(isScriptMode ? false : updated.updates.automatic)
        }
        if updatesChannelChanged {
            updates.setChannel(updated.updates.channel)
        }
        updateSettingsWindowChrome()
        return nil
    }

    private func updateSettingsWindowChrome() {
        guard let settingsWindow else { return }
        settingsWindow.appearance = themeManager.theme.nsAppearance
        settingsWindow.backgroundColor = themeManager.theme.nsColor(themeManager.theme.palette.bg)
    }

    private func refreshBitwarden() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pluginHost?.reloadPlugin(id: "bitwarden", reason: .manual)
            self.searchController.refreshResults()
            self.searchController.setStatus("Bitwarden cache refreshed", duration: 3)
        }
    }

    private func startKeepAwake(_ seconds: TimeInterval?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.keepAwake.start(duration: seconds)
            let message = seconds.map { "Keeping your Mac awake for \(TimerDuration.label($0))" }
                ?? "Keeping your Mac awake"
            self.searchController.setStatus(message, duration: 2)
            await self.refreshKeepAwakeState()
            self.searchController.refreshResults()
        }
    }

    private func toggleClamshell() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await self.keepAwake.snapshot()
            let enabled = !status.clamshell
            do {
                try await self.keepAwake.setClamshell(enabled)
                self.searchController.setStatus(
                    enabled ? "Clamshell mode on · AC power only" : "Clamshell mode off",
                    duration: 3
                )
            } catch {
                self.searchController.setStatus(error.localizedDescription, duration: 5)
            }
            await self.refreshKeepAwakeState()
            self.searchController.refreshResults()
        }
    }

    private func stopKeepAwake() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.keepAwake.stop()
            await self.refreshKeepAwakeState()
            self.searchController.setStatus("Normal sleep restored", duration: 2)
            self.searchController.refreshResults()
        }
    }

    /// Caches the service snapshot so the panel renders without waiting on the
    /// actor, then repaints a panel that is already open.
    private func refreshKeepAwakeState() async {
        keepAwakeStatus = await keepAwake.snapshot()
        statusPanel?.refreshSoon()
    }

    private func openConfig() {
        if !FileManager.default.fileExists(atPath: paths.configFile.path) {
            _ = ConfigLoader.load(paths: paths)
        }
        let editor = configuration.editorOpenWith.trimmingCharacters(in: .whitespaces)
        if !editor.isEmpty {
            do {
                try launcher.openPath(paths.configFile.path, with: editor)
                return
            } catch {
                Log.shared.warn("Could not open config with \(editor): \(error.localizedDescription)", source: "app")
            }
        }
        launcher.openPath(paths.configFile.path)
    }

    private func openProviders() {
        launcher.openPath(paths.providersDir.path)
    }
}

/// First-run permission consent for plugins. Native because macOS owns modal UI.
@MainActor
enum PluginPermissionPrompt {
    static func ask(_ request: PluginConsentRequest) async -> PermissionDecision {
        let alert = NSAlert()
        alert.messageText = "Allow \(request.pluginName) to run?"
        let lines = request.permissions.map { permission in
            "• \(PluginPermissionDescriptions.plainEnglish(permission)) (\(permission))"
        }.joined(separator: "\n")
        alert.informativeText = """
        Plugin \(request.pluginName) (\(request.pluginID)) version \(request.version) asks for:

        \(lines)

        Plugins run as child processes with your user privileges. You can change this answer in Settings > Plugins.
        """
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Allow Once")
        alert.addButton(withTitle: "Deny")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .allow
        case .alertSecondButtonReturn: return .allowOnce
        default: return .deny
        }
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
