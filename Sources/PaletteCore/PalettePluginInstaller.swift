import Foundation
import TOMLKit

public enum PalettePluginInstallerError: Error, LocalizedError, Equatable, Sendable {
    case invalidSpec(String)
    case gitMissing
    case cloneFailed(String)
    case manifestMissing
    case manifestInvalid(String)
    case entryMissing(String)
    case entryNotExecutable(String)
    case alreadyInstalled(id: String, path: String)
    case ioFailed(String)
    case unsafeSymlink(String)
    case sourceMissing(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSpec(let message):
            return message
        case .gitMissing:
            return "git is required to install plugins but was not found"
        case .cloneFailed(let message):
            return "git clone failed: \(message)"
        case .manifestMissing:
            return "Repository root has no plugin.toml"
        case .manifestInvalid(let message):
            return "Invalid plugin manifest: \(message)"
        case .entryMissing(let path):
            return "Plugin entry executable not found: \(path)"
        case .entryNotExecutable(let path):
            return "Plugin entry is not executable: \(path)"
        case .alreadyInstalled(let id, let path):
            return "Plugin '\(id)' is already installed at \(path) (use --force to replace)"
        case .ioFailed(let message):
            return message
        case .unsafeSymlink(let message):
            return "Unsafe symlink in plugin repository: \(message)"
        case .sourceMissing(let path):
            return "Plugin directory not found: \(path)"
        }
    }
}

public struct PalettePluginInstallResult: Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var directory: URL
    public var replaced: Bool
    /// Resolved commit installed from git, when the source was a repository.
    public var commit: String?

    public init(
        id: String,
        name: String,
        version: String,
        directory: URL,
        replaced: Bool,
        commit: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.directory = directory
        self.replaced = replaced
        self.commit = commit
    }
}

public struct PalettePluginLinkResult: Equatable, Sendable {
    public var id: String
    public var linkURL: URL
    public var sourceURL: URL

    public init(id: String, linkURL: URL, sourceURL: URL) {
        self.id = id
        self.linkURL = linkURL
        self.sourceURL = sourceURL
    }
}

/// Last install record kept in `$XDG_STATE_HOME/palette/plugin-installs.json` (0600).
public struct PluginInstallRecord: Codable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var commit: String?
    public var ref: String?
    public var source: String?
    public var installedAt: String

    public init(
        id: String,
        version: String,
        commit: String? = nil,
        ref: String? = nil,
        source: String? = nil,
        installedAt: String
    ) {
        self.id = id
        self.version = version
        self.commit = commit
        self.ref = ref
        self.source = source
        self.installedAt = installedAt
    }
}

public enum PalettePluginInstaller {
    public static let installRecordsFileName = "plugin-installs.json"

    public static func installRecordsFile(paths: PalettePaths) -> URL {
        paths.stateDir.appendingPathComponent(installRecordsFileName)
    }

