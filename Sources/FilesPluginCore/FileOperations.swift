import Foundation
import PaletteCore

/// Why a files-plugin action refused or failed. Messages are user-facing and
/// safe to show in a notification or status line.
public enum FileOperationError: Error, Equatable, LocalizedError, Sendable {
    case invalidPath(String)
    case notFound(String)
    case unsupportedItem(String)
    case invalidName(String)
    case notDirectory(String)
    case conflict(String)
    case invalidDestination(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return "Not a valid local path: \(path)"
        case .notFound(let path):
            return "No longer exists: \(path)"
        case .unsupportedItem(let path):
            return "Not a file or folder: \(path)"
        case .invalidName(let message):
            return message
        case .notDirectory(let path):
            return "Not an existing folder: \(path)"
        case .conflict(let name):
            return "An item named “\(name)” already exists"
        case .invalidDestination(let message):
            return message
        case .failed(let message):
            return message
        }
    }
}

/// How a collision picks the next free name. `.copy` always appends ` copy`
/// (duplicate); `.copyOnCollision` keeps the original name when free and adds
/// ` copy` on collision; `.numbered` keeps the original name first, then ` 2`, ` 3`.
public enum FileOperationNaming: Equatable, Sendable {
    case copy
    case copyOnCollision
    case numbered
}

/// Safe, deterministic local file operations for the files plugin. Every
/// operation validates the source and destination, never overwrites an
/// existing item, and uses FileManager only (no shell interpolation).
public enum FileOperations {
    // MARK: - Validation

