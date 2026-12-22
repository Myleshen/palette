import Foundation
import PaletteCore

public enum CronManualOutcome: Sendable, Equatable {
    case ran(CronRun)
    case alreadyRunning
    case unavailable(String)
}

/// In-app cron scheduler. Ticks once a second while Palette is running, checks
/// the local calendar, and runs each due script with at most one execution in
/// flight per script. Missed slots (sleep, quit, clock jump) coalesce to one
/// run at the latest elapsed occurrence.
@MainActor
public final class CronScheduler {
    public private(set) var config = CronConfig()
    public private(set) var diagnostics: [Diagnostic] = []

    private let configURL: URL
    private let store: PaletteStore
    private let executor: any CronExecuting
    private let notifier: any CronNotifying
    private let clock: @Sendable () -> Date
    private let timerInterval: TimeInterval
    private let home: String
    private let calendar: Calendar

    private var validScripts: [String: CronScript] = [:]
    private var schedules: [String: CronSchedule] = [:]
    private var lastSlots: [String: Date] = [:]
    private var running: Set<String> = []
    private var runTasks: [String: Task<Void, Never>] = [:]
    private var timer: Timer?
    private var started = false
    private var isTicking = false

    public init(
        configURL: URL,
        store: PaletteStore,
        executor: any CronExecuting = ShellCronExecutor(),
        notifier: any CronNotifying = SystemCronNotifier(),
        clock: @escaping @Sendable () -> Date = { Date() },
        timerInterval: TimeInterval = 1,
        home: String = NSHomeDirectory(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.configURL = configURL
        self.store = store
        self.executor = executor
        self.notifier = notifier
        self.clock = clock
        self.timerInterval = max(0.1, timerInterval)
        self.home = home
        self.calendar = calendar
    }

    public var isStarted: Bool { started }

    public func start() async {
        guard !started else {
            await reload()
            return
        }
        started = true
        await reload()
        rescheduleTimer()
    }

    public func stop() {
        started = false
        timer?.invalidate()
        timer = nil
    }

    /// Schedules one wake for the next due occurrence; nil disables the timer
    /// when no enabled script has a usable schedule.
    private func rescheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard started, let next = nextFireDate() else { return }
        let delay = max(timerInterval, next.timeIntervalSince(clock()))
        let timer = Timer(timeInterval: max(0.05, delay), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.tick()
                self.rescheduleTimer()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func nextFireDate() -> Date? {
        let now = clock()
        var next: Date?
        for script in config.scripts where script.enabled {
            guard validScripts[script.id] != nil, let schedule = schedules[script.id] else { continue }
            if let previous = lastSlots[script.id],
               let latest = schedule.latestOccurrence(atOrBefore: now, calendar: calendar),
               latest > previous {
                return now
            }
            guard let occurrence = schedule.nextOccurrence(after: now, calendar: calendar) else { continue }
            if next == nil || occurrence < next! {
                next = occurrence
            }
        }
        return next
    }

    public func reload() async {
        let now = clock()
        let load = CronConfigLoader.load(from: configURL)
        config = load.config
        diagnostics = load.diagnostics
        for diagnostic in load.diagnostics {
            Log.shared.warn(diagnostic.message, source: "cron")
        }

        var nextValid: [String: CronScript] = [:]
        var nextSchedules: [String: CronSchedule] = [:]
        for script in load.config.scripts {
            guard CronScriptValidator.isValid(script),
                  let schedule = try? CronSchedule.parse(script.schedule) else { continue }
            nextValid[script.id] = script
            nextSchedules[script.id] = schedule
        }

        let stored = (try? await store.cronStates()) ?? [:]
        var slots: [String: Date] = [:]
        for (id, state) in stored { slots[id] = state.lastSlot }

        let configuredIDs = Set(load.config.scripts.map(\.id))
        if stored.keys.contains(where: { !configuredIDs.contains($0) }) {
            do {
                try await store.pruneCronState(keeping: configuredIDs)
            } catch {
                Log.shared.warn("Could not prune cron state: \(error.localizedDescription)", source: "cron")
            }
            for id in stored.keys where !configuredIDs.contains(id) {
                slots.removeValue(forKey: id)
            }
        }

        for script in load.config.scripts {
            let state = stored[script.id]
            guard let valid = nextValid[script.id], valid.id == script.id else {
                // An invalid row is skipped; mark any existing state disabled
                // so fixing it later starts a fresh baseline.
                if let state {
                    try? await store.setCronLastSlot(
                        scriptID: script.id,
                        slot: state.lastSlot,
                        schedule: state.schedule,
                        enabled: false,
                        at: now
                    )
                }
                continue
            }

            if script.enabled, let schedule = nextSchedules[script.id] {
                let configChanged = state == nil
                    || state?.enabled != true
                    || state?.schedule != script.schedule
                if configChanged || slots[script.id] == nil {
                    let baseline = schedule.latestOccurrence(atOrBefore: now, calendar: calendar) ?? now
                    slots[script.id] = baseline
                    do {
                        try await store.setCronLastSlot(
                            scriptID: script.id,
                            slot: baseline,
                            schedule: script.schedule,
                            enabled: true,
                            at: now
                        )
                    } catch {
                        Log.shared.warn("Could not save cron baseline for \(script.id): \(error.localizedDescription)", source: "cron")
                    }
                }
            } else if let existingSlot = state?.lastSlot ?? slots[script.id] {
                // Disabled scripts keep their slot but are marked disabled, so
                // enabling them later initializes a fresh baseline.
                slots[script.id] = existingSlot
                if state?.enabled != false || state?.schedule != script.schedule {
                    do {
                        try await store.setCronLastSlot(
                            scriptID: script.id,
                            slot: existingSlot,
                            schedule: script.schedule,
                            enabled: false,
                            at: now
                        )
                    } catch {
                        Log.shared.warn("Could not save cron state for \(script.id): \(error.localizedDescription)", source: "cron")
                    }
                }
            }
        }

        for id in Array(slots.keys) where !configuredIDs.contains(id) {
            slots.removeValue(forKey: id)
        }
        lastSlots = slots
        validScripts = nextValid
        schedules = nextSchedules
        rescheduleTimer()
    }

    /// Checks every enabled script against the persisted last slot. Called by
    /// the one-second timer and on system wake (and safe to call after a
    /// wall-clock jump).
    public func tick(now: Date? = nil) async {
        guard !isTicking else { return }
        isTicking = true
        defer {
            isTicking = false
            rescheduleTimer()
        }
        let current = now ?? clock()

        for script in config.scripts where script.enabled {
            guard validScripts[script.id] != nil, let schedule = schedules[script.id] else { continue }
            guard let latest = schedule.latestOccurrence(atOrBefore: current, calendar: calendar) else { continue }
            let previous = lastSlots[script.id]
            if previous == nil {
                lastSlots[script.id] = latest
                try? await store.setCronLastSlot(
                    scriptID: script.id,
                    slot: latest,
                    schedule: script.schedule,
                    enabled: true,
                    at: current
                )
                continue
            }
            guard let previous, latest > previous else { continue }

            // Advance the slot before running (or skipping for overlap), so a
            // slow script never accumulates a backlog and a wake coalesces.
            lastSlots[script.id] = latest
            do {
                try await store.setCronLastSlot(
                    scriptID: script.id,
                    slot: latest,
                    schedule: script.schedule,
                    enabled: true,
                    at: current
                )
            } catch {
                Log.shared.warn("Could not advance cron slot for \(script.id): \(error.localizedDescription)", source: "cron")
            }

            if running.contains(script.id) {
                Log.shared.info("Skipping scheduled run of \(script.displayName): previous run still active", source: "cron")
                continue
            }
            running.insert(script.id)
            runTasks[script.id] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.running.remove(script.id)
                    self.runTasks.removeValue(forKey: script.id)
                }
                _ = await self.perform(script: script, trigger: .scheduled)
            }
        }
    }

