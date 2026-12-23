import AppKit
import XCTest
import PaletteCore
import PalettePlatform
@testable import PaletteApp

/// App-layer audit fixes: update runner/pin, Settings save ordering, menu key
/// routing, preview load cancellation and bounded caches.
@MainActor
final class AppAuditTests: XCTestCase {
    // MARK: - Self-update runner

    func testUpdateScriptRunsExactCommandAndRelaunchesDetached() {
        let command = UpdatePolicy.command(from: "2.0.0", toChannel: .beta)
        let logPath = "/tmp/palette state/update.log"
        let script = UpdateRunner.script(
            command: command,
            logPath: logPath,
            appName: "Palette",
            bundlePath: "/Applications/Palette.app"
        )
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh"))
        XCTAssertTrue(script.contains("exec >'/tmp/palette state/update.log' 2>&1"))
        XCTAssertTrue(script.contains(command), "the exact UpdatePolicy command runs")
        XCTAssertTrue(script.contains("/usr/bin/open '/Applications/Palette.app'"))
        XCTAssertTrue(script.contains("PATH=\"/opt/homebrew/bin:/usr/local/bin:"))
        XCTAssertTrue(script.contains("trap cleanup EXIT"))
        XCTAssertTrue(script.contains("rm -f -- \"$0\""))
        XCTAssertTrue(script.contains("/usr/bin/osascript -e"))
        XCTAssertFalse(script.contains("--zap"))
        XCTAssertTrue(script.contains("if [ \"$status\" -eq 0 ]; then"))
        XCTAssertTrue(script.contains("echo \"[palette-update] FAILED with exit status $status\""))
        XCTAssertTrue(script.contains("\"Palette update failed. See /tmp/palette state/update.log.\""))
        XCTAssertTrue(script.contains("exit \"$status\""))
    }

    func testUpdateScriptShellQuotesPathsWithQuotes() {
        let path = "/tmp/My's update/update.log"
        let script = UpdateRunner.script(
            command: "brew upgrade --cask palette",
            logPath: path,
            bundlePath: "/Applications/Palette Beta.app"
        )
        XCTAssertTrue(script.contains("'/tmp/My'\\''s update/update.log'"))
        XCTAssertFalse(script.contains("open -a Palette"), "a real app bundle is opened by path")
        XCTAssertEqual(UpdateRunner.shellQuote("a'b"), "'a'\\''b'")
    }

    func testUpdateRunnerUsesAppNameWhenNotInAppBundle() {
        let script = UpdateRunner.script(
            command: "brew upgrade --cask palette",
            logPath: "/tmp/p.log",
            appName: "Palette",
            bundlePath: "/tmp/.build/debug/Palette"
        )
        XCTAssertTrue(script.contains("/usr/bin/open -a 'Palette'"))
    }

    func testUpdateLogLivesUnderStateDirectory() {
        let state = URL(fileURLWithPath: "/tmp/palette-state", isDirectory: true)
        XCTAssertEqual(UpdateRunner.logURL(stateDir: state).lastPathComponent, "update.log")
        XCTAssertEqual(
            UpdateRunner.logURL(stateDir: state).deletingLastPathComponent().standardizedFileURL.path,
            state.standardizedFileURL.path
        )
        XCTAssertEqual(
            UpdateRunner.displayPath(URL(fileURLWithPath: "/Users/me/.local/state/palette/update.log"),
                                     home: "/Users/me"),
            "~/.local/state/palette/update.log"
        )
    }

    func testChannelPinOnlyRewritesAnExplicitPinOnSwitch() {
        var unset: UpdateChannel? = nil
        XCTAssertFalse(UpdateChannelPin.apply(
            configured: &unset,
            isChannelSwitch: true,
            target: .beta
        ))
        XCTAssertNil(unset, "an unset pin follows the newly installed build")

        var pinned: UpdateChannel? = .stable
        XCTAssertTrue(UpdateChannelPin.apply(
            configured: &pinned,
            isChannelSwitch: true,
            target: .beta
        ))
        XCTAssertEqual(pinned, .beta)

        var unchanged: UpdateChannel? = .stable
        XCTAssertFalse(UpdateChannelPin.apply(
            configured: &unchanged,
            isChannelSwitch: false,
            target: .beta
        ))
        XCTAssertEqual(unchanged, .stable, "a same-channel upgrade keeps the pin")
        XCTAssertNil(UpdateChannelPin.pinnedChannel(
            configured: nil,
            isChannelSwitch: true,
            target: .stable
        ))
    }

    // MARK: - Settings save ordering

