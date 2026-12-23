import Foundation

/// A visual hint attached to a row. The host decides how to draw it.
public enum IconSpec: Equatable, Sendable, Codable {
    case symbol(String)
    case file(String)
    case url(String)
    case base64(String)
}

public enum ActionKind: String, Equatable, Sendable, CaseIterable, Codable {
    case openPath = "open_path"
    case openPathWith = "open_path_with"
    case openURL = "open_url"
    case reveal
    case copyText = "copy_text"
    case pasteText = "paste_text"
    case copyImage = "copy_image"
    case pasteImage = "paste_image"
    case copyFiles = "copy_files"
    case pasteFiles = "paste_files"
    case run
    case custom
    case themeApply = "theme.apply"
}

public enum ActionValue: Equatable, Sendable, Codable {
    case none
    case text(String)
    case object([String: String])
    case list([String])

    public var text: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var object: [String: String]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var list: [String]? {
        if case .list(let value) = self { return value }
        return nil
    }
}

public struct PaletteAction: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var title: String
    public var kind: ActionKind
    public var value: ActionValue
    public var concealed: Bool
    public var clearAfterMs: Int?
    public var shortcut: String?

    public init(
        id: String,
        title: String,
        kind: ActionKind,
        value: ActionValue = .none,
        concealed: Bool = false,
        clearAfterMs: Int? = nil,
        shortcut: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.value = value
        self.concealed = concealed
        self.clearAfterMs = clearAfterMs
        self.shortcut = shortcut
    }
}

/// Optional rich preview data for a row. Hosts may ignore it; Palette renders it
/// in the clipboard window and any other view that opts in.
public enum ItemPreview: Equatable, Sendable, Codable {
    case text(String)
    case image(base64: String, width: Int, height: Int)
    case files(paths: [String])
    /// A document on disk, rendered with QuickLook. `kind` is a hint for the
    /// host: pdf, html, markdown, text or image.
    case document(url: String, kind: String)
}

/// Why a row cannot do its usual job, and where the fix lives. A row with a
/// trouble and a `settingsAnchor` sends Return to Settings instead of running
/// its primary action; ⌘K still lists the actions.
public struct ItemTrouble: Equatable, Sendable, Codable {
    public var title: String
    public var detail: String?
    /// A Settings search anchor, e.g. `providers-missing-tools`.
    public var settingsAnchor: String?

    public init(title: String, detail: String? = nil, settingsAnchor: String? = nil) {
        self.title = title
        self.detail = detail
        self.settingsAnchor = settingsAnchor
    }
}

/// What Return does on a row. A trouble row with an anchor opens the fix.
public enum ItemReturnRoute: Equatable, Sendable {
    case action(PaletteAction)
    case settings(String)
}

