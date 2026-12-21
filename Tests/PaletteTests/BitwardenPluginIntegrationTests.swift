import XCTest
import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime
@testable import PaletteProviders
import BitwardenPluginCore
import PalettePluginSDK

private final class BitwardenIntegrationBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var notificationsStorage: [String] = []
    private var copiesStorage: [(String, Bool, Int?)] = []
    private var textWritesStorage: [(String, Bool, Int?)] = []
    private var terminalsStorage: [[String]] = []
    private var promptsStorage: [(PromptKind, String)] = []
    private var promptValues: [String?]

    init(promptValues: [String?] = []) {
        self.promptValues = promptValues
    }

    func enqueuePrompts(_ values: [String?]) {
        lock.withLock { promptValues.append(contentsOf: values) }
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock {
            promptsStorage.append((kind, title))
            guard !promptValues.isEmpty else { return nil }
            return promptValues.removeFirst()
        }
    }

    func notify(_ message: String) async {
        lock.withLock { notificationsStorage.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        lock.withLock { copiesStorage.append((text, concealed, clearAfterMs)) }
    }

    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        lock.withLock { textWritesStorage.append((text, concealed, clearAfterMs)) }
    }

    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        lock.withLock { terminalsStorage.append(command) }
        return true
    }

    var notifications: [String] { lock.withLock { notificationsStorage } }
    var copies: [(String, Bool, Int?)] { lock.withLock { copiesStorage } }
    var textWrites: [(String, Bool, Int?)] { lock.withLock { textWritesStorage } }
    var terminals: [[String]] { lock.withLock { terminalsStorage } }
    var prompts: [(PromptKind, String)] { lock.withLock { promptsStorage } }
}


private final class WireHostState: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var hostRequests: [(String, JSONValue?)] = []
    private var initializeNotification: JSONRPCNotification?
    private var initContinuation: CheckedContinuation<JSONRPCNotification, Never>?

    func record(_ request: JSONRPCRequest) {
        lock.withLock { hostRequests.append((request.method, request.params)) }
    }

    func receiveInitialize(_ notification: JSONRPCNotification) {
        lock.lock()
        if let continuation = initContinuation {
            initContinuation = nil
            lock.unlock()
            continuation.resume(returning: notification)
        } else {
            initializeNotification = notification
            lock.unlock()
        }
    }

    func waitForInitialize() async -> JSONRPCNotification {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let initializeNotification {
                lock.unlock()
                continuation.resume(returning: initializeNotification)
            } else {
                initContinuation = continuation
                lock.unlock()
            }
        }
    }
}

private final class ConnectionBox: @unchecked Sendable {
    var connection: PluginConnection?
}

