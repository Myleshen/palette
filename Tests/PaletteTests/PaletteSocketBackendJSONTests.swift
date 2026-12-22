import XCTest
import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime
@testable import PaletteApp

final class PaletteSocketBackendJSONTests: XCTestCase {
    // MARK: Test helpers

    private final class SocketTestBox<Value>: @unchecked Sendable {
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

    private final class SocketTestProvider: PaletteProvider, @unchecked Sendable {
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

    private final class SocketTestStreamingProvider: StreamingPaletteProvider, @unchecked Sendable {
        let descriptor: ProviderDescriptor
        private let snapshots: [[PaletteItem]]
        private let final: [PaletteItem]
        private let delayAfterSnapshots: UInt64?

        init(
            id: String,
            name: String? = nil,
            trigger: String? = nil,
            snapshots: [[PaletteItem]],
            final: [PaletteItem],
            delayAfterSnapshots: UInt64? = nil
        ) {
            self.descriptor = ProviderDescriptor(id: id, name: name ?? id, trigger: trigger, isGlobal: true)
            self.snapshots = snapshots
            self.final = final
            self.delayAfterSnapshots = delayAfterSnapshots
        }

        func searchStream(
            _ request: SearchRequest,
            onPartial: @escaping @Sendable ([PaletteItem]) -> Void
        ) async throws -> [PaletteItem] {
            for snapshot in snapshots { onPartial(snapshot) }
            if let delayAfterSnapshots {
                try await Task.sleep(nanoseconds: delayAfterSnapshots)
            }
            return final
        }
    }

    private struct RecordedExecution: Sendable {
        var stableID: String
        var itemID: String
        var providerID: String
        var actionID: String
        var kind: ActionKind
        var value: ActionValue
    }

    private struct RecordedClipboardWrite: Sendable, Equatable {
        var text: String?
        var base64: String?
        var concealed: Bool
        var clearAfterMs: Int?
    }

    private func makeTempDirectory(_ label: String = "palette-backend") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeStore() throws -> PaletteStore {
        let root = try makeTempDirectory("palette-backend-store")
        return try PaletteStore(path: root.appendingPathComponent("store.sqlite").path)
    }

    private func makeRuntime(
        providers: [any PaletteProvider],
        prefix: String = "/",
        global: [String],
        configuration: PaletteConfig = PaletteConfig(),
        store: PaletteStore? = nil
    ) -> PaletteSearchRuntime {
        PaletteSearchRuntime(
            registry: ProviderRegistry(providers: providers, prefix: prefix, global: global),
            configuration: configuration,
            store: store
        )
    }

    private static func row(
        _ id: String,
        title: String? = nil,
        score: Double = 10,
        provider: String = "gh"
    ) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title ?? id,
            score: score,
            actions: [
                PaletteAction(id: "open", title: "Open", kind: .openURL, value: .text("https://example.com/\(id)")),
                PaletteAction(id: "copy-url", title: "Copy URL", kind: .copyText, value: .text("https://example.com/\(id)")),
            ],
            providerID: provider,
            providerName: "GitHub"
        )
    }

    private func executionDeps(
        runtime: PaletteSearchRuntime?,
        executed: SocketTestBox<[RecordedExecution]>,
        panelItems: @escaping @Sendable () async -> [PaletteItem] = { [] },
        panelActions: (@Sendable (PaletteItem) async -> [PaletteAction])? = nil,
        result: PaletteActionResult = PaletteActionResult(ok: true, message: "done")
    ) -> AppPaletteSocketDependencies {
        AppPaletteSocketDependencies(
            hostVersion: "3.0.0-test",
            searchRuntime: { runtime },
            panelItems: panelItems,
            panelActions: panelActions,
            executeAction: { item, action in
                executed.withLock {
                    $0.append(RecordedExecution(
                        stableID: item.stableID,
                        itemID: item.id,
                        providerID: item.providerID,
                        actionID: action.id,
                        kind: action.kind,
                        value: action.value
                    ))
                }
                return result
            }
        )
    }

    // MARK: Initialize

    func testInitializeReturnsProtocolVersionHostVersionAndCapabilities() async throws {
        let backend = AppPaletteSocketBackend(
            dependencies: AppPaletteSocketDependencies(hostVersion: "3.0.0-test")
        )
        let result = try await backend.initialize(client: .paletteCLI)
        XCTAssertEqual(result.protocolVersion, PaletteSocketProtocol.version)
        XCTAssertEqual(result.protocolVersion, 1)
        XCTAssertEqual(result.version, "3.0.0-test")
        XCTAssertEqual(
            result.capabilities,
            ["search", "watch", "action", "plugins", "clipboard", "theme"]
        )
        XCTAssertEqual(result.jsonValue["protocol"], .int(1))
        XCTAssertEqual(result.jsonValue["version"], .string("3.0.0-test"))
    }

    // MARK: Search

