import XCTest
import TOMLKit
@testable import PaletteApp
@testable import PaletteCore

final class UpdateTests: XCTestCase {
    func testSemanticVersionOrdersReleases() throws {
        let current = try XCTUnwrap(SemanticVersion("2.18.0"))
        let next = try XCTUnwrap(SemanticVersion("2.18.1"))
        let later = try XCTUnwrap(SemanticVersion("2.19.0"))
        XCTAssertLessThan(current, next)
        XCTAssertLessThan(next, later)
        XCTAssertEqual(current, SemanticVersion("2.18.0"))
        XCTAssertFalse(UpdatePolicy.isNewer("2.18.0", than: "2.18.0"))
        XCTAssertTrue(UpdatePolicy.isNewer("2.18.1", than: "2.18.0"))
    }

    func testSemanticVersionAcceptsVPrefixAndShortTags() throws {
        XCTAssertEqual(try XCTUnwrap(SemanticVersion("v2.18.1")), SemanticVersion("2.18.1"))
        XCTAssertEqual(try XCTUnwrap(SemanticVersion("V2.18.1")), SemanticVersion("2.18.1"))
        XCTAssertEqual(try XCTUnwrap(SemanticVersion("2.18"))?.description, "2.18.0")
        // Build metadata is ignored for precedence.
        XCTAssertEqual(try XCTUnwrap(SemanticVersion("2.18.1+42")), SemanticVersion("2.18.1"))
    }

    func testSemanticVersionOrdersPrereleasesBelowRelease() throws {
        let alpha = try XCTUnwrap(SemanticVersion("2.19.0-alpha.1"))
        let beta = try XCTUnwrap(SemanticVersion("2.19.0-beta.2"))
        let betaLater = try XCTUnwrap(SemanticVersion("2.19.0-beta.10"))
        let release = try XCTUnwrap(SemanticVersion("2.19.0"))
        XCTAssertLessThan(alpha, beta)
        XCTAssertLessThan(beta, betaLater)   // numeric identifiers compare by value
        XCTAssertLessThan(betaLater, release)
        XCTAssertFalse(UpdatePolicy.isNewer("2.19.0-beta.2", than: "2.19.0"))
        XCTAssertTrue(UpdatePolicy.isNewer("2.19.0", than: "2.19.0-beta.2"))
    }

    func testSemanticVersionRejectsMalformedTags() {
        for raw in ["", "v", "banana", "1.2.x", "1.2.3.4", "2.18.0-", "2.18..1", "-1.0.0"] {
            XCTAssertNil(SemanticVersion(raw), "\(raw) should not parse")
        }
    }

    func testAutomaticCheckWaitsTwelveHours() {
        XCTAssertEqual(UpdatePolicy.checkInterval, 12 * 60 * 60)
        let now = Date()
        XCTAssertTrue(UpdatePolicy.isCheckDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdatePolicy.isCheckDue(
            lastCheck: now.addingTimeInterval(-11 * 60 * 60),
            now: now
        ))
        XCTAssertTrue(UpdatePolicy.isCheckDue(
            lastCheck: now.addingTimeInterval(-13 * 60 * 60),
            now: now
        ))
    }

    func testUpdateNoticeDismissalIsPerVersion() {
        XCTAssertTrue(UpdatePolicy.shouldShowNotice(version: "2.18.1", dismissedVersion: nil))
        XCTAssertFalse(UpdatePolicy.shouldShowNotice(version: "2.18.1", dismissedVersion: "2.18.1"))
        XCTAssertTrue(UpdatePolicy.shouldShowNotice(version: "2.18.2", dismissedVersion: "2.18.1"))
    }

    func testNotificationIsOncePerVersion() {
        XCTAssertTrue(UpdatePolicy.shouldNotify(version: "2.18.1", lastNotified: nil))
        XCTAssertFalse(UpdatePolicy.shouldNotify(version: "2.18.1", lastNotified: "2.18.1"))
        XCTAssertTrue(UpdatePolicy.shouldNotify(version: "2.18.2", lastNotified: "2.18.1"))
    }