public struct PaletteItem: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: IconSpec?
    public var badge: String?
    public var group: String?
    public var accent: String?
    /// A provider-supplied score hint, added to the host's match score.
    public var score: Double
    public var actions: [PaletteAction]
    public var preview: ItemPreview?
    /// Set when the row already knows it cannot work as usual.
    public var trouble: ItemTrouble?
    /// Rows the host may multi-select with Space; nil/false shows no checkbox.
    public var selectable: Bool?
    public var copyable: [String]?
    /// Opaque plugin row data echoed back in an `invoke` request.
    public var payload: JSONValue?
    /// CodeHost capability extra: `{owner, name}`.
    public var repo: JSONValue?
    /// CodeHost capability extra: `{kind, number?, sha?, branch?}`.
    public var ref: JSONValue?
    /// CodeHost capability extra: `open`, `draft`, `merged` or `closed`.
    public var state: String?
    /// Files capability extra: absolute path of the row.
    public var path: String?
    /// Files capability extra: whether the path is a directory.
    public var isDirectory: Bool?
    /// Files capability extra: file size in bytes, when known.
    public var size: Int?
    /// Files capability extra: modification time as Unix epoch seconds.
    public var modified: Double?
    /// Capture capability extra: `screenshot` or `recording`.
    public var kind: String?
    /// Capture capability extra: video duration in milliseconds.
    public var durationMs: Int?
    /// Snippet capability extra: the raw snippet body.
    public var body: String?
    /// Snippet capability extra: language hint, e.g. `swift`.
    public var language: String?
    /// Snippet capability extra: placeholder names found in `body`.
    public var placeholders: [String]?
    /// Theme capability extra: palette swatches in the theme's role order.
    public var palette: [String]?
    /// Theme capability extra: `dark` or `light`.
    public var appearance: String?
    public var providerID: String
    public var providerName: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: IconSpec? = nil,
        badge: String? = nil,
        group: String? = nil,
        accent: String? = nil,
        score: Double = 0,
        actions: [PaletteAction] = [],
        preview: ItemPreview? = nil,
        trouble: ItemTrouble? = nil,
        selectable: Bool? = nil,
        copyable: [String]? = nil,
        payload: JSONValue? = nil,
        providerID: String,
        providerName: String? = nil,
        repo: JSONValue? = nil,
        ref: JSONValue? = nil,
        state: String? = nil,
        path: String? = nil,
        isDirectory: Bool? = nil,
        size: Int? = nil,
        modified: Double? = nil,
        kind: String? = nil,
        durationMs: Int? = nil,
        body: String? = nil,
        language: String? = nil,
        placeholders: [String]? = nil,
        palette: [String]? = nil,
        appearance: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.badge = badge
        self.group = group
        self.accent = accent
        self.score = score
        self.actions = actions
        self.preview = preview
        self.trouble = trouble
        self.selectable = selectable
        self.copyable = copyable
        self.payload = payload
        self.providerID = providerID
        self.providerName = providerName
        self.repo = repo
        self.ref = ref
        self.state = state
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.kind = kind
        self.durationMs = durationMs
        self.body = body
        self.language = language
        self.placeholders = placeholders
        self.palette = palette
        self.appearance = appearance
    }

    /// The id used for frecency and selection preservation across refreshes.
    public var stableID: String { "\(providerID):\(id)" }

    public var isSelectable: Bool { selectable == true }

    public var primaryAction: PaletteAction? {
        actions.first
    }

    public var secondaryAction: PaletteAction? {
        actions.dropFirst().first
    }

    /// Return opens the fix on a trouble row, otherwise runs the primary
    /// action. A trouble without an anchor keeps the action: nothing to open.
    public var returnRoute: ItemReturnRoute? {
        if let anchor = trouble?.settingsAnchor, !anchor.isEmpty {
            return .settings(anchor)
        }
        return primaryAction.map(ItemReturnRoute.action)
    }

    /// What Return reports when the row has no route to run.
    public var noActionHint: String { "Nothing to run on this row" }
}

public struct SearchRequest: Sendable {
    public var text: String
    public var terms: [String]
    public var limit: Int
    public var isBound: Bool
    /// Provider-local row ids currently toggled on with Space.
    public var selectedIDs: Set<String>
    /// The trigger token that selected the provider, when known.
    public var trigger: String?
    /// Capability whose generic trigger routed this request (e.g. `passwords`
    /// for `/pw`), so a plugin can pick its view even when its manifest does
    /// not declare that word as its own trigger.
    public var capability: String?
    /// Provider prefix character, e.g. `/`.
    public var prefix: String?

    public init(
        text: String,
        terms: [String]? = nil,
        limit: Int = 20,
        isBound: Bool = true,
        selectedIDs: Set<String> = [],
        trigger: String? = nil,
        capability: String? = nil,
        prefix: String? = nil
    ) {
        self.text = text
        self.terms = terms ?? text.split(whereSeparator: \.isWhitespace).map(String.init)
        self.limit = limit
        self.isBound = isBound
        self.selectedIDs = selectedIDs
        self.trigger = trigger
        self.capability = capability
        self.prefix = prefix
    }
}

/// Providers that answer the same trigger family share one rail row and a
/// secondary strip, e.g. Bitwarden's `bw`/`bwu`/`bwt`/`bwn`/`bwo`.
public struct ProviderGroup: Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var order: Int

    public init(id: String, name: String, order: Int = 0) {
        self.id = id
        self.name = name
        self.order = order
    }
}

/// Display metadata for one trigger declared by a multi-trigger provider.
public struct ProviderTriggerDescriptor: Equatable, Sendable {
    /// Rail child id, the trigger word (`bw`, `bwu`, …).
    public var id: String
    public var trigger: String
    public var title: String
    public var icon: String?

    public init(id: String, trigger: String, title: String, icon: String? = nil) {
        self.id = id
        self.trigger = trigger
        self.title = title
        self.icon = icon
    }
}

