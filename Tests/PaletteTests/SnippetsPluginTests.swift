import XCTest
import Foundation
import PaletteCore
import PalettePlatform
import PaletteRuntime
import PalettePluginSDK
import SnippetsPluginCore

private final class MemorySnippetsHost: SnippetsHost, @unchecked Sendable {
    private let lock = NSLock()
    private var clipboardValueStorage: String
    private var readCountStorage = 0
    private var writesStorage: [String] = []
    private var notificationsStorage: [String] = []
    var writeError: JSONRPCError?

    init(clipboard: String = "clipboard-value") {
        clipboardValueStorage = clipboard
    }

    func setClipboard(_ value: String) {
        lock.withLock { clipboardValueStorage = value }
    }

    func readClipboard() async throws -> String {
        lock.withLock {
            readCountStorage += 1
            return clipboardValueStorage
        }
    }

    func writeClipboard(_ text: String) async throws {
        if let writeError { throw writeError }
        lock.withLock { writesStorage.append(text) }
    }

    func notify(_ message: String) async throws {
        lock.withLock { notificationsStorage.append(message) }
    }

    var readCount: Int { lock.withLock { readCountStorage } }
    var writes: [String] { lock.withLock { writesStorage } }
    var notifications: [String] { lock.withLock { notificationsStorage } }
}

private final class SnippetsWireHost: @unchecked Sendable {
    private let lock = NSLock()
    private var connectionStorage: PluginConnection?
    private var initializeNotification: JSONRPCNotification?
    private var initializeWaiter: CheckedContinuation<JSONRPCNotification, Never>?
    private var hostRequestsStorage: [(String, JSONValue?)] = []
    private var clipboardText = "wire-clipboard"
    private var writeErrorStorage: JSONRPCError?
    private var notifyErrorStorage: JSONRPCError?

    var connection: PluginConnection? {
        get { lock.withLock { connectionStorage } }
        set { lock.withLock { connectionStorage = newValue } }
    }

    var hostRequests: [(String, JSONValue?)] { lock.withLock { hostRequestsStorage } }

    func setClipboard(_ value: String) {
        lock.withLock { clipboardText = value }
    }

    func setWriteError(_ error: JSONRPCError?) {
        lock.withLock { writeErrorStorage = error }
    }

