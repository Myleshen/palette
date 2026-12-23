import XCTest
import Foundation
import PaletteCore

final class PluginManifestTests: XCTestCase {
    // MARK: Helpers

    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-plugin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func writeExecutable(in dir: URL, path: String = "bin/run", executable: Bool = true) throws {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    }

    @discardableResult
    private func load(
        _ toml: String,
        directoryName: String = "test.plugin",
        createEntry: Bool = true,
        executable: Bool = true,
        isBundled: Bool = false
    ) throws -> PluginManifestLoadResult {
        let root = try makeTempRoot()
        let dir = root.appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if createEntry {
            try writeExecutable(in: dir, executable: executable)
        }
        try toml.write(to: dir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        return PluginManifestLoader.load(fromDirectory: dir, isBundled: isBundled)
    }

    private func minimalTOML(id: String = "test.plugin", extra: String = "") -> String {
        var text = """
        id = "\(id)"
        name = "Test Plugin"
        version = "1.2.0"
        protocol = 1
        entry = ["./bin/run", "--stdio"]
        capabilities = ["passwords"]
        """
        if !extra.isEmpty {
            text += "\n" + extra
        }
        return text
    }

    @discardableResult
    private func assertDiagnostic(
        _ result: PluginManifestLoadResult,
        level: PluginDiagnosticLevel? = nil,
        field: String? = nil,
        messageContains: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> PluginDiagnostic? {
        let matches = result.diagnostics.filter { diagnostic in
            (level == nil || diagnostic.level == level)
                && (field == nil || diagnostic.field == field)
                && (messageContains == nil || diagnostic.message.localizedCaseInsensitiveContains(messageContains!))
        }
        if matches.isEmpty {
            XCTFail(
                "no diagnostic matching level=\(String(describing: level)) field=\(String(describing: field)) message~=\(String(describing: messageContains)); got: \(result.diagnostics.map(\.rendered))",
                file: file,
                line: line
            )
        }
        return matches.first
    }

    // MARK: Valid manifests

    func testValidFullManifest() throws {
        let toml = """
        id = "sh.1password"
        name = "1Password"
        version = "1.2.3-beta.1"
        protocol = 1
        entry = ["./bin/run", "--stdio"]
        capabilities = ["passwords", "codehost"]
        triggers = [
          {trigger = "pw", capability = "passwords", label = "1Password"},
          {trigger = "gh", capability = "codehost"}
        ]
        permissions = ["clipboard", "notify", "secret.op_token", "files.read"]
        priority = 12

        [requires]
        platform = "macos>=14"
        tool = ["op", "git"]
        plugin = ["core.base@>=1.0"]

        [env]
        OP_TOKEN = "secret.op_token"

        [settings]
        type = "object"

        [settings.properties.vault]
        type = "string"
        title = "Vault"
        description = "Vault name"
        default = "Personal"

        [settings.properties.appearance]
        type = "string"
        enum = ["dark", "light"]
        default = "dark"

        [settings.properties.count]
        type = "integer"
        default = 3

        [settings.properties.threshold]
        type = "number"
        default = 0.5

        [settings.properties.enabled]
        type = "boolean"
        default = true
        """
        let result = try load(toml, directoryName: "sh.1password", isBundled: true)
        let manifest = try XCTUnwrap(result.manifest, "diagnostics: \(result.diagnostics.map(\.rendered))")
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        XCTAssertTrue(result.diagnostics.isEmpty, "\(result.diagnostics.map(\.rendered))")

        XCTAssertEqual(manifest.id, "sh.1password")
        XCTAssertEqual(manifest.name, "1Password")
        XCTAssertEqual(manifest.version, "1.2.3-beta.1")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.entry, ["./bin/run", "--stdio"])
        XCTAssertEqual(manifest.capabilities, ["passwords", "codehost"])
        XCTAssertEqual(manifest.triggers.count, 2)
        XCTAssertEqual(manifest.triggers[0], PluginTrigger(trigger: "pw", capability: "passwords", label: "1Password"))
        XCTAssertEqual(manifest.triggers[1], PluginTrigger(trigger: "gh", capability: "codehost"))
        XCTAssertEqual(manifest.permissions, ["clipboard", "notify", "secret.op_token", "files.read"])
        XCTAssertEqual(manifest.priority, 12)
        XCTAssertTrue(manifest.isBundled)
        XCTAssertEqual(manifest.requires?.platform, "macos>=14")
        XCTAssertEqual(manifest.requires?.tools, ["op", "git"])
        XCTAssertEqual(manifest.requires?.plugins, ["core.base@>=1.0"])
        XCTAssertEqual(manifest.env, ["OP_TOKEN": "secret.op_token"])

        XCTAssertEqual(manifest.settingsSchema.count, 5)
        let vault = try XCTUnwrap(manifest.settingsSchema["vault"])
        XCTAssertEqual(vault.type, "string")
        XCTAssertEqual(vault.title, "Vault")
        XCTAssertEqual(vault.description, "Vault name")
        XCTAssertEqual(vault.defaultValue, .string("Personal"))
        XCTAssertNil(vault.enumValues)

        let appearance = try XCTUnwrap(manifest.settingsSchema["appearance"])
        XCTAssertEqual(appearance.enumValues, [.string("dark"), .string("light")])
        XCTAssertEqual(appearance.defaultValue, .string("dark"))
        XCTAssertEqual(manifest.settingsSchema["count"]?.defaultValue, .int(3))
        XCTAssertEqual(manifest.settingsSchema["threshold"]?.defaultValue, .double(0.5))
        XCTAssertEqual(manifest.settingsSchema["enabled"]?.defaultValue, .bool(true))

        XCTAssertEqual(manifest.capability(forTrigger: "pw"), "passwords")
        XCTAssertEqual(manifest.capability(forTrigger: "gh"), "codehost")
        XCTAssertNil(manifest.capability(forTrigger: "missing"))

        let args = manifest.resolvedEntryArguments()
        XCTAssertEqual(args.count, 2)
        XCTAssertEqual(args[0], manifest.directoryURL.appendingPathComponent("bin/run").standardizedFileURL.path)
        XCTAssertTrue(args[0].hasPrefix("/"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: args[0]))
        XCTAssertEqual(args[1], "--stdio")
        XCTAssertEqual(manifest.resolvedEntryURL?.path, args[0])
    }

    func testMinimalManifestDefaultsAndEmptyTriggersWarning() throws {
        let result = try load(minimalTOML())
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        XCTAssertEqual(result.diagnostics.map(\.level), [.warning])
        assertDiagnostic(result, level: .warning, field: "triggers")

        XCTAssertEqual(manifest.id, "test.plugin")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.priority, 0)
        XCTAssertEqual(manifest.triggers, [])
        XCTAssertEqual(manifest.permissions, [])
        XCTAssertEqual(manifest.env, [:])
        XCTAssertEqual(manifest.settingsSchema, [:])
        XCTAssertNil(manifest.requires)
        XCTAssertFalse(manifest.isBundled)
        XCTAssertEqual(manifest.resolvedEntryArguments().first, manifest.directoryURL.appendingPathComponent("bin/run").standardizedFileURL.path)
    }

