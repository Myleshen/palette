import Foundation

public enum PathExpansion {
    public static func expand(_ path: String, home: String = NSHomeDirectory()) -> String {
        var value = path
        if value == "~" { return home }
        if value.hasPrefix("~/") {
            value = home + String(value.dropFirst(1))
        }
        return (value as NSString).standardizingPath
    }

    /// `~`-abbreviated path, shared by every provider that shows one.
    public static func displayPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let normalizedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
        if !normalizedHome.isEmpty, path.hasPrefix(normalizedHome + "/") {
            return "~" + path.dropFirst(normalizedHome.count)
        }
        return path
    }

    /// Setup rows point at files that may not exist yet; create an empty one so
    /// the editor opens instead of the panel silently closing.
    public static func ensureFileExists(at path: String) {
        let expanded = expand(path)
        guard !FileManager.default.fileExists(atPath: expanded) else { return }
        let url = URL(fileURLWithPath: expanded)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: expanded, contents: Data())
    }
}

/// What an open action does before it launches. Setup rows opt in with
/// `"create": "true"`; every other missing file is reported, never fabricated.
public enum OpenPathPlan: Equatable, Sendable {
    case open
    case createAndOpen
    case missing(String)

    public static func plan(path: String, exists: Bool, create: Bool) -> OpenPathPlan {
        if exists { return .open }
        if create { return .createAndOpen }
        return .missing("No longer exists at \(path)")
    }

    public var createsFile: Bool { self == .createAndOpen }
}

/// Hiding the panel is only safe once the launch call returned, so a thrown
/// error keeps the panel and its message on screen.
public enum OpenAttempt: Equatable, Sendable {
    case succeeded
    case failed(String)

    public var hidesPanel: Bool { self == .succeeded }
}

/// Which browser an `.openURL` action should use. Decided before AppKit is
/// touched so an uninstalled browser falls back to the default instead of
/// closing the panel and doing nothing.
public enum BrowserOpenPlan: Equatable, Sendable {
    case systemDefault
    case browser(String)
    /// The configured browser is not installed; open in the default and say so.
    case fallback(String)

    public static func plan(browser: String?, installed: Bool) -> BrowserOpenPlan {
        guard let name = browser?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return .systemDefault }
        return installed ? .browser(name) : .fallback(name)
    }
}

/// What happened after trying to open a link in a browser. The panel only hides
/// on `.opened`; every other outcome has a status line the user can read.
public enum URLOpenOutcome: Equatable, Sendable {
    case opened
    /// The requested browser could not take the link; the default opened it.
    case openedInDefault(requested: String)
    /// A web-app window failed; the link opened as a normal browser tab.
    case openedAsTab(browser: String)
    /// Nothing opened. `reason` completes "Could not open the link — …".
    case failed(String)

    public var hidesPanel: Bool { self == .opened }

    public var status: String? {
        switch self {
        case .opened:
            return nil
        case .openedInDefault(let name):
            return "Could not open the link in \(name) — opened in your default browser"
        case .openedAsTab(let browser):
            return "Could not open a web-app window in \(browser) — opened a browser tab instead"
        case .failed(let reason):
            return "Could not open the link — \(reason)"
        }
    }
}

public struct Scope: Equatable, Sendable {
    public var roots: [String]
    public var exclude: [String]
    public var include: [String]
    public var includeHidden: Bool
    public var maxDepth: Int
    public var respectGitignore: Bool

    public init(
        roots: [String],
        exclude: [String] = [],
        include: [String] = [],
        includeHidden: Bool = false,
        maxDepth: Int = 12,
        respectGitignore: Bool = false
    ) {
        self.roots = roots
        self.exclude = Self.homeFilteredExclude(exclude, roots: roots)
        self.include = include
        self.includeHidden = includeHidden
        self.maxDepth = maxDepth
        self.respectGitignore = respectGitignore
    }

    /// A home-rooted scope always carries `homeExcludes`, whatever the config
    /// says: one stalled iCloud folder otherwise outlives the walk timeout and
    /// leaves the index empty.
    private static func homeFilteredExclude(_ exclude: [String], roots: [String]) -> [String] {
        guard roots.contains(where: { PathExpansion.expand($0) == NSHomeDirectory() }) else {
            return exclude
        }
        var present = Set(exclude)
        return exclude + homeExcludes.filter { present.insert($0).inserted }
    }

    public static let defaultExcludes = [
        "node_modules", ".git", ".build", "target", ".next", "dist",
        "Library", ".cache", ".venv", "venv", "__pycache__", "DerivedData",
        "*.app", "*.framework", "*.dSYM",
    ]

