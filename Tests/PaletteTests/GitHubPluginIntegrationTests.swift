import Foundation
import XCTest
import PaletteCore
import PalettePlatform
import PaletteRuntime
import PalettePluginSDK
@testable import PaletteProviders

private final class GitHubIntegrationBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var notificationsStorage: [String] = []
    private var terminalsStorage: [(command: [String], cwd: String?)] = []
    private var confirmsStorage: [(title: String, message: String?)] = []
    private var promptsStorage: [(kind: PromptKind, title: String, placeholder: String?)] = []
    private var promptResponses: [String?] = []
    private var confirmResult = true

    func setConfirmResult(_ value: Bool) {
        lock.withLock { confirmResult = value }
    }

    func setPromptResponses(_ responses: [String?]) {
        lock.withLock { promptResponses = responses }
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock {
            promptsStorage.append((kind, title, placeholder))
            guard !promptResponses.isEmpty else { return nil }
            return promptResponses.removeFirst()
        }
    }

    func notify(_ message: String) async {
        lock.withLock { notificationsStorage.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}

    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        lock.withLock {
            confirmsStorage.append((title, message))
            return confirmResult
        }
    }

    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        lock.withLock { terminalsStorage.append((command, cwd)) }
        return true
    }

    var notifications: [String] { lock.withLock { notificationsStorage } }
    var terminals: [(command: [String], cwd: String?)] { lock.withLock { terminalsStorage } }
    var confirms: [(title: String, message: String?)] { lock.withLock { confirmsStorage } }
    var prompts: [(kind: PromptKind, title: String, placeholder: String?)] { lock.withLock { promptsStorage } }
}

private actor GitHubConsentLog {
    private(set) var requests: [PluginConsentRequest] = []

    func ask(_ request: PluginConsentRequest) -> PermissionDecision {
        requests.append(request)
        return .allow
    }
}

final class GitHubPluginIntegrationTests: XCTestCase {
    private var originalEnvironment: [String: String] = [:]

    override func setUp() {
        super.setUp()
        originalEnvironment = ProcessInfo.processInfo.environment
    }

