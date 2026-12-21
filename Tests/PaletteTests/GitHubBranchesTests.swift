import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import GitHubPluginCore

private actor MockBranchHost: GitHubHost {
    struct PromptCall: Sendable, Equatable {
        var kind: String
        var title: String
        var placeholder: String?
    }

    private var responses: [String?]
    private(set) var prompts: [PromptCall] = []
    private(set) var notifications: [String] = []
    private(set) var terminals: [(command: [String], cwd: String?)] = []

    init(promptResponses: [String?] = []) {
        self.responses = promptResponses
    }

    func openTerminal(command: [String], cwd: String?) async throws -> Bool {
        terminals.append((command, cwd))
        return true
    }

    func notify(_ message: String) async throws {
        notifications.append(message)
    }

    func confirm(title: String, message: String?) async throws -> Bool {
        true
    }

    func prompt(kind: String, title: String, placeholder: String?) async throws -> String? {
        prompts.append(PromptCall(kind: kind, title: title, placeholder: placeholder))
        guard !responses.isEmpty else { return nil }
        return responses.removeFirst()
    }
}

private actor MockBranchRunner {
    struct Call: Sendable {
        var args: [String]
        var cwd: String?
        var timeout: TimeInterval?
    }

    private var recorded: [Call] = []
    private let handler: @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    init(handler: @escaping @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult) {
        self.handler = handler
    }

    func run(_ args: [String], _ cwd: String?, _ timeout: TimeInterval?) async throws -> ProcessResult {
        recorded.append(Call(args: args, cwd: cwd, timeout: timeout))
        return try await handler(args, cwd, timeout)
    }

    func calls() -> [Call] { recorded }

    func calls(where predicate: (Call) -> Bool) -> [Call] {
        recorded.filter(predicate)
    }
}

