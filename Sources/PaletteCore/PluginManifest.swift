import Foundation
import TOMLKit

// MARK: - Diagnostics

public enum PluginDiagnosticLevel: String, Equatable, Sendable {
    case warning
    case error
}

public struct PluginDiagnostic: Equatable, Sendable, CustomStringConvertible {
    public var level: PluginDiagnosticLevel
    /// Plugin id or directory name the diagnostic belongs to.
    public var source: String
    public var field: String?
    public var message: String

    public init(level: PluginDiagnosticLevel, source: String, field: String? = nil, message: String) {
        self.level = level
        self.source = source
        self.field = field
        self.message = message
    }

    /// Single-line rendering, e.g. `error: capabilities[0]: unknown capability "x"`.
    public var rendered: String {
        var parts: [String] = [level.rawValue]
        if let field, !field.isEmpty {
            parts.append(field)
        }
        parts.append(message)
        return parts.joined(separator: ": ")
    }

    public var description: String { rendered }
}

// MARK: - Supported capabilities and permissions

public enum PluginCapabilities {
    /// Command plugins declare their own triggers (e.g. `uuid`, `hash`) and
    /// answer `search`/`invoke`; they have no kernel-owned generic trigger and
    /// are not selectable in `[capabilities]`.
    public static let command = "command"

    /// RFC §2/§4: the capability names the kernel understands.
    public static let supported: Set<String> = [
        "passwords", "codehost", "clipboard", "appindex",
        "files", "snippets", "capture", "theme", command,
    ]

    public static let all: [String] = [
        "passwords", "codehost", "clipboard", "appindex",
        "files", "snippets", "capture", "theme", command,
    ]

    /// Capabilities an implementation can be chosen for in `[capabilities]`,
    /// i.e. those with a kernel-owned generic trigger.
    public static let selectable: Set<String> = supported.subtracting([command])
}

public enum PluginPermissions {
    public static let base: Set<String> = [
        "clipboard", "notify", "terminal", "network", "files.read", "files.write",
    ]

    public static let secretPrefix = "secret."
    public static let keyPattern = "^[a-z0-9._-]+$"

    /// Base permissions plus `secret.<key>` with `key` matching `^[a-z0-9._-]+$`.
    public static func isValid(_ permission: String) -> Bool {
        if base.contains(permission) { return true }
        guard permission.hasPrefix(secretPrefix) else { return false }
        let key = String(permission.dropFirst(secretPrefix.count))
        return matchesFullPattern(key, pattern: keyPattern)
    }
}

/// Kernel generic trigger per capability (RFC §4–§6). A plugin may also keep
/// its own trigger alongside it; the generic word stays the same when the
/// selected implementation changes.
public enum CapabilityTriggers {
    public static let generic: [String: String] = [
        "passwords": "pw",
        "codehost": "code",
        "clipboard": "clip",
        "appindex": "apps",
        "files": "files",
        "snippets": "snip",
        "capture": "cap",
        "theme": "theme",
    ]

    /// Stable display order for Settings and diagnostics: selectable
    /// capabilities only. `command` has no generic trigger and is omitted.
    public static let order: [String] = PluginCapabilities.all.filter { generic[$0] != nil }

    /// Kernel-implemented providers that currently serve a colliding generic
    /// trigger until a plugin implementation is chosen.
    public static let kernelProviderIDs: [String: String] = [
        "clipboard": "clip",
        "appindex": "apps",
    ]

    public static func trigger(for capability: String) -> String? {
        generic[capability.lowercased()]
    }

    public static func capability(forTrigger trigger: String) -> String? {
        let key = trigger.lowercased()
        return generic.first { $0.value == key }?.key
    }
}

/// One installed plugin implementation, as far as capability selection needs.
public struct CapabilityCandidate: Equatable, Sendable {
    public var id: String
    public var priority: Int
    public var capabilities: [String]

    public init(id: String, priority: Int = 0, capabilities: [String]) {
        self.id = id
        self.priority = priority
        self.capabilities = capabilities
    }
}

public struct CapabilityResolution: Equatable, Sendable {
    public var capability: String
    public var trigger: String
    public var effectivePluginID: String?
    public var effectiveProviderID: String?
    public var nativeProviderID: String?
    public var explicitSelection: String?
    /// Predicate after the plugin id, e.g. `is disabled`, `is not installed`.
    public var unavailableReason: String?
    /// Visible fallback message, e.g. `sh.1password is disabled — using bitwarden`.
    public var notice: String?

