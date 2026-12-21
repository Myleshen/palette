import Foundation
import PaletteCore

public enum CronRunStatus: String, Sendable, Codable, Equatable {
    case success
    case failed
    case spawnError = "spawn_error"
}

public enum CronRunTrigger: String, Sendable, Codable, Equatable {
    case scheduled
    case manual
}

/// One completed execution of a scheduled script, stored in SQLite so output
/// and exit state survive relaunches.
public struct CronRun: Identifiable, Equatable, Sendable {
    public var id: String
    public var scriptID: String
    public var scriptName: String
    public var startedAt: Date
    public var finishedAt: Date
    public var exitCode: Int?
    public var signal: Int?
    public var spawnError: String?
    public var status: CronRunStatus
    public var output: String
    public var truncated: Bool
    public var trigger: CronRunTrigger

    public init(
        id: String = UUID().uuidString,
        scriptID: String,
        scriptName: String,
        startedAt: Date,
        finishedAt: Date,
        exitCode: Int? = nil,
        signal: Int? = nil,
        spawnError: String? = nil,
        status: CronRunStatus,
        output: String = "",
        truncated: Bool = false,
        trigger: CronRunTrigger = .scheduled
    ) {
        self.id = id
        self.scriptID = scriptID
        self.scriptName = scriptName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.exitCode = exitCode
        self.signal = signal
        self.spawnError = spawnError
        self.status = status
        self.output = output
        self.truncated = truncated
        self.trigger = trigger
    }

    public var duration: TimeInterval {
        max(0, finishedAt.timeIntervalSince(startedAt))
    }

    /// A compact line with exit state, e.g. `ok · exit 0`.
    public var statusText: String {
        switch status {
        case .success:
            return "ok · exit \(exitCode ?? 0)"
        case .failed:
            if let signal {
                return "failed · signal \(signal)"
            }
            if let exitCode {
                return "failed · exit \(exitCode)"
            }
            return "failed"
        case .spawnError:
            return "could not start"
        }
    }

    /// One-line description used in `/cron` and Settings.
    public var summary: String {
        var text = statusText
        if status == .spawnError, let spawnError, !spawnError.isEmpty {
            text += " (\(spawnError))"
        }
        let seconds = duration
        if seconds >= 1 {
            text += String(format: " · %.1fs", seconds)
        }
        return text
    }
}

/// Last scheduled slot handled for a script. Advancing this slot is persisted
/// before a run starts, so a wake or relaunch coalesces missed occurrences to
/// one run and never replays a slot twice.
public struct CronState: Equatable, Sendable {
    public var scriptID: String
    public var lastSlot: Date
    /// Schedule and enabled flag from the config that produced `lastSlot`.
    /// A change resets the baseline so an edited or re-enabled script does not
    /// immediately replay old slots.
    public var schedule: String?
    public var enabled: Bool
    public var updatedAt: Date

    public init(
        scriptID: String,
        lastSlot: Date,
        schedule: String? = nil,
        enabled: Bool = true,
        updatedAt: Date
    ) {
        self.scriptID = scriptID
        self.lastSlot = lastSlot
        self.schedule = schedule
        self.enabled = enabled
        self.updatedAt = updatedAt
    }
}

public protocol CronExecuting: Sendable {
    func execute(_ script: CronScript, trigger: CronRunTrigger, home: String) async -> CronRun
}

public protocol CronNotifying: Sendable {
    func notify(title: String, body: String) async
}

public struct SystemCronNotifier: CronNotifying {
    public init() {}

    public func notify(title: String, body: String) async {
        SystemNotification.post(title: title, body: body)
    }
}

public enum CronRunNotification {
    public static func content(for run: CronRun) -> (title: String, body: String) {
        let name = run.scriptName.isEmpty ? run.scriptID : run.scriptName
        switch run.status {
        case .success:
            return (title: "\(name) succeeded", body: "Exit 0 · \(durationText(run))")
        case .failed:
            let reason: String
            if let signal = run.signal {
                reason = "Signal \(signal)"
            } else if let code = run.exitCode {
                reason = "Exit \(code)"
            } else {
                reason = "Failed"
            }
            return (title: "\(name) failed", body: "\(reason) · \(durationText(run))")
        case .spawnError:
            let detail = run.spawnError ?? "could not start the shell"
            return (title: "\(name) failed", body: "Could not start · \(detail)")
        }
    }

    private static func durationText(_ run: CronRun) -> String {
        if run.duration >= 1 {
            return String(format: "%.1fs", run.duration)
        }
        return "\(max(0, Int(run.duration * 1000)))ms"
    }
}
