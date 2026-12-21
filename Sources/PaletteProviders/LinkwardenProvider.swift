import Foundation
import PaletteCore

public enum LinkwardenKind: String, Sendable, CaseIterable {
    case links
    case collections
    case tags

    public var trigger: String {
        switch self {
        case .links: return "lw"
        case .collections: return "lwc"
        case .tags: return "lwt"
        }
    }

    public var id: String { trigger }

    public var name: String {
        switch self {
        case .links: return "Linkwarden"
        case .collections: return "Linkwarden Collections"
        case .tags: return "Linkwarden Tags"
        }
    }

    public var shortName: String {
        switch self {
        case .links: return "Bookmarks"
        case .collections: return "Collections"
        case .tags: return "Tags"
        }
    }

    public var icon: String {
        switch self {
        case .links: return "bookmark"
        case .collections: return "folder"
        case .tags: return "tag"
        }
    }

    var groupRank: Int {
        switch self {
        case .links: return 0
        case .collections: return 1
        case .tags: return 2
        }
    }

    var keywords: [String] {
        switch self {
        case .links:
            return ["linkwarden", "bookmarks", "bookmark", "links", "bookmark manager", trigger]
        case .collections:
            return ["linkwarden", "collections", "collection", "folders", trigger]
        case .tags:
            return ["linkwarden", "tags", "tag", "labels", trigger]
        }
    }
}

public enum LinkwardenURL {
    /// Only explicit http(s) URLs with a host are accepted; nothing is prefixed.
    public static func valid(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return false }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else { return false }
        return true
    }

    public static func looksLikeURL(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        return valid(value)
    }
}

public enum LinkwardenFilter {
    public static func matches(_ link: LinkwardenLink, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let fields = [link.name, link.url, link.description] + link.tags.map(\.name)
        return fields.contains { $0.range(of: needle, options: options) != nil }
    }

    /// Comma-separated tags, trimmed, empties dropped, case-insensitively deduped.
    public static func parseTags(_ raw: String) -> [String] {
        var seen = Set<String>()
        var tags: [String] = []
        for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
            tags.append(tag)
        }
        return tags
    }
}

/// Native Linkwarden family: `lw` bookmarks (`/lw`), collections (`/lwc`) and
/// tags (`/lwt`). All reads cache briefly in the shared client; every write
/// invalidates that cache and reports its outcome through the host bridge.
public final class LinkwardenProvider: PaletteProvider, @unchecked Sendable {
    private let kind: LinkwardenKind
    private let client: LinkwardenClient
    private let bridge: HostBridge
    public let descriptor: ProviderDescriptor

    /// Custom action ids `activate` routes.
    static let handledCustomActions: Set<String> = [
        "new-bookmark",
        "edit-title", "edit-url", "edit-description", "move-collection", "edit-tags",
        "toggle-pin", "archive", "delete-link",
        "new-collection", "rename-collection", "edit-collection-description", "delete-collection",
        "new-tag", "rename-tag", "delete-tag",
    ]
    static let hostHandledCustomActions: Set<String> = []

    public init(kind: LinkwardenKind, client: LinkwardenClient, bridge: HostBridge) {
        self.kind = kind
        self.client = client
        self.bridge = bridge
        self.descriptor = ProviderDescriptor(
            id: kind.trigger,
            name: kind.name,
            trigger: kind.trigger,
            isGlobal: false,
            priority: 42 - kind.groupRank,
            icon: "symbol:\(kind.icon)",
            keywords: kind.keywords,
            group: ProviderGroup(id: "linkwarden", name: "Linkwarden", order: 15),
            shortName: kind.shortName
        )
    }

    // MARK: - Search

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        do {
            switch kind {
            case .links:
                return try await searchBookmarks(request)
            case .collections:
                return try await searchCollections(request)
            case .tags:
                return try await searchTags(request)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            return failureItems(for: error)
        }
    }

    private func searchBookmarks(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            let links = try await client.allLinks()
            var items: [PaletteItem] = [newBookmarkRow(prefill: nil)]
            items.append(contentsOf: links.map { bookmarkItem($0, group: "Bookmarks") })
            return items
        }

