import Foundation
import PaletteCore
import PalettePlatform

// MARK: - Public model

public enum PluginStatus: Equatable, Sendable {
    case disabled
    case invalid(String)
    case incompatible(String)
    case notStarted
    case ready
    case degraded(String)
    case failed(String)

    public var label: String {
        switch self {
        case .disabled: return "disabled"
        case .invalid(let reason): return "invalid: \(reason)"
        case .incompatible(let reason): return "incompatible: \(reason)"
        case .notStarted: return "on demand"
        case .ready: return "ready"
        case .degraded(let reason): return "degraded: \(reason)"
        case .failed(let reason): return "error: \(reason)"
        }
    }

    public var isUsable: Bool {
        switch self {
        case .notStarted, .ready, .degraded: return true
        case .disabled, .invalid, .incompatible, .failed: return false
        }
    }
}

public struct PluginInfo: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String?
    public var isBundled: Bool
    public var directory: URL
    public var triggers: [String]
    public var capabilities: [String]
    public var permissions: [String]
    public var status: PluginStatus
    public var diagnostics: [String]
    public var priority: Int

    public init(
        id: String,
        name: String,
        version: String?,
        isBundled: Bool,
        directory: URL,
        triggers: [String],
        capabilities: [String],
        permissions: [String],
        status: PluginStatus,
        diagnostics: [String],
        priority: Int = 0
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.isBundled = isBundled
        self.directory = directory
        self.triggers = triggers
        self.capabilities = capabilities
        self.permissions = permissions
        self.status = status
        self.diagnostics = diagnostics
        self.priority = priority
    }
}

public struct PluginConsentRequest: Equatable, Sendable {
    public var pluginID: String
    public var pluginName: String
    public var version: String
    public var permissions: [String]

    public init(pluginID: String, pluginName: String, version: String, permissions: [String]) {
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.version = version
        self.permissions = permissions
    }

    /// Declared permissions in plain English, matching `permissions` order.
    public var descriptions: [String] {
        permissions.map(PluginPermissionDescriptions.plainEnglish)
    }
}

public typealias PluginConsentHandler = @Sendable (PluginConsentRequest) async -> PermissionDecision

public enum PluginPermissionDescriptions {
    /// Plain-English explanation shown in the consent prompt and Settings.
    public static func plainEnglish(_ permission: String) -> String {
        switch permission {
        case "clipboard": return "Read and write your clipboard"
        case "notify": return "Show notifications and status messages"
        case "terminal": return "Open terminal commands"
        case "network": return "Use the network"
        case "files.read": return "Read files you point it at"
        case "files.write": return "Create and change files you point it at"
        default:
            if permission.hasPrefix(PluginPermissions.secretPrefix) {
                let key = String(permission.dropFirst(PluginPermissions.secretPrefix.count))
                return "Store and read the secret '\(key)'"
            }
            return permission
        }
    }
}

public struct PluginHostOptions: Sendable {
    /// Timeout for a host → plugin request (search, reload).
    public var requestTimeout: Duration
    /// Timeout for an invoke request; long enough for user interaction such as file pickers.
    public var invokeTimeout: Duration
    /// Timeout for the initialize handshake.
    public var handshakeTimeout: Duration
    /// Stop an idle plugin process after this long.
    public var idleTimeout: Duration
    /// First crash restart delay; doubles up to `maxRestartDelay`.
    public var initialRestartDelay: TimeInterval
    public var maxRestartDelay: TimeInterval

    public init(
        requestTimeout: Duration = .seconds(10),
        handshakeTimeout: Duration = .seconds(5),
        idleTimeout: Duration = .seconds(300),
        initialRestartDelay: TimeInterval = 1,
        maxRestartDelay: TimeInterval = 30,
        invokeTimeout: Duration = .seconds(120)
    ) {
        self.requestTimeout = requestTimeout
        self.invokeTimeout = invokeTimeout
        self.handshakeTimeout = handshakeTimeout
        self.idleTimeout = idleTimeout
        self.initialRestartDelay = initialRestartDelay
        self.maxRestartDelay = maxRestartDelay
    }
}

public struct PluginRefreshResult: Sendable {
    public var providersChanged: Bool
    public var diagnostics: [Diagnostic]

    public init(providersChanged: Bool, diagnostics: [Diagnostic]) {
        self.providersChanged = providersChanged
        self.diagnostics = diagnostics
    }
}

