import Contacts
import Foundation
import PaletteCore

public enum ContactAccess: Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

public struct ContactRecord: Equatable, Sendable {
    public var id: String
    public var name: String
    public var organization: String
    public var emails: [String]
    public var phones: [String]

    public init(id: String, name: String, organization: String = "", emails: [String] = [], phones: [String] = []) {
        self.id = id
        self.name = name
        self.organization = organization
        self.emails = emails
        self.phones = phones
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let org = organization.trimmingCharacters(in: .whitespacesAndNewlines)
        return org.isEmpty ? "Unnamed contact" : org
    }
}

public protocol ContactSource: Sendable {
    func access() async -> ContactAccess
    func requestAccess() async -> ContactAccess
    func fetchContacts(limit: Int) async throws -> [ContactRecord]
}

/// The real Contacts framework source. Authorization is only requested when
/// the provider is first searched.
public final class SystemContactSource: ContactSource, @unchecked Sendable {
    public init() {}

    public func access() async -> ContactAccess {
        Self.map(CNContactStore.authorizationStatus(for: .contacts))
    }

    public func requestAccess() async -> ContactAccess {
        let store = CNContactStore()
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            store.requestAccess(for: .contacts) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
        return await access()
    }

    public func fetchContacts(limit: Int) async throws -> [ContactRecord] {
        let cap = max(1, limit)
        return try await Task.detached(priority: .userInitiated) {
            let store = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactIdentifierKey as CNKeyDescriptor,
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactEmailAddressesKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            request.sortOrder = .userDefault
            var records: [ContactRecord] = []
            try store.enumerateContacts(with: request) { contact, stop in
                let formatted = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                records.append(ContactRecord(
                    id: contact.identifier,
                    name: formatted,
                    organization: contact.organizationName,
                    emails: contact.emailAddresses.map { $0.value as String },
                    phones: contact.phoneNumbers.map { $0.value.stringValue }
                ))
                if records.count >= cap { stop.pointee = true }
            }
            return records
        }.value
    }

    private static func map(_ status: CNAuthorizationStatus) -> ContactAccess {
        switch status {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .limited: return .authorized
        @unknown default: return .denied
        }
    }
}