        let page = try await client.searchLinks(text: query)
        let urlLike = LinkwardenURL.looksLikeURL(query)
        var items: [PaletteItem] = []
        if urlLike || page.links.isEmpty {
            items.append(newBookmarkRow(prefill: urlLike ? query : nil))
        }
        items.append(contentsOf: page.links.map { bookmarkItem($0, group: "Bookmarks") })
        if page.links.isEmpty {
            items.append(infoRow(
                id: "\(kind.trigger)-no-results",
                title: "No bookmarks match “\(query)”",
                subtitle: urlLike ? "Press Return on New Bookmark to save this URL" : "Try another word or create a new bookmark"
            ))
        }
        return items
    }

    private func searchCollections(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let collections = try await client.collections()
        if query.isEmpty {
            var items: [PaletteItem] = [newCollectionRow(prefill: nil)]
            items.append(contentsOf: collections.map { collectionItem($0) })
            return items
        }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let matched = collections.filter { $0.name.range(of: query, options: options) != nil }
        guard !matched.isEmpty else {
            return [
                infoRow(
                    id: "\(kind.trigger)-no-collections",
                    title: "No collections match “\(query)”",
                    subtitle: "Create a collection named “\(query)”"
                ),
                newCollectionRow(prefill: query),
            ]
        }

        var items: [PaletteItem] = []
        for collection in matched {
            let links = try await client.linksForCollection(collection.id)
            let filtered = links.filter { LinkwardenFilter.matches($0, query: query) }
            items.append(contentsOf: filtered.map { bookmarkItem($0, group: collection.name) })
        }
        if items.isEmpty {
            items.append(infoRow(
                id: "\(kind.trigger)-no-results",
                title: "No bookmarks match “\(query)”",
                subtitle: "Collections matched, but none of their bookmarks contain that text"
            ))
        }
        return items
    }

    private func searchTags(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = try await client.tags()
        if query.isEmpty {
            var items: [PaletteItem] = [newTagRow(prefill: nil)]
            items.append(contentsOf: tags.map { tagItem($0) })
            return items
        }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let matched = tags.filter { $0.name.range(of: query, options: options) != nil }
        guard !matched.isEmpty else {
            return [
                infoRow(
                    id: "\(kind.trigger)-no-tags",
                    title: "No tags match “\(query)”",
                    subtitle: "Create a tag named “\(query)”"
                ),
                newTagRow(prefill: query),
            ]
        }

        var seen = Set<Int>()
        var items: [PaletteItem] = []
        for tag in matched {
            let links = try await client.linksForTag(tag.id)
            for link in links where LinkwardenFilter.matches(link, query: query) {
                guard seen.insert(link.id).inserted else { continue }
                items.append(bookmarkItem(link, group: tag.name))
            }
        }
        if items.isEmpty {
            items.append(infoRow(
                id: "\(kind.trigger)-no-results",
                title: "No bookmarks match “\(query)”",
                subtitle: "Tags matched, but none of their bookmarks contain that text"
            ))
        }
        return items
    }

    // MARK: - Rows

    private func newBookmarkRow(prefill: String?) -> PaletteItem {
        let clean = prefill?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return PaletteItem(
            id: "new-bookmark",
            title: "New Bookmark…",
            subtitle: clean.isEmpty ? "Add a URL, title, collection, tags and description" : clean,
            icon: .symbol("plus.circle"),
            badge: "NEW",
            group: "Bookmarks",
            score: 10_000,
            actions: [PaletteAction(id: "new-bookmark", title: "New Bookmark", kind: .custom, value: .text(clean))],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func bookmarkItem(_ link: LinkwardenLink, group: String) -> PaletteItem {
        let value = ActionValue.text("\(link.id)")
        let title = link.name.isEmpty ? link.url : link.name
        var parts: [String] = []
        if !link.url.isEmpty { parts.append(link.url) }
        if let collectionName = link.collection?.name, !collectionName.isEmpty {
            parts.append(collectionName)
        }
        let tagNames = link.tags.map(\.name).filter { !$0.isEmpty }
        if !tagNames.isEmpty { parts.append(tagNames.joined(separator: ", ")) }
        let base = client.baseURL.absoluteString
        let actions: [PaletteAction] = [
            PaletteAction(id: "open", title: "Open", kind: .openURL, value: .text(link.url)),
            PaletteAction(id: "copy-url", title: "Copy URL", kind: .copyText, value: .text(link.url)),
            PaletteAction(id: "edit-title", title: "Edit Title…", kind: .custom, value: value),
            PaletteAction(id: "edit-url", title: "Edit URL…", kind: .custom, value: value),
            PaletteAction(id: "edit-description", title: "Edit Description…", kind: .custom, value: value),
            PaletteAction(id: "move-collection", title: "Move to Collection…", kind: .custom, value: value),
            PaletteAction(id: "edit-tags", title: "Edit Tags…", kind: .custom, value: value),
            PaletteAction(id: "toggle-pin", title: link.isPinned ? "Unpin" : "Pin", kind: .custom, value: value),
            PaletteAction(id: "archive", title: "Archive (Re-preserve)", kind: .custom, value: value),
            PaletteAction(id: "open-linkwarden", title: "Open in Linkwarden", kind: .openURL, value: .text(base + "/links/\(link.id)")),
            PaletteAction(id: "delete-link", title: "Delete Bookmark…", kind: .custom, value: value),
        ]
        return PaletteItem(
            id: "link:\(link.id)",
            title: title,
            subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
            icon: .symbol("bookmark"),
            badge: link.isPinned ? "pinned" : nil,
            group: group,
            score: 1_000,
            actions: actions,
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func newCollectionRow(prefill: String?) -> PaletteItem {
        let clean = prefill?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return PaletteItem(
            id: "new-collection",
            title: "New Collection…",
            subtitle: clean.isEmpty ? "Create a collection to organize bookmarks" : clean,
            icon: .symbol("plus.circle"),
            badge: "NEW",
            group: "Collections",
            score: 10_000,
            actions: [PaletteAction(id: "new-collection", title: "New Collection", kind: .custom, value: .text(clean))],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func collectionItem(_ collection: LinkwardenCollection) -> PaletteItem {
        let value = ActionValue.text("\(collection.id)")
        var parts = ["\(collection.linkCount) link(s)"]
        let description = collection.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty { parts.append(description) }
        let base = client.baseURL.absoluteString
        let actions: [PaletteAction] = [
            PaletteAction(id: "open-collection", title: "Open in Linkwarden", kind: .openURL, value: .text(base + "/collections/\(collection.id)")),
            PaletteAction(id: "rename-collection", title: "Rename…", kind: .custom, value: value),
            PaletteAction(id: "edit-collection-description", title: "Edit Description…", kind: .custom, value: value),
            PaletteAction(id: "delete-collection", title: "Delete Collection…", kind: .custom, value: value),
        ]
        return PaletteItem(
            id: "collection:\(collection.id)",
            title: collection.name,
            subtitle: parts.joined(separator: " · "),
            icon: .symbol("folder"),
            group: "Collections",
            score: 1_000,
            actions: actions,
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func newTagRow(prefill: String?) -> PaletteItem {
        let clean = prefill?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return PaletteItem(
            id: "new-tag",
            title: "New Tag…",
            subtitle: clean.isEmpty ? "Create a tag to label bookmarks" : clean,
            icon: .symbol("plus.circle"),
            badge: "NEW",
            group: "Tags",
            score: 10_000,
            actions: [PaletteAction(id: "new-tag", title: "New Tag", kind: .custom, value: .text(clean))],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func tagItem(_ tag: LinkwardenTag) -> PaletteItem {
        let value = ActionValue.text("\(tag.id)")
        return PaletteItem(
            id: "tag:\(tag.id)",
            title: tag.name,
            subtitle: "\(tag.linkCount) link(s)",
            icon: .symbol("tag"),
            group: "Tags",
            score: 1_000,
            actions: [
                PaletteAction(id: "rename-tag", title: "Rename…", kind: .custom, value: value),
                PaletteAction(id: "delete-tag", title: "Delete Tag…", kind: .custom, value: value),
            ],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func infoRow(id: String, title: String, subtitle: String?) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(kind.icon),
            group: kind.name,
            score: 1_000,
            actions: [],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func failureItems(for error: Error) -> [PaletteItem] {
        let badge: String
        let title: String
        if let linkwardenError = error as? LinkwardenError {
            switch linkwardenError {
            case .missingToken:
                badge = "SETUP"
                title = "Linkwarden token not found"
            case .unauthorized:
                badge = "AUTH"
                title = "Linkwarden token is invalid"
            case .server, .network, .invalidResponse:
                badge = "ERROR"
                title = "Linkwarden is unavailable"
            }
        } else {
            badge = "ERROR"
            title = "Linkwarden is unavailable"
        }
        return [PaletteItem(
            id: "\(kind.trigger)-error",
            title: title,
            subtitle: error.localizedDescription,
            icon: .symbol("exclamationmark.triangle"),
            badge: badge,
            group: kind.name,
            score: 10_000,
            actions: [],
            providerID: descriptor.id,
            providerName: descriptor.name
        )]
    }

    // MARK: - Activation

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard Self.handledCustomActions.contains(action.id) else { return }
        do {
            try await handle(item: item, action: action)
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            await bridge.notify(error.localizedDescription)
        }
    }

    private func handle(item: PaletteItem, action: PaletteAction) async throws {
        switch action.id {
        case "new-bookmark":
            try await createBookmark(prefill: action.value.text ?? "")
        case "edit-title":
            try await editTitle(action)
        case "edit-url":
            try await editURL(action)
        case "edit-description":
            try await editDescription(action)
        case "move-collection":
            try await moveCollection(action)
        case "edit-tags":
            try await editTags(action)
        case "toggle-pin":
            try await togglePin(action)
        case "archive":
            try await archiveBookmark(action)
        case "delete-link":
            try await deleteBookmark(item: item, action: action)
        case "new-collection":
            try await createCollection(prefill: action.value.text ?? "")
        case "rename-collection":
            try await renameCollection(item: item, action: action)
        case "edit-collection-description":
            try await editCollectionDescription(action)
        case "delete-collection":
            try await deleteCollection(item: item, action: action)
        case "new-tag":
            try await createTag(prefill: action.value.text ?? "")
        case "rename-tag":
            try await renameTag(item: item, action: action)
        case "delete-tag":
            try await deleteTag(item: item, action: action)
        default:
            break
        }
    }

    private static func id(from action: PaletteAction) -> Int? {
        guard let raw = action.value.text else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Bookmark writes

    private func createBookmark(prefill: String) async throws {
        let initialURL = prefill.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawURL: String
        if LinkwardenURL.valid(initialURL) {
            rawURL = initialURL
        } else {
            guard let entered = await bridge.prompt(
                kind: .text,
                title: "New Bookmark — URL",
                placeholder: "https://example.com"
            ) else { return }
            rawURL = entered
        }
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LinkwardenURL.valid(url) else {
            await bridge.notify("Enter a valid http(s) URL")
            return
        }

        guard let enteredTitle = await bridge.prompt(
            kind: .text,
            title: "New Bookmark — Title",
            placeholder: "Leave blank to fetch the page title"
        ) else { return }
        let name = enteredTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let enteredCollection = await bridge.prompt(
            kind: .text,
            title: "New Bookmark — Collection",
            placeholder: "Leave blank for Unorganized"
        ) else { return }
        let collectionName = enteredCollection.trimmingCharacters(in: .whitespacesAndNewlines)
        var collectionId: Int?
        var newCollectionName: String?
        if !collectionName.isEmpty {
            let collections = try await client.collections()
            if let existing = collections.first(where: { $0.name.compare(collectionName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                collectionId = existing.id
            } else {
                newCollectionName = collectionName
            }
        }

        guard let enteredTags = await bridge.prompt(
            kind: .text,
            title: "New Bookmark — Tags",
            placeholder: "Comma-separated, leave blank for none"
        ) else { return }
        let tags = LinkwardenFilter.parseTags(enteredTags)
        if let long = tags.first(where: { $0.count > 50 }) {
            await bridge.notify("Tag “\(long)” is longer than 50 characters")
            return
        }

        guard let enteredDescription = await bridge.prompt(
            kind: .text,
            title: "New Bookmark — Description",
            placeholder: "Leave blank for none"
        ) else { return }
        let description = enteredDescription.trimmingCharacters(in: .whitespacesAndNewlines)

        _ = try await client.createLink(
            url: url,
            name: name.isEmpty ? nil : name,
            description: description.isEmpty ? nil : description,
            collectionId: collectionId,
            collectionName: newCollectionName,
            tags: tags
        )
        await bridge.notify("Added bookmark")
    }

    private func editTitle(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let link = try await client.link(id)
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Edit Bookmark Title",
            placeholder: link.name.isEmpty ? link.url : link.name
        ) else { return }
        let name = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            await bridge.notify("Title cannot be empty")
            return
        }
        try await submitLinkUpdate(link, name: name)
        await bridge.notify("Updated bookmark title")
    }

    private func editURL(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let link = try await client.link(id)
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Edit Bookmark URL",
            placeholder: link.url
        ) else { return }
        let url = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LinkwardenURL.valid(url) else {
            await bridge.notify("Enter a valid http(s) URL")
            return
        }
        try await submitLinkUpdate(link, url: url)
        await bridge.notify("Updated bookmark URL")
    }

    private func editDescription(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let link = try await client.link(id)
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Edit Bookmark Description",
            placeholder: link.description
        ) else { return }
        let description = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        try await submitLinkUpdate(link, description: description)
        await bridge.notify(description.isEmpty ? "Cleared bookmark description" : "Updated bookmark description")
    }

    private func moveCollection(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let link = try await client.link(id)
        let currentName = link.collection?.name ?? ""
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Move Bookmark to Collection",
            placeholder: currentName.isEmpty ? "Collection name" : currentName
        ) else { return }
        let targetName = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else {
            await bridge.notify("Enter a collection name")
            return
        }
        let collections = try await client.collections()
        guard let target = collections.first(where: {
            $0.name.compare(targetName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            await bridge.notify("No collection named “\(targetName)”")
            return
        }
        try await submitLinkUpdate(link, collection: (target.id, target.ownerId))
        await bridge.notify("Moved bookmark to “\(target.name)”")
    }

    private func editTags(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let link = try await client.link(id)
        let current = link.tags.map(\.name).joined(separator: ", ")
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Edit Bookmark Tags",
            placeholder: current
        ) else { return }
        let tags = LinkwardenFilter.parseTags(entered)
        if let long = tags.first(where: { $0.count > 50 }) {
            await bridge.notify("Tag “\(long)” is longer than 50 characters")
            return
        }
        try await submitLinkUpdate(link, tags: tags)
        await bridge.notify(tags.isEmpty ? "Cleared bookmark tags" : "Updated bookmark tags")
    }

    private func togglePin(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let link = try await client.link(id)
        if link.isPinned {
            try await submitLinkUpdate(link, pinnedByIds: [])
            await bridge.notify("Unpinned bookmark")
        } else {
            let me = try await client.currentUserId()
            try await submitLinkUpdate(link, pinnedByIds: [me])
            await bridge.notify("Pinned bookmark")
        }
    }

    private func archiveBookmark(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        try await client.archiveLink(id: id)
        await bridge.notify("Archived bookmark")
    }

    private func deleteBookmark(item: PaletteItem, action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        guard await bridge.prompt(
            kind: .confirm,
            title: "Delete bookmark “\(item.title)”?",
            placeholder: "This cannot be undone."
        ) == "true" else { return }
        try await client.deleteLink(id: id)
        await bridge.notify("Deleted bookmark")
    }

    /// Always sends the complete link body; untouched fields come from the
    /// fresh GET and `pinnedBy` is never omitted.
    private func submitLinkUpdate(
        _ link: LinkwardenLink,
        name: String? = nil,
        url: String? = nil,
        description: String? = nil,
        collection: (id: Int, ownerId: Int)? = nil,
        tags: [String]? = nil,
        pinnedByIds: [Int]? = nil
    ) async throws {
        let targetCollection: (id: Int, ownerId: Int)
        if let collection {
            targetCollection = collection
        } else {
            targetCollection = try await currentCollection(for: link)
        }
        let pins: [Int]
        if let pinnedByIds {
            pins = pinnedByIds
        } else {
            pins = try await preservedPins(for: link)
        }
        _ = try await client.updateLink(
            id: link.id,
            name: name ?? link.name,
            url: url ?? link.url,
            description: description ?? link.description,
            collectionId: targetCollection.id,
            collectionOwnerId: targetCollection.ownerId,
            tags: tags ?? link.tags.map(\.name),
            pinnedByIds: pins
        )
    }

    private func currentCollection(for link: LinkwardenLink) async throws -> (id: Int, ownerId: Int) {
        if let ref = link.collection, let ownerId = ref.ownerId {
            return (ref.id, ownerId)
        }
        if let collectionId = link.collectionId {
            let collection = try await client.collection(collectionId)
            return (collection.id, collection.ownerId)
        }
        throw LinkwardenError.invalidResponse("This bookmark has no collection to update.")
    }

    private func preservedPins(for link: LinkwardenLink) async throws -> [Int] {
        guard link.isPinned else { return [] }
        let me = try await client.currentUserId()
        return link.pinnedByIds.contains(me) ? [me] : []
    }

    // MARK: - Collection writes

    private func createCollection(prefill: String) async throws {
        let seed = prefill.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName: String
        if seed.isEmpty {
            guard let entered = await bridge.prompt(
                kind: .text,
                title: "New Collection — Name",
                placeholder: "Collection name"
            ) else { return }
            rawName = entered
        } else {
            rawName = seed
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            await bridge.notify("Collection name cannot be empty")
            return
        }
        guard let enteredDescription = await bridge.prompt(
            kind: .text,
            title: "New Collection — Description",
            placeholder: "Optional description"
        ) else { return }
        let description = enteredDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await client.createCollection(
            name: name,
            description: description.isEmpty ? nil : description
        )
        await bridge.notify("Created collection “\(name)”")
    }

    private func renameCollection(item: PaletteItem, action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let currentName = item.title
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Rename Collection",
            placeholder: currentName
        ) else { return }
        let name = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            await bridge.notify("Collection name cannot be empty")
            return
        }
        if name == currentName {
            await bridge.notify("Name unchanged")
            return
        }
        let collection = try await client.collection(id)
        try await submitCollectionUpdate(collection, name: name)
        await bridge.notify("Renamed collection to “\(name)”")
    }

    private func editCollectionDescription(_ action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let collection = try await client.collection(id)
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Edit Collection Description",
            placeholder: collection.description
        ) else { return }
        let description = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        try await submitCollectionUpdate(collection, description: description)
        await bridge.notify(description.isEmpty ? "Cleared collection description" : "Updated collection description")
    }

    private func deleteCollection(item: PaletteItem, action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        guard await bridge.prompt(
            kind: .confirm,
            title: "Delete collection “\(item.title)”?",
            placeholder: "This permanently deletes the collection, its subcollections, and every bookmark in them."
        ) == "true" else { return }
        try await client.deleteCollection(id: id)
        await bridge.notify("Deleted collection “\(item.title)”")
    }

    /// Preserves members, description, color, public flag and parent on every update.
    private func submitCollectionUpdate(
        _ collection: LinkwardenCollection,
        name: String? = nil,
        description: String? = nil
    ) async throws {
        _ = try await client.updateCollection(
            id: collection.id,
            name: name ?? collection.name,
            description: description ?? collection.description,
            isPublic: collection.isPublic,
            color: collection.color,
            parentId: collection.parentId,
            members: collection.members
        )
    }

    // MARK: - Tag writes

    private func createTag(prefill: String) async throws {
        let seed = prefill.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName: String
        if seed.isEmpty {
            guard let entered = await bridge.prompt(
                kind: .text,
                title: "New Tag — Name",
                placeholder: "Tag name"
            ) else { return }
            rawName = entered
        } else {
            rawName = seed
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            await bridge.notify("Tag name cannot be empty")
            return
        }
        guard name.count <= 50 else {
            await bridge.notify("Tag names must be 50 characters or fewer")
            return
        }
        _ = try await client.createTag(name: name)
        await bridge.notify("Created tag “\(name)”")
    }

    private func renameTag(item: PaletteItem, action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        let currentName = item.title
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Rename Tag",
            placeholder: currentName
        ) else { return }
        let name = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            await bridge.notify("Tag name cannot be empty")
            return
        }
        guard name.count <= 50 else {
            await bridge.notify("Tag names must be 50 characters or fewer")
            return
        }
        if name == currentName {
            await bridge.notify("Name unchanged")
            return
        }
        _ = try await client.renameTag(id: id, name: name)
        await bridge.notify("Renamed tag to “\(name)”")
    }

    private func deleteTag(item: PaletteItem, action: PaletteAction) async throws {
        guard let id = Self.id(from: action) else { return }
        guard await bridge.prompt(
            kind: .confirm,
            title: "Delete tag “\(item.title)”? It will be removed from all links.",
            placeholder: "This cannot be undone."
        ) == "true" else { return }
        try await client.deleteTag(id: id)
        await bridge.notify("Deleted tag “\(item.title)”")
    }
}
