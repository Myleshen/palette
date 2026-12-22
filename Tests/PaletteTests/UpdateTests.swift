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

    func testAutomaticCheckWaitsTwentyFourHours() {
        let now = Date()
        XCTAssertTrue(UpdatePolicy.isCheckDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdatePolicy.isCheckDue(
            lastCheck: now.addingTimeInterval(-23 * 60 * 60),
            now: now
        ))
        XCTAssertTrue(UpdatePolicy.isCheckDue(
            lastCheck: now.addingTimeInterval(-25 * 60 * 60),
            now: now
        ))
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
        config.updates.automatic = false

        let table = try TOMLTable(string: ConfigWriter.render(config))
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertFalse(parsed.updates.automatic)
        XCTAssertTrue(diagnostics.isEmpty)

        XCTAssertTrue(ConfigLoader.defaultTOML().contains("[updates]"))
    }
}

@MainActor
final class UpdateChannelTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "UpdateChannelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testStableBuildUsesStableChannel() {
        let service = UpdateService(defaults: makeDefaults(), currentVersion: "2.25.0")
        XCTAssertFalse(service.isPrereleaseChannel)
        XCTAssertEqual(service.updateCommand, "brew update && brew upgrade --cask palette")
        XCTAssertEqual(service.copyUpdateCommand, "brew upgrade --cask palette")
    }

    func testBetaBuildUsesBetaChannel() {
        let service = UpdateService(defaults: makeDefaults(), currentVersion: "3.0.0-beta.1")
        XCTAssertTrue(service.isPrereleaseChannel)
        XCTAssertEqual(service.updateCommand, "brew update && brew upgrade --cask palette@beta")
        XCTAssertEqual(service.copyUpdateCommand, "brew upgrade --cask palette@beta")
    }
}
