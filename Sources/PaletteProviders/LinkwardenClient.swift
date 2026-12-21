import CoreFoundation
import Foundation
import PaletteCore
import PalettePlatform

public typealias LinkwardenTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum LinkwardenError: LocalizedError, Equatable, Sendable {
    case missingToken
    case unauthorized(String)
    case server(status: Int, message: String)
    case network(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            return "Linkwarden token not found. Add it in Settings → Linkwarden or set LINKWARDEN_TOKEN."
        case .unauthorized(let message):
            let detail = message.isEmpty ? "You must be logged in." : message
            return "\(detail) Update the token in Settings → Linkwarden or check LINKWARDEN_TOKEN."
        case .server(_, let message):
            return message
        case .network(let message):
            return message
        case .invalidResponse(let message):
            return message
        }
    }
}

public struct LinkwardenTag: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var linkCount: Int

    public init(id: Int, name: String, linkCount: Int = 0) {
        self.id = id
        self.name = name
        self.linkCount = linkCount
    }
}

public struct LinkwardenMember: Equatable, Sendable {
    public var userId: Int
    public var canCreate: Bool
    public var canUpdate: Bool
    public var canDelete: Bool

    public init(userId: Int, canCreate: Bool, canUpdate: Bool, canDelete: Bool) {
        self.userId = userId
        self.canCreate = canCreate
        self.canUpdate = canUpdate
        self.canDelete = canDelete
    }
}

public struct LinkwardenCollectionRef: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var ownerId: Int?

    public init(id: Int, name: String, ownerId: Int? = nil) {
        self.id = id
        self.name = name
        self.ownerId = ownerId
    }
}

public struct LinkwardenCollection: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var description: String
    public var color: String?
    public var parentId: Int?
    public var isPublic: Bool
    public var ownerId: Int
    public var members: [LinkwardenMember]
    public var linkCount: Int

    public init(
        id: Int,
        name: String,
        description: String = "",
        color: String? = nil,
        parentId: Int? = nil,
        isPublic: Bool = false,
        ownerId: Int = 0,
        members: [LinkwardenMember] = [],
        linkCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.color = color
        self.parentId = parentId
        self.isPublic = isPublic
        self.ownerId = ownerId
        self.members = members
        self.linkCount = linkCount
    }
}

public struct LinkwardenLink: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var url: String
    public var description: String
    public var type: String?
    public var collectionId: Int?
    public var collection: LinkwardenCollectionRef?
    public var tags: [LinkwardenTag]
    public var pinnedByIds: [Int]
    public var createdAt: String?
    public var updatedAt: String?
    public var lastPreserved: String?

    public init(
        id: Int,
        name: String = "",
        url: String = "",
        description: String = "",
        type: String? = nil,
        collectionId: Int? = nil,
        collection: LinkwardenCollectionRef? = nil,
        tags: [LinkwardenTag] = [],
        pinnedByIds: [Int] = [],
        createdAt: String? = nil,
        updatedAt: String? = nil,
        lastPreserved: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.description = description
        self.type = type
        self.collectionId = collectionId ?? collection?.id
        self.collection = collection
        self.tags = tags
        self.pinnedByIds = pinnedByIds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastPreserved = lastPreserved
    }

    public var isPinned: Bool { !pinnedByIds.isEmpty }
}

public struct LinkwardenLinkPage: Equatable, Sendable {
    public var links: [LinkwardenLink]
    public var nextCursor: Int?

    public init(links: [LinkwardenLink], nextCursor: Int? = nil) {
        self.links = links
        self.nextCursor = nextCursor
    }
}

