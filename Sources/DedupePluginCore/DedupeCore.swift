import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore

public struct DuplicateGroup: Equatable, Sendable {
    public var hash: String
    public var size: Int64
    public var files: [URL]

    public init(hash: String, size: Int64, files: [URL]) {
        self.hash = hash
        self.size = size
        self.files = files
    }

    public var wastedBytes: Int64 {
        size * Int64(max(0, files.count - 1))
    }
}

public struct DuplicateReport: Equatable, Sendable {
    public var folder: URL
    public var generatedAt: Date
    public var recursive: Bool
    public var scannedFiles: Int
    public var skipped: Int
    public var groups: [DuplicateGroup]

    public init(
        folder: URL,
        generatedAt: Date,
        recursive: Bool,
        scannedFiles: Int,
        skipped: Int,
        groups: [DuplicateGroup]
    ) {
        self.folder = folder
        self.generatedAt = generatedAt
        self.recursive = recursive
        self.scannedFiles = scannedFiles
        self.skipped = skipped
        self.groups = groups
    }

    public var duplicateFiles: Int {
        groups.reduce(0) { $0 + $1.files.count }
    }

    public var wastedBytes: Int64 {
        groups.reduce(0) { $0 + $1.wastedBytes }
    }
}

public enum DedupeCore {
    public static let pluginID = "dedupe"
    public static let version = "3.3.0"
    public static let triggers = ["dupes"]

