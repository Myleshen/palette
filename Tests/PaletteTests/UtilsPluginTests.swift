import XCTest
import Foundation
import CryptoKit
import PaletteCore
import PalettePlatform
import PalettePluginSDK
import PaletteRuntime
import UtilsPluginCore

private final class UtilsTestBridge: HostBridge, @unchecked Sendable {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
    func beginProgress(_ message: String) async {}
    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool { false }
    func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult? { nil }
    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
    func writeClipboardImage(_ base64: String, concealed: Bool, clearAfterMs: Int?) async -> Bool { false }
    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool { false }
    func openPath(_ path: String) async -> Bool { false }
    func revealPath(_ path: String) async -> Bool { false }
    func currentTheme() async -> String? { nil }
    func listThemes() async -> [String] { [] }
    func applyTheme(_ id: String) async -> Bool { false }
    func isPanelOpen() async -> Bool { false }
    func captureState() async -> CaptureHostState? { nil }
    func beginCapture(mode: String, annotate: Bool) async -> Bool { false }
    func stopCaptureRecording() async -> String? { nil }
    func recognizeLastScreenshot(openLink: Bool) async -> String? { nil }
}

final class UtilsPluginTests: XCTestCase {
    private let fm = FileManager.default

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeRoot() throws -> URL {
        let root = fm.temporaryDirectory
            .appendingPathComponent("palette-utils-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [fm] in try? fm.removeItem(at: root) }
        return root
    }

    private func search(_ trigger: String?, _ query: String, limit: Int = 20, now: Date = Date()) -> [PluginRow] {
        UtilsCore.search(trigger: trigger, query: query, limit: limit, now: now)
    }

    private func valueRows(_ rows: [PluginRow]) -> [String] {
        rows.map(\.title)
    }

    // MARK: - Manifest

    func testManifestValidatesWithCommandCapabilityAndTriggers() throws {
        let root = try makeRoot()
        let directory = root.appendingPathComponent("utils", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let sourceManifest = repoRoot().appendingPathComponent("Resources/Plugins/utils/plugin.toml")
        try fm.copyItem(at: sourceManifest, to: directory.appendingPathComponent("plugin.toml"))
        let stub = directory.appendingPathComponent("utils-plugin")
        try "#!/bin/sh\nexit 0\n".write(to: stub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let loaded = PluginManifestLoader.load(fromDirectory: directory)
        XCTAssertTrue(loaded.isValid, "\(loaded.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(loaded.manifest)
        XCTAssertEqual(manifest.id, "utils")
        XCTAssertEqual(manifest.name, "Utilities")
        XCTAssertEqual(manifest.version, "3.2.0")
        XCTAssertEqual(manifest.capabilities, ["command"])
        XCTAssertTrue(manifest.permissions.isEmpty, "utils only emits declarative copy/paste actions")
        XCTAssertEqual(manifest.triggers.map(\.trigger), UtilsCore.triggers)
        XCTAssertTrue(manifest.triggers.allSatisfy { $0.capability == "command" })
        XCTAssertTrue(manifest.triggers.allSatisfy { ($0.label?.isEmpty == false) && ($0.shortName?.isEmpty == false) && ($0.icon?.isEmpty == false) })
        XCTAssertEqual(manifest.capability(forTrigger: "hash"), "command")
        XCTAssertEqual(UtilsCore.declaration.capabilities, ["command"])
        XCTAssertEqual(UtilsCore.declaration.triggers.map(\.trigger), UtilsCore.triggers)
    }

    // MARK: - Pure command logic

    func testUUIDRowsAreV4AndFreshOnEachSearch() throws {
        let first = search("uuid", "")
        let second = search("uuid", "")
        XCTAssertEqual(first.count, 1)
        let uuid = first[0].title
        let pattern = "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
        XCTAssertNotNil(uuid.range(of: pattern, options: .regularExpression), uuid)
        XCTAssertNotEqual(uuid, second[0].title)
        XCTAssertEqual(first[0].badge, "UUID")
        XCTAssertEqual(first[0].payload?.objectValue?["trigger"]?.stringValue, "uuid")
        let actions = first[0].actions
        XCTAssertEqual(actions.map(\.id), ["copy", "paste"])
        XCTAssertEqual(actions.map(\.kind), ["copy_text", "paste_text"])
        XCTAssertEqual(actions[0].value?.stringValue, uuid)
        XCTAssertEqual(actions[1].value?.stringValue, uuid)

        XCTAssertEqual(UtilsCore.invoke(actionID: "copy").ok, true)
        XCTAssertEqual(UtilsCore.invoke(actionID: "paste").ok, true)
        let unknown = UtilsCore.invoke(actionID: "nope")
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown action") == true)
    }

    func testHashRowsMatchCryptoKit() {
        let rows = search("hash", "abc")
        XCTAssertEqual(rows.map(\.id), ["utils:hash:sha256", "utils:hash:sha1", "utils:hash:md5"])
        XCTAssertEqual(valueRows(rows), [
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "a9993e364706816aba3e25717850c26c9cd0d89d",
            "900150983cd24fb0d6963f7d28e17f72",
        ])
        XCTAssertTrue(rows[0].subtitle?.contains("SHA-256 of 3 characters") == true)
        XCTAssertEqual(rows[0].actions.first?.value?.stringValue, rows[0].title)

        let unicode = "héllo"
        let unicodeRows = search("hash", unicode)
        let expected = SHA256.hash(data: Data(unicode.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(unicodeRows.first?.title, expected)

        let empty = search("hash", "   ")
        XCTAssertEqual(empty.count, 1)
        XCTAssertEqual(empty[0].id, "utils:hash:usage")
        XCTAssertTrue(empty[0].actions.isEmpty)
        XCTAssertEqual(search("hash", "abc", limit: 1).count, 1)
    }

    func testEpochParsesSecondsMillisecondsAndDates() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000.250)
        let current = search("epoch", "", now: now)
        XCTAssertEqual(Set(valueRows(current)), ["1700000000", "1700000000250", "2023-11-14T22:13:20Z"])

        let seconds = search("epoch", "1700000000")
        XCTAssertEqual(seconds.first?.title, "2023-11-14T22:13:20Z")
        XCTAssertTrue(seconds.contains { $0.title == "1700000000" && $0.subtitle == "Unix seconds" })
        XCTAssertTrue(seconds.contains { $0.title == "1700000000000" && $0.subtitle == "Unix milliseconds" })

        let milliseconds = search("epoch", "1700000000000")
        XCTAssertEqual(milliseconds.first?.title, "2023-11-14T22:13:20Z")
        XCTAssertTrue(milliseconds.contains { $0.title == "1700000000" })

        let iso = search("epoch", "2024-01-02T03:04:05Z")
        XCTAssertTrue(iso.contains { $0.title == "1704164645" && $0.subtitle == "Unix seconds" })
        let dateOnly = search("epoch", "2024-01-02")
        XCTAssertTrue(dateOnly.contains { $0.title == "1704153600" && $0.subtitle == "Unix seconds" })

        for bad in ["not-a-date", "9999999999999999", "-", "2024-13-45"] {
            let rows = search("epoch", bad)
            XCTAssertEqual(rows.count, 1, bad)
            XCTAssertEqual(rows[0].title, "Invalid timestamp", bad)
            XCTAssertTrue(rows[0].actions.isEmpty, bad)
        }
    }

    func testBase64EncodesAndStrictlyDecodes() {
        let plain = search("base64", "hello")
        XCTAssertEqual(valueRows(plain), ["aGVsbG8="])
        XCTAssertEqual(plain[0].actions.map(\.kind), ["copy_text", "paste_text"])

        let roundTrip = search("base64", "aGVsbG8=")
        XCTAssertEqual(valueRows(roundTrip), ["YUdWc2JHOD0=", "hello"])
        XCTAssertEqual(roundTrip[1].id, "utils:base64:decode")

        // Unpadded input is not decoded and not guessed.
        let unpadded = search("base64", "aGVsbG8")
        XCTAssertEqual(unpadded.count, 1)
        XCTAssertEqual(unpadded[0].id, "utils:base64:encode")

        // Garbage and malformed padding never produce a decode value.
        for bad in ["!!!!", "aGVsbG8==="] {
            let rows = search("base64", bad)
            XCTAssertFalse(rows.contains { $0.id == "utils:base64:decode" }, bad)
            XCTAssertFalse(rows.contains { $0.payload?.objectValue?["kind"]?.stringValue == "decode" }, bad)
        }
        let malformed = search("base64", "aGVsbG8===")
        XCTAssertTrue(malformed.contains { $0.id == "utils:base64:invalid" })

        // Valid Base64 that is not UTF-8 text only shows a hint, never raw bytes.
        let binary = search("base64", "////")
        XCTAssertTrue(binary.contains { $0.id == "utils:base64:binary" })
        XCTAssertFalse(binary.contains { $0.id == "utils:base64:decode" })
    }

    func testJWTDecodesHeaderPayloadAndTimesWithoutVerifyingSignature() throws {
        let header = #"{"alg":"HS256","typ":"JWT"}"#
        let payload = #"{"sub":"1234567890","name":"John Doe","iat":1516239022,"exp":1516242622}"#
        func base64url(_ text: String) -> String {
            Data(text.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let token = "\(base64url(header)).\(base64url(payload)).c2ln"
        let now = Date(timeIntervalSince1970: 1_516_239_122)
        let rows = search("jwt", token, now: now)
        XCTAssertEqual(rows.map(\.id), ["utils:jwt:header", "utils:jwt:payload", "utils:jwt:iat", "utils:jwt:exp"])
        XCTAssertTrue(rows[0].preview?.jsonValue.objectValue?["type"]?.stringValue == "text")
        XCTAssertTrue(rows[0].subtitle?.contains("signature not verified") == true)
        XCTAssertTrue(rows[1].subtitle?.contains("signature not verified") == true)
        XCTAssertTrue(rows[0].preview?.jsonValue.objectValue?["value"]?.stringValue?.contains("HS256") == true)
        XCTAssertTrue(rows[1].preview?.jsonValue.objectValue?["value"]?.stringValue?.contains("John Doe") == true)
        XCTAssertTrue(rows[2].subtitle?.contains("iat 1516239022") == true)
        XCTAssertTrue(rows[2].subtitle?.contains("ago") == true)
        XCTAssertTrue(rows[3].subtitle?.contains("exp 1516242622") == true)
        XCTAssertTrue(rows[3].subtitle?.contains("in ") == true)
        XCTAssertTrue(rows[3].subtitle?.contains("signature not verified") == true)

        // Bearer prefix and whitespace are tolerated.
        XCTAssertEqual(search("jwt", "Bearer \(token)", now: now).map(\.id), rows.map(\.id))

        // Booleans and strings are not treated as timestamps.
        let odd = #"{"exp":true,"iat":"soon"}"#
        let oddRows = search("jwt", "\(base64url(header)).\(base64url(odd)).sig", now: now)
        XCTAssertEqual(oddRows.map(\.id), ["utils:jwt:header", "utils:jwt:payload"])

        // Malformed input returns one visible error row, never throws or crashes.
        for bad in ["", "abc", "a.b", "a.b.c", "!!!.@@@.###", "\(base64url("not json")).\(base64url("{}")).sig"] {
            let rows = search("jwt", bad)
            XCTAssertEqual(rows.count, 1, bad)
            XCTAssertTrue(rows[0].actions.isEmpty, bad)
            XCTAssertTrue(
                rows[0].title == "Invalid JWT" || rows[0].title == "Decode a JWT",
                "\(bad): \(rows[0].title)"
            )
        }
        XCTAssertEqual(search("jwt", "").first?.title, "Decode a JWT")
    }

    func testURLPercentEncodingAndDecoding() {
        let spaced = search("url", "hello world")
        XCTAssertEqual(spaced.count, 1)
        XCTAssertEqual(spaced[0].title, "hello%20world")

        let unicode = search("url", "café")
        XCTAssertEqual(unicode[0].title, "caf%C3%A9")

        let encoded = search("url", "a%20b%2Fc")
        XCTAssertEqual(encoded.count, 2)
        XCTAssertEqual(encoded[0].title, "a%2520b%252Fc")
        XCTAssertEqual(encoded[1].title, "a b/c")
        XCTAssertEqual(encoded[1].id, "utils:url:decode")

        for bad in ["100%", "%ZZ", "%2"] {
            let rows = search("url", bad)
            XCTAssertEqual(rows.count, 2, bad)
            XCTAssertEqual(rows[1].id, "utils:url:invalid", bad)
            XCTAssertTrue(rows[1].actions.isEmpty, bad)
        }
    }

    func testTriggerFallbackAndUsageRows() {
        XCTAssertEqual(search("unknown", "abc").count, 0)
        XCTAssertEqual(search(nil, "/base64 hello").map(\.title), ["aGVsbG8="])
        XCTAssertEqual(search(nil, "hash abc").map(\.id), ["utils:hash:sha256", "utils:hash:sha1", "utils:hash:md5"])
        for (trigger, query) in [("hash", ""), ("base64", ""), ("url", "")] {
            let rows = search(trigger, query)
            XCTAssertEqual(rows.count, 1, trigger)
            XCTAssertTrue(rows[0].id.hasSuffix(":usage"), trigger)
            XCTAssertTrue(rows[0].actions.isEmpty, trigger)
        }
    }

    // MARK: - End to end through the SDK binary and host runtime

    private func utilsPluginBinary() throws -> URL {
        var candidates: [URL] = [
            Bundle(for: UtilsPluginTests.self).bundleURL
                .deletingLastPathComponent()
                .appendingPathComponent("UtilsPlugin"),
        ]
        let root = repoRoot()
        for relative in [
            ".build/debug/UtilsPlugin",
            ".build/arm64-apple-darwin/debug/UtilsPlugin",
            ".build/arm64-apple-macosx/debug/UtilsPlugin",
            ".build/x86_64-apple-macosx/debug/UtilsPlugin",
        ] {
            candidates.append(root.appendingPathComponent(relative))
        }
        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw XCTSkip("UtilsPlugin executable not built; run `swift build --product UtilsPlugin`")
    }

    private func installUtilsCopy(in root: URL) throws -> (pluginsDir: URL, directory: URL) {
        let binary = try utilsPluginBinary()
        let pluginsDir = root.appendingPathComponent("plugins", isDirectory: true)
        let directory = pluginsDir.appendingPathComponent("utils", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.copyItem(
            at: repoRoot().appendingPathComponent("Resources/Plugins/utils/plugin.toml"),
            to: directory.appendingPathComponent("plugin.toml")
        )
        let target = directory.appendingPathComponent("utils-plugin")
        try fm.copyItem(at: binary, to: target)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        return (pluginsDir, directory)
    }

    func testPluginTesterRunsCommandPluginWithTriggerAndInvoke() throws {
        let root = try makeRoot()
        let (_, directory) = try installUtilsCopy(in: root)

        let report = try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            query: "abc",
            actionID: "copy",
            timeout: 8,
            trigger: "hash"
        ))
        XCTAssertTrue(report.initialized)
        XCTAssertEqual(report.rowCount, 3)
        XCTAssertEqual(report.actionCount, 6)
        XCTAssertTrue(report.output.contains("utils:hash:sha256"), report.output)
        XCTAssertTrue(report.output.contains("ba7816bf8f01cfea"), report.output)
        XCTAssertTrue(report.output.contains("Invoke \"copy\": ok - Copied"), report.output)
        XCTAssertTrue(report.output.contains("[actions: copy, paste]"), report.output)

        let uuid = try PluginTester.run(PluginTestOptions(pluginDirectory: directory, timeout: 8))
        XCTAssertEqual(uuid.rowCount, 1)
        XCTAssertTrue(uuid.output.contains("utils:uuid"), uuid.output)
        XCTAssertTrue(uuid.output.contains("Invoke: not requested"), uuid.output)

        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            query: "abc",
            timeout: 5,
            trigger: "nope"
        ))) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("does not declare trigger 'nope'"), message)
            XCTAssertTrue(message.contains("uuid, hash, epoch, base64, jwt, url"), message)
        }
    }