    func testConfigFailureDoesNotWriteBookmarksOrCron() {
        var writes: [String] = []
        let outcome = SettingsPersistCoordinator.perform(
            bookmarksDirty: true,
            bookmarksBlocked: false,
            cronDirty: true,
            cronBlocked: false,
            applyConfig: { "config.toml is not valid TOML" },
            writeBookmarks: { writes.append("bookmarks") },
            writeCron: { writes.append("cron") }
        )
        XCTAssertEqual(outcome.configError, "config.toml is not valid TOML")
        XCTAssertTrue(writes.isEmpty, "side files must wait until onApply succeeds")
        XCTAssertFalse(outcome.bookmarksSaved)
        XCTAssertFalse(outcome.cronSaved)
    }

    func testSuccessfulConfigWritesBookmarksThenCron() {
        var order: [String] = []
        let outcome = SettingsPersistCoordinator.perform(
            bookmarksDirty: true,
            bookmarksBlocked: false,
            cronDirty: true,
            cronBlocked: false,
            applyConfig: {
                order.append("config")
                return nil
            },
            writeBookmarks: { order.append("bookmarks") },
            writeCron: { order.append("cron") }
        )
        XCTAssertNil(outcome.configError)
        XCTAssertTrue(outcome.bookmarksSaved)
        XCTAssertTrue(outcome.cronSaved)
        XCTAssertEqual(order, ["config", "bookmarks", "cron"])
    }

    func testBlockedOrMissingSideFilesAreSkippedAndFailuresReported() {
        var writes: [String] = []
        let blocked = SettingsPersistCoordinator.perform(
            bookmarksDirty: true,
            bookmarksBlocked: true,
            cronDirty: true,
            cronBlocked: true,
            applyConfig: { nil },
            writeBookmarks: { writes.append("bookmarks") },
            writeCron: { writes.append("cron") }
        )
        XCTAssertTrue(writes.isEmpty)
        XCTAssertFalse(blocked.bookmarksSaved)
        XCTAssertFalse(blocked.cronSaved)

        enum WriteFailure: LocalizedError {
            case disk
            var errorDescription: String? { "disk full" }
        }
        let failed = SettingsPersistCoordinator.perform(
            bookmarksDirty: true,
            bookmarksBlocked: false,
            cronDirty: true,
            cronBlocked: false,
            applyConfig: { nil },
            writeBookmarks: { throw WriteFailure.disk },
            writeCron: { writes.append("cron") }
        )
        XCTAssertNil(failed.configError, "config was still applied")
        XCTAssertNotNil(failed.bookmarksError)
        XCTAssertTrue(failed.cronSaved)
        XCTAssertEqual(writes, ["cron"])
    }


    // MARK: - Wallpaper card apply