    func testSearchReturnsEncodedRowsInPanelOrderLimitAndCachesForAction() async throws {
        let provider = SocketTestProvider(id: "gh", name: "GitHub", trigger: "gh") { _ in
            [
                PaletteSocketBackendJSONTests.row("pr:7", title: "Lower", score: 10),
                PaletteSocketBackendJSONTests.row("pr:8", title: "Higher", score: 20),
            ]
        }
        let runtime = makeRuntime(providers: [provider], global: ["gh"])
        let executed = SocketTestBox<[RecordedExecution]>([])
        let backend = AppPaletteSocketBackend(
            dependencies: executionDeps(runtime: runtime, executed: executed)
        )

        let response = try await backend.search(PaletteSearchRequest(query: "pr", limit: 1))
        XCTAssertEqual(response.parsed, PaletteParsedQuery(scope: "global", text: "pr"))
        XCTAssertEqual(response.items.count, 1, "limit applies after ordering")
        let row = response.items[0]
        XCTAssertEqual(row["id"], .string("gh:pr:8"))
        XCTAssertEqual(row["providerID"], .string("gh"))
        XCTAssertEqual(row["providerName"], .string("GitHub"))
        XCTAssertEqual(row["title"], .string("Higher"))
        XCTAssertEqual(row["score"], .double(20))
        XCTAssertEqual(row["actions"]?.arrayValue?.count, 2)
        XCTAssertEqual(row["actions"]?[0]?["kind"], .string("open_url"))

        let actionResult = try await backend.action(item: .string("gh:pr:8"), action: nil)
        XCTAssertEqual(actionResult, PaletteActionResult(ok: true, message: "done"))
        XCTAssertEqual(executed.current.count, 1)
        XCTAssertEqual(executed.current.first?.stableID, "gh:pr:8")
        XCTAssertEqual(executed.current.first?.itemID, "pr:8")
        XCTAssertEqual(executed.current.first?.actionID, "open")

        // The row excluded by limit is not in the cache.
        let uncached = try await backend.action(item: .string("gh:pr:7"), action: nil)
        XCTAssertEqual(uncached.ok, false)
    }

