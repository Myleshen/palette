import EventKit
import Foundation
import PaletteCore

public enum EventKitAccess: Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

public struct CalendarEventRecord: Equatable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var calendar: String
    public var location: String
    public var notes: String
    public var url: String?

    public init(
        id: String,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        calendar: String = "",
        location: String = "",
        notes: String = "",
        url: String? = nil
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendar = calendar
        self.location = location
        self.notes = notes
        self.url = url
    }
}

public protocol CalendarSource: Sendable {
    func access() async -> EventKitAccess
    func requestAccess() async -> EventKitAccess
    func events(from start: Date, to end: Date, limit: Int) async throws -> [CalendarEventRecord]
}

/// EventKit read-only source. No access is requested until `/cal` is used.
public final class SystemCalendarSource: CalendarSource, @unchecked Sendable {
    public init() {}

    public func access() async -> EventKitAccess {
        Self.map(EKEventStore.authorizationStatus(for: .event))
    }

    public func requestAccess() async -> EventKitAccess {
        let store = EKEventStore()
        _ = try? await store.requestFullAccessToEvents()
        return await access()
    }

    public func events(from start: Date, to end: Date, limit: Int) async throws -> [CalendarEventRecord] {
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .prefix(max(1, limit))
        return events.map { event in
            CalendarEventRecord(
                id: event.eventIdentifier ?? "\(event.calendarItemIdentifier)-\(event.startDate.timeIntervalSince1970)",
                title: event.title ?? "",
                start: event.startDate,
                end: event.endDate ?? event.startDate,
                isAllDay: event.isAllDay,
                calendar: event.calendar?.title ?? "",
                location: event.location ?? "",
                notes: event.notes ?? "",
                url: event.url?.absoluteString
            )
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

public enum CalendarFormatting {
    public static func dayLabel(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter.string(from: date)
    }

    public static func timeLabel(start: Date, end: Date, allDay: Bool, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let dayStart = dayLabel(start, now: now, calendar: calendar, locale: locale)
        if allDay {
            let inclusiveEnd = calendar.date(byAdding: .second, value: -1, to: end) ?? end
            if calendar.isDate(start, inSameDayAs: inclusiveEnd) { return "\(dayStart) · All day" }
            let dayEnd = dayLabel(end, now: now, calendar: calendar, locale: locale)
            return "\(dayStart) – \(dayEnd) · All day"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let startTime = formatter.string(from: start)
        let endTime = formatter.string(from: end)
        if calendar.isDate(start, inSameDayAs: end) {
            return "\(dayStart) \(startTime) – \(endTime)"
        }
        let dayEnd = dayLabel(end, now: now, calendar: calendar, locale: locale)
        return "\(dayStart) \(startTime) – \(dayEnd) \(endTime)"
    }

    public static func details(for event: CalendarEventRecord, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var lines = [event.title.isEmpty ? "(No title)" : event.title]
        let when = timeLabel(start: event.start, end: event.end, allDay: event.isAllDay, now: now, calendar: calendar, locale: locale)
        lines.append([when, event.calendar].filter { !$0.isEmpty }.joined(separator: " · "))
        if !event.location.isEmpty { lines.append("Location: \(event.location)") }
        if !event.notes.isEmpty { lines.append(event.notes) }
        if let url = event.url, !url.isEmpty { lines.append(url) }
        return lines.joined(separator: "\n")
    }
}

/// Upcoming calendar events for the next two weeks, read-only.
public final class CalendarProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "cal",
        name: "Calendar",
        trigger: "cal",
        isGlobal: false,
        priority: 53,
        icon: "symbol:calendar",
        keywords: ["calendar", "events", "agenda", "schedule", "meetings"],
        extraTriggers: ["calendar"]
    )

    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    private let source: any CalendarSource
    private let run: CommandRunner
    private let bridge: HostBridge
    private let now: @Sendable () -> Date
    private let windowDays: Int

    public init(
        source: any CalendarSource = SystemCalendarSource(),
        bridge: HostBridge,
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) },
        now: @escaping @Sendable () -> Date = { Date() },
        windowDays: Int = 14
    ) {
        self.source = source
        self.bridge = bridge
        self.run = run
        self.now = now
        self.windowDays = max(1, windowDays)
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let current = now()
        let end = current.addingTimeInterval(Double(windowDays) * 86_400)
        var access = await source.access()
        if access == .notDetermined {
            access = await source.requestAccess()
        }
        guard access == .authorized else {
            return [Self.permissionRow(access, kind: "Calendars")]
        }
        let events: [CalendarEventRecord]
        do {
            events = try await source.events(from: current, to: end, limit: 500)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return [Self.message(
                id: "cal-error",
                title: "Could not read the calendar",
                subtitle: DictionaryProvider.truncate(error.localizedDescription, to: 140),
                icon: "exclamationmark.triangle"
            )]
        }
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, min(request.limit, 100))
        let items = Self.items(from: events, query: query, now: current, limit: limit)
        if items.isEmpty {
            if events.isEmpty {
                return [Self.message(
                    id: "cal-empty",
                    title: "No upcoming events",
                    subtitle: "Nothing on the calendar in the next \(windowDays) days",
                    icon: "calendar"
                )]
            }
            return [Self.message(
                id: "cal-none",
                title: "No events match “\(DictionaryProvider.truncate(DictionaryProvider.singleLine(query), to: 48))”",
                subtitle: "Search event titles, calendars, locations and notes",
                icon: "calendar.badge.exclamationmark"
            )]
        }
        return items
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard action.id == "open-calendar" else { return }
        do {
            let result = try await run(["/usr/bin/open", "-a", "Calendar"], nil, 8)
            if result.status == 0 {
                await bridge.notify("Opened Calendar")
            } else {
                await bridge.notify("Could not open Calendar: \(SystemProvider.describe(result))")
            }
        } catch {
            await bridge.notify("Could not open Calendar: \(error.localizedDescription)")
        }
    }

    // MARK: - Pure row building

    public static func items(
        from events: [CalendarEventRecord],
        query: String,
        now: Date,
        limit: Int = 100,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var scored: [(event: CalendarEventRecord, score: Double)] = []
        for event in events {
            if trimmed.isEmpty {
                scored.append((event, 0))
                continue
            }
            let haystack = "\(event.title) \(event.calendar) \(event.location) \(event.notes)"
            guard let score = Ranking.score(query: trimmed, candidate: haystack) else { continue }
            scored.append((event, score))
        }
        if trimmed.isEmpty {
            scored.sort { $0.event.start < $1.event.start }
        } else {
            scored.sort { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
                return lhs.event.start < rhs.event.start
            }
        }
        return scored.prefix(max(1, limit)).map {
            item(for: $0.event, now: now, calendar: calendar, locale: locale)
        }
    }

    static func item(for event: CalendarEventRecord, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> PaletteItem {
        let title = event.title.isEmpty ? "(No title)" : event.title
        let when = CalendarFormatting.timeLabel(
            start: event.start,
            end: event.end,
            allDay: event.isAllDay,
            now: now,
            calendar: calendar,
            locale: locale
        )
        let subtitle = [when, event.calendar].filter { !$0.isEmpty }.joined(separator: " · ")
        let details = CalendarFormatting.details(for: event, now: now, calendar: calendar, locale: locale)
        var actions: [PaletteAction] = []
        if let url = event.url, !url.isEmpty {
            actions.append(PaletteAction(id: "open-url", title: "Open Link", kind: .openURL, value: .text(url)))
        }
        actions.append(PaletteAction(id: "copy-details", title: "Copy Event Details", kind: .copyText, value: .text(details)))
        actions.append(PaletteAction(id: "copy-title", title: "Copy Title", kind: .copyText, value: .text(title)))
        actions.append(PaletteAction(id: "open-calendar", title: "Open Calendar", kind: .custom, value: .text(event.id)))
        let badge: String? = event.isAllDay
            ? "ALL DAY"
            : (calendar.isDate(event.start, inSameDayAs: now) ? "TODAY" : nil)
        return PaletteItem(
            id: "cal:\(event.id)",
            title: title,
            subtitle: subtitle,
            icon: .symbol("calendar"),
            badge: badge,
            group: "Calendar",
            score: 1_000,
            actions: actions,
            preview: .text(details),
            providerID: "cal",
            providerName: "Calendar"
        )
    }

    private static func permissionRow(_ access: EventKitAccess, kind: String) -> PaletteItem {
        let restricted = access == .restricted
        let title = "\(kind) access \(restricted ? "restricted" : "required")"
        let detail = restricted
            ? "\(kind) are restricted on this Mac by policy or Screen Time."
            : "Allow Palette in System Settings → Privacy & Security → \(kind), then try again."
        return PaletteItem(
            id: "cal-permission",
            title: title,
            subtitle: detail,
            icon: .symbol("calendar.badge.exclamationmark"),
            score: 10_000,
            actions: [],
            trouble: ItemTrouble(title: title, detail: detail),
            providerID: "cal",
            providerName: "Calendar"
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
            providerID: "cal",
            providerName: "Calendar"
        )
    }
}