    /// Folders a `~` walk never enters by default. Desktop/Documents/Downloads
    /// are iCloud-managed: when a FileProvider stalls, `open(2)` blocks in the
    /// kernel for minutes and one folder times out the whole walk. `Library`
    /// holds the CloudStorage mounts, Containers and the app caches; the bare
    /// basenames catch them too when a config un-excludes `Library`. A scope
    /// that explicitly roots one of them still sees it.
    public static let homeExcludes = [
        "Library", "CloudStorage", "Mobile Documents", "Containers",
        "Desktop", "Documents", "Downloads", "Applications",
        ".Trash", "Movies", "Music", "Pictures",
    ]

    public static let projects = Scope(
        roots: ["~/dev", "~/dot-files"],
        exclude: defaultExcludes,
        maxDepth: 12
    )

    /// The whole home directory; `init` adds `homeExcludes`, so a config that
    /// lists its own excludes cannot stall the walk on an iCloud folder.
    public static let home = Scope(
        roots: ["~"],
        exclude: defaultExcludes,
        maxDepth: 12
    )

    public var expandedRoots: [String] {
        roots.map { PathExpansion.expand($0) }
    }

    /// Paths handed to the native walker's fast basename exclude set, limited
    /// to simple basename patterns.
    public var fdExcludeBasenames: [String] {
        exclude.compactMap { pattern in
            var value = pattern
            if value.hasPrefix("!") { return nil }
            if value.hasPrefix("**/") { value.removeFirst(3) }
            if value.hasSuffix("/**") { value.removeLast(3) }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !value.contains("*"), !value.contains("?"), !value.contains("/") else { return nil }
            return value
        }
    }

    public var matcher: ScopeMatcher { ScopeMatcher(scope: self) }

    public func allows(path: String, isDirectory: Bool) -> Bool {
        matcher.allows(path: path, isDirectory: isDirectory)
    }
}

public struct ScopeMatcher {
    public let scope: Scope
    private let rules: [GlobRule]

    public init(scope: Scope) {
        self.scope = scope
        self.rules = (scope.exclude.map { ($0, false) } + scope.include.map { ($0, true) })
            .compactMap { pattern, isInclude in GlobRule(pattern: pattern, isInclude: isInclude) }
    }

    public func allows(path: String, isDirectory: Bool, root: String? = nil) -> Bool {
        let normalized = (path as NSString).standardizingPath
        var relative = normalized
        if let root {
            let standardizedRoot = (root as NSString).standardizingPath
            if normalized.hasPrefix(standardizedRoot + "/") {
                relative = String(normalized.dropFirst(standardizedRoot.count + 1))
            }
        }

        var allowed = true
        for rule in rules where rule.matches(relative, isDirectory: isDirectory) {
            allowed = rule.isInclude
        }
        return allowed
    }
}

public struct GlobRule: Equatable {
    public let pattern: String
    public let isInclude: Bool
    public let directoryOnly: Bool
    public let regex: NSRegularExpression?

    public init?(pattern rawPattern: String, isInclude: Bool) {
        var pattern = rawPattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty, !pattern.hasPrefix("#") else { return nil }

        if pattern.hasPrefix("!") {
            pattern.removeFirst()
            self.isInclude = true
        } else {
            self.isInclude = isInclude
        }

        if pattern.hasSuffix("/") {
            pattern.removeLast()
            directoryOnly = true
        } else {
            directoryOnly = false
        }

        if pattern.hasPrefix("/") {
            pattern.removeFirst()
        }

        var leadingGlobstar = false
        if pattern.hasPrefix("**/") {
            pattern.removeFirst(3)
            leadingGlobstar = true
        }

        var body = ""
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let character = pattern[index]
            if character == "*" {
                let next = pattern.index(after: index)
                if next < pattern.endIndex, pattern[next] == "*" {
                    body += ".*"
                    index = pattern.index(after: next)
                    continue
                }
                body += "[^/]*"
                index = next
                continue
            }
            if character == "?" {
                body += "[^/]"
                index = pattern.index(after: index)
                continue
            }
            if "\\^$.|+()[]{}".contains(character) {
                body += "\\" + String(character)
            } else {
                body.append(character)
            }
            index = pattern.index(after: index)
        }

        self.pattern = pattern
        let anchored = leadingGlobstar || pattern.contains("/")
        let expression: String
        if leadingGlobstar {
            expression = "^(?:.*/)?" + body + "$"
        } else if anchored {
            expression = "^" + body + "$"
        } else {
            expression = "(?:^|/)" + body + "(?:/|$)"
        }
        self.regex = try? NSRegularExpression(pattern: expression, options: [.caseInsensitive])
    }

    public func matches(_ path: String, isDirectory: Bool) -> Bool {
        if directoryOnly && !isDirectory { return false }
        guard let regex else { return false }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        return regex.firstMatch(in: path, options: [], range: range) != nil
    }
}
