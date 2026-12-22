import Foundation
import PaletteCore

public struct PluginInvokeResult: Equatable, Sendable {
    public var ok: Bool
    public var message: String?

    public init(ok: Bool, message: String? = nil) {
        self.ok = ok
        self.message = message
    }
}

/// A provider backed by a discovered `plugin.toml` plugin through `PluginHost`.
public final class PluginProvider: StreamingPaletteProvider, @unchecked Sendable {
    public let descriptor: ProviderDescriptor
    private let runtime: PluginRuntime
    private let host: PluginHost

    init(manifest: PluginManifest, runtime: PluginRuntime, host: PluginHost) {
        self.descriptor = PluginDescriptorFactory.descriptor(for: manifest)
        self.runtime = runtime
        self.host = host
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        try await searchStream(request) { _ in }
    }

    public func searchStream(
        _ request: SearchRequest,
        onPartial: @escaping @Sendable ([PaletteItem]) -> Void
    ) async throws -> [PaletteItem] {
        try await runtime.search(request, onPartial: onPartial)
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        if action.kind == .themeApply {
            if let id = action.value.text, !id.isEmpty {
                _ = await host.bridge.applyTheme(id)
            }
            return
        }
        let result = try await invoke(item: item, action: action)
        if !result.ok {
            throw ProviderError.failed(result.message ?? "Plugin action failed")
        }
        if let message = result.message, !message.isEmpty {
            await host.bridge.notify(message)
        }
    }

    public func invoke(item: PaletteItem, action: PaletteAction) async throws -> PluginInvokeResult {
        try await runtime.invoke(item: item, action: action)
    }

    /// Calls a capability operation on this plugin, e.g. `codehost.issues`.
    public func capabilityRequest(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try await runtime.capabilityRequest(method: method, params: params)
    }

    public func prewarm() async {}

    /// The live status of the plugin, for diagnostics and tests.
    public var status: PluginStatus {
        host.status(for: descriptor.id)
    }
}

enum PluginDescriptorFactory {
    static func descriptor(for manifest: PluginManifest) -> ProviderDescriptor {
        let triggers = manifest.triggers.map(\.trigger)
        let triggerDescriptors = manifest.triggers.map { trigger in
            ProviderTriggerDescriptor(
                id: trigger.trigger,
                trigger: trigger.trigger,
                title: trigger.shortName ?? trigger.label ?? manifest.name,
                icon: trigger.descriptorIcon
            )
        }
        let first = manifest.triggers.first
        let group: ProviderGroup? = manifest.triggers.count > 1
            ? ProviderGroup(id: manifest.id, name: manifest.name, order: manifest.groupOrder)
            : nil
        return ProviderDescriptor(
            id: manifest.id,
            name: manifest.name,
            trigger: triggers.first,
            isGlobal: false,
            priority: manifest.priority,
            icon: first?.descriptorIcon,
            keywords: manifest.triggers.compactMap(\.label),
            group: group,
            shortName: first?.shortName ?? first?.label,
            extraTriggers: Array(triggers.dropFirst()),
            capabilities: manifest.capabilities,
            triggerDescriptors: triggerDescriptors
        )
    }
}
