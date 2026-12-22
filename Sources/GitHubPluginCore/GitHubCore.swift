import Foundation
import PaletteCore
import PalettePluginSDK

/// Pure GitHub/codehost logic for the bundled plugin: `gh` CLI calls, cwd and
/// repository detection, caching, rows/actions and the `codehost.*` contract
/// operations. Nothing here links AppKit or the kernel's provider stack.
public final class GitHubCore: @unchecked Sendable {
    public typealias CommandRunner = @Sendable ([String], String?, TimeInterval?) async throws -> ProcessResult

    private struct ErrorLine: Error {
        var message: String
    }

    private struct FailedFetch: Error {
        var items: [PluginRow]
    }

    private struct BranchContext: Sendable {
        var listing: GitHubBranchesListing
        var slug: String?
        var projectName: String?
        var primaryProject: String?
    }

    private struct BranchListingFailure: Error {
        var rows: [PluginRow]
    }

    /// Custom action ids `invoke` handles; `cmd-run-panel` stays host-side.
    public static let handledCustomActions: Set<String> = [
        "auth", "clone", "checkout", "rerun", "cancel", "mark-done",
        "fetch", "create-worktree", "open-github",
    ]
    public static let hostHandledCustomActions: Set<String> = ["cmd-run-panel"]

    private static let listingPrefixes = ["pr:", "issue:", "repo:", "run:", "notification:"]

    private let run: CommandRunner
    private let resolveTool: @Sendable (String) -> String?
    private let cwd: @Sendable () -> String
    private let devxRoots: @Sendable () -> [GitHubDevxRoot]
    private let fileExists: @Sendable (String) -> Bool
    private let home: @Sendable () -> String
    private let openURL: @Sendable (String) async -> Bool
    private let cache: StaleCache<[PluginRow]>
    /// Branches are cached per target, not per keystroke: the typed text is
    /// only a local filter. Projects change only when projects or worktrees do.
    private let projectsCache: StaleCache<[GitHubDevxProject]>
    private let branchListings: StaleCache<BranchContext>

    public init(
        run: @escaping CommandRunner = { try await ProcessRunner.run($0, cwd: $1, timeout: $2) },
        resolveTool: @escaping @Sendable (String) -> String? = { ToolLocator.shared.path(for: $0) },
        cwd: @escaping @Sendable () -> String = { FileManager.default.currentDirectoryPath },
        devxRoots: @escaping @Sendable () -> [GitHubDevxRoot] = { GitHubDevxConfig.load(from: GitHubDevxConfig.defaultURL()) },
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        home: @escaping @Sendable () -> String = { NSHomeDirectory() },
        openURL: @escaping @Sendable (String) async -> Bool = { url in
            guard let result = try? await ProcessRunner.run(["/usr/bin/open", url], timeout: 5) else {
                return false
            }
            return result.status == 0
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.run = run
        self.resolveTool = resolveTool
        self.cwd = cwd
        self.devxRoots = devxRoots
        self.fileExists = fileExists
        self.home = home
        self.openURL = openURL
        // `gh` is spawned per keystroke otherwise. Results live for 20 s and a
        // stale listing answers immediately while one refresh runs.
        self.cache = StaleCache(ttl: 20, maxEntries: 40, now: now)
        self.projectsCache = StaleCache(ttl: 60, maxEntries: 1, now: now)
        self.branchListings = StaleCache(ttl: 20, maxEntries: 40, now: now)
    }

    public func invalidateCache() async {
        await cache.invalidateAll()
        await projectsCache.invalidateAll()
        await branchListings.invalidateAll()
    }

    // MARK: - Search

    public func search(kind: GitHubKind, query rawQuery: String) async -> [PluginRow] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .branches {
            return await branchesSearch(query: query)
        }
        guard let gh = resolveTool("gh") else {
            return [missingRow(kind)]
        }

        // The typed text is only a local filter, so keying on it spawned `gh`
        // for every keystroke. A full `owner/repo` changes what is fetched, so
        // it stays part of the key; partial phrases reuse the listing.
        let repo = GitHubRepoRef.slug(from: query) ?? ""
        let key = "\(kind.rawValue)|\(cwd())|\(repo)"
        do {
            let rows = try await cache.value(for: key) { [weak self] in
                guard let self else { throw FailedFetch(items: []) }
                let rows = await self.fetchRows(gh, kind: kind, query: query)
                if Self.isFailureRow(rows) { throw FailedFetch(items: rows) }
                return rows
            }
            return locallyFiltered(rows, kind: kind, query: query)
        } catch let failure as FailedFetch {
            return locallyFiltered(failure.items, kind: kind, query: query)
        } catch {
            return []
        }
    }

