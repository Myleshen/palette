import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import GitHubPluginCore

private actor GitHubTestHost: GitHubHost {
    private(set) var terminals: [(command: [String], cwd: String?)] = []
    private(set) var notified: [String] = []
    private(set) var confirmations: [(title: String, message: String?)] = []
    var confirmResult = true

    func setConfirmResult(_ value: Bool) {
        confirmResult = value
    }

    func openTerminal(command: [String], cwd: String?) async throws -> Bool {
        terminals.append((command, cwd))
        return true
    }

    func notify(_ message: String) async throws {
        notified.append(message)
    }

    func confirm(title: String, message: String?) async throws -> Bool {
        confirmations.append((title, message))
        return confirmResult
    }

    func prompt(kind: String, title: String, placeholder: String?) async throws -> String? { nil }
}

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var startDates: [Date] = []
    private var endDates: [Date] = []

    func start() {
        lock.lock()
        startDates.append(Date())
        lock.unlock()
    }

    func end() {
        lock.lock()
        endDates.append(Date())
        lock.unlock()
    }

    var starts: [Date] {
        lock.lock()
        defer { lock.unlock() }
        return startDates
    }

    var ends: [Date] {
        lock.lock()
        defer { lock.unlock() }
        return endDates
    }
}

private actor GitHubFetchState {
    private var version = 0
    private var callCount = 0

    func beginRun() -> Int {
        callCount += 1
        return version
    }

    func setVersion(_ value: Int) {
        version = value
    }

    var calls: Int { callCount }
}

