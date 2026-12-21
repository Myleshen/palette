import Foundation
import TOMLKit
import XCTest
import PaletteCore
@testable import PalettePlatform
@testable import PaletteProviders

private actor MockLinkwardenBridge: HostBridge {
    struct PromptRecord: Equatable {
        var kind: PromptKind
        var title: String
        var placeholder: String?
    }

    private var answers: [String?]
    private(set) var prompts: [PromptRecord] = []
    private(set) var notifications: [String] = []
    private(set) var copied: [String] = []

    init(answers: [String?] = []) {
        self.answers = answers
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        prompts.append(PromptRecord(kind: kind, title: title, placeholder: placeholder))
        guard !answers.isEmpty else { return nil }
        return answers.removeFirst()
    }

    func notify(_ message: String) async {
        notifications.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        copied.append(text)
    }

    func appendAnswers(_ more: [String?]) {
        answers.append(contentsOf: more)
    }
}

private final class LinkwardenRequestLog: @unchecked Sendable {
    struct Entry {
        var method: String
        var url: URL?
        var headers: [String: String]
        var body: Data?
    }

    private let lock = NSLock()
    private var storage: [Entry] = []

    func record(_ request: URLRequest) {
        let entry = Entry(
            method: request.httpMethod ?? "",
            url: request.url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody
        )
        lock.lock()
        storage.append(entry)
        lock.unlock()
    }

