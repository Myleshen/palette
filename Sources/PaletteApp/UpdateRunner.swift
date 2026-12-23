import Foundation
import PaletteCore

/// Runs Palette's Homebrew update outside the app and outside its embedded
/// terminal. Homebrew casks declare `uninstall quit: "dev.myleshen.palette"`,
/// so an upgrade uninstalls Palette and kills anything owned by this process;
/// the detached script survives that, finishes the install and reopens Palette.
enum UpdateRunner {
    static func updateDirectory(stateDir: URL) -> URL {
        stateDir.appendingPathComponent("update", isDirectory: true)
    }

    static func scriptURL(stateDir: URL) -> URL {
        updateDirectory(stateDir: stateDir).appendingPathComponent("run.zsh")
    }

    static func logURL(stateDir: URL) -> URL {
        stateDir.appendingPathComponent("update.log")
    }

    /// Shortens a path under the user's home for status and notification copy.
    static func displayPath(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.standardizedFileURL.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptLiteral(_ value: String) -> String {
        "\""
            + value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            + "\""
    }

    static func relaunchCommand(appName: String, bundlePath: String) -> String {
        if bundlePath.hasSuffix(".app") {
            return "/usr/bin/open \(shellQuote(bundlePath))"
        }
        return "/usr/bin/open -a \(shellQuote(appName))"
    }

    /// The exact command comes from `UpdatePolicy`; it is never rewritten here.
    static func script(
        command: String,
        logPath: String,
        appName: String = "Palette",
        bundlePath: String = Bundle.main.bundleURL.path
    ) -> String {
        let log = shellQuote(logPath)
        let failureNotification = "Palette update failed. See \(displayPath(URL(fileURLWithPath: logPath)))."
        let appleScript = "display notification \(appleScriptLiteral(failureNotification)) with title \"Palette Update\""
        return """
        #!/bin/zsh
        # Palette self-update runner. Detached so Homebrew's cask quit cannot kill it.
        set -o pipefail
        exec </dev/null
        exec >\(log) 2>&1
        export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
        cd "$HOME" || exit 1
        cleanup() { rm -f -- "$0"; }
        trap cleanup EXIT
        echo "[palette-update] $(date '+%Y-%m-%d %H:%M:%S') starting"
        echo "[palette-update] command: \(command)"
        \(command)
        status=$?
        if [ "$status" -eq 0 ]; then
          echo "[palette-update] completed; reopening \(appName)"
          \(relaunchCommand(appName: appName, bundlePath: bundlePath))
          exit 0
        fi
        echo "[palette-update] FAILED with exit status $status"
        /usr/bin/osascript -e \(shellQuote(appleScript))
        exit "$status"
        """
    }

    /// Writes the script into a 0700 directory with 0700 permissions and starts
    /// it under nohup. Returns the user-visible log URL.
    @discardableResult
    static func launch(
        command: String,
        stateDir: URL,
        appName: String = "Palette",
        bundlePath: String = Bundle.main.bundleURL.path,
        fileManager: FileManager = .default
    ) throws -> URL {
        let directory = updateDirectory(stateDir: stateDir)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let log = logURL(stateDir: stateDir)
        try? fileManager.removeItem(at: log)
        let scriptURL = scriptURL(stateDir: stateDir)
        let source = script(
            command: command,
            logPath: log.path,
            appName: appName,
            bundlePath: bundlePath
        )
        try source.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        let nohup = URL(fileURLWithPath: "/usr/bin/nohup")
        if fileManager.isExecutableFile(atPath: nohup.path) {
            process.executableURL = nohup
            process.arguments = ["/bin/zsh", scriptURL.path]
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [scriptURL.path]
        }
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        var environment = ProcessInfo.processInfo.environment
        let path = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + path
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? fileManager.removeItem(at: scriptURL)
            throw error
        }
        return log
    }
}

/// The persisted channel pin after a channel-switch install. Only an existing
/// explicit pin is rewritten; a nil pin follows the newly installed build's
/// channel, so it stays unset instead of pinning the old one.
enum UpdateChannelPin {
    static func pinnedChannel(
        configured: UpdateChannel?,
        isChannelSwitch: Bool,
        target: UpdateChannel
    ) -> UpdateChannel? {
        guard isChannelSwitch, configured != nil else { return nil }
        return target
    }

    @discardableResult
    static func apply(
        configured: inout UpdateChannel?,
        isChannelSwitch: Bool,
        target: UpdateChannel
    ) -> Bool {
        guard let pinned = pinnedChannel(
            configured: configured,
            isChannelSwitch: isChannelSwitch,
            target: target
        ) else { return false }
        configured = pinned
        return true
    }
}
