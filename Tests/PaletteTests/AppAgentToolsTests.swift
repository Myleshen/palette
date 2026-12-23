import XCTest
import Foundation
import Darwin
@testable import PaletteCore
import PalettePlatform
@testable import PaletteApp

private final class ApprovalScript: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [AgentApprovalDecision]
    private let fallback: AgentApprovalDecision
    private var recorded: [AgentConsentRequest] = []

    init(_ decisions: [AgentApprovalDecision] = [], fallback: AgentApprovalDecision = .deny) {
        self.queue = decisions
        self.fallback = fallback
    }

    func next(for request: AgentConsentRequest) -> AgentApprovalDecision {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(request)
        guard !queue.isEmpty else { return fallback }
        return queue.removeFirst()
    }

    var requests: [AgentConsentRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var count: Int { requests.count }
}

private actor HotkeyCounter {
    private(set) var count = 0

    func bump() {
        count += 1
    }
}

private actor TestCronExecutor: CronExecuting {
    private(set) var triggers: [CronRunTrigger] = []

    func execute(_ script: CronScript, trigger: CronRunTrigger, home: String) async -> CronRun {
        triggers.append(trigger)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        return CronRun(
            scriptID: script.id,
            scriptName: script.displayName,
            startedAt: stamp,
            finishedAt: stamp.addingTimeInterval(1),
            exitCode: 0,
            status: .success,
            output: "ok",
            truncated: false,
            trigger: trigger
        )
    }
}

private actor TestCronNotifier: CronNotifying {
    func notify(title: String, body: String) async {}
}

@MainActor
final class AppAgentToolsTests: XCTestCase {
    private struct Env: @unchecked Sendable {
        var root: URL
        var paths: PalettePaths
        var store: PaletteStore
        var policy: AgentPolicyStore
        var approvals: ApprovalScript
        var scheduler: CronScheduler
        var executor: TestCronExecutor
        var hotkeys: HotkeyCounter
    }

    private func makeEnv(
        decisions: [AgentApprovalDecision] = [],
        fallback: AgentApprovalDecision = .deny
    ) async throws -> Env {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-agent-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let store = try PaletteStore(path: paths.databaseFile.path)
        let policy = AgentPolicyStore(directory: paths.stateDir)
        let approvals = ApprovalScript(decisions, fallback: fallback)
        let executor = TestCronExecutor()
        let notifier = TestCronNotifier()
        let scheduler = CronScheduler(
            configURL: paths.cronFile,
            store: store,
            executor: executor,
            notifier: notifier,
            clock: { Date(timeIntervalSince1970: 1_700_000_000) },
            timerInterval: 3_600,
            home: root.path
        )
        let hotkeys = HotkeyCounter()
        return Env(
            root: root,
            paths: paths,
            store: store,
            policy: policy,
            approvals: approvals,
            scheduler: scheduler,
            executor: executor,
            hotkeys: hotkeys
        )
    }

    private func makeOps(_ env: Env) -> AppAgentOperations {
        let approvals = env.approvals
        let hotkeys = env.hotkeys
        return AppAgentOperations(
            paths: env.paths,
            store: env.store,
            cronScheduler: env.scheduler,
            policyStore: env.policy,
            approve: { request in approvals.next(for: request) },
            refreshHotKeys: { await hotkeys.bump() }
        )
    }

    private func call(
        _ ops: AppAgentOperations,
        _ method: String,
        _ params: JSONValue = .object([:]),
        client: PaletteClientInfo? = PaletteClientInfo(name: "test-client", version: "0.9")
    ) async throws -> JSONValue {
        try await ops.handle(method: method, params: params, client: client)
    }

    private func auditEntries(_ ops: AppAgentOperations, limit: Int? = nil) async throws -> [JSONValue] {
        var params: [String: JSONValue] = [:]
        if let limit { params["limit"] = .int(limit) }
        let result = try await call(ops, "agent.audit", .object(params))
        return result["entries"]?.arrayValue ?? []
    }

    private func auditMatches(
        _ entries: [JSONValue],
        method: String,
        outcome: String? = nil,
        decision: String? = nil,
        capability: String? = nil,
        target: String? = nil
    ) -> [JSONValue] {
        entries.filter { entry in
            guard entry["method"]?.stringValue == method else { return false }
            if let outcome, entry["outcome"]?.stringValue != outcome { return false }
            if let decision, entry["decision"]?.stringValue != decision { return false }
            if let capability, entry["capability"]?.stringValue != capability { return false }
            if let target, entry["target"]?.stringValue != target { return false }
            return true
        }
    }