    func testWallpaperCardSurfacesConfigSaveFailure() async {
        var applies = 0
        let flow = await ThemeCardApplyFlow.wallpaperFile(
            path: "/tmp/wall.png",
            name: "wall.png",
            config: PaletteConfig(),
            setDesktopPicture: { _ in true },
            saveConfig: { _ in throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "read-only config"]) },
            applyPalette: { _ in
                applies += 1
                return .empty
            }
        )
        XCTAssertTrue(flow.outcome.failed)
        XCTAssertTrue(flow.outcome.message.contains("could not be saved"))
        XCTAssertTrue(flow.outcome.message.contains("read-only config"))
        XCTAssertEqual(applies, 0, "the palette run is not reported as a success")
    }

    // MARK: - Palette menu keys

    private func key(
        _ code: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        characters: String? = nil,
        key: String? = nil,
        query: String = "",
        searchable: Bool = true
    ) -> PaletteMenuKeyAction {
        PaletteMenuKeyHandling.resolve(
            keyCode: code,
            modifiers: modifiers,
            characters: characters,
            key: key,
            query: query,
            searchable: searchable
        )
    }

    func testCommandKeysAreConsumedByTheMenu() {
        XCTAssertEqual(key(9, modifiers: .command, characters: "v", key: "v"), .paste)
        XCTAssertEqual(key(0, modifiers: .command, characters: "a", key: "a"), .consume)
        XCTAssertEqual(key(8, modifiers: .command, characters: "c", key: "c", query: "abc"), .copyQuery)
        XCTAssertEqual(key(8, modifiers: .command, characters: "c", key: "c"), .consume)
        XCTAssertEqual(key(7, modifiers: .command, characters: "x", key: "x", query: "abc"), .cutQuery)
        XCTAssertEqual(
            key(51, modifiers: .command, characters: "\u{7F}", key: "w", query: "abc"),
            .setQuery("")
        )
        XCTAssertEqual(key(40, modifiers: .command, characters: "k", key: "k"), .consume)
        XCTAssertEqual(
            key(9, modifiers: .command, characters: "v", key: "v", searchable: false),
            .consume
        )
    }

    func testDeadKeyAndModifierCombosAreSwallowed() {
        // A dead key first press has no composed text yet.
        XCTAssertEqual(key(14, modifiers: .option, characters: "", key: "e"), .consume)
        XCTAssertEqual(key(14, modifiers: .option, characters: nil, key: "e"), .consume)
        XCTAssertEqual(key(8, modifiers: .control, characters: "\u{3}", key: "c"), .consume)
        XCTAssertEqual(key(51, characters: nil, query: "abc"), .consume)
        XCTAssertEqual(key(51, characters: "", query: "abc"), .consume)
        XCTAssertEqual(key(51, characters: "\u{8}", query: "abc"), .setQuery("ab"))
        XCTAssertEqual(key(14, characters: "é", query: "caf"), .setQuery("café"))
        XCTAssertEqual(
            key(14, characters: "x", query: "abc", searchable: false),
            .consume
        )
    }

    func testNavigationKeysStillWinOverCommandModifiers() {
        XCTAssertEqual(key(53, modifiers: .command), .command(.cancel))
        XCTAssertEqual(key(36, modifiers: .command), .command(.confirm))
        XCTAssertEqual(key(125), .command(.down))
        XCTAssertEqual(key(126), .command(.up))
    }

    func testPastedTextBecomesSingleLineSearchQuery() {
        XCTAssertEqual(
            PaletteMenuKeyHandling.filterPastedText("hello\nworld\t!\u{7F}"),
            "hello world !"
        )
    }

    // MARK: - Preview cancellation and caches

    func testPreviewLoadGateInvalidatesOlderSelection() {
        var gate = PreviewLoadGate()
        let first = gate.begin()
        XCTAssertTrue(gate.isCurrent(first))
        let second = gate.begin()
        XCTAssertFalse(gate.isCurrent(first), "the old preview task must not overwrite the new one")
        XCTAssertTrue(gate.isCurrent(second))
    }

    func testFallbackPreviewReadCapsBytesLinesAndCharacters() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-preview-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = (0..<500).map { String(repeating: "line \($0) ", count: 20) }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let rendered = ClipboardPreviewPane.fallbackTextPreview(
            path: url.path,
            maxBytes: 2_048,
            maxLines: 10,
            maxCharacters: 120
        )
        let text = try XCTUnwrap(rendered)
        XCTAssertLessThanOrEqual(text.count, 120)
        XCTAssertLessThanOrEqual(text.split(separator: "\n", omittingEmptySubsequences: false).count, 10)
        XCTAssertFalse(text.contains("line 499"), "the whole large file is never read")
    }

    func testDisplayThumbnailKeyUsesStableDisplayID() {
        let first = CaptureDisplay(index: 1, name: "Main", width: 1728, height: 1117, displayID: 42)
        let moved = CaptureDisplay(index: 2, name: "Main", width: 1728, height: 1117, displayID: 42)
        let other = CaptureDisplay(index: 1, name: "Side", width: 1728, height: 1117, displayID: 43)
        XCTAssertEqual(DisplayThumbnailCache.key(for: first), DisplayThumbnailCache.key(for: moved))
        XCTAssertNotEqual(DisplayThumbnailCache.key(for: first), DisplayThumbnailCache.key(for: other))
        let resized = CaptureDisplay(index: 1, name: "Main", width: 2560, height: 1440, displayID: 42)
        XCTAssertNotEqual(DisplayThumbnailCache.key(for: first), DisplayThumbnailCache.key(for: resized))

        let fakeOne = CaptureDisplay(index: 1, name: "One", width: 100, height: 50)
        let fakeTwo = CaptureDisplay(index: 2, name: "Two", width: 100, height: 50)
        XCTAssertNotEqual(DisplayThumbnailCache.key(for: fakeOne), DisplayThumbnailCache.key(for: fakeTwo))
    }

    func testGalleryCacheTrimEvictsOldestEntries() {
        var order = ["a", "b", "c", "d"]
        var stored = ["a": "", "b": "", "c": "", "d": ""]
        ThemeGalleryCachePolicy.trim(&order, limit: 2) { stored.removeValue(forKey: $0) }
        XCTAssertEqual(order, ["c", "d"])
        XCTAssertEqual(Set(stored.keys), ["c", "d"])
    }

    func testKittyFontParserReadsFamilyAndSizeOffDisk() {
        let parsed = KittyFontCache.parse("""
        # comment
        font_family JetBrainsMono Nerd Font
        font_size 15.5
        """)
        XCTAssertEqual(parsed?.family, "JetBrainsMono Nerd Font")
        XCTAssertEqual(parsed?.size, 15.5)
        XCTAssertNil(KittyFontCache.parse("# font_family Commented\nfont_size 12"))
        XCTAssertEqual(KittyFontCache.parse("font_family Menlo")?.size, 13)
    }
}
