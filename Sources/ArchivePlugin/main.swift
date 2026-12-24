import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import ArchivePluginCore

@main
struct ArchivePluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(ArchiveCore.search(request: request))
            },
            onInvoke: { request, context in
                await ArchiveCore.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemPayload: request.item.payload,
                    host: SDKFileToolsHost(context: context)
                )
            }
        )
        let server = PluginServer(declaration: ArchiveCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "archive-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
