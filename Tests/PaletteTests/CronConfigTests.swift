import XCTest
@testable import PaletteCore

final class CronConfigTests: XCTestCase {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-cron-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sampleScript(id: String = "nightly", schedule: String = "0 9 * * *") -> CronScript {
        CronScript(
            id: id,
            name: "Nightly backup",
            command: "echo hi",
            schedule: schedule,
            shell: "/bin/sh",
            cwd: "~/dev",
            keep: 5,
            enabled: true
        )
    }

    func testShellDiscoveryReadsEtcShellsAndSHELLDeduped() {
        let content = """
        # comment only
        /bin/zsh
        /bin/bash # trailing comment

        /bin/zsh
        /usr/bin/fish
        /usr/local/bin/missing
        """
        let installed: Set<String> = ["/bin/zsh", "/bin/bash", "/usr/bin/fish"]
        let shells = CronShellDiscovery.discover(
            environment: ["SHELL": "/opt/homebrew/bin/fish"],
            etcShells: content,
            executable: { installed.contains($0) }
        )
        XCTAssertEqual(shells, ["/bin/zsh", "/bin/bash", "/usr/bin/fish"])

        let extra = CronShellDiscovery.discover(
            environment: ["SHELL": "/opt/homebrew/bin/fish"],
            etcShells: content,
            executable: { installed.union(["/opt/homebrew/bin/fish"]).contains($0) }
        )
        XCTAssertEqual(extra, ["/bin/zsh", "/bin/bash", "/usr/bin/fish", "/opt/homebrew/bin/fish"])
        XCTAssertEqual(extra.filter { $0 == "/opt/homebrew/bin/fish" }.count, 1)
    }

    func testShellDiscoveryScansPathAndFiltersNonExecutable() {
        let installed: Set<String> = [
            "/bin/zsh",
            "/opt/tools/zsh",
            "/opt/tools/fish",
            "/usr/bin/bash",
        ]
        let scanned = CronShellDiscovery.discover(
            environment: ["SHELL": "/bin/zsh", "PATH": "/bin:/opt/tools:/usr/bin"],
            etcShells: "",
            executable: { installed.contains($0) }
        )
        XCTAssertEqual(scanned, ["/bin/zsh", "/opt/tools/zsh", "/opt/tools/fish", "/usr/bin/bash"])

        // PATH absent means no filesystem probing beyond /etc/shells and $SHELL.
        let noPath = CronShellDiscovery.discover(
            environment: [:],
            etcShells: "/bin/sh\n",
            executable: { $0.hasPrefix("/") }
        )
        XCTAssertEqual(noPath, ["/bin/sh"])

        let noneExecutable = CronShellDiscovery.discover(
            environment: ["SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin"],
            etcShells: "/bin/zsh\n/bin/zsh\n",
            executable: { _ in false }
        )
        XCTAssertTrue(noneExecutable.isEmpty)
    }

    func testDefaultShellRequiresExecutableCandidate() {
        let installed: Set<String> = ["/bin/zsh", "/bin/sh", "/bin/bash", "/opt/homebrew/bin/fish"]
        let executable: (String) -> Bool = { installed.contains($0) }
        XCTAssertEqual(
            CronShellDiscovery.defaultShell(
                environment: ["SHELL": "/bin/zsh"],
                etcShells: "",
                executable: executable
            ),
            "/bin/zsh"
        )
        XCTAssertEqual(
            CronShellDiscovery.defaultShell(
                environment: ["SHELL": "/opt/homebrew/bin/fish"],
                etcShells: "/bin/sh\n",
                executable: executable
            ),
            "/opt/homebrew/bin/fish"
        )
        XCTAssertEqual(
            CronShellDiscovery.defaultShell(
                environment: [:],
                etcShells: "/bin/sh\n/bin/zsh\n",
                executable: executable
            ),
            "/bin/sh"
        )
        XCTAssertEqual(
            CronShellDiscovery.defaultShell(
                environment: ["SHELL": "/opt/nope/fish"],
                etcShells: "/opt/nope/zsh\n/bin/bash\n",
                executable: executable
            ),
            "/bin/bash"
        )
        XCTAssertEqual(
            CronShellDiscovery.defaultShell(
                environment: ["SHELL": "/nope/fish"],
                etcShells: "/nope/zsh\n",
                executable: { _ in false }
            ),
            "/bin/zsh"
        )
    }

    func testShellCacheReusesResultAndRefreshesOffMainThread() async {
        final class Probe: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            private var mainThreadFlags: [Bool] = []

            func record() -> Int {
                lock.withLock {
                    count += 1
                    mainThreadFlags.append(Thread.isMainThread)
                    return count
                }
            }

            var loads: Int { lock.withLock { count } }
            var mainThreadFlagsSnapshot: [Bool] { lock.withLock { mainThreadFlags } }
        }

