import XCTest
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteProviders

private final class ProviderClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var now: Date {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}

private actor PromptScriptBridge: HostBridge {
    struct Prompt: Equatable, Sendable {
        var kind: PromptKind
        var title: String
        var placeholder: String?
        var options: [String] = []
    }

    private(set) var prompts: [Prompt] = []
    private(set) var notifications: [String] = []
    private(set) var copies: [String] = []
    private var answers: [String?]

    init(answers: [String?] = []) {
        self.answers = answers
    }

    func enqueue(_ values: [String?]) {
        answers.append(contentsOf: values)
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        prompts.append(Prompt(kind: kind, title: title, placeholder: placeholder))
        guard !answers.isEmpty else { return nil }
        return answers.removeFirst()
    }

    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation
    ) async -> String? {
        await prompt(kind: kind, title: title, placeholder: placeholder)
    }

    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        options: [String]
    ) async -> String? {
        prompts.append(Prompt(kind: kind, title: title, placeholder: placeholder, options: options))
        guard !answers.isEmpty else { return nil }
        return answers.removeFirst()
    }

    func notify(_ message: String) async {
        notifications.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        copies.append(text)
    }
}

private actor ProviderExecutor: CronExecuting {
    struct Call: Equatable, Sendable {
        var scriptID: String
        var trigger: CronRunTrigger
    }

    private(set) var calls: [Call] = []
    private var status: CronRunStatus = .success
    private var exitCode: Int? = 0
    private var output = "run output"

    func configure(status: CronRunStatus, exitCode: Int?, output: String) {
        self.status = status
        self.exitCode = exitCode
        self.output = output
    }

    func execute(_ script: CronScript, trigger: CronRunTrigger, home: String) async -> CronRun {
        calls.append(Call(scriptID: script.id, trigger: trigger))
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        return CronRun(
            scriptID: script.id,
            scriptName: script.displayName,
            startedAt: stamp,
            finishedAt: stamp.addingTimeInterval(1),
            exitCode: exitCode,
            status: status,
            output: output,
            trigger: trigger
        )
    }
}

private actor ProviderNotifier: CronNotifying {
    private(set) var messages: [(String, String)] = []
    func notify(title: String, body: String) async {
        messages.append((title, body))
    }
}

