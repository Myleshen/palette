import AppKit
import Foundation
import PaletteCore
import PalettePlatform

public enum NowPlayingApp: String, CaseIterable, Sendable {
    case music
    case spotify

    public var displayName: String { self == .music ? "Music" : "Spotify" }
    public var scriptName: String { self == .music ? "Music" : "Spotify" }
    public var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
}

public enum NowPlayingPlayback: String, Sendable {
    case playing
    case paused
    case stopped
}

public struct NowPlayingState: Equatable, Sendable {
    public var playback: NowPlayingPlayback
    public var title: String
    public var artist: String
    public var album: String

    public init(playback: NowPlayingPlayback, title: String, artist: String, album: String) {
        self.playback = playback
        self.title = title
        self.artist = artist
        self.album = album
    }
}

/// AppleScript builders and output parsing for Music and Spotify, which share
/// the same scripting vocabulary.
public enum NowPlayingScript {
    public static func read(_ app: NowPlayingApp) -> String {
        """
        tell application "\(app.scriptName)"
          try
            set stateText to player state as text
            if stateText is "stopped" then return "stopped"
            return stateText & linefeed & (name of current track) & linefeed & (artist of current track) & linefeed & (album of current track)
          on error
            return "stopped"
          end try
        end tell
        """
    }

    public static func playPause(_ app: NowPlayingApp) -> String {
        "tell application \"\(app.scriptName)\" to playpause"
    }

    public static func next(_ app: NowPlayingApp) -> String {
        "tell application \"\(app.scriptName)\" to next track"
    }

    public static func previous(_ app: NowPlayingApp) -> String {
        "tell application \"\(app.scriptName)\" to previous track"
    }

    /// Reads `playing|paused|stopped` followed by title, artist and album lines.
    /// Returns nil for empty or unrecognized output.
    public static func parse(_ output: String) -> NowPlayingState? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let rawState = lines.first?.lowercased(),
              let playback = NowPlayingPlayback(rawValue: rawState) else { return nil }
        let title = lines.count > 1 ? lines[1] : ""
        let artist = lines.count > 2 ? lines[2] : ""
        let album = lines.count > 3 ? lines[3] : ""
        return NowPlayingState(playback: playback, title: title, artist: artist, album: album)
    }
}