    public init(
        capability: String,
        trigger: String,
        effectivePluginID: String? = nil,
        effectiveProviderID: String? = nil,
        nativeProviderID: String? = nil,
        explicitSelection: String? = nil,
        unavailableReason: String? = nil,
        notice: String? = nil
    ) {
        self.capability = capability
        self.trigger = trigger
        self.effectivePluginID = effectivePluginID
        self.effectiveProviderID = effectiveProviderID
        self.nativeProviderID = nativeProviderID
        self.explicitSelection = explicitSelection
        self.unavailableReason = unavailableReason
        self.notice = notice
    }

    public var isPlaceholder: Bool { effectiveProviderID == nil }
}

public enum CapabilitySelector {
    /// Prefer (trigger, then capability) wins, then higher priority, then the
    /// lexicographically smaller id. With `capability` set, only candidates
    /// that declare it are returned.
    public static func ranked(
        _ candidates: [CapabilityCandidate],
        capability: String? = nil,
        trigger: String,
        prefer: [String: String]
    ) -> [CapabilityCandidate] {
        let pool: [CapabilityCandidate]
        if let capability {
            let key = capability.lowercased()
            pool = candidates.filter { candidate in
                candidate.capabilities.contains { $0.lowercased() == key }
            }
        } else {
            pool = candidates
        }
        let preferByKey = Dictionary(
            prefer.map { ($0.key.lowercased(), $0.value.lowercased()) },
            uniquingKeysWith: { first, _ in first }
        )
        func rank(_ candidate: CapabilityCandidate) -> Int {
            let id = candidate.id.lowercased()
            if let triggerPreferred = preferByKey[trigger.lowercased()], triggerPreferred == id {
                return 0
            }
            for capability in candidate.capabilities {
                if let capabilityPreferred = preferByKey[capability.lowercased()], capabilityPreferred == id {
                    return 1
                }
            }
            return 2
        }
        return pool.sorted { lhs, rhs in
            let leftRank = rank(lhs)
            let rightRank = rank(rhs)
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }
    }

    public static func resolve(
        capability: String,
        trigger: String? = nil,
        candidates: [CapabilityCandidate],
        explicitSelection: String?,
        prefer: [String: String] = [:],
        knownPluginIDs: Set<String> = [],
        pluginProblems: [String: String] = [:],
        nativeProviderID: String? = nil
    ) -> CapabilityResolution {
        let triggerWord = trigger ?? CapabilityTriggers.trigger(for: capability) ?? capability
        let known = Set(knownPluginIDs.map { $0.lowercased() })
        let problems = Dictionary(
            pluginProblems.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        var resolution = CapabilityResolution(
            capability: capability,
            trigger: triggerWord,
            nativeProviderID: nativeProviderID
        )
        let ranked = ranked(candidates, capability: capability, trigger: triggerWord, prefer: prefer)
        let explicit = explicitSelection?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        if !explicit.isEmpty {
            resolution.explicitSelection = explicit
            if let match = ranked.first(where: { $0.id.lowercased() == explicit }) {
                resolution.effectivePluginID = match.id
                resolution.effectiveProviderID = match.id
                return resolution
            }
            let reason: String
            if let problem = problems[explicit] {
                let lowered = problem.lowercased()
                reason = (lowered == "disabled" || lowered.hasPrefix("is "))
                    ? (lowered == "disabled" ? "is disabled" : problem)
                    : "is \(problem)"
            } else if known.contains(explicit) {
                reason = "does not implement \(capability)"
            } else {
                reason = "is not installed"
            }
            resolution.unavailableReason = reason
            if let next = ranked.first {
                resolution.effectivePluginID = next.id
                resolution.effectiveProviderID = next.id
                resolution.notice = "\(explicit) \(reason) — using \(next.id)"
            } else if let nativeProviderID {
                resolution.effectiveProviderID = nativeProviderID
                resolution.notice = "\(explicit) \(reason) — using built-in \(nativeProviderID)"
            }
            return resolution
        }

        if let first = ranked.first {
            resolution.effectivePluginID = first.id
            resolution.effectiveProviderID = first.id
        } else if let nativeProviderID {
            resolution.effectiveProviderID = nativeProviderID
        }
        return resolution
    }
}

// MARK: - Manifest model

public struct PluginTrigger: Equatable, Sendable {
    public var trigger: String
    public var capability: String
    public var label: String?
    /// Short rail/strip label; falls back to `label` then the plugin name.
    public var shortName: String?
    /// Rail icon, e.g. an SF Symbol name or `symbol:key.fill`.
    public var icon: String?