    var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private func makeClient(
    baseURL: String? = nil,
    environment: [String: String] = ["LINKWARDEN_TOKEN": "test-token"],
    cacheTTL: TimeInterval = 0,
    tokenProvider: (@Sendable () -> String?)? = nil,
    handler: @escaping @Sendable (URLRequest) async throws -> (Data, Int)
) -> (client: LinkwardenClient, log: LinkwardenRequestLog) {
    let log = LinkwardenRequestLog()
    let transport: LinkwardenTransport = { request in
        log.record(request)
        let (data, status) = try await handler(request)
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: status,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "application/json"]
              ) else {
            throw LinkwardenError.invalidResponse("bad test response")
        }
        return (data, response)
    }
    let provider: @Sendable () -> String? = tokenProvider ?? {
        guard let raw = environment["LINKWARDEN_TOKEN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }
    let client = LinkwardenClient(
        baseURL: baseURL,
        environment: environment,
        cacheTTL: cacheTTL,
        transport: transport,
        tokenProvider: provider
    )
    return (client, log)
}

private func jsonData(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func jsonObject(_ entry: LinkwardenRequestLog.Entry) throws -> [String: Any] {
    let data = try XCTUnwrap(entry.body)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func queryItems(_ url: URL?) -> [String: String] {
    guard let url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [:] }
    var result: [String: String] = [:]
    for item in components.queryItems ?? [] {
        result[item.name] = item.value ?? ""
    }
    return result
}

private func linkObject(
    id: Int = 673,
    name: String = "Example",
    url: String = "https://example.com",
    description: String = "Desc",
    collectionId: Int = 7,
    collectionName: String = "Inbox",
    ownerId: Int? = 1,
    tags: [(Int, String)] = [(4, "swift")],
    pinnedBy: [Int] = []
) -> [String: Any] {
    var collection: [String: Any] = ["id": collectionId, "name": collectionName]
    if let ownerId { collection["ownerId"] = ownerId }
    return [
        "id": id,
        "name": name,
        "url": url,
        "description": description,
        "type": "url",
        "collectionId": collectionId,
        "collection": collection,
        "tags": tags.map { ["id": $0.0, "name": $0.1, "_count": ["links": 1]] },
        "pinnedBy": pinnedBy.map { ["id": $0] },
        "createdAt": "2026-01-01T00:00:00.000Z",
        "updatedAt": "2026-01-02T00:00:00.000Z",
        "lastPreserved": "2026-01-03T00:00:00.000Z",
    ]
}

private func linkResponse(_ object: [String: Any]) -> Data {
    jsonData(["response": object])
}

private func searchResponse(_ links: [[String: Any]], nextCursor: Int? = nil) -> Data {
    var page: [String: Any] = ["links": links]
    if let nextCursor { page["nextCursor"] = nextCursor }
    return jsonData(["data": page, "success": true])
}

private func collectionObject(
    id: Int = 12,
    name: String = "Work",
    description: String = "",
    color: String? = "#112233",
    parentId: Int? = nil,
    isPublic: Bool = true,
    ownerId: Int = 1,
    members: [[String: Any]] = [
        ["userId": 1, "canCreate": true, "canUpdate": true, "canDelete": true],
        ["userId": 2, "canCreate": false, "canUpdate": true, "canDelete": false],
    ],
    links: Int = 3
) -> [String: Any] {
    var object: [String: Any] = [
        "id": id,
        "name": name,
        "description": description,
        "isPublic": isPublic,
        "ownerId": ownerId,
        "members": members,
        "_count": ["links": links],
    ]
    if let color { object["color"] = color }
    if let parentId { object["parentId"] = parentId }
    return object
}

private func tagObject(id: Int = 4, name: String = "swift", links: Int = 2) -> [String: Any] {
    ["id": id, "name": name, "_count": ["links": links]]
}

private func item(id: String, title: String, providerID: String) -> PaletteItem {
    PaletteItem(id: id, title: title, providerID: providerID)
}

private func customAction(_ id: String, _ value: String) -> PaletteAction {
    PaletteAction(id: id, title: id, kind: .custom, value: .text(value))
}

final class LinkwardenTests: XCTestCase {
    // MARK: - Configuration

    func testLinkwardenConfigNormalizationResolutionAndAccessTokenURL() {
        XCTAssertEqual(LinkwardenConfig.defaultBaseURL, "https://linkwarden.myleshenp.dev")
        XCTAssertEqual(LinkwardenConfig().baseURL, LinkwardenConfig.defaultBaseURL)
        XCTAssertEqual(LinkwardenConfig().normalizedBaseURL, LinkwardenConfig.defaultBaseURL)
        XCTAssertEqual(
            LinkwardenConfig(baseURL: "  https://links.example.test/// ").normalizedBaseURL,
            "https://links.example.test"
        )
        XCTAssertEqual(LinkwardenConfig(baseURL: "   ").normalizedBaseURL, LinkwardenConfig.defaultBaseURL)
        XCTAssertEqual(
            LinkwardenConfig(baseURL: "ftp://links.example.test").normalizedBaseURL,
            LinkwardenConfig.defaultBaseURL
        )
        XCTAssertEqual(
            LinkwardenConfig(baseURL: "links.example.test").normalizedBaseURL,
            LinkwardenConfig.defaultBaseURL
        )
        XCTAssertEqual(
            LinkwardenConfig(baseURL: "https://bad host").normalizedBaseURL,
            LinkwardenConfig.defaultBaseURL
        )

        let custom = LinkwardenConfig(baseURL: "https://links.example.test/")
        XCTAssertEqual(custom.resolvedBaseURL(environment: [:]), "https://links.example.test")
        XCTAssertEqual(
            LinkwardenConfig(baseURL: "https://ignored.example.test")
                .resolvedBaseURL(environment: ["LINKWARDEN_URL": " https://env.example.test// "]),
            "https://env.example.test"
        )
        XCTAssertEqual(
            custom.resolvedBaseURL(environment: ["LINKWARDEN_URL": "   "]),
            "https://links.example.test"
        )
        XCTAssertEqual(
            custom.accessTokensURL?.absoluteString,
            "https://links.example.test/settings/access-tokens"
        )
        XCTAssertEqual(
            LinkwardenConfig().accessTokensURL?.absoluteString,
            "https://linkwarden.myleshenp.dev/settings/access-tokens"
        )
        XCTAssertEqual(
            LinkwardenConfig(baseURL: "not a url").accessTokensURL?.absoluteString,
            "https://linkwarden.myleshenp.dev/settings/access-tokens"
        )
    }

    func testLinkwardenConfigRoundTripsWithoutSecretKeys() throws {
        let defaultRendered = ConfigWriter.render(PaletteConfig())
        let lines = defaultRendered.components(separatedBy: "\n")
        let sectionStart = try XCTUnwrap(lines.firstIndex(of: "[linkwarden]"))
        let sectionLines = lines.dropFirst(sectionStart + 1).prefix { !$0.hasPrefix("[") }
        let keys = sectionLines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .compactMap { $0.split(separator: "=").first.map { String($0).trimmingCharacters(in: .whitespaces) } }
        XCTAssertEqual(keys, ["base_url"])
        XCTAssertTrue(sectionLines.contains("base_url = \"https://linkwarden.myleshenp.dev\""))
        XCTAssertFalse(defaultRendered.lowercased().contains("secret"))
        XCTAssertFalse(defaultRendered.lowercased().contains("linkwarden_token"))
        XCTAssertFalse(defaultRendered.lowercased().contains("api_token"))

        let defaultTOML = ConfigLoader.defaultTOML()
        XCTAssertTrue(defaultTOML.contains("[linkwarden]"))
        XCTAssertTrue(defaultTOML.contains("base_url = \"https://linkwarden.myleshenp.dev\""))
        XCTAssertTrue(defaultTOML.contains("Settings > Linkwarden"))
        XCTAssertTrue(defaultTOML.lowercased().contains("never written"))
        XCTAssertFalse(defaultTOML.contains("linkwarden_token"))
        XCTAssertFalse(defaultTOML.contains("api_token"))

        var config = PaletteConfig()
        config.linkwarden = LinkwardenConfig(baseURL: " https://links.example.test/// ")
        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(rendered.contains("[linkwarden]\nbase_url = \"https://links.example.test\"\n"))
        var diagnostics: [Diagnostic] = []
        let parsed = try ConfigLoader.parse(TOMLTable(string: rendered), diagnostics: &diagnostics)
        XCTAssertEqual(parsed.linkwarden.baseURL, "https://links.example.test")
        XCTAssertTrue(diagnostics.isEmpty)

        var defaultDiagnostics: [Diagnostic] = []
        let parsedDefault = try ConfigLoader.parse(
            TOMLTable(string: ConfigLoader.defaultTOML()),
            diagnostics: &defaultDiagnostics
        )
        XCTAssertEqual(parsedDefault.linkwarden, LinkwardenConfig())
        XCTAssertTrue(defaultDiagnostics.isEmpty)

        let overrides = try TOMLTable(string: """
        [linkwarden]
        base_url = "  https://empty.example.test///  "
        token = "not-read"
        secret = "not-read"
        """)
        var overrideDiagnostics: [Diagnostic] = []
        let parsedOverride = try ConfigLoader.parse(overrides, diagnostics: &overrideDiagnostics)
        XCTAssertEqual(parsedOverride.linkwarden.baseURL, "https://empty.example.test")
        XCTAssertTrue(overrideDiagnostics.isEmpty)

        let emptyTable = try TOMLTable(string: """
        [linkwarden]
        base_url = "   "
        """)
        var emptyDiagnostics: [Diagnostic] = []
        let parsedEmpty = try ConfigLoader.parse(emptyTable, diagnostics: &emptyDiagnostics)
        XCTAssertEqual(parsedEmpty.linkwarden.baseURL, LinkwardenConfig.defaultBaseURL)
        XCTAssertTrue(emptyDiagnostics.isEmpty)
    }

    func testBaseURLDefaultOverrideAndTrailingSlashes() throws {
        let unused: LinkwardenTransport = { _ in throw LinkwardenError.invalidResponse("unused") }
        let provider: @Sendable () -> String? = { "test-token" }

        let defaultClient = LinkwardenClient(
            environment: [:],
            cacheTTL: 0,
            transport: unused,
            tokenProvider: provider
        )
        XCTAssertEqual(defaultClient.baseURL.absoluteString, "https://linkwarden.myleshenp.dev")

        let envClient = LinkwardenClient(
            environment: ["LINKWARDEN_URL": " https://links.example.test/// "],
            cacheTTL: 0,
            transport: unused,
            tokenProvider: provider
        )
        XCTAssertEqual(envClient.baseURL.absoluteString, "https://links.example.test")

        let overrideClient = LinkwardenClient(
            baseURL: "https://override.example.test/",
            environment: ["LINKWARDEN_URL": "https://ignored.example.test"],
            cacheTTL: 0,
            transport: unused,
            tokenProvider: provider
        )
        XCTAssertEqual(overrideClient.baseURL.absoluteString, "https://override.example.test")
    }

    // MARK: - Secure token storage

    private func withIsolatedSecretDirs(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-lw-secrets-\(UUID().uuidString)")
        let configDir = root.appendingPathComponent("config")
        let supportDir = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let oldConfig = ProcessInfo.processInfo.environment["PALETTE_CONFIG_DIR"]
        let oldSupport = ProcessInfo.processInfo.environment["PALETTE_SUPPORT_DIR"]
        setenv("PALETTE_CONFIG_DIR", configDir.path, 1)
        setenv("PALETTE_SUPPORT_DIR", supportDir.path, 1)
        defer {
            if let oldConfig {
                setenv("PALETTE_CONFIG_DIR", oldConfig, 1)
            } else {
                unsetenv("PALETTE_CONFIG_DIR")
            }
            if let oldSupport {
                setenv("PALETTE_SUPPORT_DIR", oldSupport, 1)
            } else {
                unsetenv("PALETTE_SUPPORT_DIR")
            }
            LinkwardenTokenStore.resetCorruptStateForTesting()
            try? FileManager.default.removeItem(at: root)
        }
        try body(configDir, supportDir)
    }

    func testLinkwardenTokenStoreSaveResolveDeleteAndFiles() throws {
        try withIsolatedSecretDirs { configDir, supportDir in
            XCTAssertFalse(LinkwardenTokenStore.hasStoredToken())
            XCTAssertNil(LinkwardenTokenStore.resolve(environment: [:]))
            XCTAssertFalse(LinkwardenTokenStore.save("   "))
            XCTAssertTrue(LinkwardenTokenStore.save("  stored-token  "))
            XCTAssertTrue(LinkwardenTokenStore.hasStoredToken())
            XCTAssertEqual(LinkwardenTokenStore.resolve(environment: [:]), "stored-token")
            XCTAssertEqual(
                LinkwardenTokenStore.resolve(environment: ["LINKWARDEN_TOKEN": "  env-token  "]),
                "env-token"
            )
            XCTAssertEqual(
                LinkwardenTokenStore.resolve(environment: ["LINKWARDEN_TOKEN": "   "]),
                "stored-token"
            )

            let valuesURL = configDir.appendingPathComponent("linkwarden-token.bin")
            let keyURL = supportDir.appendingPathComponent("linkwarden-key.bin")
            XCTAssertTrue(FileManager.default.fileExists(atPath: valuesURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: keyURL.path))
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: configDir.appendingPathComponent("linkwarden-key.bin").path
                )
            )
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: supportDir.appendingPathComponent("linkwarden-token.bin").path
                )
            )
            let valuesAttrs = try FileManager.default.attributesOfItem(atPath: valuesURL.path)
            let keyAttrs = try FileManager.default.attributesOfItem(atPath: keyURL.path)
            XCTAssertEqual((valuesAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            XCTAssertEqual((keyAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            let sealed = try Data(contentsOf: valuesURL)
            XCTAssertNil(sealed.range(of: Data("stored-token".utf8)))

            LinkwardenTokenStore.delete()
            XCTAssertFalse(LinkwardenTokenStore.hasStoredToken())
            XCTAssertNil(LinkwardenTokenStore.resolve(environment: [:]))
        }
    }

    func testLinkwardenTokenStoreCorruptFileIsPreservedAndWritesRefusedUntilReset() throws {
        try withIsolatedSecretDirs { configDir, _ in
            XCTAssertTrue(LinkwardenTokenStore.save("keep-me"))
            let valuesURL = configDir.appendingPathComponent("linkwarden-token.bin")
            try Data([0, 1, 2, 3]).write(to: valuesURL)

            XCTAssertFalse(LinkwardenTokenStore.hasStoredToken())
            XCTAssertNil(LinkwardenTokenStore.resolve(environment: [:]))
            XCTAssertFalse(LinkwardenTokenStore.save("new-token"))
            LinkwardenTokenStore.delete()

            let files = try FileManager.default.contentsOfDirectory(atPath: configDir.path)
            XCTAssertTrue(
                files.contains { $0.hasPrefix("linkwarden-token.bin.corrupt-") },
                "expected a preserved corrupt file, got \(files)"
            )

            LinkwardenTokenStore.resetCorruptStateForTesting()
            XCTAssertTrue(LinkwardenTokenStore.save("recovered-token"))
            XCTAssertEqual(LinkwardenTokenStore.resolve(environment: [:]), "recovered-token")
        }
    }

    func testBackupCopiesSealedTokenButNeverItsKey() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-lw-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config"),
            stateDir: root.appendingPathComponent("state"),
            cacheDir: root.appendingPathComponent("cache")
        )
        try paths.createDirectories()
        try Data("sealed-token".utf8).write(
            to: paths.configDir.appendingPathComponent("linkwarden-token.bin")
        )
        try Data(repeating: 7, count: 32).write(
            to: paths.configDir.appendingPathComponent("linkwarden-key.bin")
        )
        let staged = root.appendingPathComponent("staged")
        let included = try BackupExporter.stage(paths: paths, into: staged)
        XCTAssertTrue(included.contains("linkwarden-token.bin"))
        XCTAssertFalse(included.contains("linkwarden-key.bin"))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: staged.appendingPathComponent("linkwarden-key.bin").path)
        )
        let readme = try String(
            contentsOf: staged.appendingPathComponent("README.txt"),
            encoding: .utf8
        )
        XCTAssertTrue(readme.contains("linkwarden-token.bin"))
        XCTAssertFalse(readme.lowercased().contains("encrypted"), "do not promise encryption")
    }

    func testClientReadsStoredTokenDynamicallyWithoutRestart() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-lw-client-store-\(UUID().uuidString)")
        let configDir = root.appendingPathComponent("config")
        let supportDir = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let oldConfig = ProcessInfo.processInfo.environment["PALETTE_CONFIG_DIR"]
        let oldSupport = ProcessInfo.processInfo.environment["PALETTE_SUPPORT_DIR"]
        setenv("PALETTE_CONFIG_DIR", configDir.path, 1)
        setenv("PALETTE_SUPPORT_DIR", supportDir.path, 1)
        defer {
            if let oldConfig {
                setenv("PALETTE_CONFIG_DIR", oldConfig, 1)
            } else {
                unsetenv("PALETTE_CONFIG_DIR")
            }
            if let oldSupport {
                setenv("PALETTE_SUPPORT_DIR", oldSupport, 1)
            } else {
                unsetenv("PALETTE_SUPPORT_DIR")
            }
            LinkwardenTokenStore.resetCorruptStateForTesting()
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertTrue(LinkwardenTokenStore.save("stored-token"))

        let log = LinkwardenRequestLog()
        let transport: LinkwardenTransport = { request in
            log.record(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: 200,
                      httpVersion: "HTTP/1.1",
                      headerFields: ["Content-Type": "application/json"]
                  ) else {
                throw LinkwardenError.invalidResponse("bad test response")
            }
            return (searchResponse([]), response)
        }
        // No tokenProvider: the default resolves LinkwardenTokenStore per request.
        let client = LinkwardenClient(environment: [:], cacheTTL: 0, transport: transport)
        _ = try await client.searchLinks(text: "swift")
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].headers["Authorization"], "Bearer stored-token")

        LinkwardenTokenStore.delete()
        do {
            _ = try await client.searchLinks(text: "swift")
            XCTFail("expected missing token after delete")
        } catch let error as LinkwardenError {
            XCTAssertEqual(error, .missingToken)
            XCTAssertTrue(error.localizedDescription.contains("Settings → Linkwarden"))
            XCTAssertTrue(error.localizedDescription.contains("LINKWARDEN_TOKEN"))
            XCTAssertFalse(error.localizedDescription.contains("~/dev/.env"))
        }
        XCTAssertEqual(log.entries.count, 1)

        XCTAssertTrue(LinkwardenTokenStore.save("second-token"))
        _ = try await client.searchLinks(text: "swift")
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(log.entries[1].headers["Authorization"], "Bearer second-token")
    }

    func testProviderDescriptors() throws {
        let client = LinkwardenClient(
            environment: [:],
            cacheTTL: 0,
            transport: { _ in throw LinkwardenError.invalidResponse("unused") },
            tokenProvider: { "test-token" }
        )
        let bridge = MockLinkwardenBridge()
        let providers = LinkwardenKind.allCases.map {
            LinkwardenProvider(kind: $0, client: client, bridge: bridge)
        }

        XCTAssertEqual(LinkwardenKind.allCases.map(\.trigger), ["lw", "lwc", "lwt"])
        XCTAssertEqual(providers.map(\.descriptor.id), ["lw", "lwc", "lwt"])
        XCTAssertEqual(providers.map(\.descriptor.trigger), ["lw", "lwc", "lwt"])
        XCTAssertEqual(providers.map(\.descriptor.name), ["Linkwarden", "Linkwarden Collections", "Linkwarden Tags"])
        XCTAssertEqual(Set(providers.map(\.descriptor.name)).count, 3)
        XCTAssertEqual(providers.map(\.descriptor.shortName), ["Bookmarks", "Collections", "Tags"])
        XCTAssertEqual(providers.map(\.descriptor.icon), ["symbol:bookmark", "symbol:folder", "symbol:tag"])
        for (index, provider) in providers.enumerated() {
            let descriptor = provider.descriptor
            XCTAssertFalse(descriptor.isGlobal)
            XCTAssertEqual(descriptor.group, ProviderGroup(id: "linkwarden", name: "Linkwarden", order: 15))
            XCTAssertEqual(descriptor.priority, 42 - index)
            XCTAssertTrue(descriptor.keywords.contains("linkwarden"))
            XCTAssertFalse(descriptor.keywords.isEmpty)
        }
    }

    // MARK: - Client requests and parsing

    func testRequestURLsParamsAndAuthHeader() async throws {
        let (client, log) = makeClient() { request in
            if request.url?.path == "/api/v1/search" {
                return (searchResponse([]), 200)
            }
            return (jsonData(["response": []]), 200)
        }

        _ = try await client.searchLinks(text: "swift book", cursor: 2)
        _ = try await client.links(collectionId: 7)
        _ = try await client.links(tagId: 4)
        _ = try await client.links(pinnedOnly: true, cursor: 9)

        let entries = log.entries
        XCTAssertEqual(entries.count, 4)
        let search = entries[0]
        XCTAssertEqual(search.method, "GET")
        XCTAssertEqual(search.url?.path, "/api/v1/search")
        XCTAssertEqual(search.headers["Authorization"], "Bearer test-token")
        XCTAssertEqual(search.headers["Accept"], "application/json")
        let searchQuery = queryItems(search.url)
        XCTAssertEqual(searchQuery["searchQueryString"], "swift book")
        XCTAssertEqual(searchQuery["sort"], "0")
        XCTAssertEqual(searchQuery["cursor"], "2")
        XCTAssertNil(searchQuery["tagId"])
        XCTAssertNil(searchQuery["collectionId"])
        XCTAssertNil(searchQuery["pinnedOnly"])

        let collectionQuery = queryItems(entries[1].url)
        XCTAssertEqual(collectionQuery["collectionId"], "7")
        XCTAssertEqual(collectionQuery["sort"], "0")
        XCTAssertNil(collectionQuery["searchQueryString"])

        let tagQuery = queryItems(entries[2].url)
        XCTAssertEqual(tagQuery["tagId"], "4")
        XCTAssertNil(tagQuery["searchQueryString"])

        let pinnedQuery = queryItems(entries[3].url)
        XCTAssertEqual(pinnedQuery["pinnedOnly"], "true")
        XCTAssertEqual(pinnedQuery["cursor"], "9")
        XCTAssertNil(pinnedQuery["searchQueryString"])
    }

    func testSearchParsingHandlesNormalZeroHitAndMissingFields() async throws {
        let (client, _) = makeClient() { request in
            let query = queryItems(request.url)
            switch query["searchQueryString"] {
            case "full":
                let sparse: [String: Any] = ["id": 9, "url": "https://sparse.test"]
                return (searchResponse(
                    [linkObject(tags: [(4, "swift"), (5, "ios")], pinnedBy: [1]), sparse],
                    nextCursor: 2
                ), 200)
            case "none":
                return (jsonData(["data": []]), 200)
            default:
                return (searchResponse([]), 200)
            }
        }

        let full = try await client.searchLinks(text: "full")
        XCTAssertEqual(full.links.map(\.id), [673, 9])
        XCTAssertEqual(full.nextCursor, 2)
        XCTAssertEqual(full.links[0].collection?.name, "Inbox")
        XCTAssertEqual(full.links[0].collection?.ownerId, 1)
        XCTAssertEqual(full.links[0].tags.map(\.name), ["swift", "ios"])
        XCTAssertTrue(full.links[0].isPinned)
        XCTAssertEqual(full.links[0].pinnedByIds, [1])
        XCTAssertEqual(full.links[0].type, "url")
        XCTAssertEqual(full.links[0].createdAt, "2026-01-01T00:00:00.000Z")
        XCTAssertEqual(full.links[0].lastPreserved, "2026-01-03T00:00:00.000Z")
        XCTAssertEqual(full.links[1].name, "")
        XCTAssertEqual(full.links[1].description, "")
        XCTAssertEqual(full.links[1].tags, [])
        XCTAssertFalse(full.links[1].isPinned)
        XCTAssertNil(full.links[1].collection)

        let none = try await client.searchLinks(text: "none")
        XCTAssertTrue(none.links.isEmpty)
        XCTAssertNil(none.nextCursor)
    }

    func testTagParsingSupportsBothWrappersAndPagination() async throws {
        let (client, log) = makeClient() { request in
            let query = queryItems(request.url)
            if query["cursor"] == "2" {
                return (jsonData([
                    "tags": [tagObject(id: 5, name: "ios", links: 1)],
                    "nextCursor": NSNull(),
                ]), 200)
            }
            return (jsonData([
                "data": [
                    "tags": [tagObject(id: 4, name: "swift", links: 2)],
                    "nextCursor": 2,
                ],
            ]), 200)
        }

        let tags = try await client.tags()
        XCTAssertEqual(tags.map(\.id), [4, 5])
        XCTAssertEqual(tags.map(\.name), ["swift", "ios"])
        XCTAssertEqual(tags[0].linkCount, 2)
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(queryItems(log.entries[0].url)["sort"], "4")
        XCTAssertEqual(queryItems(log.entries[1].url)["cursor"], "2")
    }

    func testCollectionsSingleLinkAndCurrentUserParsing() async throws {
        let (client, _) = makeClient() { request in
            switch request.url?.path {
            case "/api/v1/collections":
                return (jsonData([
                    "response": [
                        collectionObject(
                            id: 12,
                            name: "Work",
                            description: "Team",
                            parentId: 5,
                            links: 3
                        ),
                    ],
                ]), 200)
            case "/api/v1/links/673":
                return (linkResponse(linkObject(pinnedBy: [1])), 200)
            case "/api/v1/collections/12":
                return (jsonData(["response": collectionObject(id: 12, name: "Work")]), 200)
            case "/api/v1/users/me":
                return (jsonData(["response": ["id": 1]]), 200)
            default:
                return (Data("{}".utf8), 404)
            }
        }

        let collections = try await client.collections()
        XCTAssertEqual(collections.count, 1)
        XCTAssertEqual(collections[0].id, 12)
        XCTAssertEqual(collections[0].description, "Team")
        XCTAssertEqual(collections[0].color, "#112233")
        XCTAssertEqual(collections[0].members.count, 2)
        XCTAssertEqual(collections[0].members[1].userId, 2)
        XCTAssertFalse(collections[0].members[1].canCreate)
        XCTAssertTrue(collections[0].members[1].canUpdate)
        XCTAssertFalse(collections[0].members[1].canDelete)
        XCTAssertEqual(collections[0].linkCount, 3)
        XCTAssertEqual(collections[0].parentId, 5)
        XCTAssertEqual(collections[0].ownerId, 1)

        let link = try await client.link(673)
        XCTAssertEqual(link.id, 673)
        XCTAssertEqual(link.name, "Example")
        XCTAssertEqual(link.url, "https://example.com")
        XCTAssertTrue(link.isPinned)
        XCTAssertEqual(link.pinnedByIds, [1])

        let collection = try await client.collection(12)
        XCTAssertEqual(collection.name, "Work")

        let me = try await client.currentUserId()
        XCTAssertEqual(me, 1)
    }

    func testAllLinksPaginatesWithCursorAndRespectsLimit() async throws {
        let (client, log) = makeClient() { request in
            let cursor = queryItems(request.url)["cursor"]
            if cursor == nil {
                return (searchResponse([linkObject(id: 1), linkObject(id: 2)], nextCursor: 5), 200)
            }
            // Repeating cursor must stop pagination.
            return (searchResponse([linkObject(id: 3)], nextCursor: 5), 200)
        }

        let links = try await client.allLinks()
        XCTAssertEqual(links.map(\.id), [1, 2, 3])
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(queryItems(log.entries[0].url)["sort"], "0")
        XCTAssertEqual(queryItems(log.entries[1].url)["cursor"], "5")

        let (limitedClient, limitedLog) = makeClient() { _ in
            (searchResponse([linkObject(id: 1), linkObject(id: 2)], nextCursor: 5), 200)
        }
        let limited = try await limitedClient.allLinks(limit: 2)
        XCTAssertEqual(limited.map(\.id), [1, 2])
        XCTAssertEqual(limitedLog.entries.count, 1)
    }

    func testGETCacheAndWriteInvalidation() async throws {
        let (client, log) = makeClient(cacheTTL: 4) { request in
            if request.httpMethod == "POST" {
                return (jsonData(["response": [tagObject(id: 9, name: "new")]]), 200)
            }
            return (searchResponse([linkObject(id: 1)]), 200)
        }

        _ = try await client.searchLinks(text: "swift")
        _ = try await client.searchLinks(text: "swift")
        XCTAssertEqual(log.entries.count, 1)

        _ = try await client.createTag(name: "new")
        XCTAssertEqual(log.entries.count, 2)

        _ = try await client.searchLinks(text: "swift")
        XCTAssertEqual(log.entries.count, 3)

        let (uncached, uncachedLog) = makeClient(cacheTTL: 0) { _ in
            (searchResponse([linkObject(id: 1)]), 200)
        }
        _ = try await uncached.searchLinks(text: "swift")
        _ = try await uncached.searchLinks(text: "swift")
        XCTAssertEqual(uncachedLog.entries.count, 2)
    }

    // MARK: - Errors

    func testErrorParsingAndMessages() async throws {
        let (client, _) = makeClient() { request in
            switch request.url?.path {
            case "/api/v1/tags":
                return (jsonData(["response": "Tag names should be unique."]), 400)
            case "/api/v1/collections":
                return (jsonData(["response": "You must be logged in."]), 401)
            default:
                return (Data(), 500)
            }
        }

        do {
            _ = try await client.createTag(name: "dup")
            XCTFail("expected server error")
        } catch let error as LinkwardenError {
            XCTAssertEqual(error, .server(status: 400, message: "Tag names should be unique."))
            XCTAssertEqual(error.errorDescription, "Tag names should be unique.")
        }

        do {
            _ = try await client.collections()
            XCTFail("expected unauthorized error")
        } catch let error as LinkwardenError {
            XCTAssertEqual(error, .unauthorized("You must be logged in."))
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.contains("You must be logged in."))
            XCTAssertTrue(message.contains("LINKWARDEN_TOKEN"))
            XCTAssertTrue(message.contains("Settings → Linkwarden"))
            XCTAssertFalse(message.contains("~/dev/.env"))
        }
    }

    func testNetworkErrorMapsToUserFacingMessage() async throws {
        let (client, _) = makeClient() { _ in
            throw URLError(.notConnectedToInternet)
        }

        do {
            _ = try await client.searchLinks(text: "x")
            XCTFail("expected network error")
        } catch let error as LinkwardenError {
            guard case .network(let message) = error else {
                return XCTFail("expected network error, got \(error)")
            }
            XCTAssertTrue(message.contains("Could not reach Linkwarden"))
            XCTAssertTrue(error.localizedDescription.contains("Could not reach Linkwarden"))
        }
    }

    func testProviderSearchReturnsErrorRows() async throws {

        let (authClient, _) = makeClient() { _ in
            (jsonData(["response": "You must be logged in."]), 401)
        }
        let authProvider = LinkwardenProvider(kind: .links, client: authClient, bridge: MockLinkwardenBridge())
        let authItems = try await authProvider.search(SearchRequest(text: "swift"))
        XCTAssertEqual(authItems.count, 1)
        XCTAssertEqual(authItems[0].id, "lw-error")
        XCTAssertEqual(authItems[0].badge, "AUTH")
        XCTAssertEqual(authItems[0].title, "Linkwarden token is invalid")
        XCTAssertTrue(authItems[0].subtitle?.contains("You must be logged in.") == true)
        XCTAssertTrue(authItems[0].subtitle?.contains("LINKWARDEN_TOKEN") == true)

        let (netClient, _) = makeClient() { _ in
            throw URLError(.cannotConnectToHost)
        }
        let netProvider = LinkwardenProvider(kind: .collections, client: netClient, bridge: MockLinkwardenBridge())
        let netItems = try await netProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(netItems[0].id, "lwc-error")
        XCTAssertEqual(netItems[0].badge, "ERROR")
        XCTAssertEqual(netItems[0].title, "Linkwarden is unavailable")
        XCTAssertTrue(netItems[0].subtitle?.contains("Could not reach Linkwarden") == true)

        let (noTokenClient, noTokenLog) = makeClient(environment: [:]) { _ in
            (jsonData(["response": []]), 200)
        }
        let noTokenProvider = LinkwardenProvider(kind: .tags, client: noTokenClient, bridge: MockLinkwardenBridge())
        let noTokenItems = try await noTokenProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(noTokenItems[0].id, "lwt-error")
        XCTAssertEqual(noTokenItems[0].badge, "SETUP")
        XCTAssertEqual(noTokenItems[0].title, "Linkwarden token not found")
        XCTAssertTrue(noTokenItems[0].subtitle?.contains("LINKWARDEN_TOKEN") == true)
        XCTAssertTrue(noTokenItems[0].subtitle?.contains("Settings → Linkwarden") == true)
        XCTAssertFalse(noTokenItems[0].subtitle?.contains("~/dev/.env") == true)
        XCTAssertTrue(noTokenLog.entries.isEmpty)
    }

    // MARK: - URL and filter helpers

    func testURLValidationAndTagParsing() {
        XCTAssertTrue(LinkwardenURL.valid("https://example.com"))
        XCTAssertTrue(LinkwardenURL.valid("http://localhost:5173/page"))
        XCTAssertFalse(LinkwardenURL.valid("example.com"))
        XCTAssertFalse(LinkwardenURL.valid("ftp://example.com"))
        XCTAssertFalse(LinkwardenURL.valid("https://"))
        XCTAssertFalse(LinkwardenURL.valid("https://example.com/a b"))
        XCTAssertFalse(LinkwardenURL.valid(""))
        XCTAssertTrue(LinkwardenURL.looksLikeURL("https://example.com/a"))
        XCTAssertFalse(LinkwardenURL.looksLikeURL("example.com"))
        XCTAssertEqual(LinkwardenFilter.parseTags(" Swift, ios ,swift,, "), ["Swift", "ios"])
        XCTAssertTrue(LinkwardenFilter.parseTags("  ").isEmpty)
    }

    func testLocalFilterMatchesFieldsCaseAndDiacritics() {
        let link = LinkwardenLink(
            id: 1,
            name: "Café Guide",
            url: "https://example.com/path",
            description: "Read later",
            tags: [LinkwardenTag(id: 4, name: "Swift", linkCount: 1)]
        )
        XCTAssertTrue(LinkwardenFilter.matches(link, query: "cafe"))
        XCTAssertTrue(LinkwardenFilter.matches(link, query: "EXAMPLE"))
        XCTAssertTrue(LinkwardenFilter.matches(link, query: "later"))
        XCTAssertTrue(LinkwardenFilter.matches(link, query: "swift"))
        XCTAssertFalse(LinkwardenFilter.matches(link, query: "missing"))
        XCTAssertTrue(LinkwardenFilter.matches(link, query: "   "))
    }

    // MARK: - Bookmark search and CRUD

    func testEmptyBookmarkSearchListsNewestAndRowActions() async throws {
        let (client, log) = makeClient() { _ in
            (searchResponse([linkObject(
                id: 673,
                name: "Example",
                url: "https://example.com",
                collectionName: "Inbox",
                tags: [(4, "swift")],
                pinnedBy: [1]
            )]), 200)
        }
        let provider = LinkwardenProvider(kind: .links, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: ""))

        XCTAssertEqual(items.map(\.id), ["new-bookmark", "link:673"])
        let row = items[1]
        XCTAssertEqual(row.title, "Example")
        XCTAssertEqual(row.group, "Bookmarks")
        XCTAssertEqual(row.badge, "pinned")
        XCTAssertEqual(row.icon, .symbol("bookmark"))
        XCTAssertTrue(row.subtitle?.contains("https://example.com") == true)
        XCTAssertTrue(row.subtitle?.contains("Inbox") == true)
        XCTAssertTrue(row.subtitle?.contains("swift") == true)
        XCTAssertEqual(row.actions.map(\.id), [
            "open", "copy-url", "edit-title", "edit-url", "edit-description", "move-collection",
            "edit-tags", "toggle-pin", "archive", "open-linkwarden", "delete-link",
        ])
        XCTAssertEqual(row.actions[0].kind, .openURL)
        XCTAssertEqual(row.actions[0].value, .text("https://example.com"))
        XCTAssertEqual(row.actions[1].kind, .copyText)
        XCTAssertEqual(row.actions[1].value, .text("https://example.com"))
        XCTAssertEqual(row.actions[2].value, .text("673"))
        XCTAssertEqual(row.actions[7].title, "Unpin")
        XCTAssertEqual(row.actions[9].kind, .openURL)
        XCTAssertEqual(row.actions[9].value, .text("https://linkwarden.myleshenp.dev/links/673"))

        let query = queryItems(log.entries[0].url)
        XCTAssertEqual(query["sort"], "0")
        XCTAssertNil(query["searchQueryString"])
        XCTAssertNil(query["collectionId"])
        XCTAssertNil(query["tagId"])
    }

    func testURLQueryShowsPrefilledNewBookmarkRow() async throws {
        let (client, _) = makeClient() { _ in
            (searchResponse([]), 200)
        }
        let provider = LinkwardenProvider(kind: .links, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: "https://example.com/a"))

        XCTAssertEqual(items.first?.id, "new-bookmark")
        XCTAssertEqual(items.first?.actions.first?.id, "new-bookmark")
        XCTAssertEqual(items.first?.actions.first?.value, .text("https://example.com/a"))
        XCTAssertTrue(items.contains { $0.title.contains("No bookmarks match") })
    }

    func testEditTitleFetchesFreshLinkAndSendsFullPayload() async throws {
        let (client, log) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(
                    id: 673,
                    name: "Example",
                    url: "https://example.com",
                    description: "Desc",
                    collectionId: 7,
                    collectionName: "Inbox",
                    ownerId: 1,
                    tags: [(4, "swift"), (5, "ios")],
                    pinnedBy: []
                )), 200)
            case ("PUT", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, name: "New Title")), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let bridge = MockLinkwardenBridge(answers: ["New Title"])
        let provider = LinkwardenProvider(kind: .links, client: client, bridge: bridge)
        try await provider.activate(
            item(id: "link:673", title: "Example", providerID: "lw"),
            action: customAction("edit-title", "673")
        )

        let entries = log.entries
        XCTAssertEqual(entries.map(\.method), ["GET", "PUT"])
        XCTAssertEqual(entries[0].url?.path, "/api/v1/links/673")
        XCTAssertEqual(entries[1].url?.path, "/api/v1/links/673")
        XCTAssertEqual(entries[1].headers["Content-Type"], "application/json")
        let body = try jsonObject(entries[1])
        XCTAssertEqual(body["id"] as? Int, 673)
        XCTAssertEqual(body["name"] as? String, "New Title")
        XCTAssertEqual(body["url"] as? String, "https://example.com")
        XCTAssertEqual(body["description"] as? String, "Desc")
        let collection = try XCTUnwrap(body["collection"] as? [String: Any])
        XCTAssertEqual(collection["id"] as? Int, 7)
        XCTAssertEqual(collection["ownerId"] as? Int, 1)
        let tags = try XCTUnwrap(body["tags"] as? [[String: Any]])
        XCTAssertEqual(tags.compactMap { $0["name"] as? String }, ["swift", "ios"])
        let pinned = try XCTUnwrap(body["pinnedBy"] as? [[String: Any]])
        XCTAssertTrue(pinned.isEmpty)
        XCTAssertEqual(entries[1].method, "PUT")

        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.first?.placeholder, "Example")
        let notes = await bridge.notifications
        XCTAssertTrue(notes.contains { $0.contains("Updated") })
    }

    func testEditTagsReplacesFullSetAndBlankClears() async throws {
        let (client, log) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(
                    id: 673,
                    name: "Example",
                    tags: [(4, "swift"), (5, "ios")],
                    pinnedBy: []
                )), 200)
            case ("PUT", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, name: "Example")), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let bridge = MockLinkwardenBridge(answers: ["swift, Kotlin, swift", ""])
        let provider = LinkwardenProvider(kind: .links, client: client, bridge: bridge)
        let row = item(id: "link:673", title: "Example", providerID: "lw")
        try await provider.activate(row, action: customAction("edit-tags", "673"))
        try await provider.activate(row, action: customAction("edit-tags", "673"))

        let entries = log.entries
        XCTAssertEqual(entries.map(\.method), ["GET", "PUT", "GET", "PUT"])
        let firstBody = try jsonObject(entries[1])
        let firstTags = try XCTUnwrap(firstBody["tags"] as? [[String: Any]])
        XCTAssertEqual(firstTags.compactMap { $0["name"] as? String }, ["swift", "Kotlin"])
        XCTAssertEqual(firstBody["name"] as? String, "Example")
        XCTAssertEqual(firstBody["description"] as? String, "Desc")
        let secondBody = try jsonObject(entries[3])
        let secondTags = try XCTUnwrap(secondBody["tags"] as? [[String: Any]])
        XCTAssertTrue(secondTags.isEmpty)
        XCTAssertNotNil(secondBody["pinnedBy"])
        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.first?.placeholder, "swift, ios")
    }

    func testPinnedEditPreservesPinAndUnpinnedEditSkipsUserLookup() async throws {

        // Unpinned: no /users/me lookup, pinnedBy stays empty.
        let (unpinnedClient, unpinnedLog) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [])), 200)
            case ("PUT", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, description: "New desc")), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let unpinnedBridge = MockLinkwardenBridge(answers: ["New desc"])
        let unpinnedProvider = LinkwardenProvider(
            kind: .links,
            client: unpinnedClient,
            bridge: unpinnedBridge
        )
        try await unpinnedProvider.activate(
            item(id: "link:673", title: "Example", providerID: "lw"),
            action: customAction("edit-description", "673")
        )
        XCTAssertEqual(unpinnedLog.entries.map(\.method), ["GET", "PUT"])
        XCTAssertEqual(unpinnedLog.entries.map { $0.url?.path }, ["/api/v1/links/673", "/api/v1/links/673"])
        let unpinnedBody = try jsonObject(unpinnedLog.entries[1])
        XCTAssertEqual(unpinnedBody["description"] as? String, "New desc")
        let unpinnedPins = try XCTUnwrap(unpinnedBody["pinnedBy"] as? [[String: Any]])
        XCTAssertTrue(unpinnedPins.isEmpty)

        // Pinned: resolves current user and keeps the pin.
        let (pinnedClient, pinnedLog) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [1])), 200)
            case ("GET", "/api/v1/users/me"):
                return (jsonData(["response": ["id": 1]]), 200)
            case ("PUT", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, description: "Pinned edit")), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let pinnedBridge = MockLinkwardenBridge(answers: ["Pinned edit"])
        let pinnedProvider = LinkwardenProvider(kind: .links, client: pinnedClient, bridge: pinnedBridge)
        try await pinnedProvider.activate(
            item(id: "link:673", title: "Example", providerID: "lw"),
            action: customAction("edit-description", "673")
        )
        XCTAssertEqual(pinnedLog.entries.map(\.method), ["GET", "GET", "PUT"])
        XCTAssertEqual(pinnedLog.entries[1].url?.path, "/api/v1/users/me")
        let pinnedBody = try jsonObject(pinnedLog.entries[2])
        let pinnedPins = try XCTUnwrap(pinnedBody["pinnedBy"] as? [[String: Any]])
        XCTAssertEqual(pinnedPins.compactMap { $0["id"] as? Int }, [1])
        XCTAssertEqual(pinnedBody["description"] as? String, "Pinned edit")
    }

    func testPinTogglePayloads() async throws {

        // Unpinned -> pinned: current user is sent in pinnedBy.
        let (unpinnedClient, unpinnedLog) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [])), 200)
            case ("GET", "/api/v1/users/me"):
                return (jsonData(["response": ["id": 1]]), 200)
            case ("PUT", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [1])), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let pinBridge = MockLinkwardenBridge()
        let pinProvider = LinkwardenProvider(kind: .links, client: unpinnedClient, bridge: pinBridge)
        try await pinProvider.activate(
            item(id: "link:673", title: "Example", providerID: "lw"),
            action: customAction("toggle-pin", "673")
        )
        XCTAssertEqual(unpinnedLog.entries.map(\.method), ["GET", "GET", "PUT"])
        XCTAssertEqual(unpinnedLog.entries.map { $0.url?.path }, [
            "/api/v1/links/673", "/api/v1/users/me", "/api/v1/links/673",
        ])
        let pinBody = try jsonObject(unpinnedLog.entries[2])
        let pinPins = try XCTUnwrap(pinBody["pinnedBy"] as? [[String: Any]])
        XCTAssertEqual(pinPins.compactMap { $0["id"] as? Int }, [1])
        let pinNotes = await pinBridge.notifications
        XCTAssertTrue(pinNotes.contains { $0.contains("Pinned") })

        // Pinned -> unpinned: no user lookup, pinnedBy is empty.
        let (pinnedClient, pinnedLog) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [1])), 200)
            case ("PUT", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [])), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let unpinBridge = MockLinkwardenBridge()
        let unpinProvider = LinkwardenProvider(kind: .links, client: pinnedClient, bridge: unpinBridge)
        try await unpinProvider.activate(
            item(id: "link:673", title: "Example", providerID: "lw"),
            action: customAction("toggle-pin", "673")
        )
        XCTAssertEqual(pinnedLog.entries.map(\.method), ["GET", "PUT"])
        let unpinBody = try jsonObject(pinnedLog.entries[1])
        let unpinPins = try XCTUnwrap(unpinBody["pinnedBy"] as? [[String: Any]])
        XCTAssertTrue(unpinPins.isEmpty)
        let unpinNotes = await unpinBridge.notifications
        XCTAssertTrue(unpinNotes.contains { $0.contains("Unpinned") })

        // Pinned edit + failed user lookup: no PUT, error is surfaced.
        let (failClient, failLog) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/links/673"):
                return (linkResponse(linkObject(id: 673, pinnedBy: [1])), 200)
            case ("GET", "/api/v1/users/me"):
                return (jsonData(["response": "user lookup failed"]), 500)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let failBridge = MockLinkwardenBridge(answers: ["New desc"])
        let failProvider = LinkwardenProvider(kind: .links, client: failClient, bridge: failBridge)
        try await failProvider.activate(
            item(id: "link:673", title: "Example", providerID: "lw"),
            action: customAction("edit-description", "673")
        )
        XCTAssertEqual(failLog.entries.map(\.method), ["GET", "GET"])
        XCTAssertEqual(failLog.entries.map { $0.url?.path }, ["/api/v1/links/673", "/api/v1/users/me"])
        let failNotes = await failBridge.notifications
        XCTAssertTrue(failNotes.contains { $0.contains("user lookup failed") })
    }

    func testCreateBookmarkFlowWithExistingCollection() async throws {
        let (client, log) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/collections"):
                return (jsonData(["response": [collectionObject(id: 7, name: "Inbox")]]), 200)
            case ("POST", "/api/v1/links"):
                return (linkResponse(linkObject(id: 800, name: "My Bookmark")), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let bridge = MockLinkwardenBridge(answers: [
            "https://bookmark.test/page",
            "My Bookmark",
            "inbox",
            "swift, ios",
            "A description",
        ])
        let provider = LinkwardenProvider(kind: .links, client: client, bridge: bridge)
        try await provider.activate(
            item(id: "new-bookmark", title: "New Bookmark…", providerID: "lw"),
            action: customAction("new-bookmark", "")
        )

        let entries = log.entries
        XCTAssertEqual(entries.map(\.method), ["GET", "POST"])
        XCTAssertEqual(entries[0].url?.path, "/api/v1/collections")
        XCTAssertEqual(entries[1].url?.path, "/api/v1/links")
        let body = try jsonObject(entries[1])
        XCTAssertEqual(body["url"] as? String, "https://bookmark.test/page")
        XCTAssertEqual(body["name"] as? String, "My Bookmark")
        XCTAssertEqual(body["description"] as? String, "A description")
        let collection = try XCTUnwrap(body["collection"] as? [String: Any])
        XCTAssertEqual(collection["id"] as? Int, 7)
        XCTAssertNil(collection["name"])
        let tags = try XCTUnwrap(body["tags"] as? [[String: Any]])
        XCTAssertEqual(tags.compactMap { $0["name"] as? String }, ["swift", "ios"])

        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.count, 5)
        XCTAssertTrue(prompts[0].title.contains("URL"))
        XCTAssertTrue(prompts[1].title.contains("Title"))
        XCTAssertTrue(prompts[2].title.contains("Collection"))
        XCTAssertTrue(prompts[3].title.contains("Tags"))
        XCTAssertTrue(prompts[4].title.contains("Description"))
        let notes = await bridge.notifications
        XCTAssertEqual(notes.last, "Added bookmark")
    }

    func testCreateBookmarkPrefillNewCollectionAndBlankFields() async throws {
        let (client, log) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/collections"):
                return (jsonData(["response": [collectionObject(id: 7, name: "Inbox")]]), 200)
            case ("POST", "/api/v1/links"):
                return (linkResponse(linkObject(id: 801, url: "https://prefill.test/x")), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let bridge = MockLinkwardenBridge(answers: [
            "   ",
            "Brand New",
            "  ",
            "  ",
        ])
        let provider = LinkwardenProvider(kind: .links, client: client, bridge: bridge)
        try await provider.activate(
            item(id: "new-bookmark", title: "New Bookmark…", providerID: "lw"),
            action: customAction("new-bookmark", "https://prefill.test/x")
        )

        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.count, 4)
        XCTAssertTrue(prompts[0].title.contains("Title"))
        let entries = log.entries
        XCTAssertEqual(entries.map(\.method), ["GET", "POST"])
        let body = try jsonObject(entries[1])
        XCTAssertEqual(body["url"] as? String, "https://prefill.test/x")
        XCTAssertNil(body["name"])
        XCTAssertNil(body["description"])
        XCTAssertNil(body["tags"])
        let collection = try XCTUnwrap(body["collection"] as? [String: Any])
        XCTAssertEqual(collection["name"] as? String, "Brand New")
        XCTAssertNil(collection["id"])
    }

    func testCreateBookmarkRejectsInvalidURLAndCancellation() async throws {
        let (client, log) = makeClient() { _ in
            (jsonData(["response": []]), 200)
        }

        let invalidBridge = MockLinkwardenBridge(answers: ["not a url"])
        let invalidProvider = LinkwardenProvider(kind: .links, client: client, bridge: invalidBridge)
        try await invalidProvider.activate(
            item(id: "new-bookmark", title: "New Bookmark…", providerID: "lw"),
            action: customAction("new-bookmark", "")
        )
        XCTAssertTrue(log.entries.isEmpty)
        let invalidNotes = await invalidBridge.notifications
        XCTAssertTrue(invalidNotes.contains { $0.contains("valid http(s) URL") })

        let cancelBridge = MockLinkwardenBridge(answers: ["https://ok.test", nil])
        let cancelProvider = LinkwardenProvider(kind: .links, client: client, bridge: cancelBridge)
        try await cancelProvider.activate(
            item(id: "new-bookmark", title: "New Bookmark…", providerID: "lw"),
            action: customAction("new-bookmark", "")
        )
        XCTAssertTrue(log.entries.isEmpty)
        let cancelPrompts = await cancelBridge.prompts
        XCTAssertEqual(cancelPrompts.count, 2)

        let longTag = String(repeating: "a", count: 51)
        let longBridge = MockLinkwardenBridge(answers: ["https://ok.test", "Title", "", longTag])
        let longProvider = LinkwardenProvider(kind: .links, client: client, bridge: longBridge)
        try await longProvider.activate(
            item(id: "new-bookmark", title: "New Bookmark…", providerID: "lw"),
            action: customAction("new-bookmark", "")
        )
        XCTAssertTrue(log.entries.isEmpty)
        let longNotes = await longBridge.notifications
        XCTAssertTrue(longNotes.contains { $0.contains("50") })
        let longPrompts = await longBridge.prompts
        XCTAssertEqual(longPrompts.count, 4)
    }

    func testDeleteBookmarkConfirmationAndArchive() async throws {
        let (client, log) = makeClient() { request in
            if request.httpMethod == "PUT", request.url?.path == "/api/v1/links/673/archive" {
                return (Data(), 204)
            }
            if request.httpMethod == "DELETE", request.url?.path == "/api/v1/links/673" {
                return (Data(), 204)
            }
            return (Data("{}".utf8), 500)
        }
        let row = item(id: "link:673", title: "Example", providerID: "lw")

        let cancelProvider = LinkwardenProvider(
            kind: .links,
            client: client,
            bridge: MockLinkwardenBridge(answers: [nil])
        )
        try await cancelProvider.activate(row, action: customAction("delete-link", "673"))
        XCTAssertTrue(log.entries.isEmpty)

        let falseProvider = LinkwardenProvider(
            kind: .links,
            client: client,
            bridge: MockLinkwardenBridge(answers: ["no"])
        )
        try await falseProvider.activate(row, action: customAction("delete-link", "673"))
        XCTAssertTrue(log.entries.isEmpty)

        let deleteBridge = MockLinkwardenBridge(answers: ["true"])
        let deleteProvider = LinkwardenProvider(kind: .links, client: client, bridge: deleteBridge)
        try await deleteProvider.activate(row, action: customAction("delete-link", "673"))
        XCTAssertEqual(log.entries.last?.method, "DELETE")
        XCTAssertEqual(log.entries.last?.url?.path, "/api/v1/links/673")
        XCTAssertNil(log.entries.last?.body)
        let deletePrompts = await deleteBridge.prompts
        XCTAssertEqual(deletePrompts.first?.kind, .confirm)
        XCTAssertEqual(deletePrompts.first?.title, "Delete bookmark “Example”?")
        XCTAssertEqual(deletePrompts.first?.placeholder, "This cannot be undone.")
        let deleteNotes = await deleteBridge.notifications
        XCTAssertTrue(deleteNotes.contains { $0.contains("Deleted") })

        let archiveBridge = MockLinkwardenBridge()
        let archiveProvider = LinkwardenProvider(kind: .links, client: client, bridge: archiveBridge)
        try await archiveProvider.activate(row, action: customAction("archive", "673"))
        let archive = log.entries.last
        XCTAssertEqual(archive?.method, "PUT")
        XCTAssertEqual(archive?.url?.path, "/api/v1/links/673/archive")
        XCTAssertNil(archive?.body)
        XCTAssertNil(archive?.headers["Content-Type"])
        let archiveNotes = await archiveBridge.notifications
        XCTAssertTrue(archiveNotes.contains { $0.contains("Archived") })
    }

    // MARK: - Collections

    func testEmptyCollectionSearchRowsAndActions() async throws {
        let (client, _) = makeClient() { request in
            if request.url?.path == "/api/v1/collections" {
                return (jsonData([
                    "response": [
                        collectionObject(id: 12, name: "Work", description: "Team stuff", links: 3),
                        collectionObject(id: 13, name: "Personal", description: "", links: 1),
                    ],
                ]), 200)
            }
            return (Data("{}".utf8), 404)
        }
        let provider = LinkwardenProvider(kind: .collections, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: ""))

        XCTAssertEqual(items.map(\.id), ["new-collection", "collection:12", "collection:13"])
        XCTAssertEqual(items[1].title, "Work")
        XCTAssertTrue(items[1].subtitle?.contains("3 link(s)") == true)
        XCTAssertTrue(items[1].subtitle?.contains("Team stuff") == true)
        XCTAssertEqual(items[1].icon, .symbol("folder"))
        XCTAssertEqual(items[1].group, "Collections")
        XCTAssertEqual(items[2].subtitle, "1 link(s)")
        let actions = items[1].actions
        XCTAssertEqual(actions.map(\.id), [
            "open-collection", "rename-collection", "edit-collection-description", "delete-collection",
        ])
        XCTAssertEqual(actions.map(\.title), [
            "Open in Linkwarden", "Rename…", "Edit Description…", "Delete Collection…",
        ])
        XCTAssertEqual(actions[0].kind, .openURL)
        XCTAssertEqual(actions[0].value, .text("https://linkwarden.myleshenp.dev/collections/12"))
        XCTAssertEqual(actions[1].value, .text("12"))

        let (emptyClient, _) = makeClient() { _ in
            (jsonData(["response": []]), 200)
        }
        let emptyProvider = LinkwardenProvider(
            kind: .collections,
            client: emptyClient,
            bridge: MockLinkwardenBridge()
        )
        let emptyItems = try await emptyProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(emptyItems.map(\.id), ["new-collection"])
    }

    func testCollectionRenamePreservesMembersAndUnchangedIsNoOp() async throws {
        let (client, log) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/collections/12"):
                return (jsonData([
                    "response": collectionObject(
                        id: 12,
                        name: "Work",
                        description: "Team",
                        color: "#ff0000",
                        parentId: 5,
                        isPublic: true,
                        ownerId: 1,
                        members: [
                            ["userId": 1, "canCreate": true, "canUpdate": true, "canDelete": true],
                            ["userId": 2, "canCreate": false, "canUpdate": true, "canDelete": false],
                        ],
                        links: 3
                    ),
                ]), 200)
            case ("PUT", "/api/v1/collections/12"):
                return (jsonData([
                    "response": collectionObject(id: 12, name: "Renamed", description: "Team", parentId: 5),
                ]), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }
        let bridge = MockLinkwardenBridge(answers: ["Renamed"])
        let provider = LinkwardenProvider(kind: .collections, client: client, bridge: bridge)
        let row = item(id: "collection:12", title: "Work", providerID: "lwc")
        try await provider.activate(row, action: customAction("rename-collection", "12"))

        XCTAssertEqual(log.entries.map(\.method), ["GET", "PUT"])
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/collections/12")
        XCTAssertEqual(log.entries[1].url?.path, "/api/v1/collections/12")
        let body = try jsonObject(log.entries[1])
        XCTAssertEqual(body["id"] as? Int, 12)
        XCTAssertEqual(body["name"] as? String, "Renamed")
        XCTAssertEqual(body["description"] as? String, "Team")
        XCTAssertEqual(body["color"] as? String, "#ff0000")
        XCTAssertEqual(body["isPublic"] as? Bool, true)
        XCTAssertEqual(body["parentId"] as? Int, 5)
        let members = try XCTUnwrap(body["members"] as? [[String: Any]])
        XCTAssertEqual(members.count, 2)
        XCTAssertEqual(members[0]["userId"] as? Int, 1)
        XCTAssertEqual(members[0]["canCreate"] as? Bool, true)
        XCTAssertEqual(members[0]["canUpdate"] as? Bool, true)
        XCTAssertEqual(members[0]["canDelete"] as? Bool, true)
        XCTAssertEqual(members[1]["userId"] as? Int, 2)
        XCTAssertEqual(members[1]["canCreate"] as? Bool, false)
        XCTAssertEqual(members[1]["canUpdate"] as? Bool, true)
        XCTAssertEqual(members[1]["canDelete"] as? Bool, false)

        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.first?.placeholder, "Work")
        let notes = await bridge.notifications
        XCTAssertTrue(notes.contains { $0.contains("Renamed") })

        let before = log.entries.count
        let noopBridge = MockLinkwardenBridge(answers: ["Work"])
        let noopProvider = LinkwardenProvider(kind: .collections, client: client, bridge: noopBridge)
        try await noopProvider.activate(row, action: customAction("rename-collection", "12"))
        XCTAssertEqual(log.entries.count, before)
        let noopNotes = await noopBridge.notifications
        XCTAssertEqual(noopNotes, ["Name unchanged"])
    }

    func testCollectionCreateAndEditDescription() async throws {

        let (client, log) = makeClient() { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/v1/collections"):
                return (jsonData(["response": collectionObject(id: 20, name: "Reading")]), 200)
            case ("GET", "/api/v1/collections/12"):
                return (jsonData([
                    "response": collectionObject(
                        id: 12,
                        name: "Work",
                        description: "Old",
                        color: "#ff0000",
                        parentId: 5,
                        isPublic: true,
                        ownerId: 1,
                        members: [
                            ["userId": 1, "canCreate": true, "canUpdate": true, "canDelete": true],
                            ["userId": 2, "canCreate": false, "canUpdate": true, "canDelete": false],
                        ]
                    ),
                ]), 200)
            case ("PUT", "/api/v1/collections/12"):
                return (jsonData(["response": collectionObject(id: 12, name: "Work", description: "New")]), 200)
            default:
                return (jsonData(["response": "unexpected"]), 500)
            }
        }

        let createBridge = MockLinkwardenBridge(answers: ["Reading", "Books"])
        let provider = LinkwardenProvider(kind: .collections, client: client, bridge: createBridge)
        try await provider.activate(
            item(id: "new-collection", title: "New Collection…", providerID: "lwc"),
            action: customAction("new-collection", "")
        )
        XCTAssertEqual(log.entries.last?.method, "POST")
        XCTAssertEqual(log.entries.last?.url?.path, "/api/v1/collections")
        let createBody = try jsonObject(try XCTUnwrap(log.entries.last))
        XCTAssertEqual(createBody["name"] as? String, "Reading")
        XCTAssertEqual(createBody["description"] as? String, "Books")
        let createPrompts = await createBridge.prompts
        XCTAssertEqual(createPrompts.count, 2)
        XCTAssertTrue(createPrompts[0].title.contains("Name"))
        XCTAssertTrue(createPrompts[1].title.contains("Description"))

        // Prefilled name skips the name prompt; blank description is omitted.
        let prefilledBridge = MockLinkwardenBridge(answers: [""])
        let prefilledProvider = LinkwardenProvider(kind: .collections, client: client, bridge: prefilledBridge)
        try await prefilledProvider.activate(
            item(id: "new-collection", title: "New Collection…", providerID: "lwc"),
            action: customAction("new-collection", "Reading")
        )
        let prefilledPrompts = await prefilledBridge.prompts
        XCTAssertEqual(prefilledPrompts.count, 1)
        XCTAssertTrue(prefilledPrompts[0].title.contains("Description"))
        let prefilledBody = try jsonObject(try XCTUnwrap(log.entries.last))
        XCTAssertEqual(prefilledBody["name"] as? String, "Reading")
        XCTAssertNil(prefilledBody["description"])

        // Edit description preserves everything else.
        let beforeEdit = log.entries.count
        let editBridge = MockLinkwardenBridge(answers: ["New description"])
        let editProvider = LinkwardenProvider(kind: .collections, client: client, bridge: editBridge)
        try await editProvider.activate(
            item(id: "collection:12", title: "Work", providerID: "lwc"),
            action: customAction("edit-collection-description", "12")
        )
        let editEntries = Array(log.entries[beforeEdit...])
        XCTAssertEqual(editEntries.map(\.method), ["GET", "PUT"])
        let editBody = try jsonObject(editEntries[1])
        XCTAssertEqual(editBody["name"] as? String, "Work")
        XCTAssertEqual(editBody["description"] as? String, "New description")
        XCTAssertEqual(editBody["color"] as? String, "#ff0000")
        XCTAssertEqual(editBody["parentId"] as? Int, 5)
        XCTAssertEqual(editBody["isPublic"] as? Bool, true)
        let editMembers = try XCTUnwrap(editBody["members"] as? [[String: Any]])
        XCTAssertEqual(editMembers.count, 2)
        XCTAssertEqual(editMembers[1]["userId"] as? Int, 2)
        XCTAssertEqual(editMembers[1]["canUpdate"] as? Bool, true)

        // Blank answer clears the description.
        let clearBridge = MockLinkwardenBridge(answers: ["   "])
        let clearProvider = LinkwardenProvider(kind: .collections, client: client, bridge: clearBridge)
        try await clearProvider.activate(
            item(id: "collection:12", title: "Work", providerID: "lwc"),
            action: customAction("edit-collection-description", "12")
        )
        let clearBody = try jsonObject(try XCTUnwrap(log.entries.last))
        XCTAssertEqual(clearBody["description"] as? String, "")
    }

    func testCollectionDeleteRequiresConfirmation() async throws {
        let (client, log) = makeClient() { request in
            if request.httpMethod == "DELETE", request.url?.path == "/api/v1/collections/12" {
                return (Data(), 204)
            }
            return (Data("{}".utf8), 500)
        }
        let row = item(id: "collection:12", title: "Work", providerID: "lwc")

        let cancelProvider = LinkwardenProvider(
            kind: .collections,
            client: client,
            bridge: MockLinkwardenBridge(answers: [nil])
        )
        try await cancelProvider.activate(row, action: customAction("delete-collection", "12"))
        XCTAssertTrue(log.entries.isEmpty)

        let confirmBridge = MockLinkwardenBridge(answers: ["true"])
        let confirmProvider = LinkwardenProvider(kind: .collections, client: client, bridge: confirmBridge)
        try await confirmProvider.activate(row, action: customAction("delete-collection", "12"))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].method, "DELETE")
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/collections/12")
        XCTAssertNil(log.entries[0].body)
        let prompts = await confirmBridge.prompts
        XCTAssertEqual(prompts.first?.kind, .confirm)
        XCTAssertEqual(prompts.first?.title, "Delete collection “Work”?")
        let placeholder = try XCTUnwrap(prompts.first?.placeholder)
        XCTAssertTrue(placeholder.contains("subcollections"))
        XCTAssertTrue(placeholder.contains("permanently"))
        XCTAssertTrue(placeholder.contains("bookmark"))
        let notes = await confirmBridge.notifications
        XCTAssertTrue(notes.contains { $0.contains("Deleted") })
    }

    func testCollectionQueryFiltersLocallyAndGroupsBookmarks() async throws {
        let (client, log) = makeClient() { request in
            switch request.url?.path {
            case "/api/v1/collections":
                return (jsonData([
                    "response": [
                        collectionObject(id: 12, name: "Work", description: "", links: 3),
                        collectionObject(id: 13, name: "Personal", description: "", links: 1),
                    ],
                ]), 200)
            case "/api/v1/search":
                let query = queryItems(request.url)
                if query["collectionId"] == "12" {
                    return (searchResponse([
                        linkObject(id: 100, name: "Work doc", url: "https://work.test/doc", description: "notes", tags: [(4, "swift")]),
                        linkObject(id: 101, name: "Unrelated", url: "https://other.test", description: "nothing", tags: [(5, "misc")]),
                        linkObject(id: 102, name: "Another", url: "https://work.test/other", description: "swift guide", tags: []),
                    ]), 200)
                }
                return (jsonData(["response": "unexpected"]), 500)
            default:
                return (Data("{}".utf8), 404)
            }
        }
        let provider = LinkwardenProvider(kind: .collections, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: "work"))

        XCTAssertEqual(items.map(\.id), ["link:100", "link:102"])
        XCTAssertEqual(items.map(\.group), ["Work", "Work"])
        let searchEntries = log.entries.filter { $0.url?.path == "/api/v1/search" }
        XCTAssertEqual(searchEntries.count, 1)
        let searchQuery = queryItems(searchEntries[0].url)
        XCTAssertEqual(searchQuery["collectionId"], "12")
        XCTAssertNil(searchQuery["searchQueryString"])
        XCTAssertEqual(searchQuery["sort"], "0")

        // Matched collection with no matching bookmarks returns an info row.
        let (emptyClient, _) = makeClient() { request in
            switch request.url?.path {
            case "/api/v1/collections":
                return (jsonData([
                    "response": [collectionObject(id: 12, name: "Work", description: "", links: 1)],
                ]), 200)
            case "/api/v1/search":
                return (searchResponse([
                    linkObject(id: 101, name: "Unrelated", url: "https://other.test", description: "nothing", tags: []),
                ]), 200)
            default:
                return (Data("{}".utf8), 404)
            }
        }
        let emptyProvider = LinkwardenProvider(
            kind: .collections,
            client: emptyClient,
            bridge: MockLinkwardenBridge()
        )
        let emptyItems = try await emptyProvider.search(SearchRequest(text: "work"))
        XCTAssertEqual(emptyItems.count, 1)
        XCTAssertEqual(emptyItems[0].title, "No bookmarks match “work”")
    }

    func testCollectionQueryNoMatchesOffersPrefilledNewCollection() async throws {
        let (client, log) = makeClient() { _ in
            (jsonData(["response": [collectionObject(id: 12, name: "Work")]]), 200)
        }
        let provider = LinkwardenProvider(kind: .collections, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: "zzz"))

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "No collections match “zzz”")
        XCTAssertEqual(items[1].id, "new-collection")
        XCTAssertEqual(items[1].actions.first?.id, "new-collection")
        XCTAssertEqual(items[1].actions.first?.value, .text("zzz"))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/collections")
    }

    // MARK: - Tags

    func testEmptyTagSearchRowsAndActions() async throws {
        let (client, log) = makeClient() { request in
            if request.url?.path == "/api/v1/tags" {
                return (jsonData([
                    "data": [
                        "tags": [
                            tagObject(id: 4, name: "swift", links: 2),
                            tagObject(id: 5, name: "ios", links: 1),
                        ],
                        "nextCursor": NSNull(),
                    ],
                ]), 200)
            }
            return (Data("{}".utf8), 404)
        }
        let provider = LinkwardenProvider(kind: .tags, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: ""))

        XCTAssertEqual(items.map(\.id), ["new-tag", "tag:4", "tag:5"])
        XCTAssertEqual(items[1].title, "swift")
        XCTAssertEqual(items[1].subtitle, "2 link(s)")
        XCTAssertEqual(items[1].icon, .symbol("tag"))
        XCTAssertEqual(items[1].group, "Tags")
        XCTAssertEqual(items[1].actions.map(\.id), ["rename-tag", "delete-tag"])
        XCTAssertEqual(items[1].actions.map(\.title), ["Rename…", "Delete Tag…"])
        XCTAssertEqual(items[1].actions[0].value, .text("4"))
        let query = queryItems(log.entries[0].url)
        XCTAssertEqual(query["sort"], "4")
        XCTAssertNil(query["cursor"])

        let (emptyClient, _) = makeClient() { _ in
            (jsonData(["tags": []]), 200)
        }
        let emptyProvider = LinkwardenProvider(kind: .tags, client: emptyClient, bridge: MockLinkwardenBridge())
        let emptyItems = try await emptyProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(emptyItems.map(\.id), ["new-tag"])
    }

    func testCreateTagFlowAndValidation() async throws {
        let (client, log) = makeClient() { request in
            if request.httpMethod == "POST", request.url?.path == "/api/v1/tags" {
                return (jsonData(["response": [tagObject(id: 9, name: "new")]]), 200)
            }
            return (Data("{}".utf8), 500)
        }
        let provider = LinkwardenProvider(kind: .tags, client: client, bridge: MockLinkwardenBridge(answers: ["new"]))
        let row = item(id: "new-tag", title: "New Tag…", providerID: "lwt")

        try await provider.activate(row, action: customAction("new-tag", ""))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].method, "POST")
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/tags")
        let body = try jsonObject(log.entries[0])
        let tags = try XCTUnwrap(body["tags"] as? [[String: Any]])
        XCTAssertEqual(tags.count, 1)
        XCTAssertEqual(tags[0]["label"] as? String, "new")

        // Prefilled value skips the name prompt.
        let prefillBridge = MockLinkwardenBridge()
        let prefillProvider = LinkwardenProvider(kind: .tags, client: client, bridge: prefillBridge)
        try await prefillProvider.activate(row, action: customAction("new-tag", "prefilled"))
        let prefillPrompts = await prefillBridge.prompts
        XCTAssertTrue(prefillPrompts.isEmpty)
        let prefillBody = try jsonObject(try XCTUnwrap(log.entries.last))
        let prefillTags = try XCTUnwrap(prefillBody["tags"] as? [[String: Any]])
        XCTAssertEqual(prefillTags[0]["label"] as? String, "prefilled")

        // Empty and too-long names are rejected before any request.
        let before = log.entries.count
        let emptyBridge = MockLinkwardenBridge(answers: ["   "])
        let emptyProvider = LinkwardenProvider(kind: .tags, client: client, bridge: emptyBridge)
        try await emptyProvider.activate(row, action: customAction("new-tag", ""))
        let emptyNotes = await emptyBridge.notifications
        XCTAssertTrue(emptyNotes.contains { $0.contains("empty") })

        let longName = String(repeating: "a", count: 51)
        let longBridge = MockLinkwardenBridge(answers: [longName])
        let longProvider = LinkwardenProvider(kind: .tags, client: client, bridge: longBridge)
        try await longProvider.activate(row, action: customAction("new-tag", ""))
        let longNotes = await longBridge.notifications
        XCTAssertTrue(longNotes.contains { $0.contains("50") })
        XCTAssertEqual(log.entries.count, before)
    }

    func testRenameTagFlowUnchangedValidationAndConflict() async throws {
        let (client, log) = makeClient() { request in
            if request.httpMethod == "PUT", request.url?.path == "/api/v1/tags/4" {
                let data = request.httpBody ?? Data()
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   object["name"] as? String == "dup" {
                    return (jsonData(["response": "Tag names should be unique."]), 400)
                }
                return (jsonData(["response": tagObject(id: 4, name: "renamed")]), 200)
            }
            return (Data("{}".utf8), 500)
        }
        let row = item(id: "tag:4", title: "swift", providerID: "lwt")

        let bridge = MockLinkwardenBridge(answers: ["renamed"])
        let provider = LinkwardenProvider(kind: .tags, client: client, bridge: bridge)
        try await provider.activate(row, action: customAction("rename-tag", "4"))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].method, "PUT")
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/tags/4")
        let body = try jsonObject(log.entries[0])
        XCTAssertEqual(body["name"] as? String, "renamed")
        let prompts = await bridge.prompts
        XCTAssertEqual(prompts.first?.placeholder, "swift")
        let notes = await bridge.notifications
        XCTAssertTrue(notes.contains { $0.contains("Renamed") })

        // Same name, empty, and too-long names make no request.
        let before = log.entries.count
        let sameBridge = MockLinkwardenBridge(answers: ["swift"])
        let sameProvider = LinkwardenProvider(kind: .tags, client: client, bridge: sameBridge)
        try await sameProvider.activate(row, action: customAction("rename-tag", "4"))
        let sameNotes = await sameBridge.notifications
        XCTAssertEqual(sameNotes, ["Name unchanged"])

        let emptyBridge = MockLinkwardenBridge(answers: ["   "])
        let emptyProvider = LinkwardenProvider(kind: .tags, client: client, bridge: emptyBridge)
        try await emptyProvider.activate(row, action: customAction("rename-tag", "4"))
        let emptyNotes = await emptyBridge.notifications
        XCTAssertTrue(emptyNotes.contains { $0.contains("empty") })

        let longBridge = MockLinkwardenBridge(answers: [String(repeating: "a", count: 51)])
        let longProvider = LinkwardenProvider(kind: .tags, client: client, bridge: longBridge)
        try await longProvider.activate(row, action: customAction("rename-tag", "4"))
        let longNotes = await longBridge.notifications
        XCTAssertTrue(longNotes.contains { $0.contains("50") })
        XCTAssertEqual(log.entries.count, before)

        // Server conflict is surfaced via notify and does not throw.
        let conflictBridge = MockLinkwardenBridge(answers: ["dup"])
        let conflictProvider = LinkwardenProvider(kind: .tags, client: client, bridge: conflictBridge)
        try await conflictProvider.activate(row, action: customAction("rename-tag", "4"))
        XCTAssertEqual(log.entries.count, before + 1)
        let conflictNotes = await conflictBridge.notifications
        XCTAssertTrue(conflictNotes.last?.contains("Tag names should be unique.") == true)
    }

    func testDeleteTagRequiresConfirmation() async throws {
        let (client, log) = makeClient() { request in
            if request.httpMethod == "DELETE", request.url?.path == "/api/v1/tags/4" {
                return (Data(), 204)
            }
            return (Data("{}".utf8), 500)
        }
        let row = item(id: "tag:4", title: "swift", providerID: "lwt")

        let cancelProvider = LinkwardenProvider(
            kind: .tags,
            client: client,
            bridge: MockLinkwardenBridge(answers: [nil])
        )
        try await cancelProvider.activate(row, action: customAction("delete-tag", "4"))
        XCTAssertTrue(log.entries.isEmpty)

        let noProvider = LinkwardenProvider(
            kind: .tags,
            client: client,
            bridge: MockLinkwardenBridge(answers: ["nope"])
        )
        try await noProvider.activate(row, action: customAction("delete-tag", "4"))
        XCTAssertTrue(log.entries.isEmpty)

        let confirmBridge = MockLinkwardenBridge(answers: ["true"])
        let confirmProvider = LinkwardenProvider(kind: .tags, client: client, bridge: confirmBridge)
        try await confirmProvider.activate(row, action: customAction("delete-tag", "4"))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].method, "DELETE")
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/tags/4")
        XCTAssertNil(log.entries[0].body)
        let prompts = await confirmBridge.prompts
        XCTAssertEqual(prompts.first?.kind, .confirm)
        XCTAssertEqual(prompts.first?.title, "Delete tag “swift”? It will be removed from all links.")
        let notes = await confirmBridge.notifications
        XCTAssertTrue(notes.contains { $0.contains("Deleted tag") })
    }

    func testTagQueryDedupesLinksAndGroupsByFirstTag() async throws {
        let (client, log) = makeClient() { request in
            switch request.url?.path {
            case "/api/v1/tags":
                return (jsonData([
                    "data": [
                        "tags": [
                            tagObject(id: 4, name: "swift", links: 2),
                            tagObject(id: 5, name: "swiftui", links: 2),
                            tagObject(id: 6, name: "other", links: 1),
                        ],
                        "nextCursor": NSNull(),
                    ],
                ]), 200)
            case "/api/v1/search":
                let query = queryItems(request.url)
                switch query["tagId"] {
                case "4":
                    return (searchResponse([
                        linkObject(id: 673, name: "Swift Book", url: "https://swift.test", description: "", tags: [(4, "swift")]),
                        linkObject(id: 674, name: "Other Swift", url: "https://other.test", description: "", tags: [(4, "swift")]),
                    ]), 200)
                case "5":
                    return (searchResponse([
                        linkObject(id: 673, name: "Swift Book", url: "https://swift.test", description: "", tags: [(5, "swiftui")]),
                        linkObject(id: 675, name: "SwiftUI Guide", url: "https://swiftui.test", description: "", tags: [(5, "swiftui")]),
                        linkObject(id: 676, name: "No Match", url: "https://none.test", description: "x", tags: []),
                    ]), 200)
                default:
                    return (jsonData(["response": "unexpected"]), 500)
                }
            default:
                return (Data("{}".utf8), 404)
            }
        }
        let provider = LinkwardenProvider(kind: .tags, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: "swift"))

        XCTAssertEqual(items.map(\.id), ["link:673", "link:674", "link:675"])
        XCTAssertEqual(items.map(\.group), ["swift", "swift", "swiftui"])
        let searchEntries = log.entries.filter { $0.url?.path == "/api/v1/search" }
        XCTAssertEqual(searchEntries.map { queryItems($0.url)["tagId"] }, ["4", "5"])
        for entry in searchEntries {
            let query = queryItems(entry.url)
            XCTAssertNil(query["searchQueryString"])
            XCTAssertEqual(query["sort"], "0")
        }
    }

    func testTagQueryNoMatchesOffersPrefilledNewTag() async throws {
        let (client, log) = makeClient() { _ in
            (jsonData(["data": ["tags": [tagObject(id: 4, name: "swift", links: 1)], "nextCursor": NSNull()]]), 200)
        }
        let provider = LinkwardenProvider(kind: .tags, client: client, bridge: MockLinkwardenBridge())
        let items = try await provider.search(SearchRequest(text: "zzz"))

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "No tags match “zzz”")
        XCTAssertEqual(items[1].id, "new-tag")
        XCTAssertEqual(items[1].actions.first?.id, "new-tag")
        XCTAssertEqual(items[1].actions.first?.value, .text("zzz"))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].url?.path, "/api/v1/tags")
    }
}