// MARK: - Version ranges

/// Basic semver range support for `[plugins.pin]`, e.g. `>=1.2,<2`.
public struct PluginVersionRange: Equatable, Sendable {
    private enum Operator: Equatable {
        case greaterOrEqual, lessOrEqual, greater, less, equal
    }

    private struct Comparator: Equatable {
        var op: Operator
        var version: Semver
    }

    private struct Semver: Equatable, Comparable {
        var major: Int
        var minor: Int
        var patch: Int
        var prerelease: String?

        init?(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let withoutBuild = trimmed.split(separator: "+", maxSplits: 1).first.map(String.init) ?? trimmed
            let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let numbers = parts[0].split(separator: ".")
            guard (1...3).contains(numbers.count) else { return nil }
            let values = numbers.compactMap { Int($0) }
            guard values.count == numbers.count else { return nil }
            major = values[0]
            minor = values.count > 1 ? values[1] : 0
            patch = values.count > 2 ? values[2] : 0
            prerelease = parts.count > 1 ? String(parts[1]) : nil
        }

        static func < (lhs: Semver, rhs: Semver) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            switch (lhs.prerelease, rhs.prerelease) {
            case (nil, nil): return false
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?): return left.compare(right, options: .numeric) == .orderedAscending
            }
        }
    }

    public let raw: String
    private let comparators: [Comparator]

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "*" {
            self.raw = raw
            self.comparators = []
            return
        }
        let tokens = trimmed
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        var parsed: [Comparator] = []
        for token in tokens {
            var op: Operator = .equal
            var remainder = token
            for (prefix, candidate) in [
                (">=", Operator.greaterOrEqual), ("<=", .lessOrEqual),
                (">", .greater), ("<", .less), ("==", .equal), ("=", .equal),
            ] where token.hasPrefix(prefix) {
                op = candidate
                remainder = String(token.dropFirst(prefix.count))
                break
            }
            if remainder.hasPrefix("v") { remainder.removeFirst() }
            guard let version = Semver(remainder) else { return nil }
            parsed.append(Comparator(op: op, version: version))
        }
        self.raw = raw
        self.comparators = parsed
    }

    public func contains(_ version: String) -> Bool {
        guard let value = Semver(version) else { return false }
        for comparator in comparators {
            switch comparator.op {
            case .greaterOrEqual:
                if value < comparator.version { return false }
            case .lessOrEqual:
                if comparator.version < value { return false }
            case .greater:
                if !(comparator.version < value) { return false }
            case .less:
                if !(value < comparator.version) { return false }
            case .equal:
                if value != comparator.version { return false }
            }
        }
        return true
    }

    public static func satisfies(version: String, range: String) -> Bool {
        guard let parsed = PluginVersionRange(range) else { return false }
        return parsed.contains(version)
    }
}

// MARK: - Host

/// Discovers plugin and legacy command manifests, owns every child process and
/// exposes them to the kernel as ordinary `PaletteProvider`s.
public final class PluginHost: @unchecked Sendable {
    private final class Slot {
        var id: String
        var directory: URL
        var isBundled: Bool
        var manifest: PluginManifest?
        var runtime: PluginRuntime?
        var runtimeToken: UUID?
        var status: PluginStatus
        var diagnostics: [PluginDiagnostic]
        var disabled: Bool
        var pinProblem: String?

        init(
            id: String,
            directory: URL,
            isBundled: Bool,
            manifest: PluginManifest?,
            status: PluginStatus,
            diagnostics: [PluginDiagnostic]
        ) {
            self.id = id
            self.directory = directory
            self.isBundled = isBundled
            self.manifest = manifest
            self.status = status
            self.diagnostics = diagnostics
            self.disabled = false
        }
    }

    private struct Discovered: Sendable {
        var id: String
        var directory: URL
        var isBundled: Bool
        var result: PluginManifestLoadResult
    }

    private struct DiscoveryResult: Sendable {
        var entries: [Discovered]
        var overriddenBundledIDs: [String]
    }

    private struct LegacySlot {
        var manifest: ProviderManifest
        var shim: LegacyProviderShim
    }

