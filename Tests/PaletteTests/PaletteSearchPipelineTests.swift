import XCTest
import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime
@testable import PaletteApp

final class PaletteSearchPipelineTests: XCTestCase {
    private final class StubProvider: PaletteProvider, @unchecked Sendable {
        let descriptor: ProviderDescriptor
        private let handler: @Sendable (SearchRequest) async throws -> [PaletteItem]

        init(
            id: String,
            name: String? = nil,
            trigger: String? = nil,
            handler: @escaping @Sendable (SearchRequest) async throws -> [PaletteItem]
        ) {
            self.descriptor = ProviderDescriptor(id: id, name: name ?? id, trigger: trigger, isGlobal: true)
            self.handler = handler
        }

        func search(_ request: SearchRequest) async throws -> [PaletteItem] {
            try await handler(request)
        }
    }

    private final class StubStreamingProvider: StreamingPaletteProvider, @unchecked Sendable {
        let descriptor: ProviderDescriptor
        private let snapshots: [[PaletteItem]]
        private let final: [PaletteItem]

        init(
            id: String,
            name: String? = nil,
            trigger: String? = nil,
            snapshots: [[PaletteItem]],
            final: [PaletteItem]
        ) {
            self.descriptor = ProviderDescriptor(id: id, name: name ?? id, trigger: trigger, isGlobal: true)
            self.snapshots = snapshots
            self.final = final
        }

        func searchStream(
            _ request: SearchRequest,
            onPartial: @escaping @Sendable ([PaletteItem]) -> Void
        ) async throws -> [PaletteItem] {
            for snapshot in snapshots { onPartial(snapshot) }
            return final
        }
    }

