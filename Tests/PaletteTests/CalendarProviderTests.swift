import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

private actor FakeCalendarSource: CalendarSource {
    var status: EventKitAccess
    var grantOnRequest: Bool
    var records: [CalendarEventRecord]
    var fetchError: Error?
    private var requestCalls = 0
    private var fetchCalls = 0
    private var lastStart: Date?
    private var lastEnd: Date?
    private var lastLimit = 0

    init(status: EventKitAccess, grantOnRequest: Bool = true, records: [CalendarEventRecord] = [], fetchError: Error? = nil) {
        self.status = status
        self.grantOnRequest = grantOnRequest
        self.records = records
        self.fetchError = fetchError
    }

    func access() async -> EventKitAccess { status }

    func requestAccess() async -> EventKitAccess {
        requestCalls += 1
        if status == .notDetermined {
            status = grantOnRequest ? .authorized : .denied
        }
        return status
    }

    func events(from start: Date, to end: Date, limit: Int) async throws -> [CalendarEventRecord] {
        fetchCalls += 1
        lastStart = start
        lastEnd = end
        lastLimit = limit
        if let fetchError { throw fetchError }
        return Array(records.prefix(limit))
    }

    func counts() -> (request: Int, fetch: Int, start: Date?, end: Date?, limit: Int) {
        (requestCalls, fetchCalls, lastStart, lastEnd, lastLimit)
    }
}

final class CalendarProviderTests: XCTestCase {
    private let now = utilityDate("2026-12-23T12:00:00Z")
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()
    private let posix = Locale(identifier: "en_US_POSIX")