    private let paths: PalettePaths
    private let store: PluginStore
    public let bridge: HostBridge
    private let consent: PluginConsentHandler?
    private let options: PluginHostOptions
    private let hostVersion: String
    private var settings: [String: JSONValue]
    private var pluginSettings: [String: [String: JSONValue]]
    private let bundledDirectory: URL?
    private let userDirectory: URL

    private let lock = NSLock()
    private var configuration: PluginConfiguration
    private var slots: [String: Slot] = [:]
    private var legacySlots: [String: LegacySlot] = [:]
    private var hostDiagnostics: [Diagnostic] = []
    private var recordKeys = Set<String>()
    private var recordKeyOrder: [String] = []
    private var shuttingDown = false
    private var backgroundTasks: [UUID: Task<Void, Never>] = [:]
    private var statusNotificationPending = false

    /// Posted when a plugin reports background state changed (`changed`
    /// notification), e.g. a files index refresh finished. The object is the
    /// plugin id so the panel can re-run a bound query.
    public static let providerUpdatedNotification = Notification.Name("palette.pluginProviderUpdated")

    /// Posted on the main queue when plugin statuses change, coalesced into
    /// one notification per burst of transitions.
    public static let statusChangedNotification = Notification.Name("palette.pluginStatusChanged")

    public static let defaultHostVersion: String = {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "3.4.1"
    }()

    public init(
        bundledDirectory: URL?,
        userDirectory: URL,
        paths: PalettePaths,
        configuration: PluginConfiguration = PluginConfiguration(),
        store: PluginStore,
        bridge: HostBridge,
        consent: PluginConsentHandler? = nil,
        options: PluginHostOptions = PluginHostOptions(),
        hostVersion: String = PluginHost.defaultHostVersion,
        settings: [String: JSONValue] = [:],
        pluginSettings: [String: [String: JSONValue]] = [:],
        legacyManifests: [ProviderManifest] = []
    ) {
        self.bundledDirectory = bundledDirectory
        self.userDirectory = userDirectory
        self.paths = paths
        self.configuration = configuration
        self.store = store
        self.bridge = bridge
        self.consent = consent
        self.options = options
        self.hostVersion = hostVersion
        self.settings = settings
        self.pluginSettings = pluginSettings
        loadInitialSlots()
        if !legacyManifests.isEmpty {
            applyLegacyManifests(legacyManifests)
        }
    }

    // MARK: - Public observation

    /// Providers for every runnable plugin and legacy command shim. Disabled,
    /// invalid, incompatible and pinned-out plugins are omitted.
    public var providers: [any PaletteProvider] {
        lock.lock()
        let snapshot = slots.values.sorted { $0.id < $1.id }
        let legacy = legacySlots.values.sorted { $0.manifest.id < $1.manifest.id }
        lock.unlock()

        var result: [any PaletteProvider] = []
        for slot in snapshot {
            guard let manifest = slot.manifest,
                  !slot.disabled,
                  slot.pinProblem == nil,
                  let runtime = slot.runtime else { continue }
            switch slot.status {
            case .invalid, .incompatible, .disabled:
                continue
            case .notStarted, .ready, .degraded, .failed:
                break
            }
            result.append(PluginProvider(manifest: manifest, runtime: runtime, host: self))
        }
        result.append(contentsOf: legacy.map { $0.shim })
        return result
    }

    /// The loaded manifest for a discovered plugin, when valid.
    public func manifest(for id: String) -> PluginManifest? {
        lock.lock()
        defer { lock.unlock() }
        return slots[id]?.manifest
    }

    public func pluginInfos() -> [PluginInfo] {
        lock.lock()
        let snapshot = slots.values.sorted { $0.id < $1.id }
        lock.unlock()
        return snapshot.map { slot in
            let manifest = slot.manifest
            return PluginInfo(
                id: slot.id,
                name: manifest?.name ?? slot.id,
                version: manifest?.version,
                isBundled: slot.isBundled,
                directory: slot.directory,
                triggers: manifest?.triggers.map(\.trigger) ?? [],
                capabilities: manifest?.capabilities ?? [],
                permissions: manifest?.permissions ?? [],
                status: slot.status,
                diagnostics: slot.diagnostics.map(\.rendered),
                priority: manifest?.priority ?? 0
            )
        }
    }

    public var diagnostics: [Diagnostic] {
        lock.lock()
        defer { lock.unlock() }
        return hostDiagnostics
    }

