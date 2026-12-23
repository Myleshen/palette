import Foundation
import PaletteCore
import PalettePluginSDK
import BrowserPluginCore

@main
struct BrowserPluginMain {
    static func main() async {
        let handlers = PluginHandlers(
            onSearch: { request, _ in
                let rows = await BrowserCore.search(request: request)
                return .rows(rows)
            },
            onInvoke: { request, _ in
                BrowserCore.invoke(actionID: request.action.id, actionValue: request.action.value)
            }
        )
        let server = PluginServer(declaration: BrowserCore.declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "browser-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
