import Darwin
import Foundation
import PaletteCore
import PalettePlatform

/// Listening TCP ports with the owning process, so a dev server can be found
/// and stopped without reaching for lsof by hand.
public final class PortProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "port",
        name: "Listening Ports",
        trigger: "port",
        isGlobal: false,
        priority: 55,
        icon: "symbol:network"
    )

    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    private struct Listener: Sendable {
        var port: Int
        var pid: Int
        var command: String
        var commandLine: String
        var executablePath: String?
        var user: String
        var cwd: String?
    }

    private let launcher: LauncherService
    private let bridge: HostBridge
    private let run: CommandRunner
    private let cache = StaleCache<[Listener]>(ttl: 3)

    public init(
        launcher: LauncherService,
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) }
    ) {
        self.launcher = launcher
        self.bridge = bridge
        self.run = run
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let listeners = try await cache.value(for: "listeners") {
            try await self.loadListeners()
        }
        guard !listeners.isEmpty else {
            guard request.isBound else { return [] }
            return [PaletteItem(
                id: "port-empty",
                title: "Nothing is listening",
                subtitle: "No local TCP port is bound right now",
                icon: .symbol("network.slash"),
                badge: "EMPTY",
                group: descriptor.name,
                score: 1_000,
                actions: [],
                providerID: descriptor.id,
                providerName: descriptor.name
            )]
        }
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return listeners.compactMap { listener in
            let haystack = "\(listener.port) \(listener.command) \(listener.commandLine) \(listener.executablePath ?? "") \(listener.user) \(listener.pid) \(listener.cwd ?? "")"
            if !query.isEmpty, Ranking.score(query: query, candidate: haystack) == nil { return nil }
            return item(listener)
        }
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard let value = action.value.object,
              let pid = Int(value["pid"] ?? ""),
              let port = value["port"] else { return }
        switch action.id {
        case "kill-term":
            guard await bridge.prompt(kind: .confirm, title: "Send SIGTERM to \(item.title)?", placeholder: nil) != nil else { return }
            if kill(pid_t(pid), SIGTERM) == 0 {
                await cache.invalidate("listeners")
                await bridge.notify("Sent SIGTERM to PID \(pid)")
            } else {
                await bridge.notify("Could not signal PID \(pid)")
            }
        case "kill-force":
            guard await bridge.prompt(kind: .confirm, title: "Force kill \(item.title)? Unsaved work will be lost.", placeholder: nil) != nil else { return }
            if kill(pid_t(pid), SIGKILL) == 0 {
                await cache.invalidate("listeners")
                await bridge.notify("Force killed PID \(pid)")
            } else {
                await bridge.notify("Could not kill PID \(pid)")
            }
        case "reveal":
            if let cwd = value["cwd"], !cwd.isEmpty { await MainActor.run { launcher.reveal(cwd) } }
        default:
            _ = port
        }
    }

    private func item(_ listener: Listener) -> PaletteItem {
        let cwd = listener.cwd.map { PathExpansion.expand($0) }
        var actions: [PaletteAction] = [
            PaletteAction(id: "open", title: "Open localhost:\(listener.port)", kind: .openURL,
                          value: .text("http://localhost:\(listener.port)")),
            PaletteAction(id: "copy-port", title: "Copy Port", kind: .copyText, value: .text("\(listener.port)")),
            PaletteAction(id: "copy-pid", title: "Copy PID", kind: .copyText, value: .text("\(listener.pid)")),
            PaletteAction(id: "kill-term", title: "Terminate Process (SIGTERM)", kind: .custom,
                          value: .object(["pid": "\(listener.pid)", "port": "\(listener.port)"])),
            PaletteAction(id: "kill-force", title: "Force Kill (SIGKILL)", kind: .custom,
                          value: .object(["pid": "\(listener.pid)", "port": "\(listener.port)"])),
        ]
        if let cwd {
            actions.append(PaletteAction(id: "reveal", title: "Reveal Working Directory", kind: .custom,
                                         value: .object(["pid": "\(listener.pid)", "cwd": cwd])))
            actions.append(PaletteAction(id: "term-here", title: "Open in Embedded Terminal", kind: .custom,
                                         value: .object(["path": cwd])))
        }
        let subtitle = [listener.user, listener.command, cwd].compactMap { $0 }.joined(separator: " · ")
        let executable = listener.executablePath ?? listener.command
        var details = [
            "Command: \(listener.commandLine)",
            "Executable: \(executable)",
            "PID: \(listener.pid) · User: \(listener.user)",
        ]
        if let cwd { details.append("CWD: \(cwd)") }
        return PaletteItem(
            id: "port:\(listener.port):\(listener.pid)",
            title: "localhost:\(listener.port)",
            subtitle: subtitle,
            icon: .symbol("network"),
            badge: "TCP",
            score: 1_000,
            actions: actions,
            preview: .text(details.joined(separator: "\n")),
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private var lsofPath: String {
        ToolLocator.shared.path(for: "lsof") ?? "/usr/sbin/lsof"
    }

    private func loadListeners() async throws -> [Listener] {
        let result = try await run(
            [lsofPath, "-nP", "-iTCP", "-sTCP:LISTEN", "-FpcuLn"],
            nil,
            8
        )
        var found: [(port: Int, pid: Int, command: String, user: String)] = []
        var seen = Set<String>()
        var pid = 0
        var command = ""
        var user = ""
        for line in result.stdoutString.split(separator: "\n") {
            guard let first = line.first else { continue }
            let value = String(line.dropFirst())
            switch first {
            case "p": pid = Int(value) ?? 0; command = ""; user = ""
            case "c": command = value
            case "L": user = value
            case "n":
                guard pid > 0, let colon = value.lastIndex(of: ":"),
                      let port = Int(value[value.index(after: colon)...]) else { continue }
                let key = "\(pid):\(port)"
                guard seen.insert(key).inserted else { continue }
                found.append((port: port, pid: pid, command: command, user: user))
            default: break
            }
        }
        let pids = Array(Set(found.map(\.pid)))
        // One lsof call for every listener's cwd instead of one spawn per row.
        let directories = await workingDirectories(pids: pids)
        let processes = await processDetails(pids: pids)
        return found
            .map { entry in
                Listener(
                    port: entry.port,
                    pid: entry.pid,
                    command: entry.command,
                    commandLine: processes.commands[entry.pid] ?? entry.command,
                    executablePath: processes.executables[entry.pid],
                    user: entry.user,
                    cwd: directories[entry.pid]
                )
            }
            .sorted { $0.port < $1.port }
    }

    private func workingDirectories(pids: [Int]) async -> [Int: String] {
        guard !pids.isEmpty,
              let result = try? await run(
                [lsofPath, "-a", "-p", pids.map(String.init).joined(separator: ","), "-d", "cwd", "-Fn"],
                nil,
                5
              ) else { return [:] }
        var directories: [Int: String] = [:]
        var current = 0
        for line in result.stdoutString.split(separator: "\n") {
            guard let first = line.first else { continue }
            let value = String(line.dropFirst())
            if first == "p" {
                current = Int(value) ?? 0
            } else if first == "n", current > 0, directories[current] == nil {
                directories[current] = value
            }
        }
        return directories
    }

    private func processDetails(pids: [Int]) async -> (commands: [Int: String], executables: [Int: String]) {
        guard !pids.isEmpty else { return ([:], [:]) }
        let list = pids.map(String.init).joined(separator: ",")
        let commandResult = try? await run(["/bin/ps", "-ww", "-p", list, "-o", "pid=,command="], nil, 5)
        let executableResult = try? await run(["/bin/ps", "-ww", "-p", list, "-o", "pid=,comm="], nil, 5)
        return (
            commands: Self.parsePS(commandResult?.stdoutString ?? ""),
            executables: Self.parsePS(executableResult?.stdoutString ?? "")
        )
    }

    /// Parses `ps -o pid=,field=` lines. The value may contain spaces and
    /// non-ASCII characters, so only the leading PID is split off.
    static func parsePS(_ output: String) -> [Int: String] {
        var values: [Int: String] = [:]
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard let separator = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }),
                  let pid = Int(trimmed[..<separator]) else { continue }
            let value = trimmed[separator...].drop { $0 == " " || $0 == "\t" }
            guard !value.isEmpty else { continue }
            values[pid] = String(value)
        }
        return values
    }
}
