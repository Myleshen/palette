import CryptoKit
import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore

public struct FileChecksums: Equatable, Sendable {
    public var sha256: String
    public var sha1: String
    public var md5: String
    public var size: Int64

    public init(sha256: String, sha1: String, md5: String, size: Int64) {
        self.sha256 = sha256
        self.sha1 = sha1
        self.md5 = md5
        self.size = size
    }
}

public enum ChecksumCore {
    public static let pluginID = "checksum"
    public static let version = "3.3.0"
    public static let triggers = ["checksum"]

    public static let declaration = PluginDeclaration(
        id: pluginID,
        name: "Checksums",
        version: version,
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "checksum", capability: "command", label: "File Checksums"),
        ]
    )

    public static let tools: [FileToolDescriptor] = [
        FileToolDescriptor(
            id: "file",
            title: "File Checksums",
            subtitle: "Compute SHA-256, SHA-1 and MD5 by streaming the file; copies SHA-256 to the clipboard.",
            icon: "number",
            actionTitle: "Choose File…",
            keywords: ["checksum", "hash", "sha256", "sha1", "md5", "digest", "verify"]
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
            badge: "HASH",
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
            return await FileToolsRun.fail(FileToolError("Unknown checksum tool '\(actionID)'."), host: host)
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
        guard toolID == "file" else {
            throw FileToolError("Unknown checksum tool '\(toolID)'.")
        }
        guard let urls = try await FileToolsPick.files(
            host: host,
            title: "Choose a file for checksums",
            extensions: [],
            multiple: false
        ), let source = urls.first else {
            throw FileToolsCancelled()
        }
        let checksums = try Self.checksums(of: source)
        await host.copyToClipboard(checksums.sha256)
        let size = FileToolsFormat.bytes(checksums.size)
        let message = """
        Checksums for “\(source.lastPathComponent)” (\(size)):
        SHA-256: \(checksums.sha256)
        SHA-1: \(checksums.sha1)
        MD5: \(checksums.md5)
        SHA-256 copied to clipboard.
        """
        return .success(message)
    }

    /// Streams the file once in 1 MiB chunks through all three hashers.
    public static func checksums(of url: URL) throws -> FileChecksums {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw FileToolError("File not found: “\(url.lastPathComponent)”.")
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw FileToolError("“\(url.lastPathComponent)” is a folder, not a file.")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw FileToolError("Could not read “\(url.lastPathComponent)”.")
        }
        defer { try? handle.close() }
        var sha256 = SHA256()
        var sha1 = Insecure.SHA1()
        var md5 = Insecure.MD5()
        var size: Int64 = 0
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 1024 * 1024)
            } catch {
                throw FileToolError("Could not read “\(url.lastPathComponent)”.")
            }
            guard let chunk, !chunk.isEmpty else { break }
            sha256.update(data: chunk)
            sha1.update(data: chunk)
            md5.update(data: chunk)
            size += Int64(chunk.count)
        }
        return FileChecksums(
            sha256: FileToolsHashing.hex(sha256.finalize()),
            sha1: FileToolsHashing.hex(sha1.finalize()),
            md5: FileToolsHashing.hex(md5.finalize()),
            size: size
        )
    }
}