    public init(
        trigger: String,
        capability: String,
        label: String? = nil,
        shortName: String? = nil,
        icon: String? = nil
    ) {
        self.trigger = trigger
        self.capability = capability
        self.label = label
        self.shortName = shortName
        self.icon = icon
    }

    /// Normalized descriptor icon (`symbol:key.fill`) when one is declared.
    public var descriptorIcon: String? {
        guard let icon, !icon.isEmpty else { return nil }
        if icon.hasPrefix("symbol:") || icon.hasPrefix("file:") || icon.hasPrefix("http") {
            return icon
        }
        return "symbol:\(icon)"
    }
}

public struct PluginRequires: Equatable, Sendable {
    public var platform: String?
    public var tools: [String]
    public var plugins: [String]

    public init(platform: String? = nil, tools: [String] = [], plugins: [String] = []) {
        self.platform = platform
        self.tools = tools
        self.plugins = plugins
    }
}

public struct PluginSettingDefinition: Equatable, Sendable {
    public var name: String
    public var type: String
    public var title: String?
    public var description: String?
    public var defaultValue: JSONValue?
    public var enumValues: [JSONValue]?

    public init(
        name: String,
        type: String,
        title: String? = nil,
        description: String? = nil,
        defaultValue: JSONValue? = nil,
        enumValues: [JSONValue]? = nil
    ) {
        self.name = name
        self.type = type
        self.title = title
        self.description = description
        self.defaultValue = defaultValue
        self.enumValues = enumValues
    }
}

public struct PluginManifest: Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var protocolVersion: Int
    public var entry: [String]
    public var capabilities: [String]
    public var triggers: [PluginTrigger]
    public var permissions: [String]
    public var requires: PluginRequires?
    public var settingsSchema: [String: PluginSettingDefinition]
    public var env: [String: String]
    public var priority: Int
    /// Rail group order when the plugin declares more than one trigger.
    public var groupOrder: Int
    public var directoryURL: URL
    public var isBundled: Bool

    public static let supportedCapabilities: Set<String> = PluginCapabilities.supported

    public init(
        id: String,
        name: String,
        version: String,
        protocolVersion: Int = 1,
        entry: [String],
        capabilities: [String],
        triggers: [PluginTrigger] = [],
        permissions: [String] = [],
        requires: PluginRequires? = nil,
        settingsSchema: [String: PluginSettingDefinition] = [:],
        env: [String: String] = [:],
        priority: Int = 0,
        groupOrder: Int = 0,
        directoryURL: URL = URL(fileURLWithPath: ".", isDirectory: true),
        isBundled: Bool = false
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.protocolVersion = protocolVersion
        self.entry = entry
        self.capabilities = capabilities
        self.triggers = triggers
        self.permissions = permissions
        self.requires = requires
        self.settingsSchema = settingsSchema
        self.env = env
        self.priority = priority
        self.groupOrder = groupOrder
        self.directoryURL = directoryURL
        self.isBundled = isBundled
    }

    public static func isValidPermission(_ permission: String) -> Bool {
        PluginPermissions.isValid(permission)
    }

    /// Returns the capability a trigger routes to when that capability is declared.
    public func capability(forTrigger trigger: String) -> String? {
        guard let match = triggers.first(where: { $0.trigger == trigger }) else { return nil }
        return capabilities.contains(match.capability) ? match.capability : nil
    }

    /// The first entry element resolved against `directoryURL`, only when it
    /// stays inside the plugin directory (no `..`, absolute escape or symlink
    /// pointing elsewhere).
    public var resolvedEntryURL: URL? {
        guard let first = entry.first else { return nil }
        let resolved = pluginResolvedEntryPath(first, in: directoryURL)
        return pluginEntryIsContained(resolved, in: directoryURL) ? resolved : nil
    }

    /// Entry argv with the first element resolved to an absolute path inside
    /// the plugin directory.
    public func resolvedEntryArguments() -> [String] {
        guard let resolved = resolvedEntryURL else { return [] }
        var args = entry
        args[0] = resolved.path
        return args
    }
}

