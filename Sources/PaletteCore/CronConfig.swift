import Foundation
import TOMLKit

/// One unattended script from `~/.config/palette/cron.toml`.
public struct CronScript: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var command: String
    public var schedule: String
    public var shell: String
    public var cwd: String
    public var keep: Int
    public var enabled: Bool

    public init(
        id: String,
        name: String,
        command: String,
        schedule: String,
        shell: String,
        cwd: String = "",
        keep: Int = 5,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.schedule = schedule
        self.shell = shell
        self.cwd = cwd
        self.keep = keep
        self.enabled = enabled
    }

    public var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedID.isEmpty ? "Untitled script" : trimmedID
    }

    public var isEnabled: Bool { enabled && CronScriptValidator.issues(for: self).isEmpty }

    public static func uniqueID(for name: String, existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        var slug = ""
        var lastWasDash = true
        for character in name.lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
                lastWasDash = false
            } else if !lastWasDash {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        let base = slug.isEmpty ? "script" : slug
        if !taken.contains(base.lowercased()) { return base }
        var suffix = 2
        while taken.contains("\(base)-\(suffix)".lowercased()) { suffix += 1 }
        return "\(base)-\(suffix)"
    }

    public static func makeNew(existingIDs: [String], shell: String) -> CronScript {
        let name = "New script"
        return CronScript(
            id: uniqueID(for: name, existing: existingIDs),
            name: name,
            command: "",
            schedule: "0 9 * * *",
            shell: shell,
            cwd: "",
            keep: 5,
            enabled: true
        )
    }
}

public struct CronConfig: Equatable, Sendable {
    public var scripts: [CronScript]

    public init(scripts: [CronScript] = []) {
        self.scripts = scripts
    }

    public init(_ scripts: [CronScript]) {
        self.scripts = scripts
    }
}

public struct CronConfigLoadResult: Sendable {
    public var config: CronConfig
    public var diagnostics: [Diagnostic]
    /// Set when cron.toml exists but could not be parsed; saving is refused so
    /// a hand-edited file is never overwritten with defaults.
    public var parseError: String?
}

public struct CronShellSnapshot: Equatable, Sendable {
    public var shells: [String]
    public var defaultShell: String
}

public enum CronShellDiscovery {
    public static let defaultEtcShellsPath = "/etc/shells"
    public static let commonShellNames = ["bash", "zsh", "fish", "sh", "dash", "ksh", "tcsh", "csh"]

    /// Installed executable shells from `/etc/shells` (comments ignored),
    /// `$SHELL`, and common shell names on `PATH`, in first-seen order without
    /// duplicates.
    public static func discover(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        etcShellsPath: String = defaultEtcShellsPath,
        etcShells: String? = nil,
        executable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> [String] {
        var shells: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.hasPrefix("/"), executable(value), seen.insert(value).inserted else { return }
            shells.append(value)
        }

        let contents = etcShells ?? (try? String(contentsOfFile: etcShellsPath, encoding: .utf8)) ?? ""
        for line in contents.split(whereSeparator: \.isNewline) {
            let beforeComment = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let entry = beforeComment.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            add(entry)
        }
        if let current = environment["SHELL"] {
            add(current)
        }
        if let path = environment["PATH"] {
            for rawDirectory in path.split(separator: ":") where rawDirectory.hasPrefix("/") {
                let directory = rawDirectory.hasSuffix("/")
                    ? rawDirectory.dropLast()
                    : rawDirectory
                for name in commonShellNames {
                    add("\(directory)/\(name)")
                }
            }
        }
        return shells
    }

