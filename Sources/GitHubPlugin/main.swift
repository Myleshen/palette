import Foundation
import PaletteCore
import PalettePluginSDK
import GitHubPluginCore

struct SDKGitHubHost: GitHubHost {
    let context: PluginContext

    func openTerminal(command: [String], cwd: String?) async throws -> Bool {
        try await context.openTerminal(command: command, cwd: cwd)
    }

    func notify(_ message: String) async throws {
        try await context.notify(message)
    }

    func confirm(title: String, message: String?) async throws -> Bool {
        try await context.confirm(title: title, message: message)
    }

    func prompt(kind: String, title: String, placeholder: String?) async throws -> String? {
        try await context.prompt(kind: kind, title: title, placeholder: placeholder)
    }
}

final class GitHubSettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cwdValue: String?
    private var devxConfigValue: URL?

    var cwd: String? {
        lock.lock()
        defer { lock.unlock() }
        return cwdValue
    }

    var devxConfigURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return devxConfigValue
    }

    func apply(_ info: PluginHostInfo) {
        lock.lock()
        if let cwd = info.settings["cwd"]?.stringValue, !cwd.isEmpty {
            cwdValue = cwd
        }
        if let raw = info.settings["devx_config"]?.stringValue, !raw.isEmpty {
            devxConfigValue = URL(fileURLWithPath: PathExpansion.expand(raw))
        }
        lock.unlock()
        if let tools = info.settings["tools_path"]?.arrayValue?.compactMap(\.stringValue), !tools.isEmpty {
            ToolLocator.shared.configure(extraPaths: tools)
        }
    }
}

@main
struct GitHubPluginMain {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        let settings = GitHubSettingsBox()
        let ghOverride = environment["PALETTE_GH_PATH"]
        let core = GitHubCore(
            resolveTool: { name in
                if name == "gh", let ghOverride {
                    return ToolLocator.shared.path(for: ghOverride)
                }
                return ToolLocator.shared.path(for: name)
            },
            cwd: {
                settings.cwd
                    ?? environment["PALETTE_CWD"]
                    ?? FileManager.default.currentDirectoryPath
            },
            devxRoots: {
                let url = settings.devxConfigURL ?? GitHubDevxConfig.defaultURL()
                return GitHubDevxConfig.load(from: url)
            }
        )
        let declaration = PluginDeclaration(
            id: "github",
            name: "GitHub",
            version: "3.0.0",
            capabilities: ["codehost"],
            triggers: GitHubKind.manifestOrder.map { kind in
                PluginTriggerDeclaration(
                    trigger: kind.trigger,
                    capability: "codehost",
                    label: kind.name
                )
            }
        )
        let handlers = PluginHandlers(
            onSettings: { info in
                settings.apply(info)
            },
            onSearch: { request, _ in
                let kind = GitHubKind.resolve(
                    trigger: request.trigger,
                    capability: request.capability
                )
                let rows = await core.search(kind: kind, query: request.query)
                return .rows(rows)
            },
            onInvoke: { request, context in
                let host = SDKGitHubHost(context: context)
                return try await core.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemTitle: request.item.title,
                    host: host
                )
            },
            capabilityHandlers: [
                "codehost.pullRequests": { params, _ in
                    try await core.capabilityPullRequests(params: params)
                },
                "codehost.issues": { params, _ in
                    try await core.capabilityIssues(params: params)
                },
                "codehost.repositories": { params, _ in
                    try await core.capabilityRepositories(params: params)
                },
                "codehost.notifications": { params, _ in
                    try await core.capabilityNotifications(params: params)
                },
                "codehost.open": { params, _ in
                    try await core.capabilityOpen(params: params)
                },
            ],
            onReload: { _ in
                await core.invalidateCache()
            }
        )
        let server = PluginServer(declaration: declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "github-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
