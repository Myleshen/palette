import EventKit
import Foundation
import PaletteCore

public struct ReminderRecord: Equatable, Sendable {
    public var id: String
    public var title: String
    public var dueDate: Date?
    public var calendar: String
    public var notes: String
    public var priority: Int

    public init(id: String, title: String, dueDate: Date? = nil, calendar: String = "", notes: String = "", priority: Int = 0) {
        self.id = id
        self.title = title
        self.dueDate = dueDate
        self.calendar = calendar
        self.notes = notes
        self.priority = priority
    }
}

public protocol ReminderSource: Sendable {
    func access() async -> EventKitAccess
    func requestAccess() async -> EventKitAccess
    func incompleteReminders(limit: Int) async throws -> [ReminderRecord]
}

/// EventKit read-only reminders source. No access is requested until `/rem`
/// is used.
public final class SystemReminderSource: ReminderSource, @unchecked Sendable {
    public init() {}

    public func access() async -> EventKitAccess {
        Self.map(EKEventStore.authorizationStatus(for: .reminder))
    }

    public func requestAccess() async -> EventKitAccess {
        let store = EKEventStore()
        _ = try? await store.requestFullAccessToReminders()
        return await access()
    }

    public func incompleteReminders(limit: Int) async throws -> [ReminderRecord] {
        let store = EKEventStore()
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let cap = max(1, limit)
        return await withCheckedContinuation { (continuation: CheckedContinuation<[ReminderRecord], Never>) in
            store.fetchReminders(matching: predicate) { reminders in
                let records = (reminders ?? []).prefix(cap).map { reminder in
                    ReminderRecord(
                        id: reminder.calendarItemIdentifier,
                        title: reminder.title ?? "",
                        dueDate: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                        calendar: reminder.calendar?.title ?? "",
                        notes: reminder.notes ?? "",
                        priority: reminder.priority
                    )
                }
                continuation.resume(returning: Array(records))
            }
        }
    }

    static func map(_ status: EKAuthorizationStatus) -> EventKitAccess {
        switch status {
        case .fullAccess: return .authorized
        case .writeOnly: return .denied
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }
}

public enum ReminderFormatting {
    public static func dueLabel(_ due: Date?, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let due else { return "No due date" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let clock = formatter.string(from: due)
        if calendar.isDate(due, inSameDayAs: now) {
            return due < now ? "Overdue · \(clock)" : "Today \(clock)"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(due, inSameDayAs: tomorrow) {
            return "Tomorrow \(clock)"
        }
        let day = CalendarFormatting.dayLabel(due, now: now, calendar: calendar, locale: locale)
        return "\(day) \(clock)"
    }

    public static func details(for reminder: ReminderRecord, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var lines = [reminder.title.isEmpty ? "(No title)" : reminder.title]
        let due = dueLabel(reminder.dueDate, now: now, calendar: calendar, locale: locale)
        lines.append([due, reminder.calendar].filter { !$0.isEmpty }.joined(separator: " · "))
        if !reminder.notes.isEmpty { lines.append(reminder.notes) }
        return lines.joined(separator: "\n")
    }
}

/// Incomplete reminders, soonest due first, read-only.
public final class RemindersProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "rem",
        name: "Reminders",
        trigger: "rem",
        isGlobal: false,
        priority: 53,
        icon: "symbol:checklist",
        keywords: ["reminders", "todos", "tasks", "checklist"],
        extraTriggers: ["reminders"]
    )

    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    private let source: any ReminderSource
    private let run: CommandRunner
    private let bridge: HostBridge
    private let now: @Sendable () -> Date

    public init(
        source: any ReminderSource = SystemReminderSource(),
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.source = source
        self.run = run
        self.bridge = bridge
        self.now = now
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let current = now()
        var access = await source.access()
        if access == .notDetermined {
            access = await source.requestAccess()
        }
        guard access == .authorized else {
            return [Self.permissionRow(access)]
        }
        let reminders: [ReminderRecord]
        do {
            reminders = try await source.incompleteReminders(limit: 500)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return [Self.message(
                id: "rem-error",
                title: "Could not read reminders",
                subtitle: DictionaryProvider.truncate(error.localizedDescription, to: 140),
                icon: "exclamationmark.triangle"
            )]
        }
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, min(request.limit, 100))
        let items = Self.items(from: reminders, query: query, now: current, limit: limit)
        if items.isEmpty {
            if reminders.isEmpty {
                return [Self.message(id: "rem-empty", title: "No incomplete reminders", subtitle: "Everything is done", icon: "checklist")]
            }
            return [Self.message(
                id: "rem-none",
                title: "No reminders match “\(DictionaryProvider.truncate(DictionaryProvider.singleLine(query), to: 48))”",
                subtitle: "Search reminder titles, lists and notes",
                icon: "checklist"
            )]
        }
        return items
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard action.id == "open-reminders" else { return }
        do {
            let result = try await run(["/usr/bin/open", "-a", "Reminders"], nil, 8)
            if result.status == 0 {
                await bridge.notify("Opened Reminders")
            } else {
                await bridge.notify("Could not open Reminders: \(SystemProvider.describe(result))")
            }
        } catch {
            await bridge.notify("Could not open Reminders: \(error.localizedDescription)")
        }
    }