    public func status(for id: String) -> PluginStatus {
        lock.lock()
        defer { lock.unlock() }
        return slots[id]?.status ?? .notStarted
    }

    /// Best-effort synchronous state: true between handshake and stop. Use
    /// `isProcessRunning(id:)` when the exact OS process state matters.
    public func isRunning(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let slot = slots[id], slot.runtime != nil, !slot.disabled else { return false }
        switch slot.status {
        case .ready, .degraded: return true
        case .notStarted, .invalid, .incompatible, .disabled, .failed: return false
        }
    }

    /// Async version of `isRunning(id:)`.
    public func isProcessRunning(id: String) async -> Bool {
        let (runtime, shim) = withLock { (slots[id]?.runtime, legacySlots[id]?.shim) }
        if let runtime { return await runtime.isRunning() }
        if let shim { return await shim.isRunning() }
        return false
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Legacy shim registry

    /// Registers/replaces legacy `provider.toml` command providers. Unchanged
    /// shims and their processes are reused.
    public func applyLegacyManifests(_ manifests: [ProviderManifest]) {
        let commandManifests = manifests.filter { !$0.command.isEmpty }
        var toShutdown: [LegacyProviderShim] = []
        lock.lock()
        let newIDs = Set(commandManifests.map(\.id))
        for (id, slot) in legacySlots where !newIDs.contains(id) {
            toShutdown.append(slot.shim)
            legacySlots.removeValue(forKey: id)
        }
        for manifest in commandManifests {
            if let existing = legacySlots[manifest.id], existing.manifest == manifest {
                continue
            }
            if let old = legacySlots[manifest.id] {
                toShutdown.append(old.shim)
            }
            let shim = LegacyProviderShim(manifest: manifest, bridge: bridge, paths: paths)
            legacySlots[manifest.id] = LegacySlot(manifest: manifest, shim: shim)
        }
        lock.unlock()
        for shim in toShutdown {
            Task { await shim.shutdown() }
        }
    }

    // MARK: - Lifecycle

    public func refreshManifests() async -> PluginRefreshResult {
        let bundled = bundledDirectory
        let user = userDirectory
        let discovery = await Task.detached(priority: .userInitiated) {
            Self.discover(bundledDirectory: bundled, userDirectory: user)
        }.value
        let discovered = discovery.entries
        let outcome = withLock { () -> (
            changed: Bool,
            addedDiagnostics: [Diagnostic],
            toShutdown: [PluginRuntime],
            reloads: [(PluginRuntime, PluginManifest, PluginReloadReason)]
        ) in
        var changed = false
        var addedDiagnostics: [Diagnostic] = []
        var toShutdown: [PluginRuntime] = []
        var reloads: [(PluginRuntime, PluginManifest, PluginReloadReason)] = []

        let discoveredIDs = Set(discovered.map(\.id))
        for (id, slot) in slots where !discoveredIDs.contains(id) {
            if let runtime = slot.runtime { toShutdown.append(runtime) }
            slots.removeValue(forKey: id)
            changed = true
        }
        for entry in discovered {
            let old = slots[entry.id]
            let oldDescriptor = old?.manifest.map(PluginDescriptorFactory.descriptor(for:))
            let newManifest = entry.result.manifest
            let oldManifest = old?.manifest
            let validationDiagnostics = entry.result.diagnostics
            for diagnostic in validationDiagnostics {
                if recordDiagnosticLocked(validationDiagnostic(diagnostic)) {
                    addedDiagnostics.append(validationDiagnostic(diagnostic))
                }
            }
            if let old {
                if newManifest == nil {
                    if let runtime = old.runtime { toShutdown.append(runtime) }
                    old.runtime = nil
                    old.runtimeToken = nil
                    old.manifest = nil
                    old.diagnostics = validationDiagnostics
                    old.disabled = configuration.disabled.contains(entry.id)
                    old.pinProblem = nil
                    old.status = .invalid(validationDiagnostics.first?.rendered ?? "invalid manifest")
                    changed = true
                    continue
                }
                let manifest = newManifest!
                let restartNeeded = oldManifest == nil
                    || oldManifest!.entry != manifest.entry
                    || oldManifest!.version != manifest.version
                    || old.directory != entry.directory
                    || old.isBundled != entry.isBundled
                let pinProblem = pinProblemLocked(for: manifest)
                let disabled = configuration.disabled.contains(entry.id)
                let oldProvider = oldManifest != nil
                    && !old.disabled
                    && old.pinProblem == nil
                    && old.runtime != nil
                    && old.status.isUsable != false
                if restartNeeded {
                    if let runtime = old.runtime { toShutdown.append(runtime) }
                    old.runtime = nil
                    old.runtimeToken = nil
                    old.manifest = manifest
                    old.directory = entry.directory
                    old.isBundled = entry.isBundled
                    old.diagnostics = validationDiagnostics
                    old.disabled = disabled
                    old.pinProblem = pinProblem
                    if disabled {
                        old.status = .disabled
                    } else if let pinProblem {
                        old.status = .invalid(pinProblem)
                        let diagnostic = Diagnostic(.error, "Plugin '\(entry.id)': \(pinProblem)", source: "plugins")
                        if recordDiagnosticLocked(diagnostic) { addedDiagnostics.append(diagnostic) }
                    } else {
                        let (runtime, token) = makeRuntime(for: manifest)
                        old.runtime = runtime
                        old.runtimeToken = token
                        old.status = .notStarted
                    }
                    changed = true
                } else {
                    let manifestChanged = oldManifest != manifest
                    let descriptorChanged = oldDescriptor != PluginDescriptorFactory.descriptor(for: manifest)
                    old.manifest = manifest
                    old.diagnostics = validationDiagnostics
                    old.disabled = disabled
                    old.pinProblem = pinProblem
                    if disabled {
                        if let runtime = old.runtime { toShutdown.append(runtime) }
                        old.runtime = nil
                        old.runtimeToken = nil
                        old.status = .disabled
                        changed = true
                    } else if let pinProblem {
                        if let runtime = old.runtime { toShutdown.append(runtime) }
                        old.runtime = nil
                        old.runtimeToken = nil
                        old.status = .invalid(pinProblem)
                        let diagnostic = Diagnostic(.error, "Plugin '\(entry.id)': \(pinProblem)", source: "plugins")
                        if recordDiagnosticLocked(diagnostic) { addedDiagnostics.append(diagnostic) }
                        changed = true
                    } else if let runtime = old.runtime {
                        if manifestChanged {
                            reloads.append((runtime, manifest, .config))
                        }
                        if descriptorChanged || !oldProvider { changed = true }
                    } else {
                        let (runtime, token) = makeRuntime(for: manifest)
                        old.runtime = runtime
                        old.runtimeToken = token
                        old.status = .notStarted
                        changed = true
                    }
                }
            } else {
                if let manifest = newManifest {
                    let pinProblem = pinProblemLocked(for: manifest)
                    let disabled = configuration.disabled.contains(entry.id)
                    let slot = Slot(
                        id: entry.id,
                        directory: entry.directory,
                        isBundled: entry.isBundled,
                        manifest: manifest,
                        status: .notStarted,
                        diagnostics: validationDiagnostics
                    )
                    slot.disabled = disabled
                    slot.pinProblem = pinProblem
                    if disabled {
                        slot.status = .disabled
                    } else if let pinProblem {
                        slot.status = .invalid(pinProblem)
                        let diagnostic = Diagnostic(.error, "Plugin '\(entry.id)': \(pinProblem)", source: "plugins")
                        if recordDiagnosticLocked(diagnostic) { addedDiagnostics.append(diagnostic) }
                    } else {
                        let (runtime, token) = makeRuntime(for: manifest)
                        slot.runtime = runtime
                        slot.runtimeToken = token
                    }
                    slots[entry.id] = slot
                } else {
                    let slot = Slot(
                        id: entry.id,
                        directory: entry.directory,
                        isBundled: entry.isBundled,
                        manifest: nil,
                        status: .invalid(validationDiagnostics.first?.rendered ?? "invalid manifest"),
                        diagnostics: validationDiagnostics
                    )
                    slot.disabled = configuration.disabled.contains(entry.id)
                    slots[entry.id] = slot
                }
                changed = true
            }
        }
        for diagnostic in discoveryOverrideDiagnostics(discovery.overriddenBundledIDs) {
            if recordDiagnosticLocked(diagnostic) { addedDiagnostics.append(diagnostic) }
        }
        scheduleStatusChangedNotificationLocked()
        return (
            changed: changed,
            addedDiagnostics: addedDiagnostics,
            toShutdown: toShutdown,
            reloads: reloads
        )
        }

        for runtime in outcome.toShutdown {
            await runtime.shutdown()
        }
        for (runtime, manifest, reason) in outcome.reloads {
            await runtime.updateManifest(manifest, reloadReason: reason)
        }
        return PluginRefreshResult(providersChanged: outcome.changed, diagnostics: outcome.addedDiagnostics)
    }

    /// Calls a capability operation on a discovered plugin, e.g.
    /// `host.capabilityRequest(pluginID: "github", method: "codehost.repositories")`.
    public func capabilityRequest(
        pluginID: String,
        method: String,
        params: JSONValue? = nil
    ) async throws -> JSONValue {
        let runtime = withLock { slots[pluginID]?.runtime }
        guard let runtime else {
            throw ProviderError.failed("Plugin '\(pluginID)' is not available")
        }
        return try await runtime.capabilityRequest(method: method, params: params)
    }

    /// Applies `[plugins]` config changes and refreshed plugin settings.
    /// Disabled/pinned plugins stop; running plugins receive the latest
    /// settings followed by a `reload` request with reason `settings`.
    @discardableResult
    public func updateConfiguration(
        _ configuration: PluginConfiguration,
        settings: [String: JSONValue]? = nil,
        pluginSettings: [String: [String: JSONValue]]? = nil
    ) -> Bool {
        var changed = false
        var statusChanged = false
        var toShutdown: [PluginRuntime] = []
        var toReload: [(PluginRuntime, [String: JSONValue])] = []
        lock.lock()
        self.configuration = configuration
        if let settings { self.settings = settings }
        if let pluginSettings { self.pluginSettings = pluginSettings }
        for slot in slots.values {
            guard let manifest = slot.manifest else {
                let disabled = configuration.disabled.contains(slot.id)
                if slot.disabled != disabled {
                    slot.disabled = disabled
                    changed = true
                }
                continue
            }
            let oldStatus = slot.status
            let disabled = configuration.disabled.contains(slot.id)
            let pinProblem = pinProblemLocked(for: manifest)
            let wasUsable = slot.runtime != nil && !slot.disabled && slot.pinProblem == nil
            slot.disabled = disabled
            slot.pinProblem = pinProblem
            if disabled {
                if let runtime = slot.runtime {
                    toShutdown.append(runtime)
                    slot.runtime = nil
                    slot.runtimeToken = nil
                }
                slot.status = .disabled
                if wasUsable { changed = true }
            } else if let pinProblem {
                if let runtime = slot.runtime {
                    toShutdown.append(runtime)
                    slot.runtime = nil
                    slot.runtimeToken = nil
                }
                slot.status = .invalid(pinProblem)
                recordDiagnosticLocked(Diagnostic(.error, "Plugin '\(slot.id)': \(pinProblem)", source: "plugins"))
                if wasUsable { changed = true }
            } else if slot.runtime == nil {
                let (runtime, token) = makeRuntime(for: manifest)
                slot.runtime = runtime
                slot.runtimeToken = token
                slot.status = .notStarted
                changed = true
            } else if let runtime = slot.runtime {
                toReload.append((runtime, effectiveSettingsLocked(for: manifest)))
            }
            if slot.status != oldStatus {
                statusChanged = true
            }
        }
        if changed || statusChanged {
            scheduleStatusChangedNotificationLocked()
        }
        lock.unlock()
        for runtime in toShutdown {
            trackBackground { await runtime.shutdown() }
        }
        for (runtime, effective) in toReload {
            trackBackground {
                await runtime.updateSettings(effective)
                await runtime.reload(reason: .settings)
            }
        }
        return changed
    }

    private func trackBackground(_ operation: @escaping @Sendable () async -> Void) {
        lock.lock()
        if shuttingDown {
            lock.unlock()
            return
        }
        let id = UUID()
        backgroundTasks[id] = Task { [weak self] in
            await operation()
            self?.finishBackground(id)
        }
        lock.unlock()
    }

    private func finishBackground(_ id: UUID) {
        _ = withLock { backgroundTasks.removeValue(forKey: id) }
    }

    /// Awaits shutdown/reload work started by configuration updates. Tests use
    /// this to observe the result deterministically.
    public func waitForBackgroundTasks() async {
        while true {
            let tasks = withLock { () -> [Task<Void, Never>] in
                let current = Array(backgroundTasks.values)
                backgroundTasks.removeAll()
                return current
            }
            if tasks.isEmpty { return }
            for task in tasks { await task.value }
        }
    }

    public func reloadPlugin(id: String, reason: PluginReloadReason) async {
        let runtime = withLock { slots[id]?.runtime }
        await runtime?.reload(reason: reason)
    }

    public func reloadAll(reason: PluginReloadReason) async {
        let runtimes = withLock { slots.values.compactMap(\.runtime) }
        for runtime in runtimes {
            await runtime.reload(reason: reason)
        }
    }

    public func shutdownAll() async {
        let (runtimes, shims) = withLock {
            shuttingDown = true
            return (slots.values.compactMap(\.runtime), legacySlots.values.map(\.shim))
        }
        for runtime in runtimes {
            await runtime.shutdown()
        }
        for shim in shims {
            await shim.shutdown()
        }
        withLock {
            var statusChanged = false
            for slot in slots.values where slot.manifest != nil && slot.pinProblem == nil && !slot.disabled {
                if slot.status != .notStarted {
                    slot.status = .notStarted
                    statusChanged = true
                }
            }
            if statusChanged {
                scheduleStatusChangedNotificationLocked()
            }
        }
    }

    // MARK: - Internals

    private func loadInitialSlots() {
        let discovery = Self.discover(bundledDirectory: bundledDirectory, userDirectory: userDirectory)
        let discovered = discovery.entries
        let validation = discovered.flatMap { entry in
            entry.result.diagnostics.map(validationDiagnostic)
        }
        let overrides = discoveryOverrideDiagnostics(discovery.overriddenBundledIDs)
        lock.lock()
        for diagnostic in validation + overrides {
            _ = recordDiagnosticLocked(diagnostic)
        }
        for entry in discovered {
            if let manifest = entry.result.manifest {
                let slot = Slot(
                    id: entry.id,
                    directory: entry.directory,
                    isBundled: entry.isBundled,
                    manifest: manifest,
                    status: .notStarted,
                    diagnostics: entry.result.diagnostics
                )
                let disabled = configuration.disabled.contains(entry.id)
                let pinProblem = pinProblemLocked(for: manifest)
                slot.disabled = disabled
                slot.pinProblem = pinProblem
                if disabled {
                    slot.status = .disabled
                } else if let pinProblem {
                    slot.status = .invalid(pinProblem)
                    _ = recordDiagnosticLocked(Diagnostic(.error, "Plugin '\(entry.id)': \(pinProblem)", source: "plugins"))
                } else {
                    let (runtime, token) = makeRuntime(for: manifest)
                    slot.runtime = runtime
                    slot.runtimeToken = token
                }
                slots[entry.id] = slot
            } else {
                let slot = Slot(
                    id: entry.id,
                    directory: entry.directory,
                    isBundled: entry.isBundled,
                    manifest: nil,
                    status: .invalid(entry.result.diagnostics.first?.rendered ?? "invalid manifest"),
                    diagnostics: entry.result.diagnostics
                )
                slot.disabled = configuration.disabled.contains(entry.id)
                slots[entry.id] = slot
            }
        }
        lock.unlock()
    }

    private static func discover(bundledDirectory: URL?, userDirectory: URL) -> DiscoveryResult {
        var byID: [String: Discovered] = [:]
        var bundledIDs = Set<String>()
        for discovered in scan(directory: bundledDirectory, isBundled: true) {
            byID[discovered.id] = discovered
            bundledIDs.insert(discovered.id)
        }
        var overridden: [String] = []
        for discovered in scan(directory: userDirectory, isBundled: false) {
            if bundledIDs.contains(discovered.id) {
                overridden.append(discovered.id)
            }
            byID[discovered.id] = discovered
        }
        return DiscoveryResult(
            entries: byID.values.sorted { $0.id < $1.id },
            overriddenBundledIDs: overridden.sorted()
        )
    }

    private static func scan(directory: URL?, isBundled: Bool) -> [Discovered] {
        guard let directory else { return [] }
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var results: [Discovered] = []
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            // `fileExists(isDirectory:)` follows symlinks, so `plugins link`
            // entries for local development are discovered like real folders.
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: entry.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let result = PluginManifestLoader.load(fromDirectory: entry, isBundled: isBundled)
            results.append(Discovered(
                id: entry.lastPathComponent,
                directory: entry,
                isBundled: isBundled,
                result: result
            ))
        }
        return results
    }

