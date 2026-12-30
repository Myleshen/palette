import Foundation
import XCTest
import PaletteCore
import PalettePlatform

final class LibreWolfTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let profilesDir: String
        let includes: ThemingIncludes
    }

    private func makeFixture(
        profiles: [String] = ["abcd.default"],
        executablePath: String = "/usr/bin/true"
    ) throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("palette-librewolf-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        let xpi = resources.appendingPathComponent("Integrations/librewolf/palette-theme@palette.dev.xpi")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: xpi.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("xpi".utf8).write(to: xpi)
        let profilesDir = home.path + "/Library/Application Support/librewolf/Profiles"
        for profile in profiles {
            try fileManager.createDirectory(
                atPath: profilesDir + "/" + profile,
                withIntermediateDirectories: true
            )
        }
        let includes = ThemingIncludes(
            home: home.path,
            themeDir: root.appendingPathComponent("theme", isDirectory: true),
            resources: resources,
            executablePath: executablePath
        )
        addTeardownBlock {
            try? fileManager.removeItem(at: root)
        }
        return Fixture(root: root, profilesDir: profilesDir, includes: includes)
    }

    private func metadata() -> PaletteMetadata {
        PaletteMetadata(
            source: "theme",
            theme: "Default Dark",
            appearance: "dark",
            generatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func install(_ includes: ThemingIncludes) -> ThemingIncludes.Outcome {
        includes.install(.librewolf, palette: PalettePalette(theme: .defaultDark), metadata: metadata())
    }

    private func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOfFile: path, encoding: .utf8)
    }

    private let startMarker = "// >>> palette librewolf prefs >>>"
    private let endMarker = "// <<< palette librewolf prefs <<<"

    // MARK: - User.js prefs

    func testInstallWritesMarkedPrefsBlockPreservingExistingUserJS() throws {
        let fixture = try makeFixture()
        let userJS = fixture.profilesDir + "/abcd.default/user.js"
        let original = "// mine\r\nuser_pref(\"browser.startup.homepage\", \"about:blank\");\r\n"
        try write(original, to: userJS)

        let outcome = install(fixture.includes)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.action, .installed)

        let text = try read(userJS)
        XCTAssertTrue(text.hasPrefix(original))
        XCTAssertTrue(text.contains(startMarker))
        XCTAssertTrue(text.contains("user_pref(\"xpinstall.signatures.required\", false);"))
        XCTAssertTrue(text.contains("user_pref(\"extensions.autoDisableScopes\", 0);"))
        XCTAssertTrue(text.contains(endMarker))
        // Existing CRLF line endings are kept and new lines use the same style.
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.includes.librewolfExtensionPath))
        XCTAssertEqual(try read(fixture.includes.librewolfExtensionPath), "xpi")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fixture.profilesDir + "/abcd.default/extensions/palette-theme@palette.dev.xpi"
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.includes.librewolfNativeHostPath))

        XCTAssertEqual(install(fixture.includes).action, .unchanged)
        XCTAssertEqual(try read(userJS), text)
    }

    func testInstallDoesNotDuplicatePrefsAlreadySetOutsideOurBlock() throws {
        let fixture = try makeFixture(profiles: ["one.default", "two.default"])
        let oneUserJS = fixture.profilesDir + "/one.default/user.js"
        let oneOriginal = "user_pref(\"xpinstall.signatures.required\", false);\n"
        try write(oneOriginal, to: oneUserJS)
        let twoUserJS = fixture.profilesDir + "/two.default/user.js"
        let twoOriginal = "user_pref(\"xpinstall.signatures.required\", true);\n"
            + "user_pref(\"extensions.autoDisableScopes\", 0);\n"
        try write(twoOriginal, to: twoUserJS)

        XCTAssertNil(install(fixture.includes).error)

        let one = try read(oneUserJS)
        XCTAssertTrue(one.hasPrefix(oneOriginal))
        XCTAssertEqual(one.components(separatedBy: "xpinstall.signatures.required").count, 2)
        let block = try XCTUnwrap(one.components(separatedBy: startMarker).dropFirst().first)
        XCTAssertFalse(block.contains("xpinstall.signatures.required"))
        XCTAssertTrue(block.contains("user_pref(\"extensions.autoDisableScopes\", 0);"))

        // Both prefs were already set, so the file stays exactly as it was.
        XCTAssertEqual(try read(twoUserJS), twoOriginal)
        XCTAssertFalse(try read(twoUserJS).contains(startMarker))
    }

    func testRemoveStripsOnlyOurBlockAndKeepsUserContent() throws {
        let fixture = try makeFixture()
        let userJS = fixture.profilesDir + "/abcd.default/user.js"
        let original = "// mine\nuser_pref(\"browser.startup.homepage\", \"about:blank\");\n"
        try write(original, to: userJS)
        XCTAssertNil(install(fixture.includes).error)
        let late = "user_pref(\"browser.tabs.warnOnClose\", false);\n"
        try write(try read(userJS) + late, to: userJS)
        // A manually installed extension lives in the profile; Palette leaves it alone.
        let profileXPI = fixture.profilesDir + "/abcd.default/extensions/palette-theme@palette.dev.xpi"
        try write("manual", to: profileXPI)

        let outcome = fixture.includes.remove(.librewolf)
        XCTAssertEqual(outcome.action, .removed)
        XCTAssertEqual(try read(userJS), original + late)
        XCTAssertEqual(try read(profileXPI), "manual")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.includes.librewolfExtensionPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.includes.librewolfNativeHostPath))
    }

    func testRemoveDeletesUserJSOnlyWhenOurRemovalLeavesItEmpty() throws {
        let fixture = try makeFixture(profiles: ["created.default", "kept.default", "missing.default"])
        let keptUserJS = fixture.profilesDir + "/kept.default/user.js"
        let kept = "user_pref(\"browser.startup.homepage\", \"about:blank\");\n"
        try write(kept, to: keptUserJS)
        XCTAssertNil(install(fixture.includes).error)

        let createdUserJS = fixture.profilesDir + "/created.default/user.js"
        XCTAssertTrue(FileManager.default.fileExists(atPath: createdUserJS))
        let missingUserJS = fixture.profilesDir + "/missing.default/user.js"
        try FileManager.default.removeItem(atPath: missingUserJS)

        XCTAssertEqual(fixture.includes.remove(.librewolf).action, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: createdUserJS))
        XCTAssertEqual(try read(keptUserJS), kept)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingUserJS))
        // A second remove is a graceful no-op.
        XCTAssertEqual(fixture.includes.remove(.librewolf).action, .unchanged)
    }

    // MARK: - Native host wrapper

    private func manifest(_ includes: ThemingIncludes) throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: includes.librewolfNativeHostPath))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func mode(_ path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)
        return permissions.intValue & 0o777
    }

    func testInstallWritesExecutableWrapperAndManifestPointsAtIt() throws {
        let fixture = try makeFixture()
        let scriptPath = fixture.includes.librewolfNativeHostScriptPath
        XCTAssertEqual(scriptPath, fixture.root.appendingPathComponent("librewolf-native-host.sh").path)

        let outcome = install(fixture.includes)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.action, .installed)

        let manifest = try manifest(fixture.includes)
        XCTAssertEqual(manifest["name"] as? String, "dev.palette.theme")
        XCTAssertEqual(manifest["type"] as? String, "stdio")
        XCTAssertEqual(manifest["allowed_extensions"] as? [String], ["palette-theme@palette.dev"])
        XCTAssertEqual(manifest["path"] as? String, scriptPath)
        XCTAssertNotEqual(manifest["path"] as? String, "/usr/bin/true")

        XCTAssertEqual(
            try read(scriptPath),
            "#!/bin/sh\nexec '/usr/bin/true' --librewolf-native-host \"$@\"\n"
        )
        XCTAssertEqual(try mode(scriptPath), 0o755)
        XCTAssertEqual(install(fixture.includes).action, .unchanged)

        XCTAssertEqual(fixture.includes.remove(.librewolf).action, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scriptPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.includes.librewolfNativeHostPath))
    }

    func testWrapperQuotesExecutablePathAndPassesNativeHostFlag() throws {
        let fixture = try makeFixture(profiles: ["abcd.default"])
        let output = fixture.root.appendingPathComponent("args.txt").path
        let binDir = fixture.root.appendingPathComponent("Palette's App/bin", isDirectory: true)
        let fakeExecutable = binDir.appendingPathComponent("Palette App")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let record = "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(output.replacingOccurrences(of: "'", with: "'\\''"))'\n"
        try record.write(to: fakeExecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeExecutable.path)
        let includes = ThemingIncludes(
            home: fixture.includes.home,
            themeDir: fixture.includes.themeDir,
            resources: fixture.includes.resources,
            executablePath: fakeExecutable.path
        )

        XCTAssertNil(install(includes).error)
        let script = try read(includes.librewolfNativeHostScriptPath)
        let quoted = fakeExecutable.path.replacingOccurrences(of: "'", with: "'\\''")
        XCTAssertEqual(
            script,
            "#!/bin/sh\nexec '\(quoted)' --librewolf-native-host \"$@\"\n"
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: includes.librewolfNativeHostScriptPath)
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(try read(output), "--librewolf-native-host\n")
    }

    func testWrapperResolvesRelativeExecutablePathAgainstCurrentDirectory() throws {
        let fixture = try makeFixture(executablePath: "bin/../bin/Palette")
        let expected = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("bin/Palette")
            .standardizedFileURL.path

        XCTAssertNil(install(fixture.includes).error)
        let script = try read(fixture.includes.librewolfNativeHostScriptPath)
        XCTAssertTrue(script.contains("exec '\(expected)' --librewolf-native-host"), script)
        XCTAssertEqual(try manifest(fixture.includes)["path"] as? String, fixture.includes.librewolfNativeHostScriptPath)
    }

    func testInstallDoesNotWriteManifestWhenWrapperCannotBeWritten() throws {
        let fixture = try makeFixture()
        let scriptURL = URL(fileURLWithPath: fixture.includes.librewolfNativeHostScriptPath)
        try FileManager.default.createDirectory(
            at: scriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: scriptURL,
            withDestinationURL: URL(fileURLWithPath: fixture.root.appendingPathComponent("missing").path)
        )

        let outcome = install(fixture.includes)
        XCTAssertEqual(outcome.action, .failed)
        XCTAssertNotNil(outcome.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.includes.librewolfNativeHostPath))
    }

    func testRemoveWithoutProfilesIsGraceful() throws {
        let fixture = try makeFixture(profiles: [])
        XCTAssertEqual(fixture.includes.remove(.librewolf).action, .unchanged)
        XCTAssertEqual(install(fixture.includes).action, .failed)
    }

    func testStatusPromptsManualExtensionInstallWithPath() throws {
        let fixture = try makeFixture()
        let before = fixture.includes.status(for: .librewolf)
        XCTAssertFalse(before.installed)
        XCTAssertTrue(before.note.contains("Apply prepares"), before.note)
        XCTAssertNil(install(fixture.includes).error)
        let after = fixture.includes.status(for: .librewolf)
        XCTAssertFalse(after.installed)
        XCTAssertTrue(after.note.contains("about:addons"), after.note)
        XCTAssertTrue(after.note.contains("palette-theme@palette.dev.xpi"), after.note)
        XCTAssertEqual(after.path, fixture.includes.librewolfExtensionPath)
        try write(
            "manual",
            to: fixture.profilesDir + "/abcd.default/extensions/palette-theme@palette.dev.xpi"
        )
        XCTAssertTrue(fixture.includes.status(for: .librewolf).installed)
    }

    // MARK: - Native host protocol

    func testNativeProtocolFramesAndParsesAcrossChunkBoundaries() {
        let payload = Data("{\"type\":\"getTheme\"}".utf8)
        let framed = LibreWolfNativeProtocol.frame(payload)
        XCTAssertEqual(Array(framed.prefix(4)), [UInt8(payload.count), 0, 0, 0])
        XCTAssertEqual(Array(framed.dropFirst(4)), Array(payload))

        var byteReader = LibreWolfNativeProtocol.Reader()
        var byteTypes: [String] = []
        for byte in framed {
            let types = byteReader.append(Data([byte]))
            XCTAssertNotNil(types)
            byteTypes += types ?? []
        }
        XCTAssertEqual(byteTypes, ["getTheme"])

        let other = LibreWolfNativeProtocol.frame(Data("{\"type\":\"other\"}".utf8))
        let getTheme = LibreWolfNativeProtocol.frame(Data("{\"type\":\"getTheme\"}".utf8))
        let combined = other + getTheme
        var reader = LibreWolfNativeProtocol.Reader()
        XCTAssertEqual(reader.append(Data(combined.dropLast())), ["other"])
        XCTAssertEqual(reader.append(Data(combined.suffix(1))), ["getTheme"])
    }

    func testNativeProtocolIgnoresMalformedMessagesAndRejectsBadLengths() {
        var reader = LibreWolfNativeProtocol.Reader()
        let invalid = LibreWolfNativeProtocol.frame(Data("not json".utf8))
        XCTAssertEqual(reader.append(invalid)?.isEmpty, true)
        let noType = LibreWolfNativeProtocol.frame(Data("{\"x\":1}".utf8))
        XCTAssertEqual(reader.append(noType)?.isEmpty, true)

        var zeroReader = LibreWolfNativeProtocol.Reader()
        XCTAssertNil(zeroReader.append(Data([0, 0, 0, 0])))

        var hugeReader = LibreWolfNativeProtocol.Reader()
        XCTAssertNil(hugeReader.append(Data([1, 0, 0x10, 0])))
    }
}