    private func assertRPCError(
        _ expression: @autoclosure () async throws -> JSONValue,
        code: Int,
        contains fragments: [String] = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await expression()
            XCTFail("expected JSON-RPC error \(code)", file: file, line: line)
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, code, "unexpected error: \(error.message)", file: file, line: line)
            for fragment in fragments {
                XCTAssertTrue(
                    error.message.contains(fragment),
                    "message '\(error.message)' missing '\(fragment)'",
                    file: file,
                    line: line
                )
            }
        } catch {
            XCTFail("expected JSONRPCError, got \(error)", file: file, line: line)
        }
    }

    // MARK: Reads and snippets

    func testSnippetsReadDefaultsAllowedWithoutPromptAndAudits() async throws {
        let env = try await makeEnv(fallback: .deny)
        let ops = makeOps(env)
        let snippetStore = SnippetStore(fileURL: env.paths.configDir.appendingPathComponent("snippets.toml"))
        let saved = try snippetStore.save(
            id: nil,
            title: "Signature",
            text: "Best, {{user}}",
            keywords: ["mail"],
            language: "text"
        )

        let listed = try await call(ops, "snippets.list")
        let rows = try XCTUnwrap(listed["snippets"]?.arrayValue)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["id"]?.stringValue, saved.id)
        XCTAssertEqual(rows.first?["title"]?.stringValue, "Signature")

        let fetched = try await call(ops, "snippets.get", .object(["id": .string(saved.id)]))
        XCTAssertEqual(fetched["snippet"]?["text"]?.stringValue, "Best, {{user}}")
        XCTAssertEqual(fetched["snippet"]?["language"]?.stringValue, "text")
        XCTAssertEqual(fetched["snippet"]?["keywords"], .array([.string("mail")]))

        await assertRPCError(
            try await call(ops, "snippets.get", .object(["id": .string("missing")])),
            code: -32004,
            contains: ["Snippet not found"]
        )
        XCTAssertEqual(env.approvals.count, 0, "read-only capabilities must not prompt by default")

        let entries = try await auditEntries(ops)
        XCTAssertEqual(auditMatches(entries, method: "snippets.list", outcome: "ok", capability: "snippets.read").count, 1)
        XCTAssertEqual(
            auditMatches(
                entries,
                method: "snippets.list",
                outcome: "ok",
                decision: AgentAuthorizationDecision.read.rawValue,
                capability: "snippets.read"
            ).count,
            1
        )
        XCTAssertEqual(auditMatches(entries, method: "snippets.get", outcome: "ok", capability: "snippets.read").count, 1)
        XCTAssertEqual(auditMatches(entries, method: "snippets.get", outcome: "error", capability: "snippets.read").count, 1)
        XCTAssertEqual(
            entries.first(where: { $0["method"]?.stringValue == "snippets.list" })?["clientName"]?.stringValue,
            "test-client"
        )
        XCTAssertEqual(
            entries.first(where: { $0["method"]?.stringValue == "snippets.list" })?["clientVersion"]?.stringValue,
            "0.9"
        )
    }

    func testSnippetWriteAllowOncePromptsEveryTime() async throws {
        let env = try await makeEnv(decisions: [.allowOnce, .allowOnce], fallback: .deny)
        let ops = makeOps(env)

        let first = try await call(ops, "snippets.save", .object([
            "title": .string("First"),
            "text": .string("one"),
        ]))
        XCTAssertNotNil(first["snippet"]?["id"]?.stringValue)
        let second = try await call(ops, "snippets.save", .object([
            "title": .string("Second"),
            "text": .string("two"),
        ]))
        XCTAssertNotNil(second["snippet"]?["id"]?.stringValue)

        XCTAssertEqual(env.approvals.count, 2)
        let request = try XCTUnwrap(env.approvals.requests.first)
        XCTAssertEqual(request.method, "snippets.save")
        XCTAssertEqual(request.capability.rawValue, "snippets.write")
        XCTAssertEqual(request.clientName, "test-client")
        XCTAssertEqual(request.clientVersion, "0.9")
        XCTAssertTrue(request.summary.contains("First"))
        XCTAssertTrue(request.summary.contains("snippets.toml"))

        let entries = try await auditEntries(ops)
        let ok = auditMatches(
            entries,
            method: "snippets.save",
            outcome: "ok",
            decision: AgentAuthorizationDecision.approvedOnce.rawValue,
            capability: "snippets.write"
        )
        XCTAssertEqual(ok.count, 2)
    }

    func testSnippetWriteAllowAlwaysPersists() async throws {
        let env = try await makeEnv(decisions: [.allowAlways], fallback: .deny)
        let ops = makeOps(env)

        _ = try await call(ops, "snippets.save", .object([
            "title": .string("First"),
            "text": .string("one"),
        ]))
        _ = try await call(ops, "snippets.save", .object([
            "title": .string("Second"),
            "text": .string("two"),
        ]))
        XCTAssertEqual(env.approvals.count, 1, "Always Allow must persist for the capability")

        let entries = try await auditEntries(ops)
        XCTAssertEqual(
            auditMatches(
                entries,
                method: "snippets.save",
                outcome: "ok",
                decision: AgentAuthorizationDecision.approvedAlways.rawValue,
                capability: "snippets.write"
            ).count,
            1
        )
        XCTAssertEqual(
            auditMatches(
                entries,
                method: "snippets.save",
                outcome: "ok",
                decision: AgentAuthorizationDecision.granted.rawValue,
                capability: "snippets.write"
            ).count,
            1
        )
    }

    func testSnippetWriteDenyAndDenyAlwaysPersist() async throws {
        let denyEnv = try await makeEnv(decisions: [.deny], fallback: .allowOnce)
        let denyOps = makeOps(denyEnv)
        await assertRPCError(
            try await call(denyOps, "snippets.save", .object(["title": .string("No"), "text": .string("x")])),
            code: -32001,
            contains: ["snippets.write", "palette agent allow snippets.write"]
        )
        XCTAssertEqual(denyEnv.approvals.count, 1)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: denyEnv.paths.configDir.appendingPathComponent("snippets.toml").path
            ),
            "a denied save must not create snippets.toml"
        )
        let denyEntries = try await auditEntries(denyOps)
        XCTAssertEqual(
            auditMatches(
                denyEntries,
                method: "snippets.save",
                outcome: "denied",
                decision: AgentAuthorizationDecision.denied.rawValue,
                capability: "snippets.write"
            ).count,
            1
        )

        let denyAlwaysEnv = try await makeEnv(decisions: [.denyAlways], fallback: .allowAlways)
        let denyAlwaysOps = makeOps(denyAlwaysEnv)
        await assertRPCError(
            try await call(denyAlwaysOps, "snippets.save", .object(["title": .string("No"), "text": .string("x")])),
            code: -32001
        )
        await assertRPCError(
            try await call(denyAlwaysOps, "snippets.save", .object(["title": .string("Still no"), "text": .string("x")])),
            code: -32001
        )
        XCTAssertEqual(denyAlwaysEnv.approvals.count, 1, "Always Deny must persist without re-prompting")
        let entries = try await auditEntries(denyAlwaysOps)
        XCTAssertEqual(
            auditMatches(
                entries,
                method: "snippets.save",
                outcome: "denied",
                decision: AgentAuthorizationDecision.deniedPersisted.rawValue,
                capability: "snippets.write"
            ).count,
            2
        )
    }

    func testSnippetMutationsValidationAndMalformedFileRefusal() async throws {
        let env = try await makeEnv(fallback: .allowAlways)
        let ops = makeOps(env)

        let created = try await call(ops, "snippets.save", .object([
            "title": .string("  Greeting  "),
            "text": .string("hello"),
            "keywords": .array([.string("hi")]),
            "language": .string("text"),
        ]))
        let id = try XCTUnwrap(created["snippet"]?["id"]?.stringValue)
        XCTAssertEqual(created["snippet"]?["title"]?.stringValue, "Greeting")

        let updated = try await call(ops, "snippets.save", .object([
            "id": .string(id),
            "title": .string("Greeting v2"),
            "text": .string("hello again"),
            "language": .null,
        ]))
        let updatedID = try XCTUnwrap(updated["snippet"]?["id"]?.stringValue)
        XCTAssertEqual(updatedID, "0-Greeting v2")
        XCTAssertEqual(updated["snippet"]?["title"]?.stringValue, "Greeting v2")
        XCTAssertEqual(updated["snippet"]?["text"]?.stringValue, "hello again")
        XCTAssertEqual(updated["snippet"]?["keywords"], .array([.string("hi")]))
        XCTAssertNil(updated["snippet"]?["language"]?.stringValue)

        let deleted = try await call(ops, "snippets.delete", .object(["id": .string(updatedID)]))
        XCTAssertEqual(deleted["deleted"], .bool(true))
        XCTAssertEqual(deleted["id"]?.stringValue, updatedID)
        await assertRPCError(try await call(ops, "snippets.delete", .object(["id": .string(updatedID)])), code: -32004)
        await assertRPCError(
            try await call(ops, "snippets.save", .object([
                "id": .string(updatedID), "title": .string("Gone"), "text": .string("x"),
            ])),
            code: -32004
        )

        await assertRPCError(try await call(ops, "snippets.list", .array([])), code: -32602)
        await assertRPCError(try await call(ops, "snippets.save", .object(["text": .string("x")])), code: -32602)
        await assertRPCError(
            try await call(ops, "snippets.save", .object([
                "title": .string("x"), "text": .string("y"), "keywords": .string("nope"),
            ])),
            code: -32602
        )
        await assertRPCError(
            try await call(ops, "snippets.save", .object([
                "title": .string("x"), "text": .string("y"), "language": .int(1),
            ])),
            code: -32602
        )
        await assertRPCError(try await call(ops, "snippets.get", .object([:])), code: -32602)

        let file = env.paths.configDir.appendingPathComponent("snippets.toml")
        let malformed = "[[snippet]\ntitle = \"Broken\"\n"
        try malformed.write(to: file, atomically: true, encoding: .utf8)
        await assertRPCError(try await call(ops, "snippets.list"), code: -32603)
        await assertRPCError(
            try await call(ops, "snippets.save", .object(["title": .string("New"), "text": .string("new")])),
            code: -32603
        )
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), malformed, "malformed snippets.toml must not be overwritten")
    }

    // MARK: Bookmarks

    func testBookmarksLifecycleValidationAndMalformedRefusal() async throws {
        let env = try await makeEnv(fallback: .allowAlways)
        let ops = makeOps(env)

        let empty = try await call(ops, "bookmarks.list")
        XCTAssertEqual(empty["bookmarks"], .array([]))

        await assertRPCError(
            try await call(ops, "bookmarks.add", .object(["name": .string("Bad"), "url": .string("ftp://example.com")])),
            code: -32602
        )
        await assertRPCError(
            try await call(ops, "bookmarks.add", .object(["name": .string("Bad"), "url": .string("not a url")])),
            code: -32602
        )
        await assertRPCError(
            try await call(ops, "bookmarks.add", .object(["name": .string("  "), "url": .string("https://example.com")])),
            code: -32602
        )
        await assertRPCError(
            try await call(ops, "bookmarks.add", .object([
                "name": .string("Bad"), "url": .string("https://example.com"), "keywords": .string("code"),
            ])),
            code: -32602
        )
        XCTAssertEqual(env.approvals.count, 0, "validation failures must not prompt")

        let added = try await call(ops, "bookmarks.add", .object([
            "name": .string("GitHub"),
            "url": .string("https://github.com"),
            "browser": .string("Safari"),
            "keywords": .array([.string("code"), .string("repos")]),
        ]))
        XCTAssertEqual(added["bookmark"]?["name"]?.stringValue, "GitHub")
        XCTAssertEqual(added["bookmark"]?["url"]?.stringValue, "https://github.com")
        XCTAssertEqual(added["bookmark"]?["browser"]?.stringValue, "Safari")
        XCTAssertEqual(added["bookmark"]?["keywords"], .array([.string("code"), .string("repos")]))

        _ = try await call(ops, "bookmarks.add", .object([
            "name": .string("Docs"),
            "url": .string("https://example.com/docs"),
        ]))
        let listed = try await call(ops, "bookmarks.list")
        let bookmarks = try XCTUnwrap(listed["bookmarks"]?.arrayValue)
        XCTAssertEqual(bookmarks.count, 2)
        XCTAssertEqual(bookmarks.last?["browser"]?.stringValue, "")
        XCTAssertEqual(bookmarks.last?["keywords"], .array([]))

        let removed = try await call(ops, "bookmarks.remove", .object(["url": .string("https://github.com")]))
        XCTAssertEqual(removed["removed"], .int(1))
        await assertRPCError(
            try await call(ops, "bookmarks.remove", .object(["url": .string("https://github.com")])),
            code: -32004
        )
        await assertRPCError(try await call(ops, "bookmarks.add", .object(["name": .string("x")])), code: -32602)

        let entries = try await auditEntries(ops)
        XCTAssertEqual(auditMatches(entries, method: "bookmarks.add", outcome: "ok", capability: "bookmarks.write").count, 2)
        XCTAssertEqual(auditMatches(entries, method: "bookmarks.list", outcome: "ok", capability: "bookmarks.read").count, 2)
        XCTAssertEqual(auditMatches(entries, method: "bookmarks.remove", outcome: "error", capability: "bookmarks.write").count, 1)

        let malformed = "[[bookmark]\nname = \"Broken\"\n"
        try malformed.write(to: env.paths.bookmarksFile, atomically: true, encoding: .utf8)
        await assertRPCError(try await call(ops, "bookmarks.list"), code: -32603)
        await assertRPCError(
            try await call(ops, "bookmarks.add", .object(["name": .string("New"), "url": .string("https://new.example.com")])),
            code: -32603
        )
        await assertRPCError(
            try await call(ops, "bookmarks.remove", .object(["url": .string("https://new.example.com")])),
            code: -32603
        )
        XCTAssertEqual(try String(contentsOf: env.paths.bookmarksFile, encoding: .utf8), malformed)
    }

    // MARK: Web apps

    func testWebAppsLifecycleNormalizeShortcutAndHotkeyRefresh() async throws {
        let env = try await makeEnv(fallback: .allowAlways)
        let ops = makeOps(env)

        let empty = try await call(ops, "webapps.list")
        XCTAssertEqual(empty["webapps"], .array([]))

        await assertRPCError(try await call(ops, "webapps.add", .object(["url": .string("not a url")])), code: -32602)
        await assertRPCError(
            try await call(ops, "webapps.add", .object(["url": .string("example.com"), "shortcut": .string("ctrl+e")])),
            code: -32602
        )
        await assertRPCError(
            try await call(ops, "webapps.add", .object(["url": .string("example.com"), "shortcut": .int(3)])),
            code: -32602
        )
        XCTAssertEqual(env.approvals.count, 0, "validation failures must not prompt")

        let added = try await call(ops, "webapps.add", .object([
            "url": .string("example.com"),
            "name": .string("Example"),
            "shortcut": .string("ALT + CTRL + E"),
        ]))
        let app = try XCTUnwrap(added["webapp"]?.objectValue)
        let id = try XCTUnwrap(app["id"]?.stringValue)
        XCTAssertEqual(app["url"]?.stringValue, "https://example.com")
        XCTAssertEqual(app["name"]?.stringValue, "Example")
        XCTAssertEqual(app["shortcut"]?.stringValue, "ctrl+alt+e")
        let firstHotkeys = await env.hotkeys.count
        XCTAssertEqual(firstHotkeys, 1)

        let stored = try await env.store.webApps()
        XCTAssertEqual(stored.map(\.url), ["https://example.com"])

        let listed = try await call(ops, "webapps.list")
        let rows = try XCTUnwrap(listed["webapps"]?.arrayValue)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["id"]?.stringValue, id)
        XCTAssertEqual(rows.first?["shortcut"]?.stringValue, "ctrl+alt+e")

        let defaulted = try await call(ops, "webapps.add", .object(["url": .string("https://www.figma.com/files")]))
        XCTAssertEqual(defaulted["webapp"]?["name"]?.stringValue, "Figma")
        XCTAssertNil(defaulted["webapp"]?["shortcut"]?.stringValue)
        let secondHotkeys = await env.hotkeys.count
        XCTAssertEqual(secondHotkeys, 2)

        await assertRPCError(try await call(ops, "webapps.remove", .object(["id": .string("missing")])), code: -32004)
        let unchangedHotkeys = await env.hotkeys.count
        XCTAssertEqual(unchangedHotkeys, 2, "failed remove must not refresh hotkeys")

        let removed = try await call(ops, "webapps.remove", .object(["id": .string(id)]))
        XCTAssertEqual(removed["deleted"], .bool(true))
        XCTAssertEqual(removed["id"]?.stringValue, id)
        let thirdHotkeys = await env.hotkeys.count
        XCTAssertEqual(thirdHotkeys, 3)
        let remaining = try await env.store.webApps()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertNotEqual(remaining.first?.id, id)
        await assertRPCError(try await call(ops, "webapps.remove", .object(["id": .string(id)])), code: -32004)
        await assertRPCError(try await call(ops, "webapps.remove", .object([:])), code: -32602)

        let entries = try await auditEntries(ops)
        XCTAssertEqual(auditMatches(entries, method: "webapps.add", outcome: "ok", capability: "webapps.write").count, 2)
        XCTAssertEqual(auditMatches(entries, method: "webapps.add", outcome: "ok", target: "https://example.com").count, 1)
        XCTAssertEqual(auditMatches(entries, method: "webapps.list", outcome: "ok", capability: "webapps.read").count, 2)
        XCTAssertEqual(auditMatches(entries, method: "webapps.remove", outcome: "error", capability: "webapps.write").count, 2)
    }

    // MARK: Cron

    func testCronLifecycleRunListToggleRemoveAndMalformed() async throws {
        let env = try await makeEnv(fallback: .allowAlways)
        let ops = makeOps(env)
        let script = CronScript(
            id: "backup",
            name: "Backup",
            command: "echo hi",
            schedule: "* * * * *",
            shell: "/bin/sh",
            cwd: "",
            keep: 3,
            enabled: true
        )
        try CronConfigStore.save(CronConfig([script]), to: env.paths.cronFile)
        await env.scheduler.reload()

        let listed = try await call(ops, "cron.list")
        let scripts = try XCTUnwrap(listed["scripts"]?.arrayValue)
        XCTAssertEqual(scripts.count, 1)
        XCTAssertEqual(scripts.first?["id"]?.stringValue, "backup")
        XCTAssertEqual(scripts.first?["name"]?.stringValue, "Backup")
        XCTAssertEqual(scripts.first?["command"]?.stringValue, "echo hi")
        XCTAssertEqual(scripts.first?["schedule"]?.stringValue, "* * * * *")
        XCTAssertEqual(scripts.first?["shell"]?.stringValue, "/bin/sh")
        XCTAssertEqual(scripts.first?["cwd"]?.stringValue, "")
        XCTAssertEqual(scripts.first?["keep"], .int(3))
        XCTAssertEqual(scripts.first?["enabled"], .bool(true))
        XCTAssertEqual(listed["diagnostics"], .array([]))
        XCTAssertEqual(env.approvals.count, 0, "cron.list is a read capability and must not prompt")

        let run = try await call(ops, "cron.run", .object(["id": .string("backup")]))
        XCTAssertEqual(run["status"]?.stringValue, "ran")
        XCTAssertEqual(run["run"]?["scriptID"]?.stringValue, "backup")
        XCTAssertEqual(run["run"]?["scriptName"]?.stringValue, "Backup")
        XCTAssertEqual(run["run"]?["status"]?.stringValue, "success")
        XCTAssertEqual(run["run"]?["exitCode"], .int(0))
        XCTAssertEqual(run["run"]?["trigger"]?.stringValue, "manual")
        XCTAssertEqual(run["run"]?["output"]?.stringValue, "ok")
        XCTAssertNotNil(run["run"]?["startedAt"]?.stringValue)
        let triggers = await env.executor.triggers
        XCTAssertEqual(triggers, [.manual])
        XCTAssertEqual(env.approvals.count, 1)
        XCTAssertEqual(env.approvals.requests.first?.method, "cron.run")
        XCTAssertEqual(env.approvals.requests.first?.capability.rawValue, "cron.run")

        await assertRPCError(try await call(ops, "cron.run", .object(["id": .string("missing")])), code: -32004)
        await assertRPCError(try await call(ops, "cron.run", .object([:])), code: -32602)

        let disabled = try await call(ops, "cron.disable", .object(["id": .string("backup")]))
        XCTAssertEqual(disabled["script"]?["enabled"], .bool(false))
        XCTAssertEqual(CronConfigLoader.load(from: env.paths.cronFile).config.scripts.first?.enabled, false)
        XCTAssertEqual(env.scheduler.config.scripts.first?.enabled, false)

        let enabled = try await call(ops, "cron.enable", .object(["id": .string("backup")]))
        XCTAssertEqual(enabled["script"]?["enabled"], .bool(true))
        XCTAssertEqual(CronConfigLoader.load(from: env.paths.cronFile).config.scripts.first?.enabled, true)
        XCTAssertEqual(env.scheduler.config.scripts.first?.enabled, true)

        await assertRPCError(try await call(ops, "cron.disable", .object(["id": .string("missing")])), code: -32004)
        await assertRPCError(try await call(ops, "cron.remove", .object(["id": .string("missing")])), code: -32004)

        let removed = try await call(ops, "cron.remove", .object(["id": .string("backup")]))
        XCTAssertEqual(removed["deleted"], .bool(true))
        XCTAssertEqual(removed["id"]?.stringValue, "backup")
        XCTAssertTrue(CronConfigLoader.load(from: env.paths.cronFile).config.scripts.isEmpty)
        XCTAssertTrue(env.scheduler.config.scripts.isEmpty)

        let afterRemoval = try await call(ops, "cron.list")
        XCTAssertEqual(afterRemoval["scripts"], .array([]))

        let entries = try await auditEntries(ops)
        XCTAssertEqual(auditMatches(entries, method: "cron.list", outcome: "ok", capability: "cron.read").count, 2)
        XCTAssertEqual(auditMatches(entries, method: "cron.run", outcome: "ok", capability: "cron.run").count, 1)
        XCTAssertEqual(auditMatches(entries, method: "cron.run", outcome: "error", capability: "cron.run").count, 1)
        XCTAssertEqual(auditMatches(entries, method: "cron.disable", outcome: "ok", capability: "cron.write").count, 1)
        XCTAssertEqual(auditMatches(entries, method: "cron.enable", outcome: "ok", capability: "cron.write").count, 1)
        XCTAssertEqual(auditMatches(entries, method: "cron.remove", outcome: "ok", capability: "cron.write").count, 1)

        let malformed = "[[scripts]\nid = \"broken\"\n"
        try malformed.write(to: env.paths.cronFile, atomically: true, encoding: .utf8)
        await assertRPCError(try await call(ops, "cron.list"), code: -32603)
        await assertRPCError(try await call(ops, "cron.disable", .object(["id": .string("backup")])), code: -32603)
        XCTAssertEqual(try String(contentsOf: env.paths.cronFile, encoding: .utf8), malformed)
    }

    // MARK: Introspection and policy surface

    func testAgentListAuditAndNoPolicyMutationMethods() async throws {
        let env = try await makeEnv(fallback: .deny)
        let ops = makeOps(env)

        let listed = try await call(ops, "agent.list")
        let capabilities = try XCTUnwrap(listed["capabilities"]?.arrayValue)
        XCTAssertFalse(capabilities.isEmpty)
        for row in capabilities {
            let capability = try XCTUnwrap(row["capability"]?.stringValue)
            XCTAssertFalse(capability.isEmpty)
            XCTAssertNotNil(row["readOnly"]?.boolValue)
            XCTAssertNotNil(row["status"]?.stringValue)
        }
        let names = Set(capabilities.compactMap { $0["capability"]?.stringValue })
        XCTAssertTrue(names.contains("snippets.read"))
        XCTAssertTrue(names.contains("snippets.write"))
        XCTAssertTrue(names.contains("cron.run"))

        _ = try await call(ops, "snippets.list")
        await assertRPCError(try await call(ops, "snippets.get", .object(["id": .string("missing")])), code: -32004)
        let all = try await auditEntries(ops)
        XCTAssertEqual(all.count, 2)
        let limited = try await auditEntries(ops, limit: 1)
        XCTAssertEqual(limited.count, 1)
        XCTAssertEqual(env.approvals.count, 0, "introspection must not prompt")

        await assertRPCError(try await call(ops, "agent.audit", .object(["limit": .int(0)])), code: -32602)
        await assertRPCError(try await call(ops, "agent.audit", .object(["limit": .int(-3)])), code: -32602)
        await assertRPCError(try await call(ops, "agent.audit", .object(["limit": .string("5")])), code: -32602)
        await assertRPCError(try await call(ops, "agent.audit", .array([])), code: -32602)

        await assertRPCError(
            try await call(ops, "agent.allow", .object(["capability": .string("cron.run")])),
            code: -32601,
            contains: ["agent.allow"]
        )
        await assertRPCError(try await call(ops, "agent.policy.set", .object([:])), code: -32601)
        await assertRPCError(try await call(ops, "agent.deny", .object([:])), code: -32601)
        await assertRPCError(try await call(ops, "snippets.unknown", .object([:])), code: -32601)
        XCTAssertEqual(env.approvals.count, 0)
        let entriesAfterUnknown = try await auditEntries(ops)
        XCTAssertEqual(entriesAfterUnknown.count, 2, "unknown methods must not write audit entries")

        let statuses = env.policy.status()
        XCTAssertEqual(statuses.count, capabilities.count)
    }

    // MARK: Socket backend hook

    func testSocketBackendForwardsAgentMethodOrThrowsNotFound() async throws {
        let backend = AppPaletteSocketBackend(
            dependencies: AppPaletteSocketDependencies(
                hostVersion: "3.1.0-test",
                agentMethodHandler: { method, params, client in
                    .object([
                        "method": .string(method),
                        "x": params["x"] ?? .null,
                        "client": .string(client?.name ?? ""),
                    ])
                }
            )
        )
        let result = try await backend.handleAgentMethod(
            "snippets.list",
            params: .object(["x": .int(7)]),
            client: PaletteClientInfo(name: "cli", version: "3.1.0")
        )
        XCTAssertEqual(result["method"], .string("snippets.list"))
        XCTAssertEqual(result["x"], .int(7))
        XCTAssertEqual(result["client"], .string("cli"))

        let plain = AppPaletteSocketBackend(
            dependencies: AppPaletteSocketDependencies(hostVersion: "3.1.0-test")
        )
        do {
            _ = try await plain.handleAgentMethod("snippets.list", params: .object([:]), client: nil)
            XCTFail("expected methodNotFound")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.methodNotFound.rawValue)
        }
    }

    // MARK: Consent prompt guard

    func testConsentPromptDeniesInScriptMode() async {
        let key = "PALETTE_SCRIPT"
        let previous = ProcessInfo.processInfo.environment[key]
        setenv(key, "1", 1)
        defer {
            if let previous {
                setenv(key, previous, 1)
            } else {
                unsetenv(key)
            }
        }
        let request = AgentConsentRequest(
            capability: AgentCapability(rawValue: "snippets.write")!,
            method: "snippets.save",
            clientName: "test-client",
            clientVersion: "0.9",
            summary: "Save snippet 'X'"
        )
        let decision = await AgentConsentPrompt.authorizeAgent(request: request)
        XCTAssertEqual(decision.rawValue, AgentApprovalDecision.deny.rawValue)
    }
    // MARK: Option A — consent mapping, scripted mode, cancellation, MCP identity

    func testConsentButtonMappingCoversAllOutcomes() {
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 0), .deny)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 1), .allowOnce)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 2), .allowAlways)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 3), .denyAlways)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 4), .deny)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: -1), .deny)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 1, cancelled: true), .deny)
        XCTAssertEqual(AgentConsentPrompt.decision(forButtonIndex: 2, cancelled: true), .deny)
    }

    func testConsentScriptParsingAndScriptedModeGuard() {
        XCTAssertEqual(
            AgentConsentPrompt.parseConsentScript("allowOnce, allow-always | DENY deny_always"),
            [.allowOnce, .allowAlways, .deny, .denyAlways]
        )
        XCTAssertTrue(AgentConsentPrompt.parseConsentScript("allowOnce, nonsense").isEmpty)
        XCTAssertTrue(AgentConsentPrompt.parseConsentScript("").isEmpty)
        XCTAssertNil(AgentConsentPrompt.scriptedDecision(environment: [:]))
        XCTAssertEqual(
            AgentConsentPrompt.scriptedDecision(environment: ["PALETTE_SCRIPT": "1"]),
            .deny
        )
        XCTAssertEqual(
            AgentConsentPrompt.scriptedDecision(environment: [
                "PALETTE_SCRIPT": "1",
                "PALETTE_AGENT_CONSENT": "allowOnce,allowAlways",
            ]),
            .allowOnce
        )
        XCTAssertEqual(
            AgentConsentPrompt.scriptedDecision(environment: [
                "PALETTE_SCRIPT": "1",
                "PALETTE_AGENT_CONSENT": "allowOnce,allowAlways",
            ]),
            .allowAlways
        )
    }

    func testScriptedConsentAllowsAlwaysAndPersistsPolicyThroughOperations() async throws {
        let key = "PALETTE_SCRIPT"
        let consentKey = "PALETTE_AGENT_CONSENT"
        let previousScript = ProcessInfo.processInfo.environment[key]
        let previousConsent = ProcessInfo.processInfo.environment[consentKey]
        setenv(key, "1", 1)
        setenv(consentKey, "allowAlways", 1)
        AgentConsentPrompt.resetScriptedConsentForTesting()
        defer {
            if let previousScript { setenv(key, previousScript, 1) } else { unsetenv(key) }
            if let previousConsent { setenv(consentKey, previousConsent, 1) } else { unsetenv(consentKey) }
            AgentConsentPrompt.resetScriptedConsentForTesting()
        }

        let env = try await makeEnv()
        let ops = AppAgentOperations(
            paths: env.paths,
            store: env.store,
            cronScheduler: env.scheduler,
            policyStore: env.policy,
            approve: { request in await AgentConsentPrompt.authorizeAgent(request: request) },
            refreshHotKeys: {}
        )
        let saved = try await call(
            ops,
            "snippets.save",
            .object([
                "title": .string("Agent Scripted"),
                "text": .string("hello from scripted consent"),
            ])
        )
        XCTAssertNotNil(saved["snippet"]?["id"]?.stringValue)
        let snippets = try SnippetStore(fileURL: env.paths.configDir.appendingPathComponent("snippets.toml")).load()
        XCTAssertTrue(snippets.contains { $0.title == "Agent Scripted" })
        let status = try XCTUnwrap(env.policy.status().first { $0.capability == .snippetsWrite })
        XCTAssertEqual(status.status, "allowed")
        let entries = try await auditEntries(ops)
        XCTAssertTrue(entries.contains { entry in
            entry["method"]?.stringValue == "snippets.save"
                && entry["outcome"]?.stringValue == "ok"
                && entry["decision"]?.stringValue == "approvedAlways"
        })
    }

    func testScriptedConsentDenyAlwaysPersistsDenyAndBlocksLaterCalls() async throws {
        let key = "PALETTE_SCRIPT"
        let consentKey = "PALETTE_AGENT_CONSENT"
        let previousScript = ProcessInfo.processInfo.environment[key]
        let previousConsent = ProcessInfo.processInfo.environment[consentKey]
        setenv(key, "1", 1)
        setenv(consentKey, "denyAlways", 1)
        AgentConsentPrompt.resetScriptedConsentForTesting()
        defer {
            if let previousScript { setenv(key, previousScript, 1) } else { unsetenv(key) }
            if let previousConsent { setenv(consentKey, previousConsent, 1) } else { unsetenv(consentKey) }
            AgentConsentPrompt.resetScriptedConsentForTesting()
        }

        let env = try await makeEnv()
        let ops = AppAgentOperations(
            paths: env.paths,
            store: env.store,
            cronScheduler: env.scheduler,
            policyStore: env.policy,
            approve: { request in await AgentConsentPrompt.authorizeAgent(request: request) },
            refreshHotKeys: {}
        )
        let deniedParams: JSONValue = .object([
            "title": .string("Denied"),
            "text": .string("nope"),
        ])
        await assertRPCError(
            try await call(ops, "snippets.save", deniedParams),
            code: JSONRPCErrorCode.permissionDenied.rawValue
        )
        let status = try XCTUnwrap(env.policy.status().first { $0.capability == .snippetsWrite })
        XCTAssertEqual(status.status, "denied")
        let snippets = try SnippetStore(fileURL: env.paths.configDir.appendingPathComponent("snippets.toml")).load()
        XCTAssertFalse(snippets.contains { $0.title == "Denied" })
        let secondParams: JSONValue = .object([
            "title": .string("Second"),
            "text": .string("also no"),
        ])
        await assertRPCError(
            try await call(ops, "snippets.save", secondParams),
            code: JSONRPCErrorCode.permissionDenied.rawValue
        )
        let entries = try await auditEntries(ops)
        XCTAssertTrue(entries.contains {
            $0["decision"]?.stringValue == "deniedPersisted" && $0["outcome"]?.stringValue == "denied"
        })
        XCTAssertEqual(entries.filter { $0["method"]?.stringValue == "snippets.save" }.count, 2)
    }

    func testCancellationDuringConsentDoesNotPersistOrMutate() async throws {
        let env = try await makeEnv()
        let entered = TestBox(false)
        let ops = AppAgentOperations(
            paths: env.paths,
            store: env.store,
            cronScheduler: env.scheduler,
            policyStore: env.policy,
            approve: { _ in
                entered.withLock { $0 = true }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
                return .allowAlways
            },
            refreshHotKeys: {}
        )
        let cancelledParams: JSONValue = .object([
            "title": .string("Cancelled"),
            "text": .string("must not save"),
        ])
        let task = Task {
            try await self.call(ops, "snippets.save", cancelledParams)
        }
        let started = await waitForTest { entered.current }
        XCTAssertTrue(started)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.cancelled.rawValue)
        }
        let snippets = try SnippetStore(fileURL: env.paths.configDir.appendingPathComponent("snippets.toml")).load()
        XCTAssertFalse(snippets.contains { $0.title == "Cancelled" })
        let status = try XCTUnwrap(env.policy.status().first { $0.capability == .snippetsWrite })
        XCTAssertEqual(status.status, "ask")
        let entries = try await auditEntries(ops)
        XCTAssertTrue(entries.contains {
            $0["method"]?.stringValue == "snippets.save" && $0["outcome"]?.stringValue == "cancelled"
        })
        XCTAssertFalse(entries.contains { $0["outcome"]?.stringValue == "ok" })
    }

    func testCancelledPolicyAuthorizationDoesNotPersistAllow() async throws {
        let env = try await makeEnv()
        let entered = TestBox(false)
        let task = Task {
            await env.policy.authorize(
                capability: .snippetsWrite,
                clientName: "c",
                clientVersion: "1",
                method: "snippets.save",
                summary: "Save snippet"
            ) { _ in
                entered.withLock { $0 = true }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
                return .allowAlways
            }
        }
        let started = await waitForTest { entered.current }
        XCTAssertTrue(started)
        task.cancel()
        let authorization = await task.value
        XCTAssertFalse(authorization.isAllowed)
        let status = try XCTUnwrap(env.policy.status().first { $0.capability == .snippetsWrite })
        XCTAssertEqual(status.status, "ask")
    }

    func testHeadlessMCPScriptedConsentForwardsOpenCodeIdentityAndAudits() async throws {
        let key = "PALETTE_SCRIPT"
        let consentKey = "PALETTE_AGENT_CONSENT"
        let previousScript = ProcessInfo.processInfo.environment[key]
        let previousConsent = ProcessInfo.processInfo.environment[consentKey]
        setenv(key, "1", 1)
        setenv(consentKey, "allowAlways", 1)
        AgentConsentPrompt.resetScriptedConsentForTesting()
        defer {
            if let previousScript { setenv(key, previousScript, 1) } else { unsetenv(key) }
            if let previousConsent { setenv(consentKey, previousConsent, 1) } else { unsetenv(consentKey) }
            AgentConsentPrompt.resetScriptedConsentForTesting()
        }

        let env = try await makeEnv()
        let ops = AppAgentOperations(
            paths: env.paths,
            store: env.store,
            cronScheduler: env.scheduler,
            policyStore: env.policy,
            approve: { request in await AgentConsentPrompt.authorizeAgent(request: request) },
            refreshHotKeys: {}
        )
        let socket = URL(fileURLWithPath: "/tmp/palette-mcp-\(UUID().uuidString.prefix(8)).sock")
        addTeardownBlock { try? FileManager.default.removeItem(at: socket) }
        let backend = AppPaletteSocketBackend(
            dependencies: AppPaletteSocketDependencies(
                hostVersion: "3.2.0-test",
                agentMethodHandler: { method, params, client in
                    try await ops.handle(method: method, params: params, client: client)
                }
            )
        )
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }

        let client = PaletteSocketClient(path: socket, timeout: 5)
        try client.connect()
        addTeardownBlock { client.close() }
        let connection = MCPConnection(client: client)
        let identity = MCPClientIdentity(default: PaletteClientInfo(name: "mcp", version: "test"))
        let handler = MCPHandler(
            invoker: { method, params in
                do {
                    return try await connection.request(method: method, params: params, client: identity.current)
                } catch let error as PaletteSocketClientError {
                    throw JSONRPCError(code: .internalError, message: error.localizedDescription)
                }
            },
            serverVersion: "3.2.0-test",
            onClientInfo: { info in identity.update(info) }
        )

        let initialize = try JSONRPCCodec.encode(JSONRPCRequest(
            id: "init",
            method: "initialize",
            params: .object([
                "protocolVersion": .string("2025-06-18"),
                "capabilities": .object([:]),
                "clientInfo": .object([
                    "name": .string("OpenCode"),
                    "version": .string("1.2.3"),
                ]),
            ])
        ))
        _ = try await decodeMCPResponse(await handler.handle(frame: initialize))

        let toolArguments: JSONValue = .object([
            "op": .string("save"),
            "title": .string("From OpenCode"),
            "text": .string("scripted headless consent"),
        ])
        let callParams: JSONValue = .object([
            "name": .string("palette_snippets"),
            "arguments": toolArguments,
        ])
        let callFrame = try JSONRPCCodec.encode(JSONRPCRequest(
            id: "m1",
            method: "tools/call",
            params: callParams
        ))
        let frameResponse = await handler.handle(frame: callFrame)
        let response = try await decodeMCPResponse(frameResponse)
        XCTAssertNil(response.error)
        await connection.close()

        let snippets = try SnippetStore(fileURL: env.paths.configDir.appendingPathComponent("snippets.toml")).load()
        XCTAssertTrue(snippets.contains { $0.title == "From OpenCode" })
        let status = try XCTUnwrap(env.policy.status().first { $0.capability == .snippetsWrite })
        XCTAssertEqual(status.status, "allowed")
        let entries = try await auditEntries(ops)
        let match = try XCTUnwrap(entries.first { $0["method"]?.stringValue == "snippets.save" })
        XCTAssertEqual(match["clientName"]?.stringValue, "OpenCode")
        XCTAssertEqual(match["clientVersion"]?.stringValue, "1.2.3")
        XCTAssertEqual(match["decision"]?.stringValue, "approvedAlways")
        XCTAssertEqual(match["outcome"]?.stringValue, "ok")
    }

    private func waitForTest(timeout: TimeInterval = 2, _ condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func decodeMCPResponse(_ data: Data?) throws -> JSONRPCResponse {
        let data = try XCTUnwrap(data)
        let trimmed = data.last == 0x0A ? data.dropLast() : data
        let decoded = try JSONRPCCodec.decode(Data(trimmed))
        guard case .message(.response(let response)) = decoded else {
            throw NSError(domain: "AppAgentToolsTests", code: 1)
        }
        return response
    }

}