    private func discoveryOverrideDiagnostics(_ overriddenIDs: [String]) -> [Diagnostic] {
        overriddenIDs.map {
            Diagnostic(.info, "User plugin '\($0)' overrides the bundled version.", source: "plugins")
        }
    }

    private func validationDiagnostic(_ diagnostic: PluginDiagnostic) -> Diagnostic {
        let level: DiagnosticLevel
        switch diagnostic.level {
        case .warning: level = .warning
        case .error: level = .error
        }
        let prefix = diagnostic.source.isEmpty ? "" : "Plugin '\(diagnostic.source)': "
        return Diagnostic(level, prefix + diagnostic.rendered, source: "plugins")
    }

    private func pinProblemLocked(for manifest: PluginManifest) -> String? {
        guard let rawRange = configuration.pin[manifest.id.lowercased()] else { return nil }
        guard let range = PluginVersionRange(rawRange) else {
            return "invalid version pin '\(rawRange)'"
        }
        if !range.contains(manifest.version) {
            return "version \(manifest.version) is outside pinned range '\(rawRange)'"
        }
        return nil
    }

    private func effectiveSettingsLocked(for manifest: PluginManifest) -> [String: JSONValue] {
        var merged = settings
        for (key, value) in pluginSettings[manifest.id] ?? [:] {
            merged[key] = value
        }
        return merged
    }

