import TOMLKit
import XCTest
import PaletteCore
import PalettePlatform
import PaletteRuntime
@testable import PaletteApp

final class SettingsLogicTests: XCTestCase {
    func testInvalidEngineEditKeepsSavedCopy() {
        let saved = WebSearchEngine.defaults
        var drafts = saved
        drafts[0].urlTemplate = "https://broken.example/?q="

        // The broken Google row stays on screen, but the file keeps the last
        // valid Google; every other row is written as-is.
        XCTAssertEqual(WebSearchEngine.persisting(drafts, over: saved), saved)
    }

    func testDeletedEngineIsDropped() {
        let saved = WebSearchEngine.defaults
        let drafts = saved.filter { $0.name != "DuckDuckGo" }
        let persisted = WebSearchEngine.persisting(drafts, over: saved)

        XCTAssertEqual(persisted.map(\.name), ["Google", "GitHub", "YouTube"])
    }

    func testRenamedEngineReplacesItsSavedRow() {
        let saved = WebSearchEngine.defaults
        var drafts = saved
        drafts[0].name = "Google UK"

        let persisted = WebSearchEngine.persisting(drafts, over: saved)
        XCTAssertEqual(persisted.first?.name, "Google UK")
        XCTAssertEqual(persisted.count, saved.count)
    }

    func testDuplicateEngineNameAndBangAreFlagged() {
        let google = WebSearchEngine(name: "Google", urlTemplate: "https://a/?q={query}", keyword: "g")
        let other = WebSearchEngine(name: "Other", urlTemplate: "https://b/?q={query}", keyword: "o")

        let duplicateName = WebSearchEngine(
            name: " google ",
            urlTemplate: "https://c/?q={query}",
            keyword: "x"
        )
        XCTAssertEqual(
            duplicateName.validationIssue(among: [google, other, duplicateName]),
            "Another engine already uses this name."
        )

        let duplicateBang = WebSearchEngine(
            name: "Third",
            urlTemplate: "https://d/?q={query}",
            keyword: "G"
        )
        XCTAssertEqual(
            duplicateBang.validationIssue(among: [google, other, duplicateBang]),
            "Another engine already uses !G."
        )
        XCTAssertNil(other.validationIssue(among: [google, other]))
    }

    func testShortcutIdentityIgnoresModifierOrder() {
        let first = HotKeySpec.parse("opt+cmd+a")
        let second = HotKeySpec.parse("cmd+opt+a")

        XCTAssertEqual(first?.identity, second?.identity)
        XCTAssertEqual(Set([first?.identity, second?.identity]).count, 1)
    }

    func testDefaultTOMLGlobalProvidersMatchDefaults() throws {
        let table = try TOMLTable(string: ConfigLoader.defaultTOML())
        let listed = try XCTUnwrap(table.table("providers")?.strArray("global"))

        XCTAssertEqual(Set(listed), Set(PaletteConfig.defaultGlobalProviders))
        XCTAssertTrue(listed.contains("cheat"))
    }

    func testPluginStatusLabelsDescribeLazyAndDisabledStates() {
        XCTAssertEqual(PluginStatus.notStarted.label, "on demand")
        XCTAssertEqual(PluginStatus.ready.label, "ready")
        XCTAssertEqual(PluginStatus.disabled.label, "disabled")
        XCTAssertEqual(
            PluginSettingsPresentation.displayStatus(for: .notStarted, disabledInConfig: false),
            "on demand"
        )
        XCTAssertEqual(
            PluginSettingsPresentation.displayStatus(for: .disabled, disabledInConfig: false),
            "disabled"
        )
        XCTAssertEqual(
            PluginSettingsPresentation.displayStatus(for: .ready, disabledInConfig: true),
            "disabled"
        )
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .notStarted, disabledInConfig: false), .normal)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .ready, disabledInConfig: false), .normal)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .disabled, disabledInConfig: false), .normal)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .degraded("slow"), disabledInConfig: false), .warning)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .failed("boom"), disabledInConfig: false), .error)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .invalid("bad"), disabledInConfig: false), .error)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .incompatible("v2"), disabledInConfig: false), .error)
        XCTAssertEqual(PluginSettingsPresentation.tone(for: .failed("boom"), disabledInConfig: true), .normal)
    }

    func testPluginPermissionPresentationShowsStateAndContextualActions() {
        let declared = ["clipboard", "notify"]
        XCTAssertEqual(
            PluginSettingsPresentation.permissionDecisionLabel(nil),
            "Not requested (asks on first use)"
        )
        XCTAssertEqual(PluginSettingsPresentation.permissionDecisionLabel(.allow), "Allowed")
        XCTAssertEqual(PluginSettingsPresentation.permissionDecisionLabel(.deny), "Denied")
        XCTAssertEqual(
            PluginSettingsPresentation.permissionDecisionLabel(.allowOnce),
            "Allowed for this session"
        )
        XCTAssertNotEqual(
            PluginSettingsPresentation.decisionKey(pluginID: "plug", version: "1.0.0"),
            PluginSettingsPresentation.decisionKey(pluginID: "plug", version: "1.1.0")
        )

        let none: [String: PermissionDecision] = [:]
        XCTAssertTrue(PluginSettingsPresentation.showsAllowPermissions(declared: declared, decisions: none))
        XCTAssertFalse(PluginSettingsPresentation.showsResetPermissions(decisions: none))
        XCTAssertNil(PluginSettingsPresentation.permissionsSummary(declared: declared, decisions: none))

        let partial: [String: PermissionDecision] = ["clipboard": .allow, "notify": .deny]
        XCTAssertTrue(PluginSettingsPresentation.showsAllowPermissions(declared: declared, decisions: partial))
        XCTAssertTrue(PluginSettingsPresentation.showsResetPermissions(decisions: partial))
        XCTAssertNil(PluginSettingsPresentation.permissionsSummary(declared: declared, decisions: partial))

        let all: [String: PermissionDecision] = ["clipboard": .allow, "notify": .allow]
        XCTAssertFalse(PluginSettingsPresentation.showsAllowPermissions(declared: declared, decisions: all))
        XCTAssertTrue(PluginSettingsPresentation.showsResetPermissions(decisions: all))
        XCTAssertEqual(
            PluginSettingsPresentation.permissionsSummary(declared: declared, decisions: all),
            "All permissions allowed"
        )
        XCTAssertFalse(PluginSettingsPresentation.allPermissionsAllowed(declared: [], decisions: [:]))
        XCTAssertFalse(PluginSettingsPresentation.showsAllowPermissions(declared: [], decisions: [:]))
    }
}