    public static func snapshot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        etcShellsPath: String = defaultEtcShellsPath,
        etcShells: String? = nil,
        executable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> CronShellSnapshot {
        let shells = discover(
            environment: environment,
            etcShellsPath: etcShellsPath,
            etcShells: etcShells,
            executable: executable
        )
        let current = environment["SHELL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preferred = shells.contains(current) ? current : (shells.first ?? "/bin/zsh")
        return CronShellSnapshot(shells: shells, defaultShell: preferred)
    }

    public static func defaultShell(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        etcShellsPath: String = defaultEtcShellsPath,
        etcShells: String? = nil,
        executable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String {
        snapshot(
            environment: environment,
            etcShellsPath: etcShellsPath,
            etcShells: etcShells,
            executable: executable
        ).defaultShell
    }
}

/// Discovered shells are cached for the life of the app and the filesystem
/// probing runs off the main thread, so opening Settings or re-rendering the
/// Scheduled scripts pane never blocks on PATH lookups.
public actor CronShellCache {
    public static let shared = CronShellCache()

    private let load: @Sendable () -> CronShellSnapshot
    private var cached: CronShellSnapshot?
    private var inFlight: Task<CronShellSnapshot, Never>?

    public init(load: @escaping @Sendable () -> CronShellSnapshot = { CronShellDiscovery.snapshot() }) {
        self.load = load
    }

    public func snapshot(refresh: Bool = false) async -> CronShellSnapshot {
        if !refresh, let cached { return cached }
        if let inFlight { return await inFlight.value }
        let load = self.load
        let task = Task.detached(priority: .utility) { load() }
        inFlight = task
        let snapshot = await task.value
        cached = snapshot
        inFlight = nil
        return snapshot
    }

    public func invalidate() {
        cached = nil
    }
}

public enum CronScriptValidator {
    /// Human-readable errors that leave a script visible in Settings and
    /// `/cron`, but skipped by the scheduler.
    public static func issues(for script: CronScript) -> [String] {
        var problems: [String] = []
        let id = script.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty {
            problems.append("id is required")
        } else if id.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            problems.append("id cannot contain whitespace")
        }
        if script.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("name is required")
        }
        if script.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("script path is required")
        }
        do {
            _ = try CronSchedule.parse(script.schedule)
        } catch {
            problems.append("schedule is invalid: \(error.localizedDescription)")
        }
        let shell = script.shell.trimmingCharacters(in: .whitespacesAndNewlines)
        if shell.isEmpty {
            problems.append("shell is required (absolute path)")
        } else if !shell.hasPrefix("/") {
            problems.append("shell must be an absolute path (e.g. /bin/zsh)")
        } else if !FileManager.default.isExecutableFile(atPath: shell) {
            problems.append("shell is not an executable file: \(shell)")
        }
        if script.keep < 1 {
            problems.append("keep must be at least 1")
        }
        return problems
    }

    public static func isValid(_ script: CronScript) -> Bool {
        issues(for: script).isEmpty
    }
}

