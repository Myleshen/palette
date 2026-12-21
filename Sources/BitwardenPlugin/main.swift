import Foundation
import PaletteCore
import PalettePluginSDK
import BitwardenPluginCore

struct SDKBitwardenHost: BitwardenHost {
    let context: PluginContext

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        do {
            return try await context.prompt(
                kind: kind.rawValue,
                title: title,
                placeholder: placeholder
            )
        } catch {
            return nil
        }
    }

    func notify(_ message: String) async {
        try? await context.notify(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async throws {
        try await context.writeClipboard(text: text, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    func beginProgress(_ message: String) async {
        context.sendAction(state: "running", message: message)
    }

    func openTerminal(command: [String]) async throws -> Bool {
        try await context.openTerminal(command: command)
    }
}

@main
struct BitwardenPluginMain {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        let service = BitwardenService(environment: environment)
        let declaration = PluginDeclaration(
            id: "bitwarden",
            name: "Bitwarden",
            version: "3.0.0",
            capabilities: ["passwords"],
            triggers: BitwardenKind.allCases.map { kind in
                PluginTriggerDeclaration(
                    trigger: kind.trigger,
                    capability: "passwords",
                    label: kind.name
                )
            }
        )
        let handlers = PluginHandlers(
            onInitialize: { _ in
                Task {
                    await service.prewarm()
                }
            },
            onSearch: { request, context in
                let trigger = request.trigger ?? ""
                let kind = BitwardenKind(trigger: trigger) ?? .passwords
                let host = SDKBitwardenHost(context: context)
                let searchRequest = SearchRequest(
                    text: request.query,
                    limit: request.limit,
                    isBound: request.bound,
                    trigger: request.trigger
                )
                let rows = await service.search(searchRequest, kind: kind, host: host)
                return .rows(rows)
            },
            onInvoke: { request, context in
                let host = SDKBitwardenHost(context: context)
                return try await service.invoke(
                    itemID: request.item.id,
                    actionID: request.action.id,
                    actionValue: request.action.stringValue,
                    host: host
                )
            },
            onRequest: { method, params, context in
                let host = SDKBitwardenHost(context: context)
                switch method {
                case "passwords.status":
                    return await service.capabilityStatus()
                case "passwords.unlock":
                    return await service.capabilityUnlock(host: host)
                case "passwords.list":
                    return try await service.capabilityList(params: params)
                case "passwords.get":
                    return try await service.capabilityGet(params: params)
                case "passwords.totp":
                    return try await service.capabilityTOTP(params: params)
                case "passwords.open":
                    return try await service.capabilityOpen(params: params)
                default:
                    throw JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
                }
            },
            onReload: { reason in
                if reason == "manual" {
                    await service.refreshCache()
                }
            }
        )
        let server = PluginServer(declaration: declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "bitwarden-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