    public func runNow(scriptID: String) async -> CronManualOutcome {
        guard let script = validScripts[scriptID] else {
            let reason = config.scripts.first(where: { $0.id == scriptID })
                .flatMap { CronScriptValidator.issues(for: $0).first }
                ?? "script not found"
            return .unavailable(reason)
        }
        if running.contains(scriptID) {
            await notifier.notify(
                title: "\(script.displayName) skipped",
                body: "This script is already running"
            )
            return .alreadyRunning
        }
        running.insert(scriptID)
        defer { running.remove(scriptID) }
        let run = await perform(script: script, trigger: .manual)
        return .ran(run)
    }

    public func isRunning(scriptID: String) -> Bool {
        running.contains(scriptID)
    }

    /// Waits for scheduled runs started by `tick` to finish. Manual runs are
    /// awaited by `runNow` itself.
    public func waitUntilIdle() async {
        while !runTasks.isEmpty {
            let tasks = Array(runTasks.values)
            for task in tasks { await task.value }
        }
    }

    private func perform(script: CronScript, trigger: CronRunTrigger) async -> CronRun {
        let run = await executor.execute(script, trigger: trigger, home: home)
        do {
            _ = try await store.insertCronRun(run, keep: script.keep)
        } catch {
            Log.shared.warn("Could not save cron run for \(script.displayName): \(error.localizedDescription)", source: "cron")
        }
        let content = CronRunNotification.content(for: run)
        await notifier.notify(title: content.title, body: content.body)
        return run
    }
}
