import AppKit
import Foundation
import PaletteCore
import PalettePlatform

public final class SystemProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "system",
        name: "System",
        trigger: "sys",
        isGlobal: false,
        priority: 10,
        icon: "symbol:gearshape"
    )

    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    private enum Command: String, Sendable {
        case sleep
        case sleepDisplay
        case lock
        case emptyTrash
        case restart
        case shutdown
        case reload
        case openSettings
        case openConfig
        case openProviders
        case quit
        case volumeUp
        case volumeDown
        case mute
        case unmute
        case toggleDarkMode
        case darkMode
        case lightMode
        case systemAppearance
        case wifiOn
        case wifiOff
        case screenSaver
        case logOut
    }

    private struct Entry {
        var command: Command
        var title: String
        var subtitle: String
        var icon: String
        var keywords: String
        var destructive: Bool
        var group: String
    }

    private let launcher: LauncherService
    private let bridge: HostBridge
    private let run: CommandRunner
    private let ejectCache = StaleCache<[EjectableVolume]>(ttl: 5, backoff: 15)

    public var onReload: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onOpenConfig: (() -> Void)?
    public var onOpenProviders: (() -> Void)?
    public var onQuit: (() -> Void)?

    public init(
        launcher: LauncherService,
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) }
    ) {
        self.launcher = launcher
        self.bridge = bridge
        self.run = run
    }

    private var entries: [Entry] {
        [
            Entry(command: .lock, title: "Lock Screen", subtitle: "Lock macOS", icon: "lock", keywords: "lock screen security", destructive: false, group: "Power"),
            Entry(command: .sleepDisplay, title: "Sleep Display", subtitle: "Turn the display off", icon: "display", keywords: "monitor display sleep", destructive: false, group: "Power"),
            Entry(command: .sleep, title: "Sleep", subtitle: "Put the Mac to sleep", icon: "moon.zzz", keywords: "sleep suspend", destructive: false, group: "Power"),
            Entry(command: .logOut, title: "Log Out…", subtitle: "Log out of macOS", icon: "rectangle.portrait.and.arrow.right", keywords: "logout log out sign out session", destructive: true, group: "Power"),
            Entry(command: .screenSaver, title: "Start Screen Saver", subtitle: "Start the screen saver now", icon: "moon.stars", keywords: "screensaver screen saver lock idle", destructive: false, group: "Power"),
            Entry(command: .restart, title: "Restart…", subtitle: "Restart the Mac", icon: "arrow.clockwise", keywords: "reboot restart", destructive: true, group: "Power"),
            Entry(command: .shutdown, title: "Shut Down…", subtitle: "Shut down the Mac", icon: "power", keywords: "power off shutdown", destructive: true, group: "Power"),
            Entry(command: .volumeUp, title: "Volume Up", subtitle: "Raise the output volume by 10%", icon: "speaker.wave.3", keywords: "volume up louder sound audio", destructive: false, group: "Sound"),
            Entry(command: .volumeDown, title: "Volume Down", subtitle: "Lower the output volume by 10%", icon: "speaker.wave.1", keywords: "volume down quieter sound audio", destructive: false, group: "Sound"),
            Entry(command: .mute, title: "Mute", subtitle: "Mute audio output", icon: "speaker.slash", keywords: "mute silence sound audio", destructive: false, group: "Sound"),
            Entry(command: .unmute, title: "Unmute", subtitle: "Unmute audio output", icon: "speaker.wave.2", keywords: "unmute sound audio", destructive: false, group: "Sound"),
            Entry(command: .toggleDarkMode, title: "Toggle Dark Mode", subtitle: "Switch between dark and light appearance", icon: "circle.lefthalf.filled", keywords: "dark mode light appearance theme night toggle", destructive: false, group: "Appearance"),
            Entry(command: .darkMode, title: "Dark Mode", subtitle: "Switch macOS to dark appearance", icon: "moon", keywords: "dark mode appearance night theme", destructive: false, group: "Appearance"),
            Entry(command: .lightMode, title: "Light Mode", subtitle: "Switch macOS to light appearance", icon: "sun.max", keywords: "light mode appearance day theme", destructive: false, group: "Appearance"),
            Entry(command: .systemAppearance, title: "System Appearance…", subtitle: "Set automatic appearance in System Settings", icon: "desktopcomputer", keywords: "auto system appearance schedule settings", destructive: false, group: "Appearance"),
            Entry(command: .wifiOn, title: "Wi-Fi On", subtitle: "Turn Wi-Fi on", icon: "wifi", keywords: "wifi wi-fi wireless network airport on", destructive: false, group: "Network"),
            Entry(command: .wifiOff, title: "Wi-Fi Off", subtitle: "Turn Wi-Fi off", icon: "wifi.slash", keywords: "wifi wi-fi wireless network airport off", destructive: false, group: "Network"),
            Entry(command: .emptyTrash, title: "Empty Trash", subtitle: "Permanently delete items in the Trash", icon: "trash", keywords: "trash delete empty", destructive: true, group: "Maintenance"),
            Entry(command: .reload, title: "Reload Configuration", subtitle: "Re-read config.toml, themes, and providers", icon: "arrow.triangle.2.circlepath", keywords: "reload refresh config", destructive: false, group: "Palette"),
            Entry(command: .openSettings, title: "Open Palette Settings", subtitle: "Hotkeys, appearance, providers, clipboard, and Ask", icon: "gearshape.2", keywords: "settings preferences configure options ui", destructive: false, group: "Palette"),
            Entry(command: .openConfig, title: "Open config.toml", subtitle: "Edit Palette configuration", icon: "doc.text", keywords: "config settings preferences edit", destructive: false, group: "Palette"),
            Entry(command: .openProviders, title: "Open Providers Folder", subtitle: "Add or edit provider manifests", icon: "puzzlepiece.extension", keywords: "providers extensions plugins folder", destructive: false, group: "Palette"),
            Entry(command: .quit, title: "Quit Palette", subtitle: "Stop the launcher", icon: "xmark.circle", keywords: "quit exit stop", destructive: false, group: "Palette"),
        ]
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [(item: PaletteItem, order: Int)] = []
        for (order, entry) in entries.enumerated() {
            let candidate = entry.title + " " + entry.subtitle + " " + entry.keywords
            let score: Double
            if query.isEmpty {
                score = 0
            } else if let value = Ranking.score(query: query, candidate: candidate) {
                score = value
            } else {
                continue
            }
            rows.append((item(entry, score: score), order))
        }
        let volumes = await ejectableVolumes()
        for (offset, volume) in volumes.enumerated() {
            let candidate = "Eject \(volume.name) eject unmount disk volume external removable \(volume.device) \(volume.media)"
            let score: Double
            if query.isEmpty {
                score = 0
            } else if let value = Ranking.score(query: query, candidate: candidate) {
                score = value
            } else {
                continue
            }
            rows.append((ejectItem(volume, score: score), entries.count + offset))
        }
        if !query.isEmpty {
            rows.sort { lhs, rhs in
                if abs(lhs.item.score - rhs.item.score) > 0.0001 { return lhs.item.score > rhs.item.score }
                return lhs.order < rhs.order
            }
        }
        return rows.map(\.item)
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        if action.id == "eject" {
            await eject(action.value.object)
            return
        }
        guard let raw = action.value.text, let command = Command(rawValue: raw) else { return }
        switch command {
        case .lock:
            await runAndReport(
                [SystemControls.osascript, "-e", "tell application \"System Events\" to keystroke \"q\" using {control down, command down}"],
                success: "Locking screen",
                failure: "Could not lock the screen"
            )
        case .sleepDisplay:
            await runAndReport(["/usr/bin/pmset", "displaysleepnow"], success: "Display asleep", failure: "Could not sleep the display")
        case .sleep:
            await runAndReport(["/usr/bin/pmset", "sleepnow"], success: "Sleeping", failure: "Could not put the Mac to sleep")
        case .logOut:
            guard await confirm(title: "Log Out of macOS?", message: "Open apps may be asked to save changes.") else { return }
            await runAndReport(
                [SystemControls.osascript, "-e", "tell application \"System Events\" to log out"],
                success: "Logging out",
                failure: "Could not log out"
            )
        case .screenSaver:
            await runAndReport(
                [SystemControls.open, "/System/Library/CoreServices/ScreenSaverEngine.app"],
                success: "Screen saver started",
                failure: "Could not start the screen saver"
            )
        case .restart:
            guard await confirm(title: "Restart the Mac?", message: "Open apps will be asked to quit.") else { return }
            await runAndReport(
                [SystemControls.osascript, "-e", "tell application \"System Events\" to restart"],
                success: "Restarting",
                failure: "Could not restart"
            )
        case .shutdown:
            guard await confirm(title: "Shut down the Mac?", message: "Open apps will be asked to quit.") else { return }
            await runAndReport(
                [SystemControls.osascript, "-e", "tell application \"System Events\" to shut down"],
                success: "Shutting down",
                failure: "Could not shut down"
            )
        case .volumeUp:
            await runAndReport(
                [SystemControls.osascript, "-e", SystemControls.volumeScript(delta: 10)],
                success: "Volume up",
                failure: "Could not change the volume"
            )
        case .volumeDown:
            await runAndReport(
                [SystemControls.osascript, "-e", SystemControls.volumeScript(delta: -10)],
                success: "Volume down",
                failure: "Could not change the volume"
            )
        case .mute:
            await runAndReport([SystemControls.osascript, "-e", SystemControls.muteScript], success: "Muted", failure: "Could not mute")
        case .unmute:
            await runAndReport([SystemControls.osascript, "-e", SystemControls.unmuteScript], success: "Unmuted", failure: "Could not unmute")
        case .toggleDarkMode:
            await runAppearance(script: SystemControls.toggleDarkModeScript, reportState: true)
        case .darkMode:
            await runAppearance(script: SystemControls.darkModeScript(dark: true), reportState: false, fixedSuccess: "Dark mode on")
        case .lightMode:
            await runAppearance(script: SystemControls.darkModeScript(dark: false), reportState: false, fixedSuccess: "Light mode on")
        case .systemAppearance:
            let opened = await MainActor.run { launcher.openURL(SystemControls.appearanceSettingsURL) }
            await bridge.notify(opened ? "Opened Appearance settings" : "Could not open Appearance settings")
        case .wifiOn:
            await setWiFi(on: true)
        case .wifiOff:
            await setWiFi(on: false)
        case .emptyTrash:
            guard await confirm(title: "Empty the Trash?", message: "This cannot be undone.") else { return }
            await runAndReport(
                [SystemControls.osascript, "-e", "tell application \"Finder\" to empty trash"],
                success: "Trash emptied",
                failure: "Could not empty the Trash"
            )
        case .reload:
            await MainActor.run { onReload?() }
            await bridge.notify("Reloaded configuration and providers")
        case .openSettings:
            await MainActor.run { onOpenSettings?() }
        case .openConfig:
            await MainActor.run { onOpenConfig?() }
        case .openProviders:
            await MainActor.run { onOpenProviders?() }
        case .quit:
            await MainActor.run { onQuit?() }
        }
    }

    // MARK: - Rows

    private func item(_ entry: Entry, score: Double) -> PaletteItem {
        PaletteItem(
            id: entry.command.rawValue,
            title: entry.title,
            subtitle: entry.subtitle,
            icon: .symbol(entry.icon),
            group: entry.group,
            score: score,
            actions: [
                PaletteAction(
                    id: entry.command.rawValue,
                    title: entry.title,
                    kind: .custom,
                    value: .text(entry.command.rawValue)
                ),
            ],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func ejectItem(_ volume: EjectableVolume, score: Double) -> PaletteItem {
        PaletteItem(
            id: "eject:\(volume.device):\(volume.volumeID)",
            title: "Eject \(volume.name)",
            subtitle: "Unmount /dev/\(volume.device) · \(volume.media)",
            icon: .symbol("eject"),
            badge: "DISK",
            group: "Disks",
            score: score,
            actions: [
                PaletteAction(
                    id: "eject",
                    title: "Eject \(volume.name)",
                    kind: .custom,
                    value: .object(["device": volume.device, "name": volume.name])
                ),
            ],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    // MARK: - Commands

    private func runAndReport(_ arguments: [String], success: String, failure: String, timeout: TimeInterval = 10) async {
        do {
            let result = try await run(arguments, nil, timeout)
            if result.status == 0 {
                await bridge.notify(success)
            } else {
                await bridge.notify("\(failure): \(Self.describe(result))")
            }
        } catch {
            await bridge.notify("\(failure): \(error.localizedDescription)")
        }
    }

    private func runAppearance(script: String, reportState: Bool, fixedSuccess: String? = nil) async {
        do {
            let result = try await run([SystemControls.osascript, "-e", script], nil, 8)
            guard result.status == 0 else {
                await bridge.notify("Could not change appearance: \(Self.describe(result))")
                return
            }
            guard reportState else {
                await bridge.notify(fixedSuccess ?? "Appearance changed")
                return
            }
            let read = try? await run([SystemControls.osascript, "-e", SystemControls.readDarkModeScript], nil, 8)
            if let read, read.status == 0, let dark = SystemControls.parseBool(read.stdoutString) {
                await bridge.notify(dark ? "Dark mode on" : "Light mode on")
            } else {
                await bridge.notify("Toggled dark mode")
            }
        } catch {
            await bridge.notify("Could not change appearance: \(error.localizedDescription)")
        }
    }

    private func setWiFi(on: Bool) async {
        let label = on ? "Wi-Fi on" : "Wi-Fi off"
        do {
            let ports = try await run([SystemControls.networksetup, "-listallhardwareports"], nil, 5)
            guard ports.status == 0 else {
                await bridge.notify("Could not find Wi-Fi hardware: \(Self.describe(ports))")
                return
            }
            guard let device = SystemControls.parseWiFiDevice(fromHardwarePorts: ports.stdoutString) else {
                await bridge.notify("No Wi-Fi hardware found")
                return
            }
            await runAndReport(
                SystemControls.wifiPowerArgs(device: device, on: on),
                success: label,
                failure: "Could not turn \(on ? "Wi-Fi on" : "Wi-Fi off")"
            )
        } catch {
            await bridge.notify("Could not turn \(on ? "Wi-Fi on" : "Wi-Fi off"): \(error.localizedDescription)")
        }
    }

    private func eject(_ value: [String: String]?) async {
        guard let device = value?["device"], Self.isDiskIdentifier(device) else {
            await bridge.notify("Eject failed: invalid disk identifier")
            return
        }
        let name = value?["name"].flatMap { $0.isEmpty ? nil : $0 } ?? device
        guard await confirm(title: "Eject “\(name)”?", message: "Close any open files on this volume first.") else { return }
        do {
            let result = try await run([SystemControls.diskutil, "eject", "/dev/\(device)"], nil, 15)
            if result.status == 0 {
                await ejectCache.invalidate("volumes")
                await bridge.notify("Ejected \(name)")
            } else {
                await bridge.notify("Could not eject \(name): \(Self.describe(result))")
            }
        } catch {
            await bridge.notify("Could not eject \(name): \(error.localizedDescription)")
        }
    }

    static func isDiskIdentifier(_ value: String) -> Bool {
        guard value.hasPrefix("disk") else { return false }
        let digits = value.dropFirst(4)
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func describe(_ result: ProcessResult) -> String {
        let error = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = error.split(whereSeparator: \.isNewline).first, !first.isEmpty {
            return String(first)
        }
        return "exit status \(result.status)"
    }

    private func ejectableVolumes() async -> [EjectableVolume] {
        do {
            return try await ejectCache.value(for: "volumes") {
                try await self.loadEjectableVolumes()
            }
        } catch {
            Log.shared.warn("Could not list ejectable volumes: \(error.localizedDescription)", source: "system")
            return []
        }
    }

    private func loadEjectableVolumes() async throws -> [EjectableVolume] {
        let list = try await run([SystemControls.diskutil, "list", "-plist"], nil, 5)
        guard list.status == 0 else { throw ProviderError.failed(Self.describe(list)) }
        let disks = SystemControls.candidateDisks(fromListPlist: list.stdout)
        var info: [String: Data] = [:]
        for disk in disks {
            if let result = try? await run([SystemControls.diskutil, "info", "-plist", disk], nil, 5),
               result.status == 0 {
                info[disk] = result.stdout
            }
        }
        return SystemControls.ejectableVolumes(listPlist: list.stdout, diskInfo: info)
    }

    private func confirm(title: String, message: String) async -> Bool {
        let answer = await bridge.prompt(kind: .confirm, title: "\(title) \(message)", placeholder: nil)
        return answer == "true"
    }
}
