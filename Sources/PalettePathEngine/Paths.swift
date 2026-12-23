import Darwin
import Foundation
import PaletteCore

public protocol PathEnumerating: Sendable {
    func enumerate(scope: Scope, kind: PathKind) async throws -> [String]
    /// Same walk, but carries the directory flag so callers don't stat again.
    func enumerateEntries(scope: Scope, kind: PathKind) async throws -> [PathEntry]
    /// The bounded walk: stops cleanly at `maxEntries`.
    func enumerateEntries(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> [PathEntry]
    /// Same bounded walk, but says whether the timeout cut it short.
    func walk(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> PathWalk
}

public extension PathEnumerating {
    func enumerate(scope: Scope, kind: PathKind) async throws -> [String] {
        try await enumerateEntries(scope: scope, kind: kind).map(\.path)
    }

    func enumerateEntries(scope: Scope, kind: PathKind) async throws -> [PathEntry] {
        let paths = try await enumerate(scope: scope, kind: kind)
        return paths.compactMap { path in
            guard let isDirectory = PathFilter.inspect(path, expected: kind) else { return nil }
            return PathEntry(path: path, isDirectory: isDirectory)
        }
    }

    func enumerateEntries(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> [PathEntry] {
        Array(try await enumerateEntries(scope: scope, kind: kind).prefix(max(1, maxEntries)))
    }

    /// Enumerators without a timeout of their own are never partial.
    func walk(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> PathWalk {
        PathWalk(entries: try await enumerateEntries(scope: scope, kind: kind, maxEntries: maxEntries))
    }
}

/// One bounded walk's outcome. `partial` means the timeout stopped it early and
/// `entries` holds whatever was collected by then.
public struct PathWalk: Sendable {
    public let entries: [PathEntry]
    public let partial: Bool

    public init(entries: [PathEntry], partial: Bool = false) {
        self.entries = entries
        self.partial = partial
    }
}

public struct PathEntry: Sendable, Hashable {
    public let path: String
    public let isDirectory: Bool

    public init(path: String, isDirectory: Bool) {
        self.path = path
        self.isDirectory = isDirectory
    }
}

public enum PathCanonical {
    public static func canonicalPath(_ path: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(path, &buffer) != nil {
            return String(cString: buffer)
        }
        return (path as NSString).standardizingPath
    }
}

/// Drops entries no launcher should offer: punctuation-only names such as `[`
/// or `]`, control characters, broken symlinks, and the wrong file kind.
public enum PathFilter {
    /// Name checks only, no filesystem access.
    public static func hasUsableName(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard name.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return false
        }
        guard name.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        // Shell artifacts such as "[flags]" and "]" are not browsable paths.
        return !name.hasPrefix("[") && !name.hasSuffix("]")
    }

    /// One stat: returns whether the path is a directory, or nil when unusable.
    public static func inspect(_ path: String, expected: PathKind = .any) -> Bool? {
        guard hasUsableName(path) else { return nil }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return nil
        }
        switch expected {
        case .directories: return isDirectory.boolValue ? true : nil
        case .files: return isDirectory.boolValue ? nil : false
        case .any: return isDirectory.boolValue
        }
    }

    public static func isUsable(_ path: String, expected: PathKind = .any) -> Bool {
        inspect(path, expected: expected) != nil
    }
}

/// Native directory walker. No external binary is spawned: directories are
/// read with `opendir`/`readdir`, types come from `d_type` (with an `lstat`
/// fallback), and each directory's entries are visited breadth-first so a
/// truncated walk still contains the shallow entries.
public final class NativeEnumerator: PathEnumerating {
    /// Past this the launcher cannot rank usefully anyway, so the walk stops.
    public static let defaultMaxEntries = 150_000
    public static let defaultTimeout: TimeInterval = 120

    public let timeout: TimeInterval
    /// Injected in tests to exercise the deadline without sleeping.
    private let now: @Sendable () -> Date

    public init(timeout: TimeInterval = NativeEnumerator.defaultTimeout, now: @escaping @Sendable () -> Date = { Date() }) {
        self.timeout = timeout
        self.now = now
    }

    public func enumerateEntries(scope: Scope, kind: PathKind) async throws -> [PathEntry] {
        try await enumerateEntries(scope: scope, kind: kind, maxEntries: Self.defaultMaxEntries)
    }

    public func enumerateEntries(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> [PathEntry] {
        try await walk(scope: scope, kind: kind, maxEntries: maxEntries).entries
    }

    public func enumerate(scope: Scope, kind: PathKind) async throws -> [String] {
        try await enumerateEntries(scope: scope, kind: kind).map(\.path)
    }

    public func walk(scope: Scope, kind: PathKind, maxEntries: Int) async throws -> PathWalk {
        #if DEBUG
        // The walk blocks in readdir/lstat: never on the main thread.
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif

        let cap = max(1, maxEntries)
        let deadline = now().addingTimeInterval(max(0, timeout))
        let matcher = scope.matcher
        let canReinclude = !scope.include.isEmpty || scope.exclude.contains { $0.hasPrefix("!") }
        let simpleExcludes = canReinclude ? Set<String>() : Set(scope.fdExcludeBasenames)
        let maxDepth = max(1, scope.maxDepth)

        var results: [PathEntry] = []
        results.reserveCapacity(min(cap, 20_000))
        var seen = Set<String>()
        var partial = false

        func timedOut() -> Bool { now() >= deadline }

        var stopped = false
        outer: for root in scope.expandedRoots {
            try Task.checkCancellation()
            guard !stopped, results.count < cap else { break }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let canonicalRoot = PathCanonical.canonicalPath(root)

            // Breadth-first: (directory, depth of that directory, inherited gitignore rules)
            var queue: [(path: String, depth: Int, rules: [GitIgnoreRule])] = [
                (canonicalRoot, 0, []),
            ]
            var head = 0
            while head < queue.count {
                if Task.isCancelled { throw CancellationError() }
                if timedOut() {
                    partial = true
                    Log.shared.warn(
                        "native walk timed out at root=\(canonicalRoot) maxDepth=\(maxDepth) deepest=\(results.count)/\(cap) after \(Int(timeout))s; returning what it collected",
                        source: "paths"
                    )
                    stopped = true
                    break outer
                }
                let current = queue[head]
                head += 1

                let rules: [GitIgnoreRule]
                if scope.respectGitignore {
                    rules = current.rules + GitIgnore.loadRules(directory: current.path)
                } else {
                    rules = []
                }
                guard let listing = Self.readDirectory(current.path) else { continue }

                for item in listing {
                    let name = item.name
                    if name == "." || name == ".." { continue }
                    if !scope.includeHidden, name.hasPrefix(".") { continue }
                    if simpleExcludes.contains(name) { continue }
                    if scope.respectGitignore, name == ".git" { continue }

                    let childPath = current.path == "/" ? "/" + name : current.path + "/" + name
                    let childDepth = current.depth + 1

                    var type: EntryType
                    switch item.type {
                    case UInt8(DT_DIR): type = .directory
                    case UInt8(DT_REG): type = .file
                    case UInt8(DT_LNK):
                        // Type-filtered walks match fd and drop symlinks. `any`
                        // shows a link to a regular file or folder once, but
                        // never descends through a linked folder.
                        guard kind == .any else { continue }
                        var info = stat()
                        guard stat(childPath, &info) == 0 else { continue }
                        if (info.st_mode & S_IFMT) == S_IFDIR {
                            type = .symlinkDirectory
                        } else if (info.st_mode & S_IFMT) == S_IFREG {
                            type = .symlinkFile
                        } else {
                            continue
                        }
                    case UInt8(DT_UNKNOWN):
                        var info = stat()
                        guard lstat(childPath, &info) == 0 else { continue }
                        switch info.st_mode & S_IFMT {
                        case S_IFDIR: type = .directory
                        case S_IFREG: type = .file
                        case S_IFLNK:
                            guard kind == .any else { continue }
                            var target = stat()
                            guard stat(childPath, &target) == 0 else { continue }
                            if (target.st_mode & S_IFMT) == S_IFDIR {
                                type = .symlinkDirectory
                            } else if (target.st_mode & S_IFMT) == S_IFREG {
                                type = .symlinkFile
                            } else {
                                continue
                            }
                        default: continue
                        }
                    default:
                        continue
                    }

                    let isRealDirectory = type == .directory
                    let isDirectoryForScope = isRealDirectory || type == .symlinkDirectory

                    if scope.respectGitignore {
                        if GitIgnore.isIgnored(
                            path: childPath,
                            root: canonicalRoot,
                            isDirectory: isDirectoryForScope,
                            rules: rules
                        ) == true {
                            continue
                        }
                    }

                    let allowed = matcher.allows(
                        path: childPath,
                        isDirectory: isDirectoryForScope,
                        root: canonicalRoot
                    )

                    // A disallowed real directory is only worth entering when
                    // an include/negation rule could re-include something in it.
                    if isRealDirectory, childDepth < maxDepth, allowed || canReinclude {
                        queue.append((childPath, childDepth, rules))
                    }

                    guard allowed else { continue }
                    let matchesKind: Bool
                    switch kind {
                    case .directories: matchesKind = isRealDirectory
                    case .files: matchesKind = type == .file
                    case .any: matchesKind = true
                    }
                    guard matchesKind else { continue }
                    guard PathFilter.hasUsableName(childPath) else { continue }
                    guard seen.insert(childPath).inserted else { continue }

                    if results.count >= cap {
                        Log.shared.warn(
                            "native walk stopped at the \(cap)-entry cap for \(scope.roots.joined(separator: ", "))",
                            source: "paths"
                        )
                        stopped = true
                        break outer
                    }
                    let isDirectoryFlag = isRealDirectory || type == .symlinkDirectory
                    results.append(PathEntry(path: childPath, isDirectory: isDirectoryFlag))
                }
            }
        }

        return PathWalk(entries: results, partial: partial)
    }

    private enum EntryType {
        case directory, file, symlinkDirectory, symlinkFile
    }

    private struct RawEntry {
        let name: String
        let type: UInt8
    }

    /// Reads and sorts one directory. Nil on permission errors and missing dirs.
    private static func readDirectory(_ path: String) -> [RawEntry]? {
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        var entries: [RawEntry] = []
        while let pointer = readdir(dir) {
            var entry = pointer.pointee
            let name = withUnsafePointer(to: &entry.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            entries.append(RawEntry(name: name, type: entry.d_type))
        }
        entries.sort { $0.name < $1.name }
        return entries
    }
}

/// One parsed `.gitignore` line, scoped to the directory that owns the file.
public struct GitIgnoreRule: Equatable, Sendable {
    public let base: String
    public let directoryOnly: Bool
    public let negated: Bool
    private let regex: NSRegularExpression?

    public init?(line rawLine: String, base: String) {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        var negated = false
        if line.hasPrefix("!") {
            negated = true
            line.removeFirst()
        }
        if line.hasPrefix("\\#") || line.hasPrefix("\\!") {
            line.removeFirst()
        }
        if line.hasSuffix("/") {
            line.removeLast()
        }
        guard !line.isEmpty else { return nil }
        let directoryOnly = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/")

        var pattern = line
        var leadingGlobstar = false
        if pattern.hasPrefix("**/") {
            pattern.removeFirst(3)
            leadingGlobstar = true
        }
        let anchored = leadingGlobstar || pattern.hasPrefix("/") || pattern.contains("/")
        if pattern.hasPrefix("/") { pattern.removeFirst() }
        if pattern.hasSuffix("/**") {
            pattern.removeLast(3)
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

        let expression: String
        if leadingGlobstar {
            expression = "^(?:.*/)?" + body + "(?:/.*)?$"
        } else if anchored {
            expression = "^" + body + "(?:/.*)?$"
        } else {
            expression = "(?:^|/)" + body + "$"
        }
        self.base = base
        self.directoryOnly = directoryOnly
        self.negated = negated
        self.regex = try? NSRegularExpression(pattern: expression, options: [])
    }

    /// True when this rule matches the path relative to its base directory.
    public func matches(relativePath: String, isDirectory: Bool) -> Bool {
        if directoryOnly && !isDirectory { return false }
        guard let regex else { return false }
        let range = NSRange(relativePath.startIndex..<relativePath.endIndex, in: relativePath)
        return regex.firstMatch(in: relativePath, options: [], range: range) != nil
    }
}

public enum GitIgnore {
    /// Reads `.gitignore` in `directory` (if any) into rules based there.
    public static func loadRules(directory: String) -> [GitIgnoreRule] {
        let url = URL(fileURLWithPath: directory).appendingPathComponent(".gitignore")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap {
            GitIgnoreRule(line: String($0), base: directory)
        }
    }

    /// Last matching rule wins, like git. Nil means no rule matched.
    /// Rules are ordered from outermost directory to innermost.
    public static func isIgnored(
        path: String,
        root: String,
        isDirectory: Bool,
        rules: [GitIgnoreRule]
    ) -> Bool? {
        var ignored: Bool?
        for rule in rules {
            let scoped: String
            if rule.base == "/" || rule.base == root {
                let prefix = root == "/" ? "/" : root + "/"
                guard path.hasPrefix(prefix) else { continue }
                scoped = String(path.dropFirst(prefix.count))
            } else {
                guard path.hasPrefix(rule.base + "/") else { continue }
                scoped = String(path.dropFirst(rule.base.count + 1))
            }
            guard rule.matches(relativePath: scoped, isDirectory: isDirectory) else { continue }
            ignored = !rule.negated
        }
        return ignored
    }
}
