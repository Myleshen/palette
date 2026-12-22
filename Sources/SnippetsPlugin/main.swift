import Foundation
import PaletteCore
import PalettePluginSDK
import SnippetsPluginCore

struct SDKSnippetsHost: SnippetsHost {
    let context: PluginContext

    func readClipboard() async throws -> String {
        let result = try await context.readClipboard(kind: "text", concealedOk: true)
        return result["text"]?.stringValue ?? ""
    }

    func writeClipboard(_ text: String) async throws {
        try await context.writeClipboard(text: text, concealed: false, clearAfterMs: nil)
    }

    func notify(_ message: String) async throws {
        try await context.notify(message)
    }
}

@main
struct SnippetsPluginMain {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        let configDir: URL
        if let raw = environment["PALETTE_CONFIG_DIR"], !raw.isEmpty {
            configDir = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            configDir = PalettePaths.resolve().configDir
        }
        let core = SnippetsCore(fileURL: configDir.appendingPathComponent("snippets.toml"))
        let declaration = PluginDeclaration(
            id: "snip",
            name: "Snippets",
            version: "3.0.0",
            capabilities: ["snippets"],
            triggers: [
                PluginTriggerDeclaration(trigger: "snip", capability: "snippets", label: "Snippets"),
            ]
        )
        let handlers = PluginHandlers(
            onSearch: { request, context in
                let host = SDKSnippetsHost(context: context)
                let rows = try await core.search(
                    query: request.query,
                    isBound: request.bound,
                    host: host
                )
                return .rows(rows)
            },
            onInvoke: { request, context in
                let host = SDKSnippetsHost(context: context)
                return try await core.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    host: host
                )
            },
            capabilityHandlers: [
                "snippets.list": { params, context in
                    let host = SDKSnippetsHost(context: context)
                    return try await core.capabilityList(params: params, host: host)
                },
                "snippets.expand": { params, context in
                    let host = SDKSnippetsHost(context: context)
                    return try await core.capabilityExpand(params: params, host: host)
                },
                "snippets.save": { params, _ in
                    try core.capabilitySave(params: params)
                },
            ]
        )
        let server = PluginServer(declaration: declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "snippets-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
