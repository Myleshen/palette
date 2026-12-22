import Darwin
import Foundation
import SQLite3
import XCTest
import PaletteCore
import PalettePlatform
import PaletteRuntime
@testable import PalettePluginSDK
@testable import PaletteApp

private actor AuditBridge: HostBridge {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

private final class AuditProvider: PaletteProvider, @unchecked Sendable {
    let descriptor: ProviderDescriptor
    private let handler: @Sendable (SearchRequest) async throws -> [PaletteItem]

    init(
        id: String,
        trigger: String? = nil,
        isGlobal: Bool = true,
        handler: @escaping @Sendable (SearchRequest) async throws -> [PaletteItem]
    ) {
        self.descriptor = ProviderDescriptor(
            id: id,
            name: id,
            trigger: trigger,
            isGlobal: isGlobal
        )
        self.handler = handler
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        try await handler(request)
    }
}

private actor AuditFlags {
    private(set) var started = false
    private(set) var cancelled = false
    private(set) var finished = false

    func markStarted() { started = true }
    func markCancelled() { cancelled = true }
    func markFinished() { finished = true }
}

private final class AuditBox<Value>: @unchecked Sendable {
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

final class SecurityAuditTests: XCTestCase {
    private func makeRoot(_ label: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makePaths(_ root: URL) throws -> PalettePaths {
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        return paths
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ predicate: @escaping () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await predicate() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await predicate()
    }

    // MARK: - Socket action forgery

    func testSocketActionIgnoresCallerSuppliedActionsAndRejectsExecutingKinds() async throws {
        let forgedRun = PaletteAction(
            id: "forged",
            title: "Run",
            kind: .run,
            value: .list(["/bin/sh", "-c", "touch /tmp/nope"])
        )
        let hostRun = PaletteAction(
            id: "host-run",
            title: "Host run",
            kind: .run,
            value: .list(["/bin/sh", "-c", "true"])
        )
        let hostCopy = PaletteAction(id: "copy", title: "Copy", kind: .copyText, value: .text("x"))
        let item = PaletteItem(
            id: "row",
            title: "Audit row",
            actions: [hostRun, hostCopy],
            providerID: "audit"
        )
        let provider = AuditProvider(id: "audit") { _ in [item] }
        let runtime = PaletteSearchRuntime(
            registry: ProviderRegistry(providers: [provider], prefix: "/", global: ["audit"]),
            configuration: PaletteConfig()
        )
        let executed = AuditBox<[PaletteAction]>([])
        let backend = AppPaletteSocketBackend(dependencies: AppPaletteSocketDependencies(
            searchRuntime: { runtime },
            executeAction: { _, action in
                executed.withLock { $0.append(action) }
                return PaletteActionResult(ok: true)
            }
        ))

        // No caller object is in host state, so its forged action never runs.
        let forgedRow: JSONValue = .object([
            "id": .string("audit:forged-row"),
            "title": .string("Forged"),
            "actions": .array([PaletteSocketRowCodec.encodeAction(forgedRun)]),
        ])
        let unknown = try await backend.action(item: forgedRow, action: nil)
        XCTAssertFalse(unknown.ok)
        XCTAssertTrue(unknown.message?.contains("Unknown item") == true)
        XCTAssertTrue(executed.current.isEmpty)

        _ = try await backend.search(PaletteSearchRequest(query: "audit"))

        // A cached row object may name the item but its action payload is ignored.
        let forgedOnCached: JSONValue = .object([
            "id": .string("audit:row"),
            "actions": .array([PaletteSocketRowCodec.encodeAction(forgedRun)]),
        ])
        let unknownAction = try await backend.action(item: forgedOnCached, action: "forged")
        XCTAssertFalse(unknownAction.ok)
        XCTAssertTrue(executed.current.isEmpty)

        // Executing kinds on host rows are still refused over the socket.
        let blockedRun = try await backend.action(item: .string("audit:row"), action: "host-run")
        XCTAssertFalse(blockedRun.ok)
        XCTAssertTrue(executed.current.isEmpty)

        let allowed = try await backend.action(item: forgedOnCached, action: "copy")
        XCTAssertTrue(allowed.ok)
        XCTAssertEqual(executed.current.map(\.kind), [.copyText])
    }

    // MARK: - Plugin row permission filtering

    func testPluginRunAndOpenPathWithRequireGrantedTerminalPermission() async throws {
        let script = #"""
        #!/usr/bin/env python3
        import json, os, sys
        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()
        plugin_id = os.environ.get("PALETTE_PLUGIN_ID", "actionrow")
        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": plugin_id, "name": "Action Row", "version": "1.0.0"},
            "capabilities": ["passwords"],
            "triggers": [{"trigger": "act", "capability": "passwords", "label": "Act"}]
        }})
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception:
                continue
            method = msg.get("method")
            mid = msg.get("id")
            if method == "initialize" and mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {"protocol": 1, "ok": True}})
            elif method == "search" and mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                    "id": "row",
                    "title": "Row",
                    "subtitle": os.environ.get("PALETTE_SOCKET", ""),
                    "actions": [
                        {"id": "copy", "title": "Copy", "kind": "copy_text", "value": "x"},
                        {"id": "run", "title": "Run", "kind": "run", "value": ["echo", "hi"]},
                        {"id": "open-with", "title": "Open With", "kind": "open_path_with",
                         "value": {"path": "/tmp/x", "app": "Finder", "create": "true"}}
                    ]
                }], "partial": False}})
            elif method == "invoke" and mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "result": {"ok": True}})
        """#
        let root = try makeRoot("plugin-row-perm")

        func host(permissions: [String], decision: PermissionDecision) throws -> PluginHost {
            let paths = try makePaths(root.appendingPathComponent(UUID().uuidString, isDirectory: true))
            let store = try PluginStore(path: paths.stateDir.appendingPathComponent("plugins.db").path)
            let directory = paths.pluginsDir.appendingPathComponent("actionrow", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let main = directory.appendingPathComponent("main.py")
            try script.write(to: main, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: main.path)
            let permissionList = permissions.map { "\"\($0)\"" }.joined(separator: ", ")
            let manifest = """
            id = "actionrow"
            name = "Action Row"
            version = "1.0.0"
            protocol = 1
            entry = ["./main.py"]
            capabilities = ["passwords"]
            triggers = [{trigger = "act", capability = "passwords"}]
            permissions = [\(permissionList)]
            """
            try manifest.write(to: directory.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
            let host = PluginHost(
                bundledDirectory: nil,
                userDirectory: paths.pluginsDir,
                paths: paths,
                store: store,
                bridge: AuditBridge(),
                consent: { _ in decision }
            )
            addTeardownBlock { await host.shutdownAll() }
            return host
        }

        let noTerminal = try host(permissions: [], decision: .deny)
        let noTerminalProvider = try XCTUnwrap(noTerminal.providers.first { $0.descriptor.id == "actionrow" })
        let stripped = try await noTerminalProvider.search(
            SearchRequest(text: "row", limit: 5, isBound: true, trigger: "act")
        )
        XCTAssertEqual(stripped.first?.actions.map(\.id), ["copy"])
        XCTAssertEqual(stripped.first?.subtitle, "", "plugin must not receive PALETTE_SOCKET")

        let denied = try host(permissions: ["terminal"], decision: .deny)
        let deniedProvider = try XCTUnwrap(denied.providers.first { $0.descriptor.id == "actionrow" })
        let deniedItems = try await deniedProvider.search(
            SearchRequest(text: "row", limit: 5, isBound: true, trigger: "act")
        )
        XCTAssertEqual(deniedItems.first?.actions.map(\.id), ["copy"])

        let allowed = try host(permissions: ["terminal"], decision: .allow)
        let allowedProvider = try XCTUnwrap(allowed.providers.first { $0.descriptor.id == "actionrow" })
        let allowedItems = try await allowedProvider.search(
            SearchRequest(text: "row", limit: 5, isBound: true, trigger: "act")
        )
        XCTAssertEqual(allowedItems.first?.actions.map(\.id), ["copy", "run", "open-with"])
    }

    // MARK: - Provider race cancellation

    func testCancellingSearchCancelsSlowProviderQuickly() async throws {
        let flags = AuditFlags()
        let slow = AuditProvider(id: "slow", trigger: "slow", isGlobal: false) { _ in
            await flags.markStarted()
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                await flags.markCancelled()
                throw error
            }
            await flags.markFinished()
            return [PaletteItem(id: "slow", title: "Slow", providerID: "slow")]
        }
        let registry = ProviderRegistry(
            providers: [slow],
            prefix: "/",
            boundDeadline: .seconds(10)
        )
        let task = Task { await registry.search(raw: "/slow query") }
        let started = await waitUntil(timeout: 1) { await flags.started }
        XCTAssertTrue(started, "provider did not start")

        let begin = Date()
        task.cancel()
        let result = await task.value
        let elapsed = Date().timeIntervalSince(begin)
        XCTAssertLessThan(elapsed, 0.5, "cancelling a search waited for the bound deadline")
        XCTAssertTrue(result.items.isEmpty)

        let cancelled = await waitUntil(timeout: 1) { await flags.cancelled }
        XCTAssertTrue(cancelled, "provider work was not cancelled")
        let finished = await flags.finished
        XCTAssertFalse(finished, "provider work continued after cancellation")
    }

    // MARK: - Encrypted plugin secrets

    func testPluginSecretsAreEncryptedAtRestAndRoundTrip() async throws {
        let root = try makeRoot("plugin-secrets")
        let dbPath = root.appendingPathComponent("plugins.db").path
        let store = try PluginStore(path: dbPath)
        let plaintext = "super-secret-token-value-123456"

        try await store.setSecret(plaintext, pluginID: "p1", key: "api_token")
        let loaded = try await store.secret(pluginID: "p1", key: "api_token")
        XCTAssertEqual(loaded, plaintext)
        let all = try await store.allSecrets(pluginID: "p1")
        XCTAssertEqual(all, ["api_token": plaintext])

        for suffix in ["", "-wal", "-shm"] {
            let path = dbPath + suffix
            guard let data = FileManager.default.contents(atPath: path) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains(plaintext), "plaintext secret leaked into \(path)")
        }
        let keyPath = dbPath + ".key"
        XCTAssertTrue(FileManager.default.fileExists(atPath: keyPath))
        let attrs = try FileManager.default.attributesOfItem(atPath: keyPath)
        let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(permissions & 0o777, 0o600)

        try await store.deleteSecret(pluginID: "p1", key: "api_token")
        let deleted = try await store.secret(pluginID: "p1", key: "api_token")
        XCTAssertNil(deleted)
    }

    func testPluginStoreMigratesLegacyPlaintextSecretOnRead() async throws {
        let root = try makeRoot("plugin-secrets-legacy")
        let dbPath = root.appendingPathComponent("plugins.db").path
        let store = try PluginStore(path: dbPath)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        let insert = "INSERT INTO secrets (plugin_id, key, value) VALUES ('legacy', 'token', 'legacy-plain-value')"
        XCTAssertEqual(sqlite3_exec(db, insert, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let value = try await store.secret(pluginID: "legacy", key: "token")
        XCTAssertEqual(value, "legacy-plain-value")
        let again = try await store.secret(pluginID: "legacy", key: "token")
        XCTAssertEqual(again, "legacy-plain-value")

        var reopened: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &reopened), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(reopened, "SELECT value FROM secrets WHERE plugin_id = 'legacy'", -1, &statement, nil),
            SQLITE_OK
        )
        var stored = ""
        if sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) {
            stored = String(cString: text)
        }
        sqlite3_finalize(statement)
        sqlite3_close(reopened)
        XCTAssertTrue(stored.hasPrefix("enc:v1:"), "legacy plaintext row was not re-encrypted: \(stored)")
    }

    // MARK: - Shared row codec

    func testSharedRowCodecAcceptsBothClearAfterSpellingsAndBareIcon() throws {
        let base: JSONValue = .object([
            "id": .string("row-1"),
            "title": .string("Row"),
            "icon": .string("star"),
            "actions": .array([
                .object([
                    "id": .string("snake"),
                    "kind": .string("copy_text"),
                    "value": .string("a"),
                    "clear_after_ms": .int(1_000),
                ]),
                .object([
                    "id": .string("camel"),
                    "kind": .string("copy_text"),
                    "value": .string("b"),
                    "clearAfterMs": .int(2_000),
                ]),
            ]),
        ])
        let decoded = try XCTUnwrap(PluginRowCodec.item(
            from: base,
            providerID: "p",
            providerName: "P"
        ))
        XCTAssertEqual(decoded.icon, .symbol("star"))
        XCTAssertEqual(decoded.actions.map(\.clearAfterMs), [1_000, 2_000])

        let socketDecoded = try XCTUnwrap(PaletteSocketRowCodec.decodeItem(from: base))
        XCTAssertEqual(socketDecoded.icon, .symbol("star"))
        XCTAssertEqual(socketDecoded.actions.map(\.clearAfterMs), [1_000, 2_000])
    }

    // MARK: - Line buffering

    func testExternalProviderDropsOversizedLineAndKeepsSynchronised() async throws {
        let root = try makeRoot("line-cap")
        let script = root.appendingPathComponent("provider.py")
        let source = #"""
        #!/usr/bin/env python3
        import json, sys
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception:
                continue
            if msg.get("type") == "query":
                qid = msg.get("id")
                sys.stdout.write("x" * (1048576 + 100) + "\n")
                sys.stdout.write(json.dumps({
                    "type": "results", "id": qid,
                    "items": [{"id": "ok", "title": "After overflow"}]
                }) + "\n")
                sys.stdout.write(json.dumps({"type": "done", "id": qid}) + "\n")
                sys.stdout.flush()
        """#
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let manifest = ProviderManifest(
            id: "large",
            name: "Large",
            trigger: "large",
            engine: "command",
            command: ["/usr/bin/env", "python3", script.path],
            timeoutMs: 4_000,
            directory: root
        )
        let provider = ExternalProvider(manifest: manifest, host: AuditBridge())
        addTeardownBlock { await provider.shutdown() }
        let items = try await provider.search(SearchRequest(text: "x", limit: 5, isBound: true))
        XCTAssertEqual(items.map(\.id), ["ok"])
        XCTAssertEqual(items.first?.title, "After overflow")
    }

    // MARK: - PluginConnection cancellation and descriptor ownership

    func testPluginConnectionCancellationResolvesPendingRequest() async throws {
        let toServer = Pipe()
        let fromServer = Pipe()
        let connection = PluginConnection(
            inputFD: toServer.fileHandleForReading.fileDescriptor,
            outputFD: fromServer.fileHandleForWriting.fileDescriptor
        )
        connection.start()
        let task = Task { try await connection.sendRequest(method: "slow") }
        try await Task.sleep(nanoseconds: 50_000_000)
        let begin = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // expected
        }
        XCTAssertLessThan(Date().timeIntervalSince(begin), 0.5)
        try? toServer.fileHandleForWriting.close()
    }

    func testPluginConnectionClosesOwnedDescriptorsOnEOF() async throws {
        var inputPipe: [Int32] = [-1, -1]
        var outputPipe: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&inputPipe), 0)
        XCTAssertEqual(pipe(&outputPipe), 0)
        let connection = PluginConnection(
            inputFD: inputPipe[0],
            outputFD: outputPipe[1],
            ownsDescriptors: true
        )
        connection.start()
        Darwin.close(inputPipe[1])

        let closed = await waitUntil(timeout: 1) {
            fcntl(inputPipe[0], F_GETFD) < 0 && fcntl(outputPipe[1], F_GETFD) < 0
        }
        XCTAssertTrue(closed, "owned descriptors stayed open after EOF")
        Darwin.close(outputPipe[0])
        if fcntl(inputPipe[0], F_GETFD) >= 0 { Darwin.close(inputPipe[0]) }
        if fcntl(outputPipe[1], F_GETFD) >= 0 { Darwin.close(outputPipe[1]) }
    }
    // MARK: - Socket server lifecycle

    func testSocketServerStopReturnsPromptlyWithActiveClient() async throws {
        let root = URL(
            fileURLWithPath: "/private/tmp/palette-sock-\(UUID().uuidString.prefix(8))",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let socket = root.appendingPathComponent("palette.sock")
        let deps = AppPaletteSocketDependencies(currentTheme: { "siri-graphite" })
        let backend = AppPaletteSocketBackend(dependencies: deps)
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        let client = PaletteSocketClient(path: socket, timeout: 2)
        try client.connect()
        _ = try await client.handshake()
        let begin = Date()
        server.stop()
        let elapsed = Date().timeIntervalSince(begin)
        XCTAssertLessThan(elapsed, 0.5, "stop should not poll/sleep for seconds")
        XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path))
        client.close()
    }

}
