import XCTest
import Foundation
import PaletteCore

private struct AgentBackendCall: Equatable {
    var method: String
    var params: JSONValue
    var clientName: String?
}

/// Minimal socket backend for CLI agent/app-command tests. Only the generic
/// agent methods are exercised; legacy protocol methods return tiny dummies.
private final class AgentCommandBackend: PaletteSocketBackend, PaletteAgentSocketBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [AgentBackendCall] = []
    private var responses: [String: JSONValue] = [:]
    private var errors: [String: JSONRPCError] = [:]

    func setResponse(_ value: JSONValue, for method: String) {
        lock.lock()
        responses[method] = value
        lock.unlock()
    }

    func setError(_ error: JSONRPCError, for method: String) {
        lock.lock()
        errors[method] = error
        lock.unlock()
    }

    var recordedCalls: [AgentBackendCall] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var lastCall: AgentBackendCall? {
        recordedCalls.last
    }

    func handleAgentMethod(
        _ method: String,
        params: JSONValue,
        client: PaletteClientInfo?
    ) async throws -> JSONValue {
        lock.lock()
        calls.append(AgentBackendCall(method: method, params: params, clientName: client?.name))
        let error = errors[method]
        let response = responses[method]
        lock.unlock()
        if let error {
            throw error
        }
        return response ?? .object(["ok": .bool(true)])
    }

    // MARK: PaletteSocketBackend dummies

    func initialize(client: PaletteClientInfo) async throws -> PaletteSocketInitializeResult {
        PaletteSocketInitializeResult(
            protocolVersion: PaletteSocketProtocol.version,
            version: "3.1.0-beta.1-test",
            capabilities: ["snippets", "bookmarks", "webapps", "cron", "agent"]
        )
    }

    func search(_ request: PaletteSearchRequest) async throws -> PaletteSearchResponse {
        PaletteSearchResponse(items: [], parsed: PaletteParsedQuery(scope: "global", text: request.query))
    }

    func watch(_ request: PaletteSearchRequest, emit: @escaping @Sendable (PaletteWatchUpdate) -> Void) async throws {}

    func action(item: JSONValue, action: String?) async throws -> PaletteActionResult {
        PaletteActionResult(ok: true, message: "ok")
    }

    func pluginsList() async throws -> PalettePluginsListResponse {
        PalettePluginsListResponse(plugins: [], diagnostics: [])
    }

    func pluginsEnable(id: String) async throws -> PalettePluginMutationResponse {
        PalettePluginMutationResponse(ok: true)
    }

    func pluginsDisable(id: String) async throws -> PalettePluginMutationResponse {
        PalettePluginMutationResponse(ok: true)
    }

    func pluginsValidate(path: String?) async throws -> PalettePluginValidationResponse {
        PalettePluginValidationResponse(diagnostics: [])
    }

    func clipboardRead(kind: String?, concealedOk: Bool) async throws -> ClipboardReadResult {
        ClipboardReadResult(text: nil, base64: nil, concealed: false)
    }

    func clipboardWrite(text: String?, base64: String?, concealed: Bool, clearAfterMs: Int?) async throws {}

    func themeCurrent() async throws -> String? { nil }

    func themeList() async throws -> [String] { [] }

    func themeApply(id: String) async throws -> Bool { true }
}

final class PaletteCLITests: XCTestCase {
    // MARK: Helpers

    private func makeTempDirectory(_ label: String = "palette-cli-tests") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makePaths(root: URL) -> PalettePaths {
        PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
    }