    private func flat(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private func event(
        id: String = "e1",
        title: String = "Standup",
        start: String = "2026-12-23T14:00:00Z",
        end: String = "2026-12-23T14:15:00Z",
        allDay: Bool = false,
        calendar: String = "Work",
        location: String = "",
        notes: String = "",
        url: String? = nil
    ) -> CalendarEventRecord {
        CalendarEventRecord(
            id: id,
            title: title,
            start: utilityDate(start),
            end: utilityDate(end),
            isAllDay: allDay,
            calendar: calendar,
            location: location,
            notes: notes,
            url: url
        )
    }

    func testTimeLabelsForTodayTomorrowAllDayAndMultiDay() {
        let today = CalendarFormatting.timeLabel(
            start: utilityDate("2026-12-23T14:00:00Z"),
            end: utilityDate("2026-12-23T15:00:00Z"),
            allDay: false,
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(flat(today), "Today 2:00 PM – 3:00 PM")

        let tomorrow = CalendarFormatting.timeLabel(
            start: utilityDate("2026-12-24T09:00:00Z"),
            end: utilityDate("2026-12-24T09:30:00Z"),
            allDay: false,
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(flat(tomorrow), "Tomorrow 9:00 AM – 9:30 AM")

        let allDayToday = CalendarFormatting.timeLabel(
            start: utilityDate("2026-12-23T00:00:00Z"),
            end: utilityDate("2026-12-24T00:00:00Z"),
            allDay: true,
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(allDayToday, "Today · All day")

        let multiDay = CalendarFormatting.timeLabel(
            start: utilityDate("2026-12-24T00:00:00Z"),
            end: utilityDate("2026-12-26T00:00:00Z"),
            allDay: true,
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(multiDay, "Tomorrow – Sat, Dec 26 · All day")

        let overnight = CalendarFormatting.timeLabel(
            start: utilityDate("2026-12-23T23:00:00Z"),
            end: utilityDate("2026-12-24T01:00:00Z"),
            allDay: false,
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(flat(overnight), "Today 11:00 PM – Tomorrow 1:00 AM")
    }

    func testRowShowsWhenCalendarBadgeAndActions() {
        let meeting = event(location: "Room 1", notes: "Bring notes", url: "https://meet.example.com/abc")
        let item = CalendarProvider.item(for: meeting, now: now, calendar: utc, locale: posix)
        XCTAssertEqual(item.id, "cal:e1")
        XCTAssertEqual(item.title, "Standup")
        XCTAssertEqual(item.subtitle.map(flat), "Today 2:00 PM – 2:15 PM · Work")
        XCTAssertEqual(item.badge, "TODAY")
        XCTAssertEqual(item.actions.map(\.id), ["open-url", "copy-details", "copy-title", "open-calendar"])
        XCTAssertEqual(item.actions[0].kind, .openURL)
        XCTAssertEqual(item.actions[0].value.text, "https://meet.example.com/abc")
        guard case .text(let details)? = item.preview else { return XCTFail("expected text preview") }
        XCTAssertTrue(details.contains("Standup"))
        XCTAssertTrue(details.contains("Location: Room 1"))
        XCTAssertTrue(details.contains("Bring notes"))
        XCTAssertTrue(details.contains("https://meet.example.com/abc"))

        let plain = CalendarProvider.item(for: event(id: "e2", title: "Focus"), now: now, calendar: utc, locale: posix)
        XCTAssertEqual(plain.actions.map(\.id), ["copy-details", "copy-title", "open-calendar"])
        XCTAssertEqual(plain.actions[0].kind, .copyText)
        XCTAssertNil(plain.actions.first { $0.id == "open-url" })

        let allDay = CalendarProvider.item(
            for: event(id: "e3", title: "Holiday", start: "2026-12-23T00:00:00Z", end: "2026-12-24T00:00:00Z", allDay: true),
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(allDay.badge, "ALL DAY")
        XCTAssertEqual(allDay.subtitle, "Today · All day · Work")
    }

    func testItemsFilterByTitleCalendarLocationAndNotes() {
        let events = [
            event(id: "a", title: "Standup", start: "2026-12-23T14:00:00Z", end: "2026-12-23T14:15:00Z"),
            event(id: "b", title: "Dentist", start: "2026-12-24T09:00:00Z", end: "2026-12-24T10:00:00Z", calendar: "Personal", location: "Clinic"),
            event(id: "c", title: "Review", start: "2026-12-23T16:00:00Z", end: "2026-12-23T17:00:00Z", notes: "quarterly budget"),
        ]
        XCTAssertEqual(
            CalendarProvider.items(from: events, query: "", now: now, calendar: utc, locale: posix).map(\.id),
            ["cal:a", "cal:c", "cal:b"]
        )
        XCTAssertEqual(CalendarProvider.items(from: events, query: "standup", now: now, calendar: utc, locale: posix).map(\.id), ["cal:a"])
        XCTAssertEqual(CalendarProvider.items(from: events, query: "personal", now: now, calendar: utc, locale: posix).map(\.id), ["cal:b"])
        XCTAssertEqual(CalendarProvider.items(from: events, query: "clinic", now: now, calendar: utc, locale: posix).map(\.id), ["cal:b"])
        XCTAssertEqual(CalendarProvider.items(from: events, query: "budget", now: now, calendar: utc, locale: posix).map(\.id), ["cal:c"])
        XCTAssertTrue(CalendarProvider.items(from: events, query: "zzzz", now: now, calendar: utc, locale: posix).isEmpty)
        XCTAssertEqual(CalendarProvider.items(from: events, query: "", now: now, limit: 2, calendar: utc, locale: posix).count, 2)
    }

    func testSearchRequestsAccessOnlyWhenNeededAndFetchesTwoWeekWindow() async throws {
        let source = FakeCalendarSource(status: .notDetermined, records: [event()])
        let bridge = UtilityBridge()
        let provider = CalendarProvider(source: source, bridge: bridge, now: { self.now }, windowDays: 14)
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.map(\.id), ["cal:e1"])
        let counts = await source.counts()
        XCTAssertEqual(counts.request, 1)
        XCTAssertEqual(counts.fetch, 1)
        XCTAssertEqual(counts.start, now)
        XCTAssertEqual(counts.end, now.addingTimeInterval(14 * 86_400))

        _ = try await provider.search(SearchRequest(text: "standup", isBound: true))
        let second = await source.counts()
        XCTAssertEqual(second.request, 1)
        XCTAssertEqual(second.fetch, 2)
    }

    func testDeniedRestrictedEmptyNoMatchAndErrorsAreVisible() async throws {
        let denied = CalendarProvider(source: FakeCalendarSource(status: .denied), bridge: UtilityBridge(), now: { self.now })
        let deniedRowValue = try await denied.search(SearchRequest(text: "", isBound: true)).first
        let deniedRow = try XCTUnwrap(deniedRowValue)
        XCTAssertEqual(deniedRow.id, "cal-permission")
        XCTAssertTrue(deniedRow.title.contains("Calendars access"))
        XCTAssertTrue(deniedRow.subtitle?.contains("System Settings") == true)
        XCTAssertEqual(deniedRow.trouble?.title, deniedRow.title)

        let restricted = CalendarProvider(source: FakeCalendarSource(status: .restricted), bridge: UtilityBridge(), now: { self.now })
        let restrictedRowValue = try await restricted.search(SearchRequest(text: "", isBound: true)).first
        let restrictedRow = try XCTUnwrap(restrictedRowValue)
        XCTAssertTrue(restrictedRow.title.contains("restricted"))

        let empty = CalendarProvider(source: FakeCalendarSource(status: .authorized, records: []), bridge: UtilityBridge(), now: { self.now })
        let emptyItems = try await empty.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(emptyItems.first?.id, "cal-empty")

        let noMatch = CalendarProvider(source: FakeCalendarSource(status: .authorized, records: [event()]), bridge: UtilityBridge(), now: { self.now })
        let noMatchRowValue = try await noMatch.search(SearchRequest(text: "zzzz", isBound: true)).first
        let noMatchRow = try XCTUnwrap(noMatchRowValue)
        XCTAssertEqual(noMatchRow.id, "cal-none")
        XCTAssertTrue(noMatchRow.title.contains("zzzz"))

        let failing = CalendarProvider(
            source: FakeCalendarSource(status: .authorized, fetchError: ProviderError.failed("store unavailable")),
            bridge: UtilityBridge(),
            now: { self.now }
        )
        let errorRowValue = try await failing.search(SearchRequest(text: "", isBound: true)).first
        let errorRow = try XCTUnwrap(errorRowValue)
        XCTAssertEqual(errorRow.id, "cal-error")
        XCTAssertTrue(errorRow.subtitle?.contains("store unavailable") == true)
    }

    func testOpenCalendarRunsOpenAndReportsErrors() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge()
        let provider = CalendarProvider(
            source: FakeCalendarSource(status: .authorized, records: [event()]),
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) },
            now: { self.now }
        )
        let item = PaletteItem(id: "cal:e1", title: "Standup", providerID: "cal")
        let action = PaletteAction(id: "open-calendar", title: "Open Calendar", kind: .custom, value: .text("e1"))
        try await provider.activate(item, action: action)
        var calls = await recorder.recorded()
        XCTAssertEqual(calls.last, ["/usr/bin/open", "-a", "Calendar"])
        var messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Opened Calendar"])

        await recorder.setHandler { _ in utilityResult(1, stderr: "Unable to find application\n") }
        try await provider.activate(item, action: action)
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Could not open Calendar: Unable to find application")
    }
}
