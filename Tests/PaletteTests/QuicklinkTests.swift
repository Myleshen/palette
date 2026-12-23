import XCTest
@testable import PaletteCore
@testable import PaletteProviders

private actor QuicklinkBridge: HostBridge {
    private let clipboard: String?

    init(clipboard: String? = nil) {
        self.clipboard = clipboard
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}

    func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult? {
        clipboard.map { ClipboardReadResult(text: $0, base64: nil, concealed: false) }
    }
}

final class QuicklinkTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-quicklinks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Template expansion

    func testExpandPlaceholders() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        let expectedDate = formatter.string(from: date)
        let context = QuicklinkExpansion(
            clipboard: "a b&c",
            now: date,
            uuid: "UUID-123",
            home: "/Users/me",
            user: "me"
        )
        let template = "https://example.com/q?q={query}&first={argument 1}&clip={{clipboard}}&d={date}&u={{uuid}}&h={home}&user={user}"
        let expanded = QuicklinkTemplate.expand(template, arguments: "swift  ui", context: context)
        XCTAssertEqual(
            expanded,
            "https://example.com/q?q=swift%20ui&first=swift&clip=a%20b%26c&d=\(expectedDate)&u=UUID-123&h=%2FUsers%2Fme&user=me"
        )
    }

    func testArgumentAliasAndIndexedArguments() {
        let context = QuicklinkExpansion(clipboard: "", now: Date(timeIntervalSince1970: 0), uuid: "u", home: "/h", user: "u")
        XCTAssertEqual(
            QuicklinkTemplate.expand("https://example.com/?q={argument}", arguments: "a b", context: context),
            "https://example.com/?q=a%20b"
        )
        XCTAssertEqual(
            QuicklinkTemplate.expand("https://github.com/{argument 1}/{argument 2}", arguments: "owner repo", context: context),
            "https://github.com/owner/repo"
        )
        XCTAssertEqual(
            QuicklinkTemplate.expand("https://example.com/?a={argument 3}&b={argument 1}", arguments: "only", context: context),
            "https://example.com/?a=&b=only"
        )
        XCTAssertEqual(
            QuicklinkTemplate.expand("https://example.com/?q={{query}}", arguments: "x y", context: context),
            "https://example.com/?q=x%20y"
        )
    }

    func testPercentEncoding() {
        XCTAssertEqual(QuicklinkTemplate.encode("a&b=c/d?e#f"), "a%26b%3Dc%2Fd%3Fe%23f")
        XCTAssertEqual(QuicklinkTemplate.encode("café"), "caf%C3%A9")
        XCTAssertEqual(QuicklinkTemplate.encode("a b"), "a%20b")
        XCTAssertEqual(QuicklinkTemplate.encode("A-z_0.9~"), "A-z_0.9~")
        XCTAssertEqual(
            QuicklinkTemplate.expand("https://example.com/search?q={query}", arguments: "a&b=c/d?e"),
            "https://example.com/search?q=a%26b%3Dc%2Fd%3Fe"
        )
    }

    func testUnknownPlaceholderIsRejectedNotDropped() {
        XCTAssertNil(QuicklinkTemplate.expand("https://example.com/?q={bogus}", arguments: "x"))
        XCTAssertNotNil(QuicklinkTemplate.validationError(for: "https://example.com/?q={bogus}"))
        XCTAssertNil(QuicklinkTemplate.expand("https://example.com/?q={query", arguments: "x"))
    }

    func testAllowedAndRejectedTemplates() {
        let allowed = [
            "https://example.com/search?q={query}",
            "http://example.com/{argument 1}",
            "mailto:{query}",
            "https://example.com/?d={{date}}&c={clipboard}",
        ]
        for template in allowed {
            XCTAssertNil(QuicklinkTemplate.validationError(for: template), template)
        }
        let rejected = [
            "",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,hi",
            "ftp://example.com/?q={query}",
            "{query}://example.com",
            "https://exa mple.com",
            "https://example.com/a\tb",
            "https://example.com/?q={bogus}",
            "https:///no-host",
            "https://example.com/?q={query",
            "no-scheme",
        ]
        for template in rejected {
            XCTAssertNotNil(QuicklinkTemplate.validationError(for: template), template)
        }
    }

    func testNeedsArguments() {
        XCTAssertTrue(QuicklinkTemplate.needsArguments("https://example.com/?q={query}"))
        XCTAssertTrue(QuicklinkTemplate.needsArguments("https://example.com/{argument}"))
        XCTAssertTrue(QuicklinkTemplate.needsArguments("https://example.com/{argument 2}"))
        XCTAssertFalse(QuicklinkTemplate.needsArguments("https://example.com/static"))
        XCTAssertFalse(QuicklinkTemplate.needsArguments("https://example.com/?d={{date}}&c={{clipboard}}"))
    }

    // MARK: - Store

    func testStoreParsesValidRowsAndSkipsUnsafeOnes() throws {
        let file = directory.appendingPathComponent("quicklinks.toml")
        try """
        [[quicklink]]
        title = "GitHub Search"
        url = "https://github.com/search?q={query}"
        keyword = "gh"
        keywords = ["code", "repos"]

        [[quicklink]]
        title = "Static"
        url = "https://example.com"

        [[quicklink]]
        title = "Unsafe"
        url = "file:///etc/passwd"
        keyword = "bad"

        [[quicklink]]
        url = "https://example.com/no-title"
        """.write(to: file, atomically: true, encoding: .utf8)

        let links = try QuicklinkStore.load(from: file)
        XCTAssertEqual(links.map(\.title), ["GitHub Search", "Static"])
        XCTAssertEqual(links[0].url, "https://github.com/search?q={query}")
        XCTAssertEqual(links[0].keyword, "gh")
        XCTAssertEqual(links[0].keywords, ["code", "repos"])
        XCTAssertEqual(links[1].keyword, "")
    }

    func testMissingAndMalformedFiles() throws {
        let missing = directory.appendingPathComponent("missing.toml")
        XCTAssertTrue(try QuicklinkStore.load(from: missing).isEmpty)

        let malformed = directory.appendingPathComponent("malformed.toml")
        try "[[quicklink]\ntitle = \"Broken\"".write(to: malformed, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try QuicklinkStore.load(from: malformed)) { error in
            guard case QuicklinkStore.StoreError.malformed = error else {
                return XCTFail("expected a malformed-file error, got \(error)")
            }
        }
    }

    // MARK: - Provider

    private func writeLinks(_ body: String) throws -> URL {
        let file = directory.appendingPathComponent("quicklinks.toml")
        try body.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private let sampleTOML = """
    [[quicklink]]
    title = "GitHub Search"
    url = "https://github.com/search?q={query}"
    keyword = "gh"
    keywords = ["code", "repos"]

    [[quicklink]]
    title = "Static"
    url = "https://example.com/static"

    [[quicklink]]
    title = "Owner"
    url = "https://github.com/{argument 1}"
    keyword = "repo"
    """

    func testProviderListsBoundRowsAndSkipsEmptyGlobalQueries() async throws {
        let file = try writeLinks(sampleTOML)
        let provider = QuicklinkProvider(fileURL: file, bridge: QuicklinkBridge())
        XCTAssertEqual(provider.descriptor.id, "quicklink")
        XCTAssertEqual(provider.descriptor.trigger, "ql")
        XCTAssertTrue(provider.descriptor.isGlobal)

        let bound = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(bound.map(\.title), ["GitHub Search", "Static", "Owner"])
        let prompt = try XCTUnwrap(bound.first)
        XCTAssertEqual(prompt.actions.first?.id, "quicklink-prompt")
        XCTAssertEqual(prompt.actions.first?.kind, .custom)
        XCTAssertEqual(prompt.actions.first?.value.object?["template"], "https://github.com/search?q={query}")
        XCTAssertEqual(prompt.actions.first?.value.object?["title"], "GitHub Search")
        XCTAssertTrue(prompt.subtitle?.contains("/ql gh") == true)

        let staticRow = try XCTUnwrap(bound.first { $0.title == "Static" })
        XCTAssertEqual(staticRow.actions.first?.kind, .openURL)
        XCTAssertEqual(staticRow.actions.first?.value.text, "https://example.com/static")
        XCTAssertEqual(staticRow.actions.dropFirst().first?.kind, .copyText)

        let globalEmpty = try await provider.search(SearchRequest(text: "", isBound: false))
        XCTAssertTrue(globalEmpty.isEmpty)
    }

    func testProviderResolvesKeywordWithArgumentsBoundAndGlobal() async throws {
        let file = try writeLinks(sampleTOML)
        let provider = QuicklinkProvider(fileURL: file, bridge: QuicklinkBridge())

        let bound = try await provider.search(SearchRequest(text: "gh palette ui", isBound: true))
        XCTAssertEqual(bound.count, 1)
        XCTAssertEqual(bound[0].title, "GitHub Search: palette ui")
        XCTAssertEqual(bound[0].subtitle, "https://github.com/search?q=palette%20ui")
        XCTAssertEqual(bound[0].actions.first?.kind, .openURL)
        XCTAssertEqual(bound[0].actions.first?.value.text, "https://github.com/search?q=palette%20ui")

        let global = try await provider.search(SearchRequest(text: "gh palette ui", isBound: false))
        XCTAssertEqual(global.map(\.subtitle), ["https://github.com/search?q=palette%20ui"])

        let noArgs = try await provider.search(SearchRequest(text: "gh", isBound: true))
        XCTAssertEqual(noArgs.first?.actions.first?.id, "quicklink-prompt")

        let indexed = try await provider.search(SearchRequest(text: "repo Palette", isBound: true))
        XCTAssertEqual(indexed.first?.subtitle, "https://github.com/Palette")
        XCTAssertEqual(indexed.first?.title, "Owner: Palette")
    }

    func testProviderFiltersByTitleKeywordAndKeywords() async throws {
        let file = try writeLinks(sampleTOML)
        let provider = QuicklinkProvider(fileURL: file, bridge: QuicklinkBridge())

        let staticOnly = try await provider.search(SearchRequest(text: "static", isBound: true))
        XCTAssertEqual(staticOnly.map(\.title), ["Static"])

        let byKeyword = try await provider.search(SearchRequest(text: "code", isBound: true))
        XCTAssertEqual(byKeyword.map(\.title), ["GitHub Search"])
        XCTAssertEqual(byKeyword.first?.actions.first?.id, "quicklink-prompt")

        let missing = try await provider.search(SearchRequest(text: "nothing-matches-this", isBound: true))
        XCTAssertTrue(missing.isEmpty)
    }

    func testProviderExpandsClipboardPlaceholder() async throws {
        let file = try writeLinks("""
        [[quicklink]]
        title = "Clip"
        url = "https://example.com/?c={{clipboard}}"
        """)
        let provider = QuicklinkProvider(fileURL: file, bridge: QuicklinkBridge(clipboard: "hello world"))
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].subtitle, "https://example.com/?c=hello%20world")
    }

    func testProviderSetupRows() async throws {
        let missing = directory.appendingPathComponent("absent.toml")
        let emptyProvider = QuicklinkProvider(fileURL: missing, bridge: QuicklinkBridge())
        let bound = try await emptyProvider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(bound.first?.badge, "SETUP")
        XCTAssertEqual(bound.first?.title, "Add a quicklink")
        XCTAssertEqual(bound.first?.actions.first?.kind, .openPathWith)
        XCTAssertEqual(bound.first?.actions.first?.value.object?["path"], missing.path)
        let global = try await emptyProvider.search(SearchRequest(text: "", isBound: false))
        XCTAssertTrue(global.isEmpty)

        let invalidOnly = try writeLinks("""
        [[quicklink]]
        title = "Unsafe"
        url = "javascript:alert(1)"
        """)
        let invalidProvider = QuicklinkProvider(fileURL: invalidOnly, bridge: QuicklinkBridge())
        let setup = try await invalidProvider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(setup.first?.badge, "SETUP")

        let malformed = try writeLinks("[[quicklink]\ntitle = \"Broken\"")
        let brokenProvider = QuicklinkProvider(fileURL: malformed, bridge: QuicklinkBridge())
        let broken = try await brokenProvider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(broken.first?.badge, "SETUP")
        XCTAssertEqual(broken.first?.title, "Fix quicklinks.toml")
        XCTAssertTrue(broken.first?.subtitle?.contains("not valid TOML") == true)
    }

    func testExampleDocumentListsPlaceholders() {
        let example = QuicklinkProvider.example
        XCTAssertTrue(example.contains("[[quicklink]]"))
        XCTAssertTrue(example.contains("{query}"))
        XCTAssertTrue(example.contains("{argument 1}"))
        XCTAssertTrue(example.contains("{{clipboard}}"))
        XCTAssertTrue(example.contains("https://github.com/search?q={query}"))
    }
}