private final class OpenedBranchURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func open(_ url: String) -> Bool {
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

private func branchOK(_ stdout: String = "") -> ProcessResult {
    ProcessResult(status: 0, stdout: Data(stdout.utf8), stderr: Data())
}

private func branchFail(_ stderr: String, status: Int32 = 1) -> ProcessResult {
    ProcessResult(status: status, stdout: Data(), stderr: Data(stderr.utf8))
}

private let repoBranchJSON = #"{"repository":"/tmp/repo","current":"main","local":["main","feature/x"],"origin":["main","release"]}"#
private let apiBranchJSON = #"{"repository":"/tmp/api","current":"main","local":["main"],"origin":["main","api-work"]}"#
private let branchProjectList = "repo\t/tmp/repo\trepo\napi\t/tmp/api\tapi\n"

private func branchFixtureHandler(
    listing: String = repoBranchJSON,
    projects: String = branchProjectList,
    remoteURL: String? = "git@github.com:owner/repo.git",
    branchesStatus: Int32 = 0,
    branchesStderr: String = "",
    gitStatus: Int32 = 0,
    gitStderr: String = ""
) -> @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult {
    { args, _, _ in
        if args.first == "/mock/devx" {
            if args.count > 1, args[1] == "project" {
                return branchOK(projects)
            }
            if args.count > 1, args[1] == "branches" {
                if branchesStatus != 0 { return branchFail(branchesStderr, status: branchesStatus) }
                if args.contains("--fetch") { return branchOK(listing) }
                if args.contains("api") { return branchOK(apiBranchJSON) }
                return branchOK(listing)
            }
            if args.count > 1, args[1] == "worktree" {
                return branchOK("Created\n")
            }
            return branchFail("unexpected devx args \(args)")
        }
        if args.first == "git" {
            if args.contains("remote") {
                if let remoteURL { return branchOK(remoteURL + "\n") }
                return branchFail("fatal: No such remote 'origin'\n", status: 2)
            }
            if args.contains("checkout") {
                if gitStatus != 0 { return branchFail(gitStderr, status: gitStatus) }
                return branchOK()
            }
        }
        return branchFail("unexpected command \(args)")
    }
}

private func makeBranchCore(
    runner: MockBranchRunner,
    devxPath: String? = "/mock/devx",
    cwd: @escaping @Sendable () -> String = { "/tmp/not-a-repo" },
    openURL: @escaping @Sendable (String) async -> Bool = { _ in true },
    now: @escaping @Sendable () -> Date = { Date() }
) -> GitHubCore {
    GitHubCore(
        run: { try await runner.run($0, $1, $2) },
        resolveTool: { name in name == "devx" ? devxPath : "/usr/bin/gh" },
        cwd: cwd,
        devxRoots: { [] },
        fileExists: { _ in false },
        home: { "/Users/test" },
        openURL: openURL,
        now: now
    )
}

final class GitHubBranchesTests: XCTestCase {
    func testBranchListingJSONParsing() throws {
        let listing = try XCTUnwrap(GitHubCore.parseBranchListing(repoBranchJSON))
        XCTAssertEqual(listing.repository, "/tmp/repo")
        XCTAssertEqual(listing.current, "main")
        XCTAssertEqual(listing.local, ["feature/x", "main"])
        XCTAssertEqual(listing.origin, ["main", "release"])

        let detached = try XCTUnwrap(GitHubCore.parseBranchListing(
            #"{"repository":"/tmp/r","current":null,"local":[],"origin":[]}"#
        ))
        XCTAssertNil(detached.current)
        XCTAssertEqual(detached.local, [])
        XCTAssertEqual(detached.origin, [])

        // origin/HEAD is excluded by devx; the parser also refuses a stray HEAD.
        let head = try XCTUnwrap(GitHubCore.parseBranchListing(
            #"{"repository":"/tmp/r","current":"main","local":["main"],"origin":["HEAD","main"]}"#
        ))
        XCTAssertEqual(head.origin, ["main"])

        XCTAssertNil(GitHubCore.parseBranchListing("not json"))
        XCTAssertNil(GitHubCore.parseBranchListing("[]"))
        XCTAssertNil(GitHubCore.parseBranchListing(#"{"current":null,"local":[],"origin":[]}"#))
        XCTAssertNil(GitHubCore.parseBranchListing(#"{"repository":"","current":null,"local":[],"origin":[]}"#))
        XCTAssertNil(GitHubCore.parseBranchListing(#"{"repository":"/tmp/r","current":1,"local":[],"origin":[]}"#))
        XCTAssertNil(GitHubCore.parseBranchListing(#"{"repository":"/tmp/r","local":[],"origin":[]}"#))
        XCTAssertNil(GitHubCore.parseBranchListing(#"{"repository":"/tmp/r","current":null,"local":["main",2],"origin":[]}"#))
        XCTAssertNil(GitHubCore.parseBranchListing(#"{"repository":"/tmp/r","current":null,"local":[],"origin":"main"}"#))
    }

    func testDevxProjectListParsingAndTargetQuery() {
        let entries = GitHubCore.parseDevxProjectList(
            "api\t/tmp/api\tapi\n\n-feat\t/tmp/api/.worktrees/feat\tapi\nsolo\n"
        )
        XCTAssertEqual(entries, [
            GitHubDevxProject(name: "api", path: "/tmp/api", primary: "api"),
            GitHubDevxProject(name: "feat", path: "/tmp/api/.worktrees/feat", primary: "api"),
            GitHubDevxProject(name: "solo", path: "", primary: "solo"),
        ])

        let projects = entries + [GitHubDevxProject(name: "My App", path: "/tmp/my app", primary: "My App")]
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "api", projects: projects),
            GitHubBranchesTarget(project: "api", filter: "")
        )
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "api feat", projects: projects),
            GitHubBranchesTarget(project: "api", filter: "feat")
        )
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "  api   feat  ", projects: projects),
            GitHubBranchesTarget(project: "api", filter: "feat")
        )
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "My App fix", projects: projects),
            GitHubBranchesTarget(project: "My App", filter: "fix")
        )
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "feature/x", projects: projects),
            GitHubBranchesTarget(project: nil, filter: "feature/x")
        )
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "apix", projects: projects),
            GitHubBranchesTarget(project: nil, filter: "apix")
        )
        XCTAssertEqual(
            GitHubCore.branchesTarget(query: "", projects: projects),
            GitHubBranchesTarget(project: nil, filter: "")
        )
    }

