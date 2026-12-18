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

    private struct Listener: Sendable {
        var port: Int
        var pid: Int
        var command: String
        var user: String
        var cwd: String?
    }

    public typealias CommandRunner = @Sendable ([String], TimeInterval) async throws -> ProcessResult

    private let launcher: LauncherService
    private let bridge: HostBridge
    private let run: CommandRunner
    private let cache = StaleCache<[Listener]>(ttl: 3)

    public init(
        launcher: LauncherService,
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, timeout: $1) }
    ) {
        self.launcher = launcher
        self.bridge = bridge
        self.run = run
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let listeners = try await cache.value(for: "listeners") {
            try await self.listeners()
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
            let haystack = "\(listener.port) \(listener.command) \(listener.pid) \(listener.cwd ?? "")"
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
        return PaletteItem(
            id: "port:\(listener.port):\(listener.pid)",
            title: "localhost:\(listener.port)",
            subtitle: subtitle,
            icon: .symbol("network"),
            badge: "TCP",
            score: 1_000,
            actions: actions,
            preview: cwd.map { .files(paths: [$0]) },
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private var lsofPath: String {
        ToolLocator.shared.path(for: "lsof") ?? "/usr/sbin/lsof"
    }

    private func listeners() async throws -> [Listener] {
        let result = try await run(
            [lsofPath, "-nP", "-iTCP", "-sTCP:LISTEN", "-FpcuLn"],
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
        // One lsof call for every listener's cwd instead of one spawn per row.
        let directories = await workingDirectories(pids: Array(Set(found.map(\.pid))))
        return found
            .map { Listener(port: $0.port, pid: $0.pid, command: $0.command, user: $0.user, cwd: directories[$0.pid]) }
            .sorted { $0.port < $1.port }
    }

    private func workingDirectories(pids: [Int]) async -> [Int: String] {
        guard !pids.isEmpty,
              let result = try? await run(
                [lsofPath, "-a", "-p", pids.map(String.init).joined(separator: ","), "-d", "cwd", "-Fn"],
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
}
