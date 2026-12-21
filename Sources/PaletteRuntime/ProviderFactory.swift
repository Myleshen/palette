import Foundation
import PaletteCore

public enum ManifestProviderFactory {
    public static func make(
        manifest: ProviderManifest,
        host: HostBridge,
        diagnostics: inout [Diagnostic]
    ) -> (any PaletteProvider)? {
        if !manifest.command.isEmpty {
            return ExternalProvider(manifest: manifest, host: host)
        }

        diagnostics.append(Diagnostic(.warning, "Provider '\(manifest.id)' has no runnable engine.", source: "providers"))
        return nil
    }
}