    private func makeRuntime(for manifest: PluginManifest) -> (PluginRuntime, UUID) {
        let token = UUID()
        let id = manifest.id
        let runtime = PluginRuntime(
            manifest: manifest,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: consent,
            options: options,
            hostVersion: hostVersion,
            settings: effectiveSettingsLocked(for: manifest),
            onDiagnostic: { [weak self] diagnostic in
                self?.recordDiagnostic(diagnostic)
            },
            onStatusChange: { [weak self] status in
                self?.updateStatus(id: id, token: token, status: status)
            },
            onProviderUpdated: {
                NotificationCenter.default.post(name: PluginHost.providerUpdatedNotification, object: id)
            }
        )
        return (runtime, token)
    }

    private func updateStatus(id: String, token: UUID, status: PluginStatus) {
        lock.lock()
        defer { lock.unlock() }
        guard let slot = slots[id], slot.runtimeToken == token else { return }
        guard !slot.disabled, slot.pinProblem == nil else { return }
        if case .invalid = status { return }
        guard slot.status != status else { return }
        slot.status = status
        scheduleStatusChangedNotificationLocked()
    }

    /// Caller holds `lock`. Coalesces a burst of status transitions into one
    /// main-queue notification so Settings refreshes once without rebuilding.
    private func scheduleStatusChangedNotificationLocked() {
        guard !statusNotificationPending else { return }
        statusNotificationPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.statusNotificationPending = false
            self.lock.unlock()
            NotificationCenter.default.post(name: Self.statusChangedNotification, object: nil)
        }
    }

    private func recordDiagnostic(_ diagnostic: Diagnostic) {
        lock.lock()
        defer { lock.unlock() }
        _ = recordDiagnosticLocked(diagnostic)
    }

    @discardableResult
    private func recordDiagnosticLocked(_ diagnostic: Diagnostic) -> Bool {
        let key = "\(diagnostic.level.rawValue)|\(diagnostic.source ?? "")|\(diagnostic.message)"
        guard recordKeys.insert(key).inserted else { return false }
        recordKeyOrder.append(key)
        if recordKeyOrder.count > 256 {
            let evicted = recordKeyOrder.removeFirst()
            recordKeys.remove(evicted)
        }
        hostDiagnostics.append(diagnostic)
        if hostDiagnostics.count > 500 {
            hostDiagnostics.removeFirst(hostDiagnostics.count - 500)
        }
        switch diagnostic.level {
        case .error:
            Log.shared.error(diagnostic.message, source: diagnostic.source ?? "plugins")
        case .warning:
            Log.shared.warn(diagnostic.message, source: diagnostic.source ?? "plugins")
        case .info:
            break
        }
        return true
    }
}