    private func startServer(
        backend: FakeSocketBackend = FakeSocketBackend()
    ) throws -> (server: PaletteSocketServer, socket: URL) {
        // sockaddr_un caps sun_path at 104 bytes, so keep test socket paths short.
        let name = String(UUID().uuidString.prefix(8)).lowercased()
        let directory = URL(fileURLWithPath: "/tmp/palette-cli-m6-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }
        return (server, socket)
    }

    private func startAgentServer(
        backend: AgentCommandBackend
    ) throws -> (server: PaletteSocketServer, socket: URL) {
        let name = String(UUID().uuidString.prefix(8)).lowercased()
        let directory = URL(fileURLWithPath: "/tmp/palette-cli-agent-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }
        return (server, socket)
    }

    private func createdPluginPath(from result: CLIResult) -> String? {
        guard let line = result.stdout.first(where: { $0.hasPrefix("Created ") }),
              let range = line.range(of: " at ") else { return nil }
        return String(line[range.upperBound...])
    }

    private struct CLIResult {
        var code: Int32
        var stdout: [String]
        var stderr: [String]
    }

    private func runCLI(
        _ arguments: [String],
        socketPath: URL? = nil,
        paths: PalettePaths? = nil,
        skillsDirectory: URL? = nil
    ) -> CLIResult {
        let stdout = TestBox<[String]>([])
        let stderr = TestBox<[String]>([])
        let code = PaletteCLI.run(
            arguments: arguments,
            socketPath: socketPath,
            paths: paths,
            stdout: { line in stdout.withLock { $0.append(line) } },
            stderr: { line in stderr.withLock { $0.append(line) } },
            skillsDirectory: skillsDirectory
        )
        return CLIResult(code: code, stdout: stdout.current, stderr: stderr.current)
    }

    private func assertUsageError(
        _ arguments: [String],
        contains text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try PaletteCLI.parse(arguments: arguments), file: file, line: line) { error in
            guard let usage = error as? PaletteCLIUsageError else {
                return XCTFail("expected PaletteCLIUsageError for \(arguments), got \(error)", file: file, line: line)
            }
            XCTAssertTrue(usage.message.contains(text), "\(usage.message) should contain \(text)", file: file, line: line)
        }
    }

    // MARK: Parsing

    func testParseValidCommands() throws {
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["-h"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["search", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "validate", "-h"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["action", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["watch", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["mcp", "--help"]), .help)

        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "github pr"]),
            .search(query: "github pr", json: false, limit: nil, trigger: nil)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "github pr", "--json", "--limit", "20", "--trigger", "ghp"]),
            .search(query: "github pr", json: true, limit: 20, trigger: "ghp")
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "--limit=5", "--trigger=/ghp", "q"]),
            .search(query: "q", json: false, limit: 5, trigger: "ghp")
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", "--", "--literal"]),
            .search(query: "--literal", json: false, limit: nil, trigger: nil)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["search", ""]),
            .search(query: "", json: false, limit: nil, trigger: nil)
        )

        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["action", "gh:pr:1842", "--action", "open"]),
            .action(item: "gh:pr:1842", action: "open")
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["action", "--action=open", #"{"id":"row"}"#]),
            .action(item: #"{"id":"row"}"#, action: "open")
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["watch", "stream"]), .watch(query: "stream"))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["watch", ""]), .watch(query: ""))

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "list"]), .pluginsList)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "validate"]), .pluginsValidate(path: nil))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "validate", "/tmp/p"]), .pluginsValidate(path: "/tmp/p"))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "enable", "bw"]), .pluginsEnable(id: "bw"))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "disable", "bw"]), .pluginsDisable(id: "bw"))
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "install", "git+https://example.com/p.git", "--ref", "v1", "--force"]),
            .pluginsInstall(spec: "git+https://example.com/p.git", ref: "v1", force: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "install", "--force", "git+file:///tmp/p"]),
            .pluginsInstall(spec: "git+file:///tmp/p", ref: nil, force: true)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["mcp"]), .mcp)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "list"]), .skillsList)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "path"]), .skillsPath)
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: [
                "skills", "install", "palette", "palette-plugin", "--dir", "/tmp/skills", "--force",
            ]),
            .skillsInstall(names: ["palette", "palette-plugin"], directory: "/tmp/skills", force: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["skills", "install", "--dir=/tmp/skills", "palette"]),
            .skillsInstall(names: ["palette"], directory: "/tmp/skills", force: false)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["skills", "install", "--help"]), .help)

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["agent", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["agent", "list"]), .agentList(json: false))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["agent", "list", "--json"]), .agentList(json: true))
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["agent", "allow", "snippets.write", "cron.run"]),
            .agentAllow(capabilities: [.snippetsWrite, .cronRun])
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["agent", "deny", "bookmarks.write"]),
            .agentDeny(capabilities: [.bookmarksWrite])
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["agent", "revoke", "webapps.write"]),
            .agentRevoke(capabilities: [.webappsWrite])
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["agent", "audit", "--limit", "10", "--json"]),
            .agentAudit(limit: 10, json: true)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["agent", "audit"]), .agentAudit(limit: nil, json: false))

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["snippets", "--help"]), .help)
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["snippets", "list"]), .snippetsList(json: false))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["snippets", "list", "--json"]), .snippetsList(json: true))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["snippets", "get", "0-Deploy", "--json"]), .snippetsGet(id: "0-Deploy", json: true))
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["snippets", "save", "--title", "Deploy", "--text", "make deploy"]),
            .snippetsSave(id: nil, title: "Deploy", text: "make deploy", textFile: nil, keywords: [], language: nil, json: false)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: [
                "snippets", "save", "--id", "0-Deploy", "--title", "Deploy", "--text-file", "/tmp/snippet.txt",
                "--keywords", "ci, deploy ,,ops", "--language", "sh", "--json",
            ]),
            .snippetsSave(
                id: "0-Deploy",
                title: "Deploy",
                text: nil,
                textFile: "/tmp/snippet.txt",
                keywords: ["ci", "deploy", "ops"],
                language: "sh",
                json: true
            )
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["snippets", "save", "--title", "T", "--text="]),
            .snippetsSave(id: nil, title: "T", text: "", textFile: nil, keywords: [], language: nil, json: false)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["snippets", "delete", "0-Deploy"]), .snippetsDelete(id: "0-Deploy", json: false))

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["bookmarks", "list"]), .bookmarksList(json: false))
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["bookmarks", "add", "Docs", "https://example.com", "--browser", "safari", "--keywords", "docs,ref", "--json"]),
            .bookmarksAdd(name: "Docs", url: "https://example.com", browser: "safari", keywords: ["docs", "ref"], json: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["bookmarks", "remove", "https://example.com"]),
            .bookmarksRemove(url: "https://example.com", json: false)
        )

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["webapps", "list", "--json"]), .webappsList(json: true))
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["webapps", "add", "https://example.com", "--name", "Example", "--shortcut", "ctrl+alt+e"]),
            .webappsAdd(url: "https://example.com", name: "Example", shortcut: "ctrl+alt+e", json: false)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["webapps", "remove", "w1"]), .webappsRemove(id: "w1", json: false))

        XCTAssertEqual(try PaletteCLI.parse(arguments: ["cron", "list"]), .cronList(json: false))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["cron", "run", "backup", "--json"]), .cronRun(id: "backup", json: true))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["cron", "enable", "backup"]), .cronEnable(id: "backup", json: false))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["cron", "disable", "backup"]), .cronDisable(id: "backup", json: false))
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["cron", "remove", "backup"]), .cronRemove(id: "backup", json: false))

        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "new", "com.example.demo", "--name", "Demo", "--template", "swift", "--dir", "/tmp", "--force"]),
            .pluginsNew(id: "com.example.demo", name: "Demo", template: .swift, parentDirectory: "/tmp", force: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "new", "com.example.demo"]),
            .pluginsNew(id: "com.example.demo", name: nil, template: .python, parentDirectory: nil, force: false)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: [
                "plugins", "test", "./demo", "--query", "hello", "--trigger", "/hash", "--action", "open",
                "--allow", "clipboard", "--allow=files", "--timeout", "2.5",
            ]),
            .pluginsTest(path: "./demo", query: "hello", actionID: "open", trigger: "hash", allow: ["clipboard", "files"], timeout: 2.5)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: [
                "plugins", "test", "./demo", "--query", "hello", "--action", "open",
                "--allow", "clipboard", "--allow=files", "--timeout", "2.5",
            ]),
            .pluginsTest(path: "./demo", query: "hello", actionID: "open", trigger: nil, allow: ["clipboard", "files"], timeout: 2.5)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "test", "./demo"]),
            .pluginsTest(path: "./demo", query: "test", actionID: nil, trigger: nil, allow: [], timeout: 5)
        )
        XCTAssertEqual(try PaletteCLI.parse(arguments: ["plugins", "doctor"]), .pluginsDoctor)
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "link", "./demo", "--force"]),
            .pluginsLink(path: "./demo", force: true)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "new", "com.example.cmd", "--template", "command"]),
            .pluginsNew(id: "com.example.cmd", name: nil, template: .command, parentDirectory: nil, force: false)
        )
        XCTAssertEqual(
            try PaletteCLI.parse(arguments: ["plugins", "install", "git+file:///tmp/p", "--rev", "a1b2c3d"]),
            .pluginsInstall(spec: "git+file:///tmp/p", ref: "a1b2c3d", force: false)
        )
    }

    func testParseInvalidCommands() {
        assertUsageError([], contains: "Missing command")
        assertUsageError(["bogus"], contains: "Unknown command: bogus")
        assertUsageError(["search"], contains: "Missing search query")
        assertUsageError(["search", "a", "b"], contains: "Too many arguments")
        assertUsageError(["search", "q", "--limit"], contains: "Missing value for --limit")
        assertUsageError(["search", "q", "--limit", "0"], contains: "Invalid limit")
        assertUsageError(["search", "q", "--limit", "-1"], contains: "Invalid limit")
        assertUsageError(["search", "q", "--limit", "abc"], contains: "Invalid limit")
        assertUsageError(["search", "q", "--limit="], contains: "Missing value for --limit")
        assertUsageError(["search", "q", "--trigger"], contains: "Missing value for --trigger")
        assertUsageError(["search", "q", "--trigger", ""], contains: "Invalid trigger")
        assertUsageError(["search", "q", "--trigger", "/"], contains: "Invalid trigger")
        assertUsageError(["search", "q", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["action"], contains: "Missing action item")
        assertUsageError(["action", ""], contains: "Missing action item")
        assertUsageError(["action", "id", "--action"], contains: "Missing value for --action")
        assertUsageError(["action", "id", "--action="], contains: "Missing value for --action")
        assertUsageError(["action", "id", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["watch"], contains: "Missing watch query")
        assertUsageError(["watch", "a", "b"], contains: "Too many arguments")
        assertUsageError(["watch", "q", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins"], contains: "Missing plugins subcommand")
        assertUsageError(["plugins", "bogus"], contains: "Unknown command: plugins bogus")
        assertUsageError(["plugins", "validate", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "validate", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["plugins", "enable"], contains: "Missing plugin id")
        assertUsageError(["plugins", "enable", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "disable", "--flag"], contains: "Unknown option: --flag")
        assertUsageError(["plugins", "install"], contains: "Missing install spec")
        assertUsageError(["plugins", "install", "https://example.com/p.git"], contains: "git+<url>")
        assertUsageError(["plugins", "install", "git+"], contains: "missing URL")
        assertUsageError(["plugins", "install", "git+-bad"], contains: "must not start")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref"], contains: "Missing value for --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref", "-bad"], contains: "invalid --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref", "a..b"], contains: "invalid --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref", "bad ref"], contains: "invalid --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--ref", "bad~1"], contains: "invalid --ref")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--rev"], contains: "Missing value for --rev")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "extra"], contains: "Too many arguments")
        assertUsageError(["plugins", "install", "git+file:///tmp/p", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins", "doctor", "extra"], contains: "Too many arguments")
        assertUsageError(["plugins", "doctor", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins", "link"], contains: "Missing plugin path")
        assertUsageError(["plugins", "link", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "link", "./p", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["mcp", "extra"], contains: "Too many arguments")
        assertUsageError(["skills"], contains: "Missing skills subcommand")
        assertUsageError(["skills", "bogus"], contains: "Unknown command: skills bogus")
        assertUsageError(["skills", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["skills", "path", "extra"], contains: "Too many arguments")
        assertUsageError(["skills", "install"], contains: "Missing skill name")
        assertUsageError(["skills", "install", "palette", "--dir"], contains: "Missing value for --dir")
        assertUsageError(["skills", "install", "palette", "--dir="], contains: "Missing value for --dir")
        assertUsageError(["skills", "install", "palette", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["skills", "install", "../evil"], contains: "Invalid skill name")
        assertUsageError(["skills", "install", "a/b"], contains: "Invalid skill name")
        assertUsageError(["skills", "install", "--", "-bad"], contains: "Invalid skill name")
        assertUsageError(["agent"], contains: "Missing agent subcommand")
        assertUsageError(["agent", "bogus"], contains: "Unknown command: agent bogus")
        assertUsageError(["agent", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["agent", "list", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["agent", "audit", "--limit", "0"], contains: "Invalid limit")
        assertUsageError(["agent", "audit", "--limit", "abc"], contains: "Invalid limit")
        assertUsageError(["agent", "audit", "--limit"], contains: "Missing value for --limit")
        assertUsageError(["agent", "allow"], contains: "Missing capability")
        assertUsageError(["agent", "allow", "nope"], contains: "Unknown capability: nope")
        assertUsageError(["agent", "deny", "snippets.write", "nope"], contains: "Unknown capability: nope")
        assertUsageError(["agent", "revoke", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["snippets"], contains: "Missing snippets subcommand")
        assertUsageError(["snippets", "bogus"], contains: "Unknown command: snippets bogus")
        assertUsageError(["snippets", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["snippets", "get"], contains: "Missing snippet id")
        assertUsageError(["snippets", "get", "a", "b"], contains: "Too many arguments")
        assertUsageError(["snippets", "delete"], contains: "Missing snippet id")
        assertUsageError(["snippets", "save", "--text", "x"], contains: "Missing value for --title")
        assertUsageError(["snippets", "save", "--title", "", "--text", "x"], contains: "Missing value for --title")
        assertUsageError(["snippets", "save", "--title", "T"], contains: "exactly one of --text or --text-file")
        assertUsageError(["snippets", "save", "--title", "T", "--text", "a", "--text-file", "b"], contains: "exactly one of --text or --text-file")
        assertUsageError(["snippets", "save", "--title", "T", "--text-file"], contains: "Missing value for --text-file")
        assertUsageError(["snippets", "save", "--title", "T", "--text", "x", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["bookmarks"], contains: "Missing bookmarks subcommand")
        assertUsageError(["bookmarks", "bogus"], contains: "Unknown command: bookmarks bogus")
        assertUsageError(["bookmarks", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["bookmarks", "add", "Docs"], contains: "Missing bookmark name or URL")
        assertUsageError(["bookmarks", "add", "Docs", "https://example.com", "extra"], contains: "Too many arguments")
        assertUsageError(["bookmarks", "add", "", "https://example.com"], contains: "Missing bookmark name")
        assertUsageError(["bookmarks", "add", "Docs", ""], contains: "Missing bookmark URL")
        assertUsageError(["bookmarks", "remove"], contains: "Missing bookmark URL")
        assertUsageError(["webapps"], contains: "Missing webapps subcommand")
        assertUsageError(["webapps", "bogus"], contains: "Unknown command: webapps bogus")
        assertUsageError(["webapps", "add"], contains: "Missing web app URL")
        assertUsageError(["webapps", "add", "https://example.com", "--name"], contains: "Missing value for --name")
        assertUsageError(["webapps", "remove"], contains: "Missing web app id")
        assertUsageError(["cron"], contains: "Missing cron subcommand")
        assertUsageError(["cron", "bogus"], contains: "Unknown command: cron bogus")
        assertUsageError(["cron", "list", "extra"], contains: "Too many arguments")
        assertUsageError(["cron", "run"], contains: "Missing cron id")
        assertUsageError(["cron", "enable", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "new"], contains: "Missing plugin id")
        assertUsageError(["plugins", "new", "id", "--template", "ruby"], contains: "Invalid template: ruby")
        assertUsageError(["plugins", "new", "id", "--name"], contains: "Missing value for --name")
        assertUsageError(["plugins", "new", "id", "extra"], contains: "Too many arguments")
        assertUsageError(["plugins", "new", "id", "--bogus"], contains: "Unknown option: --bogus")
        assertUsageError(["plugins", "test"], contains: "Missing plugin path")
        assertUsageError(["plugins", "test", "a", "b"], contains: "Too many arguments")
        assertUsageError(["plugins", "test", "./demo", "--timeout", "0"], contains: "Invalid timeout")
        assertUsageError(["plugins", "test", "./demo", "--timeout", "abc"], contains: "Invalid timeout")
        assertUsageError(["plugins", "test", "./demo", "--timeout"], contains: "Missing value for --timeout")
        assertUsageError(["plugins", "test", "./demo", "--allow="], contains: "Missing value for --allow")
        assertUsageError(["plugins", "test", "./demo", "--trigger="], contains: "Missing value for --trigger")
        assertUsageError(["plugins", "test", "./demo", "--bogus"], contains: "Unknown option: --bogus")
    }

    // MARK: Skills

    private func makeBundledSkills(_ root: URL) throws -> URL {
        let skills = root.appendingPathComponent("Resources/Skills", isDirectory: true)
        let palette = skills.appendingPathComponent("palette", isDirectory: true)
        let plugin = skills.appendingPathComponent("palette-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: palette, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try """
        ---
        name: palette
        description: "Drive the Palette launcher from the command line."
        ---

        # Palette
        """.write(to: palette.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try """
        ---
        name: palette-plugin
        description: >
          Build and test Palette plugins with the bundled
          JSON-RPC contract.
        ---

        # Palette plugin
        """.write(to: plugin.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let helper = palette.appendingPathComponent("scripts/run")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        return skills
    }

    func testSkillsListAndPathReadBundledFrontMatter() throws {
        let root = try makeTempDirectory("palette-cli-skills-list")
        let skills = try makeBundledSkills(root)
        let list = runCLI(["skills", "list"], skillsDirectory: skills)
        XCTAssertEqual(list.code, 0, "stderr: \(list.stderr)")
        XCTAssertTrue(list.stderr.isEmpty)
        XCTAssertEqual(list.stdout, [
            "palette - Drive the Palette launcher from the command line.",
            "palette-plugin - Build and test Palette plugins with the bundled JSON-RPC contract.",
        ])

        let path = runCLI(["skills", "path"], skillsDirectory: skills)
        XCTAssertEqual(path.code, 0, "stderr: \(path.stderr)")
        XCTAssertEqual(path.stdout, [skills.standardizedFileURL.path])
        XCTAssertTrue(path.stderr.isEmpty)
        XCTAssertTrue(runCLI(["skills", "list", "--help"]).stdout.joined(separator: "\n").contains("palette skills install"))
    }

    func testSkillsResolverFindsAppHelperAndRepositoryResources() throws {
        let root = try makeTempDirectory("palette-cli-skills-resolve")
        let app = root.appendingPathComponent("Palette.app/Contents", isDirectory: true)
        let helper = app.appendingPathComponent("Helpers/palette")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: helper, atomically: true, encoding: .utf8)
        let bundleSkills = try makeBundledSkills(app)
        XCTAssertEqual(
            PaletteCLI.resolveSkillsDirectory(
                executablePath: helper.path,
                bundleResourceURL: nil,
                currentDirectory: root.appendingPathComponent("empty", isDirectory: true),
                paths: PalettePaths(
                    home: root.path,
                    configDir: root.appendingPathComponent("config", isDirectory: true),
                    stateDir: root.appendingPathComponent("state", isDirectory: true),
                    cacheDir: root.appendingPathComponent("cache", isDirectory: true)
                )
            )?.standardizedFileURL,
            bundleSkills.standardizedFileURL
        )

        let cwdRoot = try makeTempDirectory("palette-cli-skills-cwd")
        let cwdSkills = try makeBundledSkills(cwdRoot)
        XCTAssertEqual(
            PaletteCLI.resolveSkillsDirectory(
                executablePath: nil,
                bundleResourceURL: nil,
                currentDirectory: cwdRoot,
                paths: PalettePaths(
                    home: cwdRoot.path,
                    configDir: cwdRoot.appendingPathComponent("config", isDirectory: true),
                    stateDir: cwdRoot.appendingPathComponent("state", isDirectory: true),
                    cacheDir: cwdRoot.appendingPathComponent("cache", isDirectory: true)
                )
            )?.standardizedFileURL,
            cwdSkills.standardizedFileURL
        )
    }

    func testSkillsInstallCopiesIntoDirectoryAndRefusesExistingUnlessForced() throws {
        let root = try makeTempDirectory("palette-cli-skills-install")
        let skills = try makeBundledSkills(root)
        let target = root.appendingPathComponent("agent-skills", isDirectory: true)

        let install = runCLI(
            ["skills", "install", "palette", "palette-plugin", "--dir", target.path],
            skillsDirectory: skills
        )
        XCTAssertEqual(install.code, 0, "stderr: \(install.stderr)")
        XCTAssertTrue(install.stderr.isEmpty)
        XCTAssertEqual(install.stdout.count, 2)
        let paletteSkill = target.appendingPathComponent("palette/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paletteSkill.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("palette-plugin/SKILL.md").path))
        let helper = target.appendingPathComponent("palette/scripts/run")
        let mode = try FileManager.default.attributesOfItem(atPath: helper.path)[.posixPermissions] as? NSNumber
        XCTAssertNotEqual((mode?.intValue ?? 0) & 0o111, 0, "executable bits must survive the copy")

        let stale = target.appendingPathComponent("palette/stale.txt")
        try "old".write(to: stale, atomically: true, encoding: .utf8)
        let refusal = runCLI(
            ["skills", "install", "palette", "--dir", target.path],
            skillsDirectory: skills
        )
        XCTAssertEqual(refusal.code, 1)
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("already installed"))
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("--force"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stale.path), "refusal must not touch the existing skill")

        let forced = runCLI(
            ["skills", "install", "palette", "--dir", target.path, "--force"],
            skillsDirectory: skills
        )
        XCTAssertEqual(forced.code, 0, "stderr: \(forced.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "--force should replace the old directory")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paletteSkill.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.path)
            .filter { $0.hasPrefix(".palette-skill-") }
        XCTAssertTrue(leftovers.isEmpty, "staging leftovers: \(leftovers)")
    }

    func testSkillsInstallMissingDirectoryAndUnknownNameFail() throws {
        let root = try makeTempDirectory("palette-cli-skills-errors")
        let skills = try makeBundledSkills(root)
        let target = root.appendingPathComponent("target", isDirectory: true)

        let missing = runCLI(
            ["skills", "install", "palette", "--dir", target.path],
            skillsDirectory: root.appendingPathComponent("no-skills", isDirectory: true)
        )
        XCTAssertEqual(missing.code, 1)
        XCTAssertTrue(missing.stderr.joined(separator: "\n").contains("Could not find bundled Skills directory"))

        let missingPath = runCLI(
            ["skills", "path"],
            skillsDirectory: root.appendingPathComponent("no-skills", isDirectory: true)
        )
        XCTAssertEqual(missingPath.code, 1)
        XCTAssertTrue(missingPath.stderr.joined(separator: "\n").contains("Could not find bundled Skills directory"))

        let unknown = runCLI(
            ["skills", "install", "palette", "does-not-exist", "--dir", target.path],
            skillsDirectory: skills
        )
        XCTAssertEqual(unknown.code, 1)
        XCTAssertTrue(unknown.stderr.joined(separator: "\n").contains("Unknown skill 'does-not-exist'"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("palette").path), "a bad name must fail before any copy")
    }

    func testSkillsInstallUsesAgentSkillsEnvironmentDefault() throws {
        let root = try makeTempDirectory("palette-cli-skills-env")
        let skills = try makeBundledSkills(root)
        let target = root.appendingPathComponent("env-skills", isDirectory: true)
        let oldValue = ProcessInfo.processInfo.environment["PALETTE_AGENT_SKILLS_DIR"]
        setenv("PALETTE_AGENT_SKILLS_DIR", target.path, 1)
        defer {
            if let oldValue { setenv("PALETTE_AGENT_SKILLS_DIR", oldValue, 1) } else { unsetenv("PALETTE_AGENT_SKILLS_DIR") }
        }
        let result = runCLI(["skills", "install", "palette"], skillsDirectory: skills)
        XCTAssertEqual(result.code, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("palette/SKILL.md").path))
    }

    func testRunHelpAndUsageExitCodes() {
        let help = runCLI(["--help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.joined(separator: "\n").contains("Usage:"))
        XCTAssertTrue(help.stdout.joined(separator: "\n").contains("palette plugins install git+<url>"))
        XCTAssertTrue(help.stderr.isEmpty)

        let usage = runCLI(["search"])
        XCTAssertEqual(usage.code, 2)
        XCTAssertTrue(usage.stdout.isEmpty)
        XCTAssertTrue(usage.stderr.first?.contains("Missing search query") ?? false)
        XCTAssertTrue(usage.stderr.joined(separator: "\n").contains("Usage:"))

        let invalidLimit = runCLI(["search", "q", "--limit", "nope"])
        XCTAssertEqual(invalidLimit.code, 2)
        XCTAssertTrue(invalidLimit.stderr.joined(separator: "\n").contains("Invalid limit"))

        let helpText = help.stdout.joined(separator: "\n")
        XCTAssertTrue(helpText.contains("3.3.0"))
        for expected in [
            "palette agent list",
            "palette agent allow",
            "palette agent audit",
            "palette snippets save",
            "palette snippets get",
            "palette bookmarks add",
            "palette webapps add",
            "palette cron run",
            "palette plugins new",
            "palette plugins test",
        ] {
            XCTAssertTrue(helpText.contains(expected), "usage missing \(expected)")
        }
    }

    // MARK: Socket commands

    func testSearchAndActionCommands() async throws {
        let backend = FakeSocketBackend()
        let (_, socket) = try startServer(backend: backend)

        let human = runCLI(["search", "github pr"], socketPath: socket)
        XCTAssertEqual(human.code, 0)
        XCTAssertEqual(human.stdout.count, 1)
        XCTAssertTrue(human.stdout[0].contains("Provider plugin platform"))
        XCTAssertTrue(human.stdout[0].contains("myleshen/palette"))
        XCTAssertTrue(human.stdout[0].contains("[PR]"))
        XCTAssertTrue(human.stderr.isEmpty)
        XCTAssertEqual(backend.searchRequests.first, PaletteSearchRequest(query: "github pr", limit: nil, bound: nil))

        let json = runCLI(
            ["search", "github pr", "--json", "--limit", "20", "--trigger", "ghp"],
            socketPath: socket
        )
        XCTAssertEqual(json.code, 0)
        XCTAssertEqual(json.stdout.count, 1)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(json.stdout[0].utf8))
        XCTAssertEqual(decoded, backend.searchResponse.jsonValue)
        XCTAssertEqual(backend.searchRequests.last, PaletteSearchRequest(query: "github pr", limit: 20, bound: "ghp"))

        let action = runCLI(["action", "gh:pr:1842", "--action", "open"], socketPath: socket)
        XCTAssertEqual(action.code, 0)
        XCTAssertEqual(action.stdout, ["done"])
        XCTAssertEqual(backend.actionRequests.last?.item, .string("gh:pr:1842"))
        XCTAssertEqual(backend.actionRequests.last?.action, "open")

        let rowJSON = FakeSocketBackend.sampleRow.compactJSONString
        let objectAction = runCLI(["action", rowJSON], socketPath: socket)
        XCTAssertEqual(objectAction.code, 0)
        XCTAssertEqual(backend.actionRequests.last?.item, FakeSocketBackend.sampleRow)
        XCTAssertNil(backend.actionRequests.last?.action)

        backend.actionResult = PaletteActionResult(ok: false, message: "nothing to copy")
        let failed = runCLI(["action", "x"], socketPath: socket)
        XCTAssertEqual(failed.code, 1)
        XCTAssertTrue(failed.stderr.joined().contains("nothing to copy"))

        backend.setError(JSONRPCError(code: .permissionDenied, message: "denied"), for: "action")
        let denied = runCLI(["action", "x"], socketPath: socket)
        XCTAssertEqual(denied.code, 1)
        XCTAssertTrue(denied.stderr.joined().contains("-32001"))
        XCTAssertTrue(denied.stderr.joined().contains("denied"))

        backend.setError(JSONRPCError(code: .internalError, message: "boom"), for: "search")
        let searchError = runCLI(["search", "x"], socketPath: socket)
        XCTAssertEqual(searchError.code, 1)
        XCTAssertTrue(searchError.stderr.joined().contains("boom"))
    }

    func testActionInvalidJSONIsUsageError() {
        let missingSocket = URL(fileURLWithPath: "/tmp/palette-does-not-exist-\(UUID().uuidString).sock")
        let result = runCLI(["action", "{not json"], socketPath: missingSocket)
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.stderr.joined().contains("Invalid item JSON"))
        // Strings that do not start with "{" are item ids, not JSON.
        let itemID = runCLI(["action", "[1,2]"], socketPath: missingSocket)
        XCTAssertEqual(itemID.code, 2)
        XCTAssertTrue(itemID.stderr.joined().contains("Palette is not running"))
    }

    func testNotRunningExitCodeForEverySocketCommand() {
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")
        let commands: [[String]] = [
            ["search", "q"],
            ["action", "id"],
            ["watch", "q"],
            ["plugins", "list"],
            ["plugins", "enable", "id"],
            ["plugins", "disable", "id"],
            ["mcp"],
            ["snippets", "list"],
            ["snippets", "get", "0-Deploy"],
            ["snippets", "save", "--title", "Deploy", "--text", "x"],
            ["snippets", "delete", "0-Deploy"],
            ["bookmarks", "list"],
            ["bookmarks", "add", "Docs", "https://example.com"],
            ["bookmarks", "remove", "https://example.com"],
            ["webapps", "list"],
            ["webapps", "add", "https://example.com"],
            ["webapps", "remove", "w1"],
            ["cron", "list"],
            ["cron", "run", "backup"],
            ["cron", "enable", "backup"],
            ["cron", "disable", "backup"],
            ["cron", "remove", "backup"],
        ]
        for arguments in commands {
            let result = runCLI(arguments, socketPath: missing)
            XCTAssertEqual(result.code, 2, "\(arguments)")
            XCTAssertEqual(result.stderr, ["Palette is not running"], "\(arguments)")
            XCTAssertTrue(result.stdout.isEmpty, "\(arguments)")
        }
    }

    func testWatchStreamsJSONLinesAndError() async throws {
        let backend = FakeSocketBackend()
        backend.configureWatch(.stream(count: 2, delayMs: 5))
        let (_, socket) = try startServer(backend: backend)

        let result = runCLI(["watch", "stream"], socketPath: socket)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stdout.count, 3)
        let updates = try result.stdout.map { line -> PaletteWatchUpdate in
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
            return try XCTUnwrap(PaletteWatchUpdate(jsonValue: value))
        }
        XCTAssertEqual(updates.map(\.partial), [true, true, false])
        XCTAssertEqual(updates.map { $0.items.count }, [1, 1, 2])
        XCTAssertEqual(updates.last?.parsed, PaletteParsedQuery(scope: "global", text: "stream"))
        XCTAssertTrue(updates.allSatisfy { !$0.watchId.isEmpty })
        XCTAssertEqual(backend.watchRequests.first, PaletteSearchRequest(query: "stream", limit: nil, bound: nil))

        backend.configureWatch(.finalError(JSONRPCError(code: .locked, message: "vault locked")))
        let failed = runCLI(["watch", "fails"], socketPath: socket)
        XCTAssertEqual(failed.code, 1)
        XCTAssertTrue(failed.stderr.joined().contains("vault locked"))
        XCTAssertTrue(failed.stderr.joined().contains("-32003"))
    }

    func testPluginsListEnableDisableCommands() async throws {
        let backend = FakeSocketBackend()
        let plugin: JSONValue = .object([
            "id": .string("sh.1password"),
            "name": .string("1Password"),
            "version": .string("1.0.0"),
            "status": .string("ready"),
            "triggers": .array([.string("pw"), .string("pws")]),
            "diagnostics": .array([.string("slow start")]),
        ])
        let diagnostic: JSONValue = .object([
            "level": .string("warning"),
            "source": .string("acme"),
            "field": .string("triggers"),
            "message": .string("duplicate trigger"),
        ])
        backend.configure(plugins: [plugin], diagnostics: [diagnostic])
        let (_, socket) = try startServer(backend: backend)

        let list = runCLI(["plugins", "list"], socketPath: socket)
        XCTAssertEqual(list.code, 0)
        XCTAssertTrue(list.stdout.contains { $0.contains("sh.1password") && $0.contains("1Password") && $0.contains("ready") && $0.contains("triggers: pw,pws") })
        XCTAssertTrue(list.stdout.contains { $0.contains("slow start") })
        XCTAssertTrue(list.stdout.contains { $0.contains("acme") && $0.contains("duplicate trigger") })

        let enable = runCLI(["plugins", "enable", "sh.1password"], socketPath: socket)
        XCTAssertEqual(enable.code, 0)
        XCTAssertEqual(enable.stdout, ["Enabled sh.1password"])
        XCTAssertEqual(backend.enabledIDs, ["sh.1password"])

        let disable = runCLI(["plugins", "disable", "sh.1password"], socketPath: socket)
        XCTAssertEqual(disable.code, 0)
        XCTAssertEqual(disable.stdout, ["Disabled sh.1password"])
        XCTAssertEqual(backend.disabledIDs, ["sh.1password"])

        backend.setError(JSONRPCError(code: .invalidParams, message: "Unknown plugin: nope"), for: "plugins.enable")
        let error = runCLI(["plugins", "enable", "nope"], socketPath: socket)
        XCTAssertEqual(error.code, 1)
        XCTAssertTrue(error.stderr.joined().contains("Unknown plugin: nope"))
    }

    func testPluginsValidateRunsLocallyWithoutApp() throws {
        let root = try makeTempDirectory("palette-cli-validate")
        let paths = makePaths(root: root)
        let pluginsDirectory = paths.pluginsDir
        try FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)

        let validDir = pluginsDirectory.appendingPathComponent("acme.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: validDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let entry = validDir.appendingPathComponent("bin/run")
        try "#!/bin/sh\nexit 0\n".write(to: entry, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
        try """
        id = "acme.plugin"
        name = "Acme Plugin"
        version = "1.0.0"
        protocol = 1
        entry = ["./bin/run"]
        capabilities = ["passwords"]
        """.write(to: validDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let missingSocket = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")

        // Explicit path works with the app absent and prints nothing for a clean plugin.
        let valid = runCLI(["plugins", "validate", validDir.path], socketPath: missingSocket)
        XCTAssertEqual(valid.code, 0, "stderr: \(valid.stderr)")
        XCTAssertTrue(valid.stderr.isEmpty)

        // Default directory comes from PalettePaths (XDG_CONFIG_HOME style configDir).
        let defaultDir = runCLI(["plugins", "validate"], socketPath: missingSocket, paths: paths)
        XCTAssertEqual(defaultDir.code, 0, "stderr: \(defaultDir.stderr)")

        let invalidDir = pluginsDirectory.appendingPathComponent("bad.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidDir, withIntermediateDirectories: true)
        try """
        id = "bad.plugin"
        name = "Bad"
        version = "1.0.0"
        protocol = 2
        entry = ["./bin/missing"]
        capabilities = ["passwords"]
        """.write(to: invalidDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        let invalid = runCLI(["plugins", "validate", invalidDir.path], socketPath: missingSocket)
        XCTAssertEqual(invalid.code, 1)
        XCTAssertTrue(invalid.stdout.joined(separator: "\n").contains("error"))
        XCTAssertTrue(invalid.stdout.joined(separator: "\n").contains("protocol"))

        let absent = runCLI(["plugins", "validate", root.appendingPathComponent("nope").path], socketPath: missingSocket)
        XCTAssertEqual(absent.code, 1)
        XCTAssertTrue(absent.stderr.joined(separator: "\n").contains("path does not exist"))
    }

    // MARK: Agent policy (local)

    func testAgentListPolicyMutationsAndAudit() throws {
        let root = try makeTempDirectory("palette-cli-agent")
        let paths = makePaths(root: root)
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")

        let initial = runCLI(["agent", "list"], socketPath: missing, paths: paths)
        XCTAssertEqual(initial.code, 0, "stderr: \(initial.stderr)")
        XCTAssertTrue(initial.stderr.isEmpty)
        XCTAssertEqual(initial.stdout.count, AgentCapability.allCases.count)
        XCTAssertTrue(initial.stdout.contains("snippets.read  read  read"))
        XCTAssertTrue(initial.stdout.contains("snippets.write  write  ask"))
        XCTAssertTrue(initial.stdout.contains("cron.run  write  ask"))

        let listJSON = runCLI(["agent", "list", "--json"], socketPath: missing, paths: paths)
        XCTAssertEqual(listJSON.code, 0)
        XCTAssertEqual(listJSON.stdout.count, 1)
        let decodedList = try JSONDecoder().decode(JSONValue.self, from: Data(listJSON.stdout[0].utf8))
        let capabilities = try XCTUnwrap(decodedList["capabilities"]?.arrayValue)
        XCTAssertEqual(capabilities.count, AgentCapability.allCases.count)
        let snippetWrite = try XCTUnwrap(capabilities.first { $0["capability"]?.stringValue == "snippets.write" })
        XCTAssertEqual(snippetWrite["readOnly"], .bool(false))
        XCTAssertEqual(snippetWrite["status"], .string("ask"))

        let store = AgentPolicyStore(directory: paths.stateDir)
        XCTAssertTrue(store.auditEntries().isEmpty, "agent list must not append audit entries")

        let allow = runCLI(["agent", "allow", "snippets.write", "cron.run"], paths: paths)
        XCTAssertEqual(allow.code, 0, "stderr: \(allow.stderr)")
        XCTAssertEqual(allow.stdout, ["Allowed snippets.write", "Allowed cron.run"])
        XCTAssertTrue(runCLI(["agent", "list"], paths: paths).stdout.contains("snippets.write  write  allowed"))
        XCTAssertTrue(runCLI(["agent", "list", "--json"], paths: paths).stdout.joined().contains("snippets.write"))

        let policyFile = paths.stateDir.appendingPathComponent("agent-policy.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: policyFile.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let deny = runCLI(["agent", "deny", "snippets.write"], paths: paths)
        XCTAssertEqual(deny.code, 0, "stderr: \(deny.stderr)")
        XCTAssertEqual(deny.stdout, ["Denied snippets.write"])
        XCTAssertTrue(runCLI(["agent", "list"], paths: paths).stdout.contains("snippets.write  write  denied"))

        let revoke = runCLI(["agent", "revoke", "snippets.write", "cron.run"], paths: paths)
        XCTAssertEqual(revoke.code, 0, "stderr: \(revoke.stderr)")
        XCTAssertEqual(revoke.stdout, ["Revoked snippets.write", "Revoked cron.run"])
        let revokedList = runCLI(["agent", "list"], paths: paths).stdout
        XCTAssertTrue(revokedList.contains("snippets.write  write  ask"))
        XCTAssertTrue(revokedList.contains("cron.run  write  ask"))

        let entries = store.auditEntries()
        XCTAssertEqual(entries.map(\.method), [
            "agent.allow", "agent.allow", "agent.deny", "agent.revoke", "agent.revoke",
        ])
        XCTAssertEqual(entries.map(\.capability), [
            "snippets.write", "cron.run", "snippets.write", "snippets.write", "cron.run",
        ])
        for entry in entries {
            XCTAssertEqual(entry.clientName, "palette-cli")
            XCTAssertEqual(entry.clientVersion, PaletteCLI.version)
            XCTAssertEqual(entry.decision, "policy")
            XCTAssertEqual(entry.outcome, "ok")
            XCTAssertNil(entry.error)
            XCTAssertFalse(entry.timestamp.isEmpty)
        }

        let audit = runCLI(["agent", "audit"], paths: paths)
        XCTAssertEqual(audit.code, 0, "stderr: \(audit.stderr)")
        XCTAssertEqual(audit.stdout.count, 5)
        XCTAssertTrue(audit.stdout.last?.contains("agent.revoke") ?? false)
        XCTAssertTrue(audit.stdout.last?.contains("cron.run") ?? false)
        XCTAssertTrue(audit.stdout.last?.contains("palette-cli/\(PaletteCLI.version)") ?? false)

        let auditJSON = runCLI(["agent", "audit", "--limit", "2", "--json"], paths: paths)
        XCTAssertEqual(auditJSON.code, 0)
        XCTAssertEqual(auditJSON.stdout.count, 1)
        let decodedAudit = try JSONDecoder().decode(JSONValue.self, from: Data(auditJSON.stdout[0].utf8))
        let auditEntries = try XCTUnwrap(decodedAudit["entries"]?.arrayValue)
        XCTAssertEqual(auditEntries.count, 2)
        XCTAssertEqual(auditEntries.map { $0["method"]?.stringValue }, ["agent.revoke", "agent.revoke"])
        XCTAssertEqual(auditEntries.map { $0["capability"]?.stringValue }, ["snippets.write", "cron.run"])

        let countBefore = store.auditEntries().count
        let badCapability = runCLI(["agent", "allow", "not.a.capability"], paths: paths)
        XCTAssertEqual(badCapability.code, 1)
        XCTAssertTrue(badCapability.stderr.joined(separator: "\n").contains("Unknown capability: not.a.capability"))
        let badMixed = runCLI(["agent", "deny", "cron.run", "not.a.capability"], paths: paths)
        XCTAssertEqual(badMixed.code, 1)
        XCTAssertTrue(badMixed.stderr.joined().contains("Unknown capability: not.a.capability"))
        XCTAssertEqual(store.auditEntries().count, countBefore, "invalid capabilities must not be audited or persisted")
        XCTAssertFalse(runCLI(["agent", "list"], paths: paths).stdout.contains("cron.run  write  denied"))

        let badLimit = runCLI(["agent", "audit", "--limit", "0"], paths: paths)
        XCTAssertEqual(badLimit.code, 2)
        XCTAssertTrue(badLimit.stderr.joined(separator: "\n").contains("Invalid limit"))
    }

    // MARK: Plugin authoring (local)

    func testPluginsNewScaffoldsAndRefusesExisting() throws {
        let root = try makeTempDirectory("palette-cli-plugins-new")
        let paths = makePaths(root: root)
        let parent = root.appendingPathComponent("dev", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")

        let python = runCLI(
            ["plugins", "new", "com.example.python", "--name", "Demo", "--template", "python", "--dir", parent.path],
            socketPath: missing,
            paths: paths
        )
        XCTAssertEqual(python.code, 0, "stderr: \(python.stderr)")
        XCTAssertTrue(python.stderr.isEmpty)
        let pythonPath = try XCTUnwrap(createdPluginPath(from: python))
        XCTAssertTrue(pythonPath.hasPrefix(parent.standardizedFileURL.path), "created at \(pythonPath)")
        XCTAssertTrue(python.stdout[0].hasPrefix("Created python plugin com.example.python at "))
        XCTAssertTrue(FileManager.default.fileExists(atPath: URL(fileURLWithPath: pythonPath).appendingPathComponent("plugin.toml").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: URL(fileURLWithPath: pythonPath).appendingPathComponent("main.py").path))
        let nextSteps = python.stdout.joined(separator: "\n")
        XCTAssertTrue(nextSteps.contains("palette plugins validate \(pythonPath)"))
        XCTAssertTrue(nextSteps.contains("palette plugins test \(pythonPath)"))
        XCTAssertTrue(nextSteps.contains("palette plugins install"))

        let validated = runCLI(["plugins", "validate", pythonPath], socketPath: missing)
        XCTAssertEqual(validated.code, 0, "stdout: \(validated.stdout) stderr: \(validated.stderr)")
        XCTAssertTrue(validated.stderr.isEmpty)

        let swift = runCLI(
            ["plugins", "new", "com.example.swift", "--template", "swift"],
            socketPath: missing,
            paths: paths
        )
        XCTAssertEqual(swift.code, 0, "stderr: \(swift.stderr)")
        let swiftPath = try XCTUnwrap(createdPluginPath(from: swift))
        XCTAssertTrue(swiftPath.hasPrefix(paths.pluginsDir.standardizedFileURL.path), "default parent should be pluginsDir: \(swiftPath)")
        XCTAssertEqual(runCLI(["plugins", "validate", swiftPath], socketPath: missing).code, 0)

        let refused = runCLI(
            ["plugins", "new", "com.example.swift", "--template", "swift"],
            socketPath: missing,
            paths: paths
        )
        XCTAssertEqual(refused.code, 1)
        XCTAssertFalse(refused.stderr.isEmpty)
        XCTAssertFalse(refused.stdout.contains { $0.hasPrefix("Created ") })

        let forced = runCLI(
            ["plugins", "new", "com.example.swift", "--template", "swift", "--force"],
            socketPath: missing,
            paths: paths
        )
        XCTAssertEqual(forced.code, 0, "stderr: \(forced.stderr)")

        let invalid = runCLI(["plugins", "new", "bad/id"], socketPath: missing, paths: paths)
        XCTAssertEqual(invalid.code, 1)
        XCTAssertFalse(invalid.stderr.isEmpty)
    }

    func testPluginsTestValidationAndScaffoldedRun() throws {
        let root = try makeTempDirectory("palette-cli-plugins-test")
        let paths = makePaths(root: root)
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")

        let absent = runCLI(
            ["plugins", "test", root.appendingPathComponent("missing").path],
            socketPath: missing,
            paths: paths
        )
        XCTAssertEqual(absent.code, 1)
        XCTAssertTrue(absent.stderr.joined(separator: "\n").contains("path does not exist"))

        let parent = root.appendingPathComponent("many", isDirectory: true)
        for name in ["one", "two"] {
            let dir = parent.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "id = \"\(name)\"\n".write(to: dir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        }
        let multiple = runCLI(["plugins", "test", parent.path], socketPath: missing, paths: paths)
        XCTAssertEqual(multiple.code, 1)
        XCTAssertTrue(multiple.stderr.joined(separator: "\n").contains("Expected exactly one plugin directory"))

        let invalidTimeout = runCLI(["plugins", "test", parent.path, "--timeout", "0"], paths: paths)
        XCTAssertEqual(invalidTimeout.code, 2)
        XCTAssertTrue(invalidTimeout.stderr.joined(separator: "\n").contains("Invalid timeout"))

        let created = runCLI(["plugins", "new", "com.example.tested", "--dir", root.path], paths: paths)
        XCTAssertEqual(created.code, 0, "stderr: \(created.stderr)")
        let pluginPath = try XCTUnwrap(createdPluginPath(from: created))
        let tested = runCLI(
            ["plugins", "test", pluginPath, "--query", "hello", "--timeout", "10"],
            socketPath: missing,
            paths: paths
        )
        XCTAssertEqual(tested.code, 0, "stderr: \(tested.stderr)")
        XCTAssertTrue(tested.stderr.isEmpty)
        let output = tested.stdout.joined(separator: "\n")
        XCTAssertTrue(output.contains("Plugin test:"))
        XCTAssertTrue(output.contains("initialized=yes"))
    }

    // MARK: Agent app commands (socket)

    func testAgentAppCommandsForwardAndFormat() throws {
        let backend = AgentCommandBackend()
        let (_, socket) = try startAgentServer(backend: backend)

        backend.setResponse(
            .object(["snippets": .array([
                .object([
                    "id": .string("0-Deploy"),
                    "title": .string("Deploy"),
                    "keywords": .array([.string("ci")]),
                    "text": .string("make deploy"),
                ]),
            ])]),
            for: "snippets.list"
        )
        let snippetsList = runCLI(["snippets", "list"], socketPath: socket)
        XCTAssertEqual(snippetsList.code, 0, "stderr: \(snippetsList.stderr)")
        XCTAssertEqual(snippetsList.stdout, ["0-Deploy — Deploy"])
        XCTAssertEqual(backend.lastCall?.method, "snippets.list")
        XCTAssertEqual(backend.lastCall?.params, .object([:]))
        XCTAssertEqual(backend.lastCall?.clientName, "palette-cli")

        let snippetsListJSON = runCLI(["snippets", "list", "--json"], socketPath: socket)
        XCTAssertEqual(snippetsListJSON.code, 0)
        let decodedList = try JSONDecoder().decode(JSONValue.self, from: Data(snippetsListJSON.stdout[0].utf8))
        XCTAssertEqual(decodedList["snippets"]?.arrayValue?.count, 1)

        let snippetDetail: JSONValue = .object(["snippet": .object([
            "id": .string("0-Deploy"),
            "title": .string("Deploy"),
            "keywords": .array([.string("ci"), .string("ops")]),
            "language": .string("sh"),
            "text": .string("make deploy"),
        ])])
        backend.setResponse(snippetDetail, for: "snippets.get")
        let get = runCLI(["snippets", "get", "0-Deploy"], socketPath: socket)
        XCTAssertEqual(get.code, 0)
        XCTAssertEqual(get.stdout, [
            "Title: Deploy",
            "Keywords: ci, ops",
            "Language: sh",
            "make deploy",
        ])
        XCTAssertEqual(backend.lastCall?.method, "snippets.get")
        XCTAssertEqual(backend.lastCall?.params, .object(["id": .string("0-Deploy")]))

        let getJSON = runCLI(["snippets", "get", "0-Deploy", "--json"], socketPath: socket)
        XCTAssertEqual(getJSON.code, 0)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: Data(getJSON.stdout[0].utf8)), snippetDetail)

        backend.setResponse(
            .object(["snippet": .object(["id": .string("0-Deploy"), "title": .string("Deploy")])]),
            for: "snippets.save"
        )
        let save = runCLI([
            "snippets", "save", "--id", "0-Deploy", "--title", "Deploy", "--text", "make deploy",
            "--keywords", "ci, deploy ,,ops", "--language", "sh",
        ], socketPath: socket)
        XCTAssertEqual(save.code, 0, "stderr: \(save.stderr)")
        XCTAssertEqual(save.stdout, ["Saved snippet 0-Deploy"])
        XCTAssertEqual(backend.lastCall?.method, "snippets.save")
        XCTAssertEqual(backend.lastCall?.params, .object([
            "id": .string("0-Deploy"),
            "title": .string("Deploy"),
            "text": .string("make deploy"),
            "keywords": .array([.string("ci"), .string("deploy"), .string("ops")]),
            "language": .string("sh"),
        ]))

        let textFile = rootTempFile("palette-cli-snippet", contents: "echo from file\n")
        let saveFile = runCLI([
            "snippets", "save", "--title", "From file", "--text-file", textFile.path, "--json",
        ], socketPath: socket)
        XCTAssertEqual(saveFile.code, 0, "stderr: \(saveFile.stderr)")
        XCTAssertEqual(backend.lastCall?.params, .object([
            "title": .string("From file"),
            "text": .string("echo from file\n"),
            "keywords": .array([]),
        ]))
        XCTAssertEqual(
            try JSONDecoder().decode(JSONValue.self, from: Data(saveFile.stdout[0].utf8)),
            .object(["snippet": .object(["id": .string("0-Deploy"), "title": .string("Deploy")])])
        )

        let callsBeforeLarge = backend.recordedCalls.count
        let largeFile = rootTempFile(
            "palette-cli-snippet-large",
            data: Data(repeating: UInt8(ascii: "a"), count: 1_048_577)
        )
        let tooLarge = runCLI([
            "snippets", "save", "--title", "Too big", "--text-file", largeFile.path,
        ], socketPath: socket)
        XCTAssertEqual(tooLarge.code, 1)
        XCTAssertTrue(tooLarge.stderr.joined(separator: "\n").contains("larger than 1 MiB"))
        XCTAssertEqual(backend.recordedCalls.count, callsBeforeLarge)

        let missingFile = runCLI([
            "snippets", "save", "--title", "Missing", "--text-file", "/tmp/palette-no-such-\(UUID().uuidString).txt",
        ], socketPath: socket)
        XCTAssertEqual(missingFile.code, 1)
        XCTAssertTrue(missingFile.stderr.joined(separator: "\n").contains("file does not exist"))
        XCTAssertEqual(backend.recordedCalls.count, callsBeforeLarge)

        backend.setResponse(.object(["id": .string("0-Deploy"), "deleted": .bool(true)]), for: "snippets.delete")
        let delete = runCLI(["snippets", "delete", "0-Deploy"], socketPath: socket)
        XCTAssertEqual(delete.code, 0)
        XCTAssertEqual(delete.stdout, ["Deleted snippet 0-Deploy"])
        XCTAssertEqual(backend.lastCall?.method, "snippets.delete")
        XCTAssertEqual(backend.lastCall?.params, .object(["id": .string("0-Deploy")]))

        backend.setResponse(
            .object(["bookmarks": .array([
                .object(["name": .string("Docs"), "url": .string("https://example.com")]),
            ])]),
            for: "bookmarks.list"
        )
        let bookmarksList = runCLI(["bookmarks", "list"], socketPath: socket)
        XCTAssertEqual(bookmarksList.code, 0)
        XCTAssertEqual(bookmarksList.stdout, ["Docs — https://example.com"])

        backend.setResponse(.object(["bookmark": .object(["name": .string("Docs"), "url": .string("https://example.com")])]), for: "bookmarks.add")
        let bookmarkAdd = runCLI([
            "bookmarks", "add", "Docs", "https://example.com", "--browser", "safari", "--keywords", "docs, ref",
        ], socketPath: socket)
        XCTAssertEqual(bookmarkAdd.code, 0, "stderr: \(bookmarkAdd.stderr)")
        XCTAssertEqual(bookmarkAdd.stdout, ["Saved bookmark Docs — https://example.com"])
        XCTAssertEqual(backend.lastCall?.method, "bookmarks.add")
        XCTAssertEqual(backend.lastCall?.params, .object([
            "name": .string("Docs"),
            "url": .string("https://example.com"),
            "browser": .string("safari"),
            "keywords": .array([.string("docs"), .string("ref")]),
        ]))

        backend.setResponse(.object(["removed": .int(1)]), for: "bookmarks.remove")
        let bookmarkRemove = runCLI(["bookmarks", "remove", "https://example.com"], socketPath: socket)
        XCTAssertEqual(bookmarkRemove.code, 0)
        XCTAssertEqual(bookmarkRemove.stdout, ["Removed bookmark https://example.com"])
        XCTAssertEqual(backend.lastCall?.params, .object(["url": .string("https://example.com")]))

        backend.setResponse(
            .object(["webapps": .array([
                .object(["id": .string("w1"), "name": .string("Example"), "url": .string("https://example.com")]),
            ])]),
            for: "webapps.list"
        )
        let webappsList = runCLI(["webapps", "list"], socketPath: socket)
        XCTAssertEqual(webappsList.code, 0)
        XCTAssertEqual(webappsList.stdout, ["w1 — Example — https://example.com"])

        backend.setResponse(.object(["webapp": .object(["id": .string("w1"), "name": .string("Example"), "url": .string("https://example.com")])]), for: "webapps.add")
        let webappAdd = runCLI([
            "webapps", "add", "https://example.com", "--name", "Example", "--shortcut", "ctrl+alt+e",
        ], socketPath: socket)
        XCTAssertEqual(webappAdd.code, 0, "stderr: \(webappAdd.stderr)")
        XCTAssertEqual(webappAdd.stdout, ["Saved web app w1"])
        XCTAssertEqual(backend.lastCall?.method, "webapps.add")
        XCTAssertEqual(backend.lastCall?.params, .object([
            "url": .string("https://example.com"),
            "name": .string("Example"),
            "shortcut": .string("ctrl+alt+e"),
        ]))

        backend.setResponse(.object(["deleted": .bool(true), "id": .string("w1")]), for: "webapps.remove")
        let webappRemove = runCLI(["webapps", "remove", "w1"], socketPath: socket)
        XCTAssertEqual(webappRemove.code, 0)
        XCTAssertEqual(webappRemove.stdout, ["Removed web app w1"])
        XCTAssertEqual(backend.lastCall?.params, .object(["id": .string("w1")]))

        backend.setResponse(
            .object(["scripts": .array([
                .object([
                    "id": .string("backup"),
                    "name": .string("Backup"),
                    "schedule": .string("0 3 * * *"),
                    "enabled": .bool(true),
                ]),
            ])]),
            for: "cron.list"
        )
        let cronList = runCLI(["cron", "list"], socketPath: socket)
        XCTAssertEqual(cronList.code, 0)
        XCTAssertEqual(cronList.stdout, ["backup — Backup — 0 3 * * * — enabled"])

        backend.setResponse(
            .object(["status": .string("ran"), "run": .object([
                "status": .string("ok"),
                "output": .string("backup finished"),
                "exitCode": .int(0),
            ])]),
            for: "cron.run"
        )
        let cronRun = runCLI(["cron", "run", "backup"], socketPath: socket)
        XCTAssertEqual(cronRun.code, 0)
        XCTAssertEqual(cronRun.stdout, ["Ran cron backup", "status: ok (exit 0)", "backup finished"])
        XCTAssertEqual(backend.lastCall?.method, "cron.run")
        XCTAssertEqual(backend.lastCall?.params, .object(["id": .string("backup")]))

        let cronRunJSON = runCLI(["cron", "run", "backup", "--json"], socketPath: socket)
        XCTAssertEqual(cronRunJSON.code, 0)
        XCTAssertEqual(
            try JSONDecoder().decode(JSONValue.self, from: Data(cronRunJSON.stdout[0].utf8))["status"],
            .string("ran")
        )

        backend.setResponse(.object(["script": .object(["id": .string("backup")])]), for: "cron.enable")
        let cronEnable = runCLI(["cron", "enable", "backup"], socketPath: socket)
        XCTAssertEqual(cronEnable.code, 0)
        XCTAssertEqual(cronEnable.stdout, ["Enabled cron backup"])
        XCTAssertEqual(backend.lastCall?.method, "cron.enable")
        XCTAssertEqual(backend.lastCall?.params, .object(["id": .string("backup")]))

        backend.setResponse(.object(["script": .object(["id": .string("backup")])]), for: "cron.disable")
        let cronDisable = runCLI(["cron", "disable", "backup"], socketPath: socket)
        XCTAssertEqual(cronDisable.code, 0)
        XCTAssertEqual(cronDisable.stdout, ["Disabled cron backup"])
        XCTAssertEqual(backend.lastCall?.method, "cron.disable")

        backend.setResponse(.object(["deleted": .bool(true), "id": .string("backup")]), for: "cron.remove")
        let cronRemove = runCLI(["cron", "remove", "backup", "--json"], socketPath: socket)
        XCTAssertEqual(cronRemove.code, 0)
        XCTAssertEqual(
            try JSONDecoder().decode(JSONValue.self, from: Data(cronRemove.stdout[0].utf8)),
            .object(["deleted": .bool(true), "id": .string("backup")])
        )
        XCTAssertEqual(backend.lastCall?.method, "cron.remove")

        backend.setError(
            JSONRPCError(code: .permissionDenied, message: "Permission denied; run `palette agent allow snippets.write`"),
            for: "snippets.delete"
        )
        let denied = runCLI(["snippets", "delete", "0-Deploy"], socketPath: socket)
        XCTAssertEqual(denied.code, 1)
        let deniedError = denied.stderr.joined(separator: "\n")
        XCTAssertTrue(deniedError.contains("-32001"))
        XCTAssertTrue(deniedError.contains("palette agent allow snippets.write"))
        XCTAssertTrue(denied.stdout.isEmpty)
    }

    private func rootTempFile(_ label: String, contents: String) -> URL {
        let directory = (try? makeTempDirectory(label)) ?? FileManager.default.temporaryDirectory
        let url = directory.appendingPathComponent("file.txt")
        try? contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func rootTempFile(_ label: String, data: Data) -> URL {
        let directory = (try? makeTempDirectory(label)) ?? FileManager.default.temporaryDirectory
        let url = directory.appendingPathComponent("file.txt")
        try? data.write(to: url)
        return url
    }

    // MARK: Git install

    private enum GitTestError: Error {
        case failed(String)
    }

    private func runGit(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = [
            "-c", "user.name=Palette Tests",
            "-c", "user.email=tests@example.com",
            "-c", "init.defaultBranch=main",
        ] + arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw GitTestError.failed("git \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(output)")
        }
        return output
    }

    private func pluginTOML(
        id: String,
        version: String = "1.0.0",
        protocolVersion: Int = 1,
        entry: String = "./bin/run",
        capability: String = "passwords"
    ) -> String {
        """
        id = "\(id)"
        name = "Acme Plugin"
        version = "\(version)"
        protocol = \(protocolVersion)
        entry = ["\(entry)"]
        capabilities = ["\(capability)"]
        """
    }

    private func makeGitRepo(
        id: String = "acme.plugin",
        version: String = "1.0.0",
        manifest: String? = nil,
        entryContents: String? = "#!/bin/sh\nexit 0\n",
        entryMode: Int = 0o755
    ) throws -> URL {
        let repo = try makeTempDirectory("palette-cli-git-repo")
        try runGit(["init"], in: repo)
        try (manifest ?? pluginTOML(id: id, version: version))
            .write(to: repo.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        if let entryContents {
            let entry = repo.appendingPathComponent("bin/run")
            try FileManager.default.createDirectory(at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entryContents.write(to: entry, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: entryMode], ofItemAtPath: entry.path)
        }
        try runGit(["add", "-A"], in: repo)
        try runGit(["commit", "-m", "initial"], in: repo)
        return repo
    }

    private func commitFile(in repo: URL, path: String, contents: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try runGit(["add", "-A"], in: repo)
        try runGit(["commit", "-m", "update \(path)"], in: repo)
    }

    private func installedManifest(in pluginsDir: URL, id: String) throws -> PluginManifest {
        let result = PluginManifestLoader.load(fromDirectory: pluginsDir.appendingPathComponent(id, isDirectory: true))
        return try XCTUnwrap(result.manifest, "diagnostics: \(result.diagnostics.map(\.rendered))")
    }

    private func assertNoStagingLeftovers(in pluginsDir: URL, file: StaticString = #filePath, line: UInt = #line) {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: pluginsDir.path)) ?? []
        XCTAssertFalse(entries.contains { $0.hasPrefix(".palette-install-") || $0.hasPrefix(".palette-backup-") }, "leftovers: \(entries)", file: file, line: line)
    }

    func testInstallFromGitIntoConfigPluginsDirectory() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.2.3")
        let root = try makeTempDirectory("palette-cli-install")
        // Honors XDG_CONFIG_HOME for the default plugins directory.
        let paths = PalettePaths.resolve(
            environment: [
                "XDG_CONFIG_HOME": root.appendingPathComponent("xdg").path,
                "PALETTE_HOME": root.path,
                "PALETTE_STATE_DIR": root.appendingPathComponent("state").path,
                "PALETTE_CACHE_DIR": root.appendingPathComponent("cache").path,
            ],
            home: root.path,
            bundleIdentifier: nil
        )
        XCTAssertEqual(paths.pluginsDir, root.appendingPathComponent("xdg/palette/plugins", isDirectory: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.path))

        let result = runCLI(["plugins", "install", "git+file://\(repo.path)"], paths: paths)
        XCTAssertEqual(result.code, 0, "stderr: \(result.stderr)")
        let installedDir = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)
        let head = try runGit(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(result.stdout, ["Installed acme.plugin 1.2.3 at \(installedDir.path) (commit \(String(head.prefix(12))))"])
        let records = try PalettePluginInstaller.installRecords(paths: paths)
        XCTAssertEqual(records["acme.plugin"]?.commit, head)
        XCTAssertEqual(records["acme.plugin"]?.ref, nil)
        let recordsFile = PalettePluginInstaller.installRecordsFile(paths: paths)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: recordsFile.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o777, 0o600)

        let manifest = try installedManifest(in: paths.pluginsDir, id: "acme.plugin")
        XCTAssertEqual(manifest.id, "acme.plugin")
        XCTAssertEqual(manifest.version, "1.2.3")
        XCTAssertEqual(manifest.name, "Acme Plugin")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("plugin.toml").path))
        let entry = installedDir.appendingPathComponent("bin/run")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: entry.path))
        var info = stat()
        XCTAssertEqual(lstat(entry.path, &info), 0)
        XCTAssertNotEqual(Int(info.st_mode) & 0o111, 0, "executable bits must survive the copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent(".git").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallRefusesExistingTargetUnlessForced() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        let root = try makeTempDirectory("palette-cli-install-force")
        let paths = makePaths(root: root)

        let first = runCLI(["plugins", "install", "git+\(repo.path)"], paths: paths)
        XCTAssertEqual(first.code, 0, "stderr: \(first.stderr)")
        let installedDir = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")

        try commitFile(in: repo, path: "plugin.toml", contents: pluginTOML(id: "acme.plugin", version: "2.0.0"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: installedDir.appendingPathComponent("plugin.toml").path
        )
        let refusal = runCLI(["plugins", "install", "git+file://\(repo.path)"], paths: paths)
        XCTAssertEqual(refusal.code, 1)
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("already installed"))
        XCTAssertTrue(refusal.stderr.joined(separator: "\n").contains("--force"))
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let forced = runCLI(["plugins", "install", "git+file://\(repo.path)", "--force"], paths: paths)
        XCTAssertEqual(forced.code, 0, "stderr: \(forced.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "2.0.0")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installedDir.appendingPathComponent("bin/run").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallRefBranch() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        try runGit(["checkout", "-b", "v2"], in: repo)
        try commitFile(in: repo, path: "plugin.toml", contents: pluginTOML(id: "acme.plugin", version: "2.0.0"))
        try runGit(["checkout", "main"], in: repo)

        let root = try makeTempDirectory("palette-cli-install-ref")
        let paths = makePaths(root: root)

        let missingRef = runCLI(["plugins", "install", "git+file://\(repo.path)", "--ref", "does-not-exist"], paths: paths)
        XCTAssertEqual(missingRef.code, 1)
        XCTAssertTrue(missingRef.stderr.joined(separator: "\n").contains("git clone failed"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.appendingPathComponent("acme.plugin").path))

        let installed = runCLI(["plugins", "install", "git+file://\(repo.path)", "--ref", "v2"], paths: paths)
        XCTAssertEqual(installed.code, 0, "stderr: \(installed.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "2.0.0")
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallBadManifestsFailAndCleanUp() throws {
        let root = try makeTempDirectory("palette-cli-install-bad")
        let paths = makePaths(root: root)
        let target = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)

        let missing = try makeTempDirectory("palette-cli-git-missing")
        try runGit(["init"], in: missing)
        try "readme".write(to: missing.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(["add", "-A"], in: missing)
        try runGit(["commit", "-m", "no manifest"], in: missing)
        let missingResult = runCLI(["plugins", "install", "git+file://\(missing.path)"], paths: paths)
        XCTAssertEqual(missingResult.code, 1)
        XCTAssertTrue(missingResult.stderr.joined(separator: "\n").contains("no plugin.toml"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let badProtocol = try makeGitRepo(
            manifest: pluginTOML(id: "acme.plugin", protocolVersion: 2)
        )
        let protocolResult = runCLI(["plugins", "install", "git+file://\(badProtocol.path)"], paths: paths)
        XCTAssertEqual(protocolResult.code, 1)
        let protocolMessage = protocolResult.stderr.joined(separator: "\n")
        XCTAssertTrue(protocolMessage.contains("Invalid plugin manifest"), protocolMessage)
        XCTAssertTrue(protocolMessage.contains("protocol"), protocolMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let badCapability = try makeGitRepo(
            manifest: pluginTOML(id: "acme.plugin", capability: "not_a_capability")
        )
        let capabilityResult = runCLI(["plugins", "install", "git+file://\(badCapability.path)"], paths: paths)
        XCTAssertEqual(capabilityResult.code, 1)
        XCTAssertTrue(capabilityResult.stderr.joined(separator: "\n").contains("Invalid plugin manifest"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let missingEntry = try makeGitRepo(
            manifest: pluginTOML(id: "acme.plugin", entry: "./bin/missing")
        )
        let entryResult = runCLI(["plugins", "install", "git+file://\(missingEntry.path)"], paths: paths)
        XCTAssertEqual(entryResult.code, 1)
        XCTAssertTrue(entryResult.stderr.joined(separator: "\n").contains("entry"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let nonExecutable = try makeGitRepo(entryMode: 0o644)
        let modeResult = runCLI(["plugins", "install", "git+file://\(nonExecutable.path)"], paths: paths)
        XCTAssertEqual(modeResult.code, 1)
        XCTAssertTrue(modeResult.stderr.joined(separator: "\n").contains("executable"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        let invalidTOML = try makeGitRepo(manifest: "id = \"acme.plugin\"\nnot toml [")
        let tomlResult = runCLI(["plugins", "install", "git+file://\(invalidTOML.path)"], paths: paths)
        XCTAssertEqual(tomlResult.code, 1)
        XCTAssertTrue(tomlResult.stderr.joined(separator: "\n").contains("Invalid plugin manifest"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallPinnedCommitAndRevAlias() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        let first = try runGit(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        try commitFile(in: repo, path: "plugin.toml", contents: pluginTOML(id: "acme.plugin", version: "2.0.0"))
        let second = try runGit(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotEqual(first, second)

        let root = try makeTempDirectory("palette-cli-install-pin")
        let paths = makePaths(root: root)

        let pinned = runCLI(["plugins", "install", "git+file://\(repo.path)", "--ref", first], paths: paths)
        XCTAssertEqual(pinned.code, 0, "stderr: \(pinned.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")
        XCTAssertTrue(pinned.stdout.first?.contains("commit \(first.prefix(12))") == true, "\(pinned.stdout)")
        var records = try PalettePluginInstaller.installRecords(paths: paths)
        XCTAssertEqual(records["acme.plugin"]?.commit, first)
        XCTAssertEqual(records["acme.plugin"]?.ref, first)
        let recordsFile = PalettePluginInstaller.installRecordsFile(paths: paths)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: recordsFile.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o777, 0o600)
        assertNoStagingLeftovers(in: paths.pluginsDir)

        // --rev is an alias, accepts abbreviated commit hashes and replaces with --force.
        let short = String(first.prefix(10))
        let replaced = runCLI(["plugins", "install", "git+file://\(repo.path)", "--rev", short, "--force"], paths: paths)
        XCTAssertEqual(replaced.code, 0, "stderr: \(replaced.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")
        records = try PalettePluginInstaller.installRecords(paths: paths)
        XCTAssertEqual(records["acme.plugin"]?.commit, first)
        XCTAssertEqual(records["acme.plugin"]?.ref, short)
        assertNoStagingLeftovers(in: paths.pluginsDir)

        // Unknown commit fails visibly and leaves the installed plugin untouched.
        let missing = runCLI([
            "plugins", "install", "git+file://\(repo.path)",
            "--ref", String(repeating: "0", count: 40), "--force",
        ], paths: paths)
        XCTAssertEqual(missing.code, 1)
        XCTAssertTrue(missing.stderr.joined(separator: "\n").contains("not found"), "\(missing.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallRejectsEscapingSymlinksButAllowsInternalOnes() throws {
        let root = try makeTempDirectory("palette-cli-install-symlink")
        let paths = makePaths(root: root)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.txt")
        try "secret".write(to: secret, atomically: true, encoding: .utf8)

        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        try FileManager.default.createSymbolicLink(
            atPath: repo.appendingPathComponent("leak.txt").path,
            withDestinationPath: secret.path
        )
        try runGit(["add", "-A"], in: repo)
        try runGit(["commit", "-m", "add escaping symlink"], in: repo)
        let rejected = runCLI(["plugins", "install", "git+file://\(repo.path)"], paths: paths)
        XCTAssertEqual(rejected.code, 1)
        let message = rejected.stderr.joined(separator: "\n")
        XCTAssertTrue(message.contains("Unsafe symlink"), message)
        XCTAssertTrue(message.contains("escapes the plugin directory"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.appendingPathComponent("acme.plugin").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        // A relative symlink that resolves outside the plugin root is rejected too.
        let relativeRepo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        try FileManager.default.createSymbolicLink(
            atPath: relativeRepo.appendingPathComponent("bin").appendingPathComponent("escape").path,
            withDestinationPath: "../../outside/secret.txt"
        )
        try runGit(["add", "-A"], in: relativeRepo)
        try runGit(["commit", "-m", "add relative escaping symlink"], in: relativeRepo)
        let relativeRejected = runCLI(["plugins", "install", "git+file://\(relativeRepo.path)"], paths: paths)
        XCTAssertEqual(relativeRejected.code, 1)
        XCTAssertTrue(relativeRejected.stderr.joined().contains("Unsafe symlink"), "\(relativeRejected.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.appendingPathComponent("acme.plugin").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)

        // A symlink that stays inside the plugin directory is copied as-is.
        let goodRepo = try makeGitRepo(id: "acme.plugin", version: "1.2.0")
        try FileManager.default.createSymbolicLink(
            atPath: goodRepo.appendingPathComponent("bin").appendingPathComponent("alias").path,
            withDestinationPath: "run"
        )
        try runGit(["add", "-A"], in: goodRepo)
        try runGit(["commit", "-m", "add internal symlink"], in: goodRepo)
        let accepted = runCLI(["plugins", "install", "git+file://\(goodRepo.path)"], paths: paths)
        XCTAssertEqual(accepted.code, 0, "stderr: \(accepted.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.2.0")
        let alias = paths.pluginsDir.appendingPathComponent("acme.plugin/bin/alias")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path), "run")
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testInstallFailureLeavesExistingPluginUntouched() throws {
        let repo = try makeGitRepo(id: "acme.plugin", version: "1.0.0")
        let root = try makeTempDirectory("palette-cli-install-preserve")
        let paths = makePaths(root: root)
        let first = runCLI(["plugins", "install", "git+file://\(repo.path)"], paths: paths)
        XCTAssertEqual(first.code, 0, "stderr: \(first.stderr)")
        let installedDir = paths.pluginsDir.appendingPathComponent("acme.plugin", isDirectory: true)
        let marker = installedDir.appendingPathComponent("marker.txt")
        try "keep".write(to: marker, atomically: true, encoding: .utf8)

        // Broken new manifest: --force must validate before replacing.
        try commitFile(in: repo, path: "plugin.toml", contents: pluginTOML(id: "acme.plugin", version: "2.0.0", protocolVersion: 2))
        let broken = runCLI(["plugins", "install", "git+file://\(repo.path)", "--force"], paths: paths)
        XCTAssertEqual(broken.code, 1)
        XCTAssertTrue(broken.stderr.joined().contains("Invalid plugin manifest"), "\(broken.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "keep")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installedDir.appendingPathComponent("bin/run").path))
        assertNoStagingLeftovers(in: paths.pluginsDir)
    }

    func testPluginsLinkCreatesAndReplacesSymlink() throws {
        let root = try makeTempDirectory("palette-cli-link")
        let paths = makePaths(root: root)
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")
        let source = root.appendingPathComponent("dev/acme.plugin", isDirectory: true)
        try writeLocalPlugin(
            directory: source,
            id: "acme.plugin",
            version: "1.0.0",
            capabilities: ["command"],
            trigger: "uuid"
        )

        let linked = runCLI(["plugins", "link", source.path], socketPath: missing, paths: paths)
        XCTAssertEqual(linked.code, 0, "stderr: \(linked.stderr)")
        let target = paths.pluginsDir.appendingPathComponent("acme.plugin")
        let expectedSource = source.resolvingSymlinksInPath().path
        XCTAssertEqual(linked.stdout, ["Linked acme.plugin at \(target.path) -> \(expectedSource)"])
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: target.path)
        XCTAssertEqual(destination, expectedSource)
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "1.0.0")

        // Edits in the development directory are seen through the link.
        try writeLocalPlugin(
            directory: source,
            id: "acme.plugin",
            version: "2.0.0",
            capabilities: ["command"],
            trigger: "uuid"
        )
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "2.0.0")

        let doctor = runCLI(["plugins", "doctor"], socketPath: missing, paths: paths)
        XCTAssertEqual(doctor.code, 0, "stdout: \(doctor.stdout)")
        XCTAssertTrue(doctor.stdout.contains { $0.contains("doctor: no problems found") }, "\(doctor.stdout)")

        let refused = runCLI(["plugins", "link", source.path], socketPath: missing, paths: paths)
        XCTAssertEqual(refused.code, 1)
        XCTAssertTrue(refused.stderr.joined().contains("already installed"), "\(refused.stderr)")
        let forced = runCLI(["plugins", "link", source.path, "--force"], socketPath: missing, paths: paths)
        XCTAssertEqual(forced.code, 0, "stderr: \(forced.stderr)")
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: target.path),
            expectedSource
        )
        assertNoStagingLeftovers(in: paths.pluginsDir)

        // Invalid manifest, missing source and self-link all fail visibly.
        let brokenSource = root.appendingPathComponent("dev/broken.plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenSource, withIntermediateDirectories: true)
        try "id = \"broken.plugin\"\n".write(
            to: brokenSource.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )
        let invalid = runCLI(["plugins", "link", brokenSource.path], socketPath: missing, paths: paths)
        XCTAssertEqual(invalid.code, 1)
        XCTAssertTrue(invalid.stderr.joined().contains("Invalid plugin manifest"), "\(invalid.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.pluginsDir.appendingPathComponent("broken.plugin").path))

        let missingSource = runCLI(["plugins", "link", root.appendingPathComponent("nope").path], socketPath: missing, paths: paths)
        XCTAssertEqual(missingSource.code, 1)
        XCTAssertTrue(missingSource.stderr.joined().contains("Plugin directory not found"), "\(missingSource.stderr)")

        let selfLink = runCLI(["plugins", "link", target.path, "--force"], socketPath: missing, paths: paths)
        XCTAssertEqual(selfLink.code, 1)
        XCTAssertTrue(selfLink.stderr.joined().contains("already the installed plugins directory entry"), "\(selfLink.stderr)")
        XCTAssertEqual(try installedManifest(in: paths.pluginsDir, id: "acme.plugin").version, "2.0.0")
    }

    func testPluginsDoctorReportsProblemsAndCleanState() throws {
        let root = try makeTempDirectory("palette-cli-doctor")
        let paths = makePaths(root: root)
        let missing = URL(fileURLWithPath: "/tmp/palette-missing-\(UUID().uuidString).sock")

        let clean = runCLI(["plugins", "doctor"], socketPath: missing, paths: paths)
        XCTAssertEqual(clean.code, 0, "stdout: \(clean.stdout)")
        XCTAssertTrue(clean.stdout.contains { $0.hasPrefix("ok:") }, "\(clean.stdout)")
        XCTAssertTrue(clean.stdout.last?.contains("doctor: no problems found") == true, "\(clean.stdout)")

        try FileManager.default.createDirectory(at: paths.pluginsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.stateDir, withIntermediateDirectories: true)
        try writeLocalPlugin(
            directory: paths.pluginsDir.appendingPathComponent("cmda"),
            id: "cmda",
            version: "1.0.0",
            capabilities: ["command"],
            trigger: "shared"
        )
        try writeLocalPlugin(
            directory: paths.pluginsDir.appendingPathComponent("cmdb"),
            id: "cmdb",
            version: "1.0.0",
            capabilities: ["command"],
            trigger: "shared"
        )
        let broken = paths.pluginsDir.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "id = \"broken\"\nname = \"Broken\"\n".write(
            to: broken.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: paths.pluginsDir.appendingPathComponent(".palette-install-cmda-123", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: paths.pluginsDir.appendingPathComponent("dead").path,
            withDestinationPath: root.appendingPathComponent("missing-source").path
        )
        let db = paths.pluginsDatabaseFile
        try Data("db".utf8).write(to: db)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: db.path)
        try Data("key".utf8).write(to: paths.stateDir.appendingPathComponent("plugins.db.key"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: paths.stateDir.appendingPathComponent("plugins.db.key").path
        )
        try Data("not a socket".utf8).write(to: paths.socketFile)
        try "{not json".write(
            to: PalettePluginInstaller.installRecordsFile(paths: paths),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
        try """
        [capabilities]
        command = "cmda"
        passwords = "ghost"
        """.write(to: paths.configFile, atomically: true, encoding: .utf8)

        let messy = runCLI(["plugins", "doctor"], socketPath: missing, paths: paths)
        XCTAssertEqual(messy.code, 1, "stdout: \(messy.stdout)")
        let output = messy.stdout.joined(separator: "\n")
        XCTAssertTrue(output.contains("stale staging entry"), output)
        XCTAssertTrue(output.contains("plugin 'broken': error"), output)
        XCTAssertTrue(output.contains("plugin link 'dead' points to a missing directory"), output)
        XCTAssertTrue(output.contains("trigger '/shared' is claimed by cmda, cmdb"), output)
        XCTAssertTrue(output.contains("plugins.db permissions are 644 (expected 600)"), output)
        XCTAssertTrue(output.contains("socket path exists but is not a socket"), output)
        XCTAssertTrue(output.contains("plugin-installs.json is not readable"), output)
        XCTAssertTrue(output.contains("Capability 'command' has no generic trigger"), output)
        XCTAssertTrue(output.contains("[capabilities] passwords selects 'ghost'"), output)
        XCTAssertTrue(output.contains("doctor: "), output)
        XCTAssertTrue(messy.stderr.isEmpty, "\(messy.stderr)")

        // Fix the errors (warnings such as the trigger collision may remain).
        try FileManager.default.removeItem(at: broken)
        try FileManager.default.removeItem(at: paths.pluginsDir.appendingPathComponent("dead"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: db.path)
        try FileManager.default.removeItem(at: paths.socketFile)
        try FileManager.default.removeItem(at: paths.configFile)
        try FileManager.default.removeItem(at: PalettePluginInstaller.installRecordsFile(paths: paths))
        let recovered = runCLI(["plugins", "doctor"], socketPath: missing, paths: paths)
        XCTAssertEqual(recovered.code, 0, "stdout: \(recovered.stdout)")
        let recoveredOutput = recovered.stdout.joined(separator: "\n")
        XCTAssertTrue(recoveredOutput.contains("plugins.db permissions are 600"), recoveredOutput)
        XCTAssertTrue(recoveredOutput.contains("plugins.db.key permissions are 600"), recoveredOutput)
        XCTAssertTrue(recoveredOutput.contains("warning: trigger '/shared' is claimed by cmda, cmdb"), recoveredOutput)
        XCTAssertTrue(recoveredOutput.contains("doctor: no problems found (2 warnings)"), recoveredOutput)
    }

    private func writeLocalPlugin(
        directory: URL,
        id: String,
        version: String,
        capabilities: [String],
        trigger: String
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let entry = directory.appendingPathComponent("bin/run")
        try "#!/bin/sh\nexit 0\n".write(to: entry, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
        let capability = capabilities.first ?? "command"
        let toml = """
        id = "\(id)"
        name = "\(id)"
        version = "\(version)"
        protocol = 1
        entry = ["./bin/run"]
        capabilities = [\(capabilities.map { "\"\($0)\"" }.joined(separator: ", "))]

        [[triggers]]
        trigger = "\(trigger)"
        capability = "\(capability)"
        label = "\(id)"
        """
        try (toml + "\n").write(
            to: directory.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )
    }
}
