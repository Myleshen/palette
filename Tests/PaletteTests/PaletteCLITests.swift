import XCTest
import Foundation
import PaletteCore

final class PaletteCLITests: XCTestCase {
    // MARK: Helpers

    private func makeTempDirectory(_ label: String = "palette-cli-tests") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makePaths(root: URL) -> PalettePaths {
        PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
    }

    private func startServer(
        backend: FakeSocketBackend = FakeSocketBackend()
    ) throws -> (server: PaletteSocketServer, socket: URL) {
        // sockaddr_un caps sun_path at 104 bytes, so keep test socket paths short.
        let name = String(UUID().uuidString.prefix(8)).lowercased()
        let directory = URL(fileURLWithPath: "/tmp/palette-cli-m6-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }
        return (server, socket)
    }

    private struct CLIResult {
        var code: Int32
        var stdout: [String]
        var stderr: [String]
    }

    private func runCLI(
        _ arguments: [String],
        socketPath: URL? = nil,
        paths: PalettePaths? = nil,
        skillsDirectory: URL? = nil
    ) -> CLIResult {
        let stdout = TestBox<[String]>([])
        let stderr = TestBox<[String]>([])
        let code = PaletteCLI.run(
            arguments: arguments,
            socketPath: socketPath,
            paths: paths,
            stdout: { line in stdout.withLock { $0.append(line) } },
            stderr: { line in stderr.withLock { $0.append(line) } },
            skillsDirectory: skillsDirectory
        )
        return CLIResult(code: code, stdout: stdout.current, stderr: stderr.current)
    }

    private func assertUsageError(
        _ arguments: [String],
        contains text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try PaletteCLI.parse(arguments: arguments), file: file, line: line) { error in
            guard let usage = error as? PaletteCLIUsageError else {
                return XCTFail("expected PaletteCLIUsageError for \(arguments), got \(error)", file: file, line: line)
            }
            XCTAssertTrue(usage.message.contains(text), "\(usage.message) should contain \(text)", file: file, line: line)
        }
    }

    // MARK: Parsing