final class BitwardenPluginIntegrationTests: XCTestCase {
    private var originalEnvironment: [String: String] = [:]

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

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func pluginBinary() throws -> URL {
        let root = repoRoot()
        let candidates = [
            root.appendingPathComponent(".build/debug/BitwardenPlugin"),
            root.appendingPathComponent(".build/arm64-apple-darwin/debug/BitwardenPlugin"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/BitwardenPlugin"),
            root.appendingPathComponent(".build/x86_64-apple-macosx/debug/BitwardenPlugin"),
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw XCTSkip("BitwardenPlugin executable not built; run `swift build --product BitwardenPlugin`")
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-bw-plugin-\(UUID().uuidString)", isDirectory: true)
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

    private func installPlugin(_ root: URL, binary: URL) throws -> URL {
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let dir = bundled.appendingPathComponent("bitwarden", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifestSource = repoRoot().appendingPathComponent("Resources/Plugins/bitwarden/plugin.toml")
        try FileManager.default.copyItem(at: manifestSource, to: dir.appendingPathComponent("plugin.toml"))
        let targetBinary = dir.appendingPathComponent("bitwarden-plugin")
        try FileManager.default.copyItem(at: binary, to: targetBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)
        return bundled
    }

    private func itemsJSON() -> String {
        let items: [[String: Any]] = [[
            "id": "item-1",
            "name": "GitHub",
            "notes": "first line\nsecond line",
            "login": [
                "username": "myleshen",
                "password": "secret",
                "uris": [["uri": "https://github.com"]],
            ],
        ]]
        let data = try! JSONSerialization.data(withJSONObject: items)
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private func writeFakeBW(in root: URL, status: String, listBody: String? = nil) throws -> URL {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("bw")
        let item = itemsJSON().replacingOccurrences(of: "'", with: "'\\''")
        let list = (listBody ?? item)
        let body = """
        #!/bin/sh
        case "$1" in
          status) printf '%s' '\(status)' ;;
          unlock|login) printf '%s\\n' 'session-1' ;;
          list)
            if [ "$BW_SESSION" != "session-1" ]; then
              printf '%s\\n' 'Vault is locked' >&2
              exit 1
            fi
            printf '%s\\n' '\(list.replacingOccurrences(of: "'", with: "'\\''"))'
            ;;
          get)
            if [ "$2" = "totp" ]; then
              printf '%s\\n' '123456'
            else
              printf '%s\\n' '\(item)'
            fi
            ;;
        esac
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return bin
    }

    private func configureEnvironment(root: URL, bin: URL) throws {
        let path = bin.path + ":" + (originalEnvironment["PATH"] ?? "/usr/bin:/bin")
        setenv("PATH", path, 1)
        setenv("PALETTE_CACHE_DIR", root.appendingPathComponent("plugin-cache").path, 1)
        setenv("PALETTE_STATE_DIR", root.appendingPathComponent("plugin-state").path, 1)
    }

    private func makeHost(
        root: URL,
        bundled: URL,
        paths: PalettePaths,
        store: PluginStore,
        bridge: BitwardenIntegrationBridge
    ) -> PluginHost {
        PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: { _ in .allow },
            options: PluginHostOptions(
                requestTimeout: .seconds(5),
                handshakeTimeout: .seconds(3),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test"
        )
    }

    private func plugin(_ host: PluginHost) throws -> PluginProvider {
        let provider = host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == "bitwarden" }
        return try XCTUnwrap(provider, "missing bitwarden provider; have \(host.providers.map { $0.descriptor.id })")
    }

    func testAllFiveTriggersRailMetadataAndActionsThroughPluginHost() async throws {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try pluginBinary()
        let bundled = try installPlugin(root, binary: binary)
        let bin = try writeFakeBW(in: root, status: #"{"status":"locked","userEmail":"user@example.com"}"#)
        try configureEnvironment(root: root, bin: bin)
        let bridge = BitwardenIntegrationBridge(promptValues: ["master-password"])
        let host = makeHost(root: root, bundled: bundled, paths: paths, store: store, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }

        let provider = try plugin(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))

        // Locked row comes from the single plugin provider with the parsed trigger.
        let locked = await registry.search(raw: "/bw")
        XCTAssertEqual(locked.items.map(\.id), ["unlock"])
        let unlockItem = try XCTUnwrap(locked.items.first)
        XCTAssertEqual(unlockItem.title, "Unlock Bitwarden — user@example.com")
        XCTAssertEqual(unlockItem.subtitle, "The vault is locked · master password is never stored")
        XCTAssertEqual(unlockItem.icon, .symbol("lock.open"))
        XCTAssertEqual(unlockItem.providerID, "bitwarden")
        XCTAssertEqual(unlockItem.primaryAction?.id, "unlock")

        // Unlock prompts through the host bridge, runs bw unlock, persists the session.
        try await provider.activate(unlockItem, action: try XCTUnwrap(unlockItem.primaryAction))
        XCTAssertEqual(bridge.prompts.map(\.0), [.secureText])
        XCTAssertEqual(bridge.prompts.map(\.1), ["Unlock Bitwarden user@example.com"])
        XCTAssertTrue(bridge.notifications.contains("Bitwarden unlocked"))

        let passwords = await registry.search(raw: "/bw")
        let passwordItem = try XCTUnwrap(passwords.items.first)
        XCTAssertEqual(passwordItem.id, "item-1")
        XCTAssertEqual(passwordItem.title, "GitHub")
        XCTAssertEqual(passwordItem.subtitle, "myleshen · https://github.com")
        XCTAssertEqual(passwordItem.badge, "Passwords")
        XCTAssertEqual(passwordItem.icon, .symbol("key.fill"))
        XCTAssertEqual(passwordItem.actions.map(\.id), ["primary", "open-url"])
        XCTAssertEqual(passwordItem.actions[0].title, "Copy Password")
        XCTAssertEqual(passwordItem.actions[0].kind, .custom)
        XCTAssertEqual(passwordItem.actions[0].value, .text("copy-password"))
        XCTAssertEqual(passwordItem.actions[1].title, "Open Website")
        XCTAssertEqual(passwordItem.actions[1].kind, .openURL)
        XCTAssertEqual(passwordItem.actions[1].value, .text("https://github.com"))

        let usernames = await registry.search(raw: "/bwu")
        XCTAssertEqual(usernames.items.first?.badge, "Usernames")
        XCTAssertEqual(usernames.items.first?.icon, .symbol("person.fill"))
        XCTAssertEqual(usernames.items.first?.actions.first?.title, "Copy Username")
        XCTAssertEqual(usernames.items.first?.actions.first?.value, .text("copy-username"))

        let totp = await registry.search(raw: "/bwt")
        XCTAssertEqual(totp.items.first?.badge, "Totp")
        XCTAssertEqual(totp.items.first?.icon, .symbol("clock.badge.checkmark"))
        XCTAssertEqual(totp.items.first?.actions.first?.title, "Copy TOTP")
        XCTAssertEqual(totp.items.first?.actions.first?.value, .text("copy-totp"))

        let notes = await registry.search(raw: "/bwn")
        XCTAssertEqual(notes.items.first?.badge, "Notes")
        XCTAssertEqual(notes.items.first?.subtitle, "myleshen · first line")
        XCTAssertEqual(notes.items.first?.icon, .symbol("note.text"))

        let urls = await registry.search(raw: "/bwo")
        XCTAssertEqual(urls.items.first?.badge, "Urls")
        XCTAssertEqual(urls.items.first?.icon, .symbol("globe"))
        XCTAssertEqual(urls.items.first?.actions.count, 1)
        XCTAssertEqual(urls.items.first?.actions.first?.title, "Open Website")
        XCTAssertEqual(urls.items.first?.actions.first?.kind, .openURL)
        XCTAssertEqual(urls.items.first?.actions.first?.value, .text("https://github.com"))

        // TOTP and password copies go through the host clipboard with a 30 s clear.
        let totpItem = try XCTUnwrap(totp.items.first)
        try await provider.activate(totpItem, action: try XCTUnwrap(totpItem.primaryAction))
        let passwordItemForCopy = try XCTUnwrap(passwords.items.first)
        try await provider.activate(
            passwordItemForCopy,
            action: try XCTUnwrap(passwordItemForCopy.primaryAction)
        )
        XCTAssertEqual(bridge.textWrites.map(\.0), ["123456", "secret"])
        XCTAssertTrue(bridge.textWrites.allSatisfy { $0.1 && $0.2 == 30000 })
        XCTAssertTrue(bridge.notifications.contains("Copied securely; clipboard clears in 30 seconds"))

        // Rail metadata matches 2.24.1: one Bitwarden group with five children.
        let descriptors = host.providers.map(\.descriptor)
        XCTAssertEqual(descriptors.map(\.id), ["bitwarden"])
        let descriptor = try XCTUnwrap(descriptors.first)
        XCTAssertEqual(descriptor.group, ProviderGroup(id: "bitwarden", name: "Bitwarden", order: 20))
        XCTAssertEqual(descriptor.priority, 34)
        let entries = ProviderRail.entries(for: descriptors)
        let group = try XCTUnwrap(entries.first { $0.id == "group:bitwarden" })
        XCTAssertEqual(group.title, "Bitwarden")
        XCTAssertEqual(group.icon, "symbol:key.fill")
        XCTAssertEqual(group.children.map(\.id), ["bw", "bwu", "bwt", "bwn", "bwo"])
        XCTAssertEqual(group.children.map(\.trigger), ["bw", "bwu", "bwt", "bwn", "bwo"])
        XCTAssertEqual(group.children.map(\.title), ["Passwords", "Usernames", "TOTP", "Notes", "URLs"])
        XCTAssertEqual(group.children.map(\.icon), [
            "symbol:key.fill", "symbol:person.fill",
            "symbol:clock.badge.checkmark", "symbol:note.text", "symbol:globe",
        ])
        XCTAssertEqual(ProviderRail.railID(for: "bitwarden", in: entries), "group:bitwarden")
        for trigger in ["bw", "bwu", "bwt", "bwn", "bwo"] {
            let parsed = registry.parser.parse("/\(trigger) hello")
            XCTAssertEqual(parsed.providerID, "bitwarden")
            XCTAssertEqual(parsed.trigger, trigger)
        }
        XCTAssertEqual(registry.parser.parse("/bwn hello").text, "hello")

        await host.shutdownAll()
    }

    func testLoginRowAndPromptFlowThroughPluginHost() async throws {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try pluginBinary()
        let bundled = try installPlugin(root, binary: binary)
        let bin = try writeFakeBW(in: root, status: #"{"status":"unauthenticated","userEmail":"new@example.com"}"#)
        try configureEnvironment(root: root, bin: bin)
        let bridge = BitwardenIntegrationBridge(promptValues: ["new@example.com", "master-password"])
        let host = makeHost(root: root, bundled: bundled, paths: paths, store: store, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }

        let provider = try plugin(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))
        let loginResult = await registry.search(raw: "/bwu")
        let loginItem = try XCTUnwrap(loginResult.items.first)
        XCTAssertEqual(loginItem.id, "login")
        XCTAssertEqual(loginItem.title, "Log in to Bitwarden")
        XCTAssertEqual(loginItem.subtitle, "new@example.com · sign in without leaving Palette")
        XCTAssertEqual(loginItem.primaryAction?.id, "login")

        try await provider.activate(loginItem, action: try XCTUnwrap(loginItem.primaryAction))
        XCTAssertEqual(bridge.prompts.map(\.0), [.text, .secureText])
        XCTAssertEqual(bridge.prompts.map(\.1), ["Bitwarden email", "Bitwarden password for new@example.com"])
        XCTAssertTrue(bridge.notifications.contains("Bitwarden unlocked"))

        let after = await registry.search(raw: "/bwu")
        XCTAssertEqual(after.items.first?.title, "GitHub")
        await host.shutdownAll()
    }

    func testCapabilityOpsOverWireWithBundledPlugin() async throws {
        let root = try makeRoot()
        let binary = try pluginBinary()
        let item = itemsJSON().replacingOccurrences(of: "'", with: "'\\''")
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("bw")
        let listJSON = "[{\"id\":\"item-1\",\"name\":\"GitHub\",\"notes\":\"hello\",\"login\":{\"username\":\"u\",\"password\":\"p\",\"uris\":[{\"uri\":\"https://github.com\"}]}},{\"id\":\"note-1\",\"name\":\"Note\",\"notes\":\"secret note\"}]"
        try """
        #!/bin/sh
        case "$1" in
          status) printf '%s' '{"status":"locked","userEmail":"a@example.com"}' ;;
          unlock) printf '%s\\n' 'session-1' ;;
          list) printf '%s\\n' '\(listJSON.replacingOccurrences(of: "'", with: "'\\''"))' ;;
          get)
            if [ "$2" = "totp" ]; then printf '%s\\n' '654321'; else printf '%s\\n' '\(item)'; fi
            ;;
        esac
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        setenv("PATH", bin.path + ":" + (originalEnvironment["PATH"] ?? "/usr/bin:/bin"), 1)
        setenv("PALETTE_CACHE_DIR", root.appendingPathComponent("plugin-cache").path, 1)
        setenv("PALETTE_STATE_DIR", root.appendingPathComponent("plugin-state").path, 1)
        setenv("PALETTE_CONFIG_DIR", root.appendingPathComponent("config").path, 1)
        setenv("PALETTE_PLUGIN_ID", "bitwarden", 1)

        let process = Process()
        process.executableURL = binary
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        var environment = ProcessInfo.processInfo.environment
        environment["PALETTE_PLUGIN_ID"] = "bitwarden"
        process.environment = environment
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        let state = WireHostState()
        let box = ConnectionBox()
        let connection = PluginConnection(
            inputFD: stdoutPipe.fileHandleForReading.fileDescriptor,
            outputFD: stdinPipe.fileHandleForWriting.fileDescriptor
        )
        box.connection = connection
        connection.onMessage = { message in
            switch message {
            case .notification(let notification):
                if notification.method == "initialize" {
                    state.receiveInitialize(notification)
                }
            case .request(let request):
                state.record(request)
                Task { [connection] in
                    switch request.method {
                    case "prompt":
                        connection.sendResponse(id: request.id, result: .object([
                            "value": .string("master-password"),
                            "cancelled": .bool(false),
                        ]))
                    case "openTerminal":
                        connection.sendResponse(id: request.id, result: .object(["ok": .bool(true)]))
                    default:
                        connection.sendResponse(id: request.id, result: .object([:]))
                    }
                }
            case .response:
                break
            }
        }
        connection.start()
        let initialize = await state.waitForInitialize()
        XCTAssertEqual(initialize.params?["protocol"]?.intValue, 1)
        XCTAssertEqual(initialize.params?["plugin"]?["id"]?.stringValue, "bitwarden")
        let declared = initialize.params?["triggers"]?.arrayValue?.compactMap { $0["trigger"]?.stringValue }
        XCTAssertEqual(declared, ["bw", "bwu", "bwt", "bwn", "bwo"])

        let initResult = try await connection.sendRequest(method: "initialize", params: .object([
            "protocol": .int(1),
            "host": .object(["version": .string("3.0.0-test")]),
            "granted": .array(["clipboard", "notify", "terminal", "network"].map { .string($0) }),
            "capabilities": .array([.string("passwords")]),
            "triggers": .array([.object(["trigger": .string("bw"), "capability": .string("passwords")])]),
            "settings": .object([:]),
        ]))
        XCTAssertEqual(initResult["protocol"]?.intValue, 1)
        XCTAssertEqual(initResult["ok"]?.boolValue, true)

        let initialStatus = try await connection.sendRequest(method: "passwords.status")
        XCTAssertEqual(initialStatus["state"]?.stringValue, "locked")
        XCTAssertEqual(initialStatus["account"]?.stringValue, "a@example.com")

        let unlocked = try await connection.sendRequest(method: "passwords.unlock")
        XCTAssertEqual(unlocked["state"]?.stringValue, "ok")
        let hostRequests = state.hostRequests
        XCTAssertTrue(hostRequests.contains { $0.0 == "prompt" && $0.1?["kind"]?.stringValue == "secure_text" })

        let status = try await connection.sendRequest(method: "passwords.status")
        XCTAssertEqual(status["state"]?.stringValue, "ok")

        let list = try await connection.sendRequest(method: "passwords.list", params: .object(["query": .string("github")]))
        let rows: [JSONValue] = list["items"]?.arrayValue ?? []
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["id"]?.stringValue, "bw:item-1")
        XCTAssertEqual(rows.first?["secretKind"]?.stringValue, "password")

        let get = try await connection.sendRequest(method: "passwords.get", params: .object([
            "id": .string("bw:item-1"), "field": .string("password"),
        ]))
        XCTAssertEqual(get["value"]?.stringValue, "p")

        let totp = try await connection.sendRequest(method: "passwords.totp", params: .object(["id": .string("bw:item-1")]))
        XCTAssertEqual(totp["code"]?.stringValue, "654321")
        XCTAssertTrue((1...30).contains(totp["expiresIn"]?.intValue ?? 0))

        // No URL on this item, so open returns false without launching a browser.
        let open = try await connection.sendRequest(method: "passwords.open", params: .object(["id": .string("bw:note-1")]))
        XCTAssertEqual(open["ok"]?.boolValue, false)

        let unknown = try? await connection.sendRequest(method: "passwords.bogus")
        XCTAssertNil(unknown, "unknown capability op should return an error")
        try? stdinPipe.fileHandleForWriting.close()
    }
}
