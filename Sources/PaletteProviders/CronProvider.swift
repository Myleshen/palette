import Foundation
import PaletteCore
import PalettePlatform

/// `/cron` — list, add, run and manage the scripts in
/// `~/.config/palette/cron.toml`. Scheduled execution itself lives in
/// `CronScheduler`, which runs for the app's lifetime.
public actor CronProvider: PaletteProvider {
    private static let descriptorValue = ProviderDescriptor(
        id: "cron",
        name: "Scheduled Scripts",
        trigger: "cron",
        isGlobal: false,
        priority: 46,
        icon: "symbol:clock.arrow.circlepath",
        keywords: ["cron", "schedule", "scheduled", "script", "automation", "unattended"]
    )

    public nonisolated var descriptor: ProviderDescriptor { Self.descriptorValue }

    private let store: PaletteStore
    private let bridge: HostBridge
    private let scheduler: CronScheduler?
    private let configURL: URL
    private let home: String
    private let environment: [String: String]
    private let shellCache: CronShellCache
    private let clock: @Sendable () -> Date

    public init(
        store: PaletteStore,
        bridge: HostBridge,
        scheduler: CronScheduler? = nil,
        configURL: URL = PalettePaths.resolve().cronFile,
        home: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        shellCache: CronShellCache? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.bridge = bridge
        self.scheduler = scheduler
        self.configURL = configURL
        self.home = home
        self.environment = environment
        self.shellCache = shellCache ?? CronShellCache(load: {
            CronShellDiscovery.snapshot(environment: environment)
        })
        self.clock = clock
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let isAddContext = request.isBound && (lower == "add" || lower.hasPrefix("add "))
        let addPrefill: String
        if isAddContext, lower.hasPrefix("add ") {
            addPrefill = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            addPrefill = ""
        }
        let searchText = isAddContext ? "" : trimmed
        let load = CronConfigLoader.load(from: configURL)

        var items: [PaletteItem] = []
        if let parseError = load.parseError {
            let matches = searchText.isEmpty
                || Ranking.score(query: searchText, candidate: "cron.toml error invalid") != nil
            if matches {
                items.append(errorItem(parseError))
            }
        }

        for script in load.config.scripts {
            let issues = CronScriptValidator.issues(for: script)
            let haystack = [
                script.name,
                script.id,
                script.command,
                script.schedule,
                script.shell,
            ].joined(separator: " ")
            let score: Double
            if searchText.isEmpty {
                score = 0
            } else {
                guard let rank = Ranking.score(query: searchText, candidate: haystack) else { continue }
                score = rank
            }
            let latest = try? await store.latestCronRun(scriptID: script.id)
            items.append(item(for: script, issues: issues, latest: latest, score: score))
        }

        if !searchText.isEmpty {
            items.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }

        if isAddContext {
            items.insert(PaletteItem(
                id: "add",
                title: "Add Scheduled Script…",
                subtitle: addPrefill.isEmpty
                    ? "Name, script path, cron schedule, shell and folder"
                    : "Add “\(addPrefill)” in cron.toml",
                icon: .symbol("plus.circle"),
                badge: "new",
                score: 10_000,
                actions: [PaletteAction(
                    id: "add",
                    title: "Add Scheduled Script",
                    kind: .custom,
                    value: .text(addPrefill)
                )],
                providerID: Self.descriptorValue.id,
                providerName: Self.descriptorValue.name
            ), at: 0)
        } else if request.isBound, trimmed.isEmpty {
            items.insert(PaletteItem(
                id: "add-new",
                title: "New scheduled script…",
                subtitle: "Add an unattended script to cron.toml",
                icon: .symbol("plus.circle"),
                badge: "new",
                score: 9_000,
                actions: [PaletteAction(
                    id: "add",
                    title: "New Scheduled Script",
                    kind: .custom,
                    value: .text("")
                )],
                providerID: Self.descriptorValue.id,
                providerName: Self.descriptorValue.name
            ), at: 0)
        }

        return Array(items.prefix(max(1, request.limit)))
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        switch action.id {
        case "add":
            await addScript(prefillName: action.value.text ?? "")

        case "run":
            guard let id = action.value.text else { return }
            let load = CronConfigLoader.load(from: configURL)
            if let parseError = load.parseError {
                await bridge.notify("cron.toml could not be parsed: \(parseError)")
                return
            }
            guard let script = load.config.scripts.first(where: { $0.id == id }) else {
                await bridge.notify("That scheduled script no longer exists")
                return
            }
            let issues = CronScriptValidator.issues(for: script)
            if let issue = issues.first {
                await bridge.notify("Cannot run \(script.displayName): \(issue)")
                return
            }
            guard let scheduler else {
                await bridge.notify("The scheduler is not running")
                return
            }
            await scheduler.reload()
            switch await scheduler.runNow(scriptID: id) {
            case .ran(let run):
                await bridge.notify("\(script.displayName): \(run.statusText)")
            case .alreadyRunning:
                await bridge.notify("\(script.displayName) is already running")
            case .unavailable(let reason):
                await bridge.notify("Cannot run \(script.displayName): \(reason)")
            }

        case "cron-view-output":
            guard let id = action.value.text else { return }
            guard let run = try await store.latestCronRun(scriptID: id) else {
                await bridge.notify("No runs recorded for \(item.title)")
                return
            }
            // The host opens the scratchpad with this text; this fallback keeps
            // direct activation useful for other hosts.
            await bridge.copyToClipboard(
                run.output.isEmpty ? "(no output)" : run.output,
                concealed: false,
                clearAfterMs: nil
            )
            await bridge.notify("Last output copied for \(item.title)")

        case "toggle":
            guard let id = action.value.text else { return }
            let load = CronConfigLoader.load(from: configURL)
            if let parseError = load.parseError {
                await bridge.notify("cron.toml could not be parsed: \(parseError)")
                return
            }
            var scripts = load.config.scripts
            guard let index = scripts.firstIndex(where: { $0.id == id }) else {
                await bridge.notify("That scheduled script no longer exists")
                return
            }
            scripts[index].enabled.toggle()
            do {
                try CronConfigStore.save(scripts, to: configURL)
            } catch {
                await bridge.notify("Could not save cron.toml: \(error.localizedDescription)")
                return
            }
            await scheduler?.reload()
            let enabled = scripts[index].enabled
            await bridge.notify(
                enabled
                    ? "Enabled \(scripts[index].displayName)"
                    : "Disabled \(scripts[index].displayName)"
            )

        case "remove":
            guard let id = action.value.text else { return }
            let confirmed = await bridge.prompt(
                kind: .confirm,
                title: "Delete “\(item.title)”?",
                placeholder: "This removes the script from cron.toml and deletes its saved runs."
            )
            guard confirmed == "true" else { return }
            let load = CronConfigLoader.load(from: configURL)
            if let parseError = load.parseError {
                await bridge.notify("cron.toml could not be parsed: \(parseError)")
                return
            }
            var scripts = load.config.scripts
            guard let index = scripts.firstIndex(where: { $0.id == id }) else {
                await bridge.notify("That scheduled script no longer exists")
                return
            }
            let name = scripts[index].displayName
            scripts.remove(at: index)
            do {
                try CronConfigStore.save(scripts, to: configURL)
            } catch {
                await bridge.notify("Could not save cron.toml: \(error.localizedDescription)")
                return
            }
            try? await store.deleteCronData(scriptID: id)
            await scheduler?.reload()
            await bridge.notify("Deleted \(name)")

        default:
            return
        }
    }

    // MARK: - Add flow

    private func addScript(prefillName: String) async {
        let load = CronConfigLoader.load(from: configURL)
        if let parseError = load.parseError {
            await bridge.notify("cron.toml could not be parsed; fix it before adding scripts (\(parseError))")
            return
        }

        guard let nameRaw = await bridge.prompt(
            kind: .text,
            title: "Script name",
            placeholder: prefillName.isEmpty ? "Nightly backup" : prefillName
        ) else { return }
        let name = nameRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            await bridge.notify("Script name is required")
            return
        }

        guard let commandRaw = await bridge.prompt(
            kind: .text,
            title: "Script path",
            placeholder: "~/scripts/backup.sh"
        ) else { return }
        let command = commandRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            await bridge.notify("Script path is required")
            return
        }
        guard command.hasPrefix("/") || command == "~" || command.hasPrefix("~/") else {
            await bridge.notify("Script path must be an absolute or ~ path (e.g. ~/scripts/backup.sh)")
            return
        }
        let expandedCommand = PathExpansion.expand(command, home: home)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedCommand, isDirectory: &isDirectory) else {
            await bridge.notify("Script path does not exist: \(expandedCommand)")
            return
        }
        guard !isDirectory.boolValue else {
            await bridge.notify("Script path is a directory, not a script: \(expandedCommand)")
            return
        }
        guard FileManager.default.isExecutableFile(atPath: expandedCommand) else {
            await bridge.notify("Script is not executable: \(expandedCommand)")
            return
        }

        guard let scheduleRaw = await bridge.prompt(
            kind: .text,
            title: "Schedule (5 fields: minute hour day month weekday)",
            placeholder: "0 9 * * *"
        ) else { return }
        let scheduleText = scheduleRaw
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .joined(separator: " ")
        do {
            _ = try CronSchedule.parse(scheduleText)
        } catch {
            await bridge.notify("Invalid schedule: \(error.localizedDescription)")
            return
        }

        let shellSnapshot = await shellCache.snapshot()
        let shells = shellSnapshot.shells
        guard !shells.isEmpty else {
            await bridge.notify("No executable shells found from /etc/shells, $SHELL or PATH")
            return
        }
        let defaultShell = shellSnapshot.defaultShell
        guard let shellRaw = await bridge.prompt(
            kind: .choice,
            title: "Shell",
            placeholder: defaultShell,
            options: shells
        ) else { return }
        let trimmedShell = shellRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedShell.isEmpty else {
            await bridge.notify("Shell is required")
            return
        }
        guard trimmedShell.hasPrefix("/") else {
            await bridge.notify("Shell must be an absolute path, e.g. \(defaultShell)")
            return
        }
        guard shells.contains(trimmedShell),
              FileManager.default.isExecutableFile(atPath: trimmedShell) else {
            await bridge.notify("Shell is not an installed executable: \(trimmedShell)")
            return
        }
        let shell = trimmedShell

        guard let cwdRaw = await bridge.prompt(
            kind: .text,
            title: "Working directory (blank = home)",
            placeholder: home
        ) else { return }
        let cwd = cwdRaw.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let keepRaw = await bridge.prompt(
            kind: .text,
            title: "Keep last outputs (blank = 5)",
            placeholder: "5"
        ) else { return }
        let keepText = keepRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let keep: Int
        if keepText.isEmpty {
            keep = 5
        } else if let value = Int(keepText), value >= 1 {
            keep = value
        } else {
            await bridge.notify("Keep must be a whole number of at least 1")
            return
        }

        var scripts = load.config.scripts
        let id = CronScript.uniqueID(for: name, existing: scripts.map(\.id))
        let script = CronScript(
            id: id,
            name: name,
            command: command,
            schedule: scheduleText,
            shell: shell,
            cwd: cwd,
            keep: keep,
            enabled: true
        )
        if let issue = CronScriptValidator.issues(for: script).first {
            await bridge.notify("Cannot save script: \(issue)")
            return
        }
        scripts.append(script)
        do {
            try CronConfigStore.save(scripts, to: configURL)
        } catch {
            await bridge.notify("Could not save cron.toml: \(error.localizedDescription)")
            return
        }
        await scheduler?.reload()
        await bridge.notify("Added \(name) · \(scheduleText)")
    }

    // MARK: - Rows

    private func item(for script: CronScript, issues: [String], latest: CronRun?, score: Double) -> PaletteItem {
        let badge: String
        if !issues.isEmpty {
            badge = "INVALID"
        } else {
            badge = script.enabled ? "ENABLED" : "DISABLED"
        }
        let singleLine = script.command
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .joined(separator: " ⏎ ")
        let commandSummary = singleLine.count > 80
            ? String(singleLine.prefix(77)) + "…"
            : singleLine
        let lastText: String
        if let latest {
            lastText = "\(latest.statusText) · \(relative(latest.startedAt))"
        } else {
            lastText = "never run"
        }
        var subtitle = "\(script.schedule) · \(commandSummary) · Last: \(lastText)"
        if let issue = issues.first {
            subtitle += " · ⚠ \(issue)"
        }
        let actions: [PaletteAction] = [
            PaletteAction(id: "run", title: "Run now", kind: .custom, value: .text(script.id)),
            PaletteAction(id: "cron-view-output", title: "View last output", kind: .custom, value: .text(script.id)),
            PaletteAction(
                id: "toggle",
                title: script.enabled ? "Disable" : "Enable",
                kind: .custom,
                value: .text(script.id)
            ),
            PaletteAction(id: "copy-command", title: "Copy command", kind: .copyText, value: .text(script.command)),
            PaletteAction(id: "remove", title: "Delete script…", kind: .custom, value: .text(script.id)),
        ]
        return PaletteItem(
            id: script.id,
            title: script.displayName,
            subtitle: subtitle,
            icon: .symbol(issues.isEmpty ? "clock.arrow.circlepath" : "exclamationmark.triangle"),
            badge: badge,
            group: "Scheduled Scripts",
            score: score,
            actions: actions,
            preview: .text(previewText(for: script, issues: issues, latest: latest)),
            providerID: Self.descriptorValue.id,
            providerName: Self.descriptorValue.name
        )
    }

    private func previewText(for script: CronScript, issues: [String], latest: CronRun?) -> String {
        var lines: [String] = []
        lines.append("\(script.displayName) · \(script.schedule)")
        lines.append("Command: \(script.command)")
        lines.append("Shell: \(script.shell) · Folder: \(script.cwd.isEmpty ? "home" : script.cwd) · Keep: \(script.keep)")
        if !issues.isEmpty {
            lines.append("Invalid: \(issues.joined(separator: "; "))")
        }
        if let latest {
            lines.append("Last run: \(latest.summary) · \(absolute(latest.startedAt))\(latest.trigger == .manual ? " · manual" : "")")
            lines.append("")
            if latest.output.isEmpty {
                lines.append("(no output)")
            } else {
                lines.append(latest.output)
                if latest.truncated, !latest.output.contains("truncated") {
                    lines.append("\n[output truncated; showing the tail]")
                }
            }
        } else {
            lines.append("")
            lines.append("No runs recorded yet.")
        }
        return lines.joined(separator: "\n")
    }

    private func errorItem(_ message: String) -> PaletteItem {
        PaletteItem(
            id: "cron-config-error",
            title: "cron.toml could not be parsed",
            subtitle: message,
            icon: .symbol("exclamationmark.triangle"),
            badge: "ERROR",
            group: "Scheduled Scripts",
            score: 10_000,
            actions: [PaletteAction(id: "open-settings", title: "Open Settings", kind: .custom, value: .text(""))],
            preview: .text("\(message)\n\nFix \(configURL.path) before adding or editing scripts."),
            providerID: Self.descriptorValue.id,
            providerName: Self.descriptorValue.name
        )
    }

    private func relative(_ date: Date) -> String {
        let seconds = max(0, Int(clock().timeIntervalSince(date)))
        switch seconds {
        case 0..<5: return "just now"
        case 5..<60: return "\(seconds)s ago"
        case 60..<3_600: return "\(seconds / 60)m ago"
        case 3_600..<86_400: return "\(seconds / 3_600)h ago"
        case 86_400..<604_800: return "\(seconds / 86_400)d ago"
        default:
            return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
        }
    }

    private func absolute(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
