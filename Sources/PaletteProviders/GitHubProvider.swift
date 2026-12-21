import AppKit
import Foundation
import PaletteCore
import PalettePlatform

/// An `owner/repo` query, used to look at a repository that is not the cwd.
public enum GitHubRepoRef {
    public static func slug(from text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(
            of: "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$",
            options: .regularExpression
        ) != nil else { return nil }
        return value
    }

    public static func name(from slug: String) -> String {
        slug.split(separator: "/").last.map(String.init) ?? slug
    }

    public static func cloneURL(for slug: String) -> String {
        "https://github.com/\(slug).git"
    }

    /// Accepts the clone forms git prints, e.g. `git@github.com:owner/repo.git`
    /// and `https://github.com/owner/repo.git`.
    public static func slug(fromRemote remote: String) -> String? {
        var value = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: ":", with: "/")
        if value.hasSuffix(".git") { value.removeLast(4) }
        let parts = value.split(separator: "/")
        guard parts.count >= 2 else { return nil }
        return slug(from: parts.suffix(2).joined(separator: "/"))
    }
}

/// The GitHub family, one provider per trigger so `/ghr` never pays for a
/// `/ghp` lookup.
public enum GitHubKind: String, Sendable, CaseIterable {
    /// Current repo, explicit `owner/repo`, or the account's open PRs.
    case context
    case repos
    case pulls
    case issues
    /// Workflow runs for the current repo or an explicit `owner/repo`.
    case actions
    /// The account's notification inbox.
    case notifications
    /// Local and cached origin branches through `devx`.
    case branches

    public var trigger: String {
        switch self {
        case .context: return "gh"
        case .repos: return "ghr"
        case .pulls: return "ghp"
        case .issues: return "ghi"
        case .actions: return "gha"
        case .notifications: return "ghn"
        case .branches: return "ghb"
        }
    }

    public var name: String {
        switch self {
        case .context: return "GitHub"
        case .repos: return "GitHub Repositories"
        case .pulls: return "GitHub Pull Requests"
        case .issues: return "GitHub Issues"
        case .actions: return "GitHub Actions"
        case .notifications: return "GitHub Notifications"
        case .branches: return "GitHub Branches"
        }
    }

    /// Strip label: the group name already says GitHub.
    public var shortName: String {
        switch self {
        case .context: return "Overview"
        case .repos: return "Repositories"
        case .pulls: return "PRs"
        case .issues: return "Issues"
        case .actions: return "Actions"
        case .notifications: return "Notifications"
        case .branches: return "Branches"
        }
    }

    /// Strip order: the default overview, then the five trigger rows.
    var groupRank: Int {
        switch self {
        case .context: return 0
        case .pulls: return 1
        case .issues: return 2
        case .actions: return 3
        case .notifications: return 4
        case .repos: return 5
        case .branches: return 6
        }
    }

    public var icon: String {
        switch self {
        case .context: return "chevron.left.forwardslash.chevron.right"
        case .repos: return "folder"
        case .pulls: return "arrow.triangle.pull"
        case .issues: return "exclamationmark.circle"
        case .actions: return "play.rectangle"
        case .notifications: return "bell"
        case .branches: return "arrow.triangle.branch"
        }
    }

    /// Kind-specific terms, so `/gha` is findable by "workflow" and `/ghn` by
    /// "inbox" without advertising either from every other kind.
    var keywords: [String] {
        switch self {
        case .actions:
            return ["github", "actions", "workflow", "runs", "ci", trigger]
        case .notifications:
            return ["github", "notifications", "inbox", "unread", trigger]
        case .branches:
            return ["github", "branches", "branch", "checkout", "worktree", "devx", trigger]
        default:
            return ["github", "pr", "pull request", "issue", "review", trigger]
        }
    }

    /// The context provider keeps its historical id so frecency survives.
    var id: String { self == .context ? "github" : trigger }
}

/// Notification subject URLs come back as API URLs; the browser needs the web
/// one. Issues and pull requests share the `/issues/<n>` path, which GitHub
/// redirects to the pull request.
public enum GitHubNotification {
    public static func webURL(subjectType: String?, subjectURL: String?, repository: String?) -> String? {
        guard let repository, !repository.isEmpty else { return nil }
        guard let type = subjectType,
              type == "Issue" || type == "PullRequest",
              let number = trailingNumber(subjectURL) else { return nil }
        return "https://github.com/\(repository)/issues/\(number)"
    }

    /// `.../issues/42` and `.../pulls/42` both end in the number.
    public static func trailingNumber(_ url: String?) -> String? {
        guard let url else { return nil }
        let trimmed = url.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let last = trimmed.split(separator: "/").last,
              !last.isEmpty,
              last.allSatisfy(\.isNumber) else { return nil }
        return String(last)
    }

    /// A failed notification call usually means the token needs the scope, not
    /// that GitHub is down. Match both gh's wording and the HTTP status.
    public static func isScopeError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("scope") || lower.contains("403") || lower.contains("forbidden")
    }
}

/// The exact JSON contract of `devx branches --json`.
struct GitHubBranchesListing: Equatable, Sendable {
    var repository: String
    var current: String?
    var local: [String]
    var origin: [String]
}

/// `/ghb [project] [filter]`, resolved against the registered devx projects.
struct GitHubBranchesTarget: Equatable, Sendable {
    var project: String?
    var filter: String
}

/// Pull requests and issues via the `gh` CLI, split by what the user is
/// looking for: the current repository, their repos, their PRs, or their
/// assigned issues.
public final class GitHubProvider: PaletteProvider, @unchecked Sendable {
    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult
    public typealias DevxResolver = @Sendable () -> String?

    private let kind: GitHubKind
    public let descriptor: ProviderDescriptor

    private struct ErrorLine: Error {
        var message: String
    }

    private struct FailedFetch: Error {
        var items: [PaletteItem]
    }

    private let launcher: LauncherService
    private let bridge: HostBridge
    private let terminalApp: String
    private let terminal: String
    private let run: CommandRunner
    private let devxPathResolver: DevxResolver
    private let cache: StaleCache<[PaletteItem]>

    /// Custom action ids `activate` routes; the host owns the embedded panel.
    static let handledCustomActions: Set<String> = [
        "auth", "clone", "copy-slug", "checkout", "rerun", "cancel", "mark-done", "open",
        "fetch", "create-worktree", "open-github",
    ]
    static let hostHandledCustomActions: Set<String> = ["cmd-run-panel"]