@MainActor
final class CronProviderTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        utcCalendar().date(from: DateComponents(
            year: 2024, month: 1, day: day, hour: hour, minute: minute, second: second
        ))!
    }

    private func makeStore() throws -> (PaletteStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-cron-provider-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try PaletteStore(path: root.appendingPathComponent("palette.sqlite").path)
        return (store, root)
    }

    private func makeScheduler(
        root: URL,
        store: PaletteStore,
        executor: ProviderExecutor,
        notifier: ProviderNotifier,
        clock: ProviderClock
    ) -> CronScheduler {
        CronScheduler(
            configURL: root.appendingPathComponent("cron.toml"),
            store: store,
            executor: executor,
            notifier: notifier,
            clock: { clock.now },
            timerInterval: 3_600,
            home: root.path,
            calendar: utcCalendar()
        )
    }

    private func makeScript(
        home: URL,
        relativePath: String = "bin/backup.sh",
        body: String = "#!/bin/sh\necho backup\n",
        executable: Bool = true
    ) throws -> String {
        let url = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: executable ? 0o755 : 0o644],
            ofItemAtPath: url.path
        )
        return "~/" + relativePath
    }

    private func configScript(
        id: String = "backup",
        name: String = "Backup notes",
        command: String = "echo backup",
        schedule: String = "0 9 * * *",
        shell: String = "/bin/sh",
        cwd: String = "",
        keep: Int = 5,
        enabled: Bool = true
    ) -> CronScript {
        CronScript(
            id: id,
            name: name,
            command: command,
            schedule: schedule,
            shell: shell,
            cwd: cwd,
            keep: keep,
            enabled: enabled
        )
    }

    func testListsFiltersAndShowsSyntheticAddRow() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        let scripts = [
            configScript(),
            configScript(
                id: "clean",
                name: "Cleanup",
                command: "rm -rf /tmp/nothing",
                schedule: "*/30 * * * *",
                shell: "/bin/zsh",
                keep: 2,
                enabled: false
            ),
        ]
        try CronConfigStore.save(scripts, to: configURL)
        let run = CronRun(
            scriptID: "backup",
            scriptName: "Backup notes",
            startedAt: date(1, 9, 0),
            finishedAt: date(1, 9, 0, 2),
            exitCode: 0,
            status: .success,
            output: "last-run-output",
            trigger: .scheduled
        )
        _ = try await store.insertCronRun(run, keep: 5)

        let bridge = PromptScriptBridge()
        let clock = ProviderClock(date(1, 9, 1))
        let provider = CronProvider(
            store: store,
            bridge: bridge,
            scheduler: nil,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh"],
            clock: { clock.now }
        )

        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.first?.title, "New scheduled script…")
        XCTAssertEqual(items.first?.badge, "new")
        XCTAssertEqual(items.first?.score, 9_000)
        XCTAssertEqual(items.first?.actions.first?.id, "add")

        let backup = try XCTUnwrap(items.first { $0.id == "backup" })
        XCTAssertEqual(backup.title, "Backup notes")
        XCTAssertEqual(backup.badge, "ENABLED")
        XCTAssertTrue(backup.subtitle?.contains("0 9 * * *") == true)
        XCTAssertTrue(backup.subtitle?.contains("echo backup") == true)
        XCTAssertTrue(backup.subtitle?.contains("ok · exit 0") == true)
        XCTAssertTrue(backup.subtitle?.contains("1m ago") == true)
        XCTAssertEqual(
            backup.actions.map(\.id),
            ["run", "cron-view-output", "toggle", "copy-command", "remove"]
        )
        XCTAssertEqual(backup.actions.first { $0.id == "toggle" }?.title, "Disable")
        let copyAction = try XCTUnwrap(backup.actions.first { $0.id == "copy-command" })
        XCTAssertEqual(copyAction.kind, .copyText)
        XCTAssertEqual(copyAction.value.text, "echo backup")
        guard case .text(let backupPreview)? = backup.preview else {
            return XCTFail("expected text preview")
        }
        XCTAssertTrue(backupPreview.contains("last-run-output"))

        let clean = try XCTUnwrap(items.first { $0.id == "clean" })
        XCTAssertEqual(clean.badge, "DISABLED")
        XCTAssertTrue(clean.subtitle?.contains("never run") == true)
        XCTAssertEqual(clean.actions.first { $0.id == "toggle" }?.title, "Enable")
        guard case .text(let cleanPreview)? = clean.preview else {
            return XCTFail("expected text preview")
        }
        XCTAssertTrue(cleanPreview.contains("No runs recorded yet."))

        let addContext = try await provider.search(SearchRequest(text: "add", isBound: true))
        XCTAssertEqual(addContext.first?.title, "Add Scheduled Script…")
        XCTAssertEqual(addContext.first?.badge, "new")
        XCTAssertEqual(addContext.first?.score, 10_000)
        XCTAssertEqual(addContext.first?.actions.first?.id, "add")

        let addWithName = try await provider.search(SearchRequest(text: "add Nightly", isBound: true))
        XCTAssertEqual(addWithName.first?.title, "Add Scheduled Script…")
        XCTAssertTrue(addWithName.first?.subtitle?.contains("Nightly") == true)
        XCTAssertEqual(addWithName.first?.actions.first?.value.text, "Nightly")

        let filtered = try await provider.search(SearchRequest(text: "backup", isBound: true))
        XCTAssertEqual(filtered.map(\.id), ["backup"])
        let none = try await provider.search(SearchRequest(text: "zzzzzz", isBound: true))
        XCTAssertTrue(none.isEmpty)
    }

    func testInvalidAndMalformedConfigAreVisibleAndRefused() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([
            configScript(id: "bad", name: "Bad", schedule: "not cron"),
        ], to: configURL)

        let bridge = PromptScriptBridge(answers: ["Name", "echo hi", "* * * * *", "/bin/sh", "", "5"])
        let provider = CronProvider(
            store: store,
            bridge: bridge,
            scheduler: nil,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh"],
            clock: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        let invalidItems = try await provider.search(SearchRequest(text: "", isBound: true))
        let row = try XCTUnwrap(invalidItems.first { $0.id == "bad" })
        XCTAssertEqual(row.badge, "INVALID")
        XCTAssertTrue(row.subtitle?.contains("schedule is invalid") == true)
        guard case .text(let preview)? = row.preview else {
            return XCTFail("expected preview")
        }
        XCTAssertTrue(preview.contains("Invalid:"))

        let runAction = try XCTUnwrap(row.actions.first { $0.id == "run" })
        try await provider.activate(row, action: runAction)
        let runNotifications = await bridge.notifications
        XCTAssertTrue(runNotifications.last?.contains("Cannot run Bad") == true)
        XCTAssertTrue(runNotifications.last?.contains("schedule is invalid") == true)

        // Malformed TOML is shown and never overwritten by add.
        let malformed = "[[scripts]\nthis is not toml\n"
        try malformed.write(to: configURL, atomically: true, encoding: .utf8)
        let errorItems = try await provider.search(SearchRequest(text: "", isBound: true))
        let errorRow = try XCTUnwrap(errorItems.first { $0.id == "cron-config-error" })
        XCTAssertEqual(errorRow.badge, "ERROR")
        XCTAssertTrue(errorRow.title.contains("could not be parsed"))
        let addAction = PaletteAction(id: "add", title: "Add", kind: .custom, value: .text(""))
        try await provider.activate(errorRow, action: addAction)
        let afterAdd = await bridge.notifications
        XCTAssertTrue(afterAdd.last?.contains("could not be parsed") == true)
        let prompts = await bridge.prompts
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), malformed)
    }

    func testAddPromptFlowWritesConfigAndInitializesSchedulerBaseline() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        let clock = ProviderClock(date(1, 10, 7))
        let executor = ProviderExecutor()
        let notifier = ProviderNotifier()
        let scheduler = makeScheduler(
            root: root, store: store, executor: executor, notifier: notifier, clock: clock
        )
        let scriptPath = try makeScript(home: root)
        let bridge = PromptScriptBridge(answers: [
            "Nightly Backup", scriptPath, "*/15 * * * *", "/bin/sh", "~/dev", "3",
        ])
        let provider = CronProvider(
            store: store,
            bridge: bridge,
            scheduler: scheduler,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin"],
            clock: { clock.now }
        )

        let items = try await provider.search(SearchRequest(text: "add", isBound: true))
        let addRow = try XCTUnwrap(items.first)
        let addAction = try XCTUnwrap(addRow.actions.first)
        try await provider.activate(addRow, action: addAction)

        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.count, 6)
        XCTAssertEqual(prompts.map(\.kind), [.text, .text, .text, .choice, .text, .text])
        XCTAssertEqual(prompts[0].title, "Script name")
        XCTAssertEqual(prompts[1].title, "Script path")
        XCTAssertEqual(prompts[1].placeholder, "~/scripts/backup.sh")
        XCTAssertTrue(prompts[2].title.contains("5 fields"))
        XCTAssertEqual(prompts[2].placeholder, "0 9 * * *")
        XCTAssertEqual(prompts[3].title, "Shell")
        XCTAssertEqual(prompts[3].placeholder, "/bin/sh", "default shell is $SHELL")
        XCTAssertTrue(prompts[3].options.contains("/bin/sh"))
        XCTAssertTrue(prompts[3].options.allSatisfy { $0.hasPrefix("/") })
        XCTAssertTrue(prompts[4].title.contains("Working directory"))
        XCTAssertTrue(prompts[5].title.contains("Keep last outputs"))

        let loaded = CronConfigLoader.load(from: configURL)
        XCTAssertNil(loaded.parseError)
        XCTAssertEqual(loaded.config.scripts.count, 1)
        let script = loaded.config.scripts[0]
        XCTAssertEqual(script.id, "nightly-backup")
        XCTAssertEqual(script.name, "Nightly Backup")
        XCTAssertEqual(script.command, scriptPath)
        XCTAssertEqual(script.schedule, "*/15 * * * *")
        XCTAssertEqual(script.shell, "/bin/sh")
        XCTAssertEqual(script.cwd, "~/dev")
        XCTAssertEqual(script.keep, 3)
        XCTAssertTrue(script.enabled)

        // Newly added script baseline is the latest slot, not immediate replay.
        let state = try await store.cronState(scriptID: "nightly-backup")
        XCTAssertEqual(state?.lastSlot, date(1, 10, 0))
        XCTAssertEqual(state?.enabled, true)
        XCTAssertEqual(state?.schedule, "*/15 * * * *")
        let notifications = await bridge.notifications
        XCTAssertTrue(notifications.last?.contains("Added Nightly Backup") == true)

        // A second script with defaults and the same name gets a unique id.
        let secondBridge = PromptScriptBridge(answers: [
            "Nightly Backup", scriptPath, "0 9 * * *", "/bin/sh", "", "",
        ])
        let secondProvider = CronProvider(
            store: store,
            bridge: secondBridge,
            scheduler: scheduler,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin"],
            clock: { clock.now }
        )
        let secondItems = try await secondProvider.search(SearchRequest(text: "add", isBound: true))
        try await secondProvider.activate(secondItems[0], action: secondItems[0].actions[0])
        let reloaded = CronConfigLoader.load(from: configURL)
        XCTAssertEqual(reloaded.config.scripts.map(\.id), ["nightly-backup", "nightly-backup-2"])
        let second = reloaded.config.scripts[1]
        XCTAssertEqual(second.command, scriptPath)
        XCTAssertEqual(second.shell, "/bin/sh")
        XCTAssertEqual(second.cwd, "")
        XCTAssertEqual(second.keep, 5)
        XCTAssertTrue(second.enabled)
    }

    func testAddValidationRejectsBadInputWithoutSaving() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        let original = [configScript()]
        try CronConfigStore.save(original, to: configURL)
        let originalBytes = try Data(contentsOf: configURL)
        let scriptPath = try makeScript(home: root)
        _ = try makeScript(home: root, relativePath: "bin/not-exec.sh", executable: false)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("bin/folder.sh"),
            withIntermediateDirectories: true
        )
        let outsideShellPath = root.appendingPathComponent("bin/fake-shell").path
        try "#!/bin/sh\n".write(toFile: outsideShellPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: outsideShellPath
        )

        let cases: [(answers: [String?], expected: String)] = [
            ([""], "Script name is required"),
            (["Bad", ""], "Script path is required"),
            (["Bad", "relative/backup.sh"], "absolute or ~ path"),
            (["Bad", "~/bin/missing.sh"], "does not exist"),
            (["Bad", "~/bin/folder.sh"], "is a directory"),
            (["Bad", "~/bin/not-exec.sh"], "not executable"),
            (["Bad", scriptPath, "not cron"], "Invalid schedule"),
            (["Bad", scriptPath, "* * * * *", "zsh"], "absolute path"),
            (["Bad", scriptPath, "* * * * *", "/no/such/shell"], "not an installed executable"),
            (["Bad", scriptPath, "* * * * *", outsideShellPath], "not an installed executable"),
            (["Bad", scriptPath, "* * * * *", "/bin/sh", "", "0"], "Keep must be a whole number"),
        ]
        for testCase in cases {
            let bridge = PromptScriptBridge(answers: testCase.answers)
            let provider = CronProvider(
                store: store,
                bridge: bridge,
                scheduler: nil,
                configURL: configURL,
                home: root.path,
                environment: ["SHELL": "/bin/sh"],
                clock: { Date(timeIntervalSince1970: 1_700_000_000) }
            )
            let row = PaletteItem(
                id: "add-new",
                title: "New scheduled script…",
                providerID: "cron"
            )
            let action = PaletteAction(id: "add", title: "New", kind: .custom, value: .text(""))
            try await provider.activate(row, action: action)
            let messages = await bridge.notifications
            XCTAssertTrue(
                messages.last?.contains(testCase.expected) == true,
                "expected \(testCase.expected) in \(String(describing: messages.last))"
            )
            XCTAssertEqual(try Data(contentsOf: configURL), originalBytes)
        }

        // Cancelling the first prompt saves nothing and sends no error toast.
        let cancelBridge = PromptScriptBridge(answers: [])
        let cancelProvider = CronProvider(
            store: store,
            bridge: cancelBridge,
            scheduler: nil,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh"],
            clock: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        try await cancelProvider.activate(
            PaletteItem(id: "add-new", title: "New", providerID: "cron"),
            action: PaletteAction(id: "add", title: "New", kind: .custom, value: .text(""))
        )
        let cancelNotifications = await cancelBridge.notifications
        XCTAssertTrue(cancelNotifications.isEmpty)
        XCTAssertEqual(try Data(contentsOf: configURL), originalBytes)

        // Shell prompt is a choice listing only the discovered executable shells.
        let shellBridge = PromptScriptBridge(
            answers: ["Bad", scriptPath, "* * * * *", "zsh"]
        )
        let shellProvider = CronProvider(
            store: store,
            bridge: shellBridge,
            scheduler: nil,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/zsh"],
            clock: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        try await shellProvider.activate(
            PaletteItem(id: "add-new", title: "New", providerID: "cron"),
            action: PaletteAction(id: "add", title: "New", kind: .custom, value: .text(""))
        )
        let prompts = await shellBridge.prompts
        XCTAssertEqual(prompts[3].kind, .choice)
        XCTAssertEqual(prompts[3].title, "Shell")
        XCTAssertTrue(prompts[3].options.contains("/bin/zsh"))
        XCTAssertEqual(prompts[3].placeholder, "/bin/zsh")
    }

    func testToggleAndDeletePersistAndReloadScheduler() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([configScript(schedule: "* * * * *")], to: configURL)
        let clock = ProviderClock(date(1, 10, 0))
        let executor = ProviderExecutor()
        let notifier = ProviderNotifier()
        let scheduler = makeScheduler(
            root: root, store: store, executor: executor, notifier: notifier, clock: clock
        )
        await scheduler.reload()
        _ = try await store.insertCronRun(
            CronRun(
                scriptID: "backup",
                scriptName: "Backup notes",
                startedAt: date(1, 9, 0),
                finishedAt: date(1, 9, 0, 1),
                exitCode: 0,
                status: .success,
                output: "saved output"
            ),
            keep: 5
        )
        let bridge = PromptScriptBridge()
        let provider = CronProvider(
            store: store,
            bridge: bridge,
            scheduler: scheduler,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh"],
            clock: { clock.now }
        )

        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        let row = try XCTUnwrap(items.first { $0.id == "backup" })
        let toggle = try XCTUnwrap(row.actions.first { $0.id == "toggle" })
        try await provider.activate(row, action: toggle)
        XCTAssertFalse(CronConfigLoader.load(from: configURL).config.scripts[0].enabled)
        var state = try await store.cronState(scriptID: "backup")
        XCTAssertEqual(state?.enabled, false)
        let disabledNotifications = await bridge.notifications
        XCTAssertTrue(disabledNotifications.last?.contains("Disabled Backup notes") == true)

        // Re-enable at 10:30: baseline resets to 10:30's latest occurrence.
        clock.now = date(1, 10, 30)
        let refreshed = try await provider.search(SearchRequest(text: "", isBound: true))
        let disabledRow = try XCTUnwrap(refreshed.first { $0.id == "backup" })
        XCTAssertEqual(disabledRow.badge, "DISABLED")
        let enable = try XCTUnwrap(disabledRow.actions.first { $0.id == "toggle" })
        try await provider.activate(disabledRow, action: enable)
        XCTAssertTrue(CronConfigLoader.load(from: configURL).config.scripts[0].enabled)
        state = try await store.cronState(scriptID: "backup")
        XCTAssertEqual(state?.enabled, true)
        XCTAssertEqual(state?.lastSlot, date(1, 10, 30), "enabled script baseline resets at 10:30")

        // Delete requires confirm; cancel leaves script and runs.
        await bridge.enqueue(["false"])
        let deleteAction = PaletteAction(id: "remove", title: "Delete script…", kind: .custom, value: .text("backup"))
        try await provider.activate(disabledRow, action: deleteAction)
        XCTAssertEqual(CronConfigLoader.load(from: configURL).config.scripts.count, 1)
        let runsBeforeDelete = try await store.latestCronRun(scriptID: "backup")
        XCTAssertNotNil(runsBeforeDelete)
        let cancelPrompts = await bridge.prompts
        XCTAssertEqual(cancelPrompts.last?.kind, .confirm)
        XCTAssertTrue(cancelPrompts.last?.title.contains("Backup notes") == true)

        await bridge.enqueue(["true"])
        try await provider.activate(disabledRow, action: deleteAction)
        XCTAssertTrue(CronConfigLoader.load(from: configURL).config.scripts.isEmpty)
        let runsAfter = try await store.cronRuns(scriptID: "backup")
        XCTAssertTrue(runsAfter.isEmpty)
        let stateAfter = try await store.cronState(scriptID: "backup")
        XCTAssertNil(stateAfter)
        let deletedNotifications = await bridge.notifications
        XCTAssertTrue(deletedNotifications.last?.contains("Deleted Backup notes") == true)
    }

    func testRunActionUsesSchedulerAndViewOutputHandlesMissingAndTruncated() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([configScript()], to: configURL)
        let clock = ProviderClock(date(1, 10, 0))
        let executor = ProviderExecutor()
        await executor.configure(status: .success, exitCode: 0, output: "hello output")
        let notifier = ProviderNotifier()
        let scheduler = makeScheduler(
            root: root, store: store, executor: executor, notifier: notifier, clock: clock
        )
        await scheduler.reload()
        let bridge = PromptScriptBridge()
        let provider = CronProvider(
            store: store,
            bridge: bridge,
            scheduler: scheduler,
            configURL: configURL,
            home: root.path,
            environment: ["SHELL": "/bin/sh"],
            clock: { clock.now }
        )

        let before = try await provider.search(SearchRequest(text: "", isBound: true))
        let row = try XCTUnwrap(before.first { $0.id == "backup" })
        let viewAction = try XCTUnwrap(row.actions.first { $0.id == "cron-view-output" })
        try await provider.activate(row, action: viewAction)
        let noRunNotes = await bridge.notifications
        XCTAssertTrue(noRunNotes.last?.contains("No runs recorded") == true)

        let runAction = try XCTUnwrap(row.actions.first { $0.id == "run" })
        try await provider.activate(row, action: runAction)
        let calls = await executor.calls
        XCTAssertEqual(calls, [.init(scriptID: "backup", trigger: .manual)])
        let fetchedLatest = try await store.latestCronRun(scriptID: "backup")
        let latest = try XCTUnwrap(fetchedLatest)
        XCTAssertEqual(latest.trigger, .manual)
        XCTAssertEqual(latest.output, "hello output")
        let ranNotes = await bridge.notifications
        XCTAssertTrue(ranNotes.last?.contains("Backup notes: ok · exit 0") == true)
        let schedulerNotes = await notifier.messages
        XCTAssertEqual(schedulerNotes.count, 1)
        XCTAssertTrue(schedulerNotes[0].0.contains("Backup notes"))

        let after = try await provider.search(SearchRequest(text: "", isBound: true))
        let updated = try XCTUnwrap(after.first { $0.id == "backup" })
        XCTAssertTrue(updated.subtitle?.contains("ok · exit 0") == true)
        guard case .text(let preview)? = updated.preview else {
            return XCTFail("expected preview")
        }
        XCTAssertTrue(preview.contains("hello output"))

        // The fallback view-output activation copies the saved output.
        let viewAfter = try XCTUnwrap(updated.actions.first { $0.id == "cron-view-output" })
        try await provider.activate(updated, action: viewAfter)
        let copies = await bridge.copies
        XCTAssertEqual(copies.last, "hello output")

        // Truncated output keeps its marker in previews.
        let truncated = CronRun(
            scriptID: "backup",
            scriptName: "Backup notes",
            startedAt: date(1, 10, 5),
            finishedAt: date(1, 10, 5, 1),
            exitCode: 0,
            status: .success,
            output: CronOutputCap.truncationMarker + "tail-only",
            truncated: true
        )
        _ = try await store.insertCronRun(truncated, keep: 5)
        let truncatedItems = try await provider.search(SearchRequest(text: "", isBound: true))
        let truncatedRow = try XCTUnwrap(truncatedItems.first { $0.id == "backup" })
        guard case .text(let truncatedPreview)? = truncatedRow.preview else {
            return XCTFail("expected preview")
        }
        XCTAssertTrue(truncatedPreview.contains("truncated"))
        XCTAssertTrue(truncatedPreview.contains("tail-only"))
    }
}
