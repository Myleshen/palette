import Foundation
import PaletteCore
import PalettePluginSDK
import TOMLKit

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

/// The GitHub family, one trigger per kind, all served by the one plugin so
/// `/ghr` never pays for a `/ghp` lookup.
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

    /// Rail order: overview, PRs, issues, actions, notifications,
    /// repositories, branches.
    public static let manifestOrder: [GitHubKind] = [
        .context, .pulls, .issues, .actions, .notifications, .repos, .branches,
    ]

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
    public var keywords: [String] {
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

    /// The context provider kept its historical id so frecency survives there;
    /// the plugin manifest now supplies the id for the whole family.
    public var id: String { self == .context ? "github" : trigger }

    public init?(trigger: String) {
        let key = trigger.lowercased()
        switch key {
        case "gh", "github", "code": self = .context
        case "ghr": self = .repos
        case "ghp": self = .pulls
        case "ghi": self = .issues
        case "gha": self = .actions
        case "ghn": self = .notifications
        case "ghb": self = .branches
        default: return nil
        }
    }

    public static func resolve(trigger: String?, capability: String?) -> GitHubKind {
        if let trigger, let kind = GitHubKind(trigger: trigger) { return kind }
        if capability?.lowercased() == "codehost" { return .context }
        return .context
    }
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

/// The `[[roots]]` blocks of devx's config, read by the plugin itself.
public struct GitHubDevxRoot: Equatable, Sendable {
    public var name: String
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public enum GitHubDevxConfig {
    public static func roots(from toml: String) -> [GitHubDevxRoot] {
        guard let table = try? TOMLTable(string: toml),
              let entries = table["roots"]?.array else { return [] }
        return entries.compactMap { value in
            guard let row = value.table,
                  let name = row["name"]?.string,
                  let path = row["path"]?.string,
                  !name.isEmpty, !path.isEmpty else { return nil }
            return GitHubDevxRoot(name: name, path: path)
        }
    }

    public static func load(from url: URL) -> [GitHubDevxRoot] {
        guard let toml = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return roots(from: toml)
    }

    public static func defaultURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: PathExpansion.expand("~/.config/devx/config.toml", home: home))
    }
}

/// The exact JSON contract of `devx branches --json`.
public struct GitHubBranchesListing: Equatable, Sendable {
    public var repository: String
    public var current: String?
    public var local: [String]
    public var origin: [String]

    public init(repository: String, current: String?, local: [String], origin: [String]) {
        self.repository = repository
        self.current = current
        self.local = local
        self.origin = origin
    }
}

/// `/ghb [project] [filter]`, resolved against the registered devx projects.
public struct GitHubBranchesTarget: Equatable, Sendable {
    public var project: String?
    public var filter: String

    public init(project: String?, filter: String) {
        self.project = project
        self.filter = filter
    }
}

/// One `devx project list` row: `name<TAB>path<TAB>primary project name`.
public struct GitHubDevxProject: Equatable, Sendable {
    public var name: String
    public var path: String
    public var primary: String

    public init(name: String, path: String, primary: String) {
        self.name = name
        self.path = path
        self.primary = primary
    }
}

/// Host services the GitHub plugin needs. The executable adapts this to
/// `PluginContext`; tests use an in-memory double.
public protocol GitHubHost: Sendable {
    func openTerminal(command: [String], cwd: String?) async throws -> Bool
    func notify(_ message: String) async throws
    func confirm(title: String, message: String?) async throws -> Bool
    func prompt(kind: String, title: String, placeholder: String?) async throws -> String?
}