// MARK: - Loader

public struct PluginManifestLoadResult: Equatable, Sendable {
    public var manifest: PluginManifest?
    public var diagnostics: [PluginDiagnostic]

    public init(manifest: PluginManifest?, diagnostics: [PluginDiagnostic]) {
        self.manifest = manifest
        self.diagnostics = diagnostics
    }

    public var hasErrors: Bool {
        diagnostics.contains { $0.level == .error }
    }

    public var isValid: Bool {
        manifest != nil && !hasErrors
    }
}

public enum PluginManifestLoader {
    public static let manifestFileName = "plugin.toml"

    /// Loads and validates `<dir>/plugin.toml`. Any error diagnostic yields
    /// `manifest == nil`; warnings alone still return the manifest.
    ///
    /// Duplicate capabilities and duplicate permissions are warnings; duplicate
    /// triggers and multiple triggers on one capability are allowed; unique
    /// triggers and declared capabilities are checked.
    public static func load(fromDirectory dir: URL, isBundled: Bool = false) -> PluginManifestLoadResult {
        let source = dir.lastPathComponent.isEmpty ? dir.path : dir.lastPathComponent
        let manifestURL = dir.appendingPathComponent(manifestFileName)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: manifestURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return PluginManifestLoadResult(
                manifest: nil,
                diagnostics: [PluginDiagnostic(level: .error, source: source, field: manifestFileName, message: "missing \(manifestFileName) in \(dir.path)")]
            )
        }
        guard let data = try? Data(contentsOf: manifestURL), let text = String(data: data, encoding: .utf8) else {
            return PluginManifestLoadResult(
                manifest: nil,
                diagnostics: [PluginDiagnostic(level: .error, source: source, field: manifestFileName, message: "could not read \(manifestURL.path)")]
            )
        }
        let table: TOMLTable
        do {
            table = try TOMLTable(string: text)
        } catch let error as TOMLParseError {
            let line = error.source.begin.line
            let column = error.source.begin.column
            return PluginManifestLoadResult(
                manifest: nil,
                diagnostics: [PluginDiagnostic(level: .error, source: source, field: manifestFileName, message: "invalid TOML: \(error.description) (line \(line), column \(column))")]
            )
        } catch {
            return PluginManifestLoadResult(
                manifest: nil,
                diagnostics: [PluginDiagnostic(level: .error, source: source, field: manifestFileName, message: "invalid TOML: \(error.localizedDescription)")]
            )
        }
        return validate(table: table, directory: dir, source: source, isBundled: isBundled)
    }

    public static func validate(directory: URL) -> [PluginDiagnostic] {
        load(fromDirectory: directory).diagnostics
    }

    private static func validate(table: TOMLTable, directory dir: URL, source: String, isBundled: Bool) -> PluginManifestLoadResult {
        var diagnostics: [PluginDiagnostic] = []

        func warn(_ field: String?, _ message: String) {
            diagnostics.append(PluginDiagnostic(level: .warning, source: source, field: field, message: message))
        }

        func fail(_ field: String?, _ message: String) {
            diagnostics.append(PluginDiagnostic(level: .error, source: source, field: field, message: message))
        }

        let allowedRootKeys: Set<String> = [
            "id", "name", "version", "protocol", "entry", "capabilities",
            "triggers", "permissions", "requires", "settings", "env", "priority",
            "group_order",
        ]
        for key in table.keys.sorted() where !allowedRootKeys.contains(key) {
            warn(key, "unknown key \"\(key)\"")
        }

        // id
        var manifestID = ""
        if let raw = table["id"] {
            if let id = raw.string {
                manifestID = id
                if !matchesFullPattern(id, pattern: "^[a-z0-9][a-z0-9._-]*$") {
                    fail("id", "invalid plugin id \"\(id)\" (must match ^[a-z0-9][a-z0-9._-]*$)")
                }
                let directoryName = dir.lastPathComponent
                if id != directoryName {
                    fail("id", "plugin id \"\(id)\" must equal the directory name \"\(directoryName)\"")
                }
            } else {
                fail("id", "expected a string")
            }
        } else {
            fail("id", "missing required field")
        }

        // name
        var manifestName = ""
        if let raw = table["name"] {
            if let name = raw.string {
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fail("name", "must not be empty")
                } else {
                    manifestName = name
                }
            } else {
                fail("name", "expected a string")
            }
        } else {
            fail("name", "missing required field")
        }

        // version
        var manifestVersion = ""
        if let raw = table["version"] {
            if let version = raw.string {
                manifestVersion = version
                let semverPattern = "^\\d+\\.\\d+\\.\\d+(?:-[0-9A-Za-z.-]+)?(?:\\+[0-9A-Za-z.-]+)?$"
                if !matchesFullPattern(version, pattern: semverPattern) {
                    fail("version", "invalid version \"\(version)\" (expected semver like 1.2.0)")
                }
            } else {
                fail("version", "expected a string")
            }
        } else {
            fail("version", "missing required field")
        }

        // protocol
        var protocolVersion = 0
        if let raw = table["protocol"] {
            if let value = raw.int {
                protocolVersion = value
                if value != 1 {
                    fail("protocol", "unsupported protocol version \(value) (expected 1)")
                }
            } else {
                fail("protocol", "expected an integer")
            }
        } else {
            fail("protocol", "missing required field")
        }

        // entry
        var entry: [String] = []
        var entryFirstArgument: String?
        if let raw = table["entry"] {
            if let array = raw.array {
                let elements = Array(array)
                if elements.isEmpty {
                    fail("entry", "must not be empty")
                }
                for (index, element) in elements.enumerated() {
                    if let argument = element.string {
                        if argument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            fail("entry[\(index)]", "argument must not be empty")
                        }
                        entry.append(argument)
                        if index == 0 {
                            entryFirstArgument = argument
                        }
                    } else {
                        fail("entry[\(index)]", "expected a string")
                    }
                }
            } else {
                fail("entry", "expected an array of strings")
            }
        } else {
            fail("entry", "missing required field")
        }
        if let first = entryFirstArgument, !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let resolved = pluginResolvedEntryPath(first, in: dir)
            if !pluginEntryIsContained(resolved, in: dir) {
                fail("entry[0]", "entry executable must stay inside the plugin directory: \(first)")
            } else {
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory)
                if !exists {
                    fail("entry[0]", "entry executable not found: \(resolved.path)")
                } else if isDirectory.boolValue {
                    fail("entry[0]", "entry is not an executable file: \(resolved.path)")
                } else if !FileManager.default.isExecutableFile(atPath: resolved.path) {
                    fail("entry[0]", "entry is not executable: \(resolved.path)")
                }
            }
        }

        // capabilities
        var capabilities: [String] = []
        var declaredCapabilities: Set<String> = []
        if let raw = table["capabilities"] {
            if let array = raw.array {
                let elements = Array(array)
                if elements.isEmpty {
                    fail("capabilities", "must declare at least one capability")
                }
                for (index, element) in elements.enumerated() {
                    guard let capability = element.string else {
                        fail("capabilities[\(index)]", "expected a string")
                        continue
                    }
                    capabilities.append(capability)
                    if !PluginCapabilities.supported.contains(capability) {
                        fail("capabilities[\(index)]", "unknown capability \"\(capability)\"")
                    }
                    if declaredCapabilities.contains(capability) {
                        warn("capabilities[\(index)]", "duplicate capability \"\(capability)\"")
                    } else {
                        declaredCapabilities.insert(capability)
                    }
                }
            } else {
                fail("capabilities", "expected an array of strings")
            }
        } else {
            fail("capabilities", "missing required field")
        }

        // triggers
        var triggers: [PluginTrigger] = []
        var triggerNames: Set<String> = []
        let triggerNamePattern = "^[a-z0-9][a-z0-9._-]*$"
        let allowedTriggerKeys: Set<String> = ["trigger", "capability", "label", "short_name", "icon"]
        if let raw = table["triggers"] {
            if let array = raw.array {
                let elements = Array(array)
                if elements.isEmpty {
                    warn("triggers", "manifest declares no triggers; the plugin cannot be reached by prefix")
                }
                for (index, element) in elements.enumerated() {
                    guard let triggerTable = element.table else {
                        fail("triggers[\(index)]", "expected a table")
                        continue
                    }
                    for key in triggerTable.keys.sorted() where !allowedTriggerKeys.contains(key) {
                        warn("triggers[\(index)].\(key)", "unknown key \"\(key)\"")
                    }

                    var triggerName = ""
                    if let rawTrigger = triggerTable["trigger"] {
                        if let name = rawTrigger.string {
                            triggerName = name
                            if !matchesFullPattern(name, pattern: triggerNamePattern) {
                                fail("triggers[\(index)].trigger", "invalid trigger \"\(name)\" (must match \(triggerNamePattern))")
                            } else if triggerNames.contains(name) {
                                fail("triggers[\(index)].trigger", "duplicate trigger \"\(name)\"")
                            }
                            if !name.isEmpty {
                                triggerNames.insert(name)
                            }
                        } else {
                            fail("triggers[\(index)].trigger", "expected a string")
                        }
                    } else {
                        fail("triggers[\(index)].trigger", "missing required field")
                    }

                    var capabilityName = ""
                    if let rawCapability = triggerTable["capability"] {
                        if let name = rawCapability.string {
                            capabilityName = name
                            if !declaredCapabilities.contains(name) {
                                fail("triggers[\(index)].capability", "trigger references undeclared capability \"\(name)\"")
                            }
                        } else {
                            fail("triggers[\(index)].capability", "expected a string")
                        }
                    } else {
                        fail("triggers[\(index)].capability", "missing required field")
                    }

                    var label: String?
                    if let rawLabel = triggerTable["label"] {
                        if let value = rawLabel.string {
                            label = value
                        } else {
                            fail("triggers[\(index)].label", "expected a string")
                        }
                    }
                    var shortName: String?
                    if let rawShortName = triggerTable["short_name"] {
                        if let value = rawShortName.string {
                            shortName = value
                        } else {
                            fail("triggers[\(index)].short_name", "expected a string")
                        }
                    }
                    var triggerIcon: String?
                    if let rawIcon = triggerTable["icon"] {
                        if let value = rawIcon.string {
                            triggerIcon = value
                        } else {
                            fail("triggers[\(index)].icon", "expected a string")
                        }
                    }
                    triggers.append(PluginTrigger(
                        trigger: triggerName,
                        capability: capabilityName,
                        label: label,
                        shortName: shortName,
                        icon: triggerIcon
                    ))
                }
            } else {
                fail("triggers", "expected an array of tables")
            }
        } else {
            warn("triggers", "manifest declares no triggers; the plugin cannot be reached by prefix")
        }

        // permissions
        var permissions: [String] = []
        if let raw = table["permissions"] {
            if let array = raw.array {
                let elements = Array(array)
                var seen: Set<String> = []
                for (index, element) in elements.enumerated() {
                    guard let permission = element.string else {
                        fail("permissions[\(index)]", "expected a string")
                        continue
                    }
                    permissions.append(permission)
                    if !PluginPermissions.isValid(permission) {
                        fail("permissions[\(index)]", "unknown permission \"\(permission)\"")
                    }
                    if seen.contains(permission) {
                        warn("permissions[\(index)]", "duplicate permission \"\(permission)\"")
                    } else {
                        seen.insert(permission)
                    }
                }
            } else {
                fail("permissions", "expected an array of strings")
            }
        }

        // env
        var env: [String: String] = [:]
        let envNamePattern = "^[A-Za-z_][A-Za-z0-9_]*$"
        if let raw = table["env"] {
            if let envTable = raw.table {
                for name in envTable.keys.sorted() {
                    guard matchesFullPattern(name, pattern: envNamePattern) else {
                        fail("env.\(name)", "invalid environment variable name \"\(name)\"")
                        continue
                    }
                    guard let target = envTable[name]?.string else {
                        fail("env.\(name)", "expected a string mapping to secret.<key>")
                        continue
                    }
                    guard target.hasPrefix(PluginPermissions.secretPrefix), PluginPermissions.isValid(target) else {
                        fail("env.\(name)", "environment value \"\(target)\" must be secret.<key>")
                        continue
                    }
                    if !permissions.contains(target) {
                        fail("env.\(name)", "secret permission \"\(target)\" is not declared in permissions")
                    }
                    env[name] = target
                }
            } else {
                fail("env", "expected a table")
            }
        }

        // requires
        var requires: PluginRequires?
        if let raw = table["requires"] {
            if let requiresTable = raw.table {
                let allowedRequiresKeys: Set<String> = ["platform", "tool", "plugin"]
                for key in requiresTable.keys.sorted() where !allowedRequiresKeys.contains(key) {
                    warn("requires.\(key)", "unknown key \"\(key)\"")
                }
                var platform: String?
                if let rawPlatform = requiresTable["platform"] {
                    if let value = rawPlatform.string {
                        platform = value
                    } else {
                        fail("requires.platform", "expected a string")
                    }
                }
                func list(_ key: String, field: String) -> [String] {
                    guard let rawValue = requiresTable[key] else { return [] }
                    if let single = rawValue.string {
                        return [single]
                    }
                    if let array = rawValue.array {
                        var result: [String] = []
                        for (index, element) in Array(array).enumerated() {
                            if let value = element.string {
                                result.append(value)
                            } else {
                                fail("\(field)[\(index)]", "expected a string")
                            }
                        }
                        return result
                    }
                    fail(field, "expected a string or an array of strings")
                    return []
                }
                let tools = list("tool", field: "requires.tool")
                let plugins = list("plugin", field: "requires.plugin")
                requires = PluginRequires(platform: platform, tools: tools, plugins: plugins)
            } else {
                fail("requires", "expected a table")
            }
        }

        // settings
        var settingsSchema: [String: PluginSettingDefinition] = [:]
        if let raw = table["settings"] {
            if let settingsTable = raw.table {
                let allowedSettingsKeys: Set<String> = ["type", "properties"]
                for key in settingsTable.keys.sorted() where !allowedSettingsKeys.contains(key) {
                    warn("settings.\(key)", "unknown key \"\(key)\"")
                }
                if let rawType = settingsTable["type"] {
                    if let value = rawType.string {
                        if value != "object" {
                            fail("settings.type", "settings schema type must be \"object\"")
                        }
                    } else {
                        fail("settings.type", "expected a string")
                    }
                }
                if let rawProperties = settingsTable["properties"] {
                    if let propertiesTable = rawProperties.table {
                        let allowedPropertyKeys: Set<String> = ["type", "title", "description", "default", "enum"]
                        let allowedTypes = ["string", "integer", "number", "boolean"]
                        for name in propertiesTable.keys.sorted() {
                            let prefix = "settings.properties.\(name)"
                            guard let propertyTable = propertiesTable[name]?.table else {
                                fail(prefix, "expected a table")
                                continue
                            }
                            for key in propertyTable.keys.sorted() where !allowedPropertyKeys.contains(key) {
                                warn("\(prefix).\(key)", "unknown key \"\(key)\"")
                            }

                            var typeName = ""
                            var typeIsValid = false
                            if let rawPropertyType = propertyTable["type"] {
                                if let value = rawPropertyType.string {
                                    typeName = value
                                    if allowedTypes.contains(value) {
                                        typeIsValid = true
                                    } else {
                                        fail("\(prefix).type", "unsupported setting type \"\(value)\" (expected string, integer, number or boolean)")
                                    }
                                } else {
                                    fail("\(prefix).type", "expected a string")
                                }
                            } else {
                                fail("\(prefix).type", "missing required field")
                            }

                            var title: String?
                            if let rawTitle = propertyTable["title"] {
                                if let value = rawTitle.string {
                                    title = value
                                } else {
                                    fail("\(prefix).title", "expected a string")
                                }
                            }
                            var summary: String?
                            if let rawDescription = propertyTable["description"] {
                                if let value = rawDescription.string {
                                    summary = value
                                } else {
                                    fail("\(prefix).description", "expected a string")
                                }
                            }

                            var enumValues: [JSONValue]?
                            if let rawEnum = propertyTable["enum"] {
                                if let array = rawEnum.array {
                                    let elements = Array(array)
                                    if elements.isEmpty {
                                        fail("\(prefix).enum", "enum must not be empty")
                                    }
                                    var values: [JSONValue] = []
                                    for (index, element) in elements.enumerated() {
                                        if let value = element.string {
                                            if value.isEmpty {
                                                fail("\(prefix).enum[\(index)]", "enum value must not be empty")
                                            }
                                            values.append(.string(value))
                                        } else {
                                            fail("\(prefix).enum[\(index)]", "expected a string")
                                        }
                                    }
                                    enumValues = values
                                    if typeIsValid, typeName != "string" {
                                        fail("\(prefix).enum", "enum is only supported for string settings")
                                    }
                                } else {
                                    fail("\(prefix).enum", "expected an array of strings")
                                }
                            }

                            var defaultValue: JSONValue?
                            if let rawDefault = propertyTable["default"] {
                                if let converted = jsonValue(fromTOML: rawDefault) {
                                    defaultValue = converted
                                    if typeIsValid {
                                        var typeMatches = true
                                        switch typeName {
                                        case "string":
                                            if case .string = converted {} else { typeMatches = false }
                                        case "integer":
                                            if case .int = converted {} else { typeMatches = false }
                                        case "number":
                                            switch converted {
                                            case .int, .double: break
                                            default: typeMatches = false
                                            }
                                        case "boolean":
                                            if case .bool = converted {} else { typeMatches = false }
                                        default:
                                            break
                                        }
                                        if !typeMatches {
                                            fail("\(prefix).default", "default value does not match setting type \"\(typeName)\"")
                                        } else if typeName == "string",
                                                  case .string(let defaultValueString) = converted,
                                                  let enumStrings = enumValues?.compactMap({ $0.stringValue }),
                                                  !enumStrings.isEmpty,
                                                  !enumStrings.contains(defaultValueString) {
                                            fail("\(prefix).default", "default value \"\(defaultValueString)\" is not one of the enum values")
                                        }
                                    }
                                } else {
                                    fail("\(prefix).default", "default must be a string, integer, number, or boolean")
                                }
                            }

                            settingsSchema[name] = PluginSettingDefinition(
                                name: name,
                                type: typeName,
                                title: title,
                                description: summary,
                                defaultValue: defaultValue,
                                enumValues: enumValues
                            )
                        }
                    } else {
                        fail("settings.properties", "expected a table")
                    }
                }
            } else {
                fail("settings", "expected a table")
            }
        }

        // priority
        var priority = 0
        if let raw = table["priority"] {
            if let value = raw.int {
                priority = value
            } else {
                fail("priority", "expected an integer")
            }
        }

        // group_order
        var groupOrder = 0
        if let raw = table["group_order"] {
            if let value = raw.int {
                groupOrder = value
            } else {
                fail("group_order", "expected an integer")
            }
        }

        if diagnostics.contains(where: { $0.level == .error }) {
            return PluginManifestLoadResult(manifest: nil, diagnostics: diagnostics)
        }
        let manifest = PluginManifest(
            id: manifestID,
            name: manifestName,
            version: manifestVersion,
            protocolVersion: protocolVersion,
            entry: entry,
            capabilities: capabilities,
            triggers: triggers,
            permissions: permissions,
            requires: requires,
            settingsSchema: settingsSchema,
            env: env,
            priority: priority,
            groupOrder: groupOrder,
            directoryURL: dir,
            isBundled: isBundled
        )
        return PluginManifestLoadResult(manifest: manifest, diagnostics: diagnostics)
    }
}