    func testBrewCommandUsesChannelCask() {
        XCTAssertEqual(
            UpdatePolicy.brewCommand(for: "2.25.0"),
            "brew update && brew upgrade --cask palette"
        )
        XCTAssertEqual(
            UpdatePolicy.brewCommand(for: "3.0.0-beta.1"),
            "brew update && brew upgrade --cask palette@beta"
        )
        XCTAssertEqual(UpdatePolicy.copyBrewCommand(for: "2.25.0"), "brew upgrade --cask palette")
        XCTAssertEqual(
            UpdatePolicy.copyBrewCommand(for: "3.0.0-beta.1"),
            "brew upgrade --cask palette@beta"
        )
        XCTAssertFalse(UpdatePolicy.isPrerelease("3.0.0"))
        XCTAssertTrue(UpdatePolicy.isPrerelease("3.0.0-beta.1"))
        XCTAssertEqual(UpdatePolicy.caskName(for: "3.0.0"), "palette")
        XCTAssertEqual(UpdatePolicy.caskName(for: "3.0.0-beta.1"), "palette@beta")
    }

    func testFailureBackoffGrowsAndCaps() {
        XCTAssertEqual(UpdatePolicy.retryDelay(failures: 0), 0)
        XCTAssertEqual(UpdatePolicy.retryDelay(failures: 1), 15 * 60)
        XCTAssertEqual(UpdatePolicy.retryDelay(failures: 2), 30 * 60)
        XCTAssertEqual(UpdatePolicy.retryDelay(failures: 20), UpdatePolicy.checkInterval)
        let now = Date()
        XCTAssertFalse(UpdatePolicy.isRetryAllowed(retryAfter: now.addingTimeInterval(60), now: now))
        XCTAssertTrue(UpdatePolicy.isRetryAllowed(retryAfter: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(UpdatePolicy.isRetryAllowed(retryAfter: nil, now: now))
    }

    func testReleasePayloadParsingSkipsMalformedAnswers() {
        let json = #"{"tag_name":"v2.18.1","html_url":"https://github.com/Myleshen/palette/releases/tag/v2.18.1"}"#
        let release = UpdatePolicy.parseRelease(Data(json.utf8))
        XCTAssertEqual(release?.tag, "v2.18.1")
        XCTAssertEqual(release?.version.description, "2.18.1")
        XCTAssertEqual(release?.url.absoluteString, "https://github.com/Myleshen/palette/releases/tag/v2.18.1")

        XCTAssertNil(UpdatePolicy.parseRelease(Data(#"{"tag_name":"nightly"}"#.utf8)))
        XCTAssertNil(UpdatePolicy.parseRelease(Data("not json".utf8)))
    }

    func testReleaseListParsingFiltersDraftsAndSelectsHighestVersion() {
        let json = #"""
        [
          {"tag_name":"v3.0.0-beta.2","html_url":"https://example.test/beta2","draft":false,"prerelease":true},
          {"tag_name":"v3.0.0-beta.10","html_url":"https://example.test/beta10","draft":true,"prerelease":true},
          {"tag_name":"v3.0.0-alpha.1","html_url":"https://example.test/alpha1","draft":false,"prerelease":false},
          {"tag_name":"v2.25.0","html_url":"https://example.test/stable","draft":false,"prerelease":false},
          {"tag_name":"nightly","html_url":"https://example.test/bad","draft":false,"prerelease":true},
          {"tag_name":"v3.0.0-beta.1","html_url":"https://example.test/beta1","draft":false,"prerelease":true}
        ]
        """#
        let data = Data(json.utf8)
        let include = UpdatePolicy.parseReleases(data, includePrereleases: true)
        XCTAssertEqual(include?.version.description, "3.0.0-beta.2")
        XCTAssertEqual(include?.url.absoluteString, "https://example.test/beta2")
        let stableOnly = UpdatePolicy.parseReleases(data, includePrereleases: false)
        XCTAssertEqual(stableOnly?.version.description, "2.25.0")
        XCTAssertEqual(stableOnly?.url.absoluteString, "https://example.test/stable")
        XCTAssertNil(UpdatePolicy.parseReleases(Data("not json".utf8), includePrereleases: true))
        XCTAssertNil(UpdatePolicy.parseReleases(Data("[]".utf8), includePrereleases: true))
    }

    func testReleaseListStableSupersedesPrereleaseOnBetaChannel() {
        let json = #"""
        [
          {"tag_name":"v3.0.0-beta.1","html_url":"https://example.test/beta1","draft":false,"prerelease":true},
          {"tag_name":"v3.0.0","html_url":"https://example.test/stable","draft":false,"prerelease":false}
        ]
        """#
        let release = UpdatePolicy.parseReleases(Data(json.utf8), includePrereleases: true)
        XCTAssertEqual(release?.version.description, "3.0.0")
        XCTAssertEqual(release?.url.absoluteString, "https://example.test/stable")
    }

    func testUpdateConfigRoundTrips() throws {
        var config = PaletteConfig()
        XCTAssertTrue(config.updates.automatic)
        XCTAssertNil(config.updates.channel)
        config.updates.automatic = false

        let table = try TOMLTable(string: ConfigWriter.render(config))
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertFalse(parsed.updates.automatic)
        XCTAssertNil(parsed.updates.channel)
        XCTAssertTrue(diagnostics.isEmpty)

        XCTAssertTrue(ConfigLoader.defaultTOML().contains("[updates]"))
        XCTAssertTrue(ConfigLoader.defaultTOML().contains("# channel = \"stable\""))
    }

    func testUpdateConfigChannelParsesRendersAndRoundTrips() throws {
        var config = PaletteConfig()
        XCTAssertFalse(ConfigWriter.render(config).contains("channel ="))

        config.updates.channel = .beta
        let render = ConfigWriter.render(config)
        XCTAssertTrue(render.contains("channel = \"beta\""))

        let table = try TOMLTable(string: render)
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertEqual(parsed.updates.channel, .beta)
        XCTAssertTrue(parsed.updates.automatic)
        XCTAssertTrue(diagnostics.isEmpty)

        let upper = try TOMLTable(string: "[updates]\nchannel = \"BETA\"\nautomatic = false\n")
        let parsedUpper = try ConfigLoader.parse(upper, diagnostics: &diagnostics)
        XCTAssertEqual(parsedUpper.updates.channel, .beta)
        XCTAssertFalse(parsedUpper.updates.automatic)
        XCTAssertTrue(diagnostics.isEmpty)

        let invalid = try TOMLTable(string: "[updates]\nchannel = \"nightly\"\n")
        let parsedInvalid = try ConfigLoader.parse(invalid, diagnostics: &diagnostics)
        XCTAssertNil(parsedInvalid.updates.channel)
        XCTAssertTrue(diagnostics.contains {
            $0.level == .warning && $0.message.contains("channel")
        })
    }

    func testUpdateChannelDefaultsAndNames() {
        XCTAssertEqual(UpdateChannel.allCases, [.stable, .beta])
        XCTAssertEqual(UpdateChannel.stable.title, "Stable")
        XCTAssertEqual(UpdateChannel.beta.title, "Beta")
        XCTAssertEqual(UpdatePolicy.installedChannel(for: "2.25.0"), .stable)
        XCTAssertEqual(UpdatePolicy.installedChannel(for: "3.0.0-beta.1"), .beta)
        XCTAssertEqual(UpdatePolicy.effectiveChannel(configured: nil, currentVersion: "2.25.0"), .stable)
        XCTAssertEqual(UpdatePolicy.effectiveChannel(configured: nil, currentVersion: "3.0.0-beta.1"), .beta)
        XCTAssertEqual(UpdatePolicy.effectiveChannel(configured: .stable, currentVersion: "3.0.0-beta.1"), .stable)
        XCTAssertEqual(UpdatePolicy.effectiveChannel(configured: .beta, currentVersion: "2.25.0"), .beta)
        XCTAssertEqual(UpdatePolicy.caskName(for: .stable), "palette")
        XCTAssertEqual(UpdatePolicy.caskName(for: .beta), "palette@beta")
    }

    func testTargetAwareCommandsChooseUpgradeOrSwitch() {
        XCTAssertEqual(
            UpdatePolicy.command(from: "2.25.0", to: "2.26.0"),
            "brew update && brew upgrade --cask palette"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "2.25.0", to: "2.26.0", includeUpdate: false),
            "brew upgrade --cask palette"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "3.0.0-beta.1", to: "3.0.0-beta.2"),
            "brew update && brew upgrade --cask palette@beta"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "3.0.0-beta.1", to: "3.0.0-beta.2", includeUpdate: false),
            "brew upgrade --cask palette@beta"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "2.25.0", to: "3.0.0-beta.1"),
            "brew update && brew uninstall --cask palette && brew install --cask Myleshen/tap/palette@beta"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "2.25.0", to: "3.0.0-beta.1", includeUpdate: false),
            "brew uninstall --cask palette && brew install --cask Myleshen/tap/palette@beta"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "3.0.0-beta.1", to: "2.26.0"),
            "brew update && brew uninstall --cask palette@beta && brew install --cask Myleshen/tap/palette"
        )
        XCTAssertEqual(
            UpdatePolicy.command(from: "3.0.0-beta.1", to: "2.26.0", includeUpdate: false),
            "brew uninstall --cask palette@beta && brew install --cask Myleshen/tap/palette"
        )
        XCTAssertFalse(UpdatePolicy.command(from: "2.25.0", to: "3.0.0-beta.1").contains("--zap"))
        XCTAssertTrue(UpdatePolicy.isChannelSwitch(currentVersion: "2.25.0", targetVersion: "3.0.0-beta.1"))
        XCTAssertTrue(UpdatePolicy.isChannelSwitch(currentVersion: "3.0.0-beta.1", targetVersion: "2.26.0"))
        XCTAssertFalse(UpdatePolicy.isChannelSwitch(currentVersion: "2.25.0", targetVersion: "2.26.0"))
        XCTAssertFalse(UpdatePolicy.isChannelSwitch(currentVersion: "3.0.0-beta.1", targetVersion: "3.0.0-beta.2"))
    }

    func testShouldOfferHandlesNewerAndCrossChannelTargets() {
        XCTAssertTrue(UpdatePolicy.shouldOffer(
            currentVersion: "2.25.0", selectedChannel: .stable, targetVersion: "2.26.0"
        ))
        XCTAssertTrue(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.1", selectedChannel: .beta, targetVersion: "3.0.0-beta.2"
        ))
        XCTAssertTrue(UpdatePolicy.shouldOffer(
            currentVersion: "2.25.0", selectedChannel: .beta, targetVersion: "3.0.0-beta.2"
        ))
        XCTAssertTrue(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.2", selectedChannel: .stable, targetVersion: "2.26.0"
        ))
        XCTAssertTrue(UpdatePolicy.shouldOffer(
            currentVersion: "2.25.0", selectedChannel: .beta, targetVersion: "2.26.0"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "2.25.0", selectedChannel: .stable, targetVersion: "3.0.0-beta.2"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.2", selectedChannel: .stable, targetVersion: "3.0.0-beta.3"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "2.25.0", selectedChannel: .stable, targetVersion: "2.24.0"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.2", selectedChannel: .beta, targetVersion: "3.0.0-beta.1"
        ))
        XCTAssertFalse(UpdatePolicy.shouldOffer(
            currentVersion: "3.0.0-beta.1", selectedChannel: .beta, targetVersion: "3.0.0-beta.1"
        ))
    }

    func testStableReleaseParsingRejectsPrereleases() {
        let marked = #"{"tag_name":"v3.0.0-beta.1","html_url":"https://example.test/beta","prerelease":true}"#
        XCTAssertNil(UpdatePolicy.parseRelease(Data(marked.utf8)))
        let tagged = #"{"tag_name":"v3.0.0-beta.1","html_url":"https://example.test/beta","prerelease":false}"#
        XCTAssertNil(UpdatePolicy.parseRelease(Data(tagged.utf8)))
        let draft = #"{"tag_name":"v3.0.0","html_url":"https://example.test/stable","draft":true}"#
        XCTAssertNil(UpdatePolicy.parseRelease(Data(draft.utf8)))
        let stable = #"{"tag_name":"v3.0.0","html_url":"https://example.test/stable","prerelease":false}"#
        XCTAssertEqual(UpdatePolicy.parseRelease(Data(stable.utf8))?.version.description, "3.0.0")
    }
}

@MainActor
private final class UpdateTestDouble {
    var requestedChannels: [UpdateChannel] = []
    var betaStarted = false
    var betaContinuation: CheckedContinuation<ReleaseInfo, Error>?
    var notes: [(title: String, body: String, identifier: String)] = []
    var failNext = false
}

@MainActor
final class UpdateChannelTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "UpdateChannelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func release(_ version: String, url: String = "https://example.test/release") -> ReleaseInfo {
        ReleaseInfo(
            version: SemanticVersion(version)!,
            tag: "v\(version)",
            url: URL(string: url)!
        )
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<250 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func testStableBuildUsesStableChannel() {
        let service = UpdateService(defaults: makeDefaults(), currentVersion: "2.25.0")
        XCTAssertEqual(service.installedChannel, .stable)
        XCTAssertEqual(service.selectedChannel, .stable)
        XCTAssertFalse(service.isPrereleaseChannel)
        XCTAssertEqual(service.updateCommand, "brew update && brew upgrade --cask palette")
        XCTAssertEqual(service.copyUpdateCommand, "brew upgrade --cask palette")
    }

    func testBetaBuildUsesBetaChannel() {
        let service = UpdateService(defaults: makeDefaults(), currentVersion: "3.0.0-beta.1")
        XCTAssertEqual(service.installedChannel, .beta)
        XCTAssertEqual(service.selectedChannel, .beta)
        XCTAssertTrue(service.isPrereleaseChannel)
        XCTAssertEqual(service.updateCommand, "brew update && brew upgrade --cask palette@beta")
        XCTAssertEqual(service.copyUpdateCommand, "brew upgrade --cask palette@beta")
    }

    func testConfiguredChannelOverridesInstalledBuildChannel() {
        let betaBuild = UpdateService(defaults: makeDefaults(), currentVersion: "3.0.0-beta.1")
        betaBuild.start(automatic: false, configuredChannel: .stable)
        XCTAssertEqual(betaBuild.selectedChannel, .stable)
        XCTAssertFalse(betaBuild.isPrereleaseChannel)
        XCTAssertEqual(
            betaBuild.updateCommand,
            "brew update && brew uninstall --cask palette@beta && brew install --cask Myleshen/tap/palette"
        )
        XCTAssertEqual(
            betaBuild.copyUpdateCommand,
            "brew uninstall --cask palette@beta && brew install --cask Myleshen/tap/palette"
        )

        let stableBuild = UpdateService(defaults: makeDefaults(), currentVersion: "2.25.0")
        stableBuild.start(automatic: false, configuredChannel: .beta)
        XCTAssertEqual(stableBuild.selectedChannel, .beta)
        XCTAssertTrue(stableBuild.isPrereleaseChannel)
        XCTAssertEqual(
            stableBuild.updateCommand,
            "brew update && brew uninstall --cask palette && brew install --cask Myleshen/tap/palette@beta"
        )
        XCTAssertEqual(
            stableBuild.copyUpdateCommand,
            "brew uninstall --cask palette && brew install --cask Myleshen/tap/palette@beta"
        )
    }

    func testCacheRestoreOnlyFitsSelectedChannel() {
        let defaults = makeDefaults()
        defaults.set("3.0.0-beta.2", forKey: "updates.latestVersion")
        defaults.set("https://example.test/beta", forKey: "updates.latestURL")

        let stable = UpdateService(defaults: defaults, currentVersion: "3.0.0")
        stable.start(automatic: false, configuredChannel: .stable)
        XCTAssertNil(stable.available)
        XCTAssertEqual(stable.status, .idle)

        let beta = UpdateService(defaults: defaults, currentVersion: "3.0.0")
        beta.start(automatic: false, configuredChannel: .beta)
        XCTAssertEqual(beta.available?.version, "3.0.0-beta.2")
        XCTAssertEqual(beta.available?.channel, .beta)
        XCTAssertEqual(beta.available?.isChannelSwitch, true)
        XCTAssertEqual(
            beta.updateCommand,
            "brew update && brew uninstall --cask palette && brew install --cask Myleshen/tap/palette@beta"
        )

        let stableDefaults = makeDefaults()
        stableDefaults.set("2.26.0", forKey: "updates.latestVersion")
        stableDefaults.set("https://example.test/stable", forKey: "updates.latestURL")
        let upgrade = UpdateService(defaults: stableDefaults, currentVersion: "2.25.0")
        upgrade.start(automatic: false, configuredChannel: .stable)
        XCTAssertEqual(upgrade.available?.version, "2.26.0")
        XCTAssertEqual(upgrade.available?.channel, .stable)
        XCTAssertEqual(upgrade.available?.isChannelSwitch, false)
        XCTAssertEqual(upgrade.status, .available("2.26.0"))
    }

    func testStableChannelRejectsPrereleaseFetchAndDoesNotNotify() async {
        let double = UpdateTestDouble()
        let service = UpdateService(
            defaults: makeDefaults(),
            currentVersion: "2.25.0",
            fetcher: { _ in self.release("3.0.0-beta.2") },
            notifier: { title, body, identifier in
                double.notes.append((title, body, identifier))
            }
        )
        service.start(automatic: false, configuredChannel: .stable)
        service.checkNow()
        await waitUntil { service.status != .checking && service.status != .idle }
        XCTAssertEqual(service.status, .upToDate)
        XCTAssertNil(service.available)
        XCTAssertTrue(double.notes.isEmpty)
    }

    func testSelectedStableOffersOlderStableSwitchFromBeta() async {
        let service = UpdateService(
            defaults: makeDefaults(),
            currentVersion: "3.0.0-beta.1",
            fetcher: { _ in self.release("2.26.0") }
        )
        service.start(automatic: false, configuredChannel: .stable)
        service.checkNow()
        await waitUntil { service.status != .checking && service.status != .idle }
        XCTAssertEqual(service.status, .available("2.26.0"))
        XCTAssertEqual(service.available?.version, "2.26.0")
        XCTAssertEqual(service.available?.channel, .stable)
        XCTAssertEqual(service.available?.isChannelSwitch, true)
        XCTAssertEqual(
            service.updateCommand,
            "brew update && brew uninstall --cask palette@beta && brew install --cask Myleshen/tap/palette"
        )
        XCTAssertEqual(
            service.copyUpdateCommand,
            "brew uninstall --cask palette@beta && brew install --cask Myleshen/tap/palette"
        )
    }

    func testSetChannelClearsCacheAndChecksSelectedChannel() async {
        let defaults = makeDefaults()
        let double = UpdateTestDouble()
        let stableInfo = release("2.26.0", url: "https://example.test/stable")
        let betaInfo = release("3.0.0-beta.2", url: "https://example.test/beta")
        let service = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { channel in
                double.requestedChannels.append(channel)
                return channel == .stable ? stableInfo : betaInfo
            }
        )
        service.start(automatic: false, configuredChannel: .stable)
        service.checkNow()
        await waitUntil { service.status != .checking && service.status != .idle }
        XCTAssertEqual(double.requestedChannels, [.stable])
        XCTAssertEqual(service.available?.version, "2.26.0")
        XCTAssertEqual(defaults.string(forKey: "updates.latestVersion"), "2.26.0")

        service.setChannel(.stable)
        service.setChannel(nil)
        XCTAssertEqual(double.requestedChannels, [.stable])
        XCTAssertEqual(service.available?.version, "2.26.0")

        // Automatic checks are off, so switching resets state without fetching.
        service.setChannel(.beta)
        XCTAssertEqual(service.selectedChannel, .beta)
        XCTAssertNil(service.available)
        XCTAssertNil(defaults.string(forKey: "updates.latestVersion"))
        XCTAssertNil(defaults.string(forKey: "updates.latestURL"))
        XCTAssertEqual(service.status, .idle)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(double.requestedChannels, [.stable])

        service.setChannel(.stable)
        service.checkNow()
        await waitUntil { service.status == .available("2.26.0") }
        XCTAssertEqual(double.requestedChannels, [.stable, .stable])

        // With automatic checks on, a channel switch re-checks immediately.
        service.setAutomatic(true)
        service.setChannel(.beta)
        await waitUntil { service.status != .checking && service.status != .idle }
        XCTAssertEqual(double.requestedChannels, [.stable, .stable, .beta])
        XCTAssertEqual(service.available?.version, "3.0.0-beta.2")
        XCTAssertEqual(service.available?.channel, .beta)
        XCTAssertEqual(service.available?.isChannelSwitch, true)
        XCTAssertEqual(
            service.updateCommand,
            "brew update && brew uninstall --cask palette && brew install --cask Myleshen/tap/palette@beta"
        )
    }

    func testChannelSwitchDiscardsStaleInFlightCheck() async {
        let double = UpdateTestDouble()
        let stableInfo = release("2.26.0", url: "https://example.test/stable")
        let betaInfo = release("3.0.0-beta.2", url: "https://example.test/beta")
        let service = UpdateService(
            defaults: makeDefaults(),
            currentVersion: "2.25.0",
            fetcher: { channel in
                if channel == .beta {
                    double.betaStarted = true
                    return try await withCheckedThrowingContinuation { continuation in
                        double.betaContinuation = continuation
                    }
                }
                return stableInfo
            }
        )
        service.start(automatic: true, configuredChannel: .beta)
        await waitUntil { double.betaStarted && double.betaContinuation != nil }
        let staleContinuation = double.betaContinuation
        double.betaContinuation = nil

        service.setChannel(.stable)
        await waitUntil { service.available?.version == "2.26.0" }
        XCTAssertEqual(service.selectedChannel, .stable)
        XCTAssertEqual(service.available?.version, "2.26.0")

        staleContinuation?.resume(returning: betaInfo)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(service.selectedChannel, .stable)
        XCTAssertEqual(service.available?.version, "2.26.0")
        XCTAssertEqual(service.status, .available("2.26.0"))
    }

    func testNotificationsDescribeSwitchAndFireOncePerVersion() async {
        let double = UpdateTestDouble()
        let service = UpdateService(
            defaults: makeDefaults(),
            currentVersion: "2.25.0",
            fetcher: { _ in self.release("3.0.0-beta.2") },
            notifier: { title, body, identifier in
                double.notes.append((title, body, identifier))
            }
        )
        service.start(automatic: false, configuredChannel: .beta)
        service.checkNow()
        await waitUntil { service.status == .available("3.0.0-beta.2") }
        XCTAssertEqual(double.notes.count, 1)
        XCTAssertEqual(double.notes.first?.title, "Palette 3.0.0-beta.2 (Beta) is available")
        XCTAssertTrue(double.notes.first?.body.contains("Switch") == true)
        XCTAssertTrue(double.notes.first?.body.contains("Relaunch") == true)
        XCTAssertEqual(double.notes.first?.identifier, "palette.update.3.0.0-beta.2")

        service.checkNow()
        await waitUntil { service.status == .available("3.0.0-beta.2") }
        XCTAssertEqual(double.notes.count, 1)

        let upgradeDouble = UpdateTestDouble()
        let upgrade = UpdateService(
            defaults: makeDefaults(),
            currentVersion: "3.0.0-beta.1",
            fetcher: { _ in self.release("3.0.0-beta.2") },
            notifier: { title, body, identifier in
                upgradeDouble.notes.append((title, body, identifier))
            }
        )
        upgrade.start(automatic: false, configuredChannel: .beta)
        upgrade.checkNow()
        await waitUntil { upgrade.status == .available("3.0.0-beta.2") }
        XCTAssertEqual(upgradeDouble.notes.count, 1)
        XCTAssertEqual(upgradeDouble.notes.first?.title, "Palette 3.0.0-beta.2 is available")
        XCTAssertEqual(upgradeDouble.notes.first?.body, "Update with Homebrew from the Palette menu.")
    }

    func testStartResetsStaleFailureStatus() async {
        let defaults = makeDefaults()
        let service = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { _ in throw URLError(.notConnectedToInternet) }
        )
        service.start(automatic: false, configuredChannel: .stable)
        service.checkNow()
        await waitUntil { service.status != .checking && service.status != .idle }
        guard case .failed = service.status else {
            return XCTFail("expected a manual failure status, got \(service.status)")
        }

        // A new start with no cached release must clear the old failure text.
        service.start(automatic: false, configuredChannel: .stable)
        XCTAssertEqual(service.status, .idle)
        XCTAssertNil(service.available)
    }

    func testAutomaticFailureKeepsAnAvailableReleaseVisible() async {
        let defaults = makeDefaults()
        defaults.set("2.26.0", forKey: "updates.latestVersion")
        defaults.set("https://example.test/stable", forKey: "updates.latestURL")
        let double = UpdateTestDouble()
        double.failNext = true
        let service = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { _ in
                if double.failNext { throw URLError(.notConnectedToInternet) }
                return self.release("2.26.0")
            }
        )
        service.start(automatic: true, configuredChannel: .stable)
        XCTAssertEqual(service.available?.version, "2.26.0")
        await waitUntil { service.status != .checking }
        XCTAssertEqual(service.status, .available("2.26.0"))
        XCTAssertEqual(service.available?.version, "2.26.0")
    }

    func testManualFailureStillReportsFailedEvenWithAvailableRelease() async {
        let defaults = makeDefaults()
        defaults.set("2.26.0", forKey: "updates.latestVersion")
        defaults.set("https://example.test/stable", forKey: "updates.latestURL")
        let double = UpdateTestDouble()
        double.failNext = true
        let service = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { _ in
                if double.failNext { throw URLError(.notConnectedToInternet) }
                return self.release("2.26.0")
            }
        )
        service.start(automatic: false, configuredChannel: .stable)
        XCTAssertEqual(service.status, .available("2.26.0"))
        service.checkNow()
        await waitUntil { service.status != .checking && service.status != .idle }
        guard case .failed(let message) = service.status else {
            return XCTFail("expected manual failure, got \(service.status)")
        }
        XCTAssertTrue(message.contains("offline") || message.contains("Couldn't"), message)
        XCTAssertEqual(service.available?.version, "2.26.0")
    }

    func testDismissedUpdateNoticePersistsForVersionUntilNextVersion() async {
        let defaults = makeDefaults()
        let service = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { _ in self.release("2.26.0") }
        )
        service.start(automatic: false, configuredChannel: .stable)
        service.checkNow()
        await waitUntil { service.status == .available("2.26.0") }
        XCTAssertFalse(service.isUpdateNoticeDismissed)

        service.dismissUpdateNotice()
        XCTAssertTrue(service.isUpdateNoticeDismissed)
        XCTAssertEqual(defaults.string(forKey: "updates.dismissedVersion"), "2.26.0")

        // Relaunching and re-checking the same version stays dismissed.
        let relaunched = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { _ in self.release("2.26.0") }
        )
        relaunched.start(automatic: false, configuredChannel: .stable)
        XCTAssertTrue(relaunched.isUpdateNoticeDismissed)
        relaunched.checkNow()
        await waitUntil { relaunched.status == .available("2.26.0") }
        XCTAssertTrue(relaunched.isUpdateNoticeDismissed)

        // A newer version brings the notice back.
        let newer = UpdateService(
            defaults: defaults,
            currentVersion: "2.25.0",
            fetcher: { _ in self.release("2.27.0") }
        )
        newer.start(automatic: false, configuredChannel: .stable)
        newer.checkNow()
        await waitUntil { newer.status == .available("2.27.0") }
        XCTAssertFalse(newer.isUpdateNoticeDismissed)
    }
}
