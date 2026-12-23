import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

final class NowPlayingProviderTests: XCTestCase {
    func testScriptsTargetMusicAndSpotify() {
        for app in NowPlayingApp.allCases {
            let read = NowPlayingScript.read(app)
            XCTAssertTrue(read.contains("tell application \"\(app.scriptName)\""))
            XCTAssertTrue(read.contains("player state"))
            XCTAssertTrue(read.contains("name of current track"))
            XCTAssertEqual(NowPlayingScript.playPause(app), "tell application \"\(app.scriptName)\" to playpause")
            XCTAssertEqual(NowPlayingScript.next(app), "tell application \"\(app.scriptName)\" to next track")
            XCTAssertEqual(NowPlayingScript.previous(app), "tell application \"\(app.scriptName)\" to previous track")
        }
        XCTAssertEqual(NowPlayingApp.music.bundleID, "com.apple.Music")
        XCTAssertEqual(NowPlayingApp.spotify.bundleID, "com.spotify.client")
    }

    func testParseReadsPlaybackAndTrackLines() {
        let playing = NowPlayingScript.parse("playing\nBohemian Rhapsody\nQueen\nA Night at the Opera\n")
        XCTAssertEqual(playing, NowPlayingState(playback: .playing, title: "Bohemian Rhapsody", artist: "Queen", album: "A Night at the Opera"))

        let paused = NowPlayingScript.parse("paused\nSong\n\nAlbum")
        XCTAssertEqual(paused?.playback, .paused)
        XCTAssertEqual(paused?.title, "Song")
        XCTAssertEqual(paused?.artist, "")
        XCTAssertEqual(paused?.album, "Album")

        let stopped = NowPlayingScript.parse("stopped\n")
        XCTAssertEqual(stopped?.playback, .stopped)
        XCTAssertEqual(stopped?.title, "")

        XCTAssertNil(NowPlayingScript.parse(""))
        XCTAssertNil(NowPlayingScript.parse("something else\nSong"))
    }

    func testParseWithoutTrackLinesHasEmptyTitle() {
        let state = NowPlayingScript.parse("playing")
        XCTAssertEqual(state, NowPlayingState(playback: .playing, title: "", artist: "", album: ""))
    }

    func testNoRunningPlayerShowsIdleRowWithoutScripting() async throws {
        let recorder = UtilityCommandRecorder()
        let provider = NowPlayingProvider(
            bridge: UtilityBridge(),
            run: { args, _, _ in try await recorder.run(args) },
            runningApps: { [] }
        )
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.map(\.id), ["now-idle"])
        XCTAssertEqual(items.first?.subtitle, "Open Music or Spotify and start a track")
        let calls = await recorder.recorded()
        XCTAssertTrue(calls.isEmpty, "no Apple events when no player is running")
    }

    func testPlayingTrackRowShowsArtistAlbumStateAndActions() async throws {
        let bridge = UtilityBridge()
        let recorder = UtilityCommandRecorder { _ in
            utilityResult(stdout: "playing\nBohemian Rhapsody\nQueen\nA Night at the Opera\n")
        }
        let provider = NowPlayingProvider(
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) },
            runningApps: { [.music] }
        )
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(item.id, "now:music")
        XCTAssertEqual(item.title, "Bohemian Rhapsody")
        XCTAssertEqual(item.subtitle, "Queen · A Night at the Opera · Playing · Music")
        XCTAssertEqual(item.badge, "PLAYING")
        XCTAssertEqual(item.actions.map(\.id), ["playpause", "next", "previous", "copy-info"])
        XCTAssertEqual(item.actions[0].title, "Pause")
        XCTAssertEqual(item.actions[0].value.object?["app"], "music")
        XCTAssertEqual(item.actions[3].kind, .copyText)
        XCTAssertEqual(item.actions[3].value.text, "Bohemian Rhapsody — Queen — A Night at the Opera")
    }

    func testPausedTrackOffersPlayAndPlayingSortsFirst() async throws {
        let recorder = UtilityCommandRecorder { args in
            let script = args.last ?? ""
            if script.contains("tell application \"Music\"") {
                return utilityResult(stdout: "paused\nPaused Song\nArtist\n")
            }
            return utilityResult(stdout: "playing\nSpotify Song\nSinger\nAlbum\n")
        }
        let provider = NowPlayingProvider(
            bridge: UtilityBridge(),
            run: { args, _, _ in try await recorder.run(args) },
            runningApps: { [.music, .spotify] }
        )
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.map(\.id), ["now:spotify", "now:music"])
        XCTAssertEqual(items.last?.actions.first?.title, "Play")
        XCTAssertEqual(items.last?.badge, "PAUSED")
        XCTAssertEqual(items.last?.subtitle, "Artist · Paused · Music")
    }

    func testStoppedOrEmptyTrackShowsIdleRow() async throws {
        let recorder = UtilityCommandRecorder { _ in utilityResult(stdout: "stopped\n") }
        let provider = NowPlayingProvider(
            bridge: UtilityBridge(),
            run: { args, _, _ in try await recorder.run(args) },
            runningApps: { [.music] }
        )
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.map(\.id), ["now-idle"])
    }

    func testAppleScriptFailureShowsErrorRow() async throws {
        let recorder = UtilityCommandRecorder { _ in
            utilityResult(1, stderr: "execution error: Not authorized to send Apple events to Music. (-1743)\n")
        }
        let provider = NowPlayingProvider(
            bridge: UtilityBridge(),
            run: { args, _, _ in try await recorder.run(args) },
            runningApps: { [.music] }
        )
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        let row = try XCTUnwrap(items.first)
        XCTAssertEqual(row.id, "now-error")
        XCTAssertTrue(row.title.contains("Could not read Now Playing"))
        XCTAssertTrue(row.subtitle?.contains("Music:") == true)
        XCTAssertTrue(row.subtitle?.contains("-1743") == true)
    }

    func testActivateSendsTheRightCommandAndReportsOutcome() async throws {
        let bridge = UtilityBridge()
        let recorder = UtilityCommandRecorder()
        let provider = NowPlayingProvider(
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) },
            runningApps: { [.spotify] }
        )
        let item = PaletteItem(id: "now:spotify", title: "Song", providerID: "now")
        let action = PaletteAction(id: "next", title: "Next Track", kind: .custom, value: .object(["app": "spotify"]))
        try await provider.activate(item, action: action)
        var calls = await recorder.recorded()
        XCTAssertEqual(calls.last, ["/usr/bin/osascript", "-e", "tell application \"Spotify\" to next track"])
        var messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Next track in Spotify"])

        await recorder.setHandler { _ in utilityResult(1, stderr: "Not authorized\n") }
        try await provider.activate(item, action: action)
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Could not skip in Spotify: Not authorized")
    }
}