    func testKindAndProviderRequirements() {
        XCTAssertEqual(GitHubKind.branches.trigger, "ghb")
        XCTAssertEqual(GitHubKind.branches.name, "GitHub Branches")
        XCTAssertEqual(GitHubKind.branches.shortName, "Branches")
        XCTAssertEqual(GitHubKind.branches.icon, "arrow.triangle.branch")
        XCTAssertEqual(GitHubKind.branches.id, "ghb")
        XCTAssertTrue(GitHubKind.branches.keywords.contains("checkout"))
        XCTAssertTrue(GitHubKind.branches.keywords.contains("worktree"))
        XCTAssertTrue(GitHubKind.branches.keywords.contains("ghb"))
        XCTAssertEqual(GitHubKind(trigger: "ghb"), .branches)
        XCTAssertEqual(GitHubKind.manifestOrder.map(\.trigger), ["gh", "ghp", "ghi", "gha", "ghn", "ghr", "ghb"])
        XCTAssertEqual(ProviderRequirements.requirements(forProviderID: "ghb").map(\.tool), ["devx", "git"])
    }

    func testSearchGroupsBranchesMarksCurrentAndBuildsActions() async throws {
        let runner = MockBranchRunner(handler: branchFixtureHandler())
        let opened = OpenedBranchURLs()
        let host = MockBranchHost()
        let core = makeBranchCore(runner: runner, openURL: { opened.open($0) })

        let items = await core.search(kind: .branches, query: "")

        let titles = items.map(\.title)
        XCTAssertEqual(titles, ["Fetch origin", "feature/x", "main", "main", "release"])
        XCTAssertEqual(items.map(\.group), ["Repository", "Local", "Local", "Origin", "Origin"])
        XCTAssertEqual(items.first?.subtitle, "Fetch and prune from origin")

        let current = try XCTUnwrap(items.first { $0.id == "ghb:local:main" })
        XCTAssertEqual(current.badge, "CURRENT")
        let otherLocal = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        XCTAssertNil(otherLocal.badge)

        let checkout = try XCTUnwrap(otherLocal.actions.first { $0.id == "checkout" })
        XCTAssertEqual(checkout.kind, "custom")
        XCTAssertEqual(checkout.value?.objectValue?["branch"]?.stringValue, "feature/x")
        XCTAssertEqual(checkout.value?.objectValue?["dir"]?.stringValue, "/tmp/repo")
        XCTAssertEqual(checkout.value?.objectValue?["originOnly"]?.stringValue, "false")

        let worktree = try XCTUnwrap(otherLocal.actions.first { $0.id == "create-worktree" })
        XCTAssertEqual(worktree.title, "Create devx worktree")
        XCTAssertEqual(worktree.value?.objectValue?["project"]?.stringValue, "repo")
        XCTAssertEqual(worktree.value?.objectValue?["branch"]?.stringValue, "feature/x")

        let copy = try XCTUnwrap(otherLocal.actions.first { $0.id == "copy-branch" })
        XCTAssertEqual(copy.kind, "copy_text")
        XCTAssertEqual(copy.value?.stringValue, "feature/x")

        let open = try XCTUnwrap(otherLocal.actions.first { $0.id == "open-github" })
        XCTAssertEqual(open.value?.objectValue?["url"]?.stringValue, "https://github.com/owner/repo/tree/feature/x")

        let originOnly = try XCTUnwrap(items.first { $0.id == "ghb:origin:release" })
        let track = try XCTUnwrap(originOnly.actions.first { $0.id == "checkout" })
        XCTAssertEqual(track.value?.objectValue?["originOnly"]?.stringValue, "true")
        let originAlsoLocal = try XCTUnwrap(items.first { $0.id == "ghb:origin:main" })
        let plain = try XCTUnwrap(originAlsoLocal.actions.first { $0.id == "checkout" })
        XCTAssertEqual(plain.value?.objectValue?["originOnly"]?.stringValue, "false")

        // Invoking the open action uses the injected URL opener.
        try await core.invoke(actionID: "open-github", actionValue: open.value, itemTitle: "feature/x", host: host)
        XCTAssertEqual(opened.urls, ["https://github.com/owner/repo/tree/feature/x"])

        let calls = await runner.calls()
        let branchCalls = calls.filter { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(branchCalls.count, 1)
        XCTAssertEqual(branchCalls.first?.args, ["/mock/devx", "branches", "--json"])
        XCTAssertFalse(branchCalls.first?.args.contains("--fetch") == true)
        let projectCalls = calls.filter { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "project" }
        XCTAssertEqual(projectCalls.count, 1)
        XCTAssertEqual(projectCalls.first?.args, ["/mock/devx", "project", "list"])
    }

    func testFilterIsLocalAndListingIsCachedAcrossKeystrokes() async throws {
        let runner = MockBranchRunner(handler: branchFixtureHandler())
        let core = makeBranchCore(runner: runner)

        let filteredLocal = await core.search(kind: .branches, query: "feat")
        XCTAssertEqual(filteredLocal.map(\.title), ["Fetch origin", "feature/x"])
        XCTAssertEqual(filteredLocal.map(\.group), ["Repository", "Local"])

        let filteredOrigin = await core.search(kind: .branches, query: "rel")
        XCTAssertEqual(filteredOrigin.map(\.title), ["Fetch origin", "release"])
        XCTAssertEqual(filteredOrigin.map(\.group), ["Repository", "Origin"])

        let noMatch = await core.search(kind: .branches, query: "zzz")
        XCTAssertEqual(noMatch.map(\.title), ["Fetch origin"])

        let calls = await runner.calls()
        let branchCalls = calls.filter { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(branchCalls.count, 1, "typing a filter must not respawn devx branches")
        let projectCalls = calls.filter { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "project" }
        XCTAssertEqual(projectCalls.count, 1)
        let remoteCalls = calls.filter { $0.args.first == "git" && $0.args.contains("remote") }
        XCTAssertEqual(remoteCalls.count, 1)
    }

    func testExplicitProjectSelectionUsesProjectListAndFilter() async throws {
        let projects = "api\t/tmp/api\tapi\napi-work\t/tmp/api/.worktrees/work\tapi\n"
        let runner = MockBranchRunner(handler: branchFixtureHandler(listing: apiBranchJSON, projects: projects))
        let core = makeBranchCore(runner: runner)

        let items = await core.search(kind: .branches, query: "api api")
        XCTAssertEqual(items.map(\.title), ["Fetch origin", "api-work"])
        XCTAssertEqual(items.map(\.group), ["Repository", "Origin"])

        let calls = await runner.calls()
        let branchCalls = calls.filter { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(branchCalls.first?.args, ["/mock/devx", "branches", "api", "--json"])

        let origin = try XCTUnwrap(items.first { $0.id == "ghb:origin:api-work" })
        let worktree = try XCTUnwrap(origin.actions.first { $0.id == "create-worktree" })
        XCTAssertEqual(worktree.value?.objectValue?["project"]?.stringValue, "api")
        XCTAssertEqual(worktree.value?.objectValue?["branch"]?.stringValue, "api-work")

        // A registered worktree name resolves from its own listing.
        let worktreeCore = makeBranchCore(runner: runner)
        _ = await worktreeCore.search(kind: .branches, query: "api-work")
        let secondCalls = await runner.calls()
        let worktreeBranchCall = secondCalls.filter {
            $0.args.first == "/mock/devx" && $0.args.contains("api-work")
        }
        XCTAssertEqual(worktreeBranchCall.last?.args, ["/mock/devx", "branches", "api-work", "--json"])
    }

    func testFetchActionRunsDevxWithFetchAndInvalidatesCache() async throws {
        let runner = MockBranchRunner(handler: branchFixtureHandler())
        let host = MockBranchHost()
        let core = makeBranchCore(runner: runner)

        let items = await core.search(kind: .branches, query: "")
        let fetch = try XCTUnwrap(items.first { $0.id == "ghb:fetch" })
        let action = try XCTUnwrap(fetch.actions.first)
        XCTAssertEqual(action.id, "fetch")
        XCTAssertEqual(action.value?.objectValue?["project"]?.stringValue, "")
        XCTAssertEqual(action.value?.objectValue?["dir"]?.stringValue, "/tmp/repo")

        _ = try await core.invoke(actionID: action.id, actionValue: action.value, itemTitle: fetch.title, host: host)

        let fetchCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.contains("--fetch") }
        XCTAssertEqual(fetchCalls.count, 1)
        XCTAssertEqual(fetchCalls.first?.args, ["/mock/devx", "branches", "--fetch", "--json"])
        XCTAssertEqual(fetchCalls.first?.cwd, "/tmp/repo")
        let notifications = await host.notifications
        XCTAssertEqual(notifications, ["Fetched origin"])

        _ = await core.search(kind: .branches, query: "")
        let branchCalls = await runner.calls {
            $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" && !$0.args.contains("--fetch")
        }
        XCTAssertEqual(branchCalls.count, 2, "fetch invalidates the branch cache")
    }

    func testFetchActionReportsFailureClearly() async throws {
        let runner = MockBranchRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" {
                return branchOK(branchProjectList)
            }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" {
                if args.contains("--fetch") {
                    return branchFail("Error: repository /tmp/repo has no 'origin' remote to fetch\n")
                }
                return branchOK(repoBranchJSON)
            }
            if args.first == "git" { return branchOK("git@github.com:owner/repo.git\n") }
            return branchFail("unexpected \(args)")
        })
        let host = MockBranchHost()
        let core = makeBranchCore(runner: runner)