/// One shared Linkwarden session for the `lw`/`lwc`/`lwt` providers.
public actor LinkwardenClient {
    public nonisolated let baseURL: URL
    private let tokenProvider: @Sendable () -> String?
    private let transport: LinkwardenTransport
    private let cacheTTL: TimeInterval
    private var cache: [String: (data: Data, at: Date)] = [:]

    private static let maxCachedResponses = 40
    // shortcut: listings cap at 10 pages / 500 links, raise if users need deeper history
    private static let maxPages = 10

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    public init(
        baseURL: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cacheTTL: TimeInterval = 5,
        transport: LinkwardenTransport? = nil,
        tokenProvider: (@Sendable () -> String?)? = nil
    ) {
        self.baseURL = Self.resolveBaseURL(baseURL, environment: environment)
        self.cacheTTL = cacheTTL
        self.transport = transport ?? { request in try await Self.defaultTransport(request) }
        if let tokenProvider {
            self.tokenProvider = tokenProvider
        } else {
            self.tokenProvider = { LinkwardenTokenStore.resolve(environment: environment) }
        }
    }

    // MARK: - Configuration

    private static func resolveBaseURL(_ override: String?, environment: [String: String]) -> URL {
        let resolved: String
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolved = LinkwardenConfig.normalize(override)
        } else {
            resolved = LinkwardenConfig().resolvedBaseURL(environment: environment)
        }
        return URL(string: resolved) ?? URL(string: LinkwardenConfig.defaultBaseURL)!
    }

    private static func defaultTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected response.")
        }
        return (data, http)
    }

    // MARK: - Requests

    private func send(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: [String: Any]? = nil
    ) async throws -> Data {
        guard let rawToken = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawToken.isEmpty else {
            throw LinkwardenError.missingToken
        }
        let token = rawToken
        let queryKey = query.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        let cacheKey = "\(method) \(path)?\(queryKey)"
        if method == "GET", cacheTTL > 0, let entry = cache[cacheKey],
           Date().timeIntervalSince(entry.at) < cacheTTL {
            return entry.data
        }

        let request = try makeRequest(method: method, path: path, query: query, body: body, token: token)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LinkwardenError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw LinkwardenError.network("Could not reach Linkwarden: \(error.localizedDescription)")
        } catch {
            throw LinkwardenError.network("Could not reach Linkwarden: \(error.localizedDescription)")
        }

        let status = response.statusCode
        if (200..<300).contains(status) {
            if method == "GET" {
                if cacheTTL > 0 {
                    if cache.count >= Self.maxCachedResponses { cache.removeAll() }
                    cache[cacheKey] = (data, Date())
                }
            } else {
                cache.removeAll()
            }
            return data
        }

        let message = LinkwardenParser.errorMessage(from: data)
        if status == 401 {
            throw LinkwardenError.unauthorized(message ?? "You must be logged in.")
        }
        throw LinkwardenError.server(status: status, message: message ?? "Linkwarden returned HTTP \(status).")
    }

    private func makeRequest(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: [String: Any]?,
        token: String
    ) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw LinkwardenError.invalidResponse("The Linkwarden URL is not valid.")
        }
        components.path += path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            throw LinkwardenError.invalidResponse("Could not build the Linkwarden request URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            } catch {
                throw LinkwardenError.invalidResponse("Could not encode the Linkwarden request.")
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    // MARK: - Reads

    public func searchLinks(text: String, cursor: Int? = nil) async throws -> LinkwardenLinkPage {
        var query = [
            URLQueryItem(name: "searchQueryString", value: text),
            URLQueryItem(name: "sort", value: "0"),
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: "\(cursor)")) }
        let data = try await send(method: "GET", path: "/api/v1/search", query: query)
        return try LinkwardenParser.linkPage(data)
    }

    /// Filtered listing. Never includes `searchQueryString`: Linkwarden rejects
    /// it combined with `tagId`, `collectionId`, or `pinnedOnly`.
    public func links(
        collectionId: Int? = nil,
        tagId: Int? = nil,
        pinnedOnly: Bool = false,
        cursor: Int? = nil
    ) async throws -> LinkwardenLinkPage {
        var query = [URLQueryItem(name: "sort", value: "0")]
        if let collectionId { query.append(URLQueryItem(name: "collectionId", value: "\(collectionId)")) }
        if let tagId { query.append(URLQueryItem(name: "tagId", value: "\(tagId)")) }
        if pinnedOnly { query.append(URLQueryItem(name: "pinnedOnly", value: "true")) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: "\(cursor)")) }
        let data = try await send(method: "GET", path: "/api/v1/search", query: query)
        return try LinkwardenParser.linkPage(data)
    }

    public func allLinks(limit: Int = 500) async throws -> [LinkwardenLink] {
        try await pagedLinks(.all, limit: limit)
    }

    public func linksForCollection(_ id: Int, limit: Int = 500) async throws -> [LinkwardenLink] {
        try await pagedLinks(.collection(id), limit: limit)
    }

    public func linksForTag(_ id: Int, limit: Int = 500) async throws -> [LinkwardenLink] {
        try await pagedLinks(.tag(id), limit: limit)
    }

    private enum LinkQuery {
        case all
        case collection(Int)
        case tag(Int)

        var filter: (collectionId: Int?, tagId: Int?) {
            switch self {
            case .all: return (nil, nil)
            case .collection(let id): return (id, nil)
            case .tag(let id): return (nil, id)
            }
        }
    }

    private func pagedLinks(_ query: LinkQuery, limit: Int) async throws -> [LinkwardenLink] {
        let filter = query.filter
        var items: [LinkwardenLink] = []
        var cursor: Int?
        var seen = Set<Int>()
        for _ in 0..<Self.maxPages {
            let page = try await links(
                collectionId: filter.collectionId,
                tagId: filter.tagId,
                cursor: cursor
            )
            items.append(contentsOf: page.links)
            if items.count >= limit { break }
            guard let next = page.nextCursor, next != cursor, seen.insert(next).inserted else { break }
            cursor = next
        }
        return Array(items.prefix(limit))
    }

    public func link(_ id: Int) async throws -> LinkwardenLink {
        let data = try await send(method: "GET", path: "/api/v1/links/\(id)")
        let object = try LinkwardenParser.responseObject(data)
        guard let link = LinkwardenParser.link(object) else {
            throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected bookmark.")
        }
        return link
    }

    public func currentUserId() async throws -> Int {
        let data = try await send(method: "GET", path: "/api/v1/users/me")
        let object = try LinkwardenParser.responseObject(data)
        guard let id = LinkwardenParser.int(object["id"]) else {
            throw LinkwardenError.invalidResponse("Linkwarden did not return the current user.")
        }
        return id
    }

    public func collections() async throws -> [LinkwardenCollection] {
        let data = try await send(method: "GET", path: "/api/v1/collections")
        return try LinkwardenParser.array(data).compactMap(LinkwardenParser.collection)
    }

    public func collection(_ id: Int) async throws -> LinkwardenCollection {
        let data = try await send(method: "GET", path: "/api/v1/collections/\(id)")
        let object = try LinkwardenParser.responseObject(data)
        guard let collection = LinkwardenParser.collection(object) else {
            throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected collection.")
        }
        return collection
    }

    public func tags() async throws -> [LinkwardenTag] {
        var tags: [LinkwardenTag] = []
        var cursor: Int?
        var seen = Set<Int>()
        for _ in 0..<Self.maxPages {
            var query = [URLQueryItem(name: "sort", value: "4")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: "\(cursor)")) }
            let data = try await send(method: "GET", path: "/api/v1/tags", query: query)
            let page = try LinkwardenParser.tagPage(data)
            tags.append(contentsOf: page.tags)
            guard let next = page.nextCursor, next != cursor, seen.insert(next).inserted else { break }
            cursor = next
        }
        return tags
    }

    // MARK: - Writes

    @discardableResult
    public func createLink(
        url: String,
        name: String? = nil,
        description: String? = nil,
        collectionId: Int? = nil,
        collectionName: String? = nil,
        tags: [String] = []
    ) async throws -> LinkwardenLink? {
        var body: [String: Any] = ["url": url]
        if let name, !name.isEmpty { body["name"] = name }
        if let description, !description.isEmpty { body["description"] = description }
        if let collectionId {
            body["collection"] = ["id": collectionId]
        } else if let collectionName, !collectionName.isEmpty {
            body["collection"] = ["name": collectionName]
        }
        if !tags.isEmpty {
            body["tags"] = tags.map { ["name": $0] }
        }
        let data = try await send(method: "POST", path: "/api/v1/links", body: body)
        return LinkwardenParser.optionalLink(data)
    }

    @discardableResult
    public func updateLink(
        id: Int,
        name: String,
        url: String,
        description: String,
        collectionId: Int,
        collectionOwnerId: Int,
        tags: [String],
        pinnedByIds: [Int]
    ) async throws -> LinkwardenLink? {
        let body: [String: Any] = [
            "id": id,
            "name": name,
            "url": url,
            "description": description,
            "collection": ["id": collectionId, "ownerId": collectionOwnerId],
            "tags": tags.map { ["name": $0] },
            "pinnedBy": pinnedByIds.map { ["id": $0] },
        ]
        let data = try await send(method: "PUT", path: "/api/v1/links/\(id)", body: body)
        return LinkwardenParser.optionalLink(data)
    }

    public func deleteLink(id: Int) async throws {
        _ = try await send(method: "DELETE", path: "/api/v1/links/\(id)")
    }

    public func archiveLink(id: Int) async throws {
        _ = try await send(method: "PUT", path: "/api/v1/links/\(id)/archive")
    }

    @discardableResult
    public func createCollection(name: String, description: String? = nil) async throws -> LinkwardenCollection? {
        var body: [String: Any] = ["name": name]
        if let description, !description.isEmpty { body["description"] = description }
        let data = try await send(method: "POST", path: "/api/v1/collections", body: body)
        return LinkwardenParser.optionalCollection(data)
    }

    @discardableResult
    public func updateCollection(
        id: Int,
        name: String,
        description: String,
        isPublic: Bool,
        color: String?,
        parentId: Int?,
        members: [LinkwardenMember]
    ) async throws -> LinkwardenCollection? {
        var body: [String: Any] = [
            "id": id,
            "name": name,
            "description": description,
            "isPublic": isPublic,
            "members": members.map {
                [
                    "userId": $0.userId,
                    "canCreate": $0.canCreate,
                    "canUpdate": $0.canUpdate,
                    "canDelete": $0.canDelete,
                ]
            },
        ]
        if let color { body["color"] = color }
        if let parentId { body["parentId"] = parentId }
        let data = try await send(method: "PUT", path: "/api/v1/collections/\(id)", body: body)
        return LinkwardenParser.optionalCollection(data)
    }

    public func deleteCollection(id: Int) async throws {
        _ = try await send(method: "DELETE", path: "/api/v1/collections/\(id)")
    }

    @discardableResult
    public func createTag(name: String) async throws -> LinkwardenTag? {
        let body: [String: Any] = ["tags": [["label": name]]]
        let data = try await send(method: "POST", path: "/api/v1/tags", body: body)
        return LinkwardenParser.tags(from: data).first
    }

    @discardableResult
    public func renameTag(id: Int, name: String) async throws -> LinkwardenTag? {
        let data = try await send(method: "PUT", path: "/api/v1/tags/\(id)", body: ["name": name])
        return LinkwardenParser.tags(from: data).first
    }

    public func deleteTag(id: Int) async throws {
        _ = try await send(method: "DELETE", path: "/api/v1/tags/\(id)")
    }
}

