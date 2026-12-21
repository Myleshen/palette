import XCTest
import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime
import PalettePluginSDK

private final class OnePasswordTestBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var textWritesStorage: [(String, Bool, Int?)] = []
    private var notificationsStorage: [String] = []

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }

    func notify(_ message: String) async {
        lock.withLock { notificationsStorage.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        lock.withLock { textWritesStorage.append((text, concealed, clearAfterMs)) }
    }

    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        lock.withLock { textWritesStorage.append((text, concealed, clearAfterMs)) }
    }

    var textWrites: [(String, Bool, Int?)] { lock.withLock { textWritesStorage } }
    var notifications: [String] { lock.withLock { notificationsStorage } }
}

private final class OnePasswordConsentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var requestsStorage: [PluginConsentRequest] = []
    private let decision: PermissionDecision

    init(decision: PermissionDecision) {
        self.decision = decision
    }

    func ask(_ request: PluginConsentRequest) async -> PermissionDecision {
        lock.withLock { requestsStorage.append(request) }
        return decision
    }

    var requests: [PluginConsentRequest] { lock.withLock { requestsStorage } }
}

private struct FakeTools {
    var bin: URL
    var opLog: URL
    var openLog: URL
}

private final class OnePasswordWireHost: @unchecked Sendable {
    private let lock = NSLock()
    private var connectionStorage: PluginConnection?
    private var initializeNotification: JSONRPCNotification?
    private var initializeWaiter: CheckedContinuation<JSONRPCNotification, Never>?
    private var hostRequestsStorage: [(String, JSONValue?)] = []
    private var secretValueStorage: String? = "test-service-token"
    private var secretErrorStorage: JSONRPCError?

    var connection: PluginConnection? {
        get { lock.withLock { connectionStorage } }
        set { lock.withLock { connectionStorage = newValue } }
    }

    var hostRequests: [(String, JSONValue?)] { lock.withLock { hostRequestsStorage } }

    func setSecret(_ value: String?) {
        lock.withLock { secretValueStorage = value }
    }

    func setSecretError(_ error: JSONRPCError?) {
        lock.withLock { secretErrorStorage = error }
    }

    func waitForInitialize() async -> JSONRPCNotification {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let initializeNotification {
                lock.unlock()
                continuation.resume(returning: initializeNotification)
            } else {
                initializeWaiter = continuation
                lock.unlock()
            }
        }
    }

    func receive(_ message: JSONRPCMessage) {
        switch message {
        case .notification(let notification):
            if notification.method == "initialize" {
                lock.lock()
                if let waiter = initializeWaiter {
                    initializeWaiter = nil
                    lock.unlock()
                    waiter.resume(returning: notification)
                } else {
                    initializeNotification = notification
                    lock.unlock()
                }
            }
        case .request(let request):
            let current = connection
            let (secret, secretError) = lock.withLock { () -> (String?, JSONRPCError?) in
                hostRequestsStorage.append((request.method, request.params))
                return (secretValueStorage, secretErrorStorage)
            }
            guard let current else { return }
            Task {
                if request.method == "secret", let secretError {
                    current.sendError(id: request.id, error: secretError)
                    return
                }
                switch request.method {
                case "secret":
                    if let secret {
                        current.sendResponse(id: request.id, result: .object(["value": .string(secret)]))
                    } else {
                        current.sendResponse(id: request.id, result: .object([:]))
                    }
                default:
                    current.sendResponse(id: request.id, result: .object([:]))
                }
            }
        case .response:
            break
        }
    }
}

final class OnePasswordExamplePluginTests: XCTestCase {
    private var originalEnvironment: [String: String] = [:]
    private let pluginID = "sh.1password"

    override func setUp() {
        super.setUp()
        originalEnvironment = ProcessInfo.processInfo.environment
    }