public struct ProviderDescriptor: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var trigger: String?
    public var isGlobal: Bool
    public var priority: Int
    public var icon: String?
    public var keywords: [String]
    public var group: ProviderGroup?
    /// Short label for the group strip; falls back to `name`.
    public var shortName: String?
    /// Additional triggers that route to this provider. `trigger` stays the
    /// primary one for the rail row.
    public var extraTriggers: [String]
    /// Capability names this provider implements, used for `[plugins] prefer`.
    public var capabilities: [String]
    /// Per-trigger rail metadata; empty keeps one rail child per provider.
    public var triggerDescriptors: [ProviderTriggerDescriptor]

    /// Every trigger the registry should map to this provider.
    public var allTriggers: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for word in ([trigger].compactMap { $0 } + extraTriggers) {
            let key = word.lowercased()
            guard !word.isEmpty, seen.insert(key).inserted else { continue }
            result.append(word)
        }
        return result
    }

    public init(
        id: String,
        name: String,
        trigger: String? = nil,
        isGlobal: Bool = false,
        priority: Int = 0,
        icon: String? = nil,
        keywords: [String] = [],
        group: ProviderGroup? = nil,
        shortName: String? = nil,
        extraTriggers: [String] = [],
        capabilities: [String] = [],
        triggerDescriptors: [ProviderTriggerDescriptor] = []
    ) {
        self.id = id
        self.name = name
        self.trigger = trigger
        self.isGlobal = isGlobal
        self.priority = priority
        self.icon = icon
        self.keywords = keywords
        self.group = group
        self.shortName = shortName
        self.extraTriggers = extraTriggers
        self.capabilities = capabilities
        self.triggerDescriptors = triggerDescriptors
    }
}

public struct ProviderRailChild: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var trigger: String
    public var icon: String?
    /// Owning provider when the child is one trigger of a shared provider.
    public var providerID: String?

    public init(id: String, title: String, trigger: String, icon: String? = nil, providerID: String? = nil) {
        self.id = id
        self.title = title
        self.trigger = trigger
        self.icon = icon
        self.providerID = providerID
    }
}

public struct ProviderRailEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var icon: String?
    public var trigger: String?
    /// Set when the entry opens one provider without a prefix, such as Apps.
    public var scopeProviderID: String?
    public var children: [ProviderRailChild]

    public var isGroup: Bool { !children.isEmpty }

    public init(
        id: String,
        title: String,
        icon: String? = nil,
        trigger: String? = nil,
        scopeProviderID: String? = nil,
        children: [ProviderRailChild] = []
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.trigger = trigger
        self.scopeProviderID = scopeProviderID
        self.children = children
    }
}

/// Everything and Apps, then one row per group, then every ungrouped provider.
public enum ProviderRail {
    public static let everythingID = "everything"
    public static let appsID = "apps"

    public static func groupEntryID(_ groupID: String) -> String { "group:\(groupID)" }