    private final class PipelineBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ value: Value) { self.value = value }

        func withLock<R>(_ body: (inout Value) -> R) -> R {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }

        var current: Value {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private static func makeItem(
        _ id: String,
        title: String? = nil,
        score: Double,
        provider: String = "test",
        actions: [PaletteAction] = []
    ) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title ?? id,
            score: score,
            actions: actions,
            providerID: provider
        )
    }

    private func makeStore() throws -> PaletteStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-pipeline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try PaletteStore(path: root.appendingPathComponent("store.sqlite").path)
    }

    // MARK: Plain ordering

    func testPlainQueryOrdersByScoreThenTitleAndLimitsAfterOrdering() async {
        let provider = StubProvider(id: "test", trigger: "test") { _ in
            [
                PaletteSearchPipelineTests.makeItem("b", title: "Beta", score: 100),
                PaletteSearchPipelineTests.makeItem("a", title: "Alpha", score: 100),
                PaletteSearchPipelineTests.makeItem("c", title: "Gamma", score: 500),
            ]
        }
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["test"])
        let all = await PaletteSearchPipeline.run(
            raw: "q",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(all.items.map(\.title), ["Gamma", "Alpha", "Beta"])
        XCTAssertEqual(all.parsed.providerID, nil)
        XCTAssertEqual(all.parsed.text, "q")
        XCTAssertEqual(all.parsedQuery, PaletteParsedQuery(scope: "global", text: "q"))

        let limited = await PaletteSearchPipeline.run(
            raw: "q",
            limit: 2,
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(limited.items.map(\.title), ["Gamma", "Alpha"])
    }

    // MARK: Frecency and learned

    func testFrecencyBoostReordersCloseScores() async throws {
        let store = try makeStore()
        let provider = StubProvider(id: "test", trigger: "test") { _ in
            [
                PaletteSearchPipelineTests.makeItem("a", title: "Alpha", score: 100),
                PaletteSearchPipelineTests.makeItem("b", title: "Beta", score: 99.5),
            ]
        }
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["test"])
        let withoutStore = await PaletteSearchPipeline.run(
            raw: "q",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(withoutStore.items.map(\.title), ["Alpha", "Beta"])

        for _ in 0..<20 {
            try await store.recordUse(stableID: "test:b", provider: "test")
        }
        let boosted = await PaletteSearchPipeline.run(
            raw: "q",
            registry: registry,
            configuration: PaletteConfig(),
            store: store
        )
        XCTAssertEqual(boosted.items.map(\.title), ["Beta", "Alpha"])
        XCTAssertGreaterThan(boosted.items[0].score, 99.5)
    }

    func testLearnedBoostAppliesOnlyToPlainLearnableQueries() async throws {
        let store = try makeStore()
        let provider = StubProvider(id: "test", trigger: "test") { _ in
            [
                PaletteSearchPipelineTests.makeItem("a", title: "Alpha", score: 100),
                PaletteSearchPipelineTests.makeItem("b", title: "Beta", score: 99.5),
            ]
        }
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["test"])
        let prefix = try XCTUnwrap(QueryMemory.learnablePrefix("git"))
        for _ in 0..<3 {
            try await store.recordLearnedChoice(
                prefixHash: QueryMemory.digest(prefix),
                itemKey: "test:b"
            )
        }
        let learned = await PaletteSearchPipeline.run(
            raw: "git",
            registry: registry,
            configuration: PaletteConfig(learningEnabled: true),
            store: store
        )
        XCTAssertEqual(learned.items.map(\.title), ["Beta", "Alpha"])

        let disabled = await PaletteSearchPipeline.run(
            raw: "git",
            registry: registry,
            configuration: PaletteConfig(learningEnabled: false),
            store: store
        )
        XCTAssertEqual(disabled.items.map(\.title), ["Alpha", "Beta"])

        var boundConfig = PaletteConfig(learningEnabled: true)
        boundConfig.webSearchEngines = []
        let bound = await PaletteSearchPipeline.run(
            raw: "/test git",
            registry: registry,
            configuration: boundConfig,
            store: store
        )
        XCTAssertEqual(bound.items.map(\.title), ["Alpha", "Beta"], "bound searches never learn")
        XCTAssertTrue(bound.parsed.isBound)
    }

    // MARK: Bound triggers

    func testBoundRequestQuerySynthesizesTriggerAndPreservesProviderOrder() async throws {
        let provider = StubProvider(id: "gh", name: "GitHub", trigger: "gh") { request in
            XCTAssertEqual(request.text, "pr")
            XCTAssertTrue(request.isBound)
            XCTAssertEqual(request.trigger, "gh")
            return [
                PaletteSearchPipelineTests.makeItem("low", title: "Low", score: 10, provider: "gh"),
                PaletteSearchPipelineTests.makeItem("high", title: "High", score: 20, provider: "gh"),
            ]
        }
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["gh"])
        let request = PaletteSearchRequest(query: "pr", bound: "/GH")
        let raw = try PaletteSearchPipeline.rawQuery(for: request, registry: registry)
        XCTAssertEqual(raw, "/gh pr")

        let result = await PaletteSearchPipeline.run(
            raw: raw,
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(result.items.map(\.title), ["Low", "High"], "bound results keep provider order")
        XCTAssertEqual(result.parsed.providerID, "gh")
        XCTAssertEqual(result.parsed.text, "pr")
        XCTAssertEqual(result.parsedQuery, PaletteParsedQuery(scope: "gh", text: "pr"))

        XCTAssertThrowsError(try PaletteSearchPipeline.rawQuery(
            for: PaletteSearchRequest(query: "pr", bound: "nope"),
            registry: registry
        )) { error in
            let rpc = error as? JSONRPCError
            XCTAssertEqual(rpc?.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    func testBoundEmptyQueryWithAppsScopeUsesAppList() async {
        let apps = StubProvider(id: "apps", name: "Applications") { _ in
            [
                PaletteSearchPipelineTests.makeItem("Zed", title: "Zed", score: 10, provider: "apps"),
                PaletteSearchPipelineTests.makeItem("Alpha", title: "Alpha", score: 5, provider: "apps"),
            ]
        }
        let registry = ProviderRegistry(providers: [apps], prefix: "/", global: ["apps"])
        let result = await PaletteSearchPipeline.run(
            raw: "/apps ",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(result.parsed.providerID, "apps")
        XCTAssertTrue(result.parsed.text.isEmpty)
        XCTAssertEqual(result.items.map(\.title), ["Alpha", "Zed"])
    }

    // MARK: Empty query and app sort

    func testEmptyQueryShowsPinsThenAppsWithAlphabeticalAndFrequentSort() async throws {
        let store = try makeStore()
        let apps = StubProvider(id: "apps", name: "Applications") { _ in
            [
                PaletteSearchPipelineTests.makeItem("Zed", title: "Zed", score: 10, provider: "apps"),
                PaletteSearchPipelineTests.makeItem("Alpha", title: "Alpha", score: 10, provider: "apps"),
                PaletteSearchPipelineTests.makeItem("PinnedApp", title: "PinnedApp", score: 0, provider: "apps"),
            ]
        }
        let unpin = PaletteAction(id: "unpin-item", title: "Unpin", kind: .custom, value: .text("unpin"))
        let pins = StubProvider(id: "pins", name: "Pinned") { _ in
            [
                PaletteSearchPipelineTests.makeItem("PinnedApp", title: "PinnedApp", score: 900, provider: "apps", actions: [unpin]),
                PaletteSearchPipelineTests.makeItem("note", title: "Note pin", score: 800, provider: "notes", actions: [unpin]),
            ]
        }
        let registry = ProviderRegistry(providers: [apps, pins], prefix: "/", global: ["apps", "pins"])

        let alphabetical = await PaletteSearchPipeline.run(
            raw: "",
            registry: registry,
            configuration: PaletteConfig(appSort: .alphabetical),
            store: store
        )
        XCTAssertEqual(
            alphabetical.items.map(\.title),
            ["PinnedApp", "Note pin", "Alpha", "Zed"],
            "pins lead, pinned app is removed from the app list, apps sort by title"
        )
        XCTAssertFalse(alphabetical.items.dropFirst(2).contains { $0.stableID == "apps:PinnedApp" })

        try await store.recordUse(stableID: "apps:Zed", provider: "apps")
        try await store.recordUse(stableID: "apps:Zed", provider: "apps")
        try await store.recordUse(stableID: "apps:Alpha", provider: "apps")
        let frequent = await PaletteSearchPipeline.run(
            raw: "",
            registry: registry,
            configuration: PaletteConfig(appSort: .frequent),
            store: store
        )
        XCTAssertEqual(
            frequent.items.map(\.title),
            ["PinnedApp", "Note pin", "Zed", "Alpha"]
        )
    }

    // MARK: Bang

    func testBangQueryUsesBangResolverAndHonoursLimit() async {
        var configuration = PaletteConfig()
        configuration.webSearchEngines = [
            WebSearchEngine(
                name: "Google",
                urlTemplate: "https://www.google.com/search?q={query}",
                keyword: "g"
            ),
        ]
        let provider = StubProvider(id: "test", trigger: "test") { _ in
            XCTFail("providers must not run for a bang query")
            return [PaletteSearchPipelineTests.makeItem("x", score: 1)]
        }
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["test"])
        let result = await PaletteSearchPipeline.run(
            raw: "!g swift",
            limit: 1,
            registry: registry,
            configuration: configuration
        )
        XCTAssertTrue(result.isBang)
        XCTAssertEqual(result.items.count, 1)
        let row = result.items[0]
        XCTAssertEqual(row.providerID, "bang")
        XCTAssertEqual(row.actions.first?.kind, .openURL)
        let url = row.actions.first?.value.object?["url"] ?? ""
        XCTAssertTrue(url.contains("swift"), "unexpected bang URL: \(url)")
        XCTAssertEqual(result.parsedQuery, PaletteParsedQuery(scope: "global", text: "!g swift"))
    }

    // MARK: Provider discovery

    func testProviderMatchesAppendsForPlainQueriesOnly() async {
        let gh = StubProvider(id: "gh", name: "GitHub", trigger: "gh") { _ in [] }
        let registry = ProviderRegistry(providers: [gh], prefix: "/", global: ["gh"])
        let plain = await PaletteSearchPipeline.run(
            raw: "github",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(plain.items.count, 1)
        let row = plain.items[0]
        XCTAssertEqual(row.providerID, "providers")
        XCTAssertEqual(row.title, "GitHub")
        XCTAssertEqual(row.subtitle, "/gh")
        XCTAssertEqual(row.badge, "PROVIDER")
        XCTAssertEqual(row.group, "Providers")
        XCTAssertEqual(row.actions.first?.id, "enter-provider")

        let bound = await PaletteSearchPipeline.run(
            raw: "/gh github",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertTrue(bound.items.isEmpty, "bound searches never show provider discovery rows")
    }

    // MARK: Partial merge

    func testMergePartialMatchesPanelBoundAndGlobalRules() {
        let boundExisting = [Self.makeItem("existing", title: "Existing", score: 1, provider: "gh")]
        let update = RegistryPartialUpdate(
            providerID: "gh",
            items: [
                Self.makeItem("low", title: "Low", score: 10, provider: "gh"),
                Self.makeItem("high", title: "High", score: 20, provider: "gh"),
            ]
        )
        XCTAssertEqual(
            PaletteSearchPipeline.mergePartial(existing: boundExisting, update: update, bound: true)
                .map(\.title),
            ["Low", "High"],
            "bound partials replace the list with the provider snapshot in provider order"
        )
        XCTAssertEqual(
            PaletteSearchPipeline.mergePartial(
                existing: boundExisting,
                update: RegistryPartialUpdate(providerID: "gh", items: []),
                bound: true
            ).map(\.title),
            ["Existing"],
            "empty bound snapshots keep the current rows"
        )

        let existing = [
            Self.makeItem("g1", title: "G1", score: 10, provider: "gh"),
            Self.makeItem("g2", title: "G2", score: 30, provider: "gh"),
            Self.makeItem("a1", title: "A1", score: 20, provider: "apps"),
        ]
        let merged = PaletteSearchPipeline.mergePartial(
            existing: existing,
            update: RegistryPartialUpdate(
                providerID: "gh",
                items: [
                    Self.makeItem("g3", title: "G3", score: 25, provider: "gh"),
                    Self.makeItem("g1", title: "G1", score: 10, provider: "gh"),
                ]
            ),
            bound: false
        )
        XCTAssertEqual(merged.map(\.title), ["G3", "A1", "G1"])
        XCTAssertEqual(
            merged.map(\.stableID),
            ["gh:g3", "apps:a1", "gh:g1"],
            "the previously selected stable id keeps its row across a global partial"
        )
        XCTAssertEqual(merged.firstIndex { $0.stableID == "gh:g1" }, 2)
    }

    func testPipelineForwardsStreamingPartialsAndReturnsFinalRows() async {
        let first = Self.makeItem("a", title: "A", score: 30, provider: "stream")
        let second = Self.makeItem("b", title: "B", score: 20, provider: "stream")
        let final = Self.makeItem("c", title: "C", score: 10, provider: "stream")
        let provider = StubStreamingProvider(
            id: "stream",
            trigger: "stream",
            snapshots: [[first], [first, second]],
            final: [first, second, final]
        )
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["stream"])
        let seen = PipelineBox<[[String]]>([])
        let result = await PaletteSearchPipeline.run(
            raw: "q",
            registry: registry,
            configuration: PaletteConfig(),
            onPartial: { update in
                seen.withLock { $0.append(update.items.map(\.title)) }
            }
        )
        XCTAssertEqual(seen.current, [["A"], ["A", "B"]])
        XCTAssertEqual(result.items.map(\.title), ["A", "B", "C"])
    }

    // MARK: Global merge and diagnostics

    func testGlobalMultiProviderMergeSortsAndDeduplicatesByStableID() async {
        let one = StubProvider(id: "one", name: "One", trigger: "one") { _ in
            [
                PaletteItem(id: "dup", title: "Dup low", score: 50, providerID: "shared"),
                PaletteItem(id: "x", title: "X", score: 90, providerID: "one"),
            ]
        }
        let two = StubProvider(id: "two", name: "Two", trigger: "two") { _ in
            [
                PaletteItem(id: "dup", title: "Dup high", score: 80, providerID: "shared"),
                PaletteItem(id: "y", title: "Y", score: 60, providerID: "two"),
            ]
        }
        let registry = ProviderRegistry(providers: [one, two], prefix: "/", global: ["one", "two"])
        let result = await PaletteSearchPipeline.run(
            raw: "q",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(result.items.map(\.title), ["X", "Dup high", "Y"])
        XCTAssertEqual(result.items.filter { $0.stableID == "shared:dup" }.count, 1)
    }

    func testDiagnosticsAndTimedOutProvidersAreReported() async {
        let bad = StubProvider(id: "bad", name: "Bad", trigger: "bad") { _ in
            throw ProviderError.failed("boom")
        }
        let registry = ProviderRegistry(providers: [bad], prefix: "/", global: ["bad"])
        let failed = await PaletteSearchPipeline.run(
            raw: "q",
            registry: registry,
            configuration: PaletteConfig()
        )
        XCTAssertTrue(failed.diagnostics.contains { $0.level == .warning && $0.message.contains("boom") })
        XCTAssertTrue(failed.statusMessage?.contains("boom") == true)

        let slow = StubProvider(id: "slow", name: "Slow", trigger: "slow") { _ in
            try await Task.sleep(nanoseconds: 250_000_000)
            return [PaletteSearchPipelineTests.makeItem("late", title: "Late", score: 1, provider: "slow")]
        }
        let slowRegistry = ProviderRegistry(
            providers: [slow],
            prefix: "/",
            global: ["slow"],
            globalDeadline: .milliseconds(20)
        )
        let timedOut = await PaletteSearchPipeline.run(
            raw: "q",
            registry: slowRegistry,
            configuration: PaletteConfig()
        )
        XCTAssertEqual(timedOut.timedOutProviders, ["slow"])
        XCTAssertNotNil(timedOut.slowHint)
    }
}