    override func tearDown() {
        for key in ["PATH", "PALETTE_CACHE_DIR", "PALETTE_STATE_DIR", "PALETTE_CONFIG_DIR", "PALETTE_HOME", "PALETTE_PLUGIN_ID"] {
            if let value = originalEnvironment[key] {
                setenv(key, value, 1)
            } else {
                unsetenv(key)
            }
        }
        super.tearDown()
    }

    // MARK: - Fixtures

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func exampleDirectory() -> URL {
        repoRoot().appendingPathComponent("Resources/Examples/plugins/sh.1password", isDirectory: true)
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-1password-plugin-\(UUID().uuidString)", isDirectory: true)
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

    private func makeStore(_ root: URL) throws -> PluginStore {
        let state = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        return try PluginStore(path: state.appendingPathComponent("plugins.db").path)
    }

    /// Copies the example directory into a clean user plugins directory.
    @discardableResult
    private func installExample(root: URL, paths: PalettePaths) throws -> URL {
        let destination = paths.pluginsDir.appendingPathComponent(pluginID, isDirectory: true)
        try FileManager.default.copyItem(at: exampleDirectory(), to: destination)
        return destination
    }

    private func writeFile(_ text: String, to url: URL, executable: Bool) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    private func writeFakeTools(root: URL) throws -> FakeTools {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let opLog = root.appendingPathComponent("op.log")
        let openLog = root.appendingPathComponent("open.log")

        let opScript = #"""
        #!/usr/bin/env python3
        import json, os, sys

        TOKEN = "test-service-token"
        LOG = '\#(opLog.path)'
        ITEMS = [
            {
                "id": "item-1",
                "title": "GitHub",
                "category": "LOGIN",
                "vault": {"name": "Personal"},
                "additional_information": "myleshen",
                "urls": [{"href": "https://github.com", "primary": True}],
            },
            {
                "id": "note-1",
                "title": "Recovery Codes",
                "category": "SECURE_NOTE",
                "vault": {"name": "Personal"},
                "urls": [],
            },
        ]
        DETAILS = {
            "item-1": {
                "id": "item-1",
                "title": "GitHub",
                "category": "LOGIN",
                "vault": {"name": "Personal"},
                "urls": [{"href": "https://github.com", "primary": True}],
                "notes": "first line",
                "fields": [
                    {"id": "username", "label": "username", "value": "myleshen"},
                    {"id": "password", "label": "password", "value": "s3cret-pw"},
                ],
            },
            "note-1": {
                "id": "note-1",
                "title": "Recovery Codes",
                "category": "SECURE_NOTE",
                "vault": {"name": "Personal"},
                "urls": [],
                "notes": "Recovery codes plaintext",
                "fields": [
                    {"id": "notesPlain", "label": "notesPlain", "value": "Recovery codes plaintext"},
                ],
            },
        }

        args = sys.argv[1:]
        with open(LOG, "a") as handle:
            handle.write(" ".join(args) + "\n")

        def fail(message):
            sys.stderr.write(message + "\n")
            sys.exit(1)

        if not args:
            fail("usage: op ...")
        token = os.environ.get("OP_SERVICE_ACCOUNT_TOKEN", "")

        if args[0] == "whoami":
            if token != TOKEN:
                fail("not signed in")
            print(json.dumps({"email": "user@example.com", "user_uuid": "u1"}))
            sys.exit(0)

        if args[0] == "item" and len(args) >= 2:
            sub = args[1]
            if sub == "list":
                if token != TOKEN:
                    fail("unauthorized")
                print(json.dumps(ITEMS))
                sys.exit(0)
            if sub == "get" and len(args) >= 3:
                item_id = args[2]
                flags = args[3:]
                if token != TOKEN:
                    fail("unauthorized")
                details = DETAILS.get(item_id)
                if details is None:
                    fail("item not found")
                if "--otp" in flags:
                    if item_id == "item-1":
                        print("654321")
                        sys.exit(0)
                    fail("no one-time password")
                if "--fields" in flags:
                    index = flags.index("--fields")
                    field = flags[index + 1] if index + 1 < len(flags) else ""
                    value = None
                    for entry in details.get("fields", []):
                        if entry.get("id") == field or entry.get("label") == field:
                            value = entry.get("value")
                    if value is None and field == "notes":
                        value = details.get("notes")
                    if value is None:
                        fail("field not found")
                    print(value)
                    sys.exit(0)
                print(json.dumps(details))
                sys.exit(0)
        fail("unsupported op invocation: " + " ".join(args))
        """#
        try writeFile(opScript, to: bin.appendingPathComponent("op"), executable: true)
        let openScript = "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(openLog.path)'\n"
        try writeFile(openScript, to: bin.appendingPathComponent("open"), executable: true)
        return FakeTools(bin: bin, opLog: opLog, openLog: openLog)
    }

    private func configurePath(bin: URL) {
        let originalPath = originalEnvironment["PATH"] ?? "/usr/bin:/bin"
        setenv("PATH", bin.path + ":" + originalPath, 1)
    }

    private func readLog(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func makeHost(
        paths: PalettePaths,
        store: PluginStore,
        bridge: HostBridge,
        consent: PluginConsentHandler?
    ) -> PluginHost {
        PluginHost(
            bundledDirectory: nil,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: consent,
            options: PluginHostOptions(
                requestTimeout: .seconds(8),
                handshakeTimeout: .seconds(5),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test"
        )
    }

    private func provider(_ host: PluginHost) throws -> PluginProvider {
        let provider = host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == pluginID }
        return try XCTUnwrap(provider, "missing \(pluginID) provider; have \(host.providers.map { $0.descriptor.id })")
    }

    private func resolveExecutable(_ name: String, inPath path: String) -> String? {
        for directory in path.split(separator: ":") {
            let candidate = String(directory) + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private func requirePython3() throws {
        let resolved = resolveExecutable("python3", inPath: originalEnvironment["PATH"] ?? "")
            ?? (FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") ? "/usr/bin/python3" : nil)
        if resolved == nil {
            throw XCTSkip("python3 is not available on this machine")
        }
    }

    // MARK: - Tests

    func testManifestValidatesFromCleanTempDirectory() throws {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let copied = try installExample(root: root, paths: paths)
        XCTAssertEqual(copied.lastPathComponent, pluginID)

        let result = PluginManifestLoader.load(fromDirectory: copied)
        XCTAssertTrue(result.isValid, "\(result.diagnostics.map(\.rendered))")
        XCTAssertFalse(PluginManifestLoader.validate(directory: copied).contains { $0.level == .error })
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertEqual(manifest.id, "sh.1password")
        XCTAssertEqual(manifest.name, "1Password")
        XCTAssertEqual(manifest.version, "1.0.0")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.capabilities, ["passwords"])
        XCTAssertEqual(manifest.permissions, ["clipboard", "notify", "secret.api_token"])
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["pw"])
        XCTAssertEqual(manifest.triggers.first?.capability, "passwords")
        XCTAssertEqual(manifest.triggers.first?.shortName, "1Password")
        XCTAssertEqual(manifest.triggers.first?.icon, "key.fill")
        XCTAssertEqual(manifest.entry, ["./main.py"])
        let entry = try XCTUnwrap(manifest.resolvedEntryURL)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: entry.path), "\(entry.path) must be executable")
    }

    func testCopiedPluginSearchesAndCopiesThroughPluginHost() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try installExample(root: root, paths: paths)
        let tools = try writeFakeTools(root: root)
        configurePath(bin: tools.bin)
        try await store.setSecret("test-service-token", pluginID: pluginID, key: "api_token")

        let consent = OnePasswordConsentLog(decision: .allow)
        let bridge = OnePasswordTestBridge()
        let host = makeHost(paths: paths, store: store, bridge: bridge, consent: { await consent.ask($0) })
        addTeardownBlock { await host.shutdownAll() }

        let provider = try provider(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(8))
        let result = await registry.search(raw: "/pw")
        XCTAssertEqual(result.items.map(\.id), ["1p:item-1", "1p:note-1"])
        XCTAssertTrue(result.diagnostics.isEmpty, "\(result.diagnostics.map(\.message))")
        XCTAssertEqual(host.status(for: pluginID), .ready)

        let requests = consent.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(Set(requests.first?.permissions ?? []), ["clipboard", "notify", "secret.api_token"])
        let records = try await store.allPermissionRecords()
        XCTAssertEqual(records.count, 3)
        XCTAssertTrue(records.allSatisfy { $0.pluginID == pluginID && $0.version == "1.0.0" && $0.decision == .allow })

        let github = try XCTUnwrap(result.items.first { $0.id == "1p:item-1" })
        XCTAssertEqual(github.title, "GitHub")
        XCTAssertEqual(github.subtitle, "myleshen · https://github.com")
        XCTAssertEqual(github.badge, "1Password")
        XCTAssertEqual(github.icon, .symbol("key.fill"))
        XCTAssertEqual(github.providerID, pluginID)
        XCTAssertEqual(github.copyable, ["password", "username"])
        XCTAssertEqual(github.actions.map(\.id), ["copy-password", "copy-username", "open-url"])
        XCTAssertEqual(github.actions[0].kind, .custom)
        XCTAssertEqual(github.actions[0].value, .text("copy-password"))
        XCTAssertTrue(github.actions[0].concealed)
        XCTAssertEqual(github.actions[0].clearAfterMs, 30000)
        XCTAssertEqual(github.actions[1].kind, .custom)
        XCTAssertEqual(github.actions[1].value, .text("copy-username"))
        XCTAssertEqual(github.actions[2].kind, .openURL)
        XCTAssertEqual(github.actions[2].value, .text("https://github.com"))

        let note = try XCTUnwrap(result.items.first { $0.id == "1p:note-1" })
        XCTAssertEqual(note.title, "Recovery Codes")
        XCTAssertEqual(note.icon, .symbol("note.text"))
        XCTAssertEqual(note.actions.map(\.id), ["copy-notes"])
        XCTAssertEqual(note.copyable, ["notes"])
        XCTAssertFalse(String(describing: result.items).contains("s3cret-pw"), "secret values must never appear in rows")

        let filtered = await registry.search(raw: "/pw recover")
        XCTAssertEqual(filtered.items.map(\.id), ["1p:note-1"])

        try await provider.activate(github, action: github.actions[0])
        XCTAssertEqual(bridge.textWrites.count, 1)
        XCTAssertEqual(bridge.textWrites[0].0, "s3cret-pw")
        XCTAssertTrue(bridge.textWrites[0].1)
        XCTAssertEqual(bridge.textWrites[0].2, 30000)
        XCTAssertTrue(bridge.notifications.contains("Copied password; clipboard clears in 30 seconds"))

        try await provider.activate(github, action: github.actions[1])
        XCTAssertEqual(bridge.textWrites.count, 2)
        XCTAssertEqual(bridge.textWrites[1].0, "myleshen")
        XCTAssertFalse(bridge.textWrites[1].1)
        XCTAssertNil(bridge.textWrites[1].2)
        XCTAssertTrue(bridge.notifications.contains("Copied username"))

        let opLog = try readLog(tools.opLog)
        XCTAssertTrue(opLog.contains("item list --format=json"), opLog)
        XCTAssertTrue(opLog.contains("item get item-1 --fields password --reveal"), opLog)
        XCTAssertTrue(opLog.contains("item get item-1 --fields username"), opLog)
        XCTAssertFalse(opLog.contains("test-service-token"), "token must travel in env, not argv: \(opLog)")

        await host.shutdownAll()
    }

    func testDeniedConsentShowsVisiblePermissionRowAndSkipsOp() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try installExample(root: root, paths: paths)
        let tools = try writeFakeTools(root: root)
        configurePath(bin: tools.bin)

        let consent = OnePasswordConsentLog(decision: .deny)
        let host = makeHost(paths: paths, store: store, bridge: OnePasswordTestBridge(), consent: { await consent.ask($0) })
        addTeardownBlock { await host.shutdownAll() }

        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(8))
        let result = await registry.search(raw: "/pw")
        let row = try XCTUnwrap(result.items.first { $0.title == "Permission required" })
        XCTAssertEqual(row.id, "permission-denied")
        XCTAssertEqual(row.badge, "PERMISSION")
        XCTAssertTrue(row.subtitle?.contains("secret.api_token") == true, row.subtitle ?? "")
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("secret.api_token") }, "\(result.diagnostics)")
        XCTAssertTrue(try readLog(tools.opLog).isEmpty, "op must not run after denied consent")
        XCTAssertEqual(consent.requests.count, 1)

        await host.shutdownAll()
    }

    func testDeniedClipboardConsentFailsCopyVisibly() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try installExample(root: root, paths: paths)
        let tools = try writeFakeTools(root: root)
        configurePath(bin: tools.bin)
        try await store.setSecret("test-service-token", pluginID: pluginID, key: "api_token")
        try await store.setDecision(.allow, pluginID: pluginID, version: "1.0.0", permission: "secret.api_token")
        try await store.setDecision(.allow, pluginID: pluginID, version: "1.0.0", permission: "notify")
        try await store.setDecision(.deny, pluginID: pluginID, version: "1.0.0", permission: "clipboard")

        let bridge = OnePasswordTestBridge()
        let host = makeHost(paths: paths, store: store, bridge: bridge, consent: nil)
        addTeardownBlock { await host.shutdownAll() }

        let provider = try provider(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(8))
        let result = await registry.search(raw: "/pw")
        let github = try XCTUnwrap(result.items.first { $0.id == "1p:item-1" })
        do {
            try await provider.activate(github, action: github.actions[0])
            XCTFail("clipboard denial must fail the action")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("expected ProviderError.unauthorized, got \(error)")
        }
        XCTAssertTrue(bridge.textWrites.isEmpty)
        await host.shutdownAll()
    }

    func testMissingSecretShowsSetupRowWithoutCallingOp() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try installExample(root: root, paths: paths)
        let tools = try writeFakeTools(root: root)
        configurePath(bin: tools.bin)

        let host = makeHost(
            paths: paths,
            store: store,
            bridge: OnePasswordTestBridge(),
            consent: { await OnePasswordConsentLog(decision: .allow).ask($0) }
        )
        addTeardownBlock { await host.shutdownAll() }

        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(8))
        let result = await registry.search(raw: "/pw")
        XCTAssertEqual(result.items.map(\.id), ["setup-token"])
        let row = try XCTUnwrap(result.items.first)
        XCTAssertEqual(row.title, "Set 1Password service account token")
        XCTAssertTrue(row.subtitle?.contains("api_token") == true, row.subtitle ?? "")
        XCTAssertEqual(row.badge, "SETUP")
        XCTAssertEqual(row.actions.first?.id, "open-settings")
        XCTAssertEqual(row.trouble?.title, "1Password is not configured")
        XCTAssertTrue(try readLog(tools.opLog).isEmpty, "op must not run without a token")
        await host.shutdownAll()
    }

    func testMissingOpShowsInstallRowAndCopyCommand() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try installExample(root: root, paths: paths)
        try await store.setSecret("test-service-token", pluginID: pluginID, key: "api_token")

        let originalPath = originalEnvironment["PATH"] ?? ""
        let pythonPath = try XCTUnwrap(
            resolveExecutable("python3", inPath: originalPath)
                ?? (FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") ? "/usr/bin/python3" : nil),
            "python3 is required to run the plugin"
        )
        let minBin = root.appendingPathComponent("minbin", isDirectory: true)
        try FileManager.default.createDirectory(at: minBin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: minBin.appendingPathComponent("python3"),
            withDestinationURL: URL(fileURLWithPath: pythonPath)
        )
        setenv("PATH", minBin.path, 1)

        let bridge = OnePasswordTestBridge()
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: bridge,
            consent: { await OnePasswordConsentLog(decision: .allow).ask($0) }
        )
        addTeardownBlock { await host.shutdownAll() }

        let provider = try provider(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(8))
        let result = await registry.search(raw: "/pw")
        XCTAssertEqual(result.items.map(\.id), ["install-op"])
        let row = try XCTUnwrap(result.items.first)
        XCTAssertEqual(row.title, "Install 1Password CLI")
        XCTAssertEqual(row.subtitle, "brew install 1password-cli")
        XCTAssertEqual(row.badge, "SETUP")
        XCTAssertEqual(row.copyable, ["brew install 1password-cli"])
        XCTAssertEqual(row.actions.first?.id, "copy-command")
        XCTAssertEqual(row.actions.first?.value, .text("brew install 1password-cli"))

        try await provider.activate(row, action: try XCTUnwrap(row.primaryAction))
        XCTAssertEqual(bridge.textWrites.count, 1)
        XCTAssertEqual(bridge.textWrites[0].0, "brew install 1password-cli")
        XCTAssertFalse(bridge.textWrites[0].1)
        XCTAssertNil(bridge.textWrites[0].2)
        XCTAssertTrue(bridge.notifications.contains("Copied install command"))
        await host.shutdownAll()
    }

    func testCapabilityOpsOverTheWire() async throws {
        try requirePython3()
        let root = try makeRoot()
        let paths = try makePaths(root)
        let pluginDir = try installExample(root: root, paths: paths)
        let tools = try writeFakeTools(root: root)

        let process = Process()
        process.executableURL = pluginDir.appendingPathComponent("main.py")
        process.currentDirectoryURL = pluginDir
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        var environment = originalEnvironment
        environment["PATH"] = tools.bin.path + ":" + (originalEnvironment["PATH"] ?? "/usr/bin:/bin")
        environment["PALETTE_PLUGIN_ID"] = pluginID
        process.environment = environment
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        let wireHost = OnePasswordWireHost()
        let connection = PluginConnection(
            inputFD: stdoutPipe.fileHandleForReading.fileDescriptor,
            outputFD: stdinPipe.fileHandleForWriting.fileDescriptor
        )
        wireHost.connection = connection
        connection.onMessage = { wireHost.receive($0) }
        connection.start()

        let initialize = await wireHost.waitForInitialize()
        XCTAssertEqual(initialize.params?["protocol"]?.intValue, 1)
        XCTAssertEqual(initialize.params?["plugin"]?["id"]?.stringValue, pluginID)
        XCTAssertEqual(initialize.params?["plugin"]?["name"]?.stringValue, "1Password")
        XCTAssertEqual(initialize.params?["capabilities"]?.arrayValue?.compactMap(\.stringValue), ["passwords"])
        let declaredTriggers = initialize.params?["triggers"]?.arrayValue?.compactMap { $0["trigger"]?.stringValue }
        XCTAssertEqual(declaredTriggers, ["pw"])

        let initResult = try await connection.sendRequest(method: "initialize", params: .object([
            "protocol": .int(1),
            "host": .object(["version": .string("3.0.0-test")]),
            "granted": .array(["clipboard", "notify", "secret.api_token"].map { .string($0) }),
            "capabilities": .array([.string("passwords")]),
            "triggers": .array([.object(["trigger": .string("pw"), "capability": .string("passwords")])]),
            "settings": .object([:]),
        ]))
        XCTAssertEqual(initResult["protocol"]?.intValue, 1)
        XCTAssertEqual(initResult["ok"]?.boolValue, true)

        let status = try await connection.sendRequest(method: "passwords.status")
        XCTAssertEqual(status["state"]?.stringValue, "ok")
        XCTAssertEqual(status["account"]?.stringValue, "user@example.com")

        let unlocked = try await connection.sendRequest(method: "passwords.unlock")
        XCTAssertEqual(unlocked["state"]?.stringValue, "ok")

        let list = try await connection.sendRequest(method: "passwords.list", params: .object([
            "query": .string("git"),
            "limit": .int(10),
        ]))
        let rows = list["items"]?.arrayValue ?? []
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["id"]?.stringValue, "1p:item-1")
        XCTAssertEqual(rows.first?["title"]?.stringValue, "GitHub")
        XCTAssertEqual(rows.first?["username"]?.stringValue, "myleshen")
        XCTAssertEqual(rows.first?["url"]?.stringValue, "https://github.com")
        XCTAssertEqual(rows.first?["secretKind"]?.stringValue, "password")
        XCTAssertEqual(rows.first?["copyable"]?.arrayValue?.compactMap(\.stringValue), ["password", "username"])

        let all = try await connection.sendRequest(method: "passwords.list", params: .object(["query": .string("")]))
        XCTAssertEqual(all["items"]?.arrayValue?.count, 2)

        let password = try await connection.sendRequest(method: "passwords.get", params: .object([
            "id": .string("1p:item-1"),
            "field": .string("password"),
        ]))
        XCTAssertEqual(password["value"]?.stringValue, "s3cret-pw")

        let username = try await connection.sendRequest(method: "passwords.get", params: .object([
            "id": .string("1p:item-1"),
            "field": .string("username"),
        ]))
        XCTAssertEqual(username["value"]?.stringValue, "myleshen")

        let notes = try await connection.sendRequest(method: "passwords.get", params: .object([
            "id": .string("1p:note-1"),
            "field": .string("notes"),
        ]))
        XCTAssertEqual(notes["value"]?.stringValue, "Recovery codes plaintext")

        let totp = try await connection.sendRequest(method: "passwords.totp", params: .object(["id": .string("1p:item-1")]))
        XCTAssertEqual(totp["code"]?.stringValue, "654321")
        XCTAssertTrue((1...30).contains(totp["expiresIn"]?.intValue ?? 0))

        let openNote = try await connection.sendRequest(method: "passwords.open", params: .object(["id": .string("1p:note-1")]))
        XCTAssertEqual(openNote["ok"]?.boolValue, false)

        let openItem = try await connection.sendRequest(method: "passwords.open", params: .object(["id": .string("1p:item-1")]))
        XCTAssertEqual(openItem["ok"]?.boolValue, true)
        var openLog = ""
        for _ in 0..<50 {
            openLog = try readLog(tools.openLog)
            if openLog.contains("https://github.com") { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(openLog.contains("https://github.com"), openLog)

        let secretCalls = wireHost.hostRequests.filter { $0.0 == "secret" }
        XCTAssertFalse(secretCalls.isEmpty)
        XCTAssertEqual(secretCalls.last?.1?["op"]?.stringValue, "get")
        XCTAssertEqual(secretCalls.last?.1?["key"]?.stringValue, "api_token")

        do {
            _ = try await connection.sendRequest(method: "passwords.bogus")
            XCTFail("unknown capability op must return an error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.methodNotFound.rawValue)
        }

        wireHost.setSecret(nil)
        let missing = try await connection.sendRequest(method: "passwords.status")
        XCTAssertEqual(missing["state"]?.stringValue, "missing")
        let locked = try? await connection.sendRequest(method: "passwords.list", params: .object([:]))
        XCTAssertNil(locked, "list without a token must return a visible error")

        wireHost.setSecretError(JSONRPCError(code: .permissionDenied, message: "Permission 'secret.api_token' was denied"))
        do {
            _ = try await connection.sendRequest(method: "passwords.status")
            XCTFail("denied secret must propagate -32001")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.permissionDenied.rawValue)
            XCTAssertTrue(error.message.contains("api_token"))
        }

        try? stdinPipe.fileHandleForWriting.close()
    }
}
