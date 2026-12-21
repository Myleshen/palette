import Foundation
import PalettePlatform
import ServiceManagement
import PaletteCore

/// Login item and LaunchServices reconciliation, run off the main actor after
/// launch. `sfltool dumpbtm` can write more than a pipe buffer and `lsregister`
/// is a synchronous tool, so neither belongs on the launch or hotkey thread.
enum LoginItemReconciler {
    static let loginItemPathKey = "loginItemBundlePath"

    static func registerOnFirstLaunch() async {
        // Seed once: after this the Settings toggle owns the login item, so
        // turning it off sticks.
        let bundlePath = Bundle.main.bundlePath
        let isInstalled = bundlePath.hasPrefix("/Applications/")
            || bundlePath.hasPrefix(NSHomeDirectory() + "/Applications/")
        // A debug build must never become the login item or consume the seed.
        guard isInstalled else {
            Log.shared.info("Login item left alone: Palette is not running from /Applications", source: "app")
            return
        }
        let seeded = "loginItemSeeded"
        if !UserDefaults.standard.bool(forKey: seeded) {
            UserDefaults.standard.set(true, forKey: seeded)
            // mainApp reports .notFound until it has been registered at least once.
            if SMAppService.mainApp.status == .enabled {
                UserDefaults.standard.set(bundlePath, forKey: loginItemPathKey)
            } else {
                do {
                    try SMAppService.mainApp.register()
                    UserDefaults.standard.set(bundlePath, forKey: loginItemPathKey)
                    Log.shared.info("Registered login item to \(bundlePath)", source: "app")
                } catch {
                    Log.shared.warn("Could not register login item: \(error.localizedDescription)", source: "app")
                }
            }
        }
        await reconcile(currentPath: bundlePath)
    }

    /// A login item can outlive the bundle it points at (a deleted worktree
    /// build). Re-register the running /Applications copy when the recorded
    /// path is different or gone; otherwise leave the user's setting alone.
    private static func reconcile(currentPath: String) async {
        switch SMAppService.mainApp.status {
        case .enabled:
            break
        case .requiresApproval:
            Log.shared.info("Login item needs approval in System Settings; leaving it alone", source: "app")
            return
        default:
            Log.shared.info("Login item is off; leaving it alone", source: "app")
            return
        }
        var recorded = UserDefaults.standard.string(forKey: loginItemPathKey)
        if recorded == nil {
            recorded = await recordedLoginItemPath()
        }
        guard let recorded else {
            Log.shared.warn(
                "Login item is on but its recorded path is unknown; re-registering \(currentPath)",
                source: "app"
            )
            await refreshLoginItem(currentPath: currentPath)
            return
        }
        UserDefaults.standard.set(recorded, forKey: loginItemPathKey)
        if recorded == currentPath {
            Log.shared.info("Login item already points at \(currentPath)", source: "app")
            return
        }
        if FileManager.default.fileExists(atPath: recorded) {
            Log.shared.warn(
                "Login item points at \(recorded); re-registering \(currentPath)",
                source: "app"
            )
        } else {
            Log.shared.warn(
                "Login item points at a missing bundle \(recorded); re-registering \(currentPath)",
                source: "app"
            )
        }
        await refreshLoginItem(currentPath: currentPath)
    }

    private static func refreshLoginItem(currentPath: String) async {
        // The login item stores the path LaunchServices resolves for the bundle
        // id. Repointing it first stops a stale worktree path from sticking.
        await refreshLaunchServicesRecord(bundlePath: currentPath)
        do {
            try await SMAppService.mainApp.unregister()
        } catch {
            Log.shared.warn("Could not unregister the stale login item: \(error.localizedDescription)", source: "app")
        }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(currentPath, forKey: loginItemPathKey)
            Log.shared.info("Login item now points at \(currentPath)", source: "app")
        } catch {
            Log.shared.warn("Could not register the login item: \(error.localizedDescription)", source: "app")
        }
    }

    /// `lsregister -f` re-associates the bundle id with this copy, which is what
    /// the background-task record follows after a worktree build is deleted.
    private static func refreshLaunchServicesRecord(bundlePath: String) async {
        let tool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        do {
            let result = try await ProcessRunner.run([tool, "-f", bundlePath], timeout: 10)
            if result.timedOut {
                Log.shared.warn("LaunchServices record refresh timed out", source: "app")
            }
        } catch {
            Log.shared.warn("Could not refresh the LaunchServices record: \(error.localizedDescription)", source: "app")
        }
    }

    /// Reads the path the system has on file. `SMAppService` does not expose it,
    /// so ask the same tool support uses to diagnose login items. `ProcessRunner`
    /// drains the pipe while the child runs and bounds it with a timeout.
    static func recordedLoginItemPath() async -> String? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        do {
            let result = try await ProcessRunner.run(["/usr/bin/sfltool", "dumpbtm"], timeout: 5)
            guard !result.timedOut else {
                Log.shared.warn("sfltool dumpbtm timed out; login item path unknown", source: "app")
                return nil
            }
            guard result.status == 0 else { return nil }
            return recordedPath(in: result.stdoutString, bundleID: bundleID)
        } catch {
            Log.shared.warn("Could not read the recorded login item path: \(error.localizedDescription)", source: "app")
            return nil
        }
    }

    static func recordedPath(in output: String, bundleID: String) -> String? {
        let identifier = "2." + bundleID
        var currentIdentifier: String?
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Identifier: ") {
                currentIdentifier = String(trimmed.dropFirst("Identifier: ".count))
            } else if trimmed.hasPrefix("URL: "), currentIdentifier == identifier {
                let path = String(trimmed.dropFirst("URL: ".count))
                return path == "(null)" ? nil : path
            }
        }
        return nil
    }
}