    public static let declaration = PluginDeclaration(
        id: pluginID,
        name: "Duplicate Finder",
        version: version,
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "dupes", capability: "command", label: "Duplicate Finder"),
        ]
    )

    public static let tools: [FileToolDescriptor] = [
        FileToolDescriptor(
            id: "find",
            title: "Find Duplicate Files",
            subtitle: "Scan a folder (recursive by default) using size + SHA-256; writes a report and never deletes anything.",
            icon: "square.on.square",
            actionTitle: "Choose Folder…",
            keywords: ["duplicate", "dupes", "find", "same", "files", "hash", "cleanup"]
        ),
    ]

    public static func search(request: PluginSearchRequest) -> [PluginRow] {
        search(trigger: request.trigger, query: request.query, limit: request.limit)
    }

    public static func search(trigger: String?, query: String, limit: Int = 20) -> [PluginRow] {
        guard let resolved = FileToolsTrigger.resolve(trigger: trigger, query: query, triggers: triggers) else {
            return []
        }
        return FileToolsRows.search(
            pluginID: pluginID,
            trigger: resolved.trigger,
            badge: "DUPES",
            tools: tools,
            query: resolved.query,
            limit: limit
        )
    }

    public static func invoke(
        actionID: String,
        actionValue: JSONValue? = nil,
        itemPayload: JSONValue? = nil,
        host: any FileToolsHost,
        environment: FileToolsEnvironment = FileToolsEnvironment()
    ) async -> PluginInvokeResult {
        guard let toolID = FileToolsRun.resolveToolID(
            actionID: actionID,
            actionValue: actionValue,
            itemPayload: itemPayload
        ) else {
            return await FileToolsRun.fail(FileToolError("Unknown duplicate-finder tool '\(actionID)'."), host: host)
        }
        do {
            let result = try await run(toolID: toolID, host: host, environment: environment)
            return await FileToolsRun.finish(result, host: host)
        } catch {
            return await FileToolsRun.fail(error, host: host)
        }
    }

    public static func run(
        toolID: String,
        host: any FileToolsHost,
        environment: FileToolsEnvironment = FileToolsEnvironment()
    ) async throws -> FileToolResult {
        guard toolID == "find" else {
            throw FileToolError("Unknown duplicate-finder tool '\(toolID)'.")
        }
        guard let folder = try await FileToolsPick.directory(
            host: host,
            title: "Choose a folder to scan for duplicates"
        ) else {
            throw FileToolsCancelled()
        }
        let scope = try await FileToolsAsk.text(
            host,
            title: "Scan depth for “\(folder.lastPathComponent)”",
            placeholder: "recursive (default) or top-level"
        )
        let recursive: Bool
        switch scope.lowercased() {
        case "", "recursive", "all", "deep":
            recursive = true
        case "top", "top-level", "toplevel", "shallow", "flat":
            recursive = false
        default:
            throw FileToolError("Scan depth must be “recursive” or “top-level” (got “\(scope)”).")
        }
        let report = try findDuplicates(in: folder, recursive: recursive, now: environment.now)
        let fm = FileManager.default
        if report.groups.isEmpty {
            return .success(
                "No duplicate files found in “\(folder.lastPathComponent)” (\(report.scannedFiles) file\(report.scannedFiles == 1 ? "" : "s") scanned)."
            )
        }
        let reportsDirectory = environment.stateDirectory.appendingPathComponent("dedupe", isDirectory: true)
        try fm.createDirectory(at: reportsDirectory, withIntermediateDirectories: true)
        let stamp = FileToolsFormat.utcStamp(environment.now)
        let destination = FileToolsFiles.uniqueURL(
            for: reportsDirectory.appendingPathComponent("duplicates-\(stamp).txt")
        )
        try FileToolsFiles.writeString(renderReport(report), to: destination)
        return .success(
            "Found \(report.groups.count) duplicate group\(report.groups.count == 1 ? "" : "s") — \(report.duplicateFiles) files, \(FileToolsFormat.bytes(report.wastedBytes)) wasted. Report → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    /// Recursively (or top-level) walks `folder`, skipping hidden entries and
    /// symlinks, prefiltering by size and confirming with SHA-256.
    public static func findDuplicates(
        in folder: URL,
        recursive: Bool,
        now: Date = Date()
    ) throws -> DuplicateReport {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FileToolError("Folder not found: “\(folder.lastPathComponent)”.")
        }
        var files: [URL] = []
        var skipped = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        if recursive {
            guard let enumerator = fm.enumerator(
                at: folder,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in
                    skipped += 1
                    return true
                }
            ) else {
                throw FileToolError("Could not read folder “\(folder.lastPathComponent)”.")
            }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: keys)
                if values?.isSymbolicLink == true {
                    // The enumerator does not descend into symlinked folders.
                    continue
                }
                if values?.isRegularFile == true {
                    files.append(url.standardizedFileURL)
                }
            }
        } else {
            let entries: [URL]
            do {
                entries = try fm.contentsOfDirectory(
                    at: folder,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                )
            } catch {
                throw FileToolError("Could not read folder “\(folder.lastPathComponent)”.")
            }
            for url in entries {
                let values = try? url.resourceValues(forKeys: keys)
                if values?.isSymbolicLink == true { continue }
                if values?.isRegularFile == true {
                    files.append(url.standardizedFileURL)
                }
            }
        }

        var bySize: [Int64: [URL]] = [:]
        for url in files {
            let size = FileToolsFiles.fileSize(url)
            bySize[size, default: []].append(url)
        }
        var groups: [DuplicateGroup] = []
        for (size, candidates) in bySize where candidates.count > 1 {
            var byHash: [String: [URL]] = [:]
            for url in candidates {
                do {
                    let hash = try FileToolsHashing.sha256(of: url)
                    byHash[hash, default: []].append(url)
                } catch {
                    skipped += 1
                }
            }
            for (hash, members) in byHash where members.count > 1 {
                let sortedMembers = members.sorted { $0.path < $1.path }
                groups.append(DuplicateGroup(hash: hash, size: size, files: sortedMembers))
            }
        }
        groups.sort { lhs, rhs in
            if lhs.wastedBytes != rhs.wastedBytes { return lhs.wastedBytes > rhs.wastedBytes }
            return lhs.hash < rhs.hash
        }
        return DuplicateReport(
            folder: folder.standardizedFileURL,
            generatedAt: now,
            recursive: recursive,
            scannedFiles: files.count,
            skipped: skipped,
            groups: groups
        )
    }

    public static func renderReport(_ report: DuplicateReport) -> String {
        var lines: [String] = [
            "Duplicate file report",
            "Folder: \(report.folder.path)",
            "Generated: \(FileToolsFormat.iso8601(report.generatedAt))",
            "Scope: \(report.recursive ? "recursive" : "top level") (hidden files and symlinks skipped)",
            "Files scanned: \(report.scannedFiles)",
            "Skipped (unreadable): \(report.skipped)",
            "Duplicate groups: \(report.groups.count)",
            "Duplicate files: \(report.duplicateFiles)",
            "Wasted space: \(report.wastedBytes) bytes (\(FileToolsFormat.bytes(report.wastedBytes)))",
        ]
        for (index, group) in report.groups.enumerated() {
            lines.append("")
            lines.append("Group \(index + 1) — \(group.files.count) files × \(group.size) bytes (\(group.wastedBytes) bytes wasted)")
            lines.append("  SHA-256: \(group.hash)")
            for file in group.files {
                lines.append("  \(file.path)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