// MARK: - Helpers

private func matchesFullPattern(_ value: String, pattern: String) -> Bool {
    guard let range = value.range(of: pattern, options: .regularExpression) else { return false }
    return range.lowerBound == value.startIndex && range.upperBound == value.endIndex
}

private func pluginResolvedEntryPath(_ path: String, in directory: URL) -> URL {
    if path.hasPrefix("/") {
        return URL(fileURLWithPath: path).standardizedFileURL
    }
    return URL(fileURLWithPath: path, relativeTo: directory.standardizedFileURL).standardizedFileURL
}

/// True when the standardized and symlink-resolved entry path stays inside the
/// plugin directory. A relative `..`, an absolute path elsewhere or a symlink
/// pointing out of the directory all fail.
private func pluginEntryIsContained(_ entry: URL, in directory: URL) -> Bool {
    let root = directory.standardizedFileURL.resolvingSymlinksInPath().path
    let rootPath = root.hasSuffix("/") ? String(root.dropLast()) : root
    guard !rootPath.isEmpty else { return false }
    let resolved = entry.standardizedFileURL.resolvingSymlinksInPath().path
    return resolved.hasPrefix(rootPath + "/")
}

private func jsonValue(fromTOML value: TOMLValueConvertible) -> JSONValue? {
    switch value.type {
    case .string: return value.string.map(JSONValue.string)
    case .int: return value.int.map(JSONValue.int)
    case .double: return value.double.map(JSONValue.double)
    case .bool: return value.bool.map(JSONValue.bool)
    default: return nil
    }
}
