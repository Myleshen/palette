import TOMLKit
import XCTest
import PaletteCore

final class ClipboardCaptureTests: XCTestCase {
    private let ignored: Set<String> = ["com.1password.1password", "com.apple.keychainaccess"]

    func testIgnoredFrontmostAppSkipsCapture() {
        XCTAssertFalse(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: "com.1password.1password",
            ignoredApps: ignored,
            isMarkedSecret: false
        ))
    }

    func testUnlistedFrontmostAppStillCaptures() {
        XCTAssertTrue(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: "com.apple.TextEdit",
            ignoredApps: ignored,
            isMarkedSecret: false
        ))
        XCTAssertTrue(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: nil,
            ignoredApps: ignored,
            isMarkedSecret: false
        ))
    }

    func testConcealedCopyAlwaysWins() {
        // An allowed app marking one copy concealed, and an ignored app's
        // concealed copy, both stay out of history.
        XCTAssertFalse(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: "com.apple.TextEdit",
            ignoredApps: ignored,
            isMarkedSecret: true
        ))
        XCTAssertFalse(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: "com.1password.1password",
            ignoredApps: ignored,
            isMarkedSecret: true
        ))
    }

    func testIgnoredAppsRoundTripThroughConfig() throws {
        var config = PaletteConfig()
        config.clipboard.ignoredApps = ["com.1password.1password", "com.apple.Terminal"]
        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(
            rendered.contains("ignored_apps = [\"com.1password.1password\", \"com.apple.Terminal\"]"),
            rendered
        )

        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(try TOMLTable(string: rendered), diagnostics: &diagnostics)
        XCTAssertEqual(parsed.clipboard.ignoredApps, config.clipboard.ignoredApps)
        XCTAssertTrue(diagnostics.isEmpty)
    }

    func testIgnoredAppsParseDropsBlankEntries() throws {
        var config = PaletteConfig()
        config.clipboard.ignoredApps = [" com.1password.1password ", "", "com.apple.Terminal"]
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(
            try TOMLTable(string: ConfigWriter.render(config)),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(parsed.clipboard.ignoredApps, ["com.1password.1password", "com.apple.Terminal"])
    }

    func testCopyOnlyTargetsSkipTheSyntheticKeystroke() {
        let known = [
            "com.microsoft.rdc.macos",
            "com.citrix.receiver.icaviewer.mac",
            "com.parallels.desktop.console",
            "com.vmware.horizon",
        ]
        for bundleID in known {
            XCTAssertFalse(PasteTarget.synthesizesKeystroke(for: bundleID), bundleID)
        }
        XCTAssertTrue(PasteTarget.synthesizesKeystroke(for: "com.apple.Terminal"))
        XCTAssertTrue(PasteTarget.synthesizesKeystroke(for: nil))
    }

    func testPerKindLimitsRoundTripThroughConfig() throws {
        var config = PaletteConfig()
        XCTAssertEqual(config.clipboard.maxText, 5000)
        XCTAssertEqual(config.clipboard.maxImages, 50)
        XCTAssertEqual(config.clipboard.maxFiles, 20)
        XCTAssertEqual(config.clipboard.restoreAfterPaste, true)
        XCTAssertEqual(config.clipboard.autoClearSeconds, 0)
        config.clipboard.maxText = 250
        config.clipboard.maxImages = 7
        config.clipboard.maxFiles = 42

        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(rendered.contains("max_text = 250"), rendered)
        XCTAssertTrue(rendered.contains("max_images = 7"), rendered)
        XCTAssertTrue(rendered.contains("max_files = 42"), rendered)
        XCTAssertFalse(rendered.contains("max_entries"), rendered)

        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(try TOMLTable(string: rendered), diagnostics: &diagnostics)
        XCTAssertEqual(parsed.clipboard.maxText, 250)
        XCTAssertEqual(parsed.clipboard.maxImages, 7)
        XCTAssertEqual(parsed.clipboard.maxFiles, 42)
        XCTAssertTrue(diagnostics.isEmpty)
    }

    func testLegacyMaxEntriesMapsToTextAndIsDroppedOnWrite() throws {
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nmax_entries = 200"),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(parsed.clipboard.maxText, 200)
        XCTAssertEqual(parsed.clipboard.maxImages, 50)
        XCTAssertEqual(parsed.clipboard.maxFiles, 20)
        XCTAssertFalse(ConfigWriter.render(parsed).contains("max_entries"))
    }

    func testMaxTextWinsOverTheLegacyAlias() throws {
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nmax_entries = 200\nmax_text = 300"),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(parsed.clipboard.maxText, 300)
    }

    func testDefaultTemplateUsesPerKindLimits() {
        let template = ConfigLoader.defaultTOML()
        XCTAssertTrue(template.contains("max_text = 5000"), template)
        XCTAssertTrue(template.contains("max_images = 50"), template)
        XCTAssertTrue(template.contains("max_files = 20"), template)
        XCTAssertTrue(template.contains("restore_after_paste = true"), template)
        XCTAssertTrue(template.contains("auto_clear_seconds = 0"), template)
        XCTAssertFalse(template.contains("max_entries"), template)
    }

    func testSensitivePasteboardMarkersWinOverAllowedApps() {
        let allowedFrontmost = "com.apple.TextEdit"
        for marker in [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword",
        ] {
            XCTAssertFalse(
                ClipboardCapturePolicy.shouldCapture(
                    frontmostBundleID: allowedFrontmost,
                    ignoredApps: ignored,
                    pasteboardTypes: ["public.utf8-plain-text", marker]
                ),
                marker
            )
        }
        // Source is informational, and ordinary text is captured.
        XCTAssertTrue(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: allowedFrontmost,
            ignoredApps: ignored,
            pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.source"]
        ))
        XCTAssertFalse(ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: "com.1password.1password",
            ignoredApps: ignored,
            pasteboardTypes: ["public.utf8-plain-text"]
        ))
    }

    func testRestoreAndAutoClearRoundTripAndClamp() throws {
        var config = PaletteConfig()
        config.clipboard.restoreAfterPaste = false
        config.clipboard.autoClearSeconds = 45
        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(rendered.contains("restore_after_paste = false"), rendered)
        XCTAssertTrue(rendered.contains("auto_clear_seconds = 45"), rendered)

        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(try TOMLTable(string: rendered), diagnostics: &diagnostics)
        XCTAssertFalse(parsed.clipboard.restoreAfterPaste)
        XCTAssertEqual(parsed.clipboard.autoClearSeconds, 45)
        XCTAssertTrue(diagnostics.isEmpty)

        let negative = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nauto_clear_seconds = -5\n"),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(negative.clipboard.autoClearSeconds, 0)
        let huge = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nauto_clear_seconds = 9999999\n"),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(huge.clipboard.autoClearSeconds, 86_400)
        let capped = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nmax_text = 1\nmax_images = 0\n"),
            diagnostics: &diagnostics
        )
        XCTAssertEqual(capped.clipboard.maxText, 10)
        XCTAssertEqual(capped.clipboard.maxImages, 1)
    }
}
