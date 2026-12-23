import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import ChecksumPluginCore

@main
struct ChecksumPluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(ChecksumCore.search(request: request))
            },
            onInvoke: { request, context in
                await ChecksumCore.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    itemPayload: request.item.payload,
                    host: SDKFileToolsHost(context: context)
                )
            }
        )
        let server = PluginServer(declaration: ChecksumCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "checksum-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
