import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore

public enum ArchiveCore {
    public static let pluginID = "archive"
    public static let version = "3.3.0"
    public static let triggers = ["zip"]

    public static let declaration = PluginDeclaration(
        id: pluginID,
        name: "Archive",
        version: version,
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "zip", capability: "command", label: "Zip & Unzip"),
        ]
    )

    public static let tools: [FileToolDescriptor] = [
        FileToolDescriptor(
            id: "zipFile",
            title: "Zip File",
            subtitle: "Compress one file into a .zip archive beside it.",
            icon: "doc.zipper",
            actionTitle: "Choose File…",
            keywords: ["zip", "compress", "archive", "file"]
        ),
        FileToolDescriptor(
            id: "zipFolder",
            title: "Zip Folder",
            subtitle: "Archive a folder and its contents into a .zip beside it.",
            icon: "folder",
            actionTitle: "Choose Folder…",
            keywords: ["zip", "compress", "archive", "folder", "directory"]
        ),
        FileToolDescriptor(
            id: "unzip",
            title: "Unzip Archive",
            subtitle: "Extract a .zip into a new folder beside the archive; unsafe paths and escaping symlinks are rejected.",
            icon: "arrow.up.doc",
            actionTitle: "Choose Zip…",
            keywords: ["unzip", "extract", "expand", "archive", "zip"]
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
            badge: "ZIP",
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
            return await FileToolsRun.fail(FileToolError("Unknown archive tool '\(actionID)'."), host: host)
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
        switch toolID {
        case "zipFile":
            guard let urls = try await FileToolsPick.files(
                host: host,
                title: "Choose a file to zip",
                extensions: [],
                multiple: false
            ), let source = urls.first else {
                throw FileToolsCancelled()
            }
            return try zip(source: source, isDirectory: false)
        case "zipFolder":
            guard let folder = try await FileToolsPick.directory(host: host, title: "Choose a folder to zip") else {
                throw FileToolsCancelled()
            }
            return try zip(source: folder, isDirectory: true)
        case "unzip":
            guard let urls = try await FileToolsPick.files(
                host: host,
                title: "Choose a .zip archive to extract",
                extensions: ["zip"],
                multiple: false
            ), let archive = urls.first else {
                throw FileToolsCancelled()
            }
            return try unzip(archive: archive)
        default:
            throw FileToolError("Unknown archive tool '\(toolID)'.")
        }
    }

    // MARK: - Zip

    private static func zip(source: URL, isDirectory: Bool) throws -> FileToolResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue == isDirectory else {
            throw FileToolError("“\(source.lastPathComponent)” no longer exists.")
        }
        let base = isDirectory ? source.lastPathComponent : baseName(source)
        let destination = FileToolsFiles.uniqueURL(
            for: source.deletingLastPathComponent().appendingPathComponent("\(base).zip")
        )
        // No --keepParent: folder contents (or the single file) sit at the
        // archive root, so unzip into a folder named after the archive restores
        // the original layout without an extra nested level.
        try FileToolsFiles.withAtomicOutput(at: destination) { temp in
            let result = try runProcess(
                "/usr/bin/ditto",
                arguments: ["-c", "-k", "--sequesterRsrc", source.path, temp.path]
            )
            guard result.status == 0 else {
                throw FileToolError("Could not zip “\(source.lastPathComponent)”: \(processMessage(result, fallback: "ditto failed"))")
            }
            guard FileToolsFiles.fileSize(temp) > 0 else {
                throw FileToolError("Could not zip “\(source.lastPathComponent)”: the archive is empty.")
            }
        }
        let size = FileToolsFormat.bytes(FileToolsFiles.fileSize(destination))
        return .success(
            "Zipped “\(source.lastPathComponent)” (\(size)) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Unzip

    private static func unzip(archive: URL) throws -> FileToolResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: archive.path) else {
            throw FileToolError("“\(archive.lastPathComponent)” no longer exists.")
        }
        guard FileToolsFiles.fileSize(archive) > 0 else {
            throw FileToolError("“\(archive.lastPathComponent)” is empty and not a valid zip archive.")
        }
        let listing = try runProcess("/usr/bin/unzip", arguments: ["-Z1", archive.path])
        guard listing.status == 0 else {
            throw FileToolError("“\(archive.lastPathComponent)” is not a valid zip archive.")
        }
        let entries = listing.stdout.split(whereSeparator: \.isNewline).map(String.init)
        try validateEntryNames(entries, archiveName: archive.lastPathComponent)

        let directory = archive.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".unzip-\(UUID().uuidString).tmp", isDirectory: true)
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            let result = try runProcess("/usr/bin/ditto", arguments: ["-x", "-k", archive.path, temp.path])
            guard result.status == 0 else {
                throw FileToolError("Could not extract “\(archive.lastPathComponent)”: \(processMessage(result, fallback: "ditto failed"))")
            }
            try rejectEscapingSymlinks(in: temp, archiveName: archive.lastPathComponent)
            let itemCount = countItems(in: temp)
            let base: String
            if archive.pathExtension.lowercased() == "zip" {
                let stripped = archive.deletingPathExtension().lastPathComponent
                base = stripped.isEmpty ? archive.lastPathComponent : stripped
            } else {
                base = archive.lastPathComponent
            }
            let destination = FileToolsFiles.uniqueURL(
                for: directory.appendingPathComponent(base, isDirectory: true),
                isDirectory: true
            )
            guard !fm.fileExists(atPath: destination.path) else {
                throw FileToolError("Output folder already exists: “\(destination.lastPathComponent)”.")
            }
            try fm.moveItem(at: temp, to: destination)
            return .success(
                "Extracted \(itemCount) item\(itemCount == 1 ? "" : "s") from “\(archive.lastPathComponent)” → \(destination.path)",
                outputs: [destination.path],
                reveal: destination.path
            )
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// Rejects absolute paths, `..` components and null bytes before anything
    /// is extracted. Returns the number of entries inspected.
    @discardableResult
    public static func validateEntryNames(_ entries: [String], archiveName: String = "archive") throws -> Int {
        var count = 0
        for entry in entries {
            guard !entry.isEmpty else { continue }
            count += 1
            if entry.contains("\0") {
                throw FileToolError("“\(archiveName)” contains an invalid entry name — extraction was cancelled.")
            }
            if entry.hasPrefix("/") {
                throw FileToolError("“\(archiveName)” contains an absolute path (“\(entry)”) — extraction was cancelled.")
            }
            let components = entry.split(separator: "/", omittingEmptySubsequences: false)
            if components.contains("..") {
                throw FileToolError("“\(archiveName)” contains an unsafe path (“\(entry)”) — extraction was cancelled.")
            }
        }
        return count
    }

    private static func rejectEscapingSymlinks(in root: URL, archiveName: String) throws {
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values?.isSymbolicLink == true else { continue }
            guard let target = try? fm.destinationOfSymbolicLink(atPath: url.path) else { continue }
            let resolved: String
            if target.hasPrefix("/") {
                resolved = URL(fileURLWithPath: target).standardizedFileURL.path
            } else {
                resolved = url.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL.path
            }
            if resolved != rootPath, !resolved.hasPrefix(rootPath + "/") {
                throw FileToolError("“\(archiveName)” contains a symlink that points outside the archive — extraction was cancelled.")
            }
        }
    }

    private static func countItems(in root: URL) -> Int {
        var count = 0
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) {
            for case let url as URL in enumerator {
                _ = url
                count += 1
            }
        }
        return count
    }

    // MARK: - Process

    private struct ProcessResult {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    private static func runProcess(_ executable: String, arguments: [String]) throws -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw FileToolError("System tool not found: \(executable)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw FileToolError("Could not run \(URL(fileURLWithPath: executable).lastPathComponent): \(error.localizedDescription)")
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    private static func processMessage(_ result: ProcessResult, fallback: String) -> String {
        let text = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "\(fallback) (exit \(result.status))" }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return String(firstLine.prefix(160))
    }

    private static func baseName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }
}