    public static func entries(for descriptors: [ProviderDescriptor]) -> [ProviderRailEntry] {
        var entries: [ProviderRailEntry] = [
            ProviderRailEntry(id: everythingID, title: "Everything", icon: "symbol:square.grid.2x2"),
            ProviderRailEntry(
                id: appsID,
                title: "Apps",
                icon: descriptors.first(where: { $0.id == appsID })?.icon ?? "symbol:app",
                scopeProviderID: appsID
            ),
        ]

        var groupsByID: [String: ProviderGroup] = [:]
        var groupOrder: [String] = []
        var childrenByGroup: [String: [ProviderRailChild]] = [:]
        var ungrouped: [ProviderRailEntry] = []

        for descriptor in descriptors where descriptor.id != appsID {
            guard let trigger = descriptor.trigger else { continue }
            if let group = descriptor.group {
                if groupsByID[group.id] == nil {
                    groupsByID[group.id] = group
                    groupOrder.append(group.id)
                }
                if !descriptor.triggerDescriptors.isEmpty {
                    for trigger in descriptor.triggerDescriptors {
                        childrenByGroup[group.id, default: []].append(ProviderRailChild(
                            id: trigger.id,
                            title: trigger.title,
                            trigger: trigger.trigger,
                            icon: trigger.icon,
                            providerID: descriptor.id
                        ))
                    }
                } else {
                    childrenByGroup[group.id, default: []].append(ProviderRailChild(
                        id: descriptor.id,
                        title: descriptor.shortName ?? descriptor.name,
                        trigger: trigger,
                        icon: descriptor.icon
                    ))
                }
            } else if descriptor.triggerDescriptors.count > 1 {
                for triggerDescriptor in descriptor.triggerDescriptors {
                    ungrouped.append(ProviderRailEntry(
                        id: triggerDescriptor.id,
                        title: triggerDescriptor.title,
                        icon: triggerDescriptor.icon,
                        trigger: triggerDescriptor.trigger
                    ))
                }
            } else {
                ungrouped.append(ProviderRailEntry(
                    id: descriptor.id,
                    title: descriptor.shortName ?? descriptor.name,
                    icon: descriptor.icon,
                    trigger: trigger
                ))
            }
        }

        // A group takes the place of its first member; `order` decides which
        // group comes first when several are present.
        let orderedGroups = groupOrder.enumerated().sorted { lhs, rhs in
            let left = groupsByID[lhs.element]?.order ?? 0
            let right = groupsByID[rhs.element]?.order ?? 0
            if left != right { return left < right }
            return lhs.offset < rhs.offset
        }
        for (_, groupID) in orderedGroups {
            guard let group = groupsByID[groupID],
                  let members = childrenByGroup[groupID],
                  let first = members.first else { continue }
            entries.append(ProviderRailEntry(
                id: groupEntryID(groupID),
                title: group.name,
                icon: first.icon,
                children: members
            ))
        }
        entries.append(contentsOf: ungrouped)
        return entries
    }

    /// The rail row that owns a provider: its group when it belongs to one.
    public static func railID(for providerID: String, in entries: [ProviderRailEntry]) -> String {
        entries.first { entry in
            entry.id == providerID
                || entry.children.contains { $0.id == providerID || $0.providerID == providerID }
        }?.id ?? providerID
    }
}

public protocol PaletteProvider: AnyObject, Sendable {
    var descriptor: ProviderDescriptor { get }
    func search(_ request: SearchRequest) async throws -> [PaletteItem]
    func activate(_ item: PaletteItem, action: PaletteAction) async throws
    /// Launch-time work that makes the first search cheaper. Providers with
    /// nothing to warm up keep the default no-op.
    func prewarm() async
}

/// A provider that keeps its own usage history (for example emoji recents).
/// Called after one of its actions succeeds, including host-handled copy and
/// paste actions that never reach `activate`.
public protocol ActionObservingProvider: AnyObject, Sendable {
    func didPerform(item: PaletteItem, action: PaletteAction) async
}

public extension PaletteProvider {
    func activate(_ item: PaletteItem, action: PaletteAction) async throws {}

    func prewarm() async {}
}

/// A provider that can publish partial row snapshots while a query runs.
/// `onPartial` receives the accumulated rows so far; the final return value is
/// the complete list.
public protocol StreamingPaletteProvider: PaletteProvider {
    func searchStream(
        _ request: SearchRequest,
        onPartial: @escaping @Sendable ([PaletteItem]) -> Void
    ) async throws -> [PaletteItem]
}

public extension StreamingPaletteProvider {
    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        try await searchStream(request) { _ in }
    }
}

/// Providers that own a process or other resource the registry may clean up.
/// Plugin-host-owned providers are shut down by their host, not the registry.
public protocol ShutdownableProvider: AnyObject, Sendable {
    func shutdown() async
}

public enum ProviderError: LocalizedError, Equatable {
    case toolMissing(String)
    case failed(String)
    case timedOut
    case cancelled
    case unauthorized
    /// A streaming provider failed after producing rows. The registry keeps the
    /// rows and reports the message as a diagnostic.
    case partial([PaletteItem], String)

    public var errorDescription: String? {
        switch self {
        case .toolMissing(let tool): return "\(tool) is not installed"
        case .failed(let message): return message
        case .timedOut: return "Provider timed out"
        case .cancelled: return "Provider cancelled"
        case .unauthorized: return "Permission required"
        case .partial(_, let message): return message
        }
    }
}

public enum DiagnosticLevel: String, Sendable, Equatable {
    case info, warning, error
}

public struct Diagnostic: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var level: DiagnosticLevel
    public var message: String
    public var source: String?

    public init(_ level: DiagnosticLevel, _ message: String, source: String? = nil) {
        self.level = level
        self.message = message
        self.source = source
    }
}

