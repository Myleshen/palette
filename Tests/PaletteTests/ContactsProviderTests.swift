import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

private actor FakeContactSource: ContactSource {
    var status: ContactAccess
    var grantOnRequest: Bool
    var records: [ContactRecord]
    var fetchError: Error?
    private var accessCalls = 0
    private var requestCalls = 0
    private var fetchCalls = 0
    private var lastLimit = 0

    init(status: ContactAccess, grantOnRequest: Bool = true, records: [ContactRecord] = [], fetchError: Error? = nil) {
        self.status = status
        self.grantOnRequest = grantOnRequest
        self.records = records
        self.fetchError = fetchError
    }

    func access() async -> ContactAccess {
        accessCalls += 1
        return status
    }

    func requestAccess() async -> ContactAccess {
        requestCalls += 1
        if status == .notDetermined {
            status = grantOnRequest ? .authorized : .denied
        }
        return status
    }

    func fetchContacts(limit: Int) async throws -> [ContactRecord] {
        fetchCalls += 1
        lastLimit = limit
        if let fetchError { throw fetchError }
        return Array(records.prefix(limit))
    }

    func counts() -> (access: Int, request: Int, fetch: Int, limit: Int) {
        (accessCalls, requestCalls, fetchCalls, lastLimit)
    }
}

final class ContactsProviderTests: XCTestCase {
    private let alice = ContactRecord(
        id: "c1",
        name: "Alice Smith",
        organization: "Acme",
        emails: ["alice@example.com", "a.smith@work.example"],
        phones: ["+1 (555) 123-4567"]
    )
    private let bob = ContactRecord(
        id: "c2",
        name: "",
        organization: "Bob's Diner",
        emails: [],
        phones: ["555-9876"]
    )

    func testRowShowsEmailCallCopyActionsAndDetails() {
        let items = ContactsProvider.items(from: [alice, bob], query: "alice")
        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertEqual(item.id, "contact:c1")
        XCTAssertEqual(item.title, "Alice Smith")
        XCTAssertEqual(item.subtitle, "Acme · alice@example.com · +1 (555) 123-4567")
        XCTAssertEqual(item.actions.map(\.id), ["email", "copy-phone", "copy-email", "copy-name"])
        XCTAssertEqual(item.actions[0].kind, .openURL)
        XCTAssertEqual(item.actions[0].value.text, "mailto:alice@example.com")
        XCTAssertEqual(item.actions[1].value.text, "+1 (555) 123-4567")
        XCTAssertEqual(item.actions[2].value.text, "alice@example.com")
        guard case .text(let preview)? = item.preview else { return XCTFail("expected text preview") }
        XCTAssertTrue(preview.contains("Email: a.smith@work.example"))
        XCTAssertTrue(preview.contains("Phone: +1 (555) 123-4567"))
    }

    func testOrganizationIsUsedWhenNameIsMissing() {
        let items = ContactsProvider.items(from: [bob], query: "")
        let item = items[0]
        XCTAssertEqual(item.title, "Bob's Diner")
        XCTAssertEqual(item.subtitle, "555-9876")
        XCTAssertEqual(item.actions.map(\.id), ["copy-phone", "copy-name"])
        XCTAssertEqual(item.actions.first?.kind, .copyText)
    }

    func testSearchMatchesNameEmailOrganizationAndPhoneDigits() {
        XCTAssertEqual(ContactsProvider.items(from: [alice, bob], query: "").map(\.id), ["contact:c1", "contact:c2"])
        XCTAssertEqual(ContactsProvider.items(from: [alice, bob], query: "work.example").map(\.id), ["contact:c1"])
        XCTAssertEqual(ContactsProvider.items(from: [alice, bob], query: "diner").map(\.id), ["contact:c2"])
        XCTAssertEqual(ContactsProvider.items(from: [alice, bob], query: "5551234").map(\.id), ["contact:c1"])
        XCTAssertEqual(ContactsProvider.items(from: [alice, bob], query: "5559876").map(\.id), ["contact:c2"])
        XCTAssertTrue(ContactsProvider.items(from: [alice, bob], query: "zzzz").isEmpty)
    }

    func testLimitIsApplied() {
        let items = ContactsProvider.items(from: [alice, bob], query: "", limit: 1)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.id, "contact:c1")
    }

    func testDeniedAccessShowsVisiblePermissionRow() async throws {
        let source = FakeContactSource(status: .denied, records: [alice])
        let provider = ContactsProvider(source: source)
        let items = try await provider.search(SearchRequest(text: "alice", isBound: true))
        let row = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(row.id, "contact-permission")
        XCTAssertTrue(row.title.contains("Contacts access"))
        XCTAssertTrue(row.subtitle?.contains("System Settings") == true)
        XCTAssertEqual(row.trouble?.title, row.title)
        let counts = await source.counts()
        XCTAssertEqual(counts.request, 0, "a decided permission is not requested again")
        XCTAssertEqual(counts.fetch, 0)
    }

    func testNotDeterminedRequestsAccessOnceThenFetches() async throws {
        let source = FakeContactSource(status: .notDetermined, grantOnRequest: true, records: [alice])
        let provider = ContactsProvider(source: source)
        let items = try await provider.search(SearchRequest(text: "alice", isBound: true))
        XCTAssertEqual(items.map(\.id), ["contact:c1"])
        var counts = await source.counts()
        XCTAssertEqual(counts.request, 1)
        XCTAssertEqual(counts.fetch, 1)

        _ = try await provider.search(SearchRequest(text: "alice", isBound: true))
        counts = await source.counts()
        XCTAssertEqual(counts.request, 1, "authorized searches do not ask again")
        XCTAssertEqual(counts.fetch, 2)
    }

    func testDeniedAfterRequestShowsPermissionRow() async throws {
        let source = FakeContactSource(status: .notDetermined, grantOnRequest: false, records: [alice])
        let provider = ContactsProvider(source: source)
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.first?.id, "contact-permission")
        let counts = await source.counts()
        XCTAssertEqual(counts.request, 1)
        XCTAssertEqual(counts.fetch, 0)
    }

    func testRestrictedAccessIsExplained() async throws {
        let source = FakeContactSource(status: .restricted)
        let provider = ContactsProvider(source: source)
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertTrue(items.first?.title.contains("restricted") == true)
        XCTAssertTrue(items.first?.subtitle?.contains("restricted") == true)
    }

    func testEmptyAndNoMatchRowsAndFetchErrors() async throws {
        let empty = ContactsProvider(source: FakeContactSource(status: .authorized, records: []))
        let emptyItems = try await empty.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(emptyItems.first?.id, "contact-empty")

        let none = ContactsProvider(source: FakeContactSource(status: .authorized, records: [alice]))
        let noneItems = try await none.search(SearchRequest(text: "zzzz", isBound: true))
        XCTAssertEqual(noneItems.first?.id, "contact-none")
        XCTAssertTrue(noneItems.first?.title.contains("zzzz") == true)

        let failing = ContactsProvider(source: FakeContactSource(status: .authorized, fetchError: ProviderError.failed("database locked")))
        let errorItems = try await failing.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(errorItems.first?.id, "contact-error")
        XCTAssertTrue(errorItems.first?.subtitle?.contains("database locked") == true)
    }
}
