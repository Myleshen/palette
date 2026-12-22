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
        }
    }
}

public struct PalettePluginInstallResult: Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var directory: URL
    public var replaced: Bool

    public init(id: String, name: String, version: String, directory: URL, replaced: Bool) {
        self.id = id
        self.name = name
        self.version = version
        self.directory = directory
        self.replaced = replaced
    }
}

public enum PalettePluginInstaller {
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

    public static func validateRef(_ ref: String) throws -> String {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else {
            throw PalettePluginInstallerError.invalidSpec("invalid --ref value")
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

        // With --ref, resolve the branch/tag first so a typo fails fast with a
        // clear message instead of a clone that dies while upload-pack waits.
        if let validatedRef {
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

        let checkout = tempRoot.appendingPathComponent("checkout", isDirectory: true)
        var arguments = ["git", "clone", "--depth", "1"]
        if let validatedRef {
            arguments.append(contentsOf: ["--branch", validatedRef])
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
        let existed = fm.fileExists(atPath: target.path)
        if existed && !force {
            throw PalettePluginInstallerError.alreadyInstalled(id: manifest.id, path: target.path)
        }

        // Keep the installed directory clean and avoid leaking remote URLs or
        // tokens that may live in .git/config.
        try? fm.removeItem(at: validationDirectory.appendingPathComponent(".git"))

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
            if let backup, !fm.fileExists(atPath: target.path) {
                try? fm.moveItem(at: backup, to: target)
            }
            throw PalettePluginInstallerError.ioFailed("could not replace plugin: \(error.localizedDescription)")
        }

        return PalettePluginInstallResult(
            id: manifest.id,
            name: manifest.name,
            version: manifest.version,
            directory: target,
            replaced: existed
        )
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
