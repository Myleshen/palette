import Darwin
import Foundation
import PaletteCore
import PalettePlatform

/// Running processes with a confirmed SIGTERM/SIGKILL action, so a runaway
/// process can be found by name, PID or arguments and stopped.
public final class ProcessProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "ps",
        name: "Processes",
        trigger: "ps",
        isGlobal: false,
        priority: 50,
        icon: "symbol:cpu"
    )

    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    public struct RunningProcess: Equatable, Sendable {
        public var pid: Int
        public var cpu: Double
        public var mem: Double
        public var command: String
        public var arguments: String

        public var name: String {
            let base = (command as NSString).lastPathComponent
            if !base.isEmpty { return base }
            let first = arguments.split(separator: " ").first.map(String.init) ?? ""
            let fallback = (first as NSString).lastPathComponent
            return fallback.isEmpty ? "PID \(pid)" : fallback
        }
    }

    private static let maxRows = 300

    private let bridge: HostBridge
    private let run: CommandRunner
    private let cache = StaleCache<[RunningProcess]>(ttl: 2, backoff: 5)
    private let ownPID: @Sendable () -> Int
    private let parentPID: @Sendable () -> Int

    public init(
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) },
        ownPID: @escaping @Sendable () -> Int = { Int(ProcessInfo.processInfo.processIdentifier) },
        parentPID: @escaping @Sendable () -> Int = { Int(getppid()) }
    ) {
        self.bridge = bridge
        self.run = run
        self.ownPID = ownPID
        self.parentPID = parentPID
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let processes: [RunningProcess]
        do {
            processes = try await cache.value(for: "processes") {
                try await self.loadProcesses()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return [Self.message(
                id: "ps-error",
                title: "Could not list processes",
                subtitle: error.localizedDescription,
                icon: "exclamationmark.triangle"
            )]
        }
        guard !processes.isEmpty else {
            return [Self.message(id: "ps-empty", title: "No processes", subtitle: "ps returned no running processes", icon: "cpu")]
        }
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cap = max(1, min(request.limit, Self.maxRows))
        let matches = Self.match(processes, query: query)
        return matches.prefix(cap).map(Self.item)
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard action.id == "kill-term" || action.id == "kill-force" else { return }
        guard let value = action.value.object,
              let pid = Int(value["pid"] ?? "") else {
            await bridge.notify("Process action is missing a PID")
            return
        }
        let name = value["name"].flatMap { $0.isEmpty ? nil : $0 } ?? item.title
        if let reason = Self.safetyReason(pid: pid, ownPID: ownPID(), parentPID: parentPID(), name: name) {
            await bridge.notify(reason)
            return
        }
        let force = action.id == "kill-force"
        let prompt = force
            ? "Force kill \(name) (PID \(pid))? Unsaved work will be lost."
            : "Send SIGTERM to \(name) (PID \(pid))?"
        let answer = await bridge.prompt(kind: .confirm, title: prompt, placeholder: nil)
        guard answer == "true" else { return }
        let signal = force ? SIGKILL : SIGTERM
        if kill(pid_t(pid), signal) == 0 {
            await cache.invalidate("processes")
            await bridge.notify(force ? "Force killed PID \(pid)" : "Sent SIGTERM to PID \(pid)")
        } else {
            let reason = String(cString: strerror(errno))
            await bridge.notify("Could not signal PID \(pid): \(reason)")
        }
    }

    // MARK: - Pure helpers

    /// Parses `ps -axo pid=,pcpu=,pmem=,comm=` output. Only the first three
    /// whitespace-separated fields are split; the command keeps its spaces.
    public static func parsePS(_ output: String) -> [RunningProcess] {
        var processes: [RunningProcess] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let pid = Int(parts.first ?? ""), pid > 0 else { continue }
            let cpu = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
            let mem = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
            let command = parts.count > 3 ? parts[3] : ""
            processes.append(RunningProcess(pid: pid, cpu: cpu, mem: mem, command: command, arguments: command))
        }
        return processes
    }

    /// Parses `ps -axo pid=,args=` output keyed by PID.
    public static func parseArguments(_ output: String) -> [Int: String] {
        var arguments: [Int: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard let separator = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }),
                  let pid = Int(trimmed[..<separator]) else { continue }
            let value = trimmed[separator...].drop { $0 == " " || $0 == "\t" }
            guard !value.isEmpty else { continue }
            arguments[pid] = String(value)
        }
        return arguments
    }

    /// Joins the name, command and arguments views and ranks them against
    /// the query. PID queries are exact first. Empty query is by CPU use.
    public static func match(_ processes: [RunningProcess], query: String) -> [RunningProcess] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return processes.sorted { lhs, rhs in
                if lhs.cpu != rhs.cpu { return lhs.cpu > rhs.cpu }
                if lhs.mem != rhs.mem { return lhs.mem > rhs.mem }
                return lhs.pid < rhs.pid
            }
        }
        var scored: [(process: RunningProcess, score: Double)] = []
        for process in processes {
            let candidate = "\(process.name) \(process.command) \(process.arguments) \(process.pid)"
            var score = Ranking.score(query: trimmed, candidate: candidate)
            if String(process.pid) == trimmed {
                score = max(score ?? 0, 1_200)
            }
            guard let score else { continue }
            scored.append((process, score))
        }
        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
            if lhs.process.cpu != rhs.process.cpu { return lhs.process.cpu > rhs.process.cpu }
            return lhs.process.pid < rhs.process.pid
        }
        return scored.map(\.process)
    }

    /// Why a PID must not be signalled, or nil when it is safe to ask.
    public static func safetyReason(pid: Int, ownPID: Int, parentPID: Int, name: String = "") -> String? {
        if pid <= 1 {
            return "PID \(pid) is a system process and cannot be stopped"
        }
        if pid == ownPID {
            return "Palette cannot stop its own process"
        }
        if pid == parentPID {
            return "PID \(pid) launched Palette; stop it from its own window instead"
        }
        let lowered = name.lowercased()
        if lowered == "kernel_task" || lowered == "launchd" {
            return "\(name) is a system process and cannot be stopped"
        }
        return nil
    }

    // MARK: - Loading and rows

    private func loadProcesses() async throws -> [RunningProcess] {
        let listing = try await run(["/bin/ps", "-axo", "pid=,pcpu=,pmem=,comm="], nil, 5)
        guard listing.status == 0 else { throw ProviderError.failed(SystemProvider.describe(listing)) }
        var processes = Self.parsePS(listing.stdoutString)
        // Arguments are a second call so `comm` paths with spaces stay unambiguous.
        if let args = try? await run(["/bin/ps", "-axo", "pid=,args="], nil, 5), args.status == 0 {
            let arguments = Self.parseArguments(args.stdoutString)
            for index in processes.indices {
                if let value = arguments[processes[index].pid], !value.isEmpty {
                    processes[index].arguments = value
                }
            }
        }
        return processes
    }

    private static func item(_ process: RunningProcess) -> PaletteItem {
        let pidText = "\(process.pid)"
        let args = process.arguments.count > 120 ? String(process.arguments.prefix(117)) + "…" : process.arguments
        let subtitle = String(
            format: "PID %d · %.1f%% CPU · %.1f%% MEM · %@",
            process.pid, process.cpu, process.mem, args
        )
        let value: ActionValue = .object(["pid": pidText, "name": process.name])
        return PaletteItem(
            id: "ps:\(process.pid)",
            title: process.name,
            subtitle: subtitle,
            icon: .symbol("cpu"),
            score: 1_000,
            actions: [
                PaletteAction(id: "kill-term", title: "Terminate (SIGTERM)", kind: .custom, value: value),
                PaletteAction(id: "kill-force", title: "Force Kill (SIGKILL)", kind: .custom, value: value),
                PaletteAction(id: "copy-pid", title: "Copy PID", kind: .copyText, value: .text(pidText)),
                PaletteAction(id: "copy-command", title: "Copy Command", kind: .copyText, value: .text(process.arguments)),
            ],
            preview: .text("PID: \(process.pid)\nCommand: \(process.command)\nArguments: \(process.arguments)\nCPU: \(process.cpu)% · Memory: \(process.mem)%"),
            providerID: "ps",
            providerName: "Processes"
        )
    }

    private static func message(id: String, title: String, subtitle: String, icon: String) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            score: 10_000,
            actions: [],
            providerID: "ps",
            providerName: "Processes"
        )
    }
}
