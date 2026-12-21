import XCTest
@testable import PaletteCore
@testable import PalettePlatform

private final class TestClock: @unchecked Sendable {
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

private actor FakeCronExecutor: CronExecuting {
    struct Call: Equatable, Sendable {
        var scriptID: String
        var trigger: CronRunTrigger
    }

    private(set) var calls: [Call] = []
    private var outcomes: [String: CronRunStatus] = [:]
    private var exitCodes: [String: Int] = [:]
    private var holdNext = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func setOutcome(scriptID: String, status: CronRunStatus, exitCode: Int?) {
        outcomes[scriptID] = status
        if let exitCode { exitCodes[scriptID] = exitCode }
    }

    func setHold(_ hold: Bool) {
        holdNext = hold
    }

    func releaseAll() {
        let pending = held
        held = []
        for continuation in pending { continuation.resume() }
    }

    func waitForCalls(_ count: Int) async {
        if calls.count >= count { return }
        await withCheckedContinuation { continuation in
            waiters.append((count, continuation))
        }
    }

    private func wakeWaiters() {
        var remaining: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in waiters {
            if calls.count >= waiter.count {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }

    func execute(_ script: CronScript, trigger: CronRunTrigger, home: String) async -> CronRun {
        calls.append(Call(scriptID: script.id, trigger: trigger))
        wakeWaiters()
        if holdNext {
            await withCheckedContinuation { continuation in
                held.append(continuation)
            }
        }
        let status = outcomes[script.id] ?? .success
        let code = exitCodes[script.id] ?? (status == .success ? 0 : 1)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000 + Double(calls.count * 10))
        return CronRun(
            scriptID: script.id,
            scriptName: script.displayName,
            startedAt: stamp,
            finishedAt: stamp.addingTimeInterval(1),
            exitCode: status == .spawnError ? nil : code,
            status: status,
            output: "output-\(calls.count)",
            truncated: false,
            trigger: trigger
        )
    }
}

private actor RecordingNotifier: CronNotifying {
    struct Message: Equatable, Sendable {
        var title: String
        var body: String
    }

    private(set) var messages: [Message] = []

    func notify(title: String, body: String) async {
        messages.append(Message(title: title, body: body))
    }
}

@MainActor
final class CronSchedulerTests: XCTestCase {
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

    private func script(
        id: String = "min",
        schedule: String = "* * * * *",
        enabled: Bool = true,
        keep: Int = 5
    ) -> CronScript {
        CronScript(
            id: id,
            name: id.capitalized,
            command: "echo \(id)",
            schedule: schedule,
            shell: "/bin/sh",
            cwd: "",
            keep: keep,
            enabled: enabled
        )
    }

    private func makeStore() throws -> (PaletteStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-cron-sched-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try PaletteStore(path: root.appendingPathComponent("palette.sqlite").path)
        return (store, root)
    }

    private func makeScheduler(
        root: URL,
        store: PaletteStore,
        executor: FakeCronExecutor,
        notifier: RecordingNotifier,
        clock: TestClock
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

    func testNewScriptBaselineDoesNotFirePastSlotsAndFiresOnNextSlot() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([script(id: "five", schedule: "*/5 * * * *")], to: configURL)

        let clock = TestClock(date(1, 10, 7))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)

        await scheduler.reload()
        let baseline = try await store.cronState(scriptID: "five")
        XCTAssertEqual(baseline?.lastSlot, date(1, 10, 5))
        XCTAssertEqual(baseline?.enabled, true)
        XCTAssertEqual(baseline?.schedule, "*/5 * * * *")

        await scheduler.tick(now: date(1, 10, 7))
        await scheduler.tick(now: date(1, 10, 9))
        let noCalls = await executor.calls
        XCTAssertTrue(noCalls.isEmpty, "baseline must not replay past slots")

        await scheduler.tick(now: date(1, 10, 10))
        await executor.waitForCalls(1)
        await scheduler.waitUntilIdle()
        let calls = await executor.calls
        XCTAssertEqual(calls, [.init(scriptID: "five", trigger: .scheduled)])
        let state = try await store.cronState(scriptID: "five")
        XCTAssertEqual(state?.lastSlot, date(1, 10, 10))
        let latest = try await store.latestCronRun(scriptID: "five")
        XCTAssertEqual(latest?.status, .success)
        XCTAssertEqual(latest?.trigger, .scheduled)
    }

    func testMissedRunsCoalesceToOneOnRelaunchAndWake() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([script()], to: configURL)

        let clock = TestClock(date(1, 10, 0, 30))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let first = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await first.reload()
        await first.tick(now: date(1, 10, 0, 30))
        let initialCalls = await executor.calls
        XCTAssertTrue(initialCalls.isEmpty)

        // Relaunch seven minutes later: 10:01…10:07 elapsed while Palette was closed.
        clock.now = date(1, 10, 7, 30)
        let second = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await second.reload()
        let preserved = try await store.cronState(scriptID: "min")
        XCTAssertEqual(preserved?.lastSlot, date(1, 10, 0))

        await second.tick(now: date(1, 10, 7, 30))
        await executor.waitForCalls(1)
        await second.waitUntilIdle()
        let afterLaunch = await executor.calls
        XCTAssertEqual(afterLaunch.count, 1, "missed occurrences must coalesce to one run")
        let afterLaunchState = try await store.cronState(scriptID: "min")
        XCTAssertEqual(afterLaunchState?.lastSlot, date(1, 10, 7))

        // A further tick in the same minute does nothing.
        await second.tick(now: date(1, 10, 7, 50))
        let sameMinute = await executor.calls
        XCTAssertEqual(sameMinute.count, 1)

        // Wake at 10:20: 13 slots elapsed, still one run.
        clock.now = date(1, 10, 20)
        await second.tick(now: date(1, 10, 20))
        await executor.waitForCalls(2)
        await second.waitUntilIdle()
        let afterWake = await executor.calls
        XCTAssertEqual(afterWake.count, 2)
        let wakeState = try await store.cronState(scriptID: "min")
        XCTAssertEqual(wakeState?.lastSlot, date(1, 10, 20))
    }