    private func fetchRows(_ gh: String, kind: GitHubKind, query: String) async -> [PluginRow] {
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

    private static func isFailureRow(_ rows: [PluginRow]) -> Bool {
        guard rows.count == 1, let id = rows.first?.id else { return false }
        return id == "gh-error" || id == "gha-error" || id == "ghn-error"
    }

    /// Filtering happens after the cache so the entry always holds the full
    /// listing. A full `owner/repo` picks the repository rather than filtering
    /// text, and setup/error rows must survive whatever is typed.
    private func locallyFiltered(_ rows: [PluginRow], kind: GitHubKind, query: String) -> [PluginRow] {
        guard !query.isEmpty else { return rows }
        if kind == .context || kind == .actions, GitHubRepoRef.slug(from: query) != nil {
            return rows
        }
        return rows.filter { row in
            guard Self.listingPrefixes.contains(where: { row.id.hasPrefix($0) }) else { return true }
            let base = "\(row.title) \(row.subtitle ?? "")"
            if Ranking.score(query: query, candidate: base) != nil { return true }
            if row.id.hasPrefix("repo:") {
                let slug = row.id.dropFirst("repo:".count)
                return Ranking.score(query: query, candidate: String(slug)) != nil
            }
            return false
        }
    }

    // MARK: - Invoke

    public func invoke(
        actionID: String,
        actionValue: JSONValue?,
        itemTitle: String,
        host: any GitHubHost
    ) async throws -> PluginInvokeResult {
        guard Self.handledCustomActions.contains(actionID) else {
            return PluginInvokeResult()
        }
        switch actionID {
        case "auth":
            let opened = try await host.openTerminal(command: ["gh", "auth", "login"], cwd: nil)
            return opened
                ? PluginInvokeResult()
                : PluginInvokeResult(ok: false, message: "Could not open a terminal")
        case "clone":
            guard let slug = actionValue?["slug"]?.stringValue else { return PluginInvokeResult() }
            return try await clone(slug, host: host)
        case "fetch":
            return try await fetchBranches(actionValue, host: host)
        case "create-worktree":
            return try await createWorktree(actionValue, host: host)
        case "open-github":
            return try await openBranchOnGitHub(actionValue, host: host)
        case "checkout":
            if actionValue?["branch"]?.stringValue != nil {
                return try await checkoutBranch(actionValue, host: host)
            }
            guard let gh = resolveTool("gh"),
                  let number = actionValue?["number"]?.stringValue else { return PluginInvokeResult() }
            let dir = actionValue?["dir"]?.stringValue
            let opened = try await host.openTerminal(
                command: [gh, "pr", "checkout", number],
                cwd: dir
            )
            return opened
                ? PluginInvokeResult()
                : PluginInvokeResult(ok: false, message: "Could not open a terminal")
        case "rerun":
            guard let gh = resolveTool("gh"),
                  let id = actionValue?["id"]?.stringValue,
                  let repo = actionValue?["repo"]?.stringValue else { return PluginInvokeResult() }
            let confirmed = try await host.confirm(
                title: "Re-run failed jobs for “\(itemTitle)”?",
                message: "Only the failed jobs run again."
            )
            guard confirmed else { return PluginInvokeResult() }
            try await runGh(gh, ["run", "rerun", id, "--repo", repo, "--failed"], done: "Re-run started", host: host)
            await cache.invalidateAll()
            return PluginInvokeResult()
        case "cancel":
            guard let gh = resolveTool("gh"),
                  let id = actionValue?["id"]?.stringValue,
                  let repo = actionValue?["repo"]?.stringValue else { return PluginInvokeResult() }
            let confirmed = try await host.confirm(
                title: "Cancel “\(itemTitle)”?",
                message: "The running jobs are stopped."
            )
            guard confirmed else { return PluginInvokeResult() }
            try await runGh(gh, ["run", "cancel", id, "--repo", repo], done: "Run cancelled", host: host)
            await cache.invalidateAll()
            return PluginInvokeResult()
        case "mark-done":
            guard let gh = resolveTool("gh"),
                  let id = actionValue?.stringValue ?? actionValue?["id"]?.stringValue else {
                return PluginInvokeResult()
            }
            try await runGh(gh, ["api", "-X", "DELETE", "notifications/threads/\(id)"], done: "Marked done", host: host)
            await cache.invalidateAll()
            return PluginInvokeResult()
        default:
            return PluginInvokeResult()
        }
    }

    // MARK: - Context (`gh`)

    private func contextItems(_ gh: String, query: String) async -> [PluginRow] {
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
            kind: .context,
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
    ) async -> (items: [PluginRow], error: String?) {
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

        var rows: [PluginRow] = pullRequests.compactMap { entry in
            guard let number = entry["number"] as? Int,
                  let title = entry["title"] as? String,
                  let url = entry["url"] as? String else { return nil }
            let state = entry["state"] as? String ?? "OPEN"
            let draft = entry["isDraft"] as? Bool ?? false
            var actions = [openAction(url)]
            if let cwd {
                actions.append(PluginAction(
                    id: "checkout",
                    title: "Check out locally",
                    kind: "custom",
                    value: .object(["number": .string("\(number)"), "dir": .string(cwd)])
                ))
            }
            return PluginRow(
                id: "pr:\(number)",
                title: title,
                subtitle: "PR #\(number) · \(draft ? "draft" : state.lowercased())",
                icon: .symbol("arrow.triangle.pull"),
                badge: draft ? "DRAFT" : state,
                group: "Pull requests",
                score: 9_000,
                preview: .text("\(title)\n\nPR #\(number) · \(state)\n\(url)"),
                repo: repo.flatMap(repoObject),
                ref: refObject(kind: "pullRequest", number: number),
                state: normalizedState(state, draft: draft),
                actions: actions
            )
        }

        if case .success(let issueEntries) = await issues {
            rows += issueEntries.compactMap { entry in
                guard let number = entry["number"] as? Int,
                      let title = entry["title"] as? String,
                      let url = entry["url"] as? String else { return nil }
                let state = entry["state"] as? String ?? "OPEN"
                return PluginRow(
                    id: "issue:\(number)",
                    title: title,
                    subtitle: "Issue #\(number)",
                    icon: .symbol("exclamationmark.circle"),
                    group: "Issues",
                    score: 8_000,
                    repo: repo.flatMap(repoObject),
                    ref: refObject(kind: "issue", number: number),
                    state: normalizedState(state),
                    actions: [openAction(url)]
                )
            }
        }

        return (rows, nil)
    }

    /// The account's open PRs, which works with no repository and no cwd.
    private func accountItems(_ gh: String) async -> (items: [PluginRow], error: String?) {
        let args = [
            "search", "prs", "--author=@me", "--state=open", "--limit", "20",
            "--json", "number,title,state,url,repository",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            return ([], error.message)
        case .success(let entries):
            let rows: [PluginRow] = entries.compactMap { entry in
                guard let number = entry["number"] as? Int,
                      let title = entry["title"] as? String,
                      let url = entry["url"] as? String,
                      let repository = entry["repository"] as? [String: Any],
                      let name = repository["nameWithOwner"] as? String else { return nil }
                let state = entry["state"] as? String ?? "OPEN"
                return PluginRow(
                    id: "pr:\(name)#\(number)",
                    title: title,
                    subtitle: "PR #\(number) · \(name)",
                    icon: .symbol("arrow.triangle.pull"),
                    badge: state,
                    group: name,
                    score: 9_000,
                    preview: .text("\(title)\n\nPR #\(number) · \(state)\n\(url)"),
                    repo: repoObject(name),
                    ref: refObject(kind: "pullRequest", number: number),
                    state: normalizedState(state),
                    actions: [openAction(url)]
                )
            }
            return (rows, nil)
        }
    }

    /// A Finder launch starts with cwd `/`, so ask git where this checkout is.
    private func repositoryRoot() async -> String? {
        let directory = cwd()
        guard let result = try? await run(
            ["git", "-C", directory, "rev-parse", "--show-toplevel"], nil, 3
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

    // MARK: - Repositories (`ghr`)

    private func fetchRepositories(_ gh: String, limit: Int? = nil) async -> Result<[[String: Any]], ErrorLine> {
        let args = [
            "repo", "list", "--limit", "\(limit ?? 50)",
            "--json", "nameWithOwner,description,isPrivate,updatedAt,url",
        ]
        return await json(gh, args)
    }

    private func repositoryItems(_ gh: String, limit: Int? = nil) async -> [PluginRow] {
        switch await fetchRepositories(gh, limit: limit) {
        case .failure(let error):
            return [errorRow(error.message)]
        case .success(let entries):
            return repositoryRows(entries)
        }
    }

    private func repositoryRows(_ entries: [[String: Any]]) -> [PluginRow] {
        let cloneTitle = self.cloneTitle
        return entries.compactMap { entry in
            guard let slug = entry["nameWithOwner"] as? String,
                  let url = entry["url"] as? String else { return nil }
            let description = (entry["description"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return PluginRow(
                id: "repo:\(slug)",
                title: GitHubRepoRef.name(from: slug),
                subtitle: Self.truncated(description),
                icon: .symbol("folder"),
                badge: entry["isPrivate"] as? Bool == true ? "PRIVATE" : nil,
                group: "Repositories",
                score: 1_000,
                preview: .text("\(slug)\n\n\(description.isEmpty ? "No description" : description)\n\(url)"),
                repo: repoObject(slug),
                actions: [
                    openAction(url),
                    PluginAction(
                        id: "clone",
                        title: cloneTitle,
                        kind: "custom",
                        value: .object(["slug": .string(slug)])
                    ),
                    PluginAction(
                        id: "copy-slug",
                        title: "Copy slug",
                        kind: "copy_text",
                        value: .string(slug)
                    ),
                ]
            )
        }
    }

    /// "Clone into ~/dev" for the first configured devx root.
    private var cloneTitle: String {
        guard let root = devxRoots().first else { return "Clone into a devx root" }
        let homePath = home()
        let path = PathExpansion.expand(root.path, home: homePath)
        let display = path.hasPrefix(homePath + "/") ? "~" + path.dropFirst(homePath.count) : path
        return "Clone into \(display)"
    }

    private func clone(_ slug: String, host: any GitHubHost) async throws -> PluginInvokeResult {
        guard let devx = resolveTool("devx") else {
            try await host.notify("Install devx to clone repositories")
            return PluginInvokeResult()
        }
        guard let root = devxRoots().first else {
            try await host.notify("No devx scan roots configured; run devx project add-root")
            return PluginInvokeResult()
        }
        let opened = try await host.openTerminal(
            command: [devx, "project", "clone", root.name, GitHubRepoRef.cloneURL(for: slug)],
            cwd: nil
        )
        guard opened else {
            return PluginInvokeResult(ok: false, message: "Could not open a terminal")
        }
        try await host.notify("Cloning \(slug) into \(root.name)")
        return PluginInvokeResult()
    }

    // MARK: - Pull requests (`ghp`)

    private func pullRequestItems(_ gh: String) async -> [PluginRow] {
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

        let firstArgs = groups[0].1
        let secondArgs = groups[1].1
        async let first = json(gh, firstArgs)
        async let second = json(gh, secondArgs)
        let results: [Result<[[String: Any]], ErrorLine>] = [await first, await second]

        var rows: [PluginRow] = []
        var seen = Set<String>()
        var failures: [String] = []
        var anySuccess = false

        for (index, group) in groups.enumerated() {
            switch results[index] {
            case .failure(let error):
                failures.append(error.message)
            case .success(let entries):
                anySuccess = true
                rows += pullRows(entries, group: group.0, seen: &seen)
            }
        }

        if !anySuccess, let failure = failures.first { return [errorRow(failure)] }
        return rows
    }

    private func pullRows(
        _ entries: [[String: Any]],
        group: String,
        seen: inout Set<String>
    ) -> [PluginRow] {
        var rows: [PluginRow] = []
        for entry in entries {
            guard let number = entry["number"] as? Int,
                  let title = entry["title"] as? String,
                  let url = entry["url"] as? String,
                  let repository = entry["repository"] as? [String: Any],
                  let slug = repository["nameWithOwner"] as? String,
                  seen.insert(url).inserted else { continue }
            let state = entry["state"] as? String ?? "OPEN"
            let draft = entry["isDraft"] as? Bool ?? false
            var actions = [openAction(url)]
            // Only offer a checkout when the clone is already on disk.
            if let dir = Self.localClone(for: slug, roots: devxRoots(), home: home(), fileExists: fileExists) {
                actions.append(PluginAction(
                    id: "checkout",
                    title: "Check out locally",
                    kind: "custom",
                    value: .object(["number": .string("\(number)"), "dir": .string(dir)])
                ))
            }
            rows.append(PluginRow(
                id: "pr:\(slug)#\(number)",
                title: title,
                subtitle: "#\(number) · \(slug)",
                icon: .symbol("arrow.triangle.pull"),
                badge: draft ? "DRAFT" : state,
                group: group,
                score: 9_000,
                preview: .text("\(title)\n\n#\(number) · \(state)\n\(url)"),
                repo: repoObject(slug),
                ref: refObject(kind: "pullRequest", number: number),
                state: normalizedState(state, draft: draft),
                actions: actions
            ))
        }
        return rows
    }

    // MARK: - Issues (`ghi`)

    private func issueItems(_ gh: String) async -> [PluginRow] {
        let args = [
            "search", "issues", "--assignee=@me", "--state=open", "--limit", "30",
            "--json", "number,title,state,url,repository",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            return [errorRow(error.message)]
        case .success(let entries):
            return issueRows(entries)
        }
    }

    private func issueRows(_ entries: [[String: Any]]) -> [PluginRow] {
        entries.compactMap { entry in
            guard let number = entry["number"] as? Int,
                  let title = entry["title"] as? String,
                  let url = entry["url"] as? String,
                  let repository = entry["repository"] as? [String: Any],
                  let slug = repository["nameWithOwner"] as? String else { return nil }
            let state = entry["state"] as? String ?? "OPEN"
            return PluginRow(
                id: "issue:\(slug)#\(number)",
                title: title,
                subtitle: "#\(number) · \(slug)",
                icon: .symbol("exclamationmark.circle"),
                group: slug,
                score: 8_000,
                preview: .text("\(title)\n\n#\(number) · \(slug)\n\(url)"),
                repo: repoObject(slug),
                ref: refObject(kind: "issue", number: number),
                state: normalizedState(state),
                actions: [openAction(url)]
            )
        }
    }

    // MARK: - Workflow runs (`gha`)

    private func actionRunItems(_ gh: String, query: String) async -> [PluginRow] {
        let explicit = GitHubRepoRef.slug(from: query)
        let detected = explicit == nil ? await repositorySlug(gh) : nil
        guard let repo = explicit ?? detected else {
            return [infoRow(
                kind: .actions,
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
            return [infoRow(
                kind: .actions,
                id: "gha-error",
                title: "Actions are not available",
                subtitle: error.message,
                action: nil
            )]
        case .success(let entries):
            return runRows(entries, repo: repo, gh: gh)
        }
    }

    private func runRows(_ entries: [[String: Any]], repo: String, gh: String) -> [PluginRow] {
        entries.compactMap { entry in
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
                PluginAction(
                    id: "cmd-run-panel",
                    title: "View Log",
                    kind: "custom",
                    value: .object([
                        "executable": .string(gh),
                        "args": .string(["view", "\(id)", "--repo", repo, "--log"].joined(separator: "\u{1F}")),
                        "cwd": .string(""),
                    ])
                ),
                PluginAction(
                    id: "rerun",
                    title: "Re-run Failed Jobs",
                    kind: "custom",
                    value: .object(["id": .string("\(id)"), "repo": .string(repo)])
                ),
            ]
            if status != "completed" {
                actions.append(PluginAction(
                    id: "cancel",
                    title: "Cancel Run",
                    kind: "custom",
                    value: .object(["id": .string("\(id)"), "repo": .string(repo)])
                ))
            }
            let outcome = conclusion.isEmpty ? status : conclusion
            return PluginRow(
                id: "run:\(repo)#\(id)",
                title: title,
                subtitle: "\(workflow) · \(branch)",
                icon: .symbol("play.rectangle"),
                badge: outcome.isEmpty ? nil : outcome.uppercased(),
                group: workflow,
                score: 9_000,
                preview: .text("\(title)\n\n\(workflow) · \(branch)\n\(outcome.capitalized)\n\(url)"),
                repo: repoObject(repo),
                ref: refObject(kind: "workflowRun", number: id),
                actions: actions
            )
        }
    }

    /// `gh repo view` knows the current checkout; the origin remote covers a
    /// tree that is not a full clone.
    private func repositorySlug(_ gh: String) async -> String? {
        let directory = cwd()
        if let result = try? await run(
            [gh, "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"],
            directory, 5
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

    private func runGh(
        _ gh: String,
        _ args: [String],
        done: String,
        host: any GitHubHost
    ) async throws {
        let result: ProcessResult
        do {
            result = try await run([gh] + args, nil, 30)
        } catch {
            try await host.notify("gh could not run")
            return
        }
        if result.status == 0 {
            try await host.notify(done)
            return
        }
        let line = result.stderrString
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        try await host.notify(line ?? "gh exited with status \(result.status)")
    }

    // MARK: - Notifications (`ghn`)

    private func notificationItems(_ gh: String) async -> [PluginRow] {
        switch await jsonPages(gh, ["api", "notifications", "--paginate", "--slurp"]) {
        case .failure(let error):
            if GitHubNotification.isScopeError(error.message) {
                return [scopeItem(gh)]
            }
            // Never surface gh's JSON blob as a row subtitle.
            return [infoRow(
                kind: .notifications,
                id: "ghn-error",
                title: "Notifications are unavailable",
                subtitle: "gh could not read your notifications",
                action: nil
            )]
        case .success(let entries):
            guard !entries.isEmpty else {
                return [PluginRow(
                    id: "ghn-empty",
                    title: "No notifications",
                    subtitle: "Your GitHub inbox is clear",
                    icon: .symbol("bell"),
                    badge: "EMPTY",
                    group: GitHubKind.notifications.name,
                    score: 1_000,
                    actions: [openAction("https://github.com/notifications")]
                )]
            }
            return entries.compactMap(notificationRow)
        }
    }

    private func notificationRow(_ entry: [String: Any]) -> PluginRow? {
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
            actions.append(PluginAction(
                id: "mark-done",
                title: "Mark Done",
                kind: "custom",
                value: .string(threadID)
            ))
        }
        return PluginRow(
            id: "notification:\(threadID ?? web)",
            title: title,
            subtitle: repo.isEmpty ? reason : "\(repo) · \(reason)",
            icon: .symbol(unread ? "bell.badge" : "bell"),
            badge: unread ? "UNREAD" : nil,
            group: repo.isEmpty ? GitHubKind.notifications.name : repo,
            score: 9_000,
            repo: repoObject(repo),
            actions: actions
        )
    }

    /// A token without the `notifications` scope can be widened once, in the
    /// embedded terminal, without leaving the launcher.
    private func scopeItem(_ gh: String) -> PluginRow {
        PluginRow(
            id: "ghn-scope",
            title: "Notifications need the notifications scope",
            subtitle: "Authorise gh once to read your GitHub inbox",
            icon: .symbol("bell.slash"),
            badge: "SCOPE",
            group: GitHubKind.notifications.name,
            score: 10_000,
            actions: [PluginAction(
                id: "cmd-run-panel",
                title: "Run gh auth refresh",
                kind: "custom",
                value: .object([
                    "executable": .string(gh),
                    "args": .string(["auth", "refresh", "-s", "notifications"].joined(separator: "\u{1F}")),
                    "cwd": .string(""),
                ])
            )]
        )
    }

    // MARK: - Branches (`ghb`)

    private struct ProjectListFailure: Error {}

    /// One `devx project list` row: `name<TAB>path<TAB>primary project name`.
    public static func parseDevxProjectList(_ output: String) -> [GitHubDevxProject] {
        output.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " -•\t"))
            guard !line.isEmpty else { return nil }
            let fields = line.split(separator: "\t").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let name = fields.first, !name.isEmpty else { return nil }
            let path = fields.count > 1 ? fields[1] : ""
            let primary = fields.count > 2 && !fields[2].isEmpty ? fields[2] : name
            return GitHubDevxProject(name: name, path: path, primary: primary)
        }
    }

    /// Split `/ghb [project] [filter]`. A leading registered project name wins;
    /// everything after it is a local branch filter. Matching is exact and
    /// case-sensitive like `devx`'s own project lookup.
    public static func branchesTarget(
        query: String,
        projects: [GitHubDevxProject]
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
    public static func parseBranchListing(_ json: String) -> GitHubBranchesListing? {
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
    public static func sanitizedWorktreeName(_ branch: String) -> String {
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

    public static func branchWebURL(slug: String, branch: String) -> String {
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

    private func branchesSearch(query: String) async -> [PluginRow] {
        guard let devx = resolveTool("devx") else {
            let trouble = ProviderRequirements.requirements(forProviderID: "ghb")
                .first
                .map(ItemTrouble.missingTool)
            return [infoRow(
                kind: .branches,
                id: "ghb-missing",
                title: "devx not installed",
                subtitle: "Install with brew install Myleshen/tap/devx, then reload",
                action: nil,
                trouble: trouble
            )]
        }

        let projects = await devxProjects(devx)
        let target = Self.branchesTarget(query: query, projects: projects)
        let key = target.project.map { "project:\($0)" }
            ?? "cwd:\(cwd())"

        do {
            let context = try await branchListings.value(for: key) { [weak self] in
                guard let self else { throw BranchListingFailure(rows: []) }
                return try await self.loadBranchContext(
                    devx: devx,
                    target: target,
                    projects: projects
                )
            }
            return branchItems(context, filter: target.filter)
        } catch let failure as BranchListingFailure {
            return failure.rows
        } catch {
            return []
        }
    }

    private func loadBranchContext(
        devx: String,
        target: GitHubBranchesTarget,
        projects: [GitHubDevxProject]
    ) async throws -> BranchContext {
        var arguments = ["branches"]
        if let project = target.project { arguments.append(project) }
        arguments.append("--json")
        let result: ProcessResult
        do {
            result = try await run([devx] + arguments, nil, 20)
        } catch {
            throw BranchListingFailure(rows: [infoRow(
                kind: .branches,
                id: "ghb-error",
                title: "Branches are not available",
                subtitle: "devx could not run: \(error.localizedDescription)",
                action: nil
            )])
        }
        guard result.status == 0 else {
            let message = Self.firstLine(
                result.stderrString,
                fallback: "devx exited with status \(result.status)"
            )
            throw BranchListingFailure(rows: branchesFailureRows(
                message: message,
                projects: projects,
                explicitProject: target.project
            ))
        }
        guard let listing = Self.parseBranchListing(result.stdoutString) else {
            throw BranchListingFailure(rows: [infoRow(
                kind: .branches,
                id: "ghb-error",
                title: "Branches are not available",
                subtitle: "Unexpected devx output",
                action: nil
            )])
        }
        let slug = await branchSlug(repository: listing.repository)
        let primary = resolvePrimaryProject(
            explicit: target.project,
            repository: listing.repository,
            projects: projects
        )
        return BranchContext(
            listing: listing,
            slug: slug,
            projectName: target.project,
            primaryProject: primary
        )
    }

    private func devxProjects(_ devx: String) async -> [GitHubDevxProject] {
        do {
            return try await projectsCache.value(for: "projects") { [weak self] in
                guard let self else { throw ProjectListFailure() }
                guard let result = try? await self.run([devx, "project", "list"], nil, 10),
                      result.status == 0 else { throw ProjectListFailure() }
                return Self.parseDevxProjectList(result.stdoutString)
            }
        } catch {
            return []
        }
    }

    private func branchesFailureRows(
        message: String,
        projects: [GitHubDevxProject],
        explicitProject: String?
    ) -> [PluginRow] {
        let lower = message.lowercased()
        if explicitProject == nil,
           lower.contains("not inside a git repository") || lower.contains("not a git repository") {
            let names = projects.map(\.name)
            let subtitle = names.isEmpty
                ? "Run /ghb inside a Git repository or register a project with devx project add"
                : "Type /ghb <project>: \(names.joined(separator: ", "))"
            return [infoRow(
                kind: .branches,
                id: "ghb-no-repo",
                title: "Not inside a Git repository",
                subtitle: subtitle,
                action: nil
            )]
        }
        if lower.contains("unrecognized subcommand") {
            return [infoRow(
                kind: .branches,
                id: "ghb-error",
                title: "Update devx for branch listing",
                subtitle: "The installed devx does not support branches yet",
                action: nil
            )]
        }
        if lower.contains("no project named") {
            return [infoRow(
                kind: .branches,
                id: "ghb-error",
                title: "No matching devx project",
                subtitle: message,
                action: nil
            )]
        }
        return [infoRow(
            kind: .branches,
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
        projects: [GitHubDevxProject]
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

    private func branchItems(_ context: BranchContext, filter: String) -> [PluginRow] {
        let listing = context.listing
        let repoDisplay = PathExpansion.displayPath(listing.repository, home: home())
        let fetchAction = PluginAction(
            id: "fetch",
            title: "Fetch origin",
            kind: "custom",
            value: .object([
                "project": .string(context.projectName ?? ""),
                "dir": .string(listing.repository),
            ])
        )
        var items: [PluginRow] = [
            PluginRow(
                id: "ghb:fetch",
                title: "Fetch origin",
                subtitle: "Fetch and prune from origin",
                icon: .symbol("arrow.clockwise"),
                group: "Repository",
                score: 10_000,
                preview: .text("Fetch and prune origin\n\(listing.repository)"),
                actions: [fetchAction]
            ),
        ]

        func matches(_ branch: String) -> Bool {
            filter.isEmpty || Ranking.score(query: filter, candidate: branch) != nil
        }
        let localSet = Set(listing.local)

        for branch in listing.local where matches(branch) {
            let current = listing.current == branch
            var actions: [PluginAction] = [
                PluginAction(
                    id: "checkout",
                    title: "Checkout",
                    kind: "custom",
                    value: .object([
                        "branch": .string(branch),
                        "dir": .string(listing.repository),
                        "originOnly": .string("false"),
                    ])
                ),
            ]
            actions.append(worktreeAction(
                branch: branch,
                repository: listing.repository,
                primary: context.primaryProject
            ))
            actions.append(copyBranchAction(branch))
            actions.append(openGitHubAction(branch: branch, slug: context.slug))
            items.append(PluginRow(
                id: "ghb:local:\(branch)",
                title: branch,
                subtitle: current ? "Current branch · \(repoDisplay)" : "Local branch · \(repoDisplay)",
                icon: .symbol(current ? "checkmark.circle" : "arrow.triangle.branch"),
                badge: current ? "CURRENT" : nil,
                group: "Local",
                score: current ? 9_200 : 9_000,
                preview: .text("\(branch)\n\nLocal branch\n\(listing.repository)"),
                actions: actions
            ))
        }

        for branch in listing.origin where matches(branch) {
            let originOnly = !localSet.contains(branch)
            var actions: [PluginAction] = [
                PluginAction(
                    id: "checkout",
                    title: originOnly ? "Checkout & Track" : "Checkout",
                    kind: "custom",
                    value: .object([
                        "branch": .string(branch),
                        "dir": .string(listing.repository),
                        "originOnly": .string(originOnly ? "true" : "false"),
                    ])
                ),
            ]
            actions.append(worktreeAction(
                branch: branch,
                repository: listing.repository,
                primary: context.primaryProject
            ))
            actions.append(copyBranchAction(branch))
            actions.append(openGitHubAction(branch: branch, slug: context.slug))
            items.append(PluginRow(
                id: "ghb:origin:\(branch)",
                title: branch,
                subtitle: "origin/\(branch)",
                icon: .symbol("cloud"),
                group: "Origin",
                score: 8_000,
                preview: .text("\(branch)\n\norigin/\(branch)\n\(listing.repository)"),
                actions: actions
            ))
        }
        return items
    }

    private func worktreeAction(branch: String, repository: String, primary: String?) -> PluginAction {
        var value: [String: JSONValue] = [
            "branch": .string(branch),
            "dir": .string(repository),
        ]
        if let primary { value["project"] = .string(primary) }
        return PluginAction(
            id: "create-worktree",
            title: "Create devx worktree",
            kind: "custom",
            value: .object(value)
        )
    }

    private func copyBranchAction(_ branch: String) -> PluginAction {
        PluginAction(id: "copy-branch", title: "Copy Branch Name", kind: "copy_text", value: .string(branch))
    }

    private func openGitHubAction(branch: String, slug: String?) -> PluginAction {
        let value: [String: JSONValue]
        if let slug {
            value = ["url": .string(Self.branchWebURL(slug: slug, branch: branch))]
        } else {
            value = ["error": .string("No GitHub origin remote for this repository")]
        }
        return PluginAction(id: "open-github", title: "Open on GitHub", kind: "custom", value: .object(value))
    }

    private func fetchBranches(
        _ actionValue: JSONValue?,
        host: any GitHubHost
    ) async throws -> PluginInvokeResult {
        guard let devx = resolveTool("devx") else {
            try await host.notify("Install devx to fetch branches")
            return PluginInvokeResult()
        }
        let value = actionValue?.objectValue ?? [:]
        var arguments = ["branches"]
        if let project = value["project"]?.stringValue, !project.isEmpty {
            arguments.append(project)
        }
        arguments += ["--fetch", "--json"]
        let dir = value["dir"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        do {
            let result = try await run([devx] + arguments, dir, 60)
            await branchListings.invalidateAll()
            if result.status == 0 {
                try await host.notify("Fetched origin")
            } else {
                let line = Self.firstLine(
                    result.stderrString,
                    fallback: "devx exited with status \(result.status)"
                )
                try await host.notify("Fetch failed: \(line)")
            }
        } catch {
            await branchListings.invalidateAll()
            try await host.notify("Fetch failed: \(error.localizedDescription)")
        }
        return PluginInvokeResult()
    }

    private func checkoutBranch(
        _ actionValue: JSONValue?,
        host: any GitHubHost
    ) async throws -> PluginInvokeResult {
        guard let value = actionValue?.objectValue,
              let branch = value["branch"]?.stringValue, !branch.isEmpty,
              let dir = value["dir"]?.stringValue, !dir.isEmpty else { return PluginInvokeResult() }
        let originOnly = value["originOnly"]?.stringValue == "true"
        // shortcut: direct execution covers the normal fast-forward switch;
        // conflicts and dirty trees fail loudly instead of opening a terminal.
        let arguments = originOnly
            ? ["git", "checkout", "-b", branch, "--track", "origin/\(branch)"]
            : ["git", "checkout", branch]
        do {
            let result = try await run(arguments, dir, 60)
            await branchListings.invalidateAll()
            if result.status == 0 {
                try await host.notify(
                    originOnly
                        ? "Checked out \(branch) tracking origin/\(branch)"
                        : "Checked out \(branch)"
                )
            } else {
                let line = Self.firstLine(
                    result.stderrString,
                    fallback: "git exited with status \(result.status)"
                )
                try await host.notify("Checkout failed: \(line)")
            }
        } catch {
            await branchListings.invalidateAll()
            try await host.notify("Checkout failed: \(error.localizedDescription)")
        }
        return PluginInvokeResult()
    }

    private static func validatedWorktreeName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
        return name
    }

    private func createWorktree(
        _ actionValue: JSONValue?,
        host: any GitHubHost
    ) async throws -> PluginInvokeResult {
        guard let devx = resolveTool("devx") else {
            try await host.notify("Install devx to create worktrees")
            return PluginInvokeResult()
        }
        guard let value = actionValue?.objectValue,
              let branch = value["branch"]?.stringValue, !branch.isEmpty,
              let dir = value["dir"]?.stringValue, !dir.isEmpty else { return PluginInvokeResult() }
        guard let project = value["project"]?.stringValue, !project.isEmpty else {
            try await host.notify("Repository is not a registered devx project")
            return PluginInvokeResult()
        }
        let defaultName = Self.sanitizedWorktreeName(branch)
        guard let entered = try await host.prompt(
            kind: "text",
            title: "Worktree name for \(branch)",
            placeholder: defaultName
        ) else { return PluginInvokeResult() }
        let trimmed = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = trimmed.isEmpty ? defaultName : trimmed
        guard let worktreeName = Self.validatedWorktreeName(requested) else {
            try await host.notify("Use a single worktree name without / or ..")
            return PluginInvokeResult()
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
                await projectsCache.invalidateAll()
                await branchListings.invalidateAll()
                try await host.notify("Worktree \(worktreeName) created")
            } else {
                let line = Self.firstLine(
                    result.stderrString,
                    fallback: "devx exited with status \(result.status)"
                )
                try await host.notify("Worktree failed: \(line)")
            }
        } catch {
            try await host.notify("Worktree failed: \(error.localizedDescription)")
        }
        return PluginInvokeResult()
    }

    private func openBranchOnGitHub(
        _ actionValue: JSONValue?,
        host: any GitHubHost
    ) async throws -> PluginInvokeResult {
        guard let value = actionValue?.objectValue else { return PluginInvokeResult() }
        if let urlString = value["url"]?.stringValue, !urlString.isEmpty {
            let opened = await openURL(urlString)
            return opened ? PluginInvokeResult() : PluginInvokeResult(ok: false, message: "Could not open URL")
        }
        try await host.notify(
            value["error"]?.stringValue ?? "No GitHub origin remote for this repository"
        )
        return PluginInvokeResult()
    }

    // MARK: - Capability operations (codehost.*)

    public func capabilityPullRequests(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        let repo = try optionalRepo(object)
        let scopeRaw = (object["scope"]?.stringValue ?? "all").lowercased()
        let limit = object["limit"]?.intValue
        guard let gh = resolveTool("gh") else {
            throw JSONRPCError(code: .internalError, message: "GitHub CLI is not installed")
        }
        let fetchLimit = max(1, limit ?? 30)
        var qualifiers: [(String, String)] = []
        switch scopeRaw {
        case "all":
            qualifiers = [
                ("Authored", "--author=@me"),
                ("Review requested", "--review-requested=@me"),
            ]
        case "mine", "authored":
            qualifiers = [("Authored", "--author=@me")]
        case "review", "review-requested", "review_requested":
            qualifiers = [("Review requested", "--review-requested=@me")]
        default:
            throw JSONRPCError(
                code: .invalidParams,
                message: "codehost.pullRequests scope must be mine, review or all"
            )
        }

        let results: [Result<[[String: Any]], ErrorLine>]
        if qualifiers.count == 2 {
            let firstQualifier = qualifiers[0].1
            let secondQualifier = qualifiers[1].1
            async let first = searchPRs(gh, qualifier: firstQualifier, limit: fetchLimit)
            async let second = searchPRs(gh, qualifier: secondQualifier, limit: fetchLimit)
            results = [await first, await second]
        } else {
            results = [await searchPRs(gh, qualifier: qualifiers[0].1, limit: fetchLimit)]
        }

        var rows: [PluginRow] = []
        var seen = Set<String>()
        var firstError: String?
        var anySuccess = false
        for (index, group) in qualifiers.enumerated() {
            switch results[index] {
            case .failure(let error):
                if firstError == nil { firstError = error.message }
            case .success(let entries):
                anySuccess = true
                let filtered: [[String: Any]]
                if let repo {
                    filtered = entries.filter {
                        (($0["repository"] as? [String: Any])?["nameWithOwner"] as? String) == repo
                    }
                } else {
                    filtered = entries
                }
                rows += pullRows(filtered, group: group.0, seen: &seen)
            }
        }
        if !anySuccess, let firstError {
            throw JSONRPCError(code: .internalError, message: firstError)
        }
        if let limit { rows = Array(rows.prefix(max(0, limit))) }
        return .object(["items": .array(rows.map(\.jsonValue))])
    }

    private func searchPRs(_ gh: String, qualifier: String, limit: Int) async -> Result<[[String: Any]], ErrorLine> {
        let args = [
            "search", "prs", qualifier, "--state=open", "--limit", "\(limit)",
            "--json", "number,title,state,url,repository",
        ]
        return await json(gh, args)
    }

    public func capabilityIssues(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        let repo = try optionalRepo(object)
        let scopeRaw = (object["scope"]?.stringValue ?? "assigned").lowercased()
        let limit = max(1, object["limit"]?.intValue ?? 30)
        guard ["mine", "assigned", "all"].contains(scopeRaw) else {
            throw JSONRPCError(
                code: .invalidParams,
                message: "codehost.issues scope must be mine, assigned or all"
            )
        }
        guard let gh = resolveTool("gh") else {
            throw JSONRPCError(code: .internalError, message: "GitHub CLI is not installed")
        }
        if scopeRaw == "all" {
            var target = repo
            if target == nil { target = await repositorySlug(gh) }
            if let target {
                let args = [
                    "issue", "list", "--repo", target, "--state", "all", "--limit", "\(limit)",
                    "--json", "number,title,state,url",
                ]
                switch await json(gh, args) {
                case .failure(let error):
                    throw JSONRPCError(code: .internalError, message: error.message)
                case .success(let entries):
                    let rows = entries.compactMap { entry -> PluginRow? in
                        guard let number = entry["number"] as? Int,
                              let title = entry["title"] as? String,
                              let url = entry["url"] as? String else { return nil }
                        let state = entry["state"] as? String ?? "OPEN"
                        return PluginRow(
                            id: "issue:\(target)#\(number)",
                            title: title,
                            subtitle: "#\(number) · \(target)",
                            icon: .symbol("exclamationmark.circle"),
                            group: target,
                            score: 8_000,
                            preview: .text("\(title)\n\n#\(number) · \(target)\n\(url)"),
                            repo: repoObject(target),
                            ref: refObject(kind: "issue", number: number),
                            state: normalizedState(state),
                            actions: [openAction(url)]
                        )
                    }
                    return .object(["items": .array(rows.map(\.jsonValue))])
                }
            }
        }
        let args = [
            "search", "issues", "--assignee=@me", "--state=open", "--limit", "\(limit)",
            "--json", "number,title,state,url,repository",
        ]
        switch await json(gh, args) {
        case .failure(let error):
            throw JSONRPCError(code: .internalError, message: error.message)
        case .success(let entries):
            let filtered: [[String: Any]]
            if let repo {
                filtered = entries.filter {
                    (($0["repository"] as? [String: Any])?["nameWithOwner"] as? String) == repo
                }
            } else {
                filtered = entries
            }
            let rows = issueRows(filtered)
            return .object(["items": .array(rows.map(\.jsonValue))])
        }
    }

    public func capabilityRepositories(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        let query = (object["query"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, object["limit"]?.intValue ?? 50)
        guard let gh = resolveTool("gh") else {
            throw JSONRPCError(code: .internalError, message: "GitHub CLI is not installed")
        }
        switch await fetchRepositories(gh, limit: limit) {
        case .failure(let error):
            throw JSONRPCError(code: .internalError, message: error.message)
        case .success(let entries):
            let rows = repositoryRows(entries).filter { row in
                guard !query.isEmpty else { return true }
                return Ranking.score(query: query, candidate: "\(row.title) \(row.subtitle ?? "")") != nil
            }
            return .object(["items": .array(Array(rows.prefix(limit)).map(\.jsonValue))])
        }
    }

    public func capabilityNotifications(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        let unreadOnly = object["unreadOnly"]?.boolValue ?? false
        let limit = object["limit"]?.intValue
        guard let gh = resolveTool("gh") else {
            throw JSONRPCError(code: .internalError, message: "GitHub CLI is not installed")
        }
        switch await jsonPages(gh, ["api", "notifications", "--paginate", "--slurp"]) {
        case .failure(let error):
            throw JSONRPCError(code: .internalError, message: error.message)
        case .success(let entries):
            var rows = entries.compactMap(notificationRow)
            if unreadOnly {
                rows = rows.filter { $0.badge == "UNREAD" }
            }
            if let limit { rows = Array(rows.prefix(max(0, limit))) }
            return .object(["items": .array(rows.map(\.jsonValue))])
        }
    }

    public func capabilityOpen(params: JSONValue?) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let rawRepo = object["repo"]?.stringValue,
              let repo = GitHubRepoRef.slug(from: rawRepo) else {
            throw JSONRPCError(code: .invalidParams, message: "codehost.open needs repo as owner/name")
        }
        guard let kind = object["kind"]?.stringValue, !kind.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "codehost.open needs a kind")
        }
        let number = object["number"]?.intValue
            ?? object["number"]?.stringValue.flatMap(Int.init)
        let ref = object["ref"]?.stringValue
        let url: String
        switch kind.lowercased() {
        case "pullrequest", "pull_request", "pr":
            url = number.map { "https://github.com/\(repo)/pull/\($0)" }
                ?? "https://github.com/\(repo)"
        case "issue":
            url = number.map { "https://github.com/\(repo)/issues/\($0)" }
                ?? "https://github.com/\(repo)"
        case "workflowrun", "workflow_run", "run", "actions":
            url = number.map { "https://github.com/\(repo)/actions/runs/\($0)" }
                ?? "https://github.com/\(repo)/actions"
        case "branch", "ref", "tree":
            if let ref, !ref.isEmpty {
                let encoded = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref
                url = "https://github.com/\(repo)/tree/\(encoded)"
            } else {
                url = "https://github.com/\(repo)"
            }
        default:
            url = number.map { "https://github.com/\(repo)/issues/\($0)" }
                ?? "https://github.com/\(repo)"
        }
        let ok = await openURL(url)
        return .object(["ok": .bool(ok)])
    }

    private func optionalRepo(_ object: [String: JSONValue]) throws -> String? {
        guard let raw = object["repo"]?.stringValue, !raw.isEmpty else { return nil }
        guard let slug = GitHubRepoRef.slug(from: raw) else {
            throw JSONRPCError(code: .invalidParams, message: "repo must be owner/name")
        }
        return slug
    }

    // MARK: - Shared

    /// The first `<devx root>/<repo name>` that is an actual git clone.
    private static func localClone(
        for slug: String,
        roots: [GitHubDevxRoot],
        home: String,
        fileExists: (String) -> Bool
    ) -> String? {
        let name = GitHubRepoRef.name(from: slug)
        for root in roots {
            let path = PathExpansion.expand(root.path, home: home) + "/" + name
            if fileExists(path + "/.git") { return path }
        }
        return nil
    }

    private static func truncated(_ text: String, limit: Int = 100) -> String? {
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    private func openAction(_ url: String) -> PluginAction {
        PluginAction(id: "open", title: "Open in browser", kind: "open_url", value: .string(url))
    }

    private func repoObject(_ slug: String) -> JSONValue? {
        guard let normalized = GitHubRepoRef.slug(from: slug) else { return nil }
        let parts = normalized.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return .object([
            "owner": .string(String(parts[0])),
            "name": .string(String(parts[1])),
        ])
    }

    private func refObject(kind: String, number: Int? = nil) -> JSONValue? {
        var object: [String: JSONValue] = ["kind": .string(kind)]
        if let number { object["number"] = .int(number) }
        return .object(object)
    }

    private func normalizedState(_ state: String, draft: Bool = false) -> String {
        if draft { return "draft" }
        switch state.uppercased() {
        case "OPEN": return "open"
        case "MERGED": return "merged"
        default: return "closed"
        }
    }

    private func errorRow(_ message: String) -> PluginRow {
        infoRow(
            kind: .context,
            id: "gh-error",
            title: "GitHub is not available here",
            subtitle: message,
            action: "auth"
        )
    }

    private func missingRow(_ kind: GitHubKind) -> PluginRow {
        let trouble = ProviderRequirements.requirements(forProviderID: "github").first.map(ItemTrouble.missingTool)
        return infoRow(
            kind: kind,
            id: "gh-missing",
            title: "GitHub CLI not installed",
            subtitle: "Install with brew install gh, then reload",
            action: nil,
            trouble: trouble
        )
    }

    private func infoRow(
        kind: GitHubKind,
        id: String,
        title: String,
        subtitle: String,
        action: String?,
        trouble: ItemTrouble? = nil
    ) -> PluginRow {
        var wireTrouble: PluginTrouble?
        if let trouble {
            wireTrouble = PluginTrouble(
                title: trouble.title,
                detail: trouble.detail,
                settingsAnchor: trouble.settingsAnchor
            )
        }
        return PluginRow(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(kind.icon),
            badge: "SETUP",
            group: kind.name,
            score: 1_000,
            trouble: wireTrouble,
            actions: action.map { [
                PluginAction(id: "auth", title: "Run gh auth login", kind: "custom", value: .string($0)),
            ] } ?? []
        )
    }

    private func json(
        _ gh: String,
        _ args: [String],
        cwd: String? = nil
    ) async -> Result<[[String: Any]], ErrorLine> {
        let result: ProcessResult
        do {
            result = try await run([gh] + args, cwd, 12)
        } catch {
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
    public static func flattenPages(_ parsed: Any) -> [[String: Any]]? {
        if let entries = parsed as? [[String: Any]] { return entries }
        if let pages = parsed as? [[[String: Any]]] { return pages.flatMap { $0 } }
        return nil
    }

    private func jsonPages(_ gh: String, _ args: [String]) async -> Result<[[String: Any]], ErrorLine> {
        let result: ProcessResult
        do {
            result = try await run([gh] + args, nil, 20)
        } catch {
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
}
