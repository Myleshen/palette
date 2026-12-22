import Foundation
import PaletteCore
import PalettePluginSDK
import FilesPluginCore

private struct SDKFilesHost: FilesHost {
    let context: PluginContext

    func openTerminal(command: [String]) async throws -> Bool {
        try await context.openTerminal(command: command)
    }
}

private final class ChangedNotifier: @unchecked Sendable {
    private let lock = NSLock()
    private var server: PluginServer?

    func attach(_ server: PluginServer) {
        lock.withLock { self.server = server }
    }

    func send() {
        lock.lock()
        let server = self.server
        lock.unlock()
        server?.connection.sendNotification(
            method: "changed",
            params: .object(["capability": .string("files")])
        )
    }
}

private final class FilesCoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var core: FilesPluginCore?
    private let pluginID: String
    private let defaultHome: String
    private let defaultCacheDirectory: URL
    private let notifier: ChangedNotifier
    private let toolPath: @Sendable (String) -> String?

    init(pluginID: String, notifier: ChangedNotifier, environment: [String: String]) {
        self.pluginID = pluginID
        self.defaultHome = NSHomeDirectory()
        self.defaultCacheDirectory = PalettePaths.resolve().cacheDir
        self.notifier = notifier
        let fdOverride = environment["PALETTE_FD_PATH"]
        let fzfOverride = environment["PALETTE_FZF_PATH"]
        self.toolPath = { name in
            if name == "fd", let fdOverride {
                return ToolLocator.shared.path(for: fdOverride)
            }
            if name == "fzf", let fzfOverride {
                return ToolLocator.shared.path(for: fzfOverride)
            }
            return ToolLocator.shared.path(for: name)
        }
    }

    func configure(_ info: PluginHostInfo) {
        if let tools = info.settings["tools_path"]?.arrayValue?.compactMap(\.stringValue), !tools.isEmpty {
            ToolLocator.shared.configure(extraPaths: tools)
        }
        lock.lock()
        let existing = core
        lock.unlock()
        if let existing {
            existing.apply(settings: info.settings)
            return
        }
        let resolved = FilesPluginSettings.resolve(
            settings: info.settings,
            pluginID: pluginID,
            defaultHome: defaultHome,
            defaultCacheDirectory: defaultCacheDirectory
        )
        let created = FilesPluginCore(
            configuration: resolved.configuration,
            scope: resolved.scope,
            cacheDirectory: resolved.cacheDirectory,
            toolPath: toolPath,
            onIndexUpdated: { [notifier] in notifier.send() }
        )
        lock.withLock {
            if let existing = core {
                existing.apply(settings: info.settings)
            } else {
                core = created
            }
        }
    }

    func require() throws -> FilesPluginCore {
        lock.lock()
        let core = self.core
        lock.unlock()
        guard let core else {
            throw JSONRPCError(code: .notReady, message: "files settings not initialized")
        }
        return core
    }
}

private func requireFilesRead(_ context: PluginContext) throws {
    guard context.hostInfo.isGranted("files.read") else {
        throw JSONRPCError(code: .permissionDenied, message: "Permission 'files.read' was denied")
    }
}

@main
struct FilesPluginMain {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        let pluginID = environment["PALETTE_PLUGIN_ID"] ?? "neo"
        let name: String
        let trigger: String
        switch pluginID {
        case "neof":
            name = "Editor Folders"
            trigger = "editf"
        case "neo":
            name = "Editor"
            trigger = "edit"
        default:
            name = "Files"
            trigger = "edit"
        }

        let notifier = ChangedNotifier()
        let box = FilesCoreBox(pluginID: pluginID, notifier: notifier, environment: environment)
        let declaration = PluginDeclaration(
            id: pluginID,
            name: name,
            version: "3.0.0",
            capabilities: ["files"],
            triggers: [
                PluginTriggerDeclaration(trigger: trigger, capability: "files", label: name),
            ]
        )
        let handlers = PluginHandlers(
            onSettings: { info in
                box.configure(info)
            },
            onSearch: { request, context in
                try requireFilesRead(context)
                let core = try box.require()
                let rows = try await core.search(
                    query: request.query,
                    isBound: request.bound,
                    limit: request.limit
                )
                guard !rows.isEmpty else { return .rows([]) }
                // The wire frame cap is 1 MiB; a 2000-row files snapshot is
                // larger, so stream fixed chunks and let the host merge them.
                context.acknowledgeSearchStreaming()
                let chunkSize = 64
                var index = 0
                while index < rows.count {
                    let end = min(index + chunkSize, rows.count)
                    context.sendSearch(rows: Array(rows[index..<end]), partial: true)
                    index = end
                }
                context.sendSearch(rows: [], partial: false)
                return .acknowledged
            },
            onInvoke: { request, context in
                let core = try box.require()
                let host = SDKFilesHost(context: context)
                return try await core.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    host: host
                )
            },
            capabilityHandlers: [
                "files.search": { params, context in
                    try requireFilesRead(context)
                    let core = try box.require()
                    let rows = try await core.capabilitySearch(params: params)
                    return .object(["items": .array(rows.map(\.jsonValue))])
                },
                "files.open": { params, context in
                    try requireFilesRead(context)
                    guard let path = params?["path"]?.stringValue, !path.isEmpty else {
                        throw JSONRPCError(code: .invalidParams, message: "files.open.path must be a non-empty string")
                    }
                    let opened = try await context.openPath(path)
                    return .object(["ok": .bool(opened)])
                },
                "files.reveal": { params, context in
                    try requireFilesRead(context)
                    guard let path = params?["path"]?.stringValue, !path.isEmpty else {
                        throw JSONRPCError(code: .invalidParams, message: "files.reveal.path must be a non-empty string")
                    }
                    let revealed = try await context.revealPath(path)
                    return .object(["ok": .bool(revealed)])
                },
                "files.roots": { _, context in
                    try requireFilesRead(context)
                    let core = try box.require()
                    return .object([
                        "roots": .array(core.roots().map { .string($0) }),
                        "scope": .string(core.scopeName),
                        "kind": .string(core.kind.rawValue),
                    ])
                },
            ]
        )
        let server = PluginServer(declaration: declaration, handlers: handlers)
        notifier.attach(server)
        do {
            try await server.run()
        } catch {
            let message = "files-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