    func testOverlapIsSkippedNotQueued() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([script()], to: configURL)

        let clock = TestClock(date(1, 10, 0))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await scheduler.reload()
        await executor.setHold(true)

        await scheduler.tick(now: date(1, 10, 1))
        await executor.waitForCalls(1)
        // The first run is still active when 10:02 arrives.
        await scheduler.tick(now: date(1, 10, 2))
        let whileHeld = await executor.calls
        XCTAssertEqual(whileHeld.count, 1)
        let stepped = try await store.cronState(scriptID: "min")
        XCTAssertEqual(stepped?.lastSlot, date(1, 10, 2), "skipped slot should still advance")

        let manual = await scheduler.runNow(scriptID: "min")
        XCTAssertEqual(manual, .alreadyRunning)
        let afterManual = await executor.calls
        XCTAssertEqual(afterManual.count, 1)

        await executor.setHold(false)
        await executor.releaseAll()
        await scheduler.waitUntilIdle()
        await scheduler.tick(now: date(1, 10, 2, 30))
        let stillOne = await executor.calls
        XCTAssertEqual(stillOne.count, 1)

        await scheduler.tick(now: date(1, 10, 3))
        await executor.waitForCalls(2)
        await scheduler.waitUntilIdle()
        let calls = await executor.calls
        XCTAssertEqual(calls.count, 2, "the skipped slot must not queue behind the active run")
    }

    func testEnablingAndScheduleChangeInitializeFreshBaseline() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([script(enabled: false)], to: configURL)

        let clock = TestClock(date(1, 10, 0))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await scheduler.reload()
        await scheduler.tick(now: date(1, 10, 10))
        let disabledCalls = await executor.calls
        XCTAssertTrue(disabledCalls.isEmpty)
        let disabledState = try await store.cronState(scriptID: "min")
        XCTAssertNil(disabledState)

        // Enable it at 10:30; 10:00…10:30 are not replayed.
        clock.now = date(1, 10, 30)
        try CronConfigStore.save([script(enabled: true)], to: configURL)
        await scheduler.reload()
        let enabledState = try await store.cronState(scriptID: "min")
        XCTAssertEqual(enabledState?.lastSlot, date(1, 10, 30))
        XCTAssertEqual(enabledState?.enabled, true)

        await scheduler.tick(now: date(1, 10, 30))
        let afterEnable = await executor.calls
        XCTAssertTrue(afterEnable.isEmpty)
        await scheduler.tick(now: date(1, 10, 31))
        await executor.waitForCalls(1)
        await scheduler.waitUntilIdle()

        // Change the schedule to every 5 minutes at 11:00; baseline resets.
        clock.now = date(1, 11, 0)
        try CronConfigStore.save([script(schedule: "*/5 * * * *", enabled: true)], to: configURL)
        await scheduler.reload()
        let changedState = try await store.cronState(scriptID: "min")
        XCTAssertEqual(changedState?.lastSlot, date(1, 11, 0))
        XCTAssertEqual(changedState?.schedule, "*/5 * * * *")
        await scheduler.tick(now: date(1, 11, 0))
        let afterChange = await executor.calls
        XCTAssertEqual(afterChange.count, 1)
        await scheduler.tick(now: date(1, 11, 5))
        await executor.waitForCalls(2)
        await scheduler.waitUntilIdle()
    }

    func testBackwardClockJumpDoesNotFire() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([script()], to: configURL)

        let clock = TestClock(date(1, 10, 10))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await scheduler.reload()
        await scheduler.tick(now: date(1, 10, 11))
        await executor.waitForCalls(1)
        await scheduler.waitUntilIdle()

        await scheduler.tick(now: date(1, 10, 5))
        let back = await executor.calls
        XCTAssertEqual(back.count, 1, "a backward clock jump must not fire")
        let state = try await store.cronState(scriptID: "min")
        XCTAssertEqual(state?.lastSlot, date(1, 10, 11))

        await scheduler.tick(now: date(1, 10, 12))
        await executor.waitForCalls(2)
        await scheduler.waitUntilIdle()
    }

    func testNotifiesOnBothSuccessAndFailure() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([
            script(id: "good"),
            script(id: "bad"),
        ], to: configURL)

        let clock = TestClock(date(1, 10, 0))
        let executor = FakeCronExecutor()
        await executor.setOutcome(scriptID: "good", status: .success, exitCode: 0)
        await executor.setOutcome(scriptID: "bad", status: .failed, exitCode: 7)
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await scheduler.reload()
        await scheduler.tick(now: date(1, 10, 1))
        await executor.waitForCalls(2)
        await scheduler.waitUntilIdle()

        let messages = await notifier.messages
        XCTAssertEqual(messages.count, 2)
        XCTAssertTrue(messages.contains {
            $0.title.contains("Good") && $0.body.contains("Exit 0")
        }, "\(messages)")
        XCTAssertTrue(messages.contains {
            $0.title.contains("Bad") && $0.body.contains("Exit 7")
        }, "\(messages)")

        let spawnRun = CronRun(
            scriptID: "s",
            scriptName: "Broken",
            startedAt: Date(),
            finishedAt: Date(),
            spawnError: "Shell is not executable: /nope",
            status: .spawnError
        )
        let spawnContent = CronRunNotification.content(for: spawnRun)
        XCTAssertTrue(spawnContent.title.contains("Broken"))
        XCTAssertTrue(spawnContent.body.contains("Could not start"))

        let signalRun = CronRun(
            scriptID: "s",
            scriptName: "Killed",
            startedAt: Date(),
            finishedAt: Date(),
            signal: 9,
            status: .failed
        )
        let signalContent = CronRunNotification.content(for: signalRun)
        XCTAssertTrue(signalContent.body.contains("Signal 9"))
    }

    func testManualRunUsesRunnerAndDoesNotMoveScheduleSlot() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        try CronConfigStore.save([script(enabled: false)], to: configURL)

        let clock = TestClock(date(1, 10, 0))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await scheduler.reload()

        // Manual runs are allowed for disabled-but-valid scripts.
        let outcome = await scheduler.runNow(scriptID: "min")
        guard case .ran(let run) = outcome else {
            return XCTFail("expected manual run, got \(outcome)")
        }
        XCTAssertEqual(run.trigger, .manual)
        XCTAssertEqual(run.status, .success)
        let calls = await executor.calls
        XCTAssertEqual(calls, [.init(scriptID: "min", trigger: .manual)])
        let latest = try await store.latestCronRun(scriptID: "min")
        XCTAssertEqual(latest?.trigger, .manual)
        let state = try await store.cronState(scriptID: "min")
        XCTAssertNil(state)
        let messages = await notifier.messages
        XCTAssertEqual(messages.count, 1)
        XCTAssertTrue(messages[0].title.contains("Min"))

        try CronConfigStore.save([script(schedule: "not cron")], to: configURL)
        await scheduler.reload()
        let invalid = await scheduler.runNow(scriptID: "min")
        guard case .unavailable(let reason) = invalid else {
            return XCTFail("invalid script must not run")
        }
        XCTAssertTrue(reason.contains("schedule"))
    }

    func testInvalidDisabledAndDeletedScriptsAreHandled() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("cron.toml")
        let invalid = script(id: "invalid", schedule: "bad schedule")
        try CronConfigStore.save([invalid, script(id: "off", enabled: false)], to: configURL)

        let clock = TestClock(date(1, 10, 0))
        let executor = FakeCronExecutor()
        let notifier = RecordingNotifier()
        let scheduler = makeScheduler(root: root, store: store, executor: executor, notifier: notifier, clock: clock)
        await scheduler.reload()
        XCTAssertTrue(scheduler.diagnostics.contains { $0.message.contains("invalid") })
        await scheduler.tick(now: date(1, 10, 30))
        let calls = await executor.calls
        XCTAssertTrue(calls.isEmpty)

        try CronConfigStore.save([], to: configURL)
        await scheduler.reload()
        let states = try await store.cronStates()
        XCTAssertTrue(states.isEmpty, "deleted scripts drop their scheduler state")
        await scheduler.tick(now: date(1, 10, 31))
        let afterDelete = await executor.calls
        XCTAssertTrue(afterDelete.isEmpty)
    }
}
