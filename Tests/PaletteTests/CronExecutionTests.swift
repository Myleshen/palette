import XCTest
@testable import PaletteCore
@testable import PalettePlatform

final class CronExecutionTests: XCTestCase {
    private func script(
        shell: String,
        command: String,
        cwd: String = "",
        id: String = "test"
    ) -> CronScript {
        CronScript(
            id: id,
            name: "Test Script",
            command: command,
            schedule: "* * * * *",
            shell: shell,
            cwd: cwd,
            keep: 5,
            enabled: true
        )
    }

    private func baseEnvironment(home: String) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "HOME": home,
            "SHELL": "/bin/sh",
            "LANG": "en_US.UTF-8",
        ]
    }

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-cron-exec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testShellCapturesStdoutAndStderrOnSuccessAndFailure() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let executor = ShellCronExecutor(environment: baseEnvironment(home: home.path))

        let shSuccess = await executor.execute(
            script(shell: "/bin/sh", command: "printf 'out-line\\n'; printf 'err-line\\n' >&2; exit 0"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(shSuccess.status, .success)
        XCTAssertEqual(shSuccess.exitCode, 0)
        XCTAssertNil(shSuccess.signal)
        XCTAssertNil(shSuccess.spawnError)
        XCTAssertFalse(shSuccess.truncated)
        XCTAssertTrue(shSuccess.output.contains("out-line"))
        XCTAssertTrue(shSuccess.output.contains("err-line"))
        XCTAssertEqual(shSuccess.scriptID, "test")
        XCTAssertEqual(shSuccess.trigger, .scheduled)
        XCTAssertLessThanOrEqual(shSuccess.startedAt, shSuccess.finishedAt)

        let zshFailure = await executor.execute(
            script(shell: "/bin/zsh", command: "echo z-out; echo z-err >&2; exit 7"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(zshFailure.status, .failed)
        XCTAssertEqual(zshFailure.exitCode, 7)
        XCTAssertTrue(zshFailure.output.contains("z-out"))
        XCTAssertTrue(zshFailure.output.contains("z-err"))
        XCTAssertTrue(zshFailure.summary.contains("exit 7"))

        // fish is optional on other Macs, but verify -lc when it is installed.
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/fish") {
            let fishFailure = await executor.execute(
                script(shell: "/opt/homebrew/bin/fish", command: "echo fish-out; echo fish-err >&2; exit 3"),
                trigger: .manual,
                home: home.path
            )
            XCTAssertEqual(fishFailure.status, .failed)
            XCTAssertEqual(fishFailure.exitCode, 3)
            XCTAssertTrue(fishFailure.output.contains("fish-out"))
            XCTAssertTrue(fishFailure.output.contains("fish-err"))
            XCTAssertEqual(fishFailure.trigger, .manual)
        }
    }

    func testCwdHomeExpansionAndInjectedEnvironment() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let sub = home.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let executor = ShellCronExecutor(environment: baseEnvironment(home: home.path))

        let blank = await executor.execute(
            script(shell: "/bin/sh", command: "pwd -P; printf '%s' \"$CRON_TEST_TOKEN\""),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(blank.status, .success)
        XCTAssertTrue(blank.output.contains(home.resolvingSymlinksInPath().path))
        XCTAssertFalse(blank.output.contains("hello-token"))

        let injected = ShellCronExecutor(environment: baseEnvironment(home: home.path).merging([
            "CRON_TEST_TOKEN": "hello-token",
        ]) { _, new in new })
        let tilde = await injected.execute(
            script(shell: "/bin/sh", command: "pwd -P; printf '%s' \"$CRON_TEST_TOKEN\"", cwd: "~/sub"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(tilde.status, .success)
        XCTAssertTrue(tilde.output.contains(sub.resolvingSymlinksInPath().path))
        XCTAssertTrue(tilde.output.contains("hello-token"))
    }

    func testExecutableScriptPathWithTildeAndSpaces() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scriptDir = home.appendingPathComponent("my scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptDir, withIntermediateDirectories: true)
        let tildeScript = scriptDir.appendingPathComponent("backup's script.sh")
        try "#!/bin/sh\nprintf 'script-ran:%s\\n' \"$(basename \"$0\")\"\n"
            .write(to: tildeScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: tildeScript.path
        )
        let absoluteScript = scriptDir.appendingPathComponent("absolute script.sh")
        try "#!/bin/sh\nprintf 'absolute-ran\\n'\n"
            .write(to: absoluteScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: absoluteScript.path
        )
        let executor = ShellCronExecutor(environment: baseEnvironment(home: home.path))

        let tilde = await executor.execute(
            script(shell: "/bin/sh", command: "~/my scripts/backup's script.sh"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(tilde.status, .success)
        XCTAssertNil(tilde.spawnError)
        XCTAssertTrue(tilde.output.contains("script-ran:backup's script.sh"))

        let absolute = await executor.execute(
            script(shell: "/bin/sh", command: absoluteScript.path),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(absolute.status, .success)
        XCTAssertNil(absolute.spawnError)
        XCTAssertTrue(absolute.output.contains("absolute-ran"))
    }

    func testLargeOutputCapKeepsTailAndMarker() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let executor = ShellCronExecutor(environment: baseEnvironment(home: home.path))
        let command = """
        i=1
        while [ $i -le 6000 ]; do
            printf 'line-%05d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\\n' $i
            i=$((i+1))
        done
        """
        let run = await executor.execute(
            script(shell: "/bin/sh", command: command),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(run.status, .success)
        XCTAssertTrue(run.truncated)
        XCTAssertLessThanOrEqual(run.output.utf8.count, CronOutputCap.maxBytes)
        XCTAssertTrue(run.output.hasPrefix(CronOutputCap.truncationMarker))
        XCTAssertTrue(run.output.contains("line-06000-"))
        XCTAssertFalse(run.output.contains("line-00001-"))
        XCTAssertTrue(run.output.contains("truncated"))
    }

    func testLargeStdoutAndStderrAreDrainedConcurrently() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let executor = ShellCronExecutor(environment: baseEnvironment(home: home.path))
        let command = """
        i=1
        while [ $i -le 2500 ]; do
            printf 'OUT-%05d-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\n' $i
            printf 'ERR-%05d-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\\n' $i >&2
            i=$((i+1))
        done
        exit 4
        """
        let run = await executor.execute(
            script(shell: "/bin/sh", command: command),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(run.status, .failed)
        XCTAssertEqual(run.exitCode, 4)
        XCTAssertTrue(run.output.contains("OUT-02500-"))
        XCTAssertTrue(run.output.contains("ERR-02500-"))
        XCTAssertLessThanOrEqual(run.output.utf8.count, CronOutputCap.maxBytes)
    }

    func testSpawnErrorsAndSignal() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let executor = ShellCronExecutor(environment: baseEnvironment(home: home.path))

        let missingShell = await executor.execute(
            script(shell: "/definitely/no/shell", command: "echo nope"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(missingShell.status, .spawnError)
        XCTAssertNil(missingShell.exitCode)
        XCTAssertTrue(missingShell.spawnError?.contains("not executable") == true)
        XCTAssertEqual(missingShell.output, "")

        let relativeShell = await executor.execute(
            script(shell: "sh", command: "echo nope"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(relativeShell.status, .spawnError)
        XCTAssertTrue(relativeShell.spawnError?.contains("absolute path") == true)

        let badCwd = await executor.execute(
            script(shell: "/bin/sh", command: "echo nope", cwd: "~/does-not-exist"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(badCwd.status, .spawnError)
        XCTAssertTrue(badCwd.spawnError?.contains("Working directory") == true)

        let signal = await executor.execute(
            script(shell: "/bin/sh", command: "kill -KILL $$"),
            trigger: .scheduled,
            home: home.path
        )
        XCTAssertEqual(signal.status, .failed)
        XCTAssertNil(signal.exitCode)
        XCTAssertEqual(signal.signal, 9)
        XCTAssertTrue(signal.summary.contains("signal 9"))
    }
}