// MARK: - JSON parsing

enum LinkwardenParser {
    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.intValue
        }
        if let string = value as? String {
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.stringValue
        }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            return number.intValue != 0
        }
        if let bool = value as? Bool { return bool }
        if let string = value as? String {
            switch string.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func linkCount(_ value: Any?) -> Int {
        if let dict = value as? [String: Any] {
            return int(dict["links"]) ?? 0
        }
        return int(value) ?? 0
    }

    static func errorMessage(from data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let text = object["response"] as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let nested = object["response"] as? [String: Any],
               let text = string(nested["message"]) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let text = object["message"] as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return nil }
        return String(raw.prefix(300))
    }

    private static func rootObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else {
            throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected response.")
        }
        return root
    }

    static func responseObject(_ data: Data) throws -> [String: Any] {
        let root = try rootObject(data)
        if let response = root["response"] as? [String: Any] { return response }
        if let dataObject = root["data"] as? [String: Any] { return dataObject }
        return root
    }

    static func array(_ data: Data) throws -> [[String: Any]] {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected response.")
        }
        if let array = object as? [[String: Any]] { return array }
        guard let root = object as? [String: Any] else {
            throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected response.")
        }
        if let response = root["response"] as? [[String: Any]] { return response }
        if let dataArray = root["data"] as? [[String: Any]] { return dataArray }
        if let response = root["response"] as? [String: Any] { return [response] }
        if let dataObject = root["data"] as? [String: Any] { return [dataObject] }
        if root["response"] is NSNull || root["response"] == nil {
            if let tags = root["tags"] as? [[String: Any]] { return tags }
            return []
        }
        return []
    }

    static func tag(_ raw: [String: Any]) -> LinkwardenTag? {
        guard let id = int(raw["id"]) else { return nil }
        return LinkwardenTag(
            id: id,
            name: string(raw["name"]) ?? "",
            linkCount: linkCount(raw["_count"])
        )
    }

    static func member(_ raw: [String: Any]) -> LinkwardenMember? {
        guard let userId = int(raw["userId"]) else { return nil }
        return LinkwardenMember(
            userId: userId,
            canCreate: bool(raw["canCreate"]) ?? false,
            canUpdate: bool(raw["canUpdate"]) ?? false,
            canDelete: bool(raw["canDelete"]) ?? false
        )
    }

    static func collectionRef(_ raw: [String: Any]) -> LinkwardenCollectionRef? {
        guard let id = int(raw["id"]) else { return nil }
        let owner = int(raw["ownerId"]) ?? int((raw["owner"] as? [String: Any])?["id"])
        return LinkwardenCollectionRef(id: id, name: string(raw["name"]) ?? "", ownerId: owner)
    }

    static func collection(_ raw: [String: Any]) -> LinkwardenCollection? {
        guard let id = int(raw["id"]) else { return nil }
        let members = (raw["members"] as? [[String: Any]] ?? []).compactMap(member)
        let owner = int(raw["ownerId"]) ?? int((raw["owner"] as? [String: Any])?["id"]) ?? 0
        return LinkwardenCollection(
            id: id,
            name: string(raw["name"]) ?? "",
            description: string(raw["description"]) ?? "",
            color: string(raw["color"]),
            parentId: int(raw["parentId"]),
            isPublic: bool(raw["isPublic"]) ?? false,
            ownerId: owner,
            members: members,
            linkCount: linkCount(raw["_count"])
        )
    }

    static func link(_ raw: [String: Any]) -> LinkwardenLink? {
        guard let id = int(raw["id"]) else { return nil }
        let collection = (raw["collection"] as? [String: Any]).flatMap(collectionRef)
        let tags = (raw["tags"] as? [[String: Any]] ?? []).compactMap(tag)
        let pinnedByIds: [Int] = (raw["pinnedBy"] as? [Any] ?? []).compactMap { entry in
            if let dict = entry as? [String: Any] { return int(dict["id"]) }
            return int(entry)
        }
        return LinkwardenLink(
            id: id,
            name: string(raw["name"]) ?? "",
            url: string(raw["url"]) ?? "",
            description: string(raw["description"]) ?? "",
            type: string(raw["type"]),
            collectionId: int(raw["collectionId"]) ?? collection?.id,
            collection: collection,
            tags: tags,
            pinnedByIds: pinnedByIds,
            createdAt: string(raw["createdAt"]),
            updatedAt: string(raw["updatedAt"]),
            lastPreserved: string(raw["lastPreserved"])
        )
    }

    static func linkPage(_ data: Data) throws -> LinkwardenLinkPage {
        let root = try rootObject(data)
        if let dataValue = root["data"] {
            if let dict = dataValue as? [String: Any] {
                let rawLinks = dict["links"] as? [[String: Any]] ?? []
                let next = int(dict["nextCursor"]) ?? int(root["nextCursor"])
                return LinkwardenLinkPage(links: rawLinks.compactMap(link), nextCursor: next)
            }
            // Meilisearch zero-hit responses can be `{"data":[]}`.
            if let array = dataValue as? [Any] {
                let rawLinks = array.compactMap { $0 as? [String: Any] }
                return LinkwardenLinkPage(
                    links: rawLinks.compactMap(link),
                    nextCursor: int(root["nextCursor"])
                )
            }
            if dataValue is NSNull {
                return LinkwardenLinkPage(links: [], nextCursor: int(root["nextCursor"]))
            }
        }
        if let rawLinks = root["links"] as? [[String: Any]] {
            return LinkwardenLinkPage(links: rawLinks.compactMap(link), nextCursor: int(root["nextCursor"]))
        }
        throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected search response.")
    }

    static func tagPage(_ data: Data) throws -> (tags: [LinkwardenTag], nextCursor: Int?) {
        let root = try rootObject(data)
        if let dataDict = root["data"] as? [String: Any] {
            let rawTags = dataDict["tags"] as? [[String: Any]] ?? []
            let next = int(dataDict["nextCursor"]) ?? int(root["nextCursor"])
            return (rawTags.compactMap(tag), next)
        }
        if let rawTags = root["tags"] as? [[String: Any]] {
            return (rawTags.compactMap(tag), int(root["nextCursor"]))
        }
        if root["data"] is [Any] {
            return ([], int(root["nextCursor"]))
        }
        throw LinkwardenError.invalidResponse("Linkwarden returned an unexpected tags response.")
    }

    static func tags(from data: Data) -> [LinkwardenTag] {
        guard let entries = try? array(data) else { return [] }
        return entries.compactMap(tag)
    }

    static func optionalLink(_ data: Data) -> LinkwardenLink? {
        guard let object = try? responseObject(data) else { return nil }
        return link(object)
    }

    static func optionalCollection(_ data: Data) -> LinkwardenCollection? {
        guard let object = try? responseObject(data) else { return nil }
        return collection(object)
    }
}