    /// Accepts an absolute, standardized path to a real existing file, folder
    /// or symlink target; rejects relative paths, `..` escapes, root and
    /// special files.
    public static func validateSource(
        _ path: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard !path.isEmpty, !path.contains("\0") else {
            throw FileOperationError.invalidPath(path)
        }
        guard path.hasPrefix("/"), path != "/", !path.hasSuffix("/"), !path.contains("//") else {
            throw FileOperationError.invalidPath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0 == "." || $0 == ".." }) else {
            throw FileOperationError.invalidPath(path)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw FileOperationError.notFound(path)
        }
        let attributes = try? fileManager.attributesOfItem(atPath: path)
        let type = attributes?[.type] as? FileAttributeType
        guard type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink else {
            throw FileOperationError.unsupportedItem(path)
        }
        return URL(fileURLWithPath: path, isDirectory: isDirectory.boolValue)
    }

    /// One path component only: non-empty, no slash, no `.`/`..`, no NUL or
    /// line break, and within the usual 255-byte filesystem limit.
    public static func validateName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw FileOperationError.invalidName("Name cannot be empty")
        }
        guard !name.contains("/") else {
            throw FileOperationError.invalidName("Name cannot contain /")
        }
        guard !name.contains("\0"), name.rangeOfCharacter(from: .newlines) == nil else {
            throw FileOperationError.invalidName("Name contains an invalid character")
        }
        guard name != ".", name != ".." else {
            throw FileOperationError.invalidName("Name cannot be . or ..")
        }
        guard name.utf8.count <= 255 else {
            throw FileOperationError.invalidName("Name is too long")
        }
        return name
    }

    /// Expands `~` and requires an existing directory.
    public static func validateDestinationDirectory(
        _ raw: String,
        home: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw FileOperationError.invalidPath(raw)
        }
        let expanded = PathExpansion.expand(trimmed, home: home)
        guard expanded.hasPrefix("/") else {
            throw FileOperationError.invalidPath(raw)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw FileOperationError.notDirectory(trimmed)
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    // MARK: - Naming

    /// Splits a display name into stem and extension. Directories keep their
    /// whole name, and dotfiles such as `.env` are not split.
    static func splitName(_ name: String, isDirectory: Bool) -> (stem: String, ext: String) {
        guard !isDirectory else { return (name, "") }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        guard !ext.isEmpty, !stem.isEmpty, stem != "." else { return (name, "") }
        return (stem, "." + ext)
    }

    static func candidateName(
        _ name: String,
        isDirectory: Bool,
        style: FileOperationNaming,
        attempt: Int
    ) -> String {
        let (stem, ext) = splitName(name, isDirectory: isDirectory)
        switch style {
        case .copy:
            if attempt == 1 { return "\(stem) copy\(ext)" }
            return "\(stem) copy \(attempt)\(ext)"
        case .copyOnCollision:
            if attempt == 1 { return name }
            if attempt == 2 { return "\(stem) copy\(ext)" }
            return "\(stem) copy \(attempt - 1)\(ext)"
        case .numbered:
            if attempt == 1 { return name }
            return "\(stem) \(attempt)\(ext)"
        }
    }

    /// First collision-free name in `directory` according to `style`.
    public static func destinationURL(
        for name: String,
        in directory: URL,
        style: FileOperationNaming,
        isDirectory: Bool,
        fileExists: (String) -> Bool
    ) -> URL {
        var attempt = 1
        while true {
            let candidate = candidateName(name, isDirectory: isDirectory, style: style, attempt: attempt)
            let url = directory.appendingPathComponent(candidate)
            if !fileExists(url.path) { return url }
            attempt += 1
        }
    }

    // MARK: - Operations

    /// Renames in place. Existing other items are never overwritten; a
    /// case-only change is allowed on case-insensitive volumes.
    public static func rename(
        _ path: String,
        to rawName: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        let source = try validateSource(path, fileManager: fileManager)
        let name = try validateName(rawName)
        let destination = source.deletingLastPathComponent().appendingPathComponent(name)
        if destination.path == source.path { return source }
        if fileManager.fileExists(atPath: destination.path) {
            let caseOnly = source.lastPathComponent.lowercased() == name.lowercased()
            guard caseOnly else {
                throw FileOperationError.conflict(name)
            }
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw FileOperationError.failed("Rename failed: \(error.localizedDescription)")
        }
        return destination
    }

    /// Copies the item alongside itself with a ` copy` suffix.
    public static func duplicate(
        _ path: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        let source = try validateSource(path, fileManager: fileManager)
        let directory = source.deletingLastPathComponent()
        let isDirectory = source.hasDirectoryPath
        let destination = destinationURL(
            for: source.lastPathComponent,
            in: directory,
            style: .copy,
            isDirectory: isDirectory,
            fileExists: { fileManager.fileExists(atPath: $0) }
        )
        do {
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw FileOperationError.failed("Duplicate failed: \(error.localizedDescription)")
        }
        return destination
    }

    /// Moves into an existing directory, numbering on collision. Refuses to
    /// move a folder into itself or leave an item in the folder it is in.
    public static func move(
        _ path: String,
        toDirectory rawDirectory: String,
        home: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) throws -> URL {
        let source = try validateSource(path, fileManager: fileManager)
        let directory = try validateDestinationDirectory(rawDirectory, home: home, fileManager: fileManager)
        let sourceParent = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedDirectory = directory.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedDirectory == sourceParent {
            throw FileOperationError.invalidDestination("Already in that folder")
        }
        if source.hasDirectoryPath {
            let resolvedSource = source.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedDirectory == resolvedSource || resolvedDirectory.hasPrefix(resolvedSource + "/") {
                throw FileOperationError.invalidDestination("Cannot move a folder into itself")
            }
        }
        let destination = destinationURL(
            for: source.lastPathComponent,
            in: directory,
            style: .numbered,
            isDirectory: source.hasDirectoryPath,
            fileExists: { fileManager.fileExists(atPath: $0) }
        )
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw FileOperationError.failed("Move failed: \(error.localizedDescription)")
        }
        return destination
    }

    /// Copies into an existing directory with a collision-safe ` copy` name.
    /// Refuses to copy a folder into itself.
    public static func copy(
        _ path: String,
        toDirectory rawDirectory: String,
        home: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) throws -> URL {
        let source = try validateSource(path, fileManager: fileManager)
        let directory = try validateDestinationDirectory(rawDirectory, home: home, fileManager: fileManager)
        if source.hasDirectoryPath {
            let resolvedSource = source.resolvingSymlinksInPath().standardizedFileURL.path
            let resolvedDirectory = directory.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedDirectory == resolvedSource || resolvedDirectory.hasPrefix(resolvedSource + "/") {
                throw FileOperationError.invalidDestination("Cannot copy a folder into itself")
            }
        }
        let destination = destinationURL(
            for: source.lastPathComponent,
            in: directory,
            style: .copyOnCollision,
            isDirectory: source.hasDirectoryPath,
            fileExists: { fileManager.fileExists(atPath: $0) }
        )
        do {
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw FileOperationError.failed("Copy failed: \(error.localizedDescription)")
        }
        return destination
    }

    /// Moves to the system Trash through FileManager (`trashItem`), never a
    /// permanent delete. The closure exists so tests can fake Trash.
    public static func trash(
        _ path: String,
        fileManager: FileManager = .default,
        trashItem: ((URL) throws -> URL?)? = nil
    ) throws -> URL? {
        let source = try validateSource(path, fileManager: fileManager)
        do {
            if let trashItem { return try trashItem(source) }
            var resulting: NSURL?
            try fileManager.trashItem(at: source, resultingItemURL: &resulting)
            return resulting.map { $0 as URL }
        } catch {
            throw FileOperationError.failed("Move to Trash failed: \(error.localizedDescription)")
        }
    }

    /// Extracts single or batch action values: `{path}`, a string, or an array
    /// of paths.
    public static func paths(from value: JSONValue?) -> [String] {
        guard let value else { return [] }
        switch value {
        case .string(let path):
            return path.isEmpty ? [] : [path]
        case .array(let values):
            return values.compactMap(\.stringValue).filter { !$0.isEmpty }
        case .object(let object):
            if let paths = object["paths"]?.arrayValue {
                return paths.compactMap(\.stringValue).filter { !$0.isEmpty }
            }
            if let path = object["path"]?.stringValue, !path.isEmpty {
                return [path]
            }
            return []
        default:
            return []
        }
    }
}