public enum CronConfigLoader {
    public static func load(from url: URL) -> CronConfigLoadResult {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else {
            return CronConfigLoadResult(config: CronConfig(), diagnostics: [], parseError: nil)
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            let message = "Could not read cron.toml: \(error.localizedDescription)"
            return CronConfigLoadResult(
                config: CronConfig(),
                diagnostics: [Diagnostic(.error, message, source: "cron")],
                parseError: message
            )
        }
        let table: TOMLTable
        do {
            table = try TOMLTable(string: text)
        } catch {
            let message = "cron.toml is not valid TOML: \(error.localizedDescription)"
            return CronConfigLoadResult(
                config: CronConfig(),
                diagnostics: [Diagnostic(.error, message, source: "cron")],
                parseError: message
            )
        }

        guard let rawScripts = table["scripts"] else {
            return CronConfigLoadResult(config: CronConfig(), diagnostics: [], parseError: nil)
        }
        guard let rows = rawScripts.array else {
            let message = "cron.toml: scripts must be an array of tables."
            return CronConfigLoadResult(
                config: CronConfig(),
                diagnostics: [Diagnostic(.error, message, source: "cron")],
                parseError: message
            )
        }

        var diagnostics: [Diagnostic] = []
        var seenIDs = Set<String>()
        var scripts: [CronScript] = []

        for (index, value) in rows.enumerated() {
            guard let row = value.table else {
                diagnostics.append(Diagnostic(
                    .warning,
                    "Scheduled script #\(index + 1) is not a table and was skipped.",
                    source: "cron"
                ))
                continue
            }
            let number = index + 1
            let rawID = (row["id"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let id: String
            if rawID.isEmpty {
                id = uniqueGeneratedID(base: "script-\(number)", seen: &seenIDs)
                diagnostics.append(Diagnostic(
                    .warning,
                    "Scheduled script #\(number) has no id; using “\(id)”.",
                    source: "cron"
                ))
            } else if seenIDs.contains(rawID) {
                id = uniqueGeneratedID(base: rawID, seen: &seenIDs)
                diagnostics.append(Diagnostic(
                    .warning,
                    "Duplicate scheduled script id “\(rawID)”; using “\(id)” for script #\(number).",
                    source: "cron"
                ))
            } else {
                seenIDs.insert(rawID)
                id = rawID
            }

            let keep: Int
            if let value = row["keep"] {
                keep = value.int ?? 0
            } else {
                keep = 5
            }
            let script = CronScript(
                id: id,
                name: (row["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                command: (row["command"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                schedule: (row["schedule"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                shell: (row["shell"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                cwd: (row["cwd"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                keep: keep,
                enabled: row["enabled"]?.bool ?? true
            )
            let issues = CronScriptValidator.issues(for: script)
            if !issues.isEmpty {
                diagnostics.append(Diagnostic(
                    .warning,
                    "Scheduled script “\(script.displayName)” is invalid and will be skipped: \(issues.joined(separator: "; "))",
                    source: "cron"
                ))
            }
            scripts.append(script)
        }

        return CronConfigLoadResult(config: CronConfig(scripts), diagnostics: diagnostics, parseError: nil)
    }

    private static func uniqueGeneratedID(base: String, seen: inout Set<String>) -> String {
        var candidate = base
        var suffix = 2
        while seen.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        seen.insert(candidate)
        return candidate
    }
}

public enum CronConfigStore {
    public enum StoreError: LocalizedError, Equatable {
        case backup(String)

        public var errorDescription: String? {
            switch self {
            case .backup(let message):
                return "Could not back up cron.toml, so it was left untouched: \(message)"
            }
        }
    }

    public static func backupURL(for url: URL) -> URL {
        url.appendingPathExtension("bak")
    }

    public static func save(_ scripts: [CronScript], to url: URL) throws {
        try save(CronConfig(scripts), to: url)
    }

    /// Atomic write with a rolling backup of the previous file, like
    /// config.toml. A malformed existing file is refused by the callers before
    /// this runs.
    public static func save(_ config: CronConfig, to url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: url.path) {
            let backup = backupURL(for: url)
            try? manager.removeItem(at: backup)
            do {
                try manager.copyItem(at: url, to: backup)
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            } catch {
                throw StoreError.backup(error.localizedDescription)
            }
        }
        try render(config).write(to: url, atomically: true, encoding: .utf8)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func render(_ config: CronConfig) -> String {
        var lines = ["# Palette scheduled scripts. Edited in Settings → Scheduled scripts.", ""]
        for script in config.scripts {
            lines.append("[[scripts]]")
            lines.append("id = \(quote(script.id))")
            lines.append("name = \(quote(script.name))")
            lines.append("command = \(quote(script.command))")
            lines.append("schedule = \(quote(script.schedule))")
            lines.append("shell = \(quote(script.shell))")
            lines.append("cwd = \(quote(script.cwd))")
            lines.append("keep = \(script.keep)")
            lines.append("enabled = \(script.enabled)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func quote(_ value: String) -> String {
        TOMLQuoting.quote(value)
    }
}