    func testHostRoutesCommandTriggersToUtilsPlugin() async throws {
        let root = try makeRoot()
        let (pluginsDir, _) = try installUtilsCopy(in: root)
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let store = try PluginStore(path: paths.stateDir.appendingPathComponent("plugins.db").path)
        let host = PluginHost(
            bundledDirectory: pluginsDir,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: UtilsTestBridge(),
            consent: { _ in .allow },
            options: PluginHostOptions(
                requestTimeout: .seconds(5),
                handshakeTimeout: .seconds(3),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.2.0-test"
        )
        addTeardownBlock { await host.shutdownAll() }

        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))
        let parsed = registry.parser.parse("/hash abc")
        XCTAssertEqual(parsed.providerID, "utils")
        XCTAssertEqual(parsed.trigger, "hash")
        XCTAssertEqual(parsed.text, "abc")
        XCTAssertNil(registry.parser.parse("/command").trigger)

        let result = await registry.search(raw: "/hash abc")
        XCTAssertEqual(result.items.map(\.title), [
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "a9993e364706816aba3e25717850c26c9cd0d89d",
            "900150983cd24fb0d6963f7d28e17f72",
        ])
        XCTAssertTrue(result.diagnostics.isEmpty)
        let first = try XCTUnwrap(result.items.first)
        XCTAssertEqual(first.actions.map(\.kind), [.copyText, .pasteText])
        XCTAssertEqual(first.actions.first?.value.text, first.title)

        let provider = try XCTUnwrap(host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == "utils" })
        let invoked = try await provider.invoke(item: first, action: try XCTUnwrap(first.actions.first))
        XCTAssertTrue(invoked.ok)
        XCTAssertEqual(invoked.message, "Copied")

        let base64 = await registry.search(raw: "/base64 aGVsbG8=")
        XCTAssertEqual(base64.items.map(\.title), ["YUdWc2JHOD0=", "hello"])
        let epoch = await registry.search(raw: "/epoch 1700000000")
        XCTAssertEqual(epoch.items.first?.title, "2023-11-14T22:13:20Z")
        let jwt = await registry.search(raw: "/jwt not-a-jwt")
        XCTAssertEqual(jwt.items.map(\.title), ["Invalid JWT"])

        // Utils declares no permissions, so the plugin can never reach host services.
        let info = try XCTUnwrap(host.pluginInfos().first { $0.id == "utils" })
        XCTAssertTrue(info.isBundled)
        XCTAssertTrue(info.permissions.isEmpty)
        XCTAssertEqual(host.status(for: "utils"), .ready)
    }
}
