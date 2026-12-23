import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import BatchRenamePluginCore

@main
struct BatchRenamePluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(BatchRenameCore.search(request: request))
            },
            onInvoke: { request, context in
                await BatchRenameCore.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemPayload: request.item.payload,
                    host: SDKFileToolsHost(context: context)
                )
            }
        )
        let server = PluginServer(declaration: BatchRenameCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "batch-rename-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
