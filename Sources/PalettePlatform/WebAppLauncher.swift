import AppKit
import Foundation
import PaletteCore

/// Launches a configured web app as a Chromium app window (`--app=…`) in the
/// browser's normal profile, so extensions and logins are shared with it.
public struct WebAppLaunchSpec: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]

    public init(executable: String, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }
}

public enum WebAppLauncher {
    public static func launchSpec(urlString: String, browser: String) -> WebAppLaunchSpec? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let appPath = ToolLocator.shared.appPath(named: browser),
              let bundle = Bundle(url: URL(fileURLWithPath: appPath)),
              let executable = bundle.executableURL?.path else { return nil }

        return WebAppLaunchSpec(executable: executable, arguments: arguments(url: url))
    }

    /// Split out from `launchSpec` so tests can check the argv without a browser installed.
    static func arguments(url: URL) -> [String] {
        var arguments = [
            "--app=\(url.absoluteString)",
            "--no-first-run",
            "--no-default-browser-check",
            "--window-size=1280,900",
        ]
        // Chromium keeps its windows out of the macOS accessibility tree unless
        // forced, so window managers (Amethyst) cannot see or tile web-app windows.
        let accessibilityFlag = "--force-renderer-accessibility"
        if !arguments.contains(accessibilityFlag) { arguments.append(accessibilityFlag) }
        return arguments
    }
}