/// Contacts search: email, copy email, phone numbers. Read-only.
public final class ContactsProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "contact",
        name: "Contacts",
        trigger: "contact",
        isGlobal: false,
        priority: 54,
        icon: "symbol:person.crop.circle",
        keywords: ["contacts", "address book", "email", "phone"],
        extraTriggers: ["contacts"]
    )

    private static let fetchLimit = 500

    private let source: any ContactSource

    public init(source: any ContactSource = SystemContactSource()) {
        self.source = source
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var access = await source.access()
        if access == .notDetermined {
            access = await source.requestAccess()
        }
        guard access == .authorized else {
            return [Self.permissionRow(access)]
        }
        let contacts: [ContactRecord]
        do {
            contacts = try await source.fetchContacts(limit: Self.fetchLimit)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return [Self.message(
                id: "contact-error",
                title: "Could not read contacts",
                subtitle: DictionaryProvider.truncate(error.localizedDescription, to: 140),
                icon: "exclamationmark.triangle"
            )]
        }
        let limit = max(1, min(request.limit, 100))
        let items = Self.items(from: contacts, query: query, limit: limit)
        if items.isEmpty {
            if contacts.isEmpty {
                return [Self.message(id: "contact-empty", title: "No contacts", subtitle: "Add contacts in the Contacts app", icon: "person.crop.circle")]
            }
            return [Self.message(
                id: "contact-none",
                title: "No contacts match “\(DictionaryProvider.truncate(DictionaryProvider.singleLine(query), to: 48))”",
                subtitle: "Search by name, email or phone number",
                icon: "person.crop.circle.badge.questionmark"
            )]
        }
        return items
    }

    // MARK: - Pure row building

    public static func items(from contacts: [ContactRecord], query: String, limit: Int = 100) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var scored: [(index: Int, contact: ContactRecord, score: Double)] = []
        for (index, contact) in contacts.enumerated() {
            if trimmed.isEmpty {
                scored.append((index, contact, 0))
                continue
            }
            guard let score = matchScore(contact: contact, query: trimmed) else { continue }
            scored.append((index, contact, score))
        }
        if !trimmed.isEmpty {
            scored.sort { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
                let order = lhs.contact.displayName.localizedCaseInsensitiveCompare(rhs.contact.displayName)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.index < rhs.index
            }
        }
        return scored.prefix(max(1, limit)).map { item(for: $0.contact) }
    }

    static func matchScore(contact: ContactRecord, query: String) -> Double? {
        let haystack = [
            contact.name,
            contact.organization,
            contact.emails.joined(separator: " "),
            contact.phones.joined(separator: " "),
        ].joined(separator: " ")
        var score = Ranking.score(query: query, candidate: haystack)
        let lowered = query.lowercased()
        if contact.emails.contains(where: { $0.lowercased().hasPrefix(lowered) }) {
            score = max(score ?? 0, 950)
        }
        let digits = query.filter(\.isNumber)
        if digits.count >= 3 {
            let phoneDigits = contact.phones.map { $0.filter(\.isNumber) }
            if phoneDigits.contains(where: { $0.contains(digits) }) {
                score = max(score ?? 0, 900)
            }
        }
        return score
    }

    static func item(for contact: ContactRecord) -> PaletteItem {
        let name = contact.displayName
        let emails = contact.emails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let phones = contact.phones.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let organization = contact.organization.trimmingCharacters(in: .whitespacesAndNewlines)
        var subtitleParts: [String] = []
        if organization.lowercased() != name.lowercased(), !organization.isEmpty { subtitleParts.append(organization) }
        if let first = emails.first { subtitleParts.append(first) }
        if let first = phones.first { subtitleParts.append(first) }
        if subtitleParts.isEmpty { subtitleParts.append("Contact") }

        var actions: [PaletteAction] = []
        if let email = emails.first {
            actions.append(PaletteAction(id: "email", title: "Email \(email)", kind: .openURL, value: .text("mailto:\(email)")))
        }
        if let phone = phones.first {
            actions.append(PaletteAction(id: "copy-phone", title: "Copy Phone", kind: .copyText, value: .text(phone)))
        }
        if let email = emails.first {
            actions.append(PaletteAction(id: "copy-email", title: "Copy Email", kind: .copyText, value: .text(email)))
        }
        actions.append(PaletteAction(id: "copy-name", title: "Copy Name", kind: .copyText, value: .text(name)))

        var previewLines = ["Name: \(name)"]
        if !organization.isEmpty { previewLines.append("Organization: \(organization)") }
        for email in emails { previewLines.append("Email: \(email)") }
        for phone in phones { previewLines.append("Phone: \(phone)") }

        return PaletteItem(
            id: "contact:\(contact.id)",
            title: name,
            subtitle: subtitleParts.joined(separator: " · "),
            icon: .symbol("person.crop.circle"),
            group: "Contacts",
            score: 1_000,
            actions: actions,
            preview: .text(previewLines.joined(separator: "\n")),
            providerID: "contact",
            providerName: "Contacts"
        )
    }

    private static func permissionRow(_ access: ContactAccess) -> PaletteItem {
        let restricted = access == .restricted
        let title = restricted ? "Contacts access restricted" : "Contacts access required"
        let detail = restricted
            ? "Contacts are restricted on this Mac by policy or Screen Time."
            : "Allow Palette in System Settings → Privacy & Security → Contacts, then try again."
        return PaletteItem(
            id: "contact-permission",
            title: title,
            subtitle: detail,
            icon: .symbol("person.crop.circle.badge.exclamationmark"),
            score: 10_000,
            actions: [],
            trouble: ItemTrouble(title: title, detail: detail),
            providerID: "contact",
            providerName: "Contacts"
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
            providerID: "contact",
            providerName: "Contacts"
        )
    }
}