    // MARK: - Pure row building

    public static func items(
        from reminders: [ReminderRecord],
        query: String,
        now: Date,
        limit: Int = 100,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var scored: [(reminder: ReminderRecord, score: Double)] = []
        for reminder in reminders {
            if trimmed.isEmpty {
                scored.append((reminder, 0))
                continue
            }
            let haystack = "\(reminder.title) \(reminder.calendar) \(reminder.notes)"
            guard let score = Ranking.score(query: trimmed, candidate: haystack) else { continue }
            scored.append((reminder, score))
        }
        func dueOrder(_ lhs: Date?, _ rhs: Date?) -> Bool {
            switch (lhs, rhs) {
            case let (left?, right?): return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return false
            }
        }
        if trimmed.isEmpty {
            scored.sort { lhs, rhs in
                if lhs.reminder.dueDate != rhs.reminder.dueDate { return dueOrder(lhs.reminder.dueDate, rhs.reminder.dueDate) }
                return lhs.reminder.title.localizedCaseInsensitiveCompare(rhs.reminder.title) == .orderedAscending
            }
        } else {
            scored.sort { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
                if lhs.reminder.dueDate != rhs.reminder.dueDate { return dueOrder(lhs.reminder.dueDate, rhs.reminder.dueDate) }
                return lhs.reminder.title.localizedCaseInsensitiveCompare(rhs.reminder.title) == .orderedAscending
            }
        }
        return scored.prefix(max(1, limit)).map {
            item(for: $0.reminder, now: now, calendar: calendar, locale: locale)
        }
    }

    static func item(for reminder: ReminderRecord, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> PaletteItem {
        let title = reminder.title.isEmpty ? "(No title)" : reminder.title
        let due = ReminderFormatting.dueLabel(reminder.dueDate, now: now, calendar: calendar, locale: locale)
        let subtitle = [due, reminder.calendar].filter { !$0.isEmpty }.joined(separator: " · ")
        let details = ReminderFormatting.details(for: reminder, now: now, calendar: calendar, locale: locale)
        var badge: String?
        if let date = reminder.dueDate, date < now {
            badge = "OVERDUE"
        } else if let date = reminder.dueDate, calendar.isDate(date, inSameDayAs: now) {
            badge = "TODAY"
        }
        return PaletteItem(
            id: "rem:\(reminder.id)",
            title: title,
            subtitle: subtitle,
            icon: .symbol("checklist"),
            badge: badge,
            group: "Reminders",
            score: 1_000,
            actions: [
                PaletteAction(id: "copy-details", title: "Copy Reminder Details", kind: .copyText, value: .text(details)),
                PaletteAction(id: "copy-title", title: "Copy Title", kind: .copyText, value: .text(title)),
                PaletteAction(id: "open-reminders", title: "Open Reminders", kind: .custom, value: .text(reminder.id)),
            ],
            preview: .text(details),
            providerID: "rem",
            providerName: "Reminders"
        )
    }

    private static func permissionRow(_ access: EventKitAccess) -> PaletteItem {
        let restricted = access == .restricted
        let title = "Reminders access \(restricted ? "restricted" : "required")"
        let detail = restricted
            ? "Reminders are restricted on this Mac by policy or Screen Time."
            : "Allow Palette in System Settings → Privacy & Security → Reminders, then try again."
        return PaletteItem(
            id: "rem-permission",
            title: title,
            subtitle: detail,
            icon: .symbol("checklist"),
            score: 10_000,
            actions: [],
            trouble: ItemTrouble(title: title, detail: detail),
            providerID: "rem",
            providerName: "Reminders"
        )
    }

    private static func message(id: String, title: String, subtitle: String, icon: String) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            score: 10_000,
            actions: [],
            providerID: "rem",
            providerName: "Reminders"
        )
    }
}