    func testSearchBoundTriggerAndUnknownTriggerInvalidParams() async throws {
        let provider = SocketTestProvider(id: "gh", name: "GitHub", trigger: "gh") { request in
            XCTAssertEqual(request.text, "pr")
            return [
                PaletteSocketBackendJSONTests.row("low", title: "Low", score: 5),
                PaletteSocketBackendJSONTests.row("high", title: "High", score: 50),
            ]
        }
        let runtime = makeRuntime(providers: [provider], global: ["gh"])
        let backend = AppPaletteSocketBackend(dependencies: executionDeps(
            runtime: runtime,
            executed: SocketTestBox<[RecordedExecution]>([])
        ))
        let response = try await backend.search(PaletteSearchRequest(query: "pr", bound: "GH"))
        XCTAssertEqual(response.parsed, PaletteParsedQuery(scope: "gh", text: "pr"))
        XCTAssertEqual(
            response.items.compactMap { $0["title"]?.stringValue },
            ["Low", "High"],
            "bound rows keep provider order"
        )

        do {
            _ = try await backend.search(PaletteSearchRequest(query: "pr", bound: "unknown"))
            XCTFail("expected unknown trigger error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    // MARK: Watch

    func testWatchEmitsMergedPartialsThenFinalUpdate() async throws {
        let first = PaletteSocketBackendJSONTests.row("a", title: "A", score: 30, provider: "stream")
        let second = PaletteSocketBackendJSONTests.row("b", title: "B", score: 20, provider: "stream")
        let third = PaletteSocketBackendJSONTests.row("c", title: "C", score: 10, provider: "stream")
        let provider = SocketTestStreamingProvider(
            id: "stream",
            trigger: "stream",
            snapshots: [[first], [first, second]],
            final: [first, second, third]
        )
        let runtime = makeRuntime(providers: [provider], global: ["stream"])
        let backend = AppPaletteSocketBackend(dependencies: executionDeps(
            runtime: runtime,
            executed: SocketTestBox<[RecordedExecution]>([])
        ))
        let updates = SocketTestBox<[PaletteWatchUpdate]>([])
        try await backend.watch(PaletteSearchRequest(query: "find", limit: 2)) { update in
            updates.withLock { $0.append(update) }
        }
        let received = updates.current
        XCTAssertEqual(received.count, 3)
        XCTAssertEqual(received[0].partial, true)
        XCTAssertEqual(received[0].items.compactMap { $0["title"]?.stringValue }, ["A"])
        XCTAssertEqual(received[0].parsed, PaletteParsedQuery(scope: "global", text: "find"))
        XCTAssertEqual(received[1].partial, true)
        XCTAssertEqual(received[1].items.compactMap { $0["title"]?.stringValue }, ["A", "B"])
        XCTAssertEqual(received[2].partial, false)
        XCTAssertEqual(received[2].items.compactMap { $0["title"]?.stringValue }, ["A", "B"])
        XCTAssertEqual(received[2].parsed, PaletteParsedQuery(scope: "global", text: "find"))
        XCTAssertTrue(received.allSatisfy { $0.query == "find" })
    }

    func testWatchBoundUsesProviderOrderAndScope() async throws {
        let low = PaletteSocketBackendJSONTests.row("low", title: "Low", score: 5)
        let high = PaletteSocketBackendJSONTests.row("high", title: "High", score: 50)
        let provider = SocketTestStreamingProvider(
            id: "gh",
            trigger: "gh",
            snapshots: [[low, high]],
            final: [low, high]
        )
        let runtime = makeRuntime(providers: [provider], global: ["gh"])
        let backend = AppPaletteSocketBackend(dependencies: executionDeps(
            runtime: runtime,
            executed: SocketTestBox<[RecordedExecution]>([])
        ))
        let updates = SocketTestBox<[PaletteWatchUpdate]>([])
        try await backend.watch(PaletteSearchRequest(query: "pr", bound: "gh")) { update in
            updates.withLock { $0.append(update) }
        }
        let received = updates.current
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(received[0].items.compactMap { $0["title"]?.stringValue }, ["Low", "High"])
        XCTAssertEqual(received[1].partial, false)
        XCTAssertEqual(received[1].parsed, PaletteParsedQuery(scope: "gh", text: "pr"))
    }

    func testWatchCancellationThrowsAndDoesNotEmitFinal() async throws {
        let first = PaletteSocketBackendJSONTests.row("a", title: "A", score: 30, provider: "slow")
        let provider = SocketTestStreamingProvider(
            id: "slow",
            trigger: "slow",
            snapshots: [[first]],
            final: [first],
            delayAfterSnapshots: 200_000_000
        )
        let runtime = makeRuntime(providers: [provider], global: ["slow"])
        let backend = AppPaletteSocketBackend(dependencies: executionDeps(
            runtime: runtime,
            executed: SocketTestBox<[RecordedExecution]>([])
        ))
        let updates = SocketTestBox<[PaletteWatchUpdate]>([])
        let task = Task {
            do {
                try await backend.watch(PaletteSearchRequest(query: "slow")) { update in
                    updates.withLock { $0.append(update) }
                }
                return "finished"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "error: \(error)"
            }
        }
        let deadline = Date().addingTimeInterval(2)
        while updates.current.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(updates.current.count, 1, "partial should arrive before cancel")
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, "cancelled")
        let received = updates.current
        XCTAssertTrue(received.allSatisfy { $0.partial }, "cancel must not emit a final update")
        XCTAssertEqual(received.count, 1)
    }

    // MARK: Action

    func testActionResolvesRowObjectAndStableID() async throws {
        let item = PaletteSocketBackendJSONTests.row("pr:1", title: "PR one", score: 10)
        let provider = SocketTestProvider(id: "gh", name: "GitHub", trigger: "gh") { _ in [item] }
        let runtime = makeRuntime(providers: [provider], global: ["gh"])
        let executed = SocketTestBox<[RecordedExecution]>([])
        let backend = AppPaletteSocketBackend(
            dependencies: executionDeps(runtime: runtime, executed: executed)
        )

        _ = try await backend.search(PaletteSearchRequest(query: "pr"))
        let row = PaletteSocketRowCodec.encode(item)
        let byRow = try await backend.action(item: row, action: "copy-url")
        XCTAssertTrue(byRow.ok)
        XCTAssertEqual(executed.current.last?.stableID, "gh:pr:1")
        XCTAssertEqual(executed.current.last?.itemID, "pr:1")
        XCTAssertEqual(executed.current.last?.providerID, "gh")
        XCTAssertEqual(executed.current.last?.actionID, "copy-url")

        let byID = try await backend.action(item: .string("gh:pr:1"), action: nil)
        XCTAssertTrue(byID.ok)
        XCTAssertEqual(executed.current.last?.actionID, "open")
        XCTAssertEqual(executed.current.count, 2)

        // A minimal row without actions falls back to the cached item.
        let minimal = JSONValue.object(["id": .string("gh:pr:1"), "title": .string("partial")])
        let fallback = try await backend.action(item: minimal, action: "copy-url")
        XCTAssertTrue(fallback.ok)
        XCTAssertEqual(executed.current.last?.actionID, "copy-url")
        XCTAssertEqual(executed.current.last?.itemID, "pr:1")
    }

    func testActionFailureCasesAndPanelActions() async throws {
        let item = PaletteSocketBackendJSONTests.row("pr:1", title: "PR one", score: 10)
        let trouble = PaletteItem(
            id: "missing:tool",
            title: "Missing tool",
            score: 10_000,
            trouble: ItemTrouble(title: "Needs a tool", detail: "Install gh", settingsAnchor: "plugins-list"),
            providerID: "capability:codehost"
        )
        let noActions = PaletteItem(id: "plain", title: "Plain", providerID: "gh")
        let panel = [item, trouble, noActions]
        let panelItems: @Sendable () async -> [PaletteItem] = { panel }
        let executed = SocketTestBox<[RecordedExecution]>([])
        let panelCalled = SocketTestBox<String?>(nil)
        let deps = executionDeps(
            runtime: nil,
            executed: executed,
            panelItems: panelItems,
            panelActions: { item in
                panelCalled.withLock { $0 = item.stableID }
                return [PaletteAction(
                    id: "pin-item",
                    title: "Pin to Palette",
                    kind: .custom,
                    value: .text(item.stableID)
                )]
            }
        )
        let backend = AppPaletteSocketBackend(dependencies: deps)

        let unknown = try await backend.action(item: .string("gh:nope"), action: nil)
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown item") == true)

        let unknownAction = try await backend.action(item: .string("gh:pr:1"), action: "bogus")
        XCTAssertFalse(unknownAction.ok)
        XCTAssertTrue(unknownAction.message?.contains("bogus") == true)

        let troubleResult = try await backend.action(item: .string("capability:codehost:missing:tool"), action: nil)
        XCTAssertFalse(troubleResult.ok)
        XCTAssertTrue(troubleResult.message?.contains("Install gh") == true)

        let noAction = try await backend.action(item: .string("gh:plain"), action: nil)
        XCTAssertFalse(noAction.ok)
        XCTAssertEqual(noAction.message, noActions.noActionHint)

        let pinned = try await backend.action(item: .string("gh:pr:1"), action: "pin-item")
        XCTAssertTrue(pinned.ok)
        XCTAssertEqual(executed.current.last?.actionID, "pin-item")
        XCTAssertEqual(executed.current.last?.value, .text("gh:pr:1"))
        XCTAssertEqual(panelCalled.current, "gh:pr:1")

        // Without an injected panelActions closure the backend synthesizes pin/unpin.
        let defaultBackend = AppPaletteSocketBackend(dependencies: executionDeps(
            runtime: nil,
            executed: executed,
            panelItems: panelItems
        ))
        let defaultPin = try await defaultBackend.action(item: .string("gh:pr:1"), action: "pin-item")
        XCTAssertTrue(defaultPin.ok)
        XCTAssertEqual(executed.current.last?.actionID, "pin-item")
        XCTAssertEqual(executed.current.last?.kind, .custom)
    }

    func testActionThemeApplyCustomAndErrorMapping() async throws {
        let item = PaletteItem(
            id: "theme-row",
            title: "Theme",
            score: 10,
            actions: [
                PaletteAction(id: "theme", title: "Apply theme", kind: .themeApply, value: .text("siri-silver")),
                PaletteAction(id: "details", title: "Details", kind: .custom, value: .text("x")),
            ],
            providerID: "plugins"
        )
        let executed = SocketTestBox<[RecordedExecution]>([])
        let backend = AppPaletteSocketBackend(dependencies: executionDeps(
            runtime: nil,
            executed: executed,
            panelItems: { [item] }
        ))
        let row = PaletteSocketRowCodec.encode(item)
        let themed = try await backend.action(item: row, action: "theme")
        XCTAssertTrue(themed.ok)
        XCTAssertEqual(executed.current.last?.kind, .themeApply)
        XCTAssertEqual(executed.current.last?.value, .text("siri-silver"))
        XCTAssertEqual(row["actions"]?[0]?["kind"], .string("theme.apply"))

        let custom = try await backend.action(item: row, action: "details")
        XCTAssertTrue(custom.ok)
        XCTAssertEqual(executed.current.last?.kind, .custom)

        let throwing = AppPaletteSocketBackend(dependencies: AppPaletteSocketDependencies(
            panelItems: { [item] },
            executeAction: { _, _ in throw ProviderError.failed("permission denied") }
        ))
        let failed = try await throwing.action(item: row, action: "details")
        XCTAssertFalse(failed.ok)
        XCTAssertEqual(failed.message, "permission denied")

        let cancelling = AppPaletteSocketBackend(dependencies: AppPaletteSocketDependencies(
            panelItems: { [item] },
            executeAction: { _, _ in throw CancellationError() }
        ))
        let cancelled = try await cancelling.action(item: row, action: "details")
        XCTAssertFalse(cancelled.ok)
        XCTAssertEqual(cancelled.message, "Cancelled")
    }

    // MARK: Plugins

    private func makePluginInfos() -> [PluginInfo] {
        [
            PluginInfo(
                id: "beta",
                name: "Beta",
                version: nil,
                isBundled: false,
                directory: URL(fileURLWithPath: "/plugins/beta", isDirectory: true),
                triggers: ["b"],
                capabilities: ["files"],
                permissions: [],
                status: .ready,
                diagnostics: [],
                priority: 0
            ),
            PluginInfo(
                id: "alpha",
                name: "Alpha",
                version: "1.2.0",
                isBundled: true,
                directory: URL(fileURLWithPath: "/plugins/alpha", isDirectory: true),
                triggers: ["a", "aa"],
                capabilities: ["codehost"],
                permissions: ["clipboard", "network"],
                status: .ready,
                diagnostics: ["warning: slow"],
                priority: 5
            ),
        ]
    }

    func testPluginsListEncodesFieldsDeterministically() async throws {
        let decisionsBox = SocketTestBox<[(String, String)]>([])
        let infos = makePluginInfos()
        let deps = AppPaletteSocketDependencies(
            pluginInfos: { infos },
            pluginDiagnostics: {
                [
                    Diagnostic(.warning, "host warning", source: "plugins"),
                    Diagnostic(.error, "no source"),
                ]
            },
            pluginConfiguration: {
                PluginConfiguration(disabled: ["BETA"], pin: ["alpha": ">=1.2,<2"])
            },
            pluginDecisions: { id, version in
                decisionsBox.withLock { $0.append((id, version)) }
                if id == "alpha" {
                    return ["network": .deny, "clipboard": .allow]
                }
                return [:]
            }
        )
        let backend = AppPaletteSocketBackend(dependencies: deps)
        let response = try await backend.pluginsList()
        XCTAssertEqual(response.plugins.count, 2)
        let rows = response.plugins.compactMap(\.objectValue)
        XCTAssertEqual(rows.map { $0["id"]?.stringValue }, ["alpha", "beta"])

        let alpha = rows[0]
        XCTAssertEqual(alpha["name"], .string("Alpha"))
        XCTAssertEqual(alpha["version"], .string("1.2.0"))
        XCTAssertEqual(alpha["enabled"], .bool(true))
        XCTAssertEqual(alpha["status"], .string("ready"))
        XCTAssertEqual(alpha["bundled"], .bool(true))
        XCTAssertEqual(alpha["directory"], .string("/plugins/alpha"))
        XCTAssertEqual(alpha["triggers"], .array([.string("a"), .string("aa")]))
        XCTAssertEqual(alpha["capabilities"], .array([.string("codehost")]))
        XCTAssertEqual(alpha["permissions"], .array([.string("clipboard"), .string("network")]))
        XCTAssertEqual(
            alpha["permissionDecisions"],
            .object(["clipboard": .string("allow"), "network": .string("deny")])
        )
        XCTAssertEqual(alpha["pin"], .string(">=1.2,<2"))
        XCTAssertEqual(alpha["priority"], .int(5))
        XCTAssertEqual(alpha["diagnostics"], .array([.string("warning: slow")]))

        let beta = rows[1]
        XCTAssertEqual(beta["enabled"], .bool(false))
        XCTAssertEqual(beta["status"], .string("disabled"))
        XCTAssertEqual(beta["version"], .string(""))
        XCTAssertNil(beta["pin"])
        XCTAssertEqual(beta["permissionDecisions"], .object([:]))

        XCTAssertTrue(decisionsBox.current.contains { $0.0 == "alpha" && $0.1 == "1.2.0" })
        XCTAssertTrue(decisionsBox.current.contains { $0.0 == "beta" && $0.1 == "" })

        let diagnostics = response.diagnostics.compactMap(\.objectValue)
        XCTAssertEqual(diagnostics.count, 2)
        XCTAssertEqual(diagnostics[0]["level"], .string("warning"))
        XCTAssertEqual(diagnostics[0]["source"], .string("plugins"))
        XCTAssertEqual(diagnostics[0]["message"], .string("host warning"))
        XCTAssertEqual(diagnostics[1]["level"], .string("error"))
        XCTAssertEqual(diagnostics[1]["source"], .string("palette"))
        XCTAssertEqual(diagnostics[1]["message"], .string("no source"))
    }

    func testPluginsListShowsOnDemandStatusForLazyPlugin() async throws {
        let infos = [
            PluginInfo(
                id: "lazy",
                name: "Lazy",
                version: "1.0.0",
                isBundled: true,
                directory: URL(fileURLWithPath: "/plugins/lazy", isDirectory: true),
                triggers: ["lz"],
                capabilities: ["files"],
                permissions: [],
                status: .notStarted,
                diagnostics: [],
                priority: 0
            ),
        ]
        let deps = AppPaletteSocketDependencies(pluginInfos: { infos })
        let backend = AppPaletteSocketBackend(dependencies: deps)
        let response = try await backend.pluginsList()
        let row = try XCTUnwrap(response.plugins.first?.objectValue)
        XCTAssertEqual(row["enabled"], .bool(true))
        XCTAssertEqual(row["status"], .string("on demand"))
    }

    func testPluginsEnableDisableDelegationAndUnknownID() async throws {
        let enabled = SocketTestBox<[String]>([])
        let disabled = SocketTestBox<[String]>([])
        let infos = makePluginInfos()
        let deps = AppPaletteSocketDependencies(
            pluginInfos: { infos },
            enablePlugin: { id in
                enabled.withLock { $0.append(id) }
                return PalettePluginMutationResponse(
                    ok: true,
                    message: "Enabled \(id)",
                    plugins: [.object(["id": .string(id), "enabled": .bool(true)])]
                )
            },
            disablePlugin: { id in
                disabled.withLock { $0.append(id) }
                return PalettePluginMutationResponse(ok: true, message: "Disabled \(id)")
            }
        )
        let backend = AppPaletteSocketBackend(dependencies: deps)

        let enableResult = try await backend.pluginsEnable(id: "ALPHA")
        XCTAssertTrue(enableResult.ok)
        XCTAssertEqual(enableResult.message, "Enabled alpha")
        XCTAssertEqual(enabled.current, ["alpha"])
        XCTAssertEqual(enableResult.plugins?.first?["enabled"], .bool(true))

        let disableResult = try await backend.pluginsDisable(id: "alpha")
        XCTAssertTrue(disableResult.ok)
        XCTAssertEqual(disableResult.message, "Disabled alpha")
        XCTAssertEqual(disabled.current, ["alpha"])

        let unknownEnable = try await backend.pluginsEnable(id: "nope")
        XCTAssertFalse(unknownEnable.ok)
        XCTAssertTrue(unknownEnable.message?.contains("Unknown plugin") == true)
        let unknownDisable = try await backend.pluginsDisable(id: "nope")
        XCTAssertFalse(unknownDisable.ok)
        XCTAssertTrue(unknownDisable.message?.contains("Unknown plugin") == true)
        XCTAssertEqual(enabled.current, ["alpha"])
        XCTAssertEqual(disabled.current, ["alpha"])
    }

    func testPluginsValidateMapsDiagnosticsAndDefaultsToInjectedDirectory() async throws {
        let root = try makeTempDirectory("palette-validate")
        let pluginsDir = root.appendingPathComponent("plugins", isDirectory: true)
        let bad = pluginsDir.appendingPathComponent("bad", isDirectory: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try "not = [valid".write(
            to: bad.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )
        let deps = AppPaletteSocketDependencies(pluginsDirectory: { pluginsDir })
        let backend = AppPaletteSocketBackend(dependencies: deps)

        let missing = try await backend.pluginsValidate(path: root.appendingPathComponent("missing").path)
        let missingRows = missing.diagnostics.compactMap(\.objectValue)
        XCTAssertEqual(missingRows.count, 1)
        XCTAssertEqual(missingRows[0]["level"], .string("error"))
        XCTAssertEqual(missingRows[0]["field"], .string("path"))
        XCTAssertTrue(missingRows[0]["message"]?.stringValue?.contains("path does not exist") == true)
        XCTAssertNotNil(missingRows[0]["source"]?.stringValue)

        let defaultScan = try await backend.pluginsValidate(path: nil)
        let defaultRows = defaultScan.diagnostics.compactMap(\.objectValue)
        XCTAssertFalse(defaultRows.isEmpty)
        XCTAssertEqual(defaultRows[0]["level"], .string("error"))
        XCTAssertEqual(defaultRows[0]["source"], .string("bad"))
        XCTAssertEqual(defaultRows[0]["field"], .string("plugin.toml"))
        XCTAssertTrue(defaultRows[0]["message"]?.stringValue?.contains("invalid TOML") == true)

        let directoryScan = try await backend.pluginsValidate(path: bad.path)
        XCTAssertEqual(directoryScan.diagnostics.count, defaultRows.count)
    }

    // MARK: Clipboard

    func testClipboardReadWriteForwardingAndValidation() async throws {
        let reads = SocketTestBox<[(String?, Bool)]>([])
        let writes = SocketTestBox<[RecordedClipboardWrite]>([])
        let deps = AppPaletteSocketDependencies(
            readClipboard: { kind, concealedOk in
                reads.withLock { $0.append((kind, concealedOk)) }
                return ClipboardReadResult(text: "secret", concealed: true)
            },
            writeClipboard: { text, base64, concealed, clearAfterMs in
                writes.withLock {
                    $0.append(RecordedClipboardWrite(
                        text: text,
                        base64: base64,
                        concealed: concealed,
                        clearAfterMs: clearAfterMs
                    ))
                }
            }
        )
        let backend = AppPaletteSocketBackend(dependencies: deps)

        let read = try await backend.clipboardRead(kind: nil, concealedOk: false)
        XCTAssertEqual(read, ClipboardReadResult(text: "secret", concealed: true))
        let imageRead = try await backend.clipboardRead(kind: "image", concealedOk: true)
        XCTAssertTrue(imageRead.concealed)
        XCTAssertEqual(reads.current.count, 2)
        XCTAssertNil(reads.current[0].0)
        XCTAssertEqual(reads.current[0].1, false)
        XCTAssertEqual(reads.current[1].0, "image")
        XCTAssertEqual(reads.current[1].1, true)

        try await backend.clipboardWrite(
            text: "hello",
            base64: nil,
            concealed: true,
            clearAfterMs: 30_000
        )
        try await backend.clipboardWrite(
            text: nil,
            base64: "aGVsbG8=",
            concealed: false,
            clearAfterMs: nil
        )
        let recorded = writes.current
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0], RecordedClipboardWrite(
            text: "hello",
            base64: nil,
            concealed: true,
            clearAfterMs: 30_000
        ))
        XCTAssertEqual(recorded[1], RecordedClipboardWrite(
            text: nil,
            base64: "aGVsbG8=",
            concealed: false,
            clearAfterMs: nil
        ))

        let invalidCases: [(String?, String?, Int?)] = [
            (nil, "not base64!!!", nil),
            (nil, "", nil),
            (nil, nil, nil),
            ("text", "aGVsbG8=", nil),
            ("text", nil, -1),
        ]
        for (text, base64, clearAfterMs) in invalidCases {
            do {
                try await backend.clipboardWrite(
                    text: text,
                    base64: base64,
                    concealed: false,
                    clearAfterMs: clearAfterMs
                )
                XCTFail("expected invalid params for \(String(describing: (text, base64, clearAfterMs)))")
            } catch let error as JSONRPCError {
                XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
            }
        }
        XCTAssertEqual(writes.current.count, 2, "invalid writes must not reach the host")
        XCTAssertEqual(reads.current.count, 2)

        do {
            _ = try await backend.clipboardRead(kind: "files", concealedOk: true)
            XCTFail("expected invalid kind")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    // MARK: Theme

    func testThemeCurrentListApplyDelegation() async throws {
        let applied = SocketTestBox<[String]>([])
        let deps = AppPaletteSocketDependencies(
            currentTheme: { "siri-graphite" },
            listThemes: { ["siri-graphite", "siri-silver"] },
            applyTheme: { id in
                applied.withLock { $0.append(id) }
                return id == "siri-silver"
            }
        )
        let backend = AppPaletteSocketBackend(dependencies: deps)
        let current = try await backend.themeCurrent()
        XCTAssertEqual(current, "siri-graphite")
        let list = try await backend.themeList()
        XCTAssertEqual(list, ["siri-graphite", "siri-silver"])

        let appliedOK = try await backend.themeApply(id: "siri-silver")
        XCTAssertTrue(appliedOK)
        let refusedUnknown = try await backend.themeApply(id: "missing")
        XCTAssertFalse(refusedUnknown)
        XCTAssertEqual(applied.current, ["siri-silver", "missing"])

        do {
            _ = try await backend.themeApply(id: "")
            XCTFail("expected empty theme id to fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    // MARK: Row codec

    func testRowCodecRoundTripsAllFieldsAndActions() throws {
        let item = PaletteItem(
            id: "pr:1",
            title: "PR one",
            subtitle: "myleshen/palette",
            icon: .symbol("pullrequest"),
            badge: "PR",
            group: "Pull requests",
            accent: "#89b4fa",
            score: 12.5,
            actions: [
                PaletteAction(
                    id: "copy",
                    title: "Copy secret",
                    kind: .copyText,
                    value: .text("secret"),
                    concealed: true,
                    clearAfterMs: 30_000,
                    shortcut: "cmd+c"
                ),
                PaletteAction(
                    id: "open",
                    title: "Open",
                    kind: .openURL,
                    value: .object(["url": "https://example.com", "mode": "app"])
                ),
                PaletteAction(
                    id: "run",
                    title: "Run",
                    kind: .run,
                    value: .list(["echo", "hi"])
                ),
                PaletteAction(
                    id: "theme",
                    title: "Apply theme",
                    kind: .themeApply,
                    value: .text("siri-silver")
                ),
                PaletteAction(id: "reveal", title: "Reveal", kind: .reveal),
            ],
            preview: .image(base64: "aGVsbG8=", width: 10, height: 20),
            trouble: ItemTrouble(
                title: "Needs setup",
                detail: "Install tool",
                settingsAnchor: "providers-missing-tools"
            ),
            selectable: true,
            copyable: ["url", "branch"],
            payload: .object(["n": .int(1)]),
            providerID: "gh",
            providerName: "GitHub",
            repo: .object(["owner": .string("m"), "name": .string("p")]),
            ref: .object(["kind": .string("pullRequest"), "number": .int(1)]),
            state: "open",
            path: "/tmp/x",
            isDirectory: false,
            size: 42,
            modified: 123.5,
            kind: "recording",
            durationMs: 65_000,
            body: "let x = 1",
            language: "swift",
            placeholders: ["name"],
            palette: ["#000000", "#ffffff"],
            appearance: "dark"
        )

        let row = PaletteSocketRowCodec.encode(item)
        XCTAssertEqual(row["id"], .string("gh:pr:1"))
        XCTAssertEqual(row["providerID"], .string("gh"))
        XCTAssertEqual(row["providerName"], .string("GitHub"))
        XCTAssertEqual(row["title"], .string("PR one"))
        XCTAssertEqual(row["icon"], .object(["type": .string("symbol"), "value": .string("pullrequest")]))
        XCTAssertEqual(row["score"], .double(12.5))
        XCTAssertEqual(row["selectable"], .bool(true))
        XCTAssertEqual(
            row["preview"],
            .object([
                "type": .string("image"),
                "value": .string("aGVsbG8="),
                "width": .int(10),
                "height": .int(20),
            ])
        )
        XCTAssertEqual(
            row["trouble"],
            .object([
                "title": .string("Needs setup"),
                "detail": .string("Install tool"),
                "settingsAnchor": .string("providers-missing-tools"),
            ])
        )
        XCTAssertEqual(row["payload"], .object(["n": .int(1)]))
        XCTAssertEqual(row["repo"], .object(["owner": .string("m"), "name": .string("p")]))
        XCTAssertEqual(row["ref"], .object(["kind": .string("pullRequest"), "number": .int(1)]))
        XCTAssertEqual(row["state"], .string("open"))
        XCTAssertEqual(row["path"], .string("/tmp/x"))
        XCTAssertEqual(row["isDirectory"], .bool(false))
        XCTAssertEqual(row["size"], .int(42))
        XCTAssertEqual(row["modified"], .double(123.5))
        XCTAssertEqual(row["kind"], .string("recording"))
        XCTAssertEqual(row["durationMs"], .int(65_000))
        XCTAssertEqual(row["body"], .string("let x = 1"))
        XCTAssertEqual(row["language"], .string("swift"))
        XCTAssertEqual(row["placeholders"], .array([.string("name")]))
        XCTAssertEqual(row["palette"], .array([.string("#000000"), .string("#ffffff")]))
        XCTAssertEqual(row["appearance"], .string("dark"))

        let actions = try XCTUnwrap(row["actions"]?.arrayValue)
        XCTAssertEqual(actions.count, 5)
        XCTAssertEqual(actions[0]["kind"], .string("copy_text"))
        XCTAssertEqual(actions[0]["value"], .string("secret"))
        XCTAssertEqual(actions[0]["concealed"], .bool(true))
        XCTAssertEqual(actions[0]["clear_after_ms"], .int(30_000))
        XCTAssertEqual(actions[0]["shortcut"], .string("cmd+c"))
        XCTAssertEqual(actions[3]["kind"], .string("theme.apply"))
        XCTAssertNil(actions[4]["value"])

        let decoded = try XCTUnwrap(
            PaletteSocketRowCodec.decodeItem(from: row, knownProviderIDs: ["gh"])
        )
        XCTAssertEqual(decoded, item)
        XCTAssertEqual(decoded.stableID, "gh:pr:1")

        // Both snake_case and camelCase clear-after keys decode.
        var aliased = row
        var aliasedActions = try XCTUnwrap(aliased["actions"]?.arrayValue)
        var firstAction = aliasedActions[0]
        firstAction["clear_after_ms"] = nil
        firstAction["clearAfterMs"] = .int(5_000)
        aliasedActions[0] = firstAction
        aliased["actions"] = .array(aliasedActions)
        let aliasedItem = try XCTUnwrap(PaletteSocketRowCodec.decodeItem(from: aliased))
        XCTAssertEqual(aliasedItem.actions.first?.clearAfterMs, 5_000)
    }

    func testRowCodecDecodeProviderResolutionFallbacks() throws {
        let plain = PaletteItem(id: "alpha", title: "Alpha", providerID: "gh")
        let encoded = PaletteSocketRowCodec.encode(plain)

        // Explicit provider_id with non-prefixed id.
        var legacy = encoded
        legacy["providerID"] = nil
        legacy["provider_id"] = .string("gh")
        let explicit = try XCTUnwrap(PaletteSocketRowCodec.decodeItem(from: legacy))
        XCTAssertEqual(explicit.providerID, "gh")
        XCTAssertEqual(explicit.id, "alpha")
        XCTAssertEqual(explicit.stableID, "gh:alpha")

        // Explicit providerID strips the stable-id prefix once.
        let nested = try XCTUnwrap(
            PaletteSocketRowCodec.decodeItem(from: PaletteSocketRowCodec.encode(
                PaletteItem(id: "pr:1", title: "PR", providerID: "gh")
            ))
        )
        XCTAssertEqual(nested.id, "pr:1")
        XCTAssertEqual(nested.providerID, "gh")

        // No explicit provider, known provider id containing a dot.
        let knownRow: JSONValue = .object([
            "id": .string("sh.1password:item:1"),
            "title": .string("Item"),
        ])
        let known = try XCTUnwrap(
            PaletteSocketRowCodec.decodeItem(from: knownRow, knownProviderIDs: ["sh.1password"])
        )
        XCTAssertEqual(known.providerID, "sh.1password")
        XCTAssertEqual(known.id, "item:1")
        XCTAssertEqual(known.stableID, "sh.1password:item:1")

        // No explicit provider: split on the first colon.
        let colonRow: JSONValue = .object([
            "id": .string("gh:pr:9"),
            "title": .string("PR 9"),
        ])
        let colon = try XCTUnwrap(PaletteSocketRowCodec.decodeItem(from: colonRow))
        XCTAssertEqual(colon.providerID, "gh")
        XCTAssertEqual(colon.id, "pr:9")

        // No colon at all: fallback provider.
        let bareRow: JSONValue = .object([
            "id": .string("plain"),
            "title": .string("Plain"),
        ])
        let bare = try XCTUnwrap(PaletteSocketRowCodec.decodeItem(from: bareRow))
        XCTAssertEqual(bare.providerID, PaletteSocketRowCodec.fallbackProviderID)
        XCTAssertEqual(bare.id, "plain")

        XCTAssertNil(PaletteSocketRowCodec.decodeItem(from: .object(["title": .string("no id")])))

        // Action codec: unknown kind falls back to custom; alias keys decode.
        let action = try XCTUnwrap(PaletteSocketRowCodec.decodeAction(from: .object([
            "id": .string("x"),
            "title": .string("X"),
            "kind": .string("mystery"),
            "value": .object(["n": .int(2), "flag": .bool(true)]),
            "clearAfterMs": .int(1234),
            "concealed": .bool(true),
            "shortcut": .string("cmd+x"),
        ])))
        XCTAssertEqual(action.kind, .custom)
        XCTAssertEqual(action.value, .object(["flag": "true", "n": "2"]))
        XCTAssertEqual(action.clearAfterMs, 1234)
        XCTAssertTrue(action.concealed)
        XCTAssertEqual(action.shortcut, "cmd+x")

        let missingKind = try XCTUnwrap(PaletteSocketRowCodec.decodeAction(from: .object([
            "id": .string("y"),
        ])))
        XCTAssertEqual(missingKind.kind, .custom)
        XCTAssertEqual(missingKind.title, "y")
        XCTAssertEqual(missingKind.value, .none)
    }
}
