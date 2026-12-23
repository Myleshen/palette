import Foundation
import PaletteCore
import PalettePluginSDK
import UtilsPluginCore

@main
struct UtilsPluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                .rows(UtilsCore.search(request: request))
            },
            onInvoke: { request, _ in
                UtilsCore.invoke(actionID: request.action.id, actionValue: request.action.value)
            }
        )
        let server = PluginServer(declaration: UtilsCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "utils-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
