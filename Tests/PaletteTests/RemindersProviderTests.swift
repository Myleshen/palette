import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

private actor FakeReminderSource: ReminderSource {
    var status: EventKitAccess
    var grantOnRequest: Bool
    var records: [ReminderRecord]
    var fetchError: Error?
    private var requestCalls = 0
    private var fetchCalls = 0
    private var lastLimit = 0

    init(status: EventKitAccess, grantOnRequest: Bool = true, records: [ReminderRecord] = [], fetchError: Error? = nil) {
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

    func incompleteReminders(limit: Int) async throws -> [ReminderRecord] {
        fetchCalls += 1
        lastLimit = limit
        if let fetchError { throw fetchError }
        return Array(records.prefix(limit))
    }

    func counts() -> (request: Int, fetch: Int, limit: Int) {
        (requestCalls, fetchCalls, lastLimit)
    }
}

final class RemindersProviderTests: XCTestCase {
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

    private func reminder(
        id: String = "r1",
        title: String = "Pay rent",
        due: String? = "2026-12-23T17:00:00Z",
        calendar: String = "Home",
        notes: String = ""
    ) -> ReminderRecord {
        ReminderRecord(id: id, title: title, dueDate: due.map(utilityDate), calendar: calendar, notes: notes)
    }

    func testDueLabelsForNoDateTodayOverdueTomorrowAndLater() {
        func label(_ iso: String?) -> String {
            ReminderFormatting.dueLabel(iso.map(utilityDate), now: now, calendar: utc, locale: posix)
        }
        XCTAssertEqual(label(nil), "No due date")
        XCTAssertEqual(flat(label("2026-12-23T17:00:00Z")), "Today 5:00 PM")
        XCTAssertEqual(flat(label("2026-12-23T09:00:00Z")), "Overdue · 9:00 AM")
        XCTAssertEqual(flat(label("2026-12-24T08:30:00Z")), "Tomorrow 8:30 AM")
        XCTAssertEqual(flat(label("2026-12-28T10:00:00Z")), "Mon, Dec 28 10:00 AM")
    }

    func testRowShowsDueDateBadgeAndActions() {
        let overdue = RemindersProvider.item(
            for: reminder(due: "2026-12-23T09:00:00Z", notes: "Before the 1st"),
            now: now,
            calendar: utc,
            locale: posix
        )
        XCTAssertEqual(overdue.id, "rem:r1")
        XCTAssertEqual(overdue.title, "Pay rent")
        XCTAssertEqual(overdue.subtitle.map(flat), "Overdue · 9:00 AM · Home")
        XCTAssertEqual(overdue.badge, "OVERDUE")
        XCTAssertEqual(overdue.actions.map(\.id), ["copy-details", "copy-title", "open-reminders"])
        XCTAssertEqual(overdue.actions[0].kind, .copyText)
        XCTAssertEqual(overdue.actions[0].value.text.map(flat), "Pay rent\nOverdue · 9:00 AM · Home\nBefore the 1st")

        let today = RemindersProvider.item(for: reminder(due: "2026-12-23T17:00:00Z"), now: now, calendar: utc, locale: posix)
        XCTAssertEqual(today.badge, "TODAY")

        let later = RemindersProvider.item(for: reminder(due: "2026-12-28T10:00:00Z"), now: now, calendar: utc, locale: posix)
        XCTAssertNil(later.badge)

        let undated = RemindersProvider.item(for: reminder(title: "Someday", due: nil), now: now, calendar: utc, locale: posix)
        XCTAssertEqual(undated.subtitle, "No due date · Home")
        XCTAssertNil(undated.badge)
    }

    func testItemsSortByDueDateWithUndatedLastAndFilterByQuery() {
        let records = [
            reminder(id: "none", title: "Someday", due: nil, calendar: "Ideas"),
            reminder(id: "later", title: "Book flights", due: "2026-12-28T10:00:00Z", calendar: "Travel"),
            reminder(id: "soon", title: "Pay rent", due: "2026-12-23T17:00:00Z", calendar: "Home"),
            reminder(id: "b", title: "Send invoice", due: "2026-12-23T17:00:00Z", calendar: "Work", notes: "attach timesheet"),
        ]
        XCTAssertEqual(
            RemindersProvider.items(from: records, query: "", now: now, calendar: utc, locale: posix).map(\.id),
            ["rem:soon", "rem:b", "rem:later", "rem:none"]
        )
        XCTAssertEqual(RemindersProvider.items(from: records, query: "invoice", now: now, calendar: utc, locale: posix).map(\.id), ["rem:b"])
        XCTAssertEqual(RemindersProvider.items(from: records, query: "travel", now: now, calendar: utc, locale: posix).map(\.id), ["rem:later"])
        XCTAssertEqual(RemindersProvider.items(from: records, query: "timesheet", now: now, calendar: utc, locale: posix).map(\.id), ["rem:b"])
        XCTAssertTrue(RemindersProvider.items(from: records, query: "zzzz", now: now, calendar: utc, locale: posix).isEmpty)
    }

    func testSearchRequestsAccessWhenNeededAndListsIncompleteReminders() async throws {
        let source = FakeReminderSource(status: .notDetermined, records: [reminder()])
        let provider = RemindersProvider(source: source, bridge: UtilityBridge(), now: { self.now })
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.map(\.id), ["rem:r1"])
        let counts = await source.counts()
        XCTAssertEqual(counts.request, 1)
        XCTAssertEqual(counts.fetch, 1)
        XCTAssertEqual(counts.limit, 500)
    }

    func testDeniedEmptyNoMatchAndErrorsAreVisible() async throws {
        let denied = RemindersProvider(source: FakeReminderSource(status: .denied), bridge: UtilityBridge(), now: { self.now })
        let deniedRowValue = try await denied.search(SearchRequest(text: "", isBound: true)).first
        let deniedRow = try XCTUnwrap(deniedRowValue)
        XCTAssertEqual(deniedRow.id, "rem-permission")
        XCTAssertTrue(deniedRow.title.contains("Reminders access"))
        XCTAssertTrue(deniedRow.subtitle?.contains("System Settings") == true)
        XCTAssertEqual(deniedRow.trouble?.title, deniedRow.title)

        let refused = RemindersProvider(source: FakeReminderSource(status: .notDetermined, grantOnRequest: false), bridge: UtilityBridge(), now: { self.now })
        let refusedItems = try await refused.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(refusedItems.first?.id, "rem-permission")

        let empty = RemindersProvider(source: FakeReminderSource(status: .authorized, records: []), bridge: UtilityBridge(), now: { self.now })
        let emptyItems = try await empty.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(emptyItems.first?.id, "rem-empty")

        let noMatch = RemindersProvider(source: FakeReminderSource(status: .authorized, records: [reminder()]), bridge: UtilityBridge(), now: { self.now })
        let noMatchRowValue = try await noMatch.search(SearchRequest(text: "zzzz", isBound: true)).first
        let noMatchRow = try XCTUnwrap(noMatchRowValue)
        XCTAssertEqual(noMatchRow.id, "rem-none")
        XCTAssertTrue(noMatchRow.title.contains("zzzz"))

        let failing = RemindersProvider(
            source: FakeReminderSource(status: .authorized, fetchError: ProviderError.failed("reminders unavailable")),
            bridge: UtilityBridge(),
            now: { self.now }
        )
        let errorRowValue = try await failing.search(SearchRequest(text: "", isBound: true)).first
        let errorRow = try XCTUnwrap(errorRowValue)
        XCTAssertEqual(errorRow.id, "rem-error")
        XCTAssertTrue(errorRow.subtitle?.contains("reminders unavailable") == true)
    }

    func testOpenRemindersRunsOpenAndReportsOutcome() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge()
        let provider = RemindersProvider(
            source: FakeReminderSource(status: .authorized, records: [reminder()]),
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) },
            now: { self.now }
        )
        let item = PaletteItem(id: "rem:r1", title: "Pay rent", providerID: "rem")
        let action = PaletteAction(id: "open-reminders", title: "Open Reminders", kind: .custom, value: .text("r1"))
        try await provider.activate(item, action: action)
        var calls = await recorder.recorded()
        XCTAssertEqual(calls.last, ["/usr/bin/open", "-a", "Reminders"])
        var messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Opened Reminders"])

        await recorder.setHandler { _ in utilityResult(1, stderr: "Unable to find application\n") }
        try await provider.activate(item, action: action)
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Could not open Reminders: Unable to find application")

        // Copy actions are host-handled and never run the open command.
        calls = await recorder.recorded()
        let before = calls.count
        try await provider.activate(item, action: PaletteAction(id: "copy-title", title: "Copy Title", kind: .copyText, value: .text("Pay rent")))
        calls = await recorder.recorded()
        XCTAssertEqual(calls.count, before)
    }
}