        let probe = Probe()
        let first = CronShellSnapshot(shells: ["/bin/sh"], defaultShell: "/bin/sh")
        let refreshed = CronShellSnapshot(shells: ["/bin/sh", "/bin/zsh"], defaultShell: "/bin/zsh")
        let cache = CronShellCache(load: {
            probe.record() == 1 ? first : refreshed
        })

        let cached = await cache.snapshot()
        let hit = await cache.snapshot()
        XCTAssertEqual(cached, first)
        XCTAssertEqual(hit, first)
        XCTAssertEqual(probe.loads, 1)

        let forced = await cache.snapshot(refresh: true)
        XCTAssertEqual(forced, refreshed)
        XCTAssertEqual(probe.loads, 2)

        await cache.invalidate()
        let reloaded = await cache.snapshot()
        XCTAssertEqual(reloaded, refreshed)
        XCTAssertEqual(probe.loads, 3)
        XCTAssertEqual(probe.mainThreadFlagsSnapshot, [false, false, false])
    }

    func testLoadParsesValidScriptsAndDefaults() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("cron.toml")
        try """
        # my scripts
        [[scripts]]
        id = "one"
        name = "First"
        command = "echo one"
        schedule = "*/5 * * * *"
        shell = "/bin/sh"
        cwd = ""
        keep = 2
        enabled = false

        [[scripts]]
        id = "two"
        name = "Second"
        command = "printf 'two\\n'"
        schedule = "0 9 * * 1-5"
        shell = "/bin/zsh"
        """.write(to: url, atomically: true, encoding: .utf8)

        let result = CronConfigLoader.load(from: url)
        XCTAssertNil(result.parseError)
        XCTAssertTrue(result.diagnostics.isEmpty, "\(result.diagnostics.map(\.message))")
        XCTAssertEqual(result.config.scripts.count, 2)
        let first = result.config.scripts[0]
        XCTAssertEqual(first.id, "one")
        XCTAssertEqual(first.keep, 2)
        XCTAssertFalse(first.enabled)
        XCTAssertEqual(first.cwd, "")
        let second = result.config.scripts[1]
        XCTAssertEqual(second.keep, 5)
        XCTAssertTrue(second.enabled)
        XCTAssertNil(second.cwd.isEmpty ? nil : second.cwd)
        XCTAssertTrue(CronScriptValidator.isValid(first))
        XCTAssertTrue(CronScriptValidator.isValid(second))
    }

    func testMissingFileIsEmptyAndMalformedFileReportsParseError() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("missing.toml")
        let empty = CronConfigLoader.load(from: missing)
        XCTAssertTrue(empty.config.scripts.isEmpty)
        XCTAssertNil(empty.parseError)
        XCTAssertTrue(empty.diagnostics.isEmpty)

        let url = root.appendingPathComponent("cron.toml")
        try "[[scripts]\nthis is not toml".write(to: url, atomically: true, encoding: .utf8)
        let broken = CronConfigLoader.load(from: url)
        XCTAssertNotNil(broken.parseError)
        XCTAssertTrue(broken.config.scripts.isEmpty)
        XCTAssertTrue(broken.diagnostics.contains { $0.level == .error && $0.message.contains("not valid TOML") })
    }

    func testInvalidEntriesStayVisibleAndAreSkippedByValidation() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("cron.toml")
        try """
        [[scripts]]
        id = "good"
        name = "Good"
        command = "echo ok"
        schedule = "* * * * *"
        shell = "/bin/sh"

        [[scripts]]
        id = "bad-schedule"
        name = "Bad schedule"
        command = "echo nope"
        schedule = "not a schedule"
        shell = "/bin/sh"

        [[scripts]]
        id = "bad-shell"
        name = "Bad shell"
        command = "echo nope"
        schedule = "* * * * *"
        shell = "zsh"

        [[scripts]]
        id = "no-command"
        name = "No command"
        command = "   "
        schedule = "* * * * *"
        shell = "/bin/sh"
        keep = 0
        """.write(to: url, atomically: true, encoding: .utf8)

        let result = CronConfigLoader.load(from: url)
        XCTAssertNil(result.parseError)
        XCTAssertEqual(result.config.scripts.count, 4)
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("Bad schedule") && $0.message.contains("schedule is invalid") })
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("Bad shell") && $0.message.contains("absolute path") })
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("No command") && $0.message.contains("script path is required") })
        XCTAssertTrue(CronScriptValidator.isValid(result.config.scripts[0]))
        XCTAssertFalse(CronScriptValidator.isValid(result.config.scripts[1]))
        XCTAssertFalse(CronScriptValidator.isValid(result.config.scripts[2]))
        XCTAssertFalse(CronScriptValidator.isValid(result.config.scripts[3]))
    }

    func testMissingAndDuplicateIDsAreNormalized() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("cron.toml")
        try """
        [[scripts]]
        name = "One"
        command = "echo 1"
        schedule = "* * * * *"
        shell = "/bin/sh"

        [[scripts]]
        id = "dup"
        name = "Two"
        command = "echo 2"
        schedule = "* * * * *"
        shell = "/bin/sh"

        [[scripts]]
        id = "dup"
        name = "Three"
        command = "echo 3"
        schedule = "* * * * *"
        shell = "/bin/sh"
        """.write(to: url, atomically: true, encoding: .utf8)

        let result = CronConfigLoader.load(from: url)
        let ids = result.config.scripts.map(\.id)
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertEqual(ids[0], "script-1")
        XCTAssertEqual(ids[1], "dup")
        XCTAssertEqual(ids[2], "dup-2")
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("no id") })
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("Duplicate") })
    }

    func testValidationIssues() throws {
        var script = CronScript(
            id: "bad id",
            name: " ",
            command: "\n",
            schedule: "61 * * * *",
            shell: "zsh",
            cwd: "",
            keep: 0,
            enabled: true
        )
        let issues = CronScriptValidator.issues(for: script)
        XCTAssertTrue(issues.contains { $0.contains("id cannot contain whitespace") })
        XCTAssertTrue(issues.contains { $0.contains("name is required") })
        XCTAssertTrue(issues.contains { $0.contains("script path is required") })
        XCTAssertTrue(issues.contains { $0.contains("schedule is invalid") })
        XCTAssertTrue(issues.contains { $0.contains("absolute path") })
        XCTAssertTrue(issues.contains { $0.contains("keep must be at least 1") })

        script.shell = "/definitely/not/a/shell"
        XCTAssertTrue(CronScriptValidator.issues(for: script).contains { $0.contains("not an executable file") })

        script.shell = "/bin/sh"
        script.id = "ok"
        script.name = "Ok"
        script.command = "echo ok"
        script.schedule = "0 9 * * *"
        script.keep = 5
        XCTAssertTrue(CronScriptValidator.issues(for: script).isEmpty)
        script.command = "/bin/echo hi"
        XCTAssertTrue(CronScriptValidator.issues(for: script).isEmpty)
    }

    func testRenderSaveRoundTripAndBackup() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("cron.toml")
        var script = sampleScript()
        script.name = "Quote \" and \\ slash\nnewline\ttab"
        script.command = "printf 'a\\tb\\n'"
        script.cwd = ""
        script.keep = 7
        script.enabled = false

        let rendered = CronConfigStore.render(CronConfig([script]))
        XCTAssertTrue(rendered.contains("[[scripts]]"))
        XCTAssertTrue(rendered.contains("schedule = \"0 9 * * *\""))
        XCTAssertTrue(rendered.contains("keep = 7"))
        XCTAssertTrue(rendered.contains("enabled = false"))

        try CronConfigStore.save([script], to: url)
        let loaded = CronConfigLoader.load(from: url)
        XCTAssertNil(loaded.parseError)
        XCTAssertEqual(loaded.config.scripts, [script])
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions.map { $0 & 0o777 }, 0o600)

        let firstBytes = try Data(contentsOf: url)
        let second = sampleScript(id: "second", schedule: "*/10 * * * *")
        try CronConfigStore.save([script, second], to: url)
        let backup = CronConfigStore.backupURL(for: url)
        XCTAssertEqual(try Data(contentsOf: backup), firstBytes)
        let secondLoad = CronConfigLoader.load(from: url)
        XCTAssertEqual(secondLoad.config.scripts, [script, second])
        let backupPermissions = try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int
        XCTAssertEqual(backupPermissions.map { $0 & 0o777 }, 0o600)
    }

    func testUniqueIDsAndDefaultNewScript() {
        XCTAssertEqual(CronScript.uniqueID(for: "Nightly Backup", existing: []), "nightly-backup")
        XCTAssertEqual(CronScript.uniqueID(for: "Nightly Backup", existing: ["nightly-backup"]), "nightly-backup-2")
        XCTAssertEqual(CronScript.uniqueID(for: "  ✨  ", existing: []), "script")
        XCTAssertEqual(CronScript.uniqueID(for: "Script", existing: ["script"]), "script-2")
        let fresh = CronScript.makeNew(existingIDs: [], shell: "/bin/sh")
        XCTAssertEqual(fresh.command, "")
        XCTAssertTrue(fresh.enabled)
        XCTAssertEqual(fresh.keep, 5)
        XCTAssertFalse(CronScriptValidator.isValid(fresh))
        XCTAssertEqual(CronScriptValidator.issues(for: fresh), ["script path is required"])
    }
}