        let items = await core.search(kind: .branches, query: "")
        let fetch = try XCTUnwrap(items.first { $0.id == "ghb:fetch" })
        let action = try XCTUnwrap(fetch.actions.first)
        _ = try await core.invoke(actionID: action.id, actionValue: action.value, itemTitle: fetch.title, host: host)

        let notifications = await host.notifications
        XCTAssertEqual(notifications.count, 1)
        XCTAssertTrue(notifications[0].hasPrefix("Fetch failed: "))
        XCTAssertTrue(notifications[0].contains("no 'origin' remote"))
    }

    func testCheckoutLocalOriginOnlyAndFailure() async throws {
        let runner = MockBranchRunner(handler: branchFixtureHandler())
        let host = MockBranchHost()
        let core = makeBranchCore(runner: runner)

        let items = await core.search(kind: .branches, query: "")
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let localAction = try XCTUnwrap(local.actions.first { $0.id == "checkout" })
        _ = try await core.invoke(actionID: localAction.id, actionValue: localAction.value, itemTitle: local.title, host: host)

        var checkoutCalls = await runner.calls { $0.args.first == "git" && $0.args.contains("checkout") }
        XCTAssertEqual(checkoutCalls.last?.args, ["git", "checkout", "feature/x"])
        XCTAssertEqual(checkoutCalls.last?.cwd, "/tmp/repo")
        var notifications = await host.notifications
        XCTAssertEqual(notifications.last, "Checked out feature/x")

        let originOnly = try XCTUnwrap(items.first { $0.id == "ghb:origin:release" })
        let originAction = try XCTUnwrap(originOnly.actions.first { $0.id == "checkout" })
        _ = try await core.invoke(actionID: originAction.id, actionValue: originAction.value, itemTitle: originOnly.title, host: host)

        checkoutCalls = await runner.calls { $0.args.first == "git" && $0.args.contains("checkout") }
        XCTAssertEqual(checkoutCalls.last?.args, ["git", "checkout", "-b", "release", "--track", "origin/release"])
        XCTAssertEqual(checkoutCalls.last?.cwd, "/tmp/repo")
        notifications = await host.notifications
        XCTAssertEqual(notifications.last, "Checked out release tracking origin/release")

        let originLocal = try XCTUnwrap(items.first { $0.id == "ghb:origin:main" })
        let localBranchAction = try XCTUnwrap(originLocal.actions.first { $0.id == "checkout" })
        _ = try await core.invoke(actionID: localBranchAction.id, actionValue: localBranchAction.value, itemTitle: originLocal.title, host: host)
        checkoutCalls = await runner.calls { $0.args.first == "git" && $0.args.contains("checkout") }
        XCTAssertEqual(checkoutCalls.last?.args, ["git", "checkout", "main"])

        // Checkout invalidated the cache.
        _ = await core.search(kind: .branches, query: "")
        let branchCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(branchCalls.count, 2)

        // A failed checkout reports git's first error line and does not crash.
        let failingRunner = MockBranchRunner(handler: branchFixtureHandler(
            gitStatus: 1,
            gitStderr: "error: Your local changes would be overwritten\nUse git stash\n"
        ))
        let failingHost = MockBranchHost()
        let failingCore = makeBranchCore(runner: failingRunner)
        let failedItems = await failingCore.search(kind: .branches, query: "")
        let failed = try XCTUnwrap(failedItems.first { $0.id == "ghb:local:feature/x" })
        let failedAction = try XCTUnwrap(failed.actions.first { $0.id == "checkout" })
        _ = try await failingCore.invoke(actionID: failedAction.id, actionValue: failedAction.value, itemTitle: failed.title, host: failingHost)
        let failedNotifications = await failingHost.notifications
        XCTAssertEqual(failedNotifications.last, "Checkout failed: error: Your local changes would be overwritten")
    }

    func testWorktreePromptDefaultsToSanitizedBranchAndRunsDevx() async throws {
        XCTAssertEqual(GitHubCore.sanitizedWorktreeName("feature/login"), "feature-login")
        XCTAssertEqual(GitHubCore.sanitizedWorktreeName("release/2.1 beta"), "release-2.1-beta")
        XCTAssertEqual(GitHubCore.sanitizedWorktreeName("///"), "worktree")

        let runner = MockBranchRunner(handler: branchFixtureHandler())
        let host = MockBranchHost(promptResponses: [""])
        let core = makeBranchCore(runner: runner)

        let items = await core.search(kind: .branches, query: "")
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let action = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        _ = try await core.invoke(actionID: action.id, actionValue: action.value, itemTitle: local.title, host: host)

        let prompts = await host.prompts
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.kind, "text")
        XCTAssertEqual(prompts.first?.title, "Worktree name for feature/x")
        XCTAssertEqual(prompts.first?.placeholder, "feature-x")

        let worktreeCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.contains("worktree") }
        XCTAssertEqual(worktreeCalls.count, 1)
        XCTAssertEqual(
            worktreeCalls.first?.args,
            [
                "/mock/devx", "worktree", "create", "repo", "feature/x", "--existing", "--name",
                "feature-x",
            ]
        )
        XCTAssertTrue(worktreeCalls.first?.args.contains("--existing") == true)
        XCTAssertEqual(worktreeCalls.first?.cwd, "/tmp/repo")
        let notifications = await host.notifications
        XCTAssertEqual(notifications, ["Worktree feature-x created"])

        // Worktree creation invalidates both the project list and branch listings.
        _ = await core.search(kind: .branches, query: "")
        let projectCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "project" }
        let branchCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(projectCalls.count, 2)
        XCTAssertEqual(branchCalls.count, 2)
    }

    func testWorktreeCustomNameCancelInvalidAndFailure() async throws {
        // Custom name.
        let runner = MockBranchRunner(handler: branchFixtureHandler())
        let host = MockBranchHost(promptResponses: ["my-wt"])
        let core = makeBranchCore(runner: runner)
        let items = await core.search(kind: .branches, query: "")
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let action = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        _ = try await core.invoke(actionID: action.id, actionValue: action.value, itemTitle: local.title, host: host)
        var worktreeCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.contains("worktree") }
        XCTAssertEqual(
            worktreeCalls.first?.args,
            ["/mock/devx", "worktree", "create", "repo", "feature/x", "--existing", "--name", "my-wt"]
        )
        XCTAssertEqual(worktreeCalls.first?.args.last, "my-wt")

        // Cancelled prompt does nothing.
        let cancelRunner = MockBranchRunner(handler: branchFixtureHandler())
        let cancelHost = MockBranchHost(promptResponses: [nil])
        let cancelCore = makeBranchCore(runner: cancelRunner)
        let cancelItems = await cancelCore.search(kind: .branches, query: "")
        let cancelLocal = try XCTUnwrap(cancelItems.first { $0.id == "ghb:local:feature/x" })
        let cancelAction = try XCTUnwrap(cancelLocal.actions.first { $0.id == "create-worktree" })
        _ = try await cancelCore.invoke(actionID: cancelAction.id, actionValue: cancelAction.value, itemTitle: cancelLocal.title, host: cancelHost)
        let cancelCalls = await cancelRunner.calls { $0.args.contains("worktree") }
        XCTAssertTrue(cancelCalls.isEmpty)

        // Invalid name is rejected before devx runs.
        let invalidRunner = MockBranchRunner(handler: branchFixtureHandler())
        let invalidHost = MockBranchHost(promptResponses: ["bad/name"])
        let invalidCore = makeBranchCore(runner: invalidRunner)
        let invalidItems = await invalidCore.search(kind: .branches, query: "")
        let invalidLocal = try XCTUnwrap(invalidItems.first { $0.id == "ghb:local:feature/x" })
        let invalidAction = try XCTUnwrap(invalidLocal.actions.first { $0.id == "create-worktree" })
        _ = try await invalidCore.invoke(actionID: invalidAction.id, actionValue: invalidAction.value, itemTitle: invalidLocal.title, host: invalidHost)
        let invalidCalls = await invalidRunner.calls { $0.args.contains("worktree") }
        XCTAssertTrue(invalidCalls.isEmpty)
        let invalidNotifications = await invalidHost.notifications
        XCTAssertEqual(invalidNotifications.last, "Use a single worktree name without / or ..")

        // devx failure is reported, not swallowed.
        let failRunner = MockBranchRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" { return branchOK(branchProjectList) }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" { return branchOK(repoBranchJSON) }
            if args.first == "git" { return branchOK("git@github.com:owner/repo.git\n") }
            if args.first == "/mock/devx", args.contains("worktree") {
                return branchFail("Error: a project named 'x' is already registered\n")
            }
            return branchFail("unexpected \(args)")
        })
        let failHost = MockBranchHost(promptResponses: ["x"])
        let failCore = makeBranchCore(runner: failRunner)
        let failItems = await failCore.search(kind: .branches, query: "")
        let failLocal = try XCTUnwrap(failItems.first { $0.id == "ghb:local:feature/x" })
        let failAction = try XCTUnwrap(failLocal.actions.first { $0.id == "create-worktree" })
        _ = try await failCore.invoke(actionID: failAction.id, actionValue: failAction.value, itemTitle: failLocal.title, host: failHost)
        worktreeCalls = await failRunner.calls { $0.args.contains("worktree") }
        XCTAssertEqual(worktreeCalls.count, 1)
        let failNotifications = await failHost.notifications
        XCTAssertEqual(failNotifications.last, "Worktree failed: Error: a project named 'x' is already registered")
    }

    func testWorktreeRequiresRegisteredProject() async throws {
        let runner = MockBranchRunner(handler: branchFixtureHandler(projects: ""))
        let host = MockBranchHost(promptResponses: ["my-wt"])
        let core = makeBranchCore(runner: runner)
        let items = await core.search(kind: .branches, query: "")
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let action = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        XCTAssertNil(action.value?.objectValue?["project"])
        _ = try await core.invoke(actionID: action.id, actionValue: action.value, itemTitle: local.title, host: host)
        let worktreeCalls = await runner.calls { $0.args.contains("worktree") }
        XCTAssertTrue(worktreeCalls.isEmpty)
        let notifications = await host.notifications
        XCTAssertEqual(notifications.last, "Repository is not a registered devx project")
    }

    func testOpenOnGitHubURLAndMissingOrigin() async throws {
        XCTAssertEqual(
            GitHubCore.branchWebURL(slug: "owner/repo", branch: "feature/x"),
            "https://github.com/owner/repo/tree/feature/x"
        )
        XCTAssertEqual(
            GitHubCore.branchWebURL(slug: "owner/repo", branch: "fix#1"),
            "https://github.com/owner/repo/tree/fix%231"
        )

        // Missing origin still lists branches; the action reports the error.
        let runner = MockBranchRunner(handler: branchFixtureHandler(remoteURL: nil))
        let host = MockBranchHost()
        let core = makeBranchCore(runner: runner)
        let items = await core.search(kind: .branches, query: "")
        XCTAssertEqual(items.map(\.title), ["Fetch origin", "feature/x", "main", "main", "release"])
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let open = try XCTUnwrap(local.actions.first { $0.id == "open-github" })
        XCTAssertNil(open.value?.objectValue?["url"])
        XCTAssertEqual(open.value?.objectValue?["error"]?.stringValue, "No GitHub origin remote for this repository")
        _ = try await core.invoke(actionID: open.id, actionValue: open.value, itemTitle: local.title, host: host)
        let notifications = await host.notifications
        XCTAssertEqual(notifications, ["No GitHub origin remote for this repository"])
    }

    func testMissingDevxAndNonRepositoryErrors() async throws {
        // Missing devx: setup row with the install trouble, no commands run.
        let missingRunner = MockBranchRunner(handler: branchFixtureHandler())
        let missingCore = makeBranchCore(runner: missingRunner, devxPath: nil)
        let missingItems = await missingCore.search(kind: .branches, query: "")
        XCTAssertEqual(missingItems.count, 1)
        XCTAssertEqual(missingItems.first?.id, "ghb-missing")
        XCTAssertEqual(missingItems.first?.title, "devx not installed")
        XCTAssertEqual(missingItems.first?.trouble?.settingsAnchor, "providers-missing-tools")
        XCTAssertEqual(missingItems.first?.trouble?.detail, "brew install Myleshen/tap/devx")
        let missingCalls = await missingRunner.calls()
        XCTAssertTrue(missingCalls.isEmpty)

        // Not inside a git repository: listed project names are offered.
        let noRepoRunner = MockBranchRunner(handler: branchFixtureHandler(
            branchesStatus: 1,
            branchesStderr: "Error: . is not inside a Git repository\n"
        ))
        let noRepoCore = makeBranchCore(runner: noRepoRunner)
        let noRepoItems = await noRepoCore.search(kind: .branches, query: "")
        XCTAssertEqual(noRepoItems.count, 1)
        XCTAssertEqual(noRepoItems.first?.id, "ghb-no-repo")
        XCTAssertEqual(noRepoItems.first?.title, "Not inside a Git repository")
        XCTAssertTrue(noRepoItems.first?.subtitle?.contains("/ghb <project>") == true)
        XCTAssertTrue(noRepoItems.first?.subtitle?.contains("repo, api") == true)

        // No registered projects: instruction only.
        let emptyProjectsRunner = MockBranchRunner(handler: branchFixtureHandler(
            projects: "",
            branchesStatus: 1,
            branchesStderr: "Error: /tmp is not inside a Git repository\n"
        ))
        let emptyProjectsCore = makeBranchCore(runner: emptyProjectsRunner)
        let emptyItems = await emptyProjectsCore.search(kind: .branches, query: "")
        XCTAssertTrue(emptyItems.first?.subtitle?.contains("Run /ghb inside a Git repository") == true)
    }

    func testMalformedOutputOldDevxAndRunnerFailureBecomeInfoRows() async throws {
        // Malformed JSON.
        let malformedRunner = MockBranchRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" { return branchOK("") }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" { return branchOK("{\"repository\":\"/tmp/repo\"}") }
            return branchFail("unexpected \(args)")
        })
        let malformedCore = makeBranchCore(runner: malformedRunner)
        let malformed = await malformedCore.search(kind: .branches, query: "")
        XCTAssertEqual(malformed.count, 1)
        XCTAssertEqual(malformed.first?.id, "ghb-error")
        XCTAssertEqual(malformed.first?.subtitle, "Unexpected devx output")

        // Installed devx predates the branches subcommand.
        let oldRunner = MockBranchRunner(handler: branchFixtureHandler(
            branchesStatus: 2,
            branchesStderr: "error: unrecognized subcommand 'branches'\n"
        ))
        let oldCore = makeBranchCore(runner: oldRunner)
        let old = await oldCore.search(kind: .branches, query: "")
        XCTAssertEqual(old.count, 1)
        XCTAssertEqual(old.first?.title, "Update devx for branch listing")

        // Runner throws (e.g. spawn failed).
        let throwingRunner = MockBranchRunner(handler: { _, _, _ in
            throw ProviderError.failed("spawn exploded")
        })
        let throwingCore = makeBranchCore(runner: throwingRunner)
        let thrown = await throwingCore.search(kind: .branches, query: "")
        XCTAssertEqual(thrown.count, 1)
        XCTAssertEqual(thrown.first?.id, "ghb-error")
        XCTAssertTrue(thrown.first?.subtitle?.contains("spawn exploded") == true)

        // Explicit unknown project keeps devx's message.
        let unknownRunner = MockBranchRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" { return branchOK("api\t/tmp/api\tapi\n") }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" {
                return branchFail("Error: no project named 'nope' is registered\n")
            }
            return branchFail("unexpected \(args)")
        })
        let unknownCore = makeBranchCore(runner: unknownRunner)
        let unknown = await unknownCore.search(kind: .branches, query: "nope")
        XCTAssertEqual(unknown.first?.title, "No matching devx project")
        XCTAssertTrue(unknown.first?.subtitle?.contains("no project named 'nope'") == true)
    }
}
