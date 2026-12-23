import XCTest
import TOMLKit
import PaletteCore
@testable import PalettePlatform
import PalettePluginSDK
import SnippetsPluginCore

private final class AutoExpandTestHost: SnippetsHost, @unchecked Sendable {
    var clipboardValue = ""
    var readCount = 0

    func readClipboard() async throws -> String {
        readCount += 1
        return clipboardValue
    }

    func writeClipboard(_ text: String) async throws {}
    func notify(_ message: String) async throws {}
}

final class SnippetAutoExpandTests: XCTestCase {
    // MARK: - Fixtures

    private func snippet(
        _ id: String,
        trigger: String?,
        _ text: String,
        keywords: [String] = []
    ) -> SnippetRecord {
        SnippetRecord(id: id, title: id, keywords: keywords, text: text, trigger: trigger)
    }

    @discardableResult
    private func feed(_ matcher: inout SnippetTriggerMatcher, _ string: String) -> SnippetTriggerMatch? {
        var match: SnippetTriggerMatch?
        for character in string {
            if let found = matcher.handle(.characters(String(character))) {
                match = found
            }
        }
        return match
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-autoexpand-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - Trigger validation

    func testTriggerNormalizationAcceptsTokensAndRejectsUnusableOnes() {
        XCTAssertEqual(SnippetTrigger.normalize(";sig"), ";sig")
        XCTAssertEqual(SnippetTrigger.normalize("  ;sig\t"), ";sig")
        XCTAssertEqual(SnippetTrigger.normalize(String(repeating: "x", count: 32)), String(repeating: "x", count: 32))
        XCTAssertNil(SnippetTrigger.normalize(nil))
        XCTAssertNil(SnippetTrigger.normalize(""))
        XCTAssertNil(SnippetTrigger.normalize("   "))
        XCTAssertNil(SnippetTrigger.normalize("\n\t"))
        XCTAssertNil(SnippetTrigger.normalize("a b"))
        XCTAssertNil(SnippetTrigger.normalize("a\tb"))
        XCTAssertNil(SnippetTrigger.normalize("si\ng"))
        XCTAssertNil(SnippetTrigger.normalize("sig\u{7F}"))
        XCTAssertNil(SnippetTrigger.normalize("sig\u{01}"))
        XCTAssertNil(SnippetTrigger.normalize(String(repeating: "x", count: 33)))
    }

    // MARK: - Matcher basics

    func testTriggerAtStartExpandsOnSpace() {
        var matcher = SnippetTriggerMatcher(snippets: [
            snippet("sig", trigger: ";sig", "Best, Myles"),
            snippet("no-trigger", trigger: nil, "Never auto"),
        ])
        XCTAssertNil(feed(&matcher, ";sig"))
        XCTAssertEqual(
            feed(&matcher, " "),
            SnippetTriggerMatch(snippetID: "sig", trigger: ";sig", template: "Best, Myles", backspaces: 4)
        )
        XCTAssertEqual(matcher.buffer, "")
        XCTAssertEqual(matcher.triggerCount, 1)
    }

    func testOnlySnippetsWithATriggerAutoExpand() {
        var matcher = SnippetTriggerMatcher(snippets: [
            snippet("keywords-only", trigger: nil, "Never", keywords: ["sig"]),
        ])
        XCTAssertNil(feed(&matcher, "sig "))
        XCTAssertEqual(matcher.triggerCount, 0)
        XCTAssertEqual(matcher.buffer, "sig ")
    }

    func testWordBoundaryAllowsStartWhitespaceAndPunctuation() {
        for prefix in ["", " ", "\t", "\n", "(", "[", "-", "\"", "a " ] {
            var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
            XCTAssertNil(feed(&matcher, prefix + ";sig"), "prefix \(prefix.debugDescription)")
            let match = feed(&matcher, " ")
            XCTAssertEqual(match?.snippetID, "s", "prefix \(prefix.debugDescription)")
        }

        // Alphanumeric and underscore immediately before the trigger are inside
        // a word, so the trigger does not fire.
        for prefix in ["my", "my_", "9", "é"] {
            var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
            XCTAssertNil(feed(&matcher, prefix + ";sig "))
        }
    }

    func testWordTriggerDoesNotMatchInsideWord() {
        for typed in ["mysig ", "my_sig ", "9sig ", "ésig "] {
            var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: "sig", "X")])
            XCTAssertNil(feed(&matcher, typed), typed)
        }
    }

    func testWordTriggerMatchesAtBoundaries() {
        for (typed, shouldMatch) in [
            ("sig ", true),
            ("hello sig ", true),
            ("(sig ", true),
            ("a-sig ", true),
            ("my_sig ", false),
            ("mysig ", false),
            ("9sig ", false),
        ] {
            var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: "sig", "X")])
            let match = feed(&matcher, typed)
            if shouldMatch {
                XCTAssertEqual(match?.snippetID, "s", typed)
            } else {
                XCTAssertNil(match, typed)
            }
        }
    }

    func testDelimitersSpaceTabNewlineAndCarriageReturn() {
        for delimiter in [" ", "\t", "\n", "\r"] {
            var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
            XCTAssertNil(feed(&matcher, ";sig"))
            XCTAssertEqual(feed(&matcher, delimiter)?.snippetID, "s", delimiter.debugDescription)
        }
    }

    func testTriggerNeedsADelimiterAndPunctuationIsNotOneByDefault() {
        var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
        XCTAssertNil(feed(&matcher, ";sig"))
        XCTAssertNil(feed(&matcher, ","))
        XCTAssertNil(feed(&matcher, " "))
        XCTAssertNil(feed(&matcher, ";sig. "))
        XCTAssertNil(feed(&matcher, ";sig!"))
    }

    func testCustomDelimiterSet() {
        var matcher = SnippetTriggerMatcher(
            snippets: [snippet("s", trigger: ";sig", "X")],
            delimiters: ","
        )
        XCTAssertNil(feed(&matcher, ";sig"))
        XCTAssertEqual(feed(&matcher, ",")?.snippetID, "s")

        var spaced = SnippetTriggerMatcher(
            snippets: [snippet("s", trigger: ";sig", "X")],
            delimiters: ","
        )
        XCTAssertNil(feed(&spaced, ";sig "))
        XCTAssertNil(feed(&spaced, ","), "the space already broke the suffix")
    }

    func testTriggerContainingADelimiterIsSkipped() {
        var matcher = SnippetTriggerMatcher(
            snippets: [snippet("s", trigger: ",,", "X")],
            delimiters: " ,"
        )
        XCTAssertEqual(matcher.triggerCount, 0)
        XCTAssertNil(feed(&matcher, ",, "))
    }

    func testEmptyDelimiterSetFallsBackToDefaults() {
        var matcher = SnippetTriggerMatcher(
            snippets: [snippet("s", trigger: "!go", "X")],
            delimiters: ""
        )
        XCTAssertEqual(feed(&matcher, "!go ")?.snippetID, "s")
    }

    // MARK: - Editing the buffer

    func testBackspaceRemovesTrackedCharacters() {
        var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
        XCTAssertNil(feed(&matcher, ";si"))
        XCTAssertNil(matcher.handle(.backspace))
        XCTAssertNil(feed(&matcher, "ig"))
        XCTAssertEqual(feed(&matcher, " ")?.snippetID, "s")

        // A typo erased before the delimiter still expands.
        XCTAssertNil(feed(&matcher, ";sigx"))
        XCTAssertNil(matcher.handle(.backspace))
        XCTAssertEqual(feed(&matcher, " ")?.snippetID, "s")

        // Backspace after a complete trigger removes the last trigger char.
        XCTAssertNil(feed(&matcher, ";sig"))
        XCTAssertNil(matcher.handle(.backspace))
        XCTAssertNil(feed(&matcher, " "))

        // Backspace on an empty buffer is harmless.
        for _ in 0..<5 { XCTAssertNil(matcher.handle(.backspace)) }
        XCTAssertEqual(matcher.buffer, "")
    }

    func testResetClearsPartialTriggerAndMatchesAgain() {
        var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
        XCTAssertNil(feed(&matcher, ";sig"))
        XCTAssertNil(matcher.handle(.reset))
        XCTAssertEqual(matcher.buffer, "")
        XCTAssertNil(feed(&matcher, " "))
        XCTAssertEqual(feed(&matcher, ";sig ")?.snippetID, "s")
    }

    func testBufferIsCappedWithoutLosingRecentBoundaryOrMatches() {
        var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
        XCTAssertNil(feed(&matcher, String(repeating: "x", count: 100)))
        XCTAssertEqual(matcher.buffer.count, SnippetTriggerMatcher.defaultMaxBuffer)
        XCTAssertNil(feed(&matcher, " ;sig"))
        XCTAssertEqual(feed(&matcher, " ")?.snippetID, "s")
        XCTAssertEqual(matcher.buffer, "")

        // A long run of letters followed by a space and the trigger still
        // expands: the boundary before `;sig` survives the cap.
        var capped = SnippetTriggerMatcher(
            snippets: [snippet("s", trigger: ";sig", "X")],
            maxBuffer: 8
        )
        XCTAssertNil(feed(&capped, String(repeating: "x", count: 50)))
        var longest = 0
        for character in " ;sig " {
            if let _ = capped.handle(.characters(String(character))) {
                // matched on the final space
            }
            longest = max(longest, capped.buffer.count)
        }
        XCTAssertLessThanOrEqual(longest, 8)
        XCTAssertEqual(capped.buffer, "")
    }

    func testSmallBufferStillRejectsATriggerInsideAWord() {
        var matcher = SnippetTriggerMatcher(
            snippets: [snippet("s", trigger: ";sig", "X")],
            maxBuffer: 16
        )
        XCTAssertNil(feed(&matcher, "my;sig"))
        XCTAssertNil(feed(&matcher, " "))
    }

    // MARK: - Multiple snippets, overlap, duplicates

    func testLongestOverlappingTriggerWins() {
        let snippets = [
            snippet("semi", trigger: ";sig", "LONG"),
            snippet("bare", trigger: "sig", "SHORT"),
            snippet("sig2", trigger: "sig2", "TWO"),
        ]
        var matcher = SnippetTriggerMatcher(snippets: snippets)
        XCTAssertEqual(feed(&matcher, ";sig ")?.snippetID, "semi")
        XCTAssertEqual(feed(&matcher, "sig ")?.snippetID, "bare")
        XCTAssertEqual(feed(&matcher, "sig2 ")?.snippetID, "sig2")
        XCTAssertEqual(feed(&matcher, " ;sig ")?.snippetID, "semi")
    }

    func testMultipleIndependentSnippetsExpandInSequence() {
        var matcher = SnippetTriggerMatcher(snippets: [
            snippet("a", trigger: ";a", "Alpha"),
            snippet("b", trigger: ":b", "Beta"),
        ])
        XCTAssertEqual(feed(&matcher, ";a ")?.snippetID, "a")
        XCTAssertEqual(feed(&matcher, ":b\t")?.snippetID, "b")
        XCTAssertEqual(feed(&matcher, "x ;a\n")?.snippetID, "a")
    }

    func testDuplicateTriggersFirstSnippetWinsDeterministically() {
        var matcher = SnippetTriggerMatcher(snippets: [
            snippet("first", trigger: ";dup", "FIRST"),
            snippet("second", trigger: " ;dup ", "SECOND"),
        ])
        XCTAssertEqual(matcher.triggerCount, 1)
        let match = feed(&matcher, ";dup ")
        XCTAssertEqual(match?.snippetID, "first")
        XCTAssertEqual(match?.template, "FIRST")
    }

    func testInvalidTriggersAreIgnoredByMatcher() {
        let snippets = [
            snippet("nil", trigger: nil, "A"),
            snippet("empty", trigger: "", "B"),
            snippet("blank", trigger: "   ", "C"),
            snippet("spaced", trigger: "a b", "D"),
            snippet("control", trigger: "a\u{7F}b", "E"),
            snippet("long", trigger: String(repeating: "x", count: 33), "F"),
        ]
        var matcher = SnippetTriggerMatcher(snippets: snippets)
        XCTAssertEqual(matcher.triggerCount, 0)
        XCTAssertNil(feed(&matcher, "a b "))
        XCTAssertNil(feed(&matcher, " "))
    }

    // MARK: - Event mapping gates

    func testKeyInputMapping() {
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 51, hasShortcutModifier: false, characters: ""),
            .backspace
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 51, hasShortcutModifier: true, characters: ""),
            .reset
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 0, hasShortcutModifier: false, characters: "a"),
            .characters("a")
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 1, hasShortcutModifier: false, characters: "S"),
            .characters("S")
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 36, hasShortcutModifier: false, characters: "\r"),
            .characters("\n")
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 48, hasShortcutModifier: false, characters: "\t"),
            .characters("\t")
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 49, hasShortcutModifier: false, characters: " "),
            .characters(" ")
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 0, hasShortcutModifier: true, characters: "v"),
            .reset
        )
        XCTAssertEqual(
            SnippetAutoExpansionPolicy.keyInput(keyCode: 0, hasShortcutModifier: false, characters: ""),
            .reset
        )
        for keyCode in [53, 117, 115, 119, 116, 121, 123, 124, 125, 126] as [Int64] {
            XCTAssertEqual(
                SnippetAutoExpansionPolicy.keyInput(keyCode: keyCode, hasShortcutModifier: false, characters: "x"),
                .reset,
                "keyCode \(keyCode)"
            )
        }
    }

    func testNavigationKeyResetsMatcher() {
        var matcher = SnippetTriggerMatcher(snippets: [snippet("s", trigger: ";sig", "X")])
        XCTAssertNil(feed(&matcher, ";sig"))
        let input = SnippetAutoExpansionPolicy.keyInput(keyCode: 123, hasShortcutModifier: false, characters: "")
        XCTAssertNil(matcher.handle(input))
        XCTAssertEqual(matcher.buffer, "")
        XCTAssertNil(feed(&matcher, " "))
    }

    func testSecureInputPaletteFrontmostSelfEventsAndInjectionAreIgnored() {
        XCTAssertTrue(SnippetAutoExpansionPolicy.shouldTrack(
            isSecureInput: false,
            paletteIsFrontmost: false,
            isSyntheticSelfEvent: false,
            isInjecting: false
        ))
        XCTAssertFalse(SnippetAutoExpansionPolicy.shouldTrack(
            isSecureInput: true,
            paletteIsFrontmost: false,
            isSyntheticSelfEvent: false,
            isInjecting: false
        ))
        XCTAssertFalse(SnippetAutoExpansionPolicy.shouldTrack(
            isSecureInput: false,
            paletteIsFrontmost: true,
            isSyntheticSelfEvent: false,
            isInjecting: false
        ))
        XCTAssertFalse(SnippetAutoExpansionPolicy.shouldTrack(
            isSecureInput: false,
            paletteIsFrontmost: false,
            isSyntheticSelfEvent: true,
            isInjecting: false
        ))
        XCTAssertFalse(SnippetAutoExpansionPolicy.shouldTrack(
            isSecureInput: false,
            paletteIsFrontmost: false,
            isSyntheticSelfEvent: false,
            isInjecting: true
        ))

        XCTAssertFalse(SnippetAutoExpansionPolicy.shouldInject(isSecureInput: true, paletteIsFrontmost: false))
        XCTAssertFalse(SnippetAutoExpansionPolicy.shouldInject(isSecureInput: false, paletteIsFrontmost: true))
        XCTAssertTrue(SnippetAutoExpansionPolicy.shouldInject(isSecureInput: false, paletteIsFrontmost: false))
    }

    func testExpanderServiceStaysStoppedWhenDisabledAndDoesNotCrashWithoutTap() {
        let service = SnippetAutoExpander()
        service.configure(
            enabled: false,
            snippets: [snippet("s", trigger: ";sig", "X")],
            delimiters: " \t\n"
        )
        XCTAssertFalse(service.isRunning)
        XCTAssertFalse(service.isInjecting)
        service.reload(snippets: [], delimiters: " \t\n")
        service.stop()
        service.stop()
        XCTAssertFalse(service.isRunning)
    }

    // MARK: - Placeholders and cursor

    func testExpandWithCursorKeepsTextAndReportsCursorPosition() {
        let expanded = SnippetExpansion.expandWithCursor(
            "{{date}}|{{clipboard}}|{{home}}|{{user}}|{{unknown}}|{{cursor}}",
            now: Date(timeIntervalSince1970: 0),
            clipboard: "copy",
            home: "/home/test",
            user: "tester"
        )
        XCTAssertFalse(expanded.text.contains("{{cursor}}"))
        XCTAssertTrue(expanded.text.contains("|copy|/home/test|tester|{{unknown}}|"))
        XCTAssertEqual(expanded.cursorUTF16Offset, expanded.text.utf16.count)
        XCTAssertEqual(
            expanded.text,
            SnippetExpansion.expand(
                "{{date}}|{{clipboard}}|{{home}}|{{user}}|{{unknown}}|{{cursor}}",
                now: Date(timeIntervalSince1970: 0),
                clipboard: "copy",
                home: "/home/test",
                user: "tester"
            )
        )

        let middle = SnippetExpansion.expandWithCursor("Hi {{cursor}}!")
        XCTAssertEqual(middle.text, "Hi !")
        XCTAssertEqual(middle.cursorUTF16Offset, 3)

        let multiple = SnippetExpansion.expandWithCursor("a{{cursor}}b{{cursor}}")
        XCTAssertEqual(multiple.text, "ab")
        XCTAssertEqual(multiple.cursorUTF16Offset, 1)

        let none = SnippetExpansion.expandWithCursor("plain")
        XCTAssertEqual(none.text, "plain")
        XCTAssertNil(none.cursorUTF16Offset)

        let unicode = SnippetExpansion.expandWithCursor("😀{{cursor}}é", clipboard: "")
        XCTAssertEqual(unicode.text, "😀é")
        XCTAssertEqual(unicode.cursorUTF16Offset, 2)
    }

    func testInjectionPlanSplitsAtCursor() {
        let base = SnippetTriggerMatch(snippetID: "s", trigger: ";sig", template: "", backspaces: 4)

        var match = base
        match.template = "hello {{cursor}} world"
        let middle = SnippetInjection.plan(for: match, clipboard: "", now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(middle.backspaces, 4)
        XCTAssertEqual(middle.text, "hello  world")
        XCTAssertEqual(middle.cursorUTF16Offset, 6)
        XCTAssertEqual(middle.leftArrows, 6) // " world"

        match.template = "Best"
        let end = SnippetInjection.plan(for: match)
        XCTAssertEqual(end.text, "Best")
        XCTAssertNil(end.cursorUTF16Offset)
        XCTAssertEqual(end.leftArrows, 0)

        match.template = "{{cursor}}end"
        XCTAssertEqual(SnippetInjection.plan(for: match).leftArrows, 3)

        match.template = "end{{cursor}}"
        let atEnd = SnippetInjection.plan(for: match)
        XCTAssertEqual(atEnd.cursorUTF16Offset, 3)
        XCTAssertEqual(atEnd.leftArrows, 0)

        match.template = "top{{cursor}}\nbottom"
        let newline = SnippetInjection.plan(for: match)
        XCTAssertEqual(newline.text, "top\nbottom")
        XCTAssertEqual(newline.leftArrows, 7)

        match.template = "{{cursor}}😀!"
        XCTAssertEqual(SnippetInjection.plan(for: match).leftArrows, 2)

        match.template = "{{clipboard}}{{cursor}}!"
        let clipboard = SnippetInjection.plan(for: match, clipboard: "hi")
        XCTAssertEqual(clipboard.text, "hi!")
        XCTAssertEqual(clipboard.cursorUTF16Offset, 2)
        XCTAssertEqual(clipboard.leftArrows, 1)

        match.template = "a{{cursor}}b{{cursor}}"
        let repeated = SnippetInjection.plan(for: match)
        XCTAssertEqual(repeated.text, "ab")
        XCTAssertEqual(repeated.leftArrows, 1)

        match.template = "{{cursor}}"
        let empty = SnippetInjection.plan(for: match)
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.leftArrows, 0)
        XCTAssertEqual(empty.cursorUTF16Offset, 0)
    }

    func testInjectionPlanPlaceholdersUseClipboardAtExpansionTime() {
        var match = SnippetTriggerMatch(snippetID: "s", trigger: ";m", template: "{{clipboard}} {{uuid}}", backspaces: 2)
        let plan = SnippetInjection.plan(
            for: match,
            clipboard: "clip-value",
            now: Date(timeIntervalSince1970: 0),
            home: "/h",
            user: "u"
        )
        XCTAssertTrue(plan.text.hasPrefix("clip-value "))
        XCTAssertFalse(plan.text.contains("{{clipboard}}"))
        XCTAssertFalse(plan.text.contains("{{uuid}}"))
        XCTAssertEqual(plan.backspaces, 2)
        XCTAssertEqual(plan.leftArrows, 0)

        match.template = "x{{clipboard}}y"
        let inline = SnippetInjection.plan(for: match, clipboard: "line1\nline2", now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(inline.text, "xline1\nline2y")
    }

    func testInjectionChunksRespectUTF16LimitAndGraphemes() {
        XCTAssertEqual(SnippetInjection.chunks(of: ""), [])
        XCTAssertEqual(SnippetInjection.chunks(of: "hello"), ["hello"])
        XCTAssertEqual(
            SnippetInjection.chunks(of: String(repeating: "a", count: 20)),
            [String(repeating: "a", count: 20)]
        )
        XCTAssertEqual(
            SnippetInjection.chunks(of: String(repeating: "a", count: 21)),
            [String(repeating: "a", count: 20), "a"]
        )
        XCTAssertEqual(SnippetInjection.chunks(of: String(repeating: "a", count: 40)).count, 2)

        let mixed = String(repeating: "a", count: 19) + "😀b"
        let mixedChunks = SnippetInjection.chunks(of: mixed)
        XCTAssertEqual(mixedChunks, [String(repeating: "a", count: 19), "😀b"])
        XCTAssertEqual(mixedChunks.joined(), mixed)

        let family = "👨‍👩‍👧‍👦"
        let emoji = family + family + "x"
        let emojiChunks = SnippetInjection.chunks(of: emoji, maxUTF16Length: 20)
        XCTAssertEqual(emojiChunks.joined(), emoji)
        XCTAssertTrue(emojiChunks.allSatisfy { $0.utf16.count <= 20 })
        XCTAssertTrue(emojiChunks.allSatisfy { !$0.isEmpty })

        // A single grapheme wider than the ceiling still travels as one chunk.
        let long = "😀😀"
        XCTAssertEqual(SnippetInjection.chunks(of: long, maxUTF16Length: 1), ["😀", "😀"])

        let plan = SnippetInjection.plan(
            for: SnippetTriggerMatch(snippetID: "s", trigger: ";x", template: "a\nb {{cursor}}c", backspaces: 2)
        )
        XCTAssertEqual(SnippetInjection.chunks(of: plan.text).joined(), plan.text)
        XCTAssertEqual(plan.leftArrows, 1)
    }

    // MARK: - Config

    func testSnippetsConfigDefaultsAndRoundTrip() throws {
        let defaults = PaletteConfig().snippets
        XCTAssertFalse(defaults.autoExpand)
        XCTAssertEqual(defaults.delimiters, " \t\n")
        XCTAssertEqual(defaults.delimiters, SnippetsConfig.defaultDelimiters)

        var diagnostics: [Diagnostic] = []
        let defaultTOML = try TOMLTable(string: ConfigLoader.defaultTOML())
        let parsedDefault = try ConfigLoader.parse(defaultTOML, diagnostics: &diagnostics)
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")
        XCTAssertFalse(parsedDefault.snippets.autoExpand)
        XCTAssertEqual(parsedDefault.snippets.delimiters, " \t\n")
        XCTAssertTrue(ConfigLoader.defaultTOML().contains("[snippets]"))
        XCTAssertTrue(ConfigLoader.defaultTOML().contains("auto_expand = false"))

        var config = PaletteConfig()
        config.snippets.autoExpand = true
        config.snippets.delimiters = " \t\n,;"
        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(rendered.contains("[snippets]"), rendered)
        XCTAssertTrue(rendered.contains("auto_expand = true"), rendered)
        XCTAssertTrue(rendered.contains("delimiters = \" \\t\\n,;\""), rendered)

        var roundTripDiagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(
            try TOMLTable(string: rendered),
            diagnostics: &roundTripDiagnostics
        )
        XCTAssertTrue(roundTripDiagnostics.isEmpty, "\(roundTripDiagnostics.map(\.message))")
        XCTAssertTrue(parsed.snippets.autoExpand)
        XCTAssertEqual(parsed.snippets.delimiters, " \t\n,;")
        XCTAssertEqual(parsed.snippets, config.snippets)
        XCTAssertEqual(parsed.clipboard, config.clipboard)
    }

    func testSnippetsConfigParsingEdgeCases() throws {
        var diagnostics: [Diagnostic] = []
        let explicit = try ConfigLoader.parse(
            try TOMLTable(string: "[snippets]\nauto_expand = true\ndelimiters = \" ,\""),
            diagnostics: &diagnostics
        )
        XCTAssertTrue(diagnostics.isEmpty)
        XCTAssertTrue(explicit.snippets.autoExpand)
        XCTAssertEqual(explicit.snippets.delimiters, " ,")

        var emptyDiagnostics: [Diagnostic] = []
        let emptyDelimiters = try ConfigLoader.parse(
            try TOMLTable(string: "[snippets]\ndelimiters = \"\""),
            diagnostics: &emptyDiagnostics
        )
        XCTAssertEqual(emptyDelimiters.snippets.delimiters, " \t\n")
        XCTAssertFalse(emptyDelimiters.snippets.autoExpand)

        var badDiagnostics: [Diagnostic] = []
        let wrongType = try ConfigLoader.parse(
            try TOMLTable(string: "snippets = \"nope\""),
            diagnostics: &badDiagnostics
        )
        XCTAssertFalse(wrongType.snippets.autoExpand)
        XCTAssertEqual(wrongType.snippets.delimiters, " \t\n")
        XCTAssertTrue(badDiagnostics.contains {
            $0.level == .error && $0.message.contains("[snippets]")
        })
    }

    // MARK: - SnippetStore trigger persistence

    func testSnippetStoreRoundTripsTrigger() throws {
        let url = try makeTempDir().appendingPathComponent("config/snippets.toml")
        let store = SnippetStore(fileURL: url)
        let record = SnippetRecord(
            id: "0-Sig",
            title: "Sig",
            keywords: ["mail"],
            text: "Best",
            language: "markdown",
            trigger: ";sig"
        )
        let plain = SnippetRecord(id: "1-Plain", title: "Plain", keywords: [], text: "plain")
        try store.save([record, plain])
        let raw = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(raw.contains("trigger = \";sig\""), raw)
        XCTAssertEqual(try store.load(), [record, plain])
        let rendered = SnippetStore.render([record, plain])
        XCTAssertEqual(rendered, raw)
        XCTAssertFalse(SnippetStore.render([plain]).contains("trigger"))

        // File-side validation: surrounding spaces are trimmed, unusable
        // triggers are ignored rather than breaking the whole file.
        let dir = try makeTempDir()
        let manual = dir.appendingPathComponent("snippets.toml")
        try """
        [[snippet]]
        title = "Padded"
        trigger = "  ;p  "
        text = "P"

        [[snippet]]
        title = "Blank"
        trigger = "   "
        text = "B"

        [[snippet]]
        title = "Spaced"
        trigger = "a b"
        text = "S"

        [[snippet]]
        title = "Long"
        trigger = "\(String(repeating: "x", count: 33))"
        text = "L"
        """.write(to: manual, atomically: true, encoding: .utf8)
        let loaded = try SnippetStore(fileURL: manual).load()
        XCTAssertEqual(loaded.map(\.trigger), [";p", nil, nil, nil])
        XCTAssertEqual(loaded.map(\.id), ["0-Padded", "1-Blank", "2-Spaced", "3-Long"])
    }

    func testSnippetStoreSaveValidatesAndPreservesTriggerAcrossReindex() throws {
        let store = SnippetStore(fileURL: try makeTempDir().appendingPathComponent("snippets.toml"))
        let first = try store.save(
            id: nil,
            title: "First",
            text: "one",
            keywords: ["k"],
            language: nil,
            trigger: "  ;one "
        )
        XCTAssertEqual(first.trigger, ";one")
        let second = try store.save(
            id: nil,
            title: "Second",
            text: "two",
            keywords: [],
            language: nil,
            trigger: ";two"
        )
        XCTAssertEqual(second.trigger, ";two")

        let updated = try store.save(
            id: second.id,
            title: "Second Renamed",
            text: "two!",
            keywords: [],
            language: nil,
            trigger: ";deux"
        )
        XCTAssertEqual(updated.trigger, ";deux")
        XCTAssertEqual(try store.load().map(\.trigger), [";one", ";deux"])

        // Omitting the trigger clears it; an empty string clears it too.
        let cleared = try store.save(
            id: "0-First",
            title: "First",
            text: "one",
            keywords: [],
            language: nil
        )
        XCTAssertNil(cleared.trigger)
        let clearedEmpty = try store.save(
            id: "0-First",
            title: "First",
            text: "one",
            keywords: [],
            language: nil,
            trigger: "   "
        )
        XCTAssertNil(clearedEmpty.trigger)

        XCTAssertThrowsError(try store.save(
            id: nil,
            title: "Bad",
            text: "x",
            keywords: [],
            language: nil,
            trigger: "two words"
        )) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTrigger)
        }
        XCTAssertThrowsError(try store.save([
            SnippetRecord(id: "0-Nul", title: "Nul", text: "x", trigger: "a\u{00}b"),
        ])) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidContent)
        }

        let removed = try store.delete(id: "0-First")
        XCTAssertNil(removed.trigger)
        let remaining = try store.load()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.title, "Second Renamed")
        XCTAssertEqual(remaining.first?.trigger, ";deux")
        XCTAssertEqual(remaining.first?.id, "0-Second Renamed")
    }

    // MARK: - Snippets plugin core

    func testSnippetsCoreLoadsTriggerAndIgnoresInvalidOnes() async throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("snippets.toml")
        try """
        [[snippet]]
        title = "Signature"
        keywords = ["mail"]
        trigger = " ;sig "
        text = "Best, {{user}}"

        [[snippet]]
        title = "No Trigger"
        keywords = ["plain"]
        text = "plain"

        [[snippet]]
        title = "Bad Trigger"
        trigger = "has space"
        text = "bad"
        """.write(to: url, atomically: true, encoding: .utf8)
        let core = SnippetsCore(fileURL: url)
        let snippets = core.load()
        XCTAssertEqual(snippets.map(\.trigger), [";sig", nil, nil])
        let rows = try await core.search(query: ";sig", isBound: true, host: AutoExpandTestHost())
        XCTAssertEqual(rows.map(\.id), ["snip:0-Signature"])

        // Trigger is searchable even though keywords stay intact.
        let byKeyword = try await core.search(query: "mail", isBound: true, host: AutoExpandTestHost())
        XCTAssertEqual(byKeyword.map(\.id), ["snip:0-Signature"])
        XCTAssertEqual(snippets[0].keywords, ["mail"])
    }

    func testSnippetsCoreSaveTriggerRoundTripAndValidation() async throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("snippets.toml")
        let core = SnippetsCore(fileURL: url)
        let host = AutoExpandTestHost()

        _ = try core.capabilitySave(params: .object([
            "title": .string("Signature"),
            "keywords": .array([.string("mail")]),
            "trigger": .string(" ;sig "),
            "text": .string("Best {{cursor}}"),
        ]))
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(onDisk.contains("trigger = \";sig\""), onDisk)
        XCTAssertEqual(core.load().first?.trigger, ";sig")

        // Omitting trigger preserves it on update.
        _ = try core.capabilitySave(params: .object([
            "id": .string("snip:0-Signature"),
            "title": .string("Signature 2"),
            "text": .string("Best {{cursor}}!"),
        ]))
        XCTAssertEqual(core.load().first?.trigger, ";sig")
        XCTAssertEqual(core.load().first?.keywords, ["mail"])

        // Changing it replaces it.
        _ = try core.capabilitySave(params: .object([
            "id": .string("snip:0-Signature 2"),
            "title": .string("Signature 2"),
            "trigger": .string(":mail"),
            "text": .string("Best {{cursor}}!"),
        ]))
        XCTAssertEqual(core.load().first?.trigger, ":mail")

        // Invalid trigger is rejected without touching the file.
        let before = try String(contentsOf: url, encoding: .utf8)
        do {
            _ = try core.capabilitySave(params: .object([
                "id": .string("snip:0-Signature 2"),
                "title": .string("Signature 2"),
                "trigger": .string("two words"),
                "text": .string("nope"),
            ]))
            XCTFail("invalid trigger must be rejected")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), before)

        do {
            _ = try core.capabilitySave(params: .object([
                "title": .string("Bad"),
                "trigger": .int(3),
                "text": .string("x"),
            ]))
            XCTFail("non-string trigger must be rejected")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }

        // Null and empty string both clear the trigger.
        _ = try core.capabilitySave(params: .object([
            "id": .string("snip:0-Signature 2"),
            "title": .string("Signature 2"),
            "trigger": .null,
            "text": .string("Best {{cursor}}!"),
        ]))
        XCTAssertNil(core.load().first?.trigger)
        _ = try core.capabilitySave(params: .object([
            "id": .string("snip:0-Signature 2"),
            "title": .string("Signature 2"),
            "trigger": .string("  "),
            "text": .string("Best {{cursor}}!"),
        ]))
        XCTAssertNil(core.load().first?.trigger)

        let list = try await core.capabilityList(params: .object(["query": .string("mail")]), host: host)
        XCTAssertEqual(list["items"]?.arrayValue?.count, 1)
    }

    func testExpansionAndTriggerMatcherWorkTogether() {
        let snippets = [
            SnippetRecord(id: "0-Sig", title: "Sig", text: "Best, {{user}}{{cursor}}", trigger: ";sig"),
        ]
        var matcher = SnippetTriggerMatcher(snippets: snippets)
        XCTAssertNil(feed(&matcher, "Hi ;sig"))
        let match = feed(&matcher, " ")
        XCTAssertEqual(match?.snippetID, "0-Sig")
        let plan = SnippetInjection.plan(
            for: match!,
            clipboard: "ignored",
            home: "/h",
            user: "Myles"
        )
        XCTAssertEqual(plan.backspaces, 4)
        XCTAssertEqual(plan.text, "Best, Myles")
        XCTAssertEqual(plan.leftArrows, 0)
        XCTAssertEqual(plan.cursorUTF16Offset, plan.text.utf16.count)
    }
}