public enum PathKind: String, Sendable, Equatable {
    case files, directories, any
}

public enum PromptKind: String, Sendable, Equatable {
    case text
    case secureText = "secure_text"
    case confirm
    case choice
}

/// Per-field rules the prompt applies while the user types, so a provider does
/// not have to accept bad input and reject it afterwards.
public enum PromptValidation: Sendable, Equatable {
    case none
    case branchName
}

public struct ClipboardReadResult: Equatable, Sendable {
    public var text: String?
    public var base64: String?
    public var concealed: Bool

    public init(text: String? = nil, base64: String? = nil, concealed: Bool = false) {
        self.text = text
        self.base64 = base64
        self.concealed = concealed
    }
}

/// Capture engine state a capture plugin needs to render rows and browse files.
/// The kernel owns the actual CaptureService, TCC prompts and AppKit windows.
public struct CaptureHostState: Equatable, Sendable, Codable {
    public var delay: Double
    public var hidePalette: Bool
    public var directory: String
    public var gallery: String
    public var screenshotFormat: String
    public var recording: Bool
    public var elapsedMs: Int
    public var lastScreenshotPath: String?

    public init(
        delay: Double = 0,
        hidePalette: Bool = true,
        directory: String = "~/Pictures/Palette",
        gallery: String = "all",
        screenshotFormat: String = "png",
        recording: Bool = false,
        elapsedMs: Int = 0,
        lastScreenshotPath: String? = nil
    ) {
        self.delay = delay
        self.hidePalette = hidePalette
        self.directory = directory
        self.gallery = gallery
        self.screenshotFormat = screenshotFormat
        self.recording = recording
        self.elapsedMs = elapsedMs
        self.lastScreenshotPath = lastScreenshotPath
    }

    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "delay": .double(delay),
            "hidePalette": .bool(hidePalette),
            "directory": .string(directory),
            "gallery": .string(gallery),
            "screenshotFormat": .string(screenshotFormat),
            "recording": .bool(recording),
            "elapsedMs": .int(elapsedMs),
        ]
        if let lastScreenshotPath {
            object["lastScreenshotPath"] = .string(lastScreenshotPath)
        }
        return .object(object)
    }

    public init?(jsonValue: JSONValue) {
        guard let object = jsonValue.objectValue,
              let directory = object["directory"]?.stringValue else { return nil }
        self.init(
            delay: object["delay"]?.doubleValue ?? 0,
            hidePalette: object["hidePalette"]?.boolValue ?? true,
            directory: directory,
            gallery: object["gallery"]?.stringValue ?? "all",
            screenshotFormat: object["screenshotFormat"]?.stringValue ?? "png",
            recording: object["recording"]?.boolValue ?? false,
            elapsedMs: object["elapsedMs"]?.intValue ?? 0,
            lastScreenshotPath: object["lastScreenshotPath"]?.stringValue
        )
    }
}

/// Services the host exposes to providers that need UI or clipboard access.
public protocol HostBridge: AnyObject, Sendable {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String?
    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation
    ) async -> String?
    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        options: [String]
    ) async -> String?
    func notify(_ message: String) async
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async
    /// Like `notify`, but stays on screen until the next status replaces it.
    /// Used for work that can run longer than a toast.
    func beginProgress(_ message: String) async
    /// Ask the user to confirm an action. Hosts without UI return false.
    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool
    func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult?
    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async
    /// Writes a base64-encoded image; returns false when the host cannot decode it.
    func writeClipboardImage(_ base64: String, concealed: Bool, clearAfterMs: Int?) async -> Bool
    /// Runs argv in a terminal window; returns whether a terminal was opened.
    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool
    /// Opens a path with the host's default handler.
    func openPath(_ path: String) async -> Bool
    /// Reveals a path in the host's file manager.
    func revealPath(_ path: String) async -> Bool
    /// The active theme id, when the host has a theme manager.
    func currentTheme() async -> String?
    /// Theme ids available on this host.
    func listThemes() async -> [String]
    /// Applies a theme by id through the host's theme engine.
    func applyTheme(_ id: String) async -> Bool
    /// Whether the launcher panel is currently visible.
    func isPanelOpen() async -> Bool
    /// Capture engine state for the bundled capture plugins. Nil when the host
    /// has no capture service.
    func captureState() async -> CaptureHostState?
    /// Runs the kernel capture flow for `screen`, `region`, `window` or
    /// `recording` (which opens the recording options panel).
    func beginCapture(mode: String, annotate: Bool) async -> Bool
    /// Stops the active recording and returns the saved file path, when one exists.
    func stopCaptureRecording() async -> String?
    /// OCRs the last screenshot; copies the text or opens the first link and
    /// returns the user-facing outcome message.
    func recognizeLastScreenshot(openLink: Bool) async -> String?
    /// Shows a native open panel for files. Extensions (without dots) filter
    /// the selectable types; an empty list allows any file. Returns nil when
    /// the user cancels or the host has no picker.
    func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]?
    /// Shows a native folder chooser. Returns nil when cancelled or unavailable.
    func pickDirectory(title: String) async -> String?
}