    func setNotifyError(_ error: JSONRPCError?) {
        lock.withLock { notifyErrorStorage = error }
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
            let (clipboard, writeError, notifyError) = lock.withLock {
                hostRequestsStorage.append((request.method, request.params))
                return (clipboardText, writeErrorStorage, notifyErrorStorage)
            }
            guard let current else { return }
            Task {
                switch request.method {
                case "readClipboard":
                    current.sendResponse(id: request.id, result: .object([
                        "text": .string(clipboard),
                        "concealed": .bool(false),
                    ]))
                case "writeClipboard":
                    if let writeError {
                        current.sendError(id: request.id, error: writeError)
                    } else {
                        current.sendResponse(id: request.id, result: .object([:]))
                    }
                case "notify":
                    if let notifyError {
                        current.sendError(id: request.id, error: notifyError)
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

private final class SnippetsNoopBridge: HostBridge, @unchecked Sendable {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

final class SnippetsPluginTests: XCTestCase {
    // MARK: - Fixtures

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-snip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func pluginBinary(named name: String) throws -> URL {
        let root = repoRoot()
        let builds = [".build-m5d", ".build-m5", ".build"]
        let suffixes = [
            "debug/\(name)",
            "arm64-apple-darwin/debug/\(name)",
            "arm64-apple-macosx/debug/\(name)",
            "x86_64-apple-macosx/debug/\(name)",
        ]
        for build in builds {
            for suffix in suffixes {
                let candidate = root.appendingPathComponent("\(build)/\(suffix)")
                if FileManager.default.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        throw XCTSkip("\(name) executable not built; run `swift build --product \(name)`")
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func spawnedPlugin(
        binary: URL,
        configDir: URL
    ) throws -> (process: Process, connection: PluginConnection, host: SnippetsWireHost, stdin: Pipe, stdout: Pipe) {
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = configDir
        var environment = ProcessInfo.processInfo.environment
        environment["PALETTE_CONFIG_DIR"] = configDir.path
        environment["PALETTE_PLUGIN_ID"] = "snip"
        process.environment = environment
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            try? stdinPipe.fileHandleForWriting.close()
        }
        let host = SnippetsWireHost()
        let connection = PluginConnection(
            inputFD: stdoutPipe.fileHandleForReading.fileDescriptor,
            outputFD: stdinPipe.fileHandleForWriting.fileDescriptor
        )
        host.connection = connection
        connection.onMessage = { host.receive($0) }
        connection.start()
        return (process, connection, host, stdinPipe, stdoutPipe)
    }

    private func initializeWire(
        _ connection: PluginConnection,
        host: SnippetsWireHost,
        grantClipboard: Bool = true
    ) async throws -> JSONRPCNotification {
        let initialize = await host.waitForInitialize()
        XCTAssertEqual(initialize.params?["protocol"]?.intValue, 1)
        XCTAssertEqual(initialize.params?["plugin"]?["id"]?.stringValue, "snip")
        XCTAssertEqual(initialize.params?["plugin"]?["name"]?.stringValue, "Snippets")
        XCTAssertEqual(initialize.params?["plugin"]?["version"]?.stringValue, "3.0.0")
        XCTAssertEqual(initialize.params?["capabilities"]?.arrayValue?.compactMap(\.stringValue), ["snippets"])
        let triggers = initialize.params?["triggers"]?.arrayValue ?? []
        XCTAssertEqual(triggers.compactMap { $0["trigger"]?.stringValue }, ["snip"])
        XCTAssertEqual(triggers.first?["capability"]?.stringValue, "snippets")

        var granted = ["clipboard", "notify", "files.read", "files.write"]
        if !grantClipboard {
            granted.removeAll { $0 == "clipboard" }
        }
        let result = try await connection.sendRequest(method: "initialize", params: .object([
            "protocol": .int(1),
            "host": .object(["version": .string("3.0.0-test")]),
            "granted": .array(granted.map { .string($0) }),
            "capabilities": .array([.string("snippets")]),
            "triggers": .array([.object(["trigger": .string("snip"), "capability": .string("snippets")])]),
            "settings": .object([:]),
        ]))
        XCTAssertEqual(result["protocol"]?.intValue, 1)
        XCTAssertEqual(result["ok"]?.boolValue, true)
        return initialize
    }

    private func search(
        _ connection: PluginConnection,
        query: String,
        bound: Bool = true,
        id: String = "h-search"
    ) async throws -> JSONValue {
        try await connection.sendRequest(method: "search", params: .object([
            "id": .string(id),
            "query": .string(query),
            "hints": .object([
                "trigger": .string("snip"),
                "capability": .string("snippets"),
                "bound": .bool(bound),
            ]),
            "limit": .int(20),
        ]))
    }

    // MARK: - Core

    func testLoadSearchRankingAndRowShape() async throws {
        let root = try makeRoot()
        let fileURL = root.appendingPathComponent("snippets.toml")
        try write("""
        [[snippet]]
        title = "Signature"
        keywords = ["mail", "signature"]
        text = "Best,\\n{{user}}\\n{{clipboard}}"
        language = "markdown"

        [[snippet]]
        title = "Deploy"
        keywords = ["deploy"]
        text = "kubectl apply -f k8s.yaml"
        """, to: fileURL)
        let core = SnippetsCore(fileURL: fileURL)
        let loaded = core.load()
        XCTAssertEqual(loaded.map(\.id), ["0-Signature", "1-Deploy"])
        XCTAssertEqual(loaded[0].title, "Signature")
        XCTAssertEqual(loaded[0].keywords, ["mail", "signature"])
        XCTAssertEqual(loaded[0].language, "markdown")
        XCTAssertNil(loaded[1].language)

        let host = MemorySnippetsHost(clipboard: "copied")
        let rows = try await core.search(query: "", isBound: true, host: host)
        XCTAssertEqual(rows.map(\.id), ["snip:0-Signature", "snip:1-Deploy"])
        let signature = rows[0]
        let expanded = SnippetExpansion.expand("Best,\n{{user}}\n{{clipboard}}", clipboard: "copied")
        XCTAssertEqual(signature.title, "Signature")
        XCTAssertEqual(signature.icon, .symbol("text.badge"))
        XCTAssertEqual(signature.badge, "SNIPPET")
        XCTAssertEqual(signature.score, 1_000)
        XCTAssertEqual(signature.preview, .text(expanded))
        XCTAssertEqual(signature.body, "Best,\n{{user}}\n{{clipboard}}")
        XCTAssertEqual(signature.language, "markdown")
        XCTAssertEqual(signature.placeholders, ["user", "clipboard"])
        XCTAssertEqual(signature.actions.map(\.id), ["snippet-paste", "snippet-copy", "snippet-raw", "snippet-scratch"])
        XCTAssertEqual(signature.actions.map(\.kind), ["paste_text", "custom", "custom", "custom"])
        XCTAssertEqual(signature.actions[0].value, .string(expanded))
        XCTAssertEqual(signature.actions[1].value, .string("Best,\n{{user}}\n{{clipboard}}"))
        XCTAssertEqual(host.readCount, 1)

        // No clipboard placeholder: host clipboard is not read.
        let deployHost = MemorySnippetsHost(clipboard: "ignored")
        let filtered = try await core.search(query: "deploy", isBound: true, host: deployHost)
        XCTAssertEqual(filtered.map(\.id), ["snip:1-Deploy"])
        XCTAssertEqual(deployHost.readCount, 0)
        let empty = try await core.search(query: "no-such-snippet", isBound: true, host: deployHost)
        XCTAssertTrue(empty.isEmpty)
    }

    func testSetupRowParityAndPlaceholders() async throws {
        let root = try makeRoot()
        let fileURL = root.appendingPathComponent("snippets.toml")
        let core = SnippetsCore(fileURL: fileURL)
        let host = MemorySnippetsHost()

        let unbound = try await core.search(query: "", isBound: false, host: host)
        XCTAssertTrue(unbound.isEmpty)
        let bound = try await core.search(query: "", isBound: true, host: host)
        XCTAssertEqual(bound.count, 1)
        let setup = try XCTUnwrap(bound.first)
        XCTAssertEqual(setup.id, "snip:setup")
        XCTAssertEqual(setup.title, "Add a snippet")
        XCTAssertEqual(setup.subtitle, "Create \(fileURL.path)")
        XCTAssertEqual(setup.icon, .symbol("doc.badge.plus"))
        XCTAssertEqual(setup.badge, "SETUP")
        XCTAssertEqual(setup.score, 10_000)
        XCTAssertEqual(setup.preview, .text(SnippetsCore.example))
        XCTAssertEqual(setup.actions.count, 1)
        XCTAssertEqual(setup.actions[0].id, "open")
        XCTAssertEqual(setup.actions[0].title, "Open Snippets File")
        XCTAssertEqual(setup.actions[0].kind, "open_path_with")
        XCTAssertEqual(
            setup.actions[0].value,
            .object(["path": .string(fileURL.path), "create": .string("true")])
        )

        XCTAssertEqual(
            SnippetsCore.placeholders(in: "{{date}} {{uuid}} {{date}} {{unknown}} {{clipboard}}"),
            ["date", "uuid", "clipboard"]
        )
    }

    func testInvokeCopyExpandedRawAndHostErrors() async throws {
        let root = try makeRoot()
        let core = SnippetsCore(fileURL: root.appendingPathComponent("snippets.toml"))
        let host = MemorySnippetsHost(clipboard: "clip-val")

        let copyResult = try await core.invoke(
            actionID: "snippet-copy",
            actionValue: .string("Best {{clipboard}} {{date}}"),
            host: host
        )
        XCTAssertTrue(copyResult.ok)
        XCTAssertNil(copyResult.message)
        XCTAssertEqual(host.readCount, 1)
        XCTAssertEqual(host.writes.count, 1)
        XCTAssertEqual(
            host.writes[0],
            SnippetExpansion.expand("Best {{clipboard}} {{date}}", clipboard: "clip-val")
        )
        XCTAssertEqual(host.notifications, ["Snippet copied"])

        _ = try await core.invoke(actionID: "snippet-raw", actionValue: .string("raw {{clipboard}}"), host: host)
        XCTAssertEqual(host.readCount, 1, "raw copy must not expand or read the clipboard")
        XCTAssertEqual(host.writes.last, "raw {{clipboard}}")
        XCTAssertEqual(host.notifications, ["Snippet copied", "Snippet copied"])

        // Host routing ignores snippet-scratch (the kernel handles it).
        _ = try await core.invoke(actionID: "snippet-scratch", actionValue: .string("x"), host: host)
        XCTAssertEqual(host.writes.count, 2)

        host.writeError = JSONRPCError(code: .permissionDenied, message: "Permission 'clipboard' was denied")
        do {
            _ = try await core.invoke(actionID: "snippet-copy", actionValue: .string("x"), host: host)
            XCTFail("denied clipboard write must propagate")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.permissionDenied.rawValue)
        }
    }

    func testCapabilityListExpandAndSaveRoundTrip() async throws {
        let root = try makeRoot()
        let fileURL = root.appendingPathComponent("config/nested/snippets.toml")
        let core = SnippetsCore(fileURL: fileURL)
        let host = MemorySnippetsHost(clipboard: "cap-clip")

        // Save creates missing directories and escapes adversarial text.
        let trickyText = "line1\nline2\t\"quoted\" \\ back\r\ncontrol \u{01} ünïcode"
        let saved = try core.capabilitySave(params: .object([
            "title": .string("  Saved Snippet  "),
            "keywords": .array([.string("one"), .string("two")]),
            "text": .string(trickyText),
            "language": .string("swift"),
        ]))
        XCTAssertEqual(saved["ok"]?.boolValue, true)
        XCTAssertEqual(saved["id"]?.stringValue, "0-Saved Snippet")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let onDisk = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(onDisk.contains("title = \"Saved Snippet\""), onDisk)

        let reloaded = SnippetsCore(fileURL: fileURL).load()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded[0].title, "Saved Snippet")
        XCTAssertEqual(reloaded[0].keywords, ["one", "two"])
        XCTAssertEqual(reloaded[0].text, trickyText)
        XCTAssertEqual(reloaded[0].language, "swift")

        // Update by row-style id; omitted keywords/language are preserved.
        let updated = try core.capabilitySave(params: .object([
            "id": .string("snip:0-Saved Snippet"),
            "title": .string("Renamed"),
            "text": .string("body {{clipboard}}"),
        ]))
        XCTAssertEqual(updated["id"]?.stringValue, "0-Renamed")
        let afterUpdate = core.load()
        XCTAssertEqual(afterUpdate.count, 1)
        XCTAssertEqual(afterUpdate[0].title, "Renamed")
        XCTAssertEqual(afterUpdate[0].keywords, ["one", "two"])
        XCTAssertEqual(afterUpdate[0].language, "swift")

        // Append without id; clear language with an empty string.
        let appended = try core.capabilitySave(params: .object([
            "title": .string("Second"),
            "text": .string("plain"),
            "language": .string(""),
        ]))
        XCTAssertEqual(appended["id"]?.stringValue, "1-Second")
        XCTAssertEqual(core.load().count, 2)

        let list = try await core.capabilityList(
            params: .object(["query": .string("renamed"), "limit": .int(10)]),
            host: host
        )
        let items = list["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["id"]?.stringValue, "snip:0-Renamed")
        XCTAssertEqual(items.first?["body"]?.stringValue, "body {{clipboard}}")
        XCTAssertEqual(items.first?["language"]?.stringValue, "swift")
        XCTAssertEqual(items.first?["placeholders"]?.arrayValue?.compactMap(\.stringValue), ["clipboard"])
        XCTAssertEqual(items.first?["preview"]?["value"]?.stringValue, "body cap-clip")

        let limited = try await core.capabilityList(
            params: .object(["limit": .int(1)]),
            host: host
        )
        XCTAssertEqual(limited["items"]?.arrayValue?.count, 1)

        let expanded = try await core.capabilityExpand(
            params: .object(["id": .string("snip:0-Renamed"), "clipboard": .string("explicit")]),
            host: host
        )
        XCTAssertEqual(expanded["text"]?.stringValue, "body explicit")
        let expandedText = try await core.capabilityExpand(
            params: .object(["text": .string("{{clipboard}}!"), "clipboard": .string("")]),
            host: host
        )
        XCTAssertEqual(expandedText["text"]?.stringValue, "!")

        do {
            _ = try await core.capabilityExpand(params: .object([:]), host: host)
            XCTFail("expand without id/text must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
        do {
            _ = try await core.capabilityExpand(
                params: .object(["id": .string("missing")]),
                host: host
            )
            XCTFail("unknown id must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
        do {
            _ = try core.capabilitySave(params: .object(["title": .string("x")]))
            XCTFail("save without text must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }

        // A malformed file is reported and never overwritten.
        let badURL = root.appendingPathComponent("bad.toml")
        try write("not = [valid toml", to: badURL)
        let badCore = SnippetsCore(fileURL: badURL)
        do {
            _ = try badCore.capabilitySave(params: .object([
                "title": .string("x"), "text": .string("y"),
            ]))
            XCTFail("save must refuse to overwrite malformed TOML")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.internalError.rawValue)
        }
        XCTAssertEqual(try String(contentsOf: badURL, encoding: .utf8), "not = [valid toml")
    }

    // MARK: - Manifest and descriptor parity

    func testManifestAndDescriptorMatchOldProvider() async throws {
        let binary = try pluginBinary(named: "SnippetsPlugin")
        let root = try makeRoot()
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let pluginDir = bundled.appendingPathComponent("snip", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let resourceManifest = repoRoot().appendingPathComponent("Resources/Plugins/snip/plugin.toml")
        try FileManager.default.copyItem(at: resourceManifest, to: pluginDir.appendingPathComponent("plugin.toml"))
        let targetBinary = pluginDir.appendingPathComponent("snippets-plugin")
        try FileManager.default.copyItem(at: binary, to: targetBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)

        let result = PluginManifestLoader.load(fromDirectory: pluginDir, isBundled: true)
        XCTAssertTrue(result.isValid, "\(result.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(result.manifest)
        XCTAssertEqual(manifest.id, "snip")
        XCTAssertEqual(manifest.name, "Snippets")
        XCTAssertEqual(manifest.version, "3.0.0")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.entry, ["./snippets-plugin"])
        XCTAssertEqual(manifest.capabilities, ["snippets"])
        XCTAssertEqual(manifest.permissions, ["clipboard", "notify", "files.read", "files.write"])
        XCTAssertEqual(manifest.priority, 59)
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["snip"])
        XCTAssertEqual(manifest.triggers.first?.capability, "snippets")
        XCTAssertEqual(manifest.triggers.first?.label, "Snippets")
        XCTAssertEqual(manifest.triggers.first?.shortName, "Snippets")
        XCTAssertEqual(manifest.triggers.first?.icon, "doc.text")

        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let store = try PluginStore(path: paths.stateDir.appendingPathComponent("plugins.db").path)
        let host = PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: SnippetsNoopBridge(),
            consent: { _ in .allow }
        )
        addTeardownBlock { await host.shutdownAll() }
        let provider = try XCTUnwrap(host.providers.first { $0.descriptor.id == "snip" })
        let descriptor = provider.descriptor
        XCTAssertEqual(descriptor.name, "Snippets")
        XCTAssertEqual(descriptor.trigger, "snip")
        XCTAssertEqual(descriptor.priority, 59)
        XCTAssertEqual(descriptor.icon, "symbol:doc.text")
        XCTAssertNil(descriptor.group)
        XCTAssertEqual(descriptor.capabilities, ["snippets"])
        XCTAssertEqual(descriptor.triggerDescriptors, [
            ProviderTriggerDescriptor(id: "snip", trigger: "snip", title: "Snippets", icon: "symbol:doc.text"),
        ])
    }

    // MARK: - Over the wire

    func testSearchInvokeCapabilityOpsAndSetupOverWire() async throws {
        let binary = try pluginBinary(named: "SnippetsPlugin")
        let root = try makeRoot()
        let configDir = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let snippetsURL = configDir.appendingPathComponent("snippets.toml")
        try write("""
        [[snippet]]
        title = "Signature"
        keywords = ["mail"]
        text = "Best, {{clipboard}} {{user}}"
        language = "markdown"
        """, to: snippetsURL)

        let spawned = try spawnedPlugin(binary: binary, configDir: configDir)
        _ = try await initializeWire(spawned.connection, host: spawned.host)

        let result = try await search(spawned.connection, query: "")
        let items = result["items"]?.arrayValue ?? []
        XCTAssertEqual(result["partial"]?.boolValue, false)
        XCTAssertEqual(items.count, 1)
        let row = try XCTUnwrap(items.first)
        let expanded = SnippetExpansion.expand("Best, {{clipboard}} {{user}}", clipboard: "wire-clipboard")
        XCTAssertEqual(row["id"]?.stringValue, "snip:0-Signature")
        XCTAssertEqual(row["title"]?.stringValue, "Signature")
        XCTAssertEqual(row["subtitle"]?.stringValue, "Best, {{clipboard}} {{user}}")
        XCTAssertEqual(row["icon"]?["type"]?.stringValue, "symbol")
        XCTAssertEqual(row["icon"]?["value"]?.stringValue, "text.badge")
        XCTAssertEqual(row["badge"]?.stringValue, "SNIPPET")
        XCTAssertEqual(row["score"]?.doubleValue, 1_000)
        XCTAssertEqual(row["preview"]?["type"]?.stringValue, "text")
        XCTAssertEqual(row["preview"]?["value"]?.stringValue, expanded)
        XCTAssertEqual(row["body"]?.stringValue, "Best, {{clipboard}} {{user}}")
        XCTAssertEqual(row["language"]?.stringValue, "markdown")
        XCTAssertEqual(row["placeholders"]?.arrayValue?.compactMap(\.stringValue), ["clipboard", "user"])
        let actions = row["actions"]?.arrayValue ?? []
        XCTAssertEqual(actions.compactMap { $0["id"]?.stringValue }, [
            "snippet-paste", "snippet-copy", "snippet-raw", "snippet-scratch",
        ])
        XCTAssertEqual(actions.compactMap { $0["kind"]?.stringValue }, [
            "paste_text", "custom", "custom", "custom",
        ])
        XCTAssertEqual(actions.first?["value"]?.stringValue, expanded)
        XCTAssertEqual(actions[2]["value"]?.stringValue, "Best, {{clipboard}} {{user}}")
        XCTAssertTrue(spawned.host.hostRequests.contains { request in
            request.0 == "readClipboard" && request.1?["kind"]?.stringValue == "text"
        })

        // Custom invoke copies expanded text through the host clipboard and notifies.
        let copyInvoke = try await spawned.connection.sendRequest(method: "invoke", params: .object([
            "id": .string("h-invoke-copy"),
            "action": .object([
                "id": .string("snippet-copy"),
                "kind": .string("custom"),
                "value": .string("Best, {{clipboard}} {{user}}"),
            ]),
            "item": .object([
                "id": .string("snip:0-Signature"),
                "title": .string("Signature"),
            ]),
        ]))
        XCTAssertEqual(copyInvoke["ok"]?.boolValue, true)
        XCTAssertNil(copyInvoke["message"]?.stringValue)
        let writeCalls = spawned.host.hostRequests.filter { $0.0 == "writeClipboard" }
        XCTAssertEqual(writeCalls.count, 1)
        XCTAssertEqual(writeCalls.last?.1?["text"]?.stringValue, expanded)
        XCTAssertEqual(writeCalls.last?.1?["concealed"]?.boolValue, false)
        XCTAssertNil(writeCalls.last?.1?["clearAfterMs"])
        XCTAssertTrue(spawned.host.hostRequests.contains {
            $0.0 == "notify" && $0.1?["message"]?.stringValue == "Snippet copied"
        })

        // Raw copy skips expansion.
        _ = try await spawned.connection.sendRequest(method: "invoke", params: .object([
            "id": .string("h-invoke-raw"),
            "action": .object([
                "id": .string("snippet-raw"),
                "kind": .string("custom"),
                "value": .string("raw {{clipboard}}"),
            ]),
            "item": .object(["id": .string("snip:0-Signature"), "title": .string("Signature")]),
        ]))
        let rawWrite = spawned.host.hostRequests.filter { $0.0 == "writeClipboard" }.last
        XCTAssertEqual(rawWrite?.1?["text"]?.stringValue, "raw {{clipboard}}")

        // Capability operations: list, expand, save.
        let list = try await spawned.connection.sendRequest(method: "snippets.list", params: .object([
            "query": .string("sign"),
            "limit": .int(5),
        ]))
        XCTAssertEqual(list["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(list["items"]?.arrayValue?.first?["id"]?.stringValue, "snip:0-Signature")

        let expand = try await spawned.connection.sendRequest(method: "snippets.expand", params: .object([
            "id": .string("snip:0-Signature"),
            "clipboard": .string("override"),
        ]))
        XCTAssertEqual(
            expand["text"]?.stringValue,
            SnippetExpansion.expand("Best, {{clipboard}} {{user}}", clipboard: "override")
        )

        let saved = try await spawned.connection.sendRequest(method: "snippets.save", params: .object([
            "title": .string("Saved Snippet"),
            "keywords": .array([.string("k1"), .string("k2")]),
            "text": .string("multi\nline \"quoted\" {{date}}"),
            "language": .string("swift"),
        ]))
        XCTAssertEqual(saved["ok"]?.boolValue, true)
        XCTAssertEqual(saved["id"]?.stringValue, "1-Saved Snippet")
        let savedText = try String(contentsOf: snippetsURL, encoding: .utf8)
        XCTAssertTrue(savedText.contains("[[snippet]]"), savedText)
        XCTAssertTrue(savedText.contains("title = \"Saved Snippet\""), savedText)
        XCTAssertTrue(savedText.contains("language = \"swift\""), savedText)
        let savedExpand = try await spawned.connection.sendRequest(method: "snippets.expand", params: .object([
            "text": .string("x {{clipboard}}"),
            "clipboard": .string("c"),
        ]))
        XCTAssertEqual(savedExpand["text"]?.stringValue, "x c")

        do {
            _ = try await spawned.connection.sendRequest(method: "snippets.expand", params: .object([:]))
            XCTFail("invalid capability params must error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }

        // Setup row when the file is empty, and nothing unbound.
        try FileManager.default.removeItem(at: snippetsURL)
        let unbound = try await search(spawned.connection, query: "", bound: false, id: "h-unbound")
        XCTAssertEqual(unbound["items"]?.arrayValue?.count, 0)
        let bound = try await search(spawned.connection, query: "", bound: true, id: "h-bound")
        let setup = try XCTUnwrap(bound["items"]?.arrayValue?.first)
        XCTAssertEqual(setup["id"]?.stringValue, "snip:setup")
        XCTAssertEqual(setup["title"]?.stringValue, "Add a snippet")
        XCTAssertEqual(setup["badge"]?.stringValue, "SETUP")
        XCTAssertEqual(setup["preview"]?["type"]?.stringValue, "text")
        XCTAssertTrue(setup["preview"]?["value"]?.stringValue?.contains("[[snippet]]") == true)
        let setupAction = try XCTUnwrap(setup["actions"]?.arrayValue?.first)
        XCTAssertEqual(setupAction["kind"]?.stringValue, "open_path_with")
        XCTAssertEqual(setupAction["value"]?["path"]?.stringValue, snippetsURL.path)
        XCTAssertEqual(setupAction["value"]?["create"]?.stringValue, "true")

        // Denied clipboard permission surfaces as -32001.
        spawned.host.setWriteError(JSONRPCError(code: .permissionDenied, message: "Permission 'clipboard' was denied"))
        do {
            _ = try await spawned.connection.sendRequest(method: "invoke", params: .object([
                "id": .string("h-denied"),
                "action": .object([
                    "id": .string("snippet-raw"),
                    "kind": .string("custom"),
                    "value": .string("secret"),
                ]),
                "item": .object(["id": .string("snip:0-Signature"), "title": .string("Signature")]),
            ]))
            XCTFail("denied clipboard must propagate")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.permissionDenied.rawValue)
            XCTAssertTrue(error.message.contains("clipboard"))
        }
        try? spawned.stdin.fileHandleForWriting.close()
    }
}
