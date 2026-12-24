import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import ImagePluginCore

@main
struct ImagePluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(ImageCore.search(request: request))
            },
            onInvoke: { request, context in
                await ImageCore.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemPayload: request.item.payload,
                    host: SDKFileToolsHost(context: context)
                )
            }
        )
        let server = PluginServer(declaration: ImageCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "image-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