private final class ArgumentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [[String]] = []

    func append(_ args: [String]) {
        lock.lock()
        storage.append(args)
        lock.unlock()
    }

    var calls: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class OpenedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func add(_ url: String) -> Bool {
        lock.lock()
        storage.append(url)
        lock.unlock()
        return true
    }

    var urls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class GitHubTests: XCTestCase {
    private static let prJSON = #"[{"number":1,"title":"PR one","state":"OPEN","isDraft":false,"url":"https://github.com/o/r/pull/1"}]"#
    private static let issueJSON = #"[{"number":2,"title":"Issue two","state":"OPEN","url":"https://github.com/o/r/issues/2"}]"#
    private static let searchPRJSON = #"[{"number":1,"title":"PR one","state":"OPEN","url":"https://github.com/o/r/pull/1","repository":{"nameWithOwner":"o/r"}}]"#
    private static let reviewPRJSON = #"[{"number":3,"title":"PR three","state":"OPEN","url":"https://github.com/o/other/pull/3","repository":{"nameWithOwner":"o/other"}}]"#
    private static let searchIssueJSON = #"[{"number":2,"title":"Issue two","state":"OPEN","url":"https://github.com/o/r/issues/2","repository":{"nameWithOwner":"o/r"}}]"#
    private static let repoJSON = #"[{"nameWithOwner":"o/r","description":"A repo","isPrivate":true,"updatedAt":"2026-12-18T00:00:00Z","url":"https://github.com/o/r"}]"#
    private static let runJSON = #"[{"databaseId":101,"displayTitle":"CI run","workflowName":"CI","headBranch":"main","status":"in_progress","conclusion":"","createdAt":"2026-12-18T00:00:00Z","url":"https://github.com/o/r/actions/runs/101"},{"databaseId":102,"displayTitle":"Old run","workflowName":"CI","headBranch":"main","status":"completed","conclusion":"success","createdAt":"2026-12-18T00:00:00Z","url":"https://github.com/o/r/actions/runs/102"}]"#
    private static let notificationJSON = #"[{"id":"1","unread":true,"reason":"review_requested","subject":{"title":"Review me","type":"PullRequest","url":"https://api.github.com/repos/o/r/pulls/7"},"repository":{"full_name":"o/r"}}]"#

    private func makeCore(
        run: @escaping GitHubCore.CommandRunner,
        resolveTool: @escaping @Sendable (String) -> String? = { _ in "/usr/bin/gh" },
        cwd: @escaping @Sendable () -> String = { "/tmp/not-a-repo" },
        devxRoots: @escaping @Sendable () -> [GitHubDevxRoot] = { [] },
        fileExists: @escaping @Sendable (String) -> Bool = { _ in false },
        home: @escaping @Sendable () -> String = { "/Users/test" },
        openURL: @escaping @Sendable (String) async -> Bool = { _ in true },
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> GitHubCore {
        GitHubCore(
            run: run,
            resolveTool: resolveTool,
            cwd: cwd,
            devxRoots: devxRoots,
            fileExists: fileExists,
            home: home,
            openURL: openURL,
            now: now
        )
    }

    private static func result(_ output: String, status: Int32 = 0, stderr: String = "") -> ProcessResult {
        ProcessResult(status: status, stdout: Data(output.utf8), stderr: Data(stderr.utf8))
    }

    // MARK: - Cache and context

    func testRepositoryPullsAndIssuesOverlap() async throws {
        let log = CallLog()
        let core = makeCore(run: { fullArgs, _, _ in
            let args = Array(fullArgs.dropFirst())
            log.start()
            try await Task.sleep(for: .milliseconds(200))
            log.end()
            let output = args.contains("pr") ? Self.prJSON : Self.issueJSON
            return ProcessResult(status: 0, stdout: Data(output.utf8), stderr: Data())
        })

        let rows = await core.search(kind: .context, query: "o/r")

        XCTAssertEqual(rows.map(\.id), ["pr:1", "issue:2"])
        XCTAssertEqual(rows[0].actions.first?.kind, "open_url")
        XCTAssertEqual(rows[0].actions.first?.value, .string("https://github.com/o/r/pull/1"))
        XCTAssertEqual(rows[0].repo, .object(["owner": .string("o"), "name": .string("r")]))
        XCTAssertEqual(rows[0].ref, .object(["kind": .string("pullRequest"), "number": .int(1)]))
        XCTAssertEqual(rows[0].state, "open")
        XCTAssertEqual(rows[1].state, "open")
        let starts = log.starts.sorted()
        let ends = log.ends.sorted()
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(ends.count, 2)
        // The second call starts before the first one finishes.
        XCTAssertLessThan(starts[1], ends[0])
    }

    func testStaleListingServesImmediatelyAndRefreshesOnce() async throws {
        let clock = StaleTestClock()
        let state = GitHubFetchState()
        let gate = StaleTestGate()
        let core = makeCore(
            run: { args, _, _ in
                let version = await state.beginRun()
                if version > 0 { await gate.wait() }
                let title = version == 0 ? "PR one" : "PR two"
                let payload = args.contains("pr")
                    ? #"[{"number":1,"title":"\#(title)","state":"OPEN","isDraft":false,"url":"https://github.com/o/r/pull/1"}]"#
                    : Self.issueJSON
                return ProcessResult(status: 0, stdout: Data(payload.utf8), stderr: Data())
            },
            now: { clock.now }
        )

        let first = await core.search(kind: .context, query: "o/r")
        XCTAssertEqual(first.first?.title, "PR one")
        let calls = await state.calls
        XCTAssertEqual(calls, 2)

        clock.advance(21)
        await state.setVersion(1)
        let stale = await withTaskGroup(of: [PluginRow].self) { group in
            for _ in 0..<5 {
                group.addTask { await core.search(kind: .context, query: "o/r") }
            }
            var all: [[PluginRow]] = []
            for await rows in group { all.append(rows) }
            return all
        }
        XCTAssertEqual(stale.map { $0.first?.title }, Array(repeating: "PR one", count: 5))
        // One refresh (the PR + issue pair), not one per stale request.
        await waitUntilEventually { await state.calls == 4 }
        await gate.open()
        await waitUntilEventually {
            let rows = await core.search(kind: .context, query: "o/r")
            return rows.first?.title == "PR two"
        }
        let fresh = await core.search(kind: .context, query: "o/r")
        XCTAssertEqual(fresh.map(\.id), ["pr:1", "issue:2"])
        XCTAssertEqual(fresh.first?.title, "PR two")
        let finalCalls = await state.calls
        XCTAssertEqual(finalCalls, 4)
    }

    func testFailedIssueCallStillReturnsPullRequests() async throws {
        let core = makeCore(run: { args, _, _ in
            if args.contains("issue") {
                return ProcessResult(status: 1, stdout: Data(), stderr: Data("boom\n".utf8))
            }
            return ProcessResult(status: 0, stdout: Data(Self.prJSON.utf8), stderr: Data())
        })

        let rows = await core.search(kind: .context, query: "o/r")

        XCTAssertEqual(rows.map(\.id), ["pr:1"])
    }

    func testMissingGHSurfacesInstallRowWithTrouble() async throws {
        let core = makeCore(
            run: { _, _, _ in XCTFail("gh must not run when missing"); return Self.result("[]") },
            resolveTool: { _ in nil }
        )

        let rows = await core.search(kind: .repos, query: "")

        XCTAssertEqual(rows.map(\.id), ["gh-missing"])
        XCTAssertEqual(rows.first?.title, "GitHub CLI not installed")
        XCTAssertEqual(rows.first?.subtitle, "Install with brew install gh, then reload")
        XCTAssertEqual(rows.first?.badge, "SETUP")
        XCTAssertEqual(rows.first?.group, "GitHub Repositories")
        XCTAssertEqual(rows.first?.icon, .symbol("folder"))
        XCTAssertEqual(rows.first?.trouble?.title, "Install gh")
        XCTAssertEqual(rows.first?.trouble?.detail, "brew install gh")
        XCTAssertEqual(rows.first?.trouble?.settingsAnchor, "providers-missing-tools")
        XCTAssertEqual(rows.first?.actions ?? [], [])
    }

    func testContextInsideCheckoutAddsCheckoutActionAndUsesRepoRoot() async throws {
        let argsLog = ArgumentLog()
        let core = makeCore(
            run: { args, _, _ in
                argsLog.append(args)
                if args.first == "git" {
                    return Self.result("/work/repo\n")
                }
                if args.contains("pr") { return Self.result(Self.prJSON) }
                return Self.result(Self.issueJSON)
            },
            cwd: { "/work/repo/subdir" }
        )

        let rows = await core.search(kind: .context, query: "")

        XCTAssertEqual(rows.map(\.id), ["pr:1", "issue:2"])
        let checkout = try XCTUnwrap(rows[0].actions.first { $0.id == "checkout" })
        XCTAssertEqual(checkout.kind, "custom")
        XCTAssertEqual(checkout.value, .object(["number": .string("1"), "dir": .string("/work/repo")]))
        let prCall = try XCTUnwrap(argsLog.calls.first { $0.contains("pr") })
        XCTAssertTrue(prCall.contains("--state"))
        XCTAssertFalse(prCall.contains("--repo"))
    }

    func testContextFallsBackToAccountPRsWhenNotInRepository() async throws {
        let core = makeCore(run: { args, _, _ in
            if args.first == "git" {
                return Self.result("", status: 128, stderr: "not a git repository")
            }
            return Self.result(Self.searchPRJSON)
        })

        let rows = await core.search(kind: .context, query: "")

        XCTAssertEqual(rows.map(\.id), ["pr:o/r#1"])
        XCTAssertEqual(rows.first?.subtitle, "PR #1 · o/r")
        XCTAssertEqual(rows.first?.group, "o/r")
        XCTAssertEqual(rows.first?.repo, .object(["owner": .string("o"), "name": .string("r")]))
    }

    func testContextErrorSubtitleAsksForLoginWhenAuthFails() async throws {
        let core = makeCore(run: { args, _, _ in
            if args.first == "git" {
                return Self.result("", status: 128, stderr: "not a git repository")
            }
            if args.contains("auth") {
                return Self.result("", status: 1, stderr: "not logged in")
            }
            return Self.result("", status: 1, stderr: "gh: To use GitHub CLI, please run gh auth login")
        })

        let rows = await core.search(kind: .context, query: "")

        XCTAssertEqual(rows.map(\.id), ["gh-error"])
        XCTAssertEqual(rows.first?.title, "GitHub is not available here")
        XCTAssertEqual(rows.first?.subtitle, "Run gh auth login")
        XCTAssertEqual(rows.first?.actions.first?.id, "auth")
        XCTAssertEqual(rows.first?.actions.first?.kind, "custom")
    }

    // MARK: - Repositories and clone

    func testRepositoriesRowsAndCloneFlow() async throws {
        let argsLog = ArgumentLog()
        let core = makeCore(
            run: { fullArgs, _, _ in
                argsLog.append(Array(fullArgs.dropFirst()))
                return Self.result(Self.repoJSON)
            },
            resolveTool: { tool in tool == "devx" ? "/usr/bin/devx" : "/usr/bin/gh" },
            devxRoots: { [GitHubDevxRoot(name: "dev", path: "~/dev")] },
            home: { "/Users/test" }
        )
        let host = GitHubTestHost()

        let rows = await core.search(kind: .repos, query: "")

        XCTAssertEqual(rows.map(\.id), ["repo:o/r"])
        XCTAssertEqual(rows.first?.title, "r")
        XCTAssertEqual(rows.first?.subtitle, "A repo")
        XCTAssertEqual(rows.first?.badge, "PRIVATE")
        XCTAssertEqual(rows.first?.group, "Repositories")
        XCTAssertEqual(rows.first?.actions.map(\.id), ["open", "clone", "copy-slug"])
        XCTAssertEqual(rows.first?.actions[0].kind, "open_url")
        XCTAssertEqual(rows.first?.actions[1].title, "Clone into ~/dev")
        XCTAssertEqual(rows.first?.actions[1].kind, "custom")
        XCTAssertEqual(rows.first?.actions[2].kind, "copy_text")
        XCTAssertEqual(rows.first?.actions[2].value, .string("o/r"))
        XCTAssertEqual(rows.first?.repo, .object(["owner": .string("o"), "name": .string("r")]))

        let clone = try XCTUnwrap(rows[0].actions.first { $0.id == "clone" })
        let outcome = try await core.invoke(
            actionID: clone.id,
            actionValue: clone.value,
            itemTitle: rows[0].title,
            host: host
        )
        XCTAssertTrue(outcome.ok)
        let terminals = await host.terminals
        XCTAssertEqual(terminals.first?.command, ["/usr/bin/devx", "project", "clone", "dev", "https://github.com/o/r.git"])
        let notified = await host.notified
        XCTAssertEqual(notified, ["Cloning o/r into dev"])
        let listCall = try XCTUnwrap(argsLog.calls.first)
        XCTAssertEqual(Array(listCall.prefix(3)), ["repo", "list", "--limit"])
        XCTAssertEqual(listCall[3], "50")
    }

    func testCloneWithoutDevxNotifiesInsteadOfOpeningTerminal() async throws {
        let core = makeCore(
            run: { _, _, _ in Self.result("[]") },
            resolveTool: { tool in tool == "devx" ? nil : "/usr/bin/gh" }
        )
        let host = GitHubTestHost()

        _ = try await core.invoke(
            actionID: "clone",
            actionValue: .object(["slug": .string("o/r")]),
            itemTitle: "r",
            host: host
        )

        let terminals = await host.terminals
        XCTAssertTrue(terminals.isEmpty)
        let notified = await host.notified
        XCTAssertEqual(notified, ["Install devx to clone repositories"])
    }

    // MARK: - Pull requests

    func testPullRequestsGroupAuthoredAndReviewWithLocalCheckout() async throws {
        let log = CallLog()
        let core = makeCore(
            run: { args, _, _ in
                log.start()
                try await Task.sleep(for: .milliseconds(150))
                log.end()
                if args.contains("--review-requested=@me") {
                    return Self.result(Self.reviewPRJSON)
                }
                return Self.result(Self.searchPRJSON)
            },
            devxRoots: { [GitHubDevxRoot(name: "dev", path: "/Users/test/dev")] },
            fileExists: { $0 == "/Users/test/dev/r/.git" }
        )

        let rows = await core.search(kind: .pulls, query: "")

        XCTAssertEqual(rows.map(\.id), ["pr:o/r#1", "pr:o/other#3"])
        XCTAssertEqual(rows.map(\.group), ["Authored", "Review requested"])
        let checkout = try XCTUnwrap(rows[0].actions.first { $0.id == "checkout" })
        XCTAssertEqual(checkout.value, .object(["number": .string("1"), "dir": .string("/Users/test/dev/r")]))
        XCTAssertFalse(rows[1].actions.contains { $0.id == "checkout" })
        let starts = log.starts.sorted()
        let ends = log.ends.sorted()
        XCTAssertEqual(starts.count, 2)
        XCTAssertLessThan(starts[1], ends[0], "authored and review queries run in parallel")
    }

    func testPullRequestsErrorWhenBothQueriesFail() async throws {
        let core = makeCore(run: { _, _, _ in
            Self.result("", status: 1, stderr: "HTTP 500: boom\n")
        })

        let rows = await core.search(kind: .pulls, query: "")

        XCTAssertEqual(rows.map(\.id), ["gh-error"])
        XCTAssertEqual(rows.first?.subtitle, "HTTP 500: boom")
        XCTAssertEqual(rows.first?.actions.first?.id, "auth")
    }

    // MARK: - Issues

    func testIssuesRows() async throws {
        let core = makeCore(run: { _, _, _ in Self.result(Self.searchIssueJSON) })

        let rows = await core.search(kind: .issues, query: "")

        XCTAssertEqual(rows.map(\.id), ["issue:o/r#2"])
        XCTAssertEqual(rows.first?.subtitle, "#2 · o/r")
        XCTAssertEqual(rows.first?.group, "o/r")
        XCTAssertEqual(rows.first?.ref, .object(["kind": .string("issue"), "number": .int(2)]))
        XCTAssertEqual(rows.first?.state, "open")
    }

    // MARK: - Actions

    func testWorkflowRunsAndRerunCancelFlows() async throws {
        let argsLog = ArgumentLog()
        let core = makeCore(run: { fullArgs, _, _ in
            let args = Array(fullArgs.dropFirst())
            argsLog.append(args)
            if args.starts(with: ["run", "list"]) { return Self.result(Self.runJSON) }
            return Self.result("")
        })
        let host = GitHubTestHost()

        let rows = await core.search(kind: .actions, query: "o/r")

        XCTAssertEqual(rows.map(\.id), ["run:o/r#101", "run:o/r#102"])
        XCTAssertEqual(rows[0].title, "CI run")
        XCTAssertEqual(rows[0].subtitle, "CI · main")
        XCTAssertEqual(rows[0].badge, "IN_PROGRESS")
        XCTAssertEqual(rows[0].actions.map(\.id), ["open", "cmd-run-panel", "rerun", "cancel"])
        XCTAssertEqual(rows[1].actions.map(\.id), ["open", "cmd-run-panel", "rerun"])
        let logAction = try XCTUnwrap(rows[0].actions.first { $0.id == "cmd-run-panel" })
        XCTAssertEqual(logAction.title, "View Log")
        XCTAssertEqual(
            logAction.value,
            .object([
                "executable": .string("/usr/bin/gh"),
                "args": .string("view\u{1F}101\u{1F}--repo\u{1F}o/r\u{1F}--log"),
                "cwd": .string(""),
            ])
        )

        let rerun = try XCTUnwrap(rows[0].actions.first { $0.id == "rerun" })
        _ = try await core.invoke(actionID: rerun.id, actionValue: rerun.value, itemTitle: rows[0].title, host: host)
        let confirms = await host.confirmations
        XCTAssertEqual(confirms.first?.title, "Re-run failed jobs for “CI run”?")
        XCTAssertEqual(confirms.first?.message, "Only the failed jobs run again.")
        XCTAssertTrue(argsLog.calls.contains(["run", "rerun", "101", "--repo", "o/r", "--failed"]))
        var notified = await host.notified
        XCTAssertEqual(notified, ["Re-run started"])

        let cancel = try XCTUnwrap(rows[0].actions.first { $0.id == "cancel" })
        _ = try await core.invoke(actionID: cancel.id, actionValue: cancel.value, itemTitle: rows[0].title, host: host)
        XCTAssertTrue(argsLog.calls.contains(["run", "cancel", "101", "--repo", "o/r"]))
        notified = await host.notified
        XCTAssertEqual(notified, ["Re-run started", "Run cancelled"])

        // Cache was invalidated, so the next search runs gh again.
        let before = argsLog.calls.filter { $0.starts(with: ["run", "list"]) }.count
        _ = await core.search(kind: .actions, query: "o/r")
        let after = argsLog.calls.filter { $0.starts(with: ["run", "list"]) }.count
        XCTAssertEqual(after, before + 1)
    }

    func testCancelledConfirmationDoesNotRunGH() async throws {
        let argsLog = ArgumentLog()
        let core = makeCore(run: { args, _, _ in
            argsLog.append(args)
            return Self.result("")
        })
        let host = GitHubTestHost()
        await host.setConfirmResult(false)

        _ = try await core.invoke(
            actionID: "cancel",
            actionValue: .object(["id": .string("101"), "repo": .string("o/r")]),
            itemTitle: "CI run",
            host: host
        )

        XCTAssertTrue(argsLog.calls.isEmpty)
        let notified = await host.notified
        XCTAssertTrue(notified.isEmpty)
    }

    func testActionsSetupRowWithoutRepository() async throws {
        let core = makeCore(run: { args, _, _ in
            if args.first == "git" { return Self.result("", status: 128, stderr: "no repo") }
            return Self.result("", status: 1, stderr: "not a git repository")
        })

        let rows = await core.search(kind: .actions, query: "")

        XCTAssertEqual(rows.map(\.id), ["gha-setup"])
        XCTAssertEqual(rows.first?.title, "Pick a repository")
        XCTAssertEqual(rows.first?.badge, "SETUP")
        XCTAssertEqual(rows.first?.group, "GitHub Actions")
        XCTAssertEqual(rows.first?.actions ?? [], [])
    }

    // MARK: - Notifications

    func testNotificationsRowsAndMarkDone() async throws {
        let argsLog = ArgumentLog()
        let core = makeCore(run: { fullArgs, _, _ in
            let args = Array(fullArgs.dropFirst())
            argsLog.append(args)
            if args.starts(with: ["api", "notifications"]) { return Self.result(Self.notificationJSON) }
            return Self.result("")
        })
        let host = GitHubTestHost()

        let rows = await core.search(kind: .notifications, query: "")

        XCTAssertEqual(rows.map(\.id), ["notification:1"])
        XCTAssertEqual(rows.first?.title, "Review me")
        XCTAssertEqual(rows.first?.subtitle, "o/r · review_requested")
        XCTAssertEqual(rows.first?.icon, .symbol("bell.badge"))
        XCTAssertEqual(rows.first?.badge, "UNREAD")
        XCTAssertEqual(rows.first?.group, "o/r")
        XCTAssertEqual(rows.first?.actions.first?.value, .string("https://github.com/o/r/issues/7"))
        let markDone = try XCTUnwrap(rows[0].actions.first { $0.id == "mark-done" })
        XCTAssertEqual(markDone.kind, "custom")
        XCTAssertEqual(markDone.value, .string("1"))

        _ = try await core.invoke(actionID: markDone.id, actionValue: markDone.value, itemTitle: rows[0].title, host: host)
        XCTAssertTrue(argsLog.calls.contains(["api", "-X", "DELETE", "notifications/threads/1"]))
        let notified = await host.notified
        XCTAssertEqual(notified, ["Marked done"])
    }

    func testNotificationsEmptyScopeAndErrorRows() async throws {
        let empty = makeCore(run: { _, _, _ in Self.result("[]") })
        let emptyRows = await empty.search(kind: .notifications, query: "")
        XCTAssertEqual(emptyRows.map(\.id), ["ghn-empty"])
        XCTAssertEqual(emptyRows.first?.title, "No notifications")
        XCTAssertEqual(emptyRows.first?.badge, "EMPTY")

        let scope = makeCore(run: { _, _, _ in
            Self.result("", status: 1, stderr: "HTTP 403: missing required scopes [notifications]\n")
        })
        let scopeRows = await scope.search(kind: .notifications, query: "")
        XCTAssertEqual(scopeRows.map(\.id), ["ghn-scope"])
        XCTAssertEqual(scopeRows.first?.badge, "SCOPE")
        XCTAssertEqual(scopeRows.first?.icon, .symbol("bell.slash"))
        let refresh = try XCTUnwrap(scopeRows.first?.actions.first)
        XCTAssertEqual(refresh.id, "cmd-run-panel")
        XCTAssertEqual(
            refresh.value,
            .object([
                "executable": .string("/usr/bin/gh"),
                "args": .string("auth\u{1F}refresh\u{1F}-s\u{1F}notifications"),
                "cwd": .string(""),
            ])
        )

        let failed = makeCore(run: { _, _, _ in
            Self.result("", status: 1, stderr: "dial tcp: lookup api.github.com\n")
        })
        let errorRows = await failed.search(kind: .notifications, query: "")
        XCTAssertEqual(errorRows.map(\.id), ["ghn-error"])
        XCTAssertEqual(errorRows.first?.title, "Notifications are unavailable")
        XCTAssertEqual(errorRows.first?.subtitle, "gh could not read your notifications")
    }

    // MARK: - Codehost capability ops

    func testCodehostPullRequestIssuesRepositoriesAndNotificationOps() async throws {
        let core = makeCore(
            run: { fullArgs, _, _ in
                let args = Array(fullArgs.dropFirst())
                if args.contains("search") && args.contains("prs") {
                    return Self.result(Self.searchPRJSON)
                }
                if args.contains("search") && args.contains("issues") {
                    return Self.result(Self.searchIssueJSON)
                }
                if args.starts(with: ["issue", "list"]) {
                    return Self.result(#"[{"number":2,"title":"Issue two","state":"CLOSED","url":"https://github.com/o/r/issues/2"}]"#)
                }
                if args.starts(with: ["repo", "list"]) {
                    return Self.result(Self.repoJSON)
                }
                if args.starts(with: ["api", "notifications"]) {
                    return Self.result(Self.notificationJSON)
                }
                return Self.result("[]")
            }
        )

        let mine = try await core.capabilityPullRequests(params: .object(["scope": .string("mine")]))
        let mineItems = mine["items"]?.arrayValue ?? []
        XCTAssertEqual(mineItems.count, 1)
        XCTAssertEqual(mineItems[0]["id"]?.stringValue, "pr:o/r#1")
        XCTAssertEqual(mineItems[0]["repo"]?["owner"]?.stringValue, "o")
        XCTAssertEqual(mineItems[0]["repo"]?["name"]?.stringValue, "r")
        XCTAssertEqual(mineItems[0]["ref"]?["kind"]?.stringValue, "pullRequest")
        XCTAssertEqual(mineItems[0]["ref"]?["number"]?.intValue, 1)
        XCTAssertEqual(mineItems[0]["state"]?.stringValue, "open")

        let all = try await core.capabilityPullRequests(params: .object([
            "scope": .string("all"),
            "repo": .string("other/repo"),
        ]))
        XCTAssertEqual(all["items"]?.arrayValue?.count, 0, "repo filter removes other repositories")

        let issues = try await core.capabilityIssues(params: .object([
            "scope": .string("all"),
            "repo": .string("o/r"),
        ]))
        let issueItems = issues["items"]?.arrayValue ?? []
        XCTAssertEqual(issueItems.first?["id"]?.stringValue, "issue:o/r#2")
        XCTAssertEqual(issueItems.first?["ref"]?["kind"]?.stringValue, "issue")
        XCTAssertEqual(issueItems.first?["state"]?.stringValue, "closed")

        let repos = try await core.capabilityRepositories(params: .object([
            "query": .string("repo"),
            "limit": .int(10),
        ]))
        let repoItems = repos["items"]?.arrayValue ?? []
        XCTAssertEqual(repoItems.count, 1)
        XCTAssertEqual(repoItems.first?["repo"]?["owner"]?.stringValue, "o")

        let notifications = try await core.capabilityNotifications(params: .object([
            "unreadOnly": .bool(true),
            "limit": .int(5),
        ]))
        XCTAssertEqual(notifications["items"]?.arrayValue?.count, 1)

        do {
            _ = try await core.capabilityPullRequests(params: .object(["scope": .string("bogus")]))
            XCTFail("invalid scope must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    func testCodehostOpenBuildsURLs() async throws {
        let opened = OpenedURLs()
        let core = makeCore(
            run: { _, _, _ in Self.result("[]") },
            openURL: { url in opened.add(url) }
        )

        let pr = try await core.capabilityOpen(params: .object([
            "repo": .string("o/r"),
            "kind": .string("pullRequest"),
            "number": .int(42),
        ]))
        XCTAssertEqual(pr["ok"]?.boolValue, true)
        let issue = try await core.capabilityOpen(params: .object([
            "repo": .string("o/r"),
            "kind": .string("issue"),
            "number": .int(7),
        ]))
        XCTAssertEqual(issue["ok"]?.boolValue, true)
        let repo = try await core.capabilityOpen(params: .object([
            "repo": .string("o/r"),
            "kind": .string("repository"),
        ]))
        XCTAssertEqual(repo["ok"]?.boolValue, true)
        XCTAssertEqual(opened.urls, [
            "https://github.com/o/r/pull/42",
            "https://github.com/o/r/issues/7",
            "https://github.com/o/r",
        ])

        do {
            _ = try await core.capabilityOpen(params: .object(["repo": .string("not a slug"), "kind": .string("issue")]))
            XCTFail("invalid repo must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    func testCapabilityOpMissingGHTthrows() async throws {
        let core = makeCore(
            run: { _, _, _ in Self.result("[]") },
            resolveTool: { _ in nil }
        )
        do {
            _ = try await core.capabilityRepositories(params: nil)
            XCTFail("missing gh must throw")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.internalError.rawValue)
            XCTAssertTrue(error.message.contains("not installed"))
        }
    }

    // MARK: - Helpers and metadata

    func testKindTriggersAndNamesAreUnique() {
        let triggers = GitHubKind.allCases.map(\.trigger)
        XCTAssertEqual(triggers, ["gh", "ghr", "ghp", "ghi", "gha", "ghn", "ghb"])
        XCTAssertEqual(Set(triggers).count, triggers.count)
        XCTAssertEqual(GitHubKind.context.id, "github")
        XCTAssertEqual(GitHubKind.actions.id, "gha")
        XCTAssertEqual(GitHubKind.notifications.id, "ghn")
        XCTAssertEqual(GitHubKind.branches.id, "ghb")
        XCTAssertEqual(GitHubKind.branches.name, "GitHub Branches")
        XCTAssertEqual(GitHubKind.branches.shortName, "Branches")
        XCTAssertEqual(GitHubKind.branches.icon, "arrow.triangle.branch")
        let names = GitHubKind.allCases.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertEqual(GitHubKind.manifestOrder.map(\.trigger), ["gh", "ghp", "ghi", "gha", "ghn", "ghr", "ghb"])
    }

    func testRepoSlugMapsToCloneURL() {
        XCTAssertEqual(GitHubRepoRef.cloneURL(for: "Myleshen/palette"), "https://github.com/Myleshen/palette.git")
        XCTAssertEqual(GitHubRepoRef.name(from: "Myleshen/palette"), "palette")
        XCTAssertEqual(GitHubRepoRef.name(from: "palette"), "palette")
    }

    func testRemoteURLParsing() {
        XCTAssertEqual(GitHubRepoRef.slug(fromRemote: "git@github.com:Myleshen/palette.git"), "Myleshen/palette")
        XCTAssertEqual(GitHubRepoRef.slug(fromRemote: "https://github.com/Myleshen/palette.git"), "Myleshen/palette")
        XCTAssertEqual(GitHubRepoRef.slug(fromRemote: "https://github.com/Myleshen/palette"), "Myleshen/palette")
        XCTAssertNil(GitHubRepoRef.slug(fromRemote: ""))
        XCTAssertNil(GitHubRepoRef.slug(fromRemote: "palette"))
    }

    func testNotificationSubjectURLMapping() {
        XCTAssertEqual(
            GitHubNotification.webURL(
                subjectType: "Issue",
                subjectURL: "https://api.github.com/repos/Myleshen/palette/issues/42",
                repository: "Myleshen/palette"
            ),
            "https://github.com/Myleshen/palette/issues/42"
        )
        XCTAssertEqual(
            GitHubNotification.webURL(
                subjectType: "PullRequest",
                subjectURL: "https://api.github.com/repos/Myleshen/palette/pulls/7",
                repository: "Myleshen/palette"
            ),
            "https://github.com/Myleshen/palette/issues/7"
        )
        XCTAssertNil(GitHubNotification.webURL(subjectType: "Release", subjectURL: "https://api.github.com/repos/a/b/releases/1", repository: "a/b"))
        XCTAssertNil(GitHubNotification.webURL(subjectType: "Issue", subjectURL: nil, repository: "a/b"))
        XCTAssertNil(GitHubNotification.webURL(subjectType: "Issue", subjectURL: "https://api.github.com/repos/a/b/issues/1", repository: nil))
        XCTAssertNil(GitHubNotification.trailingNumber("https://api.github.com/repos/a/b/issues/"))
    }

    func testScopeErrorDetection() {
        XCTAssertTrue(GitHubNotification.isScopeError("HTTP 403: missing required scopes [notifications]"))
        XCTAssertTrue(GitHubNotification.isScopeError("This API operation needs the \"notifications\" scope."))
        XCTAssertFalse(GitHubNotification.isScopeError("dial tcp: lookup api.github.com"))
    }

    func testPaginatedNotificationsAreFlattened() throws {
        let data = Data(#"[[{"id":"1"},{"id":"2"}],[{"id":"3"}]]"#.utf8)
        let parsed = try JSONSerialization.jsonObject(with: data)
        XCTAssertEqual(GitHubCore.flattenPages(parsed)?.count, 3)
        let single = try JSONSerialization.jsonObject(with: Data(#"[{"id":"1"}]"#.utf8))
        XCTAssertEqual(GitHubCore.flattenPages(single)?.count, 1)
        XCTAssertNil(GitHubCore.flattenPages([String: Any]()))
    }

    func testDevxConfigRootsParsing() {
        let toml = """
        [[roots]]
        name = "dev"
        path = "/Users/me/dev"

        [[roots]]
        name = "learning"
        path = "~/learning"
        """
        let roots = GitHubDevxConfig.roots(from: toml)
        XCTAssertEqual(roots, [
            GitHubDevxRoot(name: "dev", path: "/Users/me/dev"),
            GitHubDevxRoot(name: "learning", path: "~/learning"),
        ])
        XCTAssertEqual(GitHubDevxConfig.roots(from: ""), [])
    }
}