    func testAbsoluteEntryPathOutsidePluginDirectoryIsRejected() throws {
        let toml = """
        id = "test.plugin"
        name = "Absolute"
        version = "1.0.0"
        protocol = 1
        entry = ["/bin/sh", "-c"]
        capabilities = ["files"]
        triggers = [{trigger = "files", capability = "files"}]
        """
        let result = try load(toml)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "entry[0]", messageContains: "inside the plugin directory")
        XCTAssertTrue(result.diagnostics.contains { $0.field == "entry[0]" && $0.message.contains("inside") })
    }

    func testParentTraversalEntryIsRejected() throws {
        let toml = """
        id = "test.plugin"
        name = "Escape"
        version = "1.0.0"
        protocol = 1
        entry = ["../outside/run", "-c"]
        capabilities = ["files"]
        triggers = [{trigger = "files", capability = "files"}]
        """
        let result = try load(toml, createEntry: false)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "entry[0]", messageContains: "inside the plugin directory")
    }

    func testSymlinkEntryOutsidePluginDirectoryIsRejected() throws {
        let root = try makeTempRoot()
        let dir = root.appendingPathComponent("test.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside-run")
        try "#!/bin/sh\nexit 0\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outside.path)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("bin/run"),
            withDestinationURL: outside
        )
        let toml = """
        id = "test.plugin"
        name = "Symlink"
        version = "1.0.0"
        protocol = 1
        entry = ["./bin/run", "-c"]
        capabilities = ["files"]
        triggers = [{trigger = "files", capability = "files"}]
        """
        try toml.write(to: dir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        let result = PluginManifestLoader.load(fromDirectory: dir)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "entry[0]", messageContains: "inside the plugin directory")
    }

    // MARK: Identity, protocol, entry

    func testCommandCapabilityManifestIsValid() throws {
        let toml = """
        id = "utils"
        name = "Utilities"
        version = "1.0.0"
        protocol = 1
        entry = ["./bin/run"]
        capabilities = ["command"]

        [[triggers]]
        trigger = "uuid"
        capability = "command"
        label = "UUID"
        short_name = "UUID"
        icon = "number"

        [[triggers]]
        trigger = "hash"
        capability = "command"
        label = "Hash"
        """
        let result = try load(toml, directoryName: "utils")
        XCTAssertTrue(result.isValid, "\(result.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertEqual(manifest.capabilities, ["command"])
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["uuid", "hash"])
        XCTAssertTrue(manifest.triggers.allSatisfy { $0.capability == "command" })
        XCTAssertEqual(manifest.capability(forTrigger: "uuid"), "command")
        XCTAssertNil(manifest.capability(forTrigger: "hash2"))
        XCTAssertTrue(PluginManifest.supportedCapabilities.contains("command"))
        XCTAssertTrue(PluginCapabilities.supported.contains("command"))
    }

    func testIdDirectoryMismatch() throws {
        let result = try load(minimalTOML(id: "sh.other"), directoryName: "sh.1password")
        XCTAssertNil(result.manifest)
        XCTAssertTrue(result.hasErrors)
        XCTAssertFalse(result.isValid)
        assertDiagnostic(result, level: .error, field: "id", messageContains: "directory name")
    }

    func testInvalidId() throws {
        let result = try load(minimalTOML(id: "Bad_ID"), directoryName: "Bad_ID")
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "id", messageContains: "invalid plugin id")
    }

    func testUnsupportedProtocol() throws {
        let toml = minimalTOML().replacingOccurrences(of: "protocol = 1", with: "protocol = 2")
        let result = try load(toml)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "protocol", messageContains: "unsupported protocol version")
    }

    func testMissingAndNonExecutableEntry() throws {
        let missing = try load(minimalTOML(), createEntry: false)
        XCTAssertNil(missing.manifest)
        assertDiagnostic(missing, level: .error, field: "entry[0]", messageContains: "not found")

        let notExecutable = try load(minimalTOML(), executable: false)
        XCTAssertNil(notExecutable.manifest)
        assertDiagnostic(notExecutable, level: .error, field: "entry[0]", messageContains: "not executable")

        let blankArgTOML = """
        id = "test.plugin"
        name = "Test Plugin"
        version = "1.0.0"
        protocol = 1
        entry = ["./bin/run", "  "]
        capabilities = ["passwords"]
        """
        let blankArg = try load(blankArgTOML)
        XCTAssertNil(blankArg.manifest)
        assertDiagnostic(blankArg, level: .error, field: "entry[1]", messageContains: "must not be empty")
    }

    // MARK: Capabilities and triggers

    func testUnknownCapabilityAndEmptyCapabilities() throws {
        let unknown = try load(minimalTOML().replacingOccurrences(
            of: "capabilities = [\"passwords\"]",
            with: "capabilities = [\"passwords\", \"telepathy\"]"
        ))
        XCTAssertNil(unknown.manifest)
        assertDiagnostic(unknown, level: .error, field: "capabilities[1]", messageContains: "unknown capability")

        let empty = try load(minimalTOML().replacingOccurrences(
            of: "capabilities = [\"passwords\"]",
            with: "capabilities = []"
        ))
        XCTAssertNil(empty.manifest)
        assertDiagnostic(empty, level: .error, field: "capabilities", messageContains: "at least one capability")
    }

    func testDuplicateCapabilityWarnsButKeepsManifest() throws {
        let result = try load(minimalTOML().replacingOccurrences(
            of: "capabilities = [\"passwords\"]",
            with: "capabilities = [\"passwords\", \"passwords\"]"
        ))
        XCTAssertNotNil(result.manifest)
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        assertDiagnostic(result, level: .warning, field: "capabilities[1]", messageContains: "duplicate capability")
    }

    func testBadTriggerNames() throws {
        let uppercase = try load(minimalTOML(extra: "triggers = [{trigger = \"PW\", capability = \"passwords\"}]"))
        XCTAssertNil(uppercase.manifest)
        assertDiagnostic(uppercase, level: .error, field: "triggers[0].trigger", messageContains: "invalid trigger")

        let space = try load(minimalTOML(extra: "triggers = [{trigger = \"bad trigger\", capability = \"passwords\"}]"))
        XCTAssertNil(space.manifest)
        assertDiagnostic(space, level: .error, field: "triggers[0].trigger", messageContains: "invalid trigger")
    }

    func testDuplicateTriggers() throws {
        let toml = minimalTOML()
            .replacingOccurrences(of: "capabilities = [\"passwords\"]", with: "capabilities = [\"passwords\", \"files\"]")
            + "\ntriggers = [{trigger = \"p\", capability = \"passwords\"}, {trigger = \"p\", capability = \"files\"}]"
        let result = try load(toml)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "triggers[1].trigger", messageContains: "duplicate trigger")
    }

    func testMultipleTriggersForOneCapabilityWithDisplayMetadata() throws {
        let toml = minimalTOML(extra: """
        triggers = [
          {trigger = "pw", capability = "passwords", label = "Passwords", short_name = "Pws", icon = "key.fill"},
          {trigger = "pws", capability = "passwords", label = "Usernames", short_name = "Users", icon = "person.fill"}
        ]
        group_order = 20
        """)
        let result = try load(toml)
        let manifest = try XCTUnwrap(result.manifest, "\(result.diagnostics.map(\.rendered))")
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(manifest.triggers.count, 2)
        XCTAssertEqual(manifest.triggers[0].shortName, "Pws")
        XCTAssertEqual(manifest.triggers[0].descriptorIcon, "symbol:key.fill")
        XCTAssertEqual(manifest.triggers[1].shortName, "Users")
        XCTAssertEqual(manifest.triggers[1].descriptorIcon, "symbol:person.fill")
        XCTAssertEqual(manifest.groupOrder, 20)
    }

    func testTriggerNamesUndeclaredCapability() throws {
        let toml = minimalTOML(extra: "triggers = [{trigger = \"fs\", capability = \"files\"}]")
        let result = try load(toml)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "triggers[0].capability", messageContains: "undeclared capability")
    }

    func testUnknownTriggerKeyWarnsAndKeepsManifest() throws {
        let toml = minimalTOML(extra: "triggers = [{trigger = \"pw\", capability = \"passwords\", bogus = \"key\"}]")
        let result = try load(toml)
        XCTAssertNotNil(result.manifest)
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        assertDiagnostic(result, level: .warning, field: "triggers[0].bogus", messageContains: "unknown key")
    }

    // MARK: Permissions and env

    func testUnknownPermission() throws {
        let result = try load(minimalTOML(extra: "permissions = [\"clipboard\", \"root\"]"))
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "permissions[1]", messageContains: "unknown permission")
    }

    func testValidSecretPermissionsAndValidationHelper() throws {
        let toml = minimalTOML(extra: "permissions = [\"clipboard\", \"notify\", \"terminal\", \"network\", \"files.read\", \"files.write\", \"secret.op_token\", \"secret.a_b.c-d\"]")
        let result = try load(toml)
        let manifest = try XCTUnwrap(result.manifest, "\(result.diagnostics.map(\.rendered))")
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        XCTAssertEqual(manifest.permissions.count, 8)

        for permission in ["clipboard", "notify", "terminal", "network", "files.read", "files.write", "secret.op_token", "secret.a_b.c-d"] {
            XCTAssertTrue(PluginPermissions.isValid(permission), permission)
            XCTAssertTrue(PluginManifest.isValidPermission(permission), permission)
        }
        for permission in ["secret.", "secret.Upper", "secret.a b", "Secret.op", "root", "files.delete", "clipboard.read"] {
            XCTAssertFalse(PluginPermissions.isValid(permission), permission)
            XCTAssertFalse(PluginManifest.isValidPermission(permission), permission)
        }
    }

    func testDuplicatePermissionWarnsAndKeepsManifest() throws {
        let result = try load(minimalTOML(extra: "permissions = [\"clipboard\", \"clipboard\"]"))
        XCTAssertNotNil(result.manifest)
        XCTAssertFalse(result.hasErrors)
        assertDiagnostic(result, level: .warning, field: "permissions[1]", messageContains: "duplicate permission")
    }

    func testEnvMappingGrantedAndUngranted() throws {
        let granted = try load(minimalTOML(extra: "permissions = [\"secret.op_token\"]\n[env]\nOP_TOKEN = \"secret.op_token\""))
        let manifest = try XCTUnwrap(granted.manifest, "\(granted.diagnostics.map(\.rendered))")
        XCTAssertEqual(manifest.env, ["OP_TOKEN": "secret.op_token"])
        XCTAssertFalse(granted.hasErrors)

        let ungranted = try load(minimalTOML(extra: "[env]\nOP_TOKEN = \"secret.op_token\""))
        XCTAssertNil(ungranted.manifest)
        assertDiagnostic(ungranted, level: .error, field: "env.OP_TOKEN", messageContains: "not declared")

        let badName = try load(minimalTOML(extra: "permissions = [\"secret.op_token\"]\n[env]\n\"1BAD\" = \"secret.op_token\""))
        XCTAssertNil(badName.manifest)
        assertDiagnostic(badName, level: .error, field: "env.1BAD", messageContains: "invalid environment variable name")

        let nonSecret = try load(minimalTOML(extra: "permissions = [\"clipboard\"]\n[env]\nOP_TOKEN = \"clipboard\""))
        XCTAssertNil(nonSecret.manifest)
        assertDiagnostic(nonSecret, level: .error, field: "env.OP_TOKEN", messageContains: "must be secret")

        let wrongType = try load(minimalTOML(extra: "[env]\nOP_TOKEN = 5"))
        XCTAssertNil(wrongType.manifest)
        assertDiagnostic(wrongType, level: .error, field: "env.OP_TOKEN", messageContains: "expected a string")
    }

    // MARK: Requires, priority

    func testRequiresParsingAndWarnings() throws {
        let toml = minimalTOML(extra: """
        [requires]
        platform = "macos>=14"
        tool = "op"
        plugin = ["a.one@>=1", "b.two@<2"]
        future = true
        """)
        let result = try load(toml)
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertFalse(result.hasErrors)
        XCTAssertEqual(manifest.requires?.platform, "macos>=14")
        XCTAssertEqual(manifest.requires?.tools, ["op"])
        XCTAssertEqual(manifest.requires?.plugins, ["a.one@>=1", "b.two@<2"])
        assertDiagnostic(result, level: .warning, field: "requires.future", messageContains: "unknown key")
    }

    func testRequiresTypeErrors() throws {
        let toml = minimalTOML(extra: """
        [requires]
        platform = 1
        tool = 5
        plugin = [1]
        """)
        let result = try load(toml)
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "requires.platform", messageContains: "expected a string")
        assertDiagnostic(result, level: .error, field: "requires.tool", messageContains: "expected a string or an array of strings")
        assertDiagnostic(result, level: .error, field: "requires.plugin[0]", messageContains: "expected a string")
    }

    func testPriority() throws {
        let valid = try load(minimalTOML(extra: "priority = 42"))
        XCTAssertEqual(valid.manifest?.priority, 42)
        XCTAssertFalse(valid.hasErrors)

        let invalid = try load(minimalTOML(extra: "priority = \"high\""))
        XCTAssertNil(invalid.manifest)
        assertDiagnostic(invalid, level: .error, field: "priority", messageContains: "expected an integer")
    }

    // MARK: Settings schema

    func testValidSettingsInlineTable() throws {
        let toml = minimalTOML(extra: """
        settings = { type = "object", properties = { vault = { type = "string", default = "Personal" }, enabled = { type = "boolean", default = true } } }
        """)
        let result = try load(toml)
        let manifest = try XCTUnwrap(result.manifest, "\(result.diagnostics.map(\.rendered))")
        XCTAssertEqual(manifest.settingsSchema["vault"]?.type, "string")
        XCTAssertEqual(manifest.settingsSchema["vault"]?.defaultValue, .string("Personal"))
        XCTAssertEqual(manifest.settingsSchema["enabled"]?.defaultValue, .bool(true))
    }

    func testInvalidSettingTypesAndDefaults() throws {
        let nested = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.vault]
        type = "object"
        """))
        XCTAssertNil(nested.manifest)
        assertDiagnostic(nested, level: .error, field: "settings.properties.vault.type", messageContains: "unsupported setting type")

        let mismatch = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.count]
        type = "integer"
        default = "many"
        """))
        XCTAssertNil(mismatch.manifest)
        assertDiagnostic(mismatch, level: .error, field: "settings.properties.count.default", messageContains: "does not match")

        let badEnum = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.mode]
        type = "string"
        enum = [1, "a"]
        """))
        XCTAssertNil(badEnum.manifest)
        assertDiagnostic(badEnum, level: .error, field: "settings.properties.mode.enum[0]", messageContains: "expected a string")

        let emptyEnum = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.mode]
        type = "string"
        enum = []
        """))
        XCTAssertNil(emptyEnum.manifest)
        assertDiagnostic(emptyEnum, level: .error, field: "settings.properties.mode.enum", messageContains: "must not be empty")
    }

    func testSettingEnumRules() throws {
        let defaultOutsideEnum = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.mode]
        type = "string"
        enum = ["a", "b"]
        default = "c"
        """))
        XCTAssertNil(defaultOutsideEnum.manifest)
        assertDiagnostic(defaultOutsideEnum, level: .error, field: "settings.properties.mode.default", messageContains: "not one of the enum values")

        let enumOnInteger = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.mode]
        type = "integer"
        enum = ["a"]
        """))
        XCTAssertNil(enumOnInteger.manifest)
        assertDiagnostic(enumOnInteger, level: .error, field: "settings.properties.mode.enum", messageContains: "only supported for string")

        let badDefaultType = try load(minimalTOML(extra: """
        [settings]
        type = "object"
        [settings.properties.mode]
        type = "string"
        default = 3
        """))
        XCTAssertNil(badDefaultType.manifest)
        assertDiagnostic(badDefaultType, level: .error, field: "settings.properties.mode.default", messageContains: "does not match")
    }

    func testSettingsUnknownKeysWarnAndKeepManifest() throws {
        let toml = minimalTOML(extra: """
        [settings]
        type = "object"
        future = true
        [settings.properties.vault]
        type = "string"
        default = "Personal"
        minimum = 1
        """)
        let result = try load(toml)
        XCTAssertNotNil(result.manifest)
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        assertDiagnostic(result, level: .warning, field: "settings.future", messageContains: "unknown key")
        assertDiagnostic(result, level: .warning, field: "settings.properties.vault.minimum", messageContains: "unknown key")
    }

    func testSettingsShapeErrors() throws {
        let badType = try load(minimalTOML(extra: "settings = { type = \"array\", properties = {} }"))
        XCTAssertNil(badType.manifest)
        assertDiagnostic(badType, level: .error, field: "settings.type", messageContains: "object")

        let badProperties = try load(minimalTOML(extra: "settings = { type = \"object\", properties = \"nope\" }"))
        XCTAssertNil(badProperties.manifest)
        assertDiagnostic(badProperties, level: .error, field: "settings.properties", messageContains: "expected a table")

        let badProperty = try load(minimalTOML(extra: "settings = { type = \"object\", properties = { bad = \"string\" } }"))
        XCTAssertNil(badProperty.manifest)
        assertDiagnostic(badProperty, level: .error, field: "settings.properties.bad", messageContains: "expected a table")
    }

    // MARK: Generic validation behaviour

    func testUnknownRootKeyWarnsButKeepsManifest() throws {
        let result = try load(minimalTOML(extra: "future_field = \"yes\""))
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertEqual(manifest.id, "test.plugin")
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.hasErrors)
        assertDiagnostic(result, level: .warning, field: "future_field", messageContains: "unknown key")
    }

    func testErrorInvalidatesManifest() throws {
        let result = try load(minimalTOML().replacingOccurrences(of: "protocol = 1", with: "protocol = 2"))
        XCTAssertTrue(result.hasErrors)
        XCTAssertFalse(result.isValid)
        XCTAssertNil(result.manifest)
    }

    func testDiagnosticRendering() {
        let diagnostic = PluginDiagnostic(level: .error, source: "sh.1password", field: "capabilities[0]", message: "unknown capability \"x\"")
        XCTAssertEqual(diagnostic.rendered, "error: capabilities[0]: unknown capability \"x\"")
        XCTAssertEqual(diagnostic.description, diagnostic.rendered)

        let noField = PluginDiagnostic(level: .warning, source: "p", field: nil, message: "no triggers")
        XCTAssertEqual(noField.rendered, "warning: no triggers")
        XCTAssertFalse(diagnostic.rendered.contains("\n"))
    }

    func testTOMLParseError() throws {
        let result = try load("id = [\n")
        XCTAssertNil(result.manifest)
        assertDiagnostic(result, level: .error, field: "plugin.toml", messageContains: "invalid TOML")
    }

    func testMissingManifestFile() throws {
        let root = try makeTempRoot()
        let dir = root.appendingPathComponent("test.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let result = PluginManifestLoader.load(fromDirectory: dir)
        XCTAssertNil(result.manifest)
        XCTAssertTrue(result.hasErrors)
        assertDiagnostic(result, level: .error, field: "plugin.toml", messageContains: "missing")
        let diagnostics = PluginManifestLoader.validate(directory: dir)
        XCTAssertEqual(diagnostics, result.diagnostics)
    }

    func testTOMLTypeErrors() throws {
        let toml = """
        id = 5
        name = 7
        version = 1.2
        protocol = "1"
        entry = "bin/run"
        capabilities = "passwords"
        triggers = "pw"
        permissions = "clipboard"
        requires = "nope"
        settings = "nope"
        env = "nope"
        priority = "high"
        group_order = "high"
        """
        let result = try load(toml, createEntry: false)
        XCTAssertNil(result.manifest)
        let errorFields = Set(result.diagnostics.filter { $0.level == .error }.compactMap(\.field))
        for field in ["id", "name", "version", "protocol", "entry", "capabilities", "triggers", "permissions", "requires", "settings", "env", "priority", "group_order"] {
            XCTAssertTrue(errorFields.contains(field), "missing type error for \(field); got \(result.diagnostics.map(\.rendered))")
        }

        let elementTypes = """
        id = "test.plugin"
        name = "Test"
        version = "1.0.0"
        protocol = 1
        entry = ["./bin/run", 5]
        capabilities = ["passwords", 4]
        triggers = [{trigger = 1, capability = 2, label = 3, short_name = 4, icon = 5}]
        permissions = ["clipboard", 5]
        """
        let elements = try load(elementTypes)
        XCTAssertNil(elements.manifest)
        for field in ["entry[1]", "capabilities[1]", "triggers[0].trigger", "triggers[0].capability", "triggers[0].label", "triggers[0].short_name", "triggers[0].icon", "permissions[1]"] {
            assertDiagnostic(elements, level: .error, field: field, messageContains: "expected a string")
        }
    }
}