    override func tearDown() {
        for key in ["PATH", "PALETTE_GH_PATH", "PALETTE_CACHE_DIR", "PALETTE_STATE_DIR", "PALETTE_CONFIG_DIR", "PALETTE_PLUGIN_ID"] {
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
            root.appendingPathComponent(".build-ghb/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-ghb/arm64-apple-darwin/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-ghb/arm64-apple-macosx/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-ghb/x86_64-apple-macosx/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-m5b/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-m5b/arm64-apple-darwin/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-m5b/arm64-apple-macosx/debug/GitHubPlugin"),
            root.appendingPathComponent(".build-m5b/x86_64-apple-macosx/debug/GitHubPlugin"),
            root.appendingPathComponent(".build/debug/GitHubPlugin"),
            root.appendingPathComponent(".build/arm64-apple-darwin/debug/GitHubPlugin"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/GitHubPlugin"),
            root.appendingPathComponent(".build/x86_64-apple-macosx/debug/GitHubPlugin"),
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw XCTSkip("GitHubPlugin executable not built; run `swift build --product GitHubPlugin`")
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-gh-plugin-\(UUID().uuidString)", isDirectory: true)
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
        let dir = bundled.appendingPathComponent("github", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifestSource = repoRoot().appendingPathComponent("Resources/Plugins/github/plugin.toml")
        try FileManager.default.copyItem(at: manifestSource, to: dir.appendingPathComponent("plugin.toml"))
        let targetBinary = dir.appendingPathComponent("github-plugin")
        try FileManager.default.copyItem(at: binary, to: targetBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBinary.path)
        return bundled
    }

    private func writeFixture(_ root: URL, name: String, json: String) throws -> URL {
        let payloads = root.appendingPathComponent("payloads", isDirectory: true)
        try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
        let url = payloads.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        return url
    }

    private func configuredEnvironment(root: URL, bin: URL) {
        let path = bin.path + ":" + (originalEnvironment["PATH"] ?? "/usr/bin:/bin")
        setenv("PATH", path, 1)
        setenv("PALETTE_CACHE_DIR", root.appendingPathComponent("plugin-cache").path, 1)
        setenv("PALETTE_STATE_DIR", root.appendingPathComponent("plugin-state").path, 1)
    }

    @discardableResult
    private func writeFakeGH(in root: URL) throws -> URL {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let payloads = root.appendingPathComponent("payloads", isDirectory: true)
        try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
        let pr = try writeFixture(root, name: "pr.json", json: #"[{"number":1,"title":"PR one","state":"OPEN","isDraft":false,"url":"https://github.com/o/r/pull/1"}]"#)
        let issue = try writeFixture(root, name: "issue.json", json: #"[{"number":2,"title":"Issue two","state":"OPEN","url":"https://github.com/o/r/issues/2"}]"#)
        let authored = try writeFixture(root, name: "authored.json", json: #"[{"number":1,"title":"PR one","state":"OPEN","url":"https://github.com/o/r/pull/1","repository":{"nameWithOwner":"o/r"}}]"#)
        let review = try writeFixture(root, name: "review.json", json: #"[{"number":3,"title":"PR three","state":"OPEN","url":"https://github.com/o/r/pull/3","repository":{"nameWithOwner":"o/r"}}]"#)
        let issues = try writeFixture(root, name: "issues.json", json: #"[{"number":2,"title":"Issue two","state":"OPEN","url":"https://github.com/o/r/issues/2","repository":{"nameWithOwner":"o/r"}}]"#)
        let repos = try writeFixture(root, name: "repos.json", json: #"[{"nameWithOwner":"o/r","description":"A repo","isPrivate":true,"updatedAt":"2026-12-18T00:00:00Z","url":"https://github.com/o/r"}]"#)
        let runs = try writeFixture(root, name: "runs.json", json: #"[{"databaseId":101,"displayTitle":"CI run","workflowName":"CI","headBranch":"main","status":"in_progress","conclusion":"","createdAt":"2026-12-18T00:00:00Z","url":"https://github.com/o/r/actions/runs/101"},{"databaseId":102,"displayTitle":"Old run","workflowName":"CI","headBranch":"main","status":"completed","conclusion":"success","createdAt":"2026-12-18T00:00:00Z","url":"https://github.com/o/r/actions/runs/102"}]"#)
        let notifications = try writeFixture(root, name: "notifications.json", json: #"[{"id":"1","unread":true,"reason":"review_requested","subject":{"title":"Review me","type":"PullRequest","url":"https://api.github.com/repos/o/r/pulls/7"},"repository":{"full_name":"o/r"}}]"#)
        let log = root.appendingPathComponent("gh.log")
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: Data())
        }
        let mode = root.appendingPathComponent("gh.mode")
        try "ok".write(to: mode, atomically: true, encoding: .utf8)
        let script = bin.appendingPathComponent("gh")
        let quote: (URL) -> String = { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let body = """
        #!/bin/sh
        printf '%s\\n' "$*" >> \(quote(log))
        MODE=$(/bin/cat \(quote(mode)) 2>/dev/null || /bin/echo ok)
        if [ "$MODE" = "fail-issues" ] && [ "$1" = "search" ] && [ "$2" = "issues" ]; then
          /bin/echo 'HTTP 500: issues unavailable' >&2
          exit 1
        fi
        if [ "$MODE" = "scope" ] && [ "$1" = "api" ] && [ "$2" = "notifications" ]; then
          /bin/echo 'HTTP 403: missing required scopes [notifications]' >&2
          exit 1
        fi
        if [ "$1" = "repo" ] && [ "$2" = "list" ]; then /bin/cat \(quote(repos)); exit 0; fi
        if [ "$1" = "pr" ] && [ "$2" = "list" ]; then /bin/cat \(quote(pr)); exit 0; fi
        if [ "$1" = "issue" ] && [ "$2" = "list" ]; then /bin/cat \(quote(issue)); exit 0; fi
        if [ "$1" = "search" ] && [ "$2" = "prs" ]; then
          case "$*" in
            *"--review-requested=@me"*) /bin/cat \(quote(review)) ;;
            *) /bin/cat \(quote(authored)) ;;
          esac
          exit 0
        fi
        if [ "$1" = "search" ] && [ "$2" = "issues" ]; then /bin/cat \(quote(issues)); exit 0; fi
        if [ "$1" = "run" ] && [ "$2" = "list" ]; then /bin/cat \(quote(runs)); exit 0; fi
        if [ "$1" = "api" ] && [ "$2" = "notifications" ]; then /bin/cat \(quote(notifications)); exit 0; fi
        if [ "$1" = "repo" ] && [ "$2" = "view" ]; then printf '%s\\n' 'o/r'; exit 0; fi
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then exit 0; fi
        exit 0
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let repoDir = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let apiDir = root.appendingPathComponent("api", isDirectory: true)
        try FileManager.default.createDirectory(at: apiDir, withIntermediateDirectories: true)
        let projectList = try writeFixture(
            root,
            name: "project_list.tsv",
            json: "repo\t\(repoDir.path)\trepo\napi\t\(apiDir.path)\tapi\n"
        )
        let branches = try writeFixture(
            root,
            name: "branches.json",
            json: #"{"repository":"\#(repoDir.path)","current":"main","local":["main","feature/x"],"origin":["main","release"]}"#
        )
        let devxLog = root.appendingPathComponent("devx.log")
        if !FileManager.default.fileExists(atPath: devxLog.path) {
            FileManager.default.createFile(atPath: devxLog.path, contents: Data())
        }
        let devxMode = root.appendingPathComponent("devx.mode")
        try "ok".write(to: devxMode, atomically: true, encoding: .utf8)
        let devx = bin.appendingPathComponent("devx")
        let devxBody = """
        #!/bin/sh
        printf '%s\\n' "$*" >> \(quote(devxLog))
        MODE=$(/bin/cat \(quote(devxMode)) 2>/dev/null || /bin/echo ok)
        if [ "$1" = "project" ] && [ "$2" = "list" ]; then
          if [ "$MODE" = "no-projects" ]; then exit 0; fi
          /bin/cat \(quote(projectList)); exit 0
        fi
        if [ "$1" = "branches" ]; then
          if [ "$MODE" = "old" ]; then
            /bin/echo "error: unrecognized subcommand 'branches'" >&2
            exit 2
          fi
          if [ "$MODE" = "no-repo" ]; then
            /bin/echo "Error: . is not inside a Git repository" >&2
            exit 1
          fi
          if [ "$MODE" = "fail" ]; then
            /bin/echo "Error: branches failed" >&2
            exit 1
          fi
          /bin/cat \(quote(branches)); exit 0
        fi
        if [ "$1" = "worktree" ]; then
          if [ "$MODE" = "worktree-fail" ]; then
            /bin/echo "Error: a project named 'feature-x' is already registered" >&2
            exit 1
          fi
          /bin/echo "Created"; exit 0
        fi
        exit 0
        """
        try devxBody.write(to: devx, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: devx.path)

        let gitLog = root.appendingPathComponent("git.log")
        if !FileManager.default.fileExists(atPath: gitLog.path) {
            FileManager.default.createFile(atPath: gitLog.path, contents: Data())
        }
        let gitMode = root.appendingPathComponent("git.mode")
        try "ok".write(to: gitMode, atomically: true, encoding: .utf8)
        let git = bin.appendingPathComponent("git")
        let gitBody = """
        #!/bin/sh
        printf '%s\\n' "$*" >> \(quote(gitLog))
        MODE=$(/bin/cat \(quote(gitMode)) 2>/dev/null || /bin/echo ok)
        if [ "$1" = "-C" ] && [ "$3" = "remote" ]; then
          if [ "$MODE" = "no-remote" ]; then
            /bin/echo "fatal: No such remote 'origin'" >&2
            exit 2
          fi
          /bin/echo "git@github.com:owner/repo.git"
          exit 0
        fi
        if [ "$MODE" = "checkout-fail" ]; then
          /bin/echo "error: Your local changes would be overwritten" >&2
          exit 1
        fi
        exit 0
        """
        try gitBody.write(to: git, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        return bin
    }

    private func makeHost(
        root: URL,
        bundled: URL,
        paths: PalettePaths,
        store: PluginStore,
        bridge: GitHubIntegrationBridge,
        consent: @escaping PluginConsentHandler = { _ in .allow },
        settings: [String: JSONValue]? = nil
    ) -> PluginHost {
        let devxConfig = root.appendingPathComponent("devx.toml")
        let devRoot = root.appendingPathComponent("dev-root", isDirectory: true)
        if !FileManager.default.fileExists(atPath: devxConfig.path) {
            let toml = """
            [[roots]]
            name = "dev"
            path = "\(devRoot.path)"
            """
            try? toml.write(to: devxConfig, atomically: true, encoding: .utf8)
        }
        return PluginHost(
            bundledDirectory: bundled,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: consent,
            options: PluginHostOptions(
                requestTimeout: .seconds(5),
                handshakeTimeout: .seconds(3),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test",
            settings: settings ?? [
                "cwd": .string(root.path),
                "devx_config": .string(devxConfig.path),
                "tools_path": .array([]),
            ]
        )
    }

    private func plugin(_ host: PluginHost) throws -> PluginProvider {
        let provider = host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == "github" }
        return try XCTUnwrap(provider, "missing github provider; have \(host.providers.map { $0.descriptor.id })")
    }

    private func ghLog(_ root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent("gh.log"), encoding: .utf8)
    }

    private func devxLog(_ root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent("devx.log"), encoding: .utf8)
    }

    private func gitLog(_ root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent("git.log"), encoding: .utf8)
    }

    private func clearGHLog(_ root: URL) throws {
        try "".write(to: root.appendingPathComponent("gh.log"), atomically: true, encoding: .utf8)
    }

    private func makeReady(
        _ label: String = #function
    ) async throws -> (
        root: URL,
        host: PluginHost,
        provider: PluginProvider,
        bridge: GitHubIntegrationBridge,
        registry: ProviderRegistry
    ) {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try pluginBinary()
        let bundled = try installPlugin(root, binary: binary)
        let bin = try writeFakeGH(in: root)
        configuredEnvironment(root: root, bin: bin)
        let bridge = GitHubIntegrationBridge()
        let host = makeHost(root: root, bundled: bundled, paths: paths, store: store, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }
        let provider = try plugin(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))
        return (root, host, provider, bridge, registry)
    }

    // MARK: - Triggers, rail and actions

    func testTriggersRailMetadataCacheAndActionsThroughPluginHost() async throws {
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try pluginBinary()
        let bundled = try installPlugin(root, binary: binary)
        let bin = try writeFakeGH(in: root)
        configuredEnvironment(root: root, bin: bin)
        let bridge = GitHubIntegrationBridge()
        let consent = GitHubConsentLog()
        let host = makeHost(
            root: root,
            bundled: bundled,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: { request in await consent.ask(request) }
        )
        addTeardownBlock { await host.shutdownAll() }
        let provider = try plugin(host)
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))

        // A real search forces the initialize handshake and marks the plugin ready.
        let context = await registry.search(raw: "/gh o/r")
        XCTAssertEqual(host.status(for: "github"), .ready)
        XCTAssertEqual(provider.status, .ready)

        // Seven triggers: overview, PRs, issues, actions, notifications, repos, branches.
        let descriptor = provider.descriptor
        XCTAssertEqual(descriptor.id, "github")
        XCTAssertEqual(descriptor.name, "GitHub")
        XCTAssertEqual(descriptor.trigger, "gh")
        XCTAssertEqual(descriptor.priority, 44)
        XCTAssertEqual(descriptor.group, ProviderGroup(id: "github", name: "GitHub", order: 10))
        XCTAssertEqual(descriptor.allTriggers, ["gh", "ghp", "ghi", "gha", "ghn", "ghr", "ghb"])
        let entries = ProviderRail.entries(for: host.providers.map(\.descriptor))
        let group = try XCTUnwrap(entries.first { $0.id == "group:github" })
        XCTAssertEqual(group.title, "GitHub")
        XCTAssertEqual(group.icon, "symbol:chevron.left.forwardslash.chevron.right")
        XCTAssertEqual(group.children.map(\.trigger), ["gh", "ghp", "ghi", "gha", "ghn", "ghr", "ghb"])
        XCTAssertEqual(group.children.map(\.id), ["gh", "ghp", "ghi", "gha", "ghn", "ghr", "ghb"])
        XCTAssertEqual(group.children.map(\.title), [
            "Overview", "PRs", "Issues", "Actions", "Notifications", "Repositories", "Branches",
        ])
        XCTAssertEqual(group.children.map(\.icon), [
            "symbol:chevron.left.forwardslash.chevron.right",
            "symbol:arrow.triangle.pull",
            "symbol:exclamationmark.circle",
            "symbol:play.rectangle",
            "symbol:bell",
            "symbol:folder",
            "symbol:arrow.triangle.branch",
        ])
        for trigger in ["gh", "ghp", "ghi", "gha", "ghn", "ghr", "ghb"] {
            let parsed = registry.parser.parse("/\(trigger) hello")
            XCTAssertEqual(parsed.providerID, "github")
            XCTAssertEqual(parsed.trigger, trigger)
        }

        // `/gh o/r` loads the repository listing through the plugin.
        XCTAssertEqual(context.items.map(\.id), ["pr:1", "issue:2"])
        XCTAssertEqual(context.items.first?.providerID, "github")
        XCTAssertEqual(context.items.first?.actions.first?.kind, .openURL)
        XCTAssertEqual(context.items.first?.actions.first?.value, .text("https://github.com/o/r/pull/1"))
        XCTAssertEqual(context.items.first?.preview, .text("PR one\n\nPR #1 · OPEN\nhttps://github.com/o/r/pull/1"))
        XCTAssertEqual(context.items.first?.repo, .object(["owner": .string("o"), "name": .string("r")]))
        XCTAssertEqual(context.items.first?.state, "open")

        // Consent was requested once with every declared permission.
        let requests = await consent.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(Set(requests.first?.permissions ?? []), ["terminal", "notify", "network", "files.read"])

        // `/ghr`: repositories, clone + copy-slug actions, and the cache.
        let repos = await registry.search(raw: "/ghr")
        let repoItem = try XCTUnwrap(repos.items.first)
        XCTAssertEqual(repoItem.id, "repo:o/r")
        XCTAssertEqual(repoItem.title, "r")
        XCTAssertEqual(repoItem.subtitle, "A repo")
        XCTAssertEqual(repoItem.badge, "PRIVATE")
        XCTAssertEqual(repoItem.actions.map(\.id), ["open", "clone", "copy-slug"])
        XCTAssertEqual(repoItem.actions[1].title, "Clone into \(root.appendingPathComponent("dev-root").path)")
        XCTAssertEqual(repoItem.actions[2].kind, .copyText)
        XCTAssertEqual(repoItem.actions[2].value, .text("o/r"))
        let beforeCached = try ghLog(root).components(separatedBy: "repo list").count
        _ = await registry.search(raw: "/ghr")
        let afterCached = try ghLog(root).components(separatedBy: "repo list").count
        XCTAssertEqual(afterCached, beforeCached, "second /ghr call inside the 20 s TTL uses the cache")

        let clone = repoItem.actions[1]
        try await provider.activate(repoItem, action: clone)
        var terminals = bridge.terminals
        XCTAssertEqual(terminals.last?.command, [
            bin.appendingPathComponent("devx").path,
            "project", "clone", "dev", "https://github.com/o/r.git",
        ])
        XCTAssertTrue(bridge.notifications.contains("Cloning o/r into dev"))

        // `/ghp`: authored + review groups; checkout offered only with a local clone.
        let devClone = root.appendingPathComponent("dev-root/r/.git", isDirectory: true)
        try FileManager.default.createDirectory(at: devClone, withIntermediateDirectories: true)
        let pulls = await registry.search(raw: "/ghp")
        XCTAssertEqual(pulls.items.map(\.id), ["pr:o/r#1", "pr:o/r#3"])
        XCTAssertEqual(pulls.items.map(\.group), ["Authored", "Review requested"])
        let pullItem = try XCTUnwrap(pulls.items.first)
        XCTAssertEqual(pullItem.actions.map(\.id), ["open", "checkout"])
        let checkout = pullItem.actions[1]
        try await provider.activate(pullItem, action: checkout)
        terminals = bridge.terminals
        XCTAssertEqual(terminals.last?.command, [
            bin.appendingPathComponent("gh").path, "pr", "checkout", "1",
        ])
        XCTAssertEqual(terminals.last?.cwd, root.appendingPathComponent("dev-root/r").path)

        // `/ghi o/r` search issues assigned to me.
        let issues = await registry.search(raw: "/ghi")
        XCTAssertEqual(issues.items.map(\.id), ["issue:o/r#2"])
        XCTAssertEqual(issues.items.first?.group, "o/r")

        // `/gha o/r`: view log + rerun + cancel; host confirm runs gh and notifies.
        let actions = await registry.search(raw: "/gha o/r")
        XCTAssertEqual(actions.items.map(\.id), ["run:o/r#101", "run:o/r#102"])
        let runItem = try XCTUnwrap(actions.items.first)
        XCTAssertEqual(runItem.actions.map(\.id), ["open", "cmd-run-panel", "rerun", "cancel"])
        XCTAssertEqual(runItem.actions[1].kind, .custom)
        let rerun = runItem.actions[2]
        try await provider.activate(runItem, action: rerun)
        XCTAssertEqual(bridge.confirms.last?.title, "Re-run failed jobs for “CI run”?")
        XCTAssertEqual(bridge.confirms.last?.message, "Only the failed jobs run again.")
        XCTAssertTrue(try ghLog(root).contains("run rerun 101 --repo o/r --failed"))
        XCTAssertTrue(bridge.notifications.contains("Re-run started"))
        let cancel = runItem.actions[3]
        try await provider.activate(runItem, action: cancel)
        XCTAssertTrue(try ghLog(root).contains("run cancel 101 --repo o/r"))
        XCTAssertTrue(bridge.notifications.contains("Run cancelled"))

        // `/ghn`: inbox rows and mark-done through gh api.
        let notifications = await registry.search(raw: "/ghn")
        let notificationItem = try XCTUnwrap(notifications.items.first)
        XCTAssertEqual(notificationItem.id, "notification:1")
        XCTAssertEqual(notificationItem.badge, "UNREAD")
        XCTAssertEqual(notificationItem.actions.map(\.id), ["open", "mark-done"])
        try await provider.activate(notificationItem, action: notificationItem.actions[1])
        XCTAssertTrue(try ghLog(root).contains("api -X DELETE notifications/threads/1"))
        XCTAssertTrue(bridge.notifications.contains("Marked done"))

        await host.shutdownAll()
    }

    func testCapabilityOpsOverWireThroughPluginHost() async throws {
        let ready = try await makeReady()
        let provider = ready.provider
        let root = ready.root

        let pulls = try await provider.capabilityRequest("codehost.pullRequests", params: .object([
            "scope": .string("all"),
        ]))
        let pullItems = pulls["items"]?.arrayValue ?? []
        XCTAssertEqual(pullItems.map { $0["id"]?.stringValue }, ["pr:o/r#1", "pr:o/r#3"])
        XCTAssertEqual(pullItems.first?["repo"]?["owner"]?.stringValue, "o")
        XCTAssertEqual(pullItems.first?["ref"]?["kind"]?.stringValue, "pullRequest")
        XCTAssertEqual(pullItems.first?["state"]?.stringValue, "open")

        let issues = try await provider.capabilityRequest("codehost.issues", params: .object([
            "scope": .string("assigned"),
        ]))
        XCTAssertEqual(issues["items"]?.arrayValue?.first?["id"]?.stringValue, "issue:o/r#2")

        let repos = try await provider.capabilityRequest("codehost.repositories", params: .object([
            "query": .string("repo"),
        ]))
        XCTAssertEqual(repos["items"]?.arrayValue?.first?["id"]?.stringValue, "repo:o/r")

        let notifications = try await provider.capabilityRequest("codehost.notifications", params: .object([
            "unreadOnly": .bool(true),
        ]))
        XCTAssertEqual(notifications["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(notifications["items"]?.arrayValue?.first?["id"]?.stringValue, "notification:1")

        // Invalid params surface as a JSON-RPC invalidParams error.
        do {
            _ = try await provider.capabilityRequest("codehost.open", params: .object([
                "repo": .string("not a repo"),
                "kind": .string("issue"),
            ]))
            XCTFail("invalid repo must fail")
        } catch let error as ProviderError {
            XCTAssertTrue(error.localizedDescription.lowercased().contains("invalid params")
                || error.localizedDescription.lowercased().contains("repo"))
        }
        XCTAssertFalse(try ghLog(root).isEmpty)
        await ready.host.shutdownAll()
    }

    func testMissingGHScopeAndErrorRowsAreVisibleThroughPluginHost() async throws {
        // Missing gh: PALETTE_GH_PATH points at a non-executable path so the
        // plugin reports the install row even on a machine with gh installed.
        do {
            let root = try makeRoot()
            let paths = try makePaths(root)
            let store = try makeStore(root)
            let binary = try pluginBinary()
            let bundled = try installPlugin(root, binary: binary)
            let bin = try writeFakeGH(in: root)
            configuredEnvironment(root: root, bin: bin)
            setenv("PALETTE_GH_PATH", "/nonexistent/palette-gh", 1)
            let bridge = GitHubIntegrationBridge()
            let host = makeHost(root: root, bundled: bundled, paths: paths, store: store, bridge: bridge)
            addTeardownBlock { await host.shutdownAll() }
            let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))
            let result = await registry.search(raw: "/ghr")
            let item = try XCTUnwrap(result.items.first)
            XCTAssertEqual(item.id, "gh-missing")
            XCTAssertEqual(item.title, "GitHub CLI not installed")
            XCTAssertEqual(item.subtitle, "Install with brew install gh, then reload")
            XCTAssertEqual(item.badge, "SETUP")
            XCTAssertEqual(item.trouble?.title, "Install gh")
            XCTAssertEqual(item.trouble?.detail, "brew install gh")
            XCTAssertTrue(item.actions.isEmpty)
            await host.shutdownAll()
        }
        unsetenv("PALETTE_GH_PATH")

        // Scope error and generic error rows stay visible, never empty.
        let root = try makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let binary = try pluginBinary()
        let bundled = try installPlugin(root, binary: binary)
        let bin = try writeFakeGH(in: root)
        configuredEnvironment(root: root, bin: bin)
        let bridge = GitHubIntegrationBridge()
        let host = makeHost(root: root, bundled: bundled, paths: paths, store: store, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(6))

        try "scope".write(to: root.appendingPathComponent("gh.mode"), atomically: true, encoding: .utf8)
        let scope = await registry.search(raw: "/ghn")
        let scopeItem = try XCTUnwrap(scope.items.first)
        XCTAssertEqual(scopeItem.id, "ghn-scope")
        XCTAssertEqual(scopeItem.badge, "SCOPE")
        XCTAssertEqual(scopeItem.actions.first?.id, "cmd-run-panel")

        try "fail-issues".write(to: root.appendingPathComponent("gh.mode"), atomically: true, encoding: .utf8)
        let issues = await registry.search(raw: "/ghi")
        let errorItem = try XCTUnwrap(issues.items.first)
        XCTAssertEqual(errorItem.id, "gh-error")
        XCTAssertEqual(errorItem.title, "GitHub is not available here")
        XCTAssertEqual(errorItem.subtitle, "HTTP 500: issues unavailable")
        XCTAssertEqual(errorItem.actions.first?.id, "auth")
        await host.shutdownAll()
    }
    func testBranchesThroughPluginHost() async throws {
        let ready = try await makeReady()
        let root = ready.root
        let provider = ready.provider
        let bridge = ready.bridge

        let parsed = ready.registry.parser.parse("/ghb feat")
        XCTAssertEqual(parsed.providerID, "github")
        XCTAssertEqual(parsed.trigger, "ghb")

        let all = await ready.registry.search(raw: "/ghb")
        XCTAssertEqual(all.items.map(\.id), [
            "ghb:fetch", "ghb:local:feature/x", "ghb:local:main", "ghb:origin:main", "ghb:origin:release",
        ])
        XCTAssertEqual(all.items.map(\.group), ["Repository", "Local", "Local", "Origin", "Origin"])
        let current = try XCTUnwrap(all.items.first { $0.id == "ghb:local:main" })
        XCTAssertEqual(current.badge, "CURRENT")
        let local = try XCTUnwrap(all.items.first { $0.id == "ghb:local:feature/x" })
        XCTAssertEqual(local.actions.map(\.id), ["checkout", "create-worktree", "copy-branch", "open-github"])
        let checkout = local.actions[0]
        XCTAssertEqual(checkout.kind, .custom)
        XCTAssertEqual(checkout.value.object?["branch"], "feature/x")
        XCTAssertEqual(checkout.value.object?["originOnly"], "false")
        XCTAssertEqual(local.actions[2].kind, .copyText)
        XCTAssertEqual(local.actions[2].value, .text("feature/x"))
        let open = local.actions[3]
        XCTAssertEqual(open.value.object?["url"], "https://github.com/owner/repo/tree/feature/x")

        let filtered = await ready.registry.search(raw: "/ghb rel")
        XCTAssertEqual(filtered.items.map(\.title), ["Fetch origin", "release"])

        // Fetch runs devx --fetch and invalidates the branch listing.
        let fetch = try XCTUnwrap(all.items.first { $0.id == "ghb:fetch" })
        try await provider.activate(fetch, action: fetch.actions[0])
        XCTAssertTrue(try devxLog(root).contains("branches --fetch --json"))
        XCTAssertTrue(bridge.notifications.contains("Fetched origin"))
        let beforeSecondListing = try devxLog(root).components(separatedBy: "branches --json").count
        _ = await ready.registry.search(raw: "/ghb")
        let afterSecondListing = try devxLog(root).components(separatedBy: "branches --json").count
        XCTAssertEqual(afterSecondListing, beforeSecondListing + 1, "fetch invalidated the listing cache")

        // Checkout local and origin-only branches through git.
        try await provider.activate(local, action: checkout)
        XCTAssertTrue(try gitLog(root).contains("checkout feature/x"))
        XCTAssertTrue(bridge.notifications.contains("Checked out feature/x"))
        let origin = try XCTUnwrap(all.items.first { $0.id == "ghb:origin:release" })
        let track = try XCTUnwrap(origin.actions.first { $0.id == "checkout" })
        try await provider.activate(origin, action: track)
        XCTAssertTrue(try gitLog(root).contains("checkout -b release --track origin/release"))
        XCTAssertTrue(bridge.notifications.contains("Checked out release tracking origin/release"))

        // Worktree creation prompts for a name and runs devx worktree create.
        bridge.setPromptResponses([""])
        let worktree = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        try await provider.activate(local, action: worktree)
        XCTAssertEqual(bridge.prompts.last?.title, "Worktree name for feature/x")
        XCTAssertEqual(bridge.prompts.last?.placeholder, "feature-x")
        XCTAssertTrue(try devxLog(root).contains("worktree create repo feature/x --existing --name feature-x"))
        XCTAssertTrue(bridge.notifications.contains("Worktree feature-x created"))

        // Missing origin still lists branches; open-github reports the error.
        try "no-remote".write(to: root.appendingPathComponent("git.mode"), atomically: true, encoding: .utf8)
        let noRemote = await ready.registry.search(raw: "/ghb")
        let noRemoteLocal = try XCTUnwrap(noRemote.items.first { $0.id == "ghb:local:feature/x" })
        let noRemoteOpen = try XCTUnwrap(noRemoteLocal.actions.first { $0.id == "open-github" })
        XCTAssertEqual(noRemoteOpen.value.object?["error"], "No GitHub origin remote for this repository")
        XCTAssertNil(noRemoteOpen.value.object?["url"])
        try await provider.activate(noRemoteLocal, action: noRemoteOpen)
        XCTAssertTrue(bridge.notifications.contains("No GitHub origin remote for this repository"))

        await ready.host.shutdownAll()
    }

    func testBranchesFailureRowsThroughPluginHost() async throws {
        // Old devx without the branches subcommand.
        let old = try await makeReady()
        try "old".write(to: old.root.appendingPathComponent("devx.mode"), atomically: true, encoding: .utf8)
        let oldResult = await old.registry.search(raw: "/ghb")
        XCTAssertEqual(oldResult.items.count, 1)
        XCTAssertEqual(oldResult.items.first?.id, "ghb-error")
        XCTAssertEqual(oldResult.items.first?.title, "Update devx for branch listing")
        await old.host.shutdownAll()

        // Not inside a git repository offers registered project names.
        let noRepo = try await makeReady()
        try "no-repo".write(to: noRepo.root.appendingPathComponent("devx.mode"), atomically: true, encoding: .utf8)
        let noRepoResult = await noRepo.registry.search(raw: "/ghb")
        XCTAssertEqual(noRepoResult.items.first?.id, "ghb-no-repo")
        XCTAssertEqual(noRepoResult.items.first?.title, "Not inside a Git repository")
        XCTAssertTrue(noRepoResult.items.first?.subtitle?.contains("repo, api") == true)
        await noRepo.host.shutdownAll()
    }

}