    /// Reads the recorded install metadata. Returns an empty map when the file
    /// does not exist; throws when it exists but cannot be decoded.
    public static func installRecords(paths: PalettePaths) throws -> [String: PluginInstallRecord] {
        let url = installRecordsFile(paths: paths)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String: PluginInstallRecord].self, from: data)
    }

    /// Accepts `git+<url>` and returns the URL passed to `git clone`.
    /// Only ordinary transports are allowed: `https://`, `ssh://`, `file://`,
    /// scp-style `git@host:path`, and an absolute local path. Git's
    /// command-executing remote helpers (`ext::...`) and option-like values
    /// are rejected.
    public static func gitURL(from spec: String) throws -> String {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("git+") else {
            throw PalettePluginInstallerError.invalidSpec("install requires git+<url>")
        }
        let url = String(trimmed.dropFirst("git+".count))
        guard !url.isEmpty else {
            throw PalettePluginInstallerError.invalidSpec("missing URL after git+")
        }
        guard !url.hasPrefix("-") else {
            throw PalettePluginInstallerError.invalidSpec("git URL must not start with '-'")
        }
        guard !url.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw PalettePluginInstallerError.invalidSpec("git URL must not contain control characters")
        }
        let lower = url.lowercased()
        let schemePrefixes = ["https://", "ssh://", "file://"]
        if let scheme = schemePrefixes.first(where: { lower.hasPrefix($0) }) {
            let rest = url.dropFirst(scheme.count)
            guard !rest.isEmpty, rest.first != "-" else {
                throw PalettePluginInstallerError.invalidSpec(
                    "git URL must use https://, ssh://, file://, git@host:path, or an absolute path"
                )
            }
            return url
        }
        if url.hasPrefix("git@") {
            guard let colon = url.firstIndex(of: ":"),
                  url.distance(from: url.startIndex, to: colon) > 4,
                  url.index(after: colon) < url.endIndex,
                  !url[url.index(after: colon)...].isEmpty else {
                throw PalettePluginInstallerError.invalidSpec("git@ URL needs a host and repository path")
            }
            return url
        }
        if url.hasPrefix("/") {
            return url
        }
        throw PalettePluginInstallerError.invalidSpec(
            "git URL must use https://, ssh://, file://, git@host:path, or an absolute path"
        )
    }

    /// Branch, tag or full/abbreviated commit hash. Rejects option-like values
    /// and git revision syntax that could be misread as a path or ref range.
    public static func validateRef(_ ref: String) throws -> String {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-+")
        guard !trimmed.isEmpty,
              trimmed.count <= 256,
              !trimmed.hasPrefix("-"),
              !trimmed.hasPrefix("/"),
              !trimmed.hasSuffix("/"),
              !trimmed.hasSuffix("."),
              !trimmed.contains(".."),
              !trimmed.contains("//"),
              !trimmed.contains("@{"),
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw PalettePluginInstallerError.invalidSpec("invalid --ref value")
        }
        for component in trimmed.split(separator: "/") {
            if component.hasPrefix(".") || component.hasSuffix(".lock") {
                throw PalettePluginInstallerError.invalidSpec("invalid --ref value")
            }
        }
        return trimmed
    }

    /// Clones `spec` into a temp directory, validates `plugin.toml`, and
    /// installs the repo root as `plugins/<id>/`. Never launches the plugin.
    public static func install(
        spec: String,
        ref: String? = nil,
        force: Bool = false,
        pluginsDirectory: URL? = nil,
        paths: PalettePaths? = nil
    ) async throws -> PalettePluginInstallResult {
        let url = try gitURL(from: spec)
        var validatedRef: String?
        if let ref {
            validatedRef = try validateRef(ref)
        }

        let resolvedPaths = paths ?? PalettePaths.resolve()
        let pluginsDir = pluginsDirectory ?? resolvedPaths.pluginsDir
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        } catch {
            throw PalettePluginInstallerError.ioFailed("could not create plugins directory \(pluginsDir.path): \(error.localizedDescription)")
        }

        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("palette-plugin-install-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        } catch {
            throw PalettePluginInstallerError.ioFailed("could not create temp directory: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: tempRoot) }

        let checkout = tempRoot.appendingPathComponent("checkout", isDirectory: true)
        let commitOnly = validatedRef.map(isCommitHash) ?? false

        if let validatedRef, !commitOnly {
            // With --ref, resolve the branch/tag first so a typo fails fast with a
            // clear message instead of a clone that dies while upload-pack waits.
            let check = try await runGit(
                ["git", "ls-remote", "--exit-code", "--heads", "--tags", "--", url, validatedRef],
                timeout: 30
            )
            if check.timedOut {
                throw PalettePluginInstallerError.cloneFailed("timed out checking ref \(validatedRef)")
            }
            guard check.status == 0 else {
                if check.status == 2 {
                    throw PalettePluginInstallerError.cloneFailed("ref '\(validatedRef)' not found")
                }
                let detail = lastLine(check.stderrString) ?? lastLine(check.stdoutString) ?? "exit status \(check.status)"
                throw PalettePluginInstallerError.cloneFailed(detail)
            }
        }

        var arguments = ["git", "clone"]
        if commitOnly {
            arguments.append("--no-checkout")
        } else {
            arguments.append(contentsOf: ["--depth", "1"])
            if let validatedRef {
                arguments.append(contentsOf: ["--branch", validatedRef])
            }
        }
        arguments.append(contentsOf: ["--", url, checkout.path])

        let result = try await runGit(arguments, timeout: 120)
        if result.timedOut {
            throw PalettePluginInstallerError.cloneFailed("timed out")
        }
        guard result.status == 0 else {
            let detail = lastLine(result.stderrString) ?? lastLine(result.stdoutString) ?? "exit status \(result.status)"
            throw PalettePluginInstallerError.cloneFailed(detail)
        }
        if commitOnly, let validatedRef {
            let checkoutResult = try await runGit(
                ["git", "-C", checkout.path, "checkout", "--detach", validatedRef],
                timeout: 60
            )
            if checkoutResult.timedOut {
                throw PalettePluginInstallerError.cloneFailed("timed out checking out commit \(validatedRef)")
            }
            guard checkoutResult.status == 0 else {
                throw PalettePluginInstallerError.cloneFailed("commit '\(validatedRef)' not found")
            }
        }
        let commit = await resolveHeadCommit(in: checkout)

        try validateNoEscapingSymlinks(in: checkout)

        let manifestURL = checkout.appendingPathComponent(PluginManifestLoader.manifestFileName)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: manifestURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw PalettePluginInstallerError.manifestMissing
        }

        // The manifest loader requires the directory name to equal the plugin
        // id, so read the id first and give the checkout that name before
        // validating everything else.
        let manifestText: String
        do {
            manifestText = try String(contentsOf: manifestURL, encoding: .utf8)
        } catch {
            throw PalettePluginInstallerError.manifestInvalid("could not read plugin.toml: \(error.localizedDescription)")
        }
        let table: TOMLTable
        do {
            table = try TOMLTable(string: manifestText)
        } catch {
            throw PalettePluginInstallerError.manifestInvalid("invalid TOML in plugin.toml")
        }
        let declaredID = table["id"]?.string
        var validationDirectory = checkout
        if let declaredID, isValidPluginID(declaredID) {
            let named = tempRoot.appendingPathComponent(declaredID, isDirectory: true)
            do {
                try fm.moveItem(at: checkout, to: named)
            } catch {
                throw PalettePluginInstallerError.ioFailed("could not prepare plugin directory: \(error.localizedDescription)")
            }
            validationDirectory = named
        }

        let loadResult = PluginManifestLoader.load(fromDirectory: validationDirectory)
        guard loadResult.isValid, let manifest = loadResult.manifest else {
            let diagnostics = loadResult.diagnostics.filter { $0.level == .error }.map(\.rendered)
            let detail = diagnostics.isEmpty ? "validation failed" : diagnostics.joined(separator: "; ")
            throw PalettePluginInstallerError.manifestInvalid(detail)
        }
        guard manifest.id == validationDirectory.lastPathComponent else {
            throw PalettePluginInstallerError.manifestInvalid("plugin id \"\(manifest.id)\" must match its directory name")
        }
        guard manifest.protocolVersion == 1 else {
            throw PalettePluginInstallerError.manifestInvalid("unsupported protocol version \(manifest.protocolVersion)")
        }
        guard let entryURL = manifest.resolvedEntryURL else {
            throw PalettePluginInstallerError.entryMissing("(empty entry)")
        }
        var entryIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: entryURL.path, isDirectory: &entryIsDirectory), !entryIsDirectory.boolValue else {
            throw PalettePluginInstallerError.entryMissing(entryURL.path)
        }
        guard fm.isExecutableFile(atPath: entryURL.path) else {
            throw PalettePluginInstallerError.entryNotExecutable(entryURL.path)
        }

        let target = pluginsDir.appendingPathComponent(manifest.id, isDirectory: true)
        let existed = entryExists(at: target.path)
        if existed && !force {
            throw PalettePluginInstallerError.alreadyInstalled(id: manifest.id, path: target.path)
        }

        // Keep the installed directory clean and avoid leaking remote URLs or
        // tokens that may live in .git/config.
        try? fm.removeItem(at: validationDirectory.appendingPathComponent(".git"))
        try validateNoEscapingSymlinks(in: validationDirectory)

        let staging = pluginsDir.appendingPathComponent(".palette-install-\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.copyItem(at: validationDirectory, to: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw PalettePluginInstallerError.ioFailed("could not stage plugin: \(error.localizedDescription)")
        }
        let stagingEntryRelative = relativeEntryPath(manifest, in: validationDirectory)
        if !stagingEntryRelative.isEmpty {
            guard fm.isExecutableFile(atPath: staging.appendingPathComponent(stagingEntryRelative).path) else {
                try? fm.removeItem(at: staging)
                throw PalettePluginInstallerError.entryNotExecutable(entryURL.path)
            }
        }

        var backup: URL?
        do {
            if existed {
                let backupURL = pluginsDir.appendingPathComponent(".palette-backup-\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
                try fm.moveItem(at: target, to: backupURL)
                backup = backupURL
            }
            do {
                try fm.moveItem(at: staging, to: target)
            } catch {
                if let backup {
                    try? fm.moveItem(at: backup, to: target)
                }
                try? fm.removeItem(at: staging)
                throw PalettePluginInstallerError.ioFailed("could not move plugin into place: \(error.localizedDescription)")
            }
            if let backup {
                try? fm.removeItem(at: backup)
            }
        } catch let error as PalettePluginInstallerError {
            throw error
        } catch {
            try? fm.removeItem(at: staging)
            if let backup, !entryExists(at: target.path) {
                try? fm.moveItem(at: backup, to: target)
            }
            throw PalettePluginInstallerError.ioFailed("could not replace plugin: \(error.localizedDescription)")
        }

        let record = PluginInstallRecord(
            id: manifest.id,
            version: manifest.version,
            commit: commit,
            ref: validatedRef,
            source: url,
            installedAt: ISO8601DateFormatter().string(from: Date())
        )
        try recordInstall(record, paths: resolvedPaths)

        return PalettePluginInstallResult(
            id: manifest.id,
            name: manifest.name,
            version: manifest.version,
            directory: target,
            replaced: existed,
            commit: commit
        )
    }

    /// Symlinks a local plugin directory into `plugins/<id>` for development.
    /// Validates the manifest first and atomically replaces an existing entry
    /// only with `force`.
    public static func link(
        pluginDirectory: URL,
        force: Bool = false,
        pluginsDirectory: URL? = nil,
        paths: PalettePaths? = nil
    ) throws -> PalettePluginLinkResult {
        let fm = FileManager.default
        let source = pluginDirectory.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PalettePluginInstallerError.sourceMissing(source.path)
        }
        let loadResult = PluginManifestLoader.load(fromDirectory: source)
        guard loadResult.isValid, let manifest = loadResult.manifest else {
            let diagnostics = loadResult.diagnostics.filter { $0.level == .error }.map(\.rendered)
            let detail = diagnostics.isEmpty ? "validation failed" : diagnostics.joined(separator: "; ")
            throw PalettePluginInstallerError.manifestInvalid(detail)
        }
        guard manifest.id == source.lastPathComponent else {
            throw PalettePluginInstallerError.manifestInvalid("plugin id \"\(manifest.id)\" must match its directory name")
        }
        let resolvedPaths = paths ?? PalettePaths.resolve()
        let pluginsDir = pluginsDirectory ?? resolvedPaths.pluginsDir
        do {
            try fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        } catch {
            throw PalettePluginInstallerError.ioFailed("could not create plugins directory \(pluginsDir.path): \(error.localizedDescription)")
        }
        let target = pluginsDir.appendingPathComponent(manifest.id, isDirectory: true)
        let sourcePath = source.standardizedFileURL.path
        let targetPath = target.standardizedFileURL.path
        guard sourcePath != targetPath else {
            throw PalettePluginInstallerError.ioFailed("Plugin directory \(source.path) is already the installed plugins directory entry")
        }
        let existed = entryExists(at: target.path)
        if existed && !force {
            throw PalettePluginInstallerError.alreadyInstalled(id: manifest.id, path: target.path)
        }

        let sourceResolved = source.resolvingSymlinksInPath().standardizedFileURL
        let staging = pluginsDir.appendingPathComponent(".palette-link-\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createSymbolicLink(atPath: staging.path, withDestinationPath: sourceResolved.path)
        } catch {
            throw PalettePluginInstallerError.ioFailed("could not create plugin link: \(error.localizedDescription)")
        }
        var backup: URL?
        do {
            if existed {
                let backupURL = pluginsDir.appendingPathComponent(".palette-backup-\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
                try fm.moveItem(at: target, to: backupURL)
                backup = backupURL
            }
            do {
                try fm.moveItem(at: staging, to: target)
            } catch {
                if let backup {
                    try? fm.moveItem(at: backup, to: target)
                }
                try? fm.removeItem(at: staging)
                throw PalettePluginInstallerError.ioFailed("could not move plugin link into place: \(error.localizedDescription)")
            }
            if let backup {
                try? fm.removeItem(at: backup)
            }
        } catch let error as PalettePluginInstallerError {
            throw error
        } catch {
            try? fm.removeItem(at: staging)
            if let backup, !entryExists(at: target.path) {
                try? fm.moveItem(at: backup, to: target)
            }
            throw PalettePluginInstallerError.ioFailed("could not replace plugin link: \(error.localizedDescription)")
        }
        return PalettePluginLinkResult(id: manifest.id, linkURL: target, sourceURL: sourceResolved)
    }

    private static func recordInstall(_ record: PluginInstallRecord, paths: PalettePaths) throws {
        let fm = FileManager.default
        let file = installRecordsFile(paths: paths)
        do {
            try fm.createDirectory(at: paths.stateDir, withIntermediateDirectories: true)
            var records = (try? installRecords(paths: paths)) ?? [:]
            records[record.id] = record
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            throw PalettePluginInstallerError.ioFailed(
                "plugin installed, but could not record install metadata at \(file.path): \(error.localizedDescription)"
            )
        }
    }

    private static func isCommitHash(_ ref: String) -> Bool {
        guard (7...40).contains(ref.count) else { return false }
        return ref.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (value >= 48 && value <= 57) || (value >= 65 && value <= 70) || (value >= 97 && value <= 102)
        }
    }

    private static func resolveHeadCommit(in checkout: URL) async -> String? {
        guard let result = try? await runGit(["git", "-C", checkout.path, "rev-parse", "HEAD"], timeout: 15),
              result.status == 0 else { return nil }
        let head = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCommitHash(head), head.count == 40 else { return nil }
        return head.lowercased()
    }

    /// Rejects symlinks in the checked-out tree whose target resolves outside
    /// the plugin directory, so a repository cannot smuggle in links to
    /// `~/.ssh` or other host files during install.
    private static func validateNoEscapingSymlinks(in root: URL) throws {
        let fm = FileManager.default
        let rootResolved = root.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPath = rootResolved.hasSuffix("/") ? String(rootResolved.dropLast()) : rootResolved
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else { return }
        for case let url as URL in enumerator {
            if url.lastPathComponent == ".git" {
                enumerator.skipDescendants()
                continue
            }
            let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
            guard isLink else { continue }
            let targetResolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            let targetPath = targetResolved.hasSuffix("/") ? String(targetResolved.dropLast()) : targetResolved
            guard targetPath.hasPrefix(rootPath + "/") else {
                let raw = url.path.hasPrefix(rootPath + "/") ? String(url.path.dropFirst(rootPath.count + 1)) : url.path
                let destination = (try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? targetResolved
                throw PalettePluginInstallerError.unsafeSymlink("\(raw) -> \(destination) escapes the plugin directory")
            }
        }
    }

    /// `FileManager.fileExists` follows symlinks and misses dangling links;
    /// lstat catches anything occupying the path name.
    private static func entryExists(at path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func runGit(_ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult {
        do {
            return try await ProcessRunner.run(arguments, timeout: timeout)
        } catch let error as ProviderError {
            if case .toolMissing = error {
                throw PalettePluginInstallerError.gitMissing
            }
            throw PalettePluginInstallerError.cloneFailed(error.localizedDescription)
        } catch {
            throw PalettePluginInstallerError.cloneFailed(error.localizedDescription)
        }
    }

    private static func isValidPluginID(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard let first = id.unicodeScalars.first,
              "abcdefghijklmnopqrstuvwxyz0123456789".unicodeScalars.contains(first) else {
            return false
        }
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func relativeEntryPath(_ manifest: PluginManifest, in directory: URL) -> String {
        guard let entry = manifest.resolvedEntryURL else { return "" }
        let dirPath = directory.standardizedFileURL.path
        let entryPath = entry.standardizedFileURL.path
        if entryPath.hasPrefix(dirPath + "/") {
            return String(entryPath.dropFirst(dirPath.count + 1))
        }
        return ""
    }

    private static func lastLine(_ text: String) -> String? {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last(where: { !$0.isEmpty })
    }
}
