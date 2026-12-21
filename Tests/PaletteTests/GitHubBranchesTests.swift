import Foundation
import XCTest
import PaletteCore
import PalettePlatform
@testable import PaletteProviders

private actor MockBridge: HostBridge {
    struct PromptCall: Sendable, Equatable {
        var kind: PromptKind
        var title: String
        var placeholder: String?
    }

    private var responses: [String?]
    private(set) var prompts: [PromptCall] = []
    private(set) var notifications: [String] = []
    private(set) var copied: [String] = []

    init(promptResponses: [String?] = []) {
        self.responses = promptResponses
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        prompts.append(PromptCall(kind: kind, title: title, placeholder: placeholder))
        guard !responses.isEmpty else { return nil }
        return responses.removeFirst()
    }

    func notify(_ message: String) async {
        notifications.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        copied.append(text)
    }

    func snapshotNotifications() -> [String] { notifications }
    func snapshotPrompts() -> [PromptCall] { prompts }
    func snapshotCopied() -> [String] { copied }
}

private actor MockRunner {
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

private func okResult(_ stdout: String = "") -> ProcessResult {
    ProcessResult(status: 0, stdout: Data(stdout.utf8), stderr: Data())
}

private func failResult(_ stderr: String, status: Int32 = 1) -> ProcessResult {
    ProcessResult(status: status, stdout: Data(), stderr: Data(stderr.utf8))
}

private let repoJSON = #"{"repository":"/tmp/repo","current":"main","local":["main","feature/x"],"origin":["main","release"]}"#
private let apiJSON = #"{"repository":"/tmp/api","current":"main","local":["main"],"origin":["main","api-work"]}"#
private let projectList = "repo\t/tmp/repo\trepo\napi\t/tmp/api\tapi\n"

private func fixtureHandler(
    listing: String = repoJSON,
    projects: String = projectList,
    remoteURL: String? = "git@github.com:owner/repo.git",
    branchesStatus: Int32 = 0,
    branchesStderr: String = "",
    gitStatus: Int32 = 0,
    gitStderr: String = ""
) -> @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult {
    { args, _, _ in
        if args.first == "/mock/devx" {
            if args.count > 1, args[1] == "project" {
                return okResult(projects)
            }
            if args.count > 1, args[1] == "branches" {
                if branchesStatus != 0 { return failResult(branchesStderr, status: branchesStatus) }
                if args.contains("--fetch") { return okResult(listing) }
                if args.contains("api") { return okResult(apiJSON) }
                return okResult(listing)
            }
            if args.count > 1, args[1] == "worktree" {
                return okResult("Created\n")
            }
            return failResult("unexpected devx args \(args)")
        }
        if args.first == "git" {
            if args.contains("remote") {
                if let remoteURL { return okResult(remoteURL + "\n") }
                return failResult("fatal: No such remote 'origin'\n", status: 2)
            }
            if args.contains("checkout") {
                if gitStatus != 0 { return failResult(gitStderr, status: gitStatus) }
                return okResult()
            }
        }
        return failResult("unexpected command \(args)")
    }
}

private func makeProvider(
    runner: MockRunner,
    bridge: MockBridge,
    devxPath: String? = "/mock/devx"
) async -> GitHubProvider {
    let launcher = await MainActor.run { LauncherService() }
    return GitHubProvider(
        kind: .branches,
        launcher: launcher,
        bridge: bridge,
        devxPath: { devxPath },
        run: { try await runner.run($0, $1, $2) }
    )
}

final class GitHubBranchesTests: XCTestCase {
    func testBranchListingJSONParsing() throws {
        let listing = try XCTUnwrap(GitHubProvider.parseBranchListing(repoJSON))
        XCTAssertEqual(listing.repository, "/tmp/repo")
        XCTAssertEqual(listing.current, "main")
        XCTAssertEqual(listing.local, ["feature/x", "main"])
        XCTAssertEqual(listing.origin, ["main", "release"])

        let detached = try XCTUnwrap(GitHubProvider.parseBranchListing(
            #"{"repository":"/tmp/r","current":null,"local":[],"origin":[]}"#
        ))
        XCTAssertNil(detached.current)
        XCTAssertEqual(detached.local, [])
        XCTAssertEqual(detached.origin, [])

        // origin/HEAD is excluded by devx; the parser also refuses a stray HEAD.
        let head = try XCTUnwrap(GitHubProvider.parseBranchListing(
            #"{"repository":"/tmp/r","current":"main","local":["main"],"origin":["HEAD","main"]}"#
        ))
        XCTAssertEqual(head.origin, ["main"])

        XCTAssertNil(GitHubProvider.parseBranchListing("not json"))
        XCTAssertNil(GitHubProvider.parseBranchListing("[]"))
        XCTAssertNil(GitHubProvider.parseBranchListing(#"{"current":null,"local":[],"origin":[]}"#))
        XCTAssertNil(GitHubProvider.parseBranchListing(#"{"repository":"","current":null,"local":[],"origin":[]}"#))
        XCTAssertNil(GitHubProvider.parseBranchListing(#"{"repository":"/tmp/r","current":1,"local":[],"origin":[]}"#))
        XCTAssertNil(GitHubProvider.parseBranchListing(#"{"repository":"/tmp/r","local":[],"origin":[]}"#))
        XCTAssertNil(GitHubProvider.parseBranchListing(#"{"repository":"/tmp/r","current":null,"local":["main",2],"origin":[]}"#))
        XCTAssertNil(GitHubProvider.parseBranchListing(#"{"repository":"/tmp/r","current":null,"local":[],"origin":"main"}"#))
    }

    func testDevxProjectListParsingAndTargetQuery() {
        let entries = ProjectProvider.parseDevxProjectList(
            "api\t/tmp/api\tapi\n\n-feat\t/tmp/api/.worktrees/feat\tapi\nsolo\n"
        )
        XCTAssertEqual(entries, [
            ProjectProvider.DevxProject(name: "api", path: "/tmp/api", primary: "api"),
            ProjectProvider.DevxProject(name: "feat", path: "/tmp/api/.worktrees/feat", primary: "api"),
            ProjectProvider.DevxProject(name: "solo", path: "", primary: "solo"),
        ])

        let projects = entries + [ProjectProvider.DevxProject(name: "My App", path: "/tmp/my app", primary: "My App")]
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "api", projects: projects),
            GitHubBranchesTarget(project: "api", filter: "")
        )
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "api feat", projects: projects),
            GitHubBranchesTarget(project: "api", filter: "feat")
        )
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "  api   feat  ", projects: projects),
            GitHubBranchesTarget(project: "api", filter: "feat")
        )
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "My App fix", projects: projects),
            GitHubBranchesTarget(project: "My App", filter: "fix")
        )
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "feature/x", projects: projects),
            GitHubBranchesTarget(project: nil, filter: "feature/x")
        )
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "apix", projects: projects),
            GitHubBranchesTarget(project: nil, filter: "apix")
        )
        XCTAssertEqual(
            GitHubProvider.branchesTarget(query: "", projects: projects),
            GitHubBranchesTarget(project: nil, filter: "")
        )
    }

    func testDescriptorAndProviderRequirements() async {
        let provider = await makeProvider(runner: MockRunner(handler: fixtureHandler()), bridge: MockBridge())
        XCTAssertEqual(provider.descriptor.id, "ghb")
        XCTAssertEqual(provider.descriptor.trigger, "ghb")
        XCTAssertEqual(provider.descriptor.name, "GitHub Branches")
        XCTAssertEqual(provider.descriptor.shortName, "Branches")
        XCTAssertEqual(provider.descriptor.icon, "symbol:arrow.triangle.branch")
        XCTAssertEqual(provider.descriptor.group, ProviderGroup(id: "github", name: "GitHub", order: 10))
        XCTAssertTrue(provider.descriptor.keywords.contains("checkout"))
        XCTAssertTrue(provider.descriptor.keywords.contains("worktree"))
        XCTAssertTrue(provider.descriptor.keywords.contains("ghb"))
        XCTAssertEqual(ProviderRequirements.requirements(forProviderID: "ghb").map(\.tool), ["devx", "git"])
    }

    func testSearchGroupsBranchesMarksCurrentAndBuildsActions() async throws {
        let runner = MockRunner(handler: fixtureHandler())
        let provider = await makeProvider(runner: runner, bridge: MockBridge())

        let items = try await provider.search(SearchRequest(text: ""))

        let titles = items.map(\.title)
        XCTAssertEqual(titles, ["Fetch origin", "feature/x", "main", "main", "release"])
        XCTAssertEqual(items.map(\.group), ["Repository", "Local", "Local", "Origin", "Origin"])
        XCTAssertEqual(items.first?.subtitle, "Fetch and prune from origin")

        let current = try XCTUnwrap(items.first { $0.id == "ghb:local:main" })
        XCTAssertEqual(current.badge, "CURRENT")
        let otherLocal = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        XCTAssertNil(otherLocal.badge)

        let checkout = try XCTUnwrap(otherLocal.actions.first { $0.id == "checkout" })
        XCTAssertEqual(checkout.value.object?["branch"], "feature/x")
        XCTAssertEqual(checkout.value.object?["dir"], "/tmp/repo")
        XCTAssertEqual(checkout.value.object?["originOnly"], "false")

        let worktree = try XCTUnwrap(otherLocal.actions.first { $0.id == "create-worktree" })
        XCTAssertEqual(worktree.title, "Create devx worktree")
        XCTAssertEqual(worktree.value.object?["project"], "repo")
        XCTAssertEqual(worktree.value.object?["branch"], "feature/x")

        let copy = try XCTUnwrap(otherLocal.actions.first { $0.id == "copy-branch" })
        XCTAssertEqual(copy.kind, .copyText)
        XCTAssertEqual(copy.value.text, "feature/x")

        let open = try XCTUnwrap(otherLocal.actions.first { $0.id == "open-github" })
        XCTAssertEqual(open.value.object?["url"], "https://github.com/owner/repo/tree/feature/x")

        let originOnly = try XCTUnwrap(items.first { $0.id == "ghb:origin:release" })
        let track = try XCTUnwrap(originOnly.actions.first { $0.id == "checkout" })
        XCTAssertEqual(track.value.object?["originOnly"], "true")
        let originAlsoLocal = try XCTUnwrap(items.first { $0.id == "ghb:origin:main" })
        let plain = try XCTUnwrap(originAlsoLocal.actions.first { $0.id == "checkout" })
        XCTAssertEqual(plain.value.object?["originOnly"], "false")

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
        let runner = MockRunner(handler: fixtureHandler())
        let provider = await makeProvider(runner: runner, bridge: MockBridge())

        let filteredLocal = try await provider.search(SearchRequest(text: "feat"))
        XCTAssertEqual(filteredLocal.map(\.title), ["Fetch origin", "feature/x"])
        XCTAssertEqual(filteredLocal.map(\.group), ["Repository", "Local"])

        let filteredOrigin = try await provider.search(SearchRequest(text: "rel"))
        XCTAssertEqual(filteredOrigin.map(\.title), ["Fetch origin", "release"])
        XCTAssertEqual(filteredOrigin.map(\.group), ["Repository", "Origin"])

        let noMatch = try await provider.search(SearchRequest(text: "zzz"))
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
        let runner = MockRunner(handler: fixtureHandler(listing: apiJSON, projects: projects))
        let provider = await makeProvider(runner: runner, bridge: MockBridge())

        let items = try await provider.search(SearchRequest(text: "api api"))
        XCTAssertEqual(items.map(\.title), ["Fetch origin", "api-work"])
        XCTAssertEqual(items.map(\.group), ["Repository", "Origin"])

        let calls = await runner.calls()
        let branchCalls = calls.filter { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(branchCalls.first?.args, ["/mock/devx", "branches", "api", "--json"])

        let origin = try XCTUnwrap(items.first { $0.id == "ghb:origin:api-work" })
        let worktree = try XCTUnwrap(origin.actions.first { $0.id == "create-worktree" })
        XCTAssertEqual(worktree.value.object?["project"], "api")
        XCTAssertEqual(worktree.value.object?["branch"], "api-work")

        // A registered worktree name resolves to its primary project for worktree create.
        let worktreeProvider = await makeProvider(runner: runner, bridge: MockBridge())
        _ = try await worktreeProvider.search(SearchRequest(text: "api-work"))
        let secondCalls = await runner.calls()
        let worktreeBranchCall = secondCalls.filter {
            $0.args.first == "/mock/devx" && $0.args.contains("api-work")
        }
        XCTAssertEqual(worktreeBranchCall.last?.args, ["/mock/devx", "branches", "api-work", "--json"])
    }

    func testFetchActionRunsDevxWithFetchAndInvalidatesCache() async throws {
        let runner = MockRunner(handler: fixtureHandler())
        let bridge = MockBridge()
        let provider = await makeProvider(runner: runner, bridge: bridge)

        let items = try await provider.search(SearchRequest(text: ""))
        let fetch = try XCTUnwrap(items.first { $0.id == "ghb:fetch" })
        let action = try XCTUnwrap(fetch.actions.first)
        XCTAssertEqual(action.id, "fetch")
        XCTAssertEqual(action.value.object?["project"], "")
        XCTAssertEqual(action.value.object?["dir"], "/tmp/repo")

        try await provider.activate(fetch, action: action)

        let fetchCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.contains("--fetch") }
        XCTAssertEqual(fetchCalls.count, 1)
        XCTAssertEqual(fetchCalls.first?.args, ["/mock/devx", "branches", "--fetch", "--json"])
        XCTAssertEqual(fetchCalls.first?.cwd, "/tmp/repo")
        let notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications, ["Fetched origin"])

        _ = try await provider.search(SearchRequest(text: ""))
        let branchCalls = await runner.calls {
            $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" && !$0.args.contains("--fetch")
        }
        XCTAssertEqual(branchCalls.count, 2, "fetch invalidates the branch cache")
    }

    func testFetchActionReportsFailureClearly() async throws {
        let runner = MockRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" {
                return okResult(projectList)
            }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" {
                if args.contains("--fetch") {
                    return failResult("Error: repository /tmp/repo has no 'origin' remote to fetch\n")
                }
                return okResult(repoJSON)
            }
            if args.first == "git" { return okResult("git@github.com:owner/repo.git\n") }
            return failResult("unexpected \(args)")
        })
        let bridge = MockBridge()
        let provider = await makeProvider(runner: runner, bridge: bridge)

        let items = try await provider.search(SearchRequest(text: ""))
        let fetch = try XCTUnwrap(items.first { $0.id == "ghb:fetch" })
        try await provider.activate(fetch, action: try XCTUnwrap(fetch.actions.first))

        let notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications.count, 1)
        XCTAssertTrue(notifications[0].hasPrefix("Fetch failed: "))
        XCTAssertTrue(notifications[0].contains("no 'origin' remote"))
    }

    func testCheckoutLocalOriginOnlyAndFailure() async throws {
        let runner = MockRunner(handler: fixtureHandler())
        let bridge = MockBridge()
        let provider = await makeProvider(runner: runner, bridge: bridge)

        let items = try await provider.search(SearchRequest(text: ""))
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let localAction = try XCTUnwrap(local.actions.first { $0.id == "checkout" })
        try await provider.activate(local, action: localAction)

        var checkoutCalls = await runner.calls { $0.args.first == "git" && $0.args.contains("checkout") }
        XCTAssertEqual(checkoutCalls.last?.args, ["git", "checkout", "feature/x"])
        XCTAssertEqual(checkoutCalls.last?.cwd, "/tmp/repo")
        var notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications.last, "Checked out feature/x")

        let originOnly = try XCTUnwrap(items.first { $0.id == "ghb:origin:release" })
        let originAction = try XCTUnwrap(originOnly.actions.first { $0.id == "checkout" })
        try await provider.activate(originOnly, action: originAction)

        checkoutCalls = await runner.calls { $0.args.first == "git" && $0.args.contains("checkout") }
        XCTAssertEqual(checkoutCalls.last?.args, ["git", "checkout", "-b", "release", "--track", "origin/release"])
        XCTAssertEqual(checkoutCalls.last?.cwd, "/tmp/repo")
        notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications.last, "Checked out release tracking origin/release")

        let originLocal = try XCTUnwrap(items.first { $0.id == "ghb:origin:main" })
        let localBranchAction = try XCTUnwrap(originLocal.actions.first { $0.id == "checkout" })
        try await provider.activate(originLocal, action: localBranchAction)
        checkoutCalls = await runner.calls { $0.args.first == "git" && $0.args.contains("checkout") }
        XCTAssertEqual(checkoutCalls.last?.args, ["git", "checkout", "main"])

        // Checkout invalidated the cache.
        _ = try await provider.search(SearchRequest(text: ""))
        let branchCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(branchCalls.count, 2)

        // A failed checkout reports git's first error line and does not crash.
        let failingRunner = MockRunner(handler: fixtureHandler(
            gitStatus: 1,
            gitStderr: "error: Your local changes would be overwritten\nUse git stash\n"
        ))
        let failingBridge = MockBridge()
        let failingProvider = await makeProvider(runner: failingRunner, bridge: failingBridge)
        let failedItems = try await failingProvider.search(SearchRequest(text: ""))
        let failed = try XCTUnwrap(failedItems.first { $0.id == "ghb:local:feature/x" })
        try await failingProvider.activate(failed, action: try XCTUnwrap(failed.actions.first { $0.id == "checkout" }))
        let failedNotifications = await failingBridge.snapshotNotifications()
        XCTAssertEqual(failedNotifications.last, "Checkout failed: error: Your local changes would be overwritten")
    }

    func testWorktreePromptDefaultsToSanitizedBranchAndRunsDevx() async throws {
        XCTAssertEqual(GitHubProvider.sanitizedWorktreeName("feature/login"), "feature-login")
        XCTAssertEqual(GitHubProvider.sanitizedWorktreeName("release/2.1 beta"), "release-2.1-beta")
        XCTAssertEqual(GitHubProvider.sanitizedWorktreeName("///"), "worktree")

        let runner = MockRunner(handler: fixtureHandler())
        let bridge = MockBridge(promptResponses: [""])
        let provider = await makeProvider(runner: runner, bridge: bridge)

        let items = try await provider.search(SearchRequest(text: ""))
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let action = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        try await provider.activate(local, action: action)

        let prompts = await bridge.snapshotPrompts()
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.kind, .text)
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
        let notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications, ["Worktree feature-x created"])

        // Worktree creation invalidates both the project list and branch listings.
        _ = try await provider.search(SearchRequest(text: ""))
        let projectCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "project" }
        let branchCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.dropFirst().first == "branches" }
        XCTAssertEqual(projectCalls.count, 2)
        XCTAssertEqual(branchCalls.count, 2)
    }

    func testWorktreeCustomNameCancelInvalidAndFailure() async throws {
        // Custom name.
        let runner = MockRunner(handler: fixtureHandler())
        let bridge = MockBridge(promptResponses: ["my-wt"])
        let provider = await makeProvider(runner: runner, bridge: bridge)
        let items = try await provider.search(SearchRequest(text: ""))
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let action = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        try await provider.activate(local, action: action)
        var worktreeCalls = await runner.calls { $0.args.first == "/mock/devx" && $0.args.contains("worktree") }
        XCTAssertEqual(
            worktreeCalls.first?.args,
            ["/mock/devx", "worktree", "create", "repo", "feature/x", "--existing", "--name", "my-wt"]
        )
        XCTAssertEqual(worktreeCalls.first?.args.last, "my-wt")

        // Cancelled prompt does nothing.
        let cancelRunner = MockRunner(handler: fixtureHandler())
        let cancelBridge = MockBridge(promptResponses: [nil])
        let cancelProvider = await makeProvider(runner: cancelRunner, bridge: cancelBridge)
        let cancelItems = try await cancelProvider.search(SearchRequest(text: ""))
        let cancelLocal = try XCTUnwrap(cancelItems.first { $0.id == "ghb:local:feature/x" })
        try await cancelProvider.activate(
            cancelLocal,
            action: try XCTUnwrap(cancelLocal.actions.first { $0.id == "create-worktree" })
        )
        let cancelCalls = await cancelRunner.calls { $0.args.contains("worktree") }
        XCTAssertTrue(cancelCalls.isEmpty)

        // Invalid name is rejected before devx runs.
        let invalidRunner = MockRunner(handler: fixtureHandler())
        let invalidBridge = MockBridge(promptResponses: ["bad/name"])
        let invalidProvider = await makeProvider(runner: invalidRunner, bridge: invalidBridge)
        let invalidItems = try await invalidProvider.search(SearchRequest(text: ""))
        let invalidLocal = try XCTUnwrap(invalidItems.first { $0.id == "ghb:local:feature/x" })
        try await invalidProvider.activate(
            invalidLocal,
            action: try XCTUnwrap(invalidLocal.actions.first { $0.id == "create-worktree" })
        )
        let invalidCalls = await invalidRunner.calls { $0.args.contains("worktree") }
        XCTAssertTrue(invalidCalls.isEmpty)
        let invalidNotifications = await invalidBridge.snapshotNotifications()
        XCTAssertEqual(invalidNotifications.last, "Use a single worktree name without / or ..")

        // devx failure is reported, not swallowed.
        let failRunner = MockRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" { return okResult(projectList) }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" { return okResult(repoJSON) }
            if args.first == "git" { return okResult("git@github.com:owner/repo.git\n") }
            if args.first == "/mock/devx", args.contains("worktree") {
                return failResult("Error: a project named 'x' is already registered\n")
            }
            return failResult("unexpected \(args)")
        })
        let failBridge = MockBridge(promptResponses: ["x"])
        let failProvider = await makeProvider(runner: failRunner, bridge: failBridge)
        let failItems = try await failProvider.search(SearchRequest(text: ""))
        let failLocal = try XCTUnwrap(failItems.first { $0.id == "ghb:local:feature/x" })
        try await failProvider.activate(
            failLocal,
            action: try XCTUnwrap(failLocal.actions.first { $0.id == "create-worktree" })
        )
        worktreeCalls = await failRunner.calls { $0.args.contains("worktree") }
        XCTAssertEqual(worktreeCalls.count, 1)
        let failNotifications = await failBridge.snapshotNotifications()
        XCTAssertEqual(failNotifications.last, "Worktree failed: Error: a project named 'x' is already registered")
    }

    func testWorktreeRequiresRegisteredProject() async throws {
        let runner = MockRunner(handler: fixtureHandler(projects: ""))
        let bridge = MockBridge(promptResponses: ["my-wt"])
        let provider = await makeProvider(runner: runner, bridge: bridge)
        let items = try await provider.search(SearchRequest(text: ""))
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let action = try XCTUnwrap(local.actions.first { $0.id == "create-worktree" })
        XCTAssertNil(action.value.object?["project"])
        try await provider.activate(local, action: action)
        let worktreeCalls = await runner.calls { $0.args.contains("worktree") }
        XCTAssertTrue(worktreeCalls.isEmpty)
        let notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications.last, "Repository is not a registered devx project")
    }

    func testOpenOnGitHubURLAndMissingOrigin() async throws {
        XCTAssertEqual(
            GitHubProvider.branchWebURL(slug: "owner/repo", branch: "feature/x"),
            "https://github.com/owner/repo/tree/feature/x"
        )
        XCTAssertEqual(
            GitHubProvider.branchWebURL(slug: "owner/repo", branch: "fix#1"),
            "https://github.com/owner/repo/tree/fix%231"
        )

        // Missing origin still lists branches; the action reports the error.
        let runner = MockRunner(handler: fixtureHandler(remoteURL: nil))
        let bridge = MockBridge()
        let provider = await makeProvider(runner: runner, bridge: bridge)
        let items = try await provider.search(SearchRequest(text: ""))
        XCTAssertEqual(items.map(\.title), ["Fetch origin", "feature/x", "main", "main", "release"])
        let local = try XCTUnwrap(items.first { $0.id == "ghb:local:feature/x" })
        let open = try XCTUnwrap(local.actions.first { $0.id == "open-github" })
        XCTAssertNil(open.value.object?["url"])
        XCTAssertEqual(open.value.object?["error"], "No GitHub origin remote for this repository")
        try await provider.activate(local, action: open)
        let notifications = await bridge.snapshotNotifications()
        XCTAssertEqual(notifications, ["No GitHub origin remote for this repository"])
    }

    func testMissingDevxAndNonRepositoryErrors() async throws {
        // Missing devx: setup row with the install trouble, no commands run.
        let missingRunner = MockRunner(handler: fixtureHandler())
        let missingProvider = await makeProvider(runner: missingRunner, bridge: MockBridge(), devxPath: nil)
        let missingItems = try await missingProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(missingItems.count, 1)
        XCTAssertEqual(missingItems.first?.id, "ghb-missing")
        XCTAssertEqual(missingItems.first?.title, "devx not installed")
        XCTAssertEqual(missingItems.first?.trouble?.settingsAnchor, "providers-missing-tools")
        XCTAssertEqual(missingItems.first?.trouble?.detail, "brew install Myleshen/tap/devx")
        let missingCalls = await missingRunner.calls()
        XCTAssertTrue(missingCalls.isEmpty)

        // Not inside a git repository: listed project names are offered.
        let noRepoRunner = MockRunner(handler: fixtureHandler(
            branchesStatus: 1,
            branchesStderr: "Error: . is not inside a Git repository\n"
        ))
        let noRepoProvider = await makeProvider(runner: noRepoRunner, bridge: MockBridge())
        let noRepoItems = try await noRepoProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(noRepoItems.count, 1)
        XCTAssertEqual(noRepoItems.first?.id, "ghb-no-repo")
        XCTAssertEqual(noRepoItems.first?.title, "Not inside a Git repository")
        XCTAssertTrue(noRepoItems.first?.subtitle?.contains("/ghb <project>") == true)
        XCTAssertTrue(noRepoItems.first?.subtitle?.contains("repo, api") == true)

        // No registered projects: instruction only.
        let emptyProjectsRunner = MockRunner(handler: fixtureHandler(
            projects: "",
            branchesStatus: 1,
            branchesStderr: "Error: /tmp is not inside a Git repository\n"
        ))
        let emptyProjectsProvider = await makeProvider(runner: emptyProjectsRunner, bridge: MockBridge())
        let emptyItems = try await emptyProjectsProvider.search(SearchRequest(text: ""))
        XCTAssertTrue(emptyItems.first?.subtitle?.contains("Run /ghb inside a Git repository") == true)
    }

    func testMalformedOutputOldDevxAndRunnerFailureBecomeInfoRows() async throws {
        // Malformed JSON.
        let malformedRunner = MockRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" { return okResult("") }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" { return okResult("{\"repository\":\"/tmp/repo\"}") }
            return failResult("unexpected \(args)")
        })
        let malformedProvider = await makeProvider(runner: malformedRunner, bridge: MockBridge())
        let malformed = try await malformedProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(malformed.count, 1)
        XCTAssertEqual(malformed.first?.id, "ghb-error")
        XCTAssertEqual(malformed.first?.subtitle, "Unexpected devx output")

        // Installed devx predates the branches subcommand.
        let oldRunner = MockRunner(handler: fixtureHandler(
            branchesStatus: 2,
            branchesStderr: "error: unrecognized subcommand 'branches'\n"
        ))
        let oldProvider = await makeProvider(runner: oldRunner, bridge: MockBridge())
        let old = try await oldProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(old.count, 1)
        XCTAssertEqual(old.first?.title, "Update devx for branch listing")

        // Runner throws (e.g. spawn failed).
        let throwingRunner = MockRunner(handler: { _, _, _ in
            throw ProviderError.failed("spawn exploded")
        })
        let throwingProvider = await makeProvider(runner: throwingRunner, bridge: MockBridge())
        let thrown = try await throwingProvider.search(SearchRequest(text: ""))
        XCTAssertEqual(thrown.count, 1)
        XCTAssertEqual(thrown.first?.id, "ghb-error")
        XCTAssertTrue(thrown.first?.subtitle?.contains("spawn exploded") == true)

        // Explicit unknown project keeps devx's message.
        let unknownRunner = MockRunner(handler: { args, _, _ in
            if args.first == "/mock/devx", args.dropFirst().first == "project" { return okResult("api\t/tmp/api\tapi\n") }
            if args.first == "/mock/devx", args.dropFirst().first == "branches" {
                return failResult("Error: no project named 'nope' is registered\n")
            }
            return failResult("unexpected \(args)")
        })
        let unknownProvider = await makeProvider(runner: unknownRunner, bridge: MockBridge())
        let unknown = try await unknownProvider.search(SearchRequest(text: "nope"))
        XCTAssertEqual(unknown.first?.title, "No matching devx project")
        XCTAssertTrue(unknown.first?.subtitle?.contains("no project named 'nope'") == true)
    }
}
