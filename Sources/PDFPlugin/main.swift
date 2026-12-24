import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import PDFPluginCore

@main
struct PDFPluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(PDFCore.search(request: request))
            },
            onInvoke: { request, context in
                await PDFCore.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemPayload: request.item.payload,
                    host: SDKFileToolsHost(context: context)
                )
            }
        )
        let server = PluginServer(declaration: PDFCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "pdf-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
