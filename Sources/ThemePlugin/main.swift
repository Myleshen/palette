import Foundation
import PaletteCore
import PalettePluginSDK
import ThemePluginCore

/// Rebuilds the theme catalog when the host's theme directories change while
/// keeping the same core (and its cache) when only `theming_enabled` flips.
private final class ThemeRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private let configDir: URL
    private let environmentBundled: URL?
    private var storedCore: ThemeCore?
    private var signature: String?

    init(configDir: URL) {
        self.configDir = configDir
        let environment = ProcessInfo.processInfo.environment
        if let raw = environment["PALETTE_THEMES_DIR"], !raw.isEmpty {
            environmentBundled = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            let candidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent("../../Themes", isDirectory: true)
                .standardizedFileURL
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                environmentBundled = candidate
            } else {
                environmentBundled = nil
            }
        }
        apply(settings: [:])
    }

    func apply(settings: [String: JSONValue]) {
        let userDirectory: URL
        if let raw = settings["themes_directory"]?.stringValue, !raw.isEmpty {
            userDirectory = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            userDirectory = configDir.appendingPathComponent("themes", isDirectory: true)
        }
        let bundledDirectory: URL?
        if let raw = settings["bundled_themes_directory"]?.stringValue, !raw.isEmpty {
            bundledDirectory = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            bundledDirectory = environmentBundled
        }
        let nextSignature = "\(userDirectory.path)|\(bundledDirectory?.path ?? "-")"
        lock.lock()
        defer { lock.unlock() }
        guard storedCore == nil || nextSignature != signature else { return }
        storedCore = ThemeCore(
            themesDirectory: userDirectory,
            bundledThemesDirectory: bundledDirectory
        )
        signature = nextSignature
    }

    var core: ThemeCore {
        lock.lock()
        let existing = storedCore
        lock.unlock()
        return existing ?? ThemeCore(
            themesDirectory: configDir.appendingPathComponent("themes", isDirectory: true),
            bundledThemesDirectory: environmentBundled
        )
    }
}

@main
struct ThemePluginMain {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        let configDir: URL
        if let raw = environment["PALETTE_CONFIG_DIR"], !raw.isEmpty {
            configDir = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            configDir = PalettePaths.resolve().configDir
        }
        let runtime = ThemeRuntime(configDir: configDir)
        let declaration = PluginDeclaration(
            id: "theme",
            name: "Themes",
            version: "3.0.0",
            capabilities: ["theme"],
            triggers: [
                PluginTriggerDeclaration(trigger: "theme", capability: "theme", label: "Themes"),
            ]
        )
        let handlers = PluginHandlers(
            onSettings: { info in
                runtime.apply(settings: info.settings)
            },
            onSearch: { request, context in
                let current: String?
                do {
                    current = try await currentThemeID(context)
                } catch {
                    context.log("theme.current failed: \(error.localizedDescription)", level: "warning")
                    current = nil
                }
                let rows = await runtime.core.search(
                    query: request.query,
                    currentThemeID: current,
                    themingEnabled: themingEnabled(context.hostInfo)
                )
                return .rows(rows)
            },
            onInvoke: { request, _ in
                runtime.core.invoke(actionID: request.action.id, actionValue: request.action.value)
            },
            capabilityHandlers: [
                "theme.current": { _, context in
                    let current = try await currentThemeID(context)
                    return await runtime.core.currentPayload(currentThemeID: current)
                },
                "theme.list": { _, _ in
                    await runtime.core.listPayload()
                },
            ]
        )
        let server = PluginServer(declaration: declaration, handlers: handlers)
        do {
            try await server.run()
        } catch {
            let message = "theme-plugin: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }

    private static func currentThemeID(_ context: PluginContext) async throws -> String? {
        let result = try await context.theme(op: "current")
        return result["id"]?.stringValue
    }

    /// Host settings carry the app's theming switch; absent means off, matching
    /// the old provider's opt-in `apply-palette` action.
    private static func themingEnabled(_ info: PluginHostInfo) -> Bool {
        if let value = info.settings["theming_enabled"]?.boolValue { return value }
        if let value = info.settings["themingEnabled"]?.boolValue { return value }
        return false
    }
}
