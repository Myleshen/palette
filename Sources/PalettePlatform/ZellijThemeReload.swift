import Foundation
import PaletteCore

/// Zellij has no config watcher, but it can switch its active theme at runtime
/// (`set-dark-theme` / `set-light-theme`) from the `theme_dark` / `theme_light`
/// keys. Palette writes both to point at its own theme, then asks every running
/// session to switch, so an open session picks up a new palette without being
/// restarted.
public enum ZellijThemeReload {
    public static func sessions(binary: String) async -> [String] {
        guard let result = try? await ProcessRunner.run(
            [binary, "list-sessions", "-n", "-s"], timeout: 5
        ), result.status == 0 else { return [] }
        return result.stdoutString
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("EXITED") }
    }

    /// Test-only: `PALETTE_ZELLIJ_SESSIONS` restricts the switch to a
    /// comma-separated allowlist so a scripted run cannot touch the user's own
    /// sessions. Unset keeps the shipping behaviour: every running session.
    public static func allowedSessions(
        _ names: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        guard let raw = environment["PALETTE_ZELLIJ_SESSIONS"] else { return names }
        let allowed = Set(raw.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty })
        return names.filter(allowed.contains)
    }

    /// Returns how many sessions accepted the switch.
    public static func reload(binary: String, appearance: String) async -> Int {
        let action = appearance == "light" ? "set-light-theme" : "set-dark-theme"
        var switched = 0
        for name in allowedSessions(await sessions(binary: binary)) {
            if let result = try? await ProcessRunner.run(
                [binary, "--session", name, "action", action], timeout: 4
            ), result.status == 0 {
                switched += 1
            }
        }
        return switched
    }
}
