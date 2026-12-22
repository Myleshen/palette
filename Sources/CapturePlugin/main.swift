import Foundation
import PaletteCore
import PalettePluginSDK
import CapturePluginCore

struct SDKCaptureHost: CaptureHost {
    let context: PluginContext

    func captureState() async throws -> CaptureHostState? {
        try await context.captureState()
    }

    func beginCapture(mode: String, annotate: Bool) async throws -> Bool {
        try await context.beginCapture(mode: mode, annotate: annotate)
    }

    func stopRecording() async throws -> String? {
        try await context.stopRecording()
    }

    func recognizeLastScreenshot(openLink: Bool) async throws -> String? {
        try await context.recognizeLastScreenshot(openLink: openLink)
    }

    func openPath(_ path: String) async throws -> Bool {
        try await context.openPath(path)
    }
}

@main
struct CapturePluginMain {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        let rawID = environment["PALETTE_PLUGIN_ID"]
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
        let kind: CaptureProviderKind = rawID.lowercased() == "rec" ? .rec : .shot
        let core = CaptureCore(provider: kind)
        let declaration = PluginDeclaration(
            id: kind.providerID,
            name: kind.name,
            version: "3.0.0",
            capabilities: ["capture"],
            triggers: [
                PluginTriggerDeclaration(
                    trigger: kind.trigger,
                    capability: "capture",
                    label: kind.name
                ),
            ]
        )
        let handlers = PluginHandlers(
            onSearch: { request, context in
                let host = SDKCaptureHost(context: context)
                let rows = try await core.search(query: request.query, host: host)
                return .rows(rows)
            },
            onInvoke: { request, context in
                let host = SDKCaptureHost(context: context)
                return try await core.invoke(
                    actionID: request.action.id,
                    actionValue: request.action.value,
                    host: host
                )
            },
            capabilityHandlers: [
                "capture.begin": { params, context in
                    try await core.capabilityBegin(params: params, host: SDKCaptureHost(context: context))
                },
                "capture.stop": { params, context in
                    try await core.capabilityStop(params: params, host: SDKCaptureHost(context: context))
                },
                "capture.list": { params, context in
                    try await core.capabilityList(params: params, host: SDKCaptureHost(context: context))
                },
                "capture.open": { params, context in
                    try await core.capabilityOpen(params: params, host: SDKCaptureHost(context: context))
                },
            ]
        )
        let server = PluginServer(declaration: declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "capture-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }
}
