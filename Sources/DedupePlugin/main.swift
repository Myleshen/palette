import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import DedupePluginCore

@main
struct DedupePluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(DedupeCore.search(request: request))
            },
            onInvoke: { request, context in
                await DedupeCore.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemPayload: request.item.payload,
                    host: SDKFileToolsHost(context: context)
                )
            }
        )
        let server = PluginServer(declaration: DedupeCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "dedupe-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
