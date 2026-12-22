import Foundation
import TOMLKit
import XCTest
@testable import PaletteCore
@testable import PalettePlatform
import SnippetsPluginCore

/// Hardening coverage from the audit: quoting, defaults, parsing limits,
/// traversal rejection, cache invalidation and permission tightening.
final class CoreAuditTests: XCTestCase {
    private func tempDir(_ label: String = "core-audit") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - Config quoting and defaults

    func testConfigQuoteEscapesControlCharactersAndRoundTrips() throws {
        var config = PaletteConfig()
        let tricky = "line\r\n\ttab\u{01}\u{7F}\"quote\"\\slash"
        config.hotkey = tricky
        config.searchPlaceholder = tricky
        config.clipboard.ignoredApps = [tricky]

        let rendered = ConfigWriter.render(config)
        let table = try TOMLTable(string: rendered)
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertEqual(parsed.hotkey, tricky)
        XCTAssertEqual(parsed.searchPlaceholder, tricky)
        XCTAssertEqual(parsed.clipboard.ignoredApps, [tricky])
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")
    }

    func testThemingConfigQuoteEscapesControlCharactersAndRoundTrips() throws {
        var config = ThemingConfig()
        let tricky = "theme\r\t\u{01}\u{7F}\"quoted\"\\name"
        config.theme = tricky
        config.wallpaperDirectory = tricky

        let table = try TOMLTable(string: config.render())
        let parsed = ThemingConfig.parse(table.table("theming")!)
        XCTAssertEqual(parsed.theme, tricky)
        XCTAssertEqual(parsed.wallpaperDirectory, tricky)
    }

    func testCronConfigQuoteEscapesControlCharactersAndRoundTrips() throws {
        let root = try tempDir("cron-quote")
        let url = root.appendingPathComponent("cron.toml")
        let tricky = "printf 'a\r\n\tb'\u{01}\u{7F}\"c\"\\"
        let script = CronScript(
            id: "quoting",
            name: "Quote\r\t\u{01}\u{7F}\"test\"",
            command: tricky,
            schedule: "0 9 * * *",
            shell: "/bin/sh",
            cwd: "",
            keep: 5,
            enabled: true
        )
        try CronConfigStore.save([script], to: url)
        let loaded = CronConfigLoader.load(from: url)
        XCTAssertNil(loaded.parseError)
        XCTAssertEqual(loaded.config.scripts.count, 1)
        XCTAssertEqual(loaded.config.scripts.first?.name, script.name)
        XCTAssertEqual(loaded.config.scripts.first?.command, tricky)
    }