public extension HostBridge {
    /// Hosts without a native picker report a cancelled pick.
    func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]? {
        nil
    }

    func pickDirectory(title: String) async -> String? {
        nil
    }

    /// Hosts without inline validation accept the value unvalidated; providers
    /// still re-check it before acting.
    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation
    ) async -> String? {
        await prompt(kind: kind, title: title, placeholder: placeholder)
    }

    /// Hosts without a picker fall back to the plain prompt; providers still
    /// validate that the answer is one of the options.
    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        options: [String]
    ) async -> String? {
        await prompt(kind: kind, title: title, placeholder: placeholder)
    }

    /// Hosts that cannot keep a status fall back to a normal toast.
    func beginProgress(_ message: String) async {
        await notify(message)
    }

    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        false
    }

    func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult? {
        nil
    }

    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        await copyToClipboard(text, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    func writeClipboardImage(_ base64: String, concealed: Bool, clearAfterMs: Int?) async -> Bool {
        false
    }

    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        false
    }

    func openPath(_ path: String) async -> Bool { false }

    func revealPath(_ path: String) async -> Bool { false }

    func currentTheme() async -> String? { nil }

    func listThemes() async -> [String] { [] }

    func applyTheme(_ id: String) async -> Bool { false }

    func isPanelOpen() async -> Bool { false }

    func captureState() async -> CaptureHostState? { nil }

    func beginCapture(mode: String, annotate: Bool) async -> Bool { false }

    func stopCaptureRecording() async -> String? { nil }

    func recognizeLastScreenshot(openLink: Bool) async -> String? { nil }
}

public struct WebApp: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var url: String
    public var createdAt: Date
    public var shortcut: String?

    public init(id: String, name: String, url: String, createdAt: Date, shortcut: String? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.createdAt = createdAt
        self.shortcut = shortcut
    }
}

public enum ClipboardKind: String, Equatable, Sendable {
    case text
    case image
    case files
}

public struct ClipboardEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var createdAt: Date
    public var pinned: Bool
    public var kind: ClipboardKind
    public var imageWidth: Int
    public var imageHeight: Int
    public var thumbnailPNG: Data?
    /// User tags, shown as `#tag` and searchable with `tag:<name>`.
    public var keywords: [String]

    public init(
        id: String,
        text: String,
        createdAt: Date,
        pinned: Bool = false,
        kind: ClipboardKind = .text,
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        thumbnailPNG: Data? = nil,
        keywords: [String] = []
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.pinned = pinned
        self.kind = kind
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.thumbnailPNG = thumbnailPNG
        self.keywords = keywords
    }

    /// File entries keep their paths newline-separated in `text`.
    public var paths: [String] {
        kind == .files ? text.split(separator: "\n").map(String.init) : []
    }
}

/// A history row reduced to what search needs: the text is capped in SQL so a
/// 1 MB clipboard never crosses the actor boundary just to be scored.
public struct ClipboardSearchRow: Equatable, Sendable {
    public var id: String
    public var textPrefix: String
    public var createdAt: Date
    public var pinned: Bool
    public var kind: ClipboardKind
    public var imageWidth: Int
    public var imageHeight: Int
    public var keywords: [String]

    public init(
        id: String,
        textPrefix: String,
        createdAt: Date,
        pinned: Bool,
        kind: ClipboardKind,
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        keywords: [String] = []
    ) {
        self.id = id
        self.textPrefix = textPrefix
        self.createdAt = createdAt
        self.pinned = pinned
        self.kind = kind
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.keywords = keywords
    }
}