/// The current track from Music or Spotify with play/pause, next and previous.
/// Only running players are scripted, so opening `/now` never launches an app
/// or triggers an automation prompt for one that is not in use.
public final class NowPlayingProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "now",
        name: "Now Playing",
        trigger: "now",
        isGlobal: false,
        priority: 50,
        icon: "symbol:music.note",
        keywords: ["music", "spotify", "playing", "track", "song", "media"],
        extraTriggers: ["music"]
    )

    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    private let bridge: HostBridge
    private let run: CommandRunner
    private let runningApps: @Sendable () -> [NowPlayingApp]

    public init(
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) },
        runningApps: @escaping @Sendable () -> [NowPlayingApp] = { NowPlayingProvider.systemRunningApps() }
    ) {
        self.bridge = bridge
        self.run = run
        self.runningApps = runningApps
    }

    public static func systemRunningApps() -> [NowPlayingApp] {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        let ids = Set(running)
        return NowPlayingApp.allCases.filter { ids.contains($0.bundleID) }
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let apps = runningApps()
        guard !apps.isEmpty else {
            return [Self.message(
                id: "now-idle",
                title: "Nothing is playing",
                subtitle: "Open Music or Spotify and start a track",
                icon: "music.note"
            )]
        }
        var states: [(app: NowPlayingApp, state: NowPlayingState)] = []
        var errors: [String] = []
        for app in apps {
            do {
                let result = try await run(["/usr/bin/osascript", "-e", NowPlayingScript.read(app)], nil, 6)
                if result.status == 0 {
                    if let state = NowPlayingScript.parse(result.stdoutString) {
                        states.append((app, state))
                    }
                } else {
                    errors.append("\(app.displayName): \(SystemProvider.describe(result))")
                }
            } catch {
                errors.append("\(app.displayName): \(error.localizedDescription)")
            }
        }
        let tracks = states.filter { !$0.state.title.isEmpty }
            .sorted { lhs, rhs in
                if (lhs.state.playback == .playing) != (rhs.state.playback == .playing) {
                    return lhs.state.playback == .playing
                }
                return lhs.app.rawValue < rhs.app.rawValue
            }
        if tracks.isEmpty {
            if let first = errors.first {
                return [Self.message(
                    id: "now-error",
                    title: "Could not read Now Playing",
                    subtitle: DictionaryProvider.truncate(first, to: 140),
                    icon: "exclamationmark.triangle"
                )]
            }
            return [Self.message(
                id: "now-idle",
                title: "Nothing is playing",
                subtitle: "Open Music or Spotify and start a track",
                icon: "music.note"
            )]
        }
        let limit = max(1, min(request.limit, 5))
        return tracks.prefix(limit).map { Self.item(app: $0.app, state: $0.state) }
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard let raw = action.value.object?["app"], let app = NowPlayingApp(rawValue: raw) else { return }
        let script: String
        let success: String
        let failure: String
        switch action.id {
        case "playpause":
            script = NowPlayingScript.playPause(app)
            success = "Toggled playback in \(app.displayName)"
            failure = "Could not control \(app.displayName)"
        case "next":
            script = NowPlayingScript.next(app)
            success = "Next track in \(app.displayName)"
            failure = "Could not skip in \(app.displayName)"
        case "previous":
            script = NowPlayingScript.previous(app)
            success = "Previous track in \(app.displayName)"
            failure = "Could not go back in \(app.displayName)"
        default:
            return
        }
        do {
            let result = try await run(["/usr/bin/osascript", "-e", script], nil, 6)
            if result.status == 0 {
                await bridge.notify(success)
            } else {
                await bridge.notify("\(failure): \(SystemProvider.describe(result))")
            }
        } catch {
            await bridge.notify("\(failure): \(error.localizedDescription)")
        }
    }

    private static func item(app: NowPlayingApp, state: NowPlayingState) -> PaletteItem {
        let playbackText: String
        switch state.playback {
        case .playing: playbackText = "Playing"
        case .paused: playbackText = "Paused"
        case .stopped: playbackText = "Stopped"
        }
        let info = [state.artist, state.album].filter { !$0.isEmpty }.joined(separator: " · ")
        let subtitle = [info, playbackText, app.displayName].filter { !$0.isEmpty }.joined(separator: " · ")
        let value: ActionValue = .object(["app": app.rawValue])
        let copyText = [state.title, state.artist, state.album].filter { !$0.isEmpty }.joined(separator: " — ")
        return PaletteItem(
            id: "now:\(app.rawValue)",
            title: state.title,
            subtitle: subtitle,
            icon: .symbol(state.playback == .playing ? "music.note" : "pause.circle"),
            badge: state.playback == .playing ? "PLAYING" : "PAUSED",
            group: descriptorName,
            score: state.playback == .playing ? 1_000 : 900,
            actions: [
                PaletteAction(id: "playpause", title: state.playback == .playing ? "Pause" : "Play", kind: .custom, value: value),
                PaletteAction(id: "next", title: "Next Track", kind: .custom, value: value),
                PaletteAction(id: "previous", title: "Previous Track", kind: .custom, value: value),
                PaletteAction(id: "copy-info", title: "Copy Track Info", kind: .copyText, value: .text(copyText)),
            ],
            providerID: "now",
            providerName: descriptorName
        )
    }

    private static let descriptorName = "Now Playing"

    private static func message(id: String, title: String, subtitle: String, icon: String) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            score: 10_000,
            actions: [],
            providerID: "now",
            providerName: descriptorName
        )
    }
}