    private struct BranchContext: Sendable {
        var listing: GitHubBranchesListing
        var slug: String?
        var projectName: String?
        var primaryProject: String?
        var at: Date
    }

    /// Branches are cached per target, not per keystroke: the typed text is
    /// only a local filter. `devx project list` changes only when projects or
    /// worktrees change, so it gets a longer life.
    private actor BranchesCache {
        private var projects: (entries: [ProjectProvider.DevxProject], at: Date)?
        private var listings: [String: BranchContext] = [:]
        private let projectTTL: TimeInterval = 60
        private let listingTTL: TimeInterval = 20

        func cachedProjects() -> [ProjectProvider.DevxProject]? {
            guard let projects, Date().timeIntervalSince(projects.at) < projectTTL else { return nil }
            return projects.entries
        }

        func storeProjects(_ entries: [ProjectProvider.DevxProject]) {
            projects = (entries, Date())
        }

        func cachedListing(_ key: String) -> BranchContext? {
            guard let entry = listings[key], Date().timeIntervalSince(entry.at) < listingTTL else { return nil }
            return entry
        }

        func storeListing(_ context: BranchContext, key: String) {
            if listings.count > 40 { listings.removeAll() }
            listings[key] = context
        }

        func invalidateListings() { listings.removeAll() }

        func invalidateAll() {
            listings.removeAll()
            projects = nil
        }
    }
    private let branchesCache = BranchesCache()

    public init(
        kind: GitHubKind = .context,
        launcher: LauncherService,
        bridge: HostBridge,
        terminalApp: String = "kitty",
        terminal: String = "kitty",
        devxPath: @escaping DevxResolver = { ToolLocator.shared.path(for: "devx") },
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.kind = kind
        self.launcher = launcher
        self.bridge = bridge
        self.terminalApp = terminalApp
        self.terminal = terminal
        self.devxPathResolver = devxPath
        self.run = run
        // `gh` is spawned per keystroke otherwise. Results live for 20 s and a
        // stale listing answers immediately while one refresh runs.
        self.cache = StaleCache(ttl: 20, maxEntries: 40, now: now)
        self.descriptor = ProviderDescriptor(
            id: kind.id,
            name: kind.name,
            trigger: kind.trigger,
            isGlobal: false,
            priority: 44 - kind.groupRank,
            icon: "symbol:\(kind.icon)",
            keywords: kind.keywords,
            group: ProviderGroup(id: "github", name: "GitHub", order: 10),
            shortName: kind.shortName
        )
    }

    private var ghPath: String? { ToolLocator.shared.path(for: "gh") }
    private var devxPath: String? { devxPathResolver() }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        if kind == .branches { return await branchesSearch(request) }
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let gh = ghPath else {
            return [infoRow(
                id: "gh-missing",
                title: "GitHub CLI not installed",
                subtitle: "Install with brew install gh, then reload",
                action: nil,
                trouble: ProviderRequirements.requirements(forProviderID: descriptor.id)
                    .first
                    .map(ItemTrouble.missingTool)
            )]
        }