    func testDefaultIgnoredAppsCoverPasswordManagers() throws {
        let ignored = PaletteConfig().clipboard.ignoredApps
        XCTAssertEqual(ignored, ClipboardConfig.defaultIgnoredApps)
        for bundleID in [
            "com.1password.1password",
            "com.bitwarden.desktop",
            "com.apple.Passwords",
            "com.apple.keychainaccess",
        ] {
            XCTAssertTrue(ignored.contains(bundleID), "missing default ignored app \(bundleID)")
        }

        let table = try TOMLTable(string: ConfigLoader.defaultTOML())
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertEqual(parsed.clipboard.ignoredApps, ignored)
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")

        // An explicit empty list still means the user wants no ignored apps.
        var explicitDiagnostics: [Diagnostic] = []
        let explicit = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nignored_apps = []\n"),
            diagnostics: &explicitDiagnostics
        )
        XCTAssertEqual(explicit.clipboard.ignoredApps, [])
        XCTAssertTrue(explicitDiagnostics.isEmpty)
    }

    func testWrongTOMLTypesReportDiagnosticsInsteadOfSilentlyDefaulting() throws {
        var clipboardDiagnostics: [Diagnostic] = []
        let badClipboard = try ConfigLoader.parse(
            try TOMLTable(string: "[clipboard]\nignored_apps = \"com.example\"\n"),
            diagnostics: &clipboardDiagnostics
        )
        XCTAssertEqual(badClipboard.clipboard.ignoredApps, ClipboardConfig.defaultIgnoredApps)
        XCTAssertTrue(clipboardDiagnostics.contains {
            $0.level == .error && $0.message.contains("ignored_apps")
        })

        var tableDiagnostics: [Diagnostic] = []
        _ = try ConfigLoader.parse(
            try TOMLTable(string: "clipboard = \"not a table\"\n"),
            diagnostics: &tableDiagnostics
        )
        XCTAssertTrue(tableDiagnostics.contains {
            $0.level == .error && $0.message.contains("[clipboard]")
        })

        var arrayDiagnostics: [Diagnostic] = []
        _ = try ConfigLoader.parse(
            try TOMLTable(string: "tools_path = \"not an array\"\n"),
            diagnostics: &arrayDiagnostics
        )
        XCTAssertTrue(arrayDiagnostics.contains {
            $0.level == .error && $0.message.contains("tools_path")
        })

        let root = try tempDir("cron-wrong-type")
        let cronURL = root.appendingPathComponent("cron.toml")
        try "scripts = \"not an array\"\n".write(to: cronURL, atomically: true, encoding: .utf8)
        let cron = CronConfigLoader.load(from: cronURL)
        XCTAssertNotNil(cron.parseError)
        XCTAssertTrue(cron.config.scripts.isEmpty)
        XCTAssertTrue(cron.diagnostics.contains { $0.level == .error && $0.message.contains("scripts") })
    }

    // MARK: - Cron schedule overflow

    func testHugeCronStepDoesNotOverflow() throws {
        let ranged = try CronSchedule.parse("1-5/9223372036854775807 * * * *")
        XCTAssertEqual(ranged.minutes, [1])

        let wildcard = try CronSchedule.parse("*/9223372036854775807 * * * *")
        XCTAssertEqual(wildcard.minutes, [0])

        XCTAssertThrowsError(try CronSchedule.parse("*/999999999999999999999999 * * * *"))
    }

    // MARK: - Scope directory-only globs

    func testTrailingSlashGlobMatchesOnlyDirectories() throws {
        let directoryRule = try XCTUnwrap(GlobRule(pattern: "build/", isInclude: false))
        XCTAssertTrue(directoryRule.directoryOnly)
        XCTAssertTrue(directoryRule.matches("build", isDirectory: true))
        XCTAssertTrue(directoryRule.matches("src/build", isDirectory: true))
        XCTAssertFalse(directoryRule.matches("build", isDirectory: false))
        XCTAssertFalse(directoryRule.matches("src/build", isDirectory: false))

        let plainRule = try XCTUnwrap(GlobRule(pattern: "build", isInclude: false))
        XCTAssertFalse(plainRule.directoryOnly)
        XCTAssertTrue(plainRule.matches("build", isDirectory: false))
        XCTAssertTrue(plainRule.matches("build", isDirectory: true))

        let matcher = ScopeMatcher(scope: Scope(roots: ["/tmp"], exclude: ["build/"]))
        XCTAssertFalse(matcher.allows(path: "/tmp/build", isDirectory: true))
        XCTAssertTrue(matcher.allows(path: "/tmp/build", isDirectory: false))
    }

    // MARK: - Theme traversal, cache stamps and catalogue cache

    func testThemeLoaderRejectsTraversalAndSymlinkEscapes() throws {
        let root = try tempDir("theme-traversal")
        let themes = root.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let secret = root.appendingPathComponent("secret.toml")
        try "name = \"Secret\"\n[palette]\nbg = \"#123456\"\n"
            .write(to: secret, atomically: true, encoding: .utf8)

        ThemeLoader.resetCachesForTesting()
        for name in ["../secret", "..", ".", "sub/../secret", "nested/secret", "a\\b"] {
            let result = ThemeLoader.load(
                name: name,
                themesDirectory: themes,
                bundledThemesDirectory: nil
            )
            XCTAssertEqual(result.theme.palette.bg, Theme.defaultDark.palette.bg, name)
            XCTAssertTrue(
                result.diagnostics.contains { $0.message.contains("invalid name") },
                "expected invalid-name diagnostic for \(name), got \(result.diagnostics.map(\.message))"
            )
            XCTAssertNil(
                ThemeLoader.themeID(for: name, themesDirectory: themes, bundledThemesDirectory: nil),
                name
            )
        }

        let childURL = themes.appendingPathComponent("child.toml")
        try "name = \"Child\"\nextends = \"../secret\"\n[palette]\nfg = \"#ffffff\"\n"
            .write(to: childURL, atomically: true, encoding: .utf8)
        let child = ThemeLoader.load(
            name: "child",
            themesDirectory: themes,
            bundledThemesDirectory: nil
        )
        XCTAssertEqual(child.theme.palette.bg, Theme.defaultDark.palette.bg)
        XCTAssertTrue(child.diagnostics.contains { $0.message.contains("invalid name") })

        let linkURL = themes.appendingPathComponent("link.toml")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: secret)
        let linked = ThemeLoader.load(
            name: "link",
            themesDirectory: themes,
            bundledThemesDirectory: nil
        )
        XCTAssertEqual(linked.theme.palette.bg, Theme.defaultDark.palette.bg)
        XCTAssertTrue(linked.diagnostics.contains { $0.message.contains("invalid name") })
    }

    func testThemeCacheInvalidatesWhenAParentThemeChanges() throws {
        let root = try tempDir("theme-parent")
        let themes = root.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let parent = themes.appendingPathComponent("parent.toml")
        let child = themes.appendingPathComponent("child.toml")
        try "name = \"Parent\"\n[palette]\nbg = \"#112233\"\n"
            .write(to: parent, atomically: true, encoding: .utf8)
        try "name = \"Child\"\nextends = \"parent\"\n"
            .write(to: child, atomically: true, encoding: .utf8)

        ThemeLoader.resetCachesForTesting()
        let first = ThemeLoader.load(
            name: "child",
            themesDirectory: themes,
            bundledThemesDirectory: nil
        )
        XCTAssertEqual(first.theme.palette.bg, "#112233")

        try "name = \"Parent\"\n[palette]\nbg = \"#445566\"\n"
            .write(to: parent, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(5)],
            ofItemAtPath: parent.path
        )
        let second = ThemeLoader.load(
            name: "child",
            themesDirectory: themes,
            bundledThemesDirectory: nil
        )
        XCTAssertEqual(second.theme.palette.bg, "#445566")
        XCTAssertGreaterThan(ThemeLoader.fullParseCountForTesting, 1)
    }

    func testThemeCatalogCacheReusesListingUntilAThemeChanges() throws {
        let root = try tempDir("theme-catalog-cache")
        let themes = root.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let file = themes.appendingPathComponent("custom-one.toml")
        try "name = \"Custom One\"\n".write(to: file, atomically: true, encoding: .utf8)

        ThemeLoader.resetCachesForTesting()
        let first = ThemeLoader.catalog(themesDirectory: themes, bundledThemesDirectory: nil)
        XCTAssertTrue(first.contains { $0.name == "custom-one" && $0.displayName == "Custom One" })
        XCTAssertEqual(ThemeLoader.catalogCallCountForTesting, 1)

        let second = ThemeLoader.catalog(themesDirectory: themes, bundledThemesDirectory: nil)
        XCTAssertEqual(second, first)
        XCTAssertEqual(ThemeLoader.catalogCallCountForTesting, 1)

        try "name = \"Custom Renamed\"\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(5)],
            ofItemAtPath: file.path
        )
        let third = ThemeLoader.catalog(themesDirectory: themes, bundledThemesDirectory: nil)
        XCTAssertTrue(third.contains { $0.name == "custom-one" && $0.displayName == "Custom Renamed" })
        XCTAssertEqual(ThemeLoader.catalogCallCountForTesting, 2)
    }

    // MARK: - Timer duration

    func testTimerDurationRejectsInvalidComponentsAndHugeValues() {
        XCTAssertNil(TimerDuration.parse("1:90:00"))
        XCTAssertNil(TimerDuration.parse("0:60:00"))
        XCTAssertNil(TimerDuration.parse("1:60"))
        XCTAssertNil(TimerDuration.parse("999999999999999999999999"))
        XCTAssertNil(TimerDuration.parse("999999999999999999999999:00"))
        XCTAssertNil(TimerDuration.parse("999999999999999999999999h"))
        XCTAssertNil(TimerDuration.parse("999999999999999999999999m"))
        XCTAssertNil(TimerDuration.parse("1e999m"))

        XCTAssertEqual(TimerDuration.parse("1:30:00"), 5400)
        XCTAssertEqual(TimerDuration.parse("25:00"), 1500)
        XCTAssertNil(TimerDuration.parse("100000000000000000000000"))
        // Formatting and labels clamp instead of trapping on overflow.
        XCTAssertFalse(TimerDuration.format(.infinity).isEmpty)
        XCTAssertFalse(TimerDuration.label(.infinity).isEmpty)
        XCTAssertEqual(TimerDuration.format(1500), "25:00")
        XCTAssertEqual(TimerDuration.label(5400), "1 hour 30 minutes")
    }

    // MARK: - Process secrets

    func testSanitizedEnvironmentDropsLinkwardenToken() {
        let clean = ProcessRunner.sanitizedEnvironment([
            "LINKWARDEN_TOKEN": "secret-token",
            "OPENCODE_GO_API_KEY": "ask-key",
            "BW_SESSION": "bw-session",
            "SAFE_VALUE": "kept",
        ])
        XCTAssertNil(clean["LINKWARDEN_TOKEN"])
        XCTAssertNil(clean["OPENCODE_GO_API_KEY"])
        XCTAssertNil(clean["BW_SESSION"])
        XCTAssertEqual(clean["SAFE_VALUE"], "kept")
        XCTAssertTrue(ProcessRunner.secretEnvironmentNames.contains("LINKWARDEN_TOKEN"))
    }

    // MARK: - Plugin installer and manifest safety

    func testPluginInstallOnlyAllowsOrdinaryGitTransports() throws {
        for spec in [
            "git+https://example.test/acme/plugin.git",
            "git+ssh://git@example.test/acme/plugin.git",
            "git+git@example.test:acme/plugin.git",
            "git+file:///tmp/plugin",
            "git+/tmp/plugin",
        ] {
            XCTAssertEqual(
                try PalettePluginInstaller.gitURL(from: spec),
                String(spec.dropFirst("git+".count)),
                spec
            )
        }

        for spec in [
            "git+ext::sh -c touch /tmp/pwned",
            "git+fd::3",
            "git+git://example.test/acme/plugin.git",
            "git+http://example.test/acme/plugin.git",
            "git+relative/plugin",
            "git+",
            "git+-u/tmp/evil",
            "git+ssh://-oProxyCommand=evil",
            "https://example.test/acme/plugin.git",
        ] {
            XCTAssertThrowsError(try PalettePluginInstaller.gitURL(from: spec), spec)
        }
    }

    // MARK: - Updates

    func testSemanticVersionBuildMetadataAndStrictPrereleaseOrder() throws {
        XCTAssertEqual(try XCTUnwrap(SemanticVersion("1.0.0+foo-bar")), SemanticVersion("1.0.0"))
        XCTAssertEqual(
            try XCTUnwrap(SemanticVersion("1.0.0-beta.1+build.5")).description,
            "1.0.0-beta.1"
        )
        XCTAssertNil(SemanticVersion("1.0.0-beta.01"))
        XCTAssertNil(SemanticVersion("1.0.0-01"))
        XCTAssertNil(SemanticVersion("1.0.0+"))
        XCTAssertNil(SemanticVersion("1.0.0+foo..bar"))

        let beta1 = try XCTUnwrap(SemanticVersion("1.0.0-beta.1"))
        let beta2 = try XCTUnwrap(SemanticVersion("1.0.0-beta.2"))
        let beta10 = try XCTUnwrap(SemanticVersion("1.0.0-beta.10"))
        XCTAssertLessThan(beta1, beta2)
        XCTAssertLessThan(beta2, beta10)

        let huge1 = try XCTUnwrap(SemanticVersion("1.0.0-beta.999999999999999999999999"))
        let huge2 = try XCTUnwrap(SemanticVersion("1.0.0-beta.1000000000000000000000000"))
        XCTAssertLessThan(huge1, huge2)

        let versions = [
            "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-beta", "1.0.0-beta.1",
            "1.0.0-beta.10", "1.0.0", "1.0.1",
        ].compactMap { SemanticVersion($0) }
        XCTAssertEqual(versions.count, 7)
        for i in versions.indices {
            for j in versions.indices {
                let less = versions[i] < versions[j]
                let greater = versions[j] < versions[i]
                let equal = versions[i] == versions[j]
                XCTAssertEqual([less, greater, equal].filter { $0 }.count, 1, "\(versions[i]) vs \(versions[j])")
            }
        }

        XCTAssertTrue(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.1",
            selectedChannel: .stable,
            targetVersion: "2.25.0"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "2.25.0",
            selectedChannel: .stable,
            targetVersion: "3.0.0-beta.2"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.2",
            selectedChannel: .beta,
            targetVersion: "3.0.0-beta.1"
        ))
    }

    // MARK: - Launcher URL allowlist

    @MainActor
    func testLauncherURLAllowlistIsCentralized() {
        XCTAssertTrue(LauncherService.isAllowedOpenURL("https://example.test/path"))
        XCTAssertTrue(LauncherService.isAllowedOpenURL("http://example.test/path"))
        XCTAssertTrue(LauncherService.isAllowedOpenURL("mailto:user@example.test"))
        XCTAssertFalse(LauncherService.isAllowedOpenURL("file:///tmp/evil"))
        XCTAssertFalse(LauncherService.isAllowedOpenURL("javascript:alert(1)"))
        XCTAssertFalse(LauncherService.isAllowedOpenURL("not a url"))
    }

    // MARK: - Logging, snippets and secret storage

    func testLogFlushWritesAllQueuedLines() throws {
        let url = try tempDir("log").appendingPathComponent("palette.log")
        Log.shared.configure(url: url)
        for index in 0..<25 {
            Log.shared.info("audit-line-\(index)", source: "audit")
        }
        Log.shared.flush()
        let text = try String(contentsOf: url, encoding: .utf8)
        for index in 0..<25 {
            XCTAssertTrue(text.contains("audit-line-\(index)\n"), "missing line \(index)")
        }
        XCTAssertEqual(text.components(separatedBy: "INFO [audit]").count - 1, 25)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testSnippetExpansionMatchesFormatterOutput() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        let datetime = DateFormatter()
        datetime.dateFormat = "yyyy-MM-dd HH:mm"
        let expected = "\(date.string(from: now))|\(time.string(from: now))|\(datetime.string(from: now))|"
        XCTAssertEqual(
            SnippetExpansion.expand(
                "{{date}}|{{time}}|{{datetime}}|{{cursor}}",
                now: now,
                clipboard: "ignored",
                home: "/home/test",
                user: "tester"
            ),
            expected
        )
        XCTAssertEqual(
            SnippetExpansion.expand("Best, {{user}} {{clipboard}}", clipboard: "clip", user: "me"),
            "Best, me clip"
        )
    }

    func testSnippetsCoreCacheInvalidatesWhenTheFileChanges() throws {
        let root = try tempDir("snippets-cache")
        let url = root.appendingPathComponent("snippets.toml")
        try "[[snippet]]\ntitle = \"One\"\ntext = \"first\"\n"
            .write(to: url, atomically: true, encoding: .utf8)
        let core = SnippetsCore(fileURL: url)
        XCTAssertEqual(core.load().map(\.title), ["One"])
        try "[[snippet]]\ntitle = \"Two\"\ntext = \"second and longer text\"\n"
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(core.load().map(\.title), ["Two"])
    }

    func testCrashReporterPrecreatesOwnerOnlyLog() throws {
        let root = try tempDir("crash")
        let support = root.appendingPathComponent("support", isDirectory: true)
        let log = support.appendingPathComponent("crash.log")
        CrashReporter.install(url: log)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: log.path)
        XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: support.path)
        XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testEncryptedSecretStoreTightensDirectoryAndFilePermissions() throws {
        let root = try tempDir("secret-store")
        let configDir = root.appendingPathComponent("config", isDirectory: true)
        let supportDir = root.appendingPathComponent("support", isDirectory: true)
        let oldConfig = ProcessInfo.processInfo.environment["PALETTE_CONFIG_DIR"]
        let oldSupport = ProcessInfo.processInfo.environment["PALETTE_SUPPORT_DIR"]
        setenv("PALETTE_CONFIG_DIR", configDir.path, 1)
        setenv("PALETTE_SUPPORT_DIR", supportDir.path, 1)
        defer {
            if let oldConfig { setenv("PALETTE_CONFIG_DIR", oldConfig, 1) } else { unsetenv("PALETTE_CONFIG_DIR") }
            if let oldSupport { setenv("PALETTE_SUPPORT_DIR", oldSupport, 1) } else { unsetenv("PALETTE_SUPPORT_DIR") }
        }

        let store = EncryptedSecretStore(
            queueLabel: "test.audit.secret-store",
            valuesFileName: "audit-values.bin",
            keyFileName: "audit-key.bin",
            source: "audit",
            displayName: "Audit secret"
        )
        XCTAssertTrue(store.save("secret-value", for: "account"))
        XCTAssertEqual(store.value(for: "account"), "secret-value")

        let manager = FileManager.default
        for (url, expected) in [
            (configDir, 0o700),
            (supportDir, 0o700),
            (configDir.appendingPathComponent("audit-values.bin"), 0o600),
            (supportDir.appendingPathComponent("audit-key.bin"), 0o600),
        ] {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            XCTAssertEqual(
                ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1),
                expected,
                url.path
            )
        }
    }
}