    func testParseValidCommands() throws {
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["-h"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["search", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "validate", "-h"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["action", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["watch", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["mcp", "--help"]), .help)

        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "github pr"]),
            .search(query: "github pr", json: false, limit: nil, trigger: nil)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "github pr", "--json", "--limit", "20", "--trigger", "ghp"]),
            .search(query: "github pr", json: true, limit: 20, trigger: "ghp")
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "--limit=5", "--trigger=/ghp", "q"]),
            .search(query: "q", json: false, limit: 5, trigger: "ghp")
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "--", "--literal"]),
            .search(query: "--literal", json: false, limit: nil, trigger: nil)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", ""]),
            .search(query: "", json: false, limit: nil, trigger: nil)
        )

        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["action", "gh:pr:1842", "--action", "open"]),
            .action(item: "gh:pr:1842", action: "open")
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["action", "--action=open", #"{"id":"row"}"#]),
            .action(item: #"{"id":"row"}"#, action: "open")
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["watch", "stream"]), .watch(query: "stream"))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["watch", ""]), .watch(query: ""))

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "list"]), .pluginsList)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "validate"]), .pluginsValidate(path: nil))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "validate", "/tmp/p"]), .pluginsValidate(path: "/tmp/p"))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "enable", "bw"]), .pluginsEnable(id: "bw"))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "disable", "bw"]), .pluginsDisable(id: "bw"))
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "install", "git+https://example.com/p.git", "--ref", "v1", "--force"]),
            .pluginsInstall(spec: "git+https://example.com/p.git", ref: "v1", force: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "install", "--force", "git+file:///tmp/p"]),
            .pluginsInstall(spec: "git+file:///tmp/p", ref: nil, force: true)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["mcp"]), .mcp)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "list"]), .skillsList)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "path"]), .skillsPath)
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: [
                "skills", "install", "palette", "palette-plugin", "--dir", "/tmp/skills", "--force",
            ]),
            .skillsInstall(names: ["palette", "palette-plugin"], directory: "/tmp/skills", force: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["skills", "install", "--dir=/tmp/skills", "palette"]),
            .skillsInstall(names: ["palette"], directory: "/tmp/skills", force: false)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "install", "--help"]), .help)
    }

    func testParseInvalidCommands() {
        assertUsageError([], contains: "Missing command")
        assertUsageError(["bogus"], contains: "Unknown command: bogus")
        assertUsageError(["search"], contains: "Missing search query")
        assertUsageError(["search", "a", "b"], contains: "Too many arguments")
        assertUsageError(["search", "q", "--limit"], contains: "Missing value for --limit")
        assertUsageError(["search", "q", "--limit", "0"], contains: "Invalid limit")
        assertUsageError(["search", "q", "--limit", "-1"], contains: "Invalid limit")
        assertUsageError(["search", "q", "--limit", "abc"], contains: "Invalid limit")
        assertUsageError(["search", "q", "--limit="], contains: "Missing value for --limit")
        assertUsageError(["search", "q", "--trigger"], contains: "Missing value for --trigger")
        assertUsageError(["search", "q", "--trigger", ""], contains: "Invalid trigger")
        assertUsageError(["search", "q", "--trigger", "/"], contains: "Invalid trigger")
        assertUsageError(["search", "q", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["action"], contains: "Missing action item")
        assertUsageError(["action", ""], contains: "Missing action item")
        assertUsageError(["action", "id", "--action"], contains: "Missing value for --action")
        assertUsageError(["action", "id", "--action="], contains: "Missing value for --action")
        assertUsageError(["action", "id", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["watch"], contains: "Missing watch query")
        assertUsageError(["watch", "a", "b"], contains: "Too many arguments")
        assertUsageError(["watch", "q", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins"], contains: "Missing plugins subcommand")
        assertUsageError(["plugins", "bogus"], contains: "Unknown command: plugins bogus")
        assertUsageError(["plugins", "validate", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "validate", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["plugins", "enable"], contains: "Missing plugin id")
        assertUsageError(["plugins", "enable", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "disable", "--flag"], contains: "Unknown option: --flag")
        assertUsageError(["plugins", "install"], contains: "Missing install spec")
        assertUsageError(["plugins", "install", "https://example.com/p.git"], contains: "git+<url>")
        assertUsageError(["plugins", "install", "git+"], contains: "missing URL")
        assertUsageError(["plugins", "install", "git+-bad"], contains: "must not start")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref"], contains: "Missing value for --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref", "-bad"], contains: "invalid --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "extra"], contains: "Too many arguments")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["mcp", "extra"], contains: "Too many arguments")
        assertUsageError(["skills"], contains: "Missing skills subcommand")
        assertUsageError(["skills", "bogus"], contains: "Unknown command: skills bogus")
        assertUsageError(["skills", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["skills", "path", "extra"], contains: "Too many arguments")
        assertUsageError(["skills", "install"], contains: "Missing skill name")
        assertUsageError(["skills", "install", "palette", "--dir"], contains: "Missing value for --dir")
        assertUsageError(["skills", "install", "palette", "--dir="], contains: "Missing value for --dir")
        assertUsageError(["skills", "install", "palette", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["skills", "install", "../evil"], contains: "Invalid skill name")
        assertUsageError(["skills", "install", "a/b"], contains: "Invalid skill name")
        assertUsageError(["skills", "install", "--", "-bad"], contains: "Invalid skill name")
    }

    // MARK: Skills

    private func makeBundledSkills(_ root: URL) throws -> URL {
        let skills = root.appendingPathComponent("Resources/Skills", isDirectory: true)
        let palette = skills.appendingPathComponent("palette", isDirectory: true)
        let plugin = skills.appendingPathComponent("palette-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: palette, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try """
        ---
        name: palette
        description: "Drive the Palette launcher from the command line."
        ---

        # Palette
        """.write(to: palette.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try """
        ---
        name: palette-plugin
        description: >
          Build and test Palette plugins with the bundled
          JSON-RPC contract.
        ---

        # Palette plugin
        """.write(to: plugin.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let helper = palette.appendingPathComponent("scripts/run")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        return skills
    }

    func testSkillsListAndPathReadBundledFrontMatter() throws {
        let root = try makeTempDirectory("palette-cli-skills-list")
        let skills = try makeBundledSkills(root)
        let list = runCLI(["skills", "list"], skillsDirectory: skills)
        XCTAssertEqual(list.code, 0, "stderr: \(list.stderr)")
        XCTAssertTrue(list.stderr.isEmpty)
        XCTAssertEqual(list.stdout, [
            "palette - Drive the Palette launcher from the command line.",
            "palette-plugin - Build and test Palette plugins with the bundled JSON-RPC contract.",
        ])

        let path = runCLI(["skills", "path"], skillsDirectory: skills)
        XCTAssertEqual(path.code, 0, "stderr: \(path.stderr)")
        XCTAssertEqual(path.stdout, [skills.standardizedFileURL.path])
        XCTAssertTrue(path.stderr.isEmpty)
        XCTAssertTrue(runCLI(["skills", "list", "--help"]).stdout.joined(separator: "\n").contains("palette skills install"))
    }

    func testSkillsResolverFindsAppHelperAndRepositoryResources() throws {
        let root = try makeTempDirectory("palette-cli-skills-resolve")
        let app = root.appendingPathComponent("Palette.app/Contents", isDirectory: true)
        let helper = app.appendingPathComponent("Helpers/palette")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: helper, atomically: true, encoding: .utf8)
        let bundleSkills = try makeBundledSkills(app)
        XCTAssertEqual(
            PaletteCLI.resolveSkillsDirectory(
                executablePath: helper.path,
                bundleResourceURL: nil,
                currentDirectory: root.appendingPathComponent("empty", isDirectory: true),
                paths: PalettePaths(
                    home: root.path,
                    configDir: root.appendingPathComponent("config", isDirectory: true),
                    stateDir: root.appendingPathComponent("state", isDirectory: true),
                    cacheDir: root.appendingPathComponent("cache", isDirectory: true)
                )
            )?.standardizedFileURL,
            bundleSkills.standardizedFileURL
        )

        let cwdRoot = try makeTempDirectory("palette-cli-skills-cwd")
        let cwdSkills = try makeBundledSkills(cwdRoot)
        XCTAssertEqual(
            PaletteCLI.resolveSkillsDirectory(
                executablePath: nil,
                bundleResourceURL: nil,
                currentDirectory: cwdRoot,
                paths: PalettePaths(
                    home: cwdRoot.path,
                    configDir: cwdRoot.appendingPathComponent("config", isDirectory: true),
                    stateDir: cwdRoot.appendingPathComponent("state", isDirectory: true),
                    cacheDir: cwdRoot.appendingPathComponent("cache", isDirectory: true)
                )
            )?.standardizedFileURL,
            cwdSkills.standardizedFileURL
        )
    }

    func testSkillsInstallCopiesIntoDirectoryAndRefusesExistingUnlessForced() throws {
        let root = try makeTempDirectory("palette-cli-skills-install")
        let skills = try makeBundledSkills(root)
        let target = root.appendingPathComponent("agent-skills", isDirectory: true)

        let install = runCLI(
            ["skills", "install", "palette", "palette-plugin", "--dir", target.path],
            skillsDirectory: skills
        )
        XCTAssertEqual(install.code, 0, "stderr: \(install.stderr)")
        XCTAssertTrue(install.stderr.isEmpty)
        XCTAssertEqual(install.stdout.count, 2)
        let paletteSkill = target.appendingPathComponent("palette/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paletteSkill.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("palette-plugin/SKILL.md").path))
        let helper = target.appendingPathComponent("palette/scripts/run")
        let mode = try FileManager.default.attributesOfItem(atPath: helper.path)[.posixPermissions] as? NSNumber
        XCTAssertNotEqual((mode?.intValue ?? 0) & 0o111, 0, "executable bits must survive the copy")

        let stale = target.appendingPathComponent("palette/stale.txt")
        try "old".write(to: stale, atomically: true, encoding: .utf8)
        let refusal = runCLI(
            ["skills", "install", "palette", "--dir", target.path],
            skillsDirectory: skills
        )
        XCTAssertEqual(refusal.code, 1)
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("already installed"))
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("--force"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stale.path), "refusal must not touch the existing skill")

        let forced = runCLI(
            ["skills", "install", "palette", "--dir", target.path, "--force"],
            skillsDirectory: skills
        )
        XCTAssertEqual(forced.code, 0, "stderr: \(forced.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "--force should replace the old directory")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paletteSkill.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.path)
            .filter { $0.hasPrefix(".palette-skill-") }
        XCTAssertTrue(leftovers.isEmpty, "staging leftovers: \(leftovers)")
    }

    func testSkillsInstallMissingDirectoryAndUnknownNameFail() throws {
        let root = try makeTempDirectory("palette-cli-skills-errors")
        let skills = try makeBundledSkills(root)
        let target = root.appendingPathComponent("target", isDirectory: true)

        let missing = runCLI(
            ["skills", "install", "palette", "--dir", target.path],
            skillsDirectory: root.appendingPathComponent("no-skills", isDirectory: true)
        )
        XCTAssertEqual(missing.code, 1)
        XCTAssertTrue(missing.stderr.joined(separator: "\n").contains("Could not find bundled Skills directory"))

        let missingPath = runCLI(
            ["skills", "path"],
            skillsDirectory: root.appendingPathComponent("no-skills", isDirectory: true)
        )
        XCTAssertEqual(missingPath.code, 1)
        XCTAssertTrue(missingPath.stderr.joined(separator: "\n").contains("Could not find bundled Skills directory"))

        let unknown = runCLI(
            ["skills", "install", "palette", "does-not-exist", "--dir", target.path],
            skillsDirectory: skills
        )
        XCTAssertEqual(unknown.code, 1)
        XCTAssertTrue(unknown.stderr.joined(separator: "\n").contains("Unknown skill 'does-not-exist'"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("palette").path), "a bad name must fail before any copy")
    }

    func testSkillsInstallUsesAgentSkillsEnvironmentDefault() throws {
        let root = try makeTempDirectory("palette-cli-skills-env")
        let skills = try makeBundledSkills(root)
        let target = root.appendingPathComponent("env-skills", isDirectory: true)
        let oldValue = ProcessInfo.processInfo.environment["PALETTE_AGENT_SKILLS_DIR"]
        setenv("PALETTE_AGENT_SKILLS_DIR", target.path, 1)
        defer {
            if let oldValue { setenv("PALETTE_AGENT_SKILLS_DIR", oldValue, 1) } else { unsetenv("PALETTE_AGENT_SKILLS_DIR") }
        }
        let result = runCLI(["skills", "install", "palette"], skillsDirectory: skills)
        XCTAssertEqual(result.code, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("palette/SKILL.md").path))
    }

    func testRunHelpAndUsageExitCodes() {
        let help = runCLI(["--help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.joined(separator: "\n").contains("Usage:"))
        XCTAssertTrue(help.stdout.joined(separator: "\n").contains("palette plugins install git+<url>"))
        XCTAssertTrue(help.stderr.isEmpty)

        let usage = runCLI(["search"])
        XCTAssertEqual(usage.code, 2)
        XCTAssertTrue(usage.stdout.isEmpty)
        XCTAssertTrue(usage.stderr.first?.contains("Missing search query") ?? false)
        XCTAssertTrue(usage.stderr.joined(separator: "\n").contains("Usage:"))

        let invalidLimit = runCLI(["search", "q", "--limit", "nope"])
        XCTAssertEqual(invalidLimit.code, 2)
        XCTAssertTrue(invalidLimit.stderr.joined(separator: "\n").contains("Invalid limit"))
    }

    // MARK: Socket commands

    func testSearchAndActionCommands() async throws {
        let backend = FakeSocketBackend()
        let (_, socket) = try startServer(backend: backend)

        let human = runCLI(["search", "github pr"], socketPath: socket)
        XCTAssertEqual(human.code, 0)
        XCTAssertEqual(human.stdout.count, 1)
        XCTAssertTrue(human.stdout[0].contains("Provider plugin platform"))
        XCTAssertTrue(human.stdout[0].contains("myleshen/palette"))
        XCTAssertTrue(human.stdout[0].contains("[PR]"))
        XCTAssertTrue(human.stderr.isEmpty)
        XCTAssertEqual(backend.searchRequests.first, PaletteSearchRequest(query: "github pr", limit: nil, bound: nil))

        let json = runCLI(
            ["search", "github pr", "--json", "--limit", "20", "--trigger", "ghp"],
            socketPath: socket
        )
        XCTAssertEqual(json.code, 0)
        XCTAssertEqual(json.stdout.count, 1)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(json.stdout[0].utf8))
        XCTAssertEqual(decoded, backend.searchResponse.jsonValue)
        XCTAssertEqual(backend.searchRequests.last, PaletteSearchRequest(query: "github pr", limit: 20, bound: "ghp"))

        let action = runCLI(["action", "gh:pr:1842", "--action", "open"], socketPath: socket)
        XCTAssertEqual(action.code, 0)
        XCTAssertEqual(action.stdout, ["done"])
        XCTAssertEqual(backend.actionRequests.last?.item, .string("gh:pr:1842"))
        XCTAssertEqual(backend.actionRequests.last?.action, "open")

        let rowJSON = FakeSocketBackend.sampleRow.compactJSONString
        let objectAction = runCLI(["action", rowJSON], socketPath: socket)
        XCTAssertEqual(objectAction.code, 0)
        XCTAssertEqual(backend.actionRequests.last?.item, FakeSocketBackend.sampleRow)
        XCTAssertNil(backend.actionRequests.last?.action)

        backend.actionResult = PaletteActionResult(ok: false, message: "nothing to copy")
        let failed = runCLI(["action", "x"], socketPath: socket)
        XCTAssertEqual(failed.code, 1)
        XCTAssertTrue(failed.stderr.joined().contains("nothing to copy"))

        backend.setError(JSONRPCError(code: .permissionDenied, message: "denied"), for: "action")
        let denied = runCLI(["action", "x"], socketPath: socket)
        XCTAssertEqual(denied.code, 1)
        XCTAssertTrue(denied.stderr.joined().contains("-32001"))
        XCTAssertTrue(denied.stderr.joined().contains("denied"))

        backend.setError(JSONRPCError(code: .internalError, message: "boom"), for: "search")
        let searchError = runCLI(["search", "x"], socketPath: socket)
        XCTAssertEqual(searchError.code, 1)
        XCTAssertTrue(searchError.stderr.joined().contains("boom"))
    }

    func testActionInvalidJSONIsUsageError() {
        let missingSocket = URL(fileURLWithPath: "/tmp/palette-does-not-exist-\(UUID().uuidString).sock")
        let result = runCLI(["action", "{not json"], socketPath: missingSocket)
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.stderr.joined().contains("Invalid item JSON"))
        // Strings that do not start with "{" are item ids, not JSON.
        let itemID = runCLI(["action", "[1,2]"], socketPath: missingSocket)
        XCTAssertEqual(itemID.code, 2)
        XCTAssertTrue(itemID.stderr.joined().contains("Palette is not running"))
    }

    func testNotRunningExitCodeForEverySocketCommand() {
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")
        let commands: [[String]] = [
            ["search", "q"],
            ["action", "id"],
            ["watch", "q"],
            ["plugins", "list"],
            ["plugins", "enable", "id"],
            ["plugins", "disable", "id"],
            ["mcp"],
        ]
        for arguments in commands {
            let result = runCLI(arguments, socketPath: missing)
            XCTAssertEqual(result.code, 2, "\(arguments)")
            XCTAssertEqual(result.stderr, ["Palette is not running"], "\(arguments)")
            XCTAssertTrue(result.stdout.isEmpty, "\(arguments)")
        }
    }

    func testWatchStreamsJSONLinesAndError() async throws {
        let backend = FakeSocketBackend()
        backend.configureWatch(.stream(count: 2, delayMs: 5))
        let (_, socket) = try startServer(backend: backend)

        let result = runCLI(["watch", "stream"], socketPath: socket)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stdout.count, 3)
        let updates = try result.stdout.map { line -> PaletteWatchUpdate in
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
            return try XCTUnwrap(PaletteWatchUpdate(jsonValue: value))
        }
        XCTAssertEqual(updates.map(\.partial), [true, true, false])
        XCTAssertEqual(updates.map { $0.items.count }, [1, 1, 2])
        XCTAssertEqual(updates.last?.parsed, PaletteParsedQuery(scope: "global", text: "stream"))
        XCTAssertTrue(updates.allSatisfy { !$0.watchId.isEmpty })
        XCTAssertEqual(backend.watchRequests.first, PaletteSearchRequest(query: "stream", limit: nil, bound: nil))

        backend.configureWatch(.finalError(JSONRPCError(code: .locked, message: "vault locked")))
        let failed = runCLI(["watch", "fails"], socketPath: socket)
        XCTAssertEqual(failed.code, 1)
        XCTAssertTrue(failed.stderr.joined().contains("vault locked"))
        XCTAssertTrue(failed.stderr.joined().contains("-32003"))
    }

    func testPluginsListEnableDisableCommands() async throws {
        let backend = FakeSocketBackend()
        let plugin: JSONValue = .object([
            "id": .string("sh.1password"),
            "name": .string("1Password"),
            "version": .string("1.0.0"),
            "status": .string("ready"),
            "triggers": .array([.string("pw"), .string("pws")]),
            "diagnostics": .array([.string("slow start")]),
        ])
        let diagnostic: JSONValue = .object([
            "level": .string("warning"),
            "source": .string("acme"),
            "field": .string("triggers"),
            "message": .string("duplicate trigger"),
        ])
        backend.configure(plugins: [plugin], diagnostics: [diagnostic])
        let (_, socket) = try startServer(backend: backend)

        let list = runCLI(["plugins", "list"], socketPath: socket)
        XCTAssertEqual(list.code, 0)
        XCTAssertTrue(list.stdout.contains { $0.contains("sh.1password") && $0.contains("1Password") && $0.contains("ready") && $0.contains("triggers: pw,pws") })
        XCTAssertTrue(list.stdout.contains { $0.contains("slow start") })
        XCTAssertTrue(list.stdout.contains { $0.contains("acme") && $0.contains("duplicate trigger") })

        let enable = runCLI(["plugins", "enable", "sh.1password"], socketPath: socket)
        XCTAssertEqual(enable.code, 0)
        XCTAssertEqual(enable.stdout, ["Enabled sh.1password"])
        XCTAssertEqual(backend.enabledIDs, ["sh.1password"])

        let disable = runCLI(["plugins", "disable", "sh.1password"], socketPath: socket)
        XCTAssertEqual(disable.code, 0)
        XCTAssertEqual(disable.stdout, ["Disabled sh.1password"])
        XCTAssertEqual(backend.disabledIDs, ["sh.1password"])

        backend.setError(JSONRPCError(code: .invalidParams, message: "Unknown plugin: nope"), for: "plugins.enable")
        let error = runCLI(["plugins", "enable", "nope"], socketPath: socket)
        XCTAssertEqual(error.code, 1)
        XCTAssertTrue(error.stderr.joined().contains("Unknown plugin: nope"))
    }

    func testPluginsValidateRunsLocallyWithoutApp() throws {
        let root = try makeTempDirectory("palette-cli-validate")
        let paths = makePaths(root: root)
        let pluginsDirectory = paths.pluginsDir
        try FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)

        let validDir = pluginsDirectory.appendingPathComponent("acme.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: validDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let entry = validDir.appendingPathComponent("bin/run")
        try "#!/bin/sh\nexit 0\n".write(to: entry, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
        try """
        id = "acme.plugin"
        name = "Acme Plugin"
        version = "1.0.0"
        protocol = 1
        entry = ["./bin/run"]
        capabilities = ["passwords"]
        """.write(to: validDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let missingSocket = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")

        // Explicit path works with the app absent and prints nothing for a clean plugin.
        let valid = runCLI(["plugins", "validate", validDir.path], socketPath: missingSocket)
        XCTAssertEqual(valid.code, 0, "stderr: \(valid.stderr)")
        XCTAssertTrue(valid.stderr.isEmpty)

        // Default directory comes from PalettePaths (XDG_CONFIG_HOME style configDir).
        let defaultDir = runCLI(["plugins", "validate"], socketPath: missingSocket, paths: paths)
        XCTAssertEqual(defaultDir.code, 0, "stderr: \(defaultDir.stderr)")

        let invalidDir = pluginsDirectory.appendingPathComponent("bad.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidDir, withIntermediateDirectories: true)
        try """
        id = "bad.plugin"
        name = "Bad"
        version = "1.0.0"
        protocol = 2
        entry = ["./bin/missing"]
        capabilities = ["passwords"]
        """.write(to: invalidDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        let invalid = runCLI(["plugins", "validate", invalidDir.path], socketPath: missingSocket)
        XCTAssertEqual(invalid.code, 1)
        XCTAssertTrue(invalid.stdout.joined(separator: "\n").contains("error"))
        XCTAssertTrue(invalid.stdout.joined(separator: "\n").contains("protocol"))

        let absent = runCLI(["plugins", "validate", root.appendingPathComponent("nope").path], socketPath: missingSocket)
        XCTAssertEqual(absent.code, 1)
        XCTAssertTrue(absent.stderr.joined(separator: "\n").contains("path does not exist"))
    }

    // MARK: Git install

    private enum GitTestError: Error {
        case failed(String)
    }

    private func runGit(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = [
            "-c", "user.name=Palette Tests",
            "-c", "user.email=tests@example.com",
            "-c", "init.defaultBranch=main",
        ] + arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw GitTestError.failed("git \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(output)")
        }
        return output
    }

    private func pluginTOML(
        id: String,
        version: String = "1.0.0",
        protocolVersion: Int = 1,
        entry: String = "./bin/run",
        capability: String = "passwords"
    ) -> String {
        """
        id = "\(id)"
        name = "Acme Plugin"
        version = "\(version)"
        protocol = \(protocolVersion)
        entry = ["\(entry)"]
        capabilities = ["\(capability)"]
        """
    }

    private func makeGitRepo(
        id: String = "acme.plugin",
        version: String = "1.0.0",
        manifest: String? = nil,
        entryContents: String? = "#!/bin/sh\nexit 0\n",
        entryMode: Int = 0o755
    ) throws -> URL {
        let repo = try makeTempDirectory("palette-cli-git-repo")
        try runGit(["init"], in: repo)
        try (manifest ?? pluginTOML(id: id, version: version))
            .write(to: repo.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        if let entryContents {
            let entry = repo.appendingPathComponent("bin/run")
            try FileManager.default.createDirectory(at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entryContents.write(to: entry, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: entryMode], ofItemAtPath: entry.path)
        }
        try runGit(["add", "-A"], in: repo)
        try runGit(["commit", "-m", "initial"], in: repo)
        return repo
    }

    private func commitFile(in repo: URL, path: String, contents: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try runGit(["add", "-A"], in: repo)
        try runGit(["commit", "-m", "update \(path)"], in: repo)
    }

    private func installedManifest(in pluginsDir: URL, id: String) throws -> PluginManifest {
        let result = PluginManifestLoader.load(fromDirectory: pluginsDir.appendingPathComponent(id, isDirectory: true))
        return try XCTUnwrap(result.manifest, "diagnostics: \(result.diagnostics.map(\.rendered))")
    }

    private func assertNoStagingLeftovers(in pluginsDir: URL, file: StaticString = #filePath, line: UInt = #line) {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: pluginsDir.path)) ?? []
        XCTAssertFalse(entries.contains { $0.hasPrefix(".palette-install-") || $0.hasPrefix(".palette-backup-") }, "leftovers: \(entries)", file: file, line: line)
    }

    func testInstallFromGitIntoConfigPluginsDirectory() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.2.3")
        let root = try makeTempDirectory("palette-cli-install")
        // Honors XDG_CONFIG_HOME for the default plugins directory.
        let paths = PalettePaths.resolve(
            environment: [
                "XDG_CONFIG_HOME": root.appendingPathComponent("xdg").path,
                "PALETTE_HOME": root.path,
                "PALETTE_STATE_DIR": root.appendingPathComponent("state").path,
                "PALETTE_CACHE_DIR": root.appendingPathComponent("cache").path,
            ],
            home: root.path,
            bundleIdentifier: nil
        )
        XCTAssertEqual(paths.pluginsDir, root.appendingPathComponent("xdg/palette/plugins", isDirectory: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.path))

        let result = runCLI(["plugins", "install", "git+file://\(repo.path)"], paths: paths)
        XCTAssertEqual(result.code, 0, "stderr: \(result.stderr)")
        let installedDir = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)
        XCTAssertEqual(result.stdout, ["Installed acme.plugin 1.2.3 at \(installedDir.path)"])

        let manifest = try installedManifest(in: paths.pluginsDir, id: "acme.plugin")
        XCTAssertEqual(manifest.id, "acme.plugin")
        XCTAssertEqual(manifest.version, "1.2.3")
        XCTAssertEqual(manifest.name, "Acme Plugin")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("plugin.toml").path))
        let entry = installedDir.appendingPathComponent("bin/run")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: entry.path))
        var info = stat()
        XCTAssertEqual(lstat(entry.path, &info), 0)
        XCTAssertNotEqual(Int(info.st_mode) & 0o111, 0, "executable bits must survive the copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent(".git").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallRefusesExistingTargetUnlessForced() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        let root = try makeTempDirectory("palette-cli-install-force")
        let paths = makePaths(root: root)

        let first = runCLI(["plugins", "install", "git+\(repo.path)"], paths: paths)
        XCTAssertEqual(first.code, 0, "stderr: \(first.stderr)")
        let installedDir = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")

        try commitFile(in: repo, path: "plugin.toml", contents: pluginTOML(id: "acme.plugin", version: "2.0.0"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: installedDir.appendingPathComponent("plugin.toml").path
        )
        let refusal = runCLI(["plugins", "install", "git+file://\(repo.path)"], paths: paths)
        XCTAssertEqual(refusal.code, 1)
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("already installed"))
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("--force"))
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let forced = runCLI(["plugins", "install", "git+file://\(repo.path)", "--force"], paths: paths)
        XCTAssertEqual(forced.code, 0, "stderr: \(forced.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "2.0.0")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installedDir.appendingPathComponent("bin/run").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallRefBranch() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        try runGit(["checkout", "-b", "v2"], in: repo)
        try commitFile(in: repo, path: "plugin.toml", contents: pluginTOML(id: "acme.plugin", version: "2.0.0"))
        try runGit(["checkout", "main"], in: repo)

        let root = try makeTempDirectory("palette-cli-install-ref")
        let paths = makePaths(root: root)

        let missingRef = runCLI(["plugins", "install", "git+file://\(repo.path)", "--ref", "does-not-exist"], paths: paths)
        XCTAssertEqual(missingRef.code, 1)
        XCTAssertTrue(missingRef.stderr.joined(separator: "\n").contains("git clone failed"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.appendingPathComponent("acme.plugin").path))

        let installed = runCLI(["plugins", "install", "git+file://\(repo.path)", "--ref", "v2"], paths: paths)
        XCTAssertEqual(installed.code, 0, "stderr: \(installed.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "2.0.0")
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallBadManifestsFailAndCleanUp() throws {
        let root = try makeTempDirectory("palette-cli-install-bad")
        let paths = makePaths(root: root)
        let target = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)

        let missing = try makeTempDirectory("palette-cli-git-missing")
        try runGit(["init"], in: missing)
        try "readme".write(to: missing.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(["add", "-A"], in: missing)
        try runGit(["commit", "-m", "no manifest"], in: missing)
        let missingResult = runCLI(["plugins", "install", "git+file://\(missing.path)"], paths: paths)
        XCTAssertEqual(missingResult.code, 1)
        XCTAssertTrue(missingResult.stderr.joined(separator: "\n").contains("no plugin.toml"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let badProtocol = try makeGitRepo(
            manifest: pluginTOML(id: "acme.plugin", protocolVersion: 2)
        )
        let protocolResult = runCLI(["plugins", "install", "git+file://\(badProtocol.path)"], paths: paths)
        XCTAssertEqual(protocolResult.code, 1)
        let protocolMessage = protocolResult.stderr.joined(separator: "\n")
        XCTAssertTrue(protocolMessage.contains("Invalid plugin manifest"), protocolMessage)
        XCTAssertTrue(protocolMessage.contains("protocol"), protocolMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let badCapability = try makeGitRepo(
            manifest: pluginTOML(id: "acme.plugin", capability: "not_a_capability")
        )
        let capabilityResult = runCLI(["plugins", "install", "git+file://\(badCapability.path)"], paths: paths)
        XCTAssertEqual(capabilityResult.code, 1)
        XCTAssertTrue(capabilityResult.stderr.joined(separator: "\n").contains("Invalid plugin manifest"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let missingEntry = try makeGitRepo(
            manifest: pluginTOML(id: "acme.plugin", entry: "./bin/missing")
        )
        let entryResult = runCLI(["plugins", "install", "git+file://\(missingEntry.path)"], paths: paths)
        XCTAssertEqual(entryResult.code, 1)
        XCTAssertTrue(entryResult.stderr.joined(separator: "\n").contains("entry"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let nonExecutable = try makeGitRepo(entryMode: 0o644)
        let modeResult = runCLI(["plugins", "install", "git+file://\(nonExecutable.path)"], paths: paths)
        XCTAssertEqual(modeResult.code, 1)
        XCTAssertTrue(modeResult.stderr.joined(separator: "\n").contains("executable"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let invalidTOML = try makeGitRepo(manifest: "id = \"acme.plugin\"\nnot toml [")
        let tomlResult = runCLI(["plugins", "install", "git+file://\(invalidTOML.path)"], paths: paths)
        XCTAssertEqual(tomlResult.code, 1)
        XCTAssertTrue(tomlResult.stderr.joined(separator: "\n").contains("Invalid plugin manifest"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }
}