        // The typed text is only a local filter, so keying on it spawned `gh`
        // for every keystroke. A full `owner/repo` changes what is fetched, so
        // it stays part of the key; partial phrases reuse the listing.
        let repo = GitHubRepoRef.slug(from: query) ?? ""
        let key = "\(kind.rawValue)|\(FileManager.default.currentDirectoryPath)|\(repo)"
        do {
            let items = try await cache.value(for: key) { [weak self] in
                guard let self else { throw FailedFetch(items: []) }
                let items = await self.fetchItems(gh, query: query)
                if Self.isFailureRow(items) { throw FailedFetch(items: items) }
                return items
            }
            return locallyFiltered(items, query: query)
        } catch let failure as FailedFetch {
            return locallyFiltered(failure.items, query: query)
        }
    }

    private func fetchItems(_ gh: String, query: String) async -> [PaletteItem] {
        switch kind {
        case .context: return await contextItems(gh, query: query)
        case .repos: return await repositoryItems(gh)
        case .pulls: return await pullRequestItems(gh)
        case .issues: return await issueItems(gh)
        case .actions: return await actionRunItems(gh, query: query)
        case .notifications: return await notificationItems(gh)
        case .branches: return []
        }
    }

    private static func isFailureRow(_ items: [PaletteItem]) -> Bool {
        guard items.count == 1, let id = items.first?.id else { return false }
        return id == "gh-error" || id == "gha-error" || id == "ghn-error"
    }

    /// Filtering happens after the cache so the entry always holds the full
    /// listing. A full `owner/repo` picks the repository rather than filtering
    /// text, and setup/error rows must survive whatever is typed.
    private func locallyFiltered(_ items: [PaletteItem], query: String) -> [PaletteItem] {
        guard !query.isEmpty else { return items }
        if kind == .context || kind == .actions, GitHubRepoRef.slug(from: query) != nil {
            return items
        }
        return items.filter { item in
            guard Self.listingPrefixes.contains(where: { item.id.hasPrefix($0) }) else { return true }
            return Ranking.score(query: query, candidate: "\(item.title) \(item.subtitle ?? "")") != nil
        }
    }

    private static let listingPrefixes = ["pr:", "issue:", "repo:", "run:", "notification:"]

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        if kind == .branches {
            await activateBranches(action)
            return
        }
        guard Self.handledCustomActions.contains(action.id) else { return }
        switch action.id {
        case "auth":
            try await openTerminal("gh auth login", app: terminalApp)
        case "clone":
            guard let slug = action.value.object?["slug"] else { return }
            try await clone(slug)
        case "copy-slug":
            guard let slug = action.value.object?["slug"] else { return }
            await bridge.copyToClipboard(slug, concealed: false, clearAfterMs: nil)
        case "checkout":
            guard let gh = ghPath,
                  let number = action.value.object?["number"] else { return }
            let dir = action.value.object?["dir"]
            let cd = dir.map { "cd \(ProjectProvider.shellQuote($0)) && " } ?? ""
            try await openTerminal("\(cd)\(ProjectProvider.shellQuote(gh)) pr checkout \(number)", app: terminal)
        case "rerun":
            guard let gh = ghPath,
                  let id = action.value.object?["id"],
                  let repo = action.value.object?["repo"] else { return }
            guard await bridge.prompt(
                kind: .confirm,
                title: "Re-run failed jobs for “\(item.title)”?",
                placeholder: "Only the failed jobs run again."
            ) != nil else { return }
            await runGh(gh, ["run", "rerun", id, "--repo", repo, "--failed"], done: "Re-run started")
            await cache.invalidateAll()
        case "cancel":
            guard let gh = ghPath,
                  let id = action.value.object?["id"],
                  let repo = action.value.object?["repo"] else { return }
            guard await bridge.prompt(
                kind: .confirm,
                title: "Cancel “\(item.title)”?",
                placeholder: "The running jobs are stopped."
            ) != nil else { return }
            await runGh(gh, ["run", "cancel", id, "--repo", repo], done: "Run cancelled")
            await cache.invalidateAll()
        case "mark-done":
            guard let gh = ghPath, let id = action.value.text else { return }
            await runGh(gh, ["api", "-X", "DELETE", "notifications/threads/\(id)"], done: "Marked done")
            await cache.invalidateAll()
        default:
            if let raw = action.value.text,
               raw.hasPrefix("url:"),
               let url = URL(string: String(raw.dropFirst(4))) {
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            }
        }
    }

    private func openTerminal(_ command: String, app: String) async throws {
        try await MainActor.run { try launcher.openTerminal(command: command, app: app) }
    }

    // MARK: - `gh`: the current repository, a slug, or the account

    private func contextItems(_ gh: String, query: String) async -> [PaletteItem] {
        var failures: [String] = []

        if let slug = GitHubRepoRef.slug(from: query) {
            let attempt = await repositoryContext(gh, repo: slug, cwd: nil)
            if attempt.error == nil { return attempt.items }
            failures.append(attempt.error ?? "")
        }

        if let root = await repositoryRoot() {
            let attempt = await repositoryContext(gh, repo: nil, cwd: root)
            if attempt.error == nil { return attempt.items }
            failures.append(attempt.error ?? "")
        }

        let account = await accountItems(gh)
        if account.error == nil { return account.items }
        failures.append(account.error ?? "")

        let fallback = failures.first { !$0.isEmpty } ?? "gh could not list pull requests"
        return [infoRow(
            id: "gh-error",
            title: "GitHub is not available here",
            subtitle: await unavailableSubtitle(gh, fallback: fallback),
            action: "auth"
        )]
    }

    /// Pulls and issues for one repository, from the cwd's toplevel or `--repo`.
    /// A non-nil error means the PR listing itself failed; issues are best-effort.
    private func repositoryContext(
        _ gh: String,
        repo: String?,
        cwd: String?
    ) async -> (items: [PaletteItem], error: String?) {
        let repoArgs = repo.map { ["--repo", $0] } ?? []
        let prArgs = ["pr", "list"] + repoArgs
            + ["--state", "all", "--limit", "20", "--json", "number,title,state,isDraft,url"]
        let issueArgs = ["issue", "list"] + repoArgs
            + ["--state", "all", "--limit", "20", "--json", "number,title,state,url"]

        // Two `gh` processes on separate connections; run them together so the
        // listing costs one call's latency instead of two.
        async let prs = json(gh, prArgs, cwd: cwd)
        async let issues = json(gh, issueArgs, cwd: cwd)

        let pullRequests: [[String: Any]]
        switch await prs {
        case .success(let entries): pullRequests = entries
        case .failure(let error): return ([], error.message)
        }

        var items: [PaletteItem] = pullRequests.compactMap { entry in
            guard let number = entry["number"] as? Int,
                  let title = entry["title"] as? String,
                  let url = entry["url"] as? String else { return nil }
            let state = entry["state"] as? String ?? "OPEN"
            let draft = entry["isDraft"] as? Bool ?? false
            var actions = [openAction(url)]
            if let cwd {
                actions.append(PaletteAction(
                    id: "checkout",
                    title: "Check out locally",
                    kind: .custom,
                    value: .object(["number": "\(number)", "dir": cwd])
                ))
            }
            return PaletteItem(
                id: "pr:\(number)",
                title: title,
                subtitle: "PR #\(number) · \(draft ? "draft" : state.lowercased())",
                icon: .symbol("arrow.triangle.pull"),
                badge: draft ? "DRAFT" : state,
                group: "Pull requests",
                score: 9_000,
                actions: actions,
                preview: .text("\(title)\n\nPR #\(number) · \(state)\n\(url)"),
                providerID: descriptor.id,
                providerName: descriptor.name
            )
        }

        if case .success(let issueEntries) = await issues {
            items += issueEntries.compactMap { entry in
                guard let number = entry["number"] as? Int,
                      let title = entry["title"] as? String,
                      let url = entry["url"] as? String else { return nil }
                return PaletteItem(
                    id: "issue:\(number)",
                    title: title,
                    subtitle: "Issue #\(number)",
                    icon: .symbol("exclamationmark.circle"),
                    group: "Issues",
                    score: 8_000,
                    actions: [openAction(url)],
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )
            }
        }

        return (items, nil)
    }

    /// The account's open PRs, which works with no repository and no cwd.
    private func accountItems(_ gh: String) async -> (items: [PaletteItem], error: String?) {
        let args = [
            "search", "prs", "--author=@me", "--state=open", "--limit", "20",
            "--json", "number,title,state,url,repository",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            return ([], error.message)
        case .success(let entries):
            return (entries.compactMap { entry in
                guard let number = entry["number"] as? Int,
                      let title = entry["title"] as? String,
                      let url = entry["url"] as? String,
                      let repository = entry["repository"] as? [String: Any],
                      let name = repository["nameWithOwner"] as? String else { return nil }
                let state = entry["state"] as? String ?? "OPEN"
                return PaletteItem(
                    id: "pr:\(name)#\(number)",
                    title: title,
                    subtitle: "PR #\(number) · \(name)",
                    icon: .symbol("arrow.triangle.pull"),
                    badge: state,
                    group: name,
                    score: 9_000,
                    actions: [openAction(url)],
                    preview: .text("\(title)\n\nPR #\(number) · \(state)\n\(url)"),
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )
            }, nil)
        }
    }

    /// A Finder launch starts with cwd `/`, so ask git where this checkout is.
    private func repositoryRoot() async -> String? {
        let cwd = FileManager.default.currentDirectoryPath
        guard let result = try? await run(
            ["git", "-C", cwd, "rev-parse", "--show-toplevel"], nil, 3
        ), result.status == 0 else { return nil }
        let path = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    private func unavailableSubtitle(_ gh: String, fallback: String) async -> String {
        if let status = try? await run([gh, "auth", "status"], nil, 8),
           status.status != 0 {
            return "Run gh auth login"
        }
        return fallback
    }

    // MARK: - `ghr`: repositories

    private func repositoryItems(_ gh: String) async -> [PaletteItem] {
        let args = [
            "repo", "list", "--limit", "50",
            "--json", "nameWithOwner,description,isPrivate,updatedAt,url",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            return [errorRow(error.message)]
        case .success(let entries):
            let cloneTitle = self.cloneTitle
            let items: [PaletteItem] = entries.compactMap { entry in
                guard let slug = entry["nameWithOwner"] as? String,
                      let url = entry["url"] as? String else { return nil }
                let description = (entry["description"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return PaletteItem(
                    id: "repo:\(slug)",
                    title: GitHubRepoRef.name(from: slug),
                    subtitle: Self.truncated(description),
                    icon: .symbol("folder"),
                    badge: entry["isPrivate"] as? Bool == true ? "PRIVATE" : nil,
                    group: "Repositories",
                    score: 1_000,
                    actions: [
                        openAction(url),
                        PaletteAction(id: "clone", title: cloneTitle, kind: .custom, value: .object(["slug": slug])),
                        PaletteAction(id: "copy-slug", title: "Copy slug", kind: .custom, value: .object(["slug": slug])),
                    ],
                    preview: .text("\(slug)\n\n\(description.isEmpty ? "No description" : description)\n\(url)"),
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )
            }
            return items
        }
    }

    /// "Clone into ~/dev" for the first configured devx root.
    private var cloneTitle: String {
        guard let root = ProjectProvider.devxRoots().first else { return "Clone into a devx root" }
        let home = NSHomeDirectory()
        let path = PathExpansion.expand(root.path)
        let display = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        return "Clone into \(display)"
    }

    private func clone(_ slug: String) async throws {
        guard let devx = ToolLocator.shared.path(for: "devx") else {
            await bridge.notify("Install devx to clone repositories")
            return
        }
        guard let root = ProjectProvider.devxRoots().first else {
            await bridge.notify("No devx scan roots configured; run devx project add-root")
            return
        }
        try await openTerminal(
            "\(ProjectProvider.shellQuote(devx)) project clone \(ProjectProvider.shellQuote(root.name)) \(ProjectProvider.shellQuote(GitHubRepoRef.cloneURL(for: slug)))",
            app: terminal
        )
        await bridge.notify("Cloning \(slug) into \(root.name)")
    }

    // MARK: - `ghp`: pull requests

    private func pullRequestItems(_ gh: String) async -> [PaletteItem] {
        let groups: [(String, [String])] = [
            ("Authored", [
                "search", "prs", "--author=@me", "--state=open", "--limit", "30",
                "--json", "number,title,state,url,repository",
            ]),
            ("Review requested", [
                "search", "prs", "--review-requested=@me", "--state=open", "--limit", "30",
                "--json", "number,title,state,url,repository",
            ]),
        ]

        var items: [PaletteItem] = []
        var seen = Set<String>()
        var failures: [String] = []
        var anySuccess = false

        for (group, args) in groups {
            switch await json(gh, args) {
            case .failure(let error):
                failures.append(error.message)
            case .success(let entries):
                anySuccess = true
                for entry in entries {
                    guard let number = entry["number"] as? Int,
                          let title = entry["title"] as? String,
                          let url = entry["url"] as? String,
                          let repository = entry["repository"] as? [String: Any],
                          let slug = repository["nameWithOwner"] as? String,
                          seen.insert(url).inserted else { continue }
                    let state = entry["state"] as? String ?? "OPEN"
                    var actions = [openAction(url)]
                    // Only offer a checkout when the clone is already on disk.
                    if let dir = Self.localClone(for: slug) {
                        actions.append(PaletteAction(
                            id: "checkout",
                            title: "Check out locally",
                            kind: .custom,
                            value: .object(["number": "\(number)", "dir": dir])
                        ))
                    }
                    items.append(PaletteItem(
                        id: "pr:\(slug)#\(number)",
                        title: title,
                        subtitle: "#\(number) · \(slug)",
                        icon: .symbol("arrow.triangle.pull"),
                        badge: state,
                        group: group,
                        score: 9_000,
                        actions: actions,
                        preview: .text("\(title)\n\n#\(number) · \(state)\n\(url)"),
                        providerID: descriptor.id,
                        providerName: descriptor.name
                    ))
                }
            }
        }

        if !anySuccess, let failure = failures.first { return [errorRow(failure)] }
        return items
    }

    // MARK: - `ghi`: assigned issues

    private func issueItems(_ gh: String) async -> [PaletteItem] {
        let args = [
            "search", "issues", "--assignee=@me", "--state=open", "--limit", "30",
            "--json", "number,title,state,url,repository",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            return [errorRow(error.message)]
        case .success(let entries):
            let items: [PaletteItem] = entries.compactMap { entry in
                guard let number = entry["number"] as? Int,
                      let title = entry["title"] as? String,
                      let url = entry["url"] as? String,
                      let repository = entry["repository"] as? [String: Any],
                      let slug = repository["nameWithOwner"] as? String else { return nil }
                return PaletteItem(
                    id: "issue:\(slug)#\(number)",
                    title: title,
                    subtitle: "#\(number) · \(slug)",
                    icon: .symbol("exclamationmark.circle"),
                    group: slug,
                    score: 8_000,
                    actions: [openAction(url)],
                    preview: .text("\(title)\n\n#\(number) · \(slug)\n\(url)"),
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )
            }
            return items
        }
    }

    // MARK: - `gha`: workflow runs

    private func actionRunItems(_ gh: String, query: String) async -> [PaletteItem] {
        let explicit = GitHubRepoRef.slug(from: query)
        let detected = explicit == nil ? await repositorySlug(gh) : nil
        guard let repo = explicit ?? detected else {
            return [infoRow(
                id: "gha-setup",
                title: "Pick a repository",
                subtitle: "Run /gha inside a repository, or type /gha owner/repo",
                action: nil
            )]
        }
        let args = [
            "run", "list", "--repo", repo, "--limit", "30",
            "--json", "databaseId,displayTitle,workflowName,headBranch,status,conclusion,createdAt,url",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            return [infoRow(id: "gha-error", title: "Actions are not available", subtitle: error.message, action: nil)]
        case .success(let entries):
            let items: [PaletteItem] = entries.compactMap { entry in
                guard let id = entry["databaseId"] as? Int,
                      let url = entry["url"] as? String else { return nil }
                let workflow = entry["workflowName"] as? String ?? "Workflow"
                let branch = entry["headBranch"] as? String ?? ""
                let status = entry["status"] as? String ?? ""
                let conclusion = (entry["conclusion"] as? String ?? "")
                    .trimmingCharacters(in: .whitespaces)
                let title = (entry["displayTitle"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? workflow
                var actions = [
                    openAction(url),
                    PaletteAction(
                        id: "cmd-run-panel",
                        title: "View Log",
                        kind: .custom,
                        value: .object([
                            "executable": gh,
                            "args": ["view", "\(id)", "--repo", repo, "--log"].joined(separator: "\u{1F}"),
                            "cwd": "",
                        ])
                    ),
                    PaletteAction(
                        id: "rerun",
                        title: "Re-run Failed Jobs",
                        kind: .custom,
                        value: .object(["id": "\(id)", "repo": repo])
                    ),
                ]
                if status != "completed" {
                    actions.append(PaletteAction(
                        id: "cancel",
                        title: "Cancel Run",
                        kind: .custom,
                        value: .object(["id": "\(id)", "repo": repo])
                    ))
                }
                let outcome = conclusion.isEmpty ? status : conclusion
                return PaletteItem(
                    id: "run:\(repo)#\(id)",
                    title: title,
                    subtitle: "\(workflow) · \(branch)",
                    icon: .symbol("play.rectangle"),
                    badge: outcome.isEmpty ? nil : outcome.uppercased(),
                    group: workflow,
                    score: 9_000,
                    actions: actions,
                    preview: .text("\(title)\n\n\(workflow) · \(branch)\n\(outcome.capitalized)\n\(url)"),
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )
            }
            return items
        }
    }

    /// `gh repo view` knows the current checkout; the origin remote covers a
    /// tree that is not a full clone.
    private func repositorySlug(_ gh: String) async -> String? {
        let cwd = FileManager.default.currentDirectoryPath
        if let result = try? await run(
            [gh, "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"],
            cwd, 5
        ), result.status == 0 {
            let slug = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if GitHubRepoRef.slug(from: slug) != nil { return slug }
        }
        guard let root = await repositoryRoot(),
              let remote = try? await run(
                ["git", "-C", root, "remote", "get-url", "origin"], nil, 3
              ), remote.status == 0 else { return nil }
        return GitHubRepoRef.slug(fromRemote: remote.stdoutString)
    }

    private func runGh(_ gh: String, _ args: [String], done: String) async {
        guard let result = try? await run([gh] + args, nil, 30) else {
            await bridge.notify("gh could not run")
            return
        }
        if result.status == 0 {
            await bridge.notify(done)
            return
        }
        let line = result.stderrString
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        await bridge.notify(line ?? "gh exited with status \(result.status)")
    }

    // MARK: - `ghn`: notifications

    private func notificationItems(_ gh: String) async -> [PaletteItem] {
        switch await jsonPages(gh, ["api", "notifications", "--paginate", "--slurp"]) {
        case .failure(let error):
            if GitHubNotification.isScopeError(error.message) {
                return [scopeItem(gh)]
            }
            // Never surface gh's JSON blob as a row subtitle.
            return [infoRow(
                id: "ghn-error",
                title: "Notifications are unavailable",
                subtitle: "gh could not read your notifications",
                action: nil
            )]
        case .success(let entries):
            guard !entries.isEmpty else {
                return [PaletteItem(
                    id: "ghn-empty",
                    title: "No notifications",
                    subtitle: "Your GitHub inbox is clear",
                    icon: .symbol("bell"),
                    badge: "EMPTY",
                    group: kind.name,
                    score: 1_000,
                    actions: [openAction("https://github.com/notifications")],
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )]
            }
            let items: [PaletteItem] = entries.compactMap { entry in
                guard let subject = entry["subject"] as? [String: Any] else { return nil }
                let title = subject["title"] as? String ?? "(untitled)"
                let reason = entry["reason"] as? String ?? "notification"
                let repository = entry["repository"] as? [String: Any]
                let repo = repository?["full_name"] as? String
                    ?? repository?["nameWithOwner"] as? String
                    ?? ""
                let unread = entry["unread"] as? Bool ?? false
                let threadID = (entry["id"] as? String) ?? (entry["id"] as? Int).map(String.init)
                let web = GitHubNotification.webURL(
                    subjectType: subject["type"] as? String,
                    subjectURL: subject["url"] as? String,
                    repository: repo.isEmpty ? nil : repo
                ) ?? (repository?["html_url"] as? String)
                    ?? (repo.isEmpty ? "https://github.com/notifications" : "https://github.com/\(repo)")
                var actions = [openAction(web)]
                if let threadID {
                    actions.append(PaletteAction(
                        id: "mark-done",
                        title: "Mark Done",
                        kind: .custom,
                        value: .text(threadID)
                    ))
                }
                return PaletteItem(
                    id: "notification:\(threadID ?? web)",
                    title: title,
                    subtitle: repo.isEmpty ? reason : "\(repo) · \(reason)",
                    icon: .symbol(unread ? "bell.badge" : "bell"),
                    badge: unread ? "UNREAD" : nil,
                    group: repo.isEmpty ? kind.name : repo,
                    score: 9_000,
                    actions: actions,
                    providerID: descriptor.id,
                    providerName: descriptor.name
                )
            }
            return items
        }
    }

    /// A token without the `notifications` scope can be widened once, in the
    /// embedded terminal, without leaving the launcher.
    private func scopeItem(_ gh: String) -> PaletteItem {
        PaletteItem(
            id: "ghn-scope",
            title: "Notifications need the notifications scope",
            subtitle: "Authorise gh once to read your GitHub inbox",
            icon: .symbol("bell.slash"),
            badge: "SCOPE",
            group: kind.name,
            score: 10_000,
            actions: [PaletteAction(
                id: "cmd-run-panel",
                title: "Run gh auth refresh",
                kind: .custom,
                value: .object([
                    "executable": gh,
                    "args": ["auth", "refresh", "-s", "notifications"].joined(separator: "\u{1F}"),
                    "cwd": "",
                ])
            )],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    // MARK: - `ghb`: local and origin branches via devx

    /// Split `/ghb [project] [filter]`. A leading registered project name wins;
    /// everything after it is a local branch filter. Matching is exact and
    /// case-sensitive like `devx`'s own project lookup.
    static func branchesTarget(
        query: String,
        projects: [ProjectProvider.DevxProject]
    ) -> GitHubBranchesTarget {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        for entry in projects.sorted(by: { $0.name.count > $1.name.count }) {
            if trimmed == entry.name {
                return GitHubBranchesTarget(project: entry.name, filter: "")
            }
            if trimmed.hasPrefix(entry.name + " ") {
                let filter = String(trimmed.dropFirst(entry.name.count + 1))
                    .trimmingCharacters(in: .whitespaces)
                return GitHubBranchesTarget(project: entry.name, filter: filter)
            }
        }
        return GitHubBranchesTarget(project: nil, filter: trimmed)
    }

    /// Parse `{"repository":...,"current":...|null,"local":[...],"origin":[...]}`.
    /// `current` must be present and either a string or null; arrays must hold
    /// strings only. Sorting is defensive: devx already sorts.
    static func parseBranchListing(_ json: String) -> GitHubBranchesListing? {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any],
              let repository = object["repository"] as? String, !repository.isEmpty,
              let local = object["local"] as? [String],
              let origin = object["origin"] as? [String],
              let currentRaw = object["current"],
              currentRaw is NSNull || currentRaw is String else { return nil }
        let current = currentRaw as? String
        return GitHubBranchesListing(
            repository: repository,
            current: current,
            local: local.sorted(),
            origin: origin.filter { $0 != "HEAD" }.sorted()
        )
    }

    /// `feature/login` -> `feature-login`; unsafe characters collapse to `-`.
    static func sanitizedWorktreeName(_ branch: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        var name = String(branch.unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "-"
        }.joined())
        while name.contains("--") {
            name = name.replacingOccurrences(of: "--", with: "-")
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return name.isEmpty ? "worktree" : name
    }

    static func branchWebURL(slug: String, branch: String) -> String {
        let encoded = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        return "https://github.com/\(slug)/tree/\(encoded)"
    }

    private static func firstLine(_ text: String, fallback: String) -> String {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? fallback
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: PathExpansion.expand(path)).standardizedFileURL.path
    }

    private func branchesSearch(_ request: SearchRequest) async -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let devx = devxPath else {
            return [infoRow(
                id: "ghb-missing",
                title: "devx not installed",
                subtitle: "Install with brew install Myleshen/tap/devx, then reload",
                action: nil,
                trouble: ProviderRequirements.requirements(forProviderID: descriptor.id)
                    .first
                    .map(ItemTrouble.missingTool)
            )]
        }

        let projects = await devxProjects(devx)
        let target = Self.branchesTarget(query: query, projects: projects)
        let key = target.project.map { "project:\($0)" }
            ?? "cwd:\(FileManager.default.currentDirectoryPath)"

        let context: BranchContext
        if let cached = await branchesCache.cachedListing(key) {
            context = cached
        } else {
            var arguments = ["branches"]
            if let project = target.project { arguments.append(project) }
            arguments.append("--json")
            let result: ProcessResult
            do {
                result = try await run([devx] + arguments, nil, 20)
            } catch {
                return [infoRow(
                    id: "ghb-error",
                    title: "Branches are not available",
                    subtitle: "devx could not run: \(error.localizedDescription)",
                    action: nil
                )]
            }
            guard result.status == 0 else {
                let message = Self.firstLine(
                    result.stderrString,
                    fallback: "devx exited with status \(result.status)"
                )
                return branchesFailureRows(message: message, projects: projects, explicitProject: target.project)
            }
            guard let listing = Self.parseBranchListing(result.stdoutString) else {
                return [infoRow(
                    id: "ghb-error",
                    title: "Branches are not available",
                    subtitle: "Unexpected devx output",
                    action: nil
                )]
            }
            let slug = await branchSlug(repository: listing.repository)
            let primary = resolvePrimaryProject(
                explicit: target.project,
                repository: listing.repository,
                projects: projects
            )
            context = BranchContext(
                listing: listing,
                slug: slug,
                projectName: target.project,
                primaryProject: primary,
                at: Date()
            )
            await branchesCache.storeListing(context, key: key)
        }
        return branchItems(context, filter: target.filter)
    }

    private func devxProjects(_ devx: String) async -> [ProjectProvider.DevxProject] {
        if let cached = await branchesCache.cachedProjects() { return cached }
        guard let result = try? await run([devx, "project", "list"], nil, 10),
              result.status == 0 else { return [] }
        let entries = ProjectProvider.parseDevxProjectList(result.stdoutString)
        await branchesCache.storeProjects(entries)
        return entries
    }

    private func branchesFailureRows(
        message: String,
        projects: [ProjectProvider.DevxProject],
        explicitProject: String?
    ) -> [PaletteItem] {
        let lower = message.lowercased()
        if explicitProject == nil,
           lower.contains("not inside a git repository") || lower.contains("not a git repository") {
            let names = projects.map(\.name)
            let subtitle = names.isEmpty
                ? "Run /ghb inside a Git repository or register a project with devx project add"
                : "Type /ghb <project>: \(names.joined(separator: ", "))"
            return [infoRow(
                id: "ghb-no-repo",
                title: "Not inside a Git repository",
                subtitle: subtitle,
                action: nil
            )]
        }
        if lower.contains("unrecognized subcommand") {
            return [infoRow(
                id: "ghb-error",
                title: "Update devx for branch listing",
                subtitle: "The installed devx does not support branches yet",
                action: nil
            )]
        }
        if lower.contains("no project named") {
            return [infoRow(
                id: "ghb-error",
                title: "No matching devx project",
                subtitle: message,
                action: nil
            )]
        }
        return [infoRow(
            id: "ghb-error",
            title: "Branches are not available",
            subtitle: message,
            action: nil
        )]
    }

    private func branchSlug(repository: String) async -> String? {
        guard let result = try? await run(
            ["git", "-C", repository, "remote", "get-url", "origin"], nil, 5
        ), result.status == 0 else { return nil }
        return GitHubRepoRef.slug(fromRemote: result.stdoutString)
    }

    private func resolvePrimaryProject(
        explicit: String?,
        repository: String,
        projects: [ProjectProvider.DevxProject]
    ) -> String? {
        if let explicit {
            return projects.first(where: { $0.name == explicit })?.primary ?? explicit
        }
        let target = Self.normalizedPath(repository)
        if let entry = projects.first(where: { Self.normalizedPath($0.path) == target }) {
            return entry.primary
        }
        let basename = (repository as NSString).lastPathComponent
        return projects.first(where: { $0.name == basename })?.primary
    }

    private func branchItems(_ context: BranchContext, filter: String) -> [PaletteItem] {
        let listing = context.listing
        let repoDisplay = PathsProvider.displayPath(listing.repository)
        let fetchAction = PaletteAction(
            id: "fetch",
            title: "Fetch origin",
            kind: .custom,
            value: .object([
                "project": context.projectName ?? "",
                "dir": listing.repository,
            ])
        )
        var items: [PaletteItem] = [
            PaletteItem(
                id: "ghb:fetch",
                title: "Fetch origin",
                subtitle: "Fetch and prune from origin",
                icon: .symbol("arrow.clockwise"),
                group: "Repository",
                score: 10_000,
                actions: [fetchAction],
                preview: .text("Fetch and prune origin\n\(listing.repository)"),
                providerID: descriptor.id,
                providerName: descriptor.name
            ),
        ]

        func matches(_ branch: String) -> Bool {
            filter.isEmpty || Ranking.score(query: filter, candidate: branch) != nil
        }
        let localSet = Set(listing.local)

        for branch in listing.local where matches(branch) {
            let current = listing.current == branch
            var actions: [PaletteAction] = [
                PaletteAction(
                    id: "checkout",
                    title: "Checkout",
                    kind: .custom,
                    value: .object([
                        "branch": branch,
                        "dir": listing.repository,
                        "originOnly": "false",
                    ])
                ),
            ]
            actions.append(worktreeAction(branch: branch, repository: listing.repository, primary: context.primaryProject))
            actions.append(copyBranchAction(branch))
            actions.append(openGitHubAction(branch: branch, slug: context.slug))
            items.append(PaletteItem(
                id: "ghb:local:\(branch)",
                title: branch,
                subtitle: current ? "Current branch · \(repoDisplay)" : "Local branch · \(repoDisplay)",
                icon: .symbol(current ? "checkmark.circle" : "arrow.triangle.branch"),
                badge: current ? "CURRENT" : nil,
                group: "Local",
                score: current ? 9_200 : 9_000,
                actions: actions,
                preview: .text("\(branch)\n\nLocal branch\n\(listing.repository)"),
                providerID: descriptor.id,
                providerName: descriptor.name
            ))
        }

        for branch in listing.origin where matches(branch) {
            let originOnly = !localSet.contains(branch)
            var actions: [PaletteAction] = [
                PaletteAction(
                    id: "checkout",
                    title: originOnly ? "Checkout & Track" : "Checkout",
                    kind: .custom,
                    value: .object([
                        "branch": branch,
                        "dir": listing.repository,
                        "originOnly": originOnly ? "true" : "false",
                    ])
                ),
            ]
            actions.append(worktreeAction(branch: branch, repository: listing.repository, primary: context.primaryProject))
            actions.append(copyBranchAction(branch))
            actions.append(openGitHubAction(branch: branch, slug: context.slug))
            items.append(PaletteItem(
                id: "ghb:origin:\(branch)",
                title: branch,
                subtitle: "origin/\(branch)",
                icon: .symbol("cloud"),
                group: "Origin",
                score: 8_000,
                actions: actions,
                preview: .text("\(branch)\n\norigin/\(branch)\n\(listing.repository)"),
                providerID: descriptor.id,
                providerName: descriptor.name
            ))
        }
        return items
    }

    private func worktreeAction(branch: String, repository: String, primary: String?) -> PaletteAction {
        var value = ["branch": branch, "dir": repository]
        if let primary { value["project"] = primary }
        return PaletteAction(
            id: "create-worktree",
            title: "Create devx worktree",
            kind: .custom,
            value: .object(value)
        )
    }

    private func copyBranchAction(_ branch: String) -> PaletteAction {
        PaletteAction(id: "copy-branch", title: "Copy Branch Name", kind: .copyText, value: .text(branch))
    }

    private func openGitHubAction(branch: String, slug: String?) -> PaletteAction {
        let value: [String: String]
        if let slug {
            value = ["url": Self.branchWebURL(slug: slug, branch: branch)]
        } else {
            value = ["error": "No GitHub origin remote for this repository"]
        }
        return PaletteAction(id: "open-github", title: "Open on GitHub", kind: .custom, value: .object(value))
    }

    private func activateBranches(_ action: PaletteAction) async {
        switch action.id {
        case "fetch": await fetchBranches(action)
        case "checkout": await checkoutBranch(action)
        case "create-worktree": await createWorktree(action)
        case "open-github": await openBranchOnGitHub(action)
        default: break
        }
    }

    private func fetchBranches(_ action: PaletteAction) async {
        guard let devx = devxPath else {
            await bridge.notify("Install devx to fetch branches")
            return
        }
        let value = action.value.object ?? [:]
        var arguments = ["branches"]
        if let project = value["project"], !project.isEmpty { arguments.append(project) }
        arguments += ["--fetch", "--json"]
        let cwd = value["dir"].flatMap { $0.isEmpty ? nil : $0 }
        do {
            let result = try await run([devx] + arguments, cwd, 60)
            await branchesCache.invalidateListings()
            if result.status == 0 {
                await bridge.notify("Fetched origin")
            } else {
                let line = Self.firstLine(
                    result.stderrString,
                    fallback: "devx exited with status \(result.status)"
                )
                await bridge.notify("Fetch failed: \(line)")
            }
        } catch {
            await branchesCache.invalidateListings()
            await bridge.notify("Fetch failed: \(error.localizedDescription)")
        }
    }

    private func checkoutBranch(_ action: PaletteAction) async {
        guard let value = action.value.object,
              let branch = value["branch"], !branch.isEmpty,
              let dir = value["dir"], !dir.isEmpty else { return }
        let originOnly = value["originOnly"] == "true"
        // shortcut: direct execution covers the normal fast-forward switch;
        // conflicts and dirty trees fail loudly instead of opening a terminal.
        let arguments = originOnly
            ? ["git", "checkout", "-b", branch, "--track", "origin/\(branch)"]
            : ["git", "checkout", branch]
        do {
            let result = try await run(arguments, dir, 60)
            await branchesCache.invalidateListings()
            if result.status == 0 {
                await bridge.notify(
                    originOnly
                        ? "Checked out \(branch) tracking origin/\(branch)"
                        : "Checked out \(branch)"
                )
            } else {
                let line = Self.firstLine(
                    result.stderrString,
                    fallback: "git exited with status \(result.status)"
                )
                await bridge.notify("Checkout failed: \(line)")
            }
        } catch {
            await branchesCache.invalidateListings()
            await bridge.notify("Checkout failed: \(error.localizedDescription)")
        }
    }

    private func createWorktree(_ action: PaletteAction) async {
        guard let devx = devxPath else {
            await bridge.notify("Install devx to create worktrees")
            return
        }
        guard let value = action.value.object,
              let branch = value["branch"], !branch.isEmpty,
              let dir = value["dir"], !dir.isEmpty else { return }
        guard let project = value["project"], !project.isEmpty else {
            await bridge.notify("Repository is not a registered devx project")
            return
        }
        let defaultName = Self.sanitizedWorktreeName(branch)
        guard let entered = await bridge.prompt(
            kind: .text,
            title: "Worktree name for \(branch)",
            placeholder: defaultName
        ) else { return }
        let trimmed = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = trimmed.isEmpty ? defaultName : trimmed
        guard let worktreeName = ProjectName.validate(requested) else {
            await bridge.notify("Use a single worktree name without / or ..")
            return
        }
        // devx worktree create PROJECT BRANCH [--existing] [--name NAME]:
        // PROJECT is the registered primary project, BRANCH is an existing
        // local or cached origin branch (--existing checks it out instead of
        // creating a new branch), and --name is the registry alias.
        let arguments = [
            devx, "worktree", "create", project, branch, "--existing", "--name", worktreeName,
        ]
        do {
            let result = try await run(arguments, dir, 180)
            if result.status == 0 {
                await branchesCache.invalidateAll()
                await bridge.notify("Worktree \(worktreeName) created")
            } else {
                let line = Self.firstLine(
                    result.stderrString,
                    fallback: "devx exited with status \(result.status)"
                )
                await bridge.notify("Worktree failed: \(line)")
            }
        } catch {
            await bridge.notify("Worktree failed: \(error.localizedDescription)")
        }
    }

    private func openBranchOnGitHub(_ action: PaletteAction) async {
        guard let value = action.value.object else { return }
        if let urlString = value["url"], let url = URL(string: urlString) {
            _ = await MainActor.run { NSWorkspace.shared.open(url) }
        } else {
            await bridge.notify(value["error"] ?? "No GitHub origin remote for this repository")
        }
    }

    // MARK: - Shared

    /// The first `<devx root>/<repo name>` that is an actual git clone.
    private static func localClone(for slug: String) -> String? {
        let name = GitHubRepoRef.name(from: slug)
        for root in ProjectProvider.devxRoots() {
            let path = PathExpansion.expand(root.path) + "/" + name
            if FileManager.default.fileExists(atPath: path + "/.git") { return path }
        }
        return nil
    }

    private static func filtered(_ items: [PaletteItem], query: String) -> [PaletteItem] {
        guard !query.isEmpty else { return items }
        return items.filter {
            Ranking.score(query: query, candidate: "\($0.title) \($0.subtitle ?? "")") != nil
        }
    }

    private static func truncated(_ text: String, limit: Int = 100) -> String? {
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    private func openAction(_ url: String) -> PaletteAction {
        PaletteAction(id: "open", title: "Open in browser", kind: .custom, value: .text("url:\(url)"))
    }

    private func errorRow(_ message: String) -> PaletteItem {
        infoRow(id: "gh-error", title: "GitHub is not available here", subtitle: message, action: "auth")
    }

    private func json(
        _ gh: String,
        _ args: [String],
        cwd: String? = nil
    ) async -> Result<[[String: Any]], ErrorLine> {
        guard let result = try? await run([gh] + args, cwd, 12) else {
            return .failure(ErrorLine(message: "gh could not run"))
        }
        guard result.status == 0 else {
            let line = result.stderrString
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
            return .failure(ErrorLine(message: line ?? "gh exited with status \(result.status)"))
        }
        guard let data = result.stdoutString.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return .failure(ErrorLine(message: "Unexpected gh output"))
        }
        return .success(parsed)
    }

    /// `gh api --paginate --slurp` wraps every page in one array, so a response
    /// arrives as `[[object]]`; a single object list is accepted too.
    static func flattenPages(_ parsed: Any) -> [[String: Any]]? {
        if let entries = parsed as? [[String: Any]] { return entries }
        if let pages = parsed as? [[[String: Any]]] { return pages.flatMap { $0 } }
        return nil
    }

    private func jsonPages(_ gh: String, _ args: [String]) async -> Result<[[String: Any]], ErrorLine> {
        guard let result = try? await run([gh] + args, nil, 20) else {
            return .failure(ErrorLine(message: "gh could not run"))
        }
        guard result.status == 0 else {
            let line = result.stderrString
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
            return .failure(ErrorLine(message: line ?? "gh exited with status \(result.status)"))
        }
        guard let data = result.stdoutString.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let entries = Self.flattenPages(parsed) else {
            return .failure(ErrorLine(message: "Unexpected gh output"))
        }
        return .success(entries)
    }

    private func infoRow(
        id: String,
        title: String,
        subtitle: String,
        action: String?,
        trouble: ItemTrouble? = nil
    ) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(kind.icon),
            badge: "SETUP",
            group: kind.name,
            score: 1_000,
            actions: action.map { [PaletteAction(id: "auth", title: "Run gh auth login", kind: .custom, value: .text($0))] } ?? [],
            trouble: trouble,
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }
}
