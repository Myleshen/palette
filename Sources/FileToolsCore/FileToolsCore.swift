import CryptoKit
import CoreGraphics
import Foundation
import ImageIO
import PaletteCore
import PalettePluginSDK
import UniformTypeIdentifiers

// MARK: - Host boundary

public enum FileToolsPromptKind: Sendable {
    case text
    case secureText
}

public enum FileToolsNotifyLevel: String, Sendable {
    case info
    case warning
    case error
}

/// Host services the bundled file-tool plugins need. The SDK adapter lives in
/// this file; tests provide a fake host and never touch AppKit or prompts.
public protocol FileToolsHost: Sendable {
    func prompt(kind: FileToolsPromptKind, title: String, placeholder: String?) async -> String?
    func confirm(title: String, message: String?, confirmTitle: String?) async -> Bool
    func notify(_ message: String, level: FileToolsNotifyLevel) async
    func copyToClipboard(_ text: String) async
    func reveal(_ path: String) async
    func open(_ path: String) async
    func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]?
    func pickDirectory(title: String) async -> String?
}

/// Maps `FileToolsHost` onto the SDK's plugin context. Host errors (including
/// denied permissions) degrade to a cancelled/failed call; the tool wrapper
/// still reports a visible failure through the invoke result.
public struct SDKFileToolsHost: FileToolsHost {
    public let context: PluginContext

    public init(context: PluginContext) {
        self.context = context
    }

    public func prompt(kind: FileToolsPromptKind, title: String, placeholder: String?) async -> String? {
        try? await context.prompt(
            kind: kind == .secureText ? "secure_text" : "text",
            title: title,
            placeholder: placeholder
        )
    }

    public func confirm(title: String, message: String?, confirmTitle: String?) async -> Bool {
        (try? await context.confirm(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            destructive: false
        )) ?? false
    }

    public func notify(_ message: String, level: FileToolsNotifyLevel) async {
        try? await context.notify(message, level: level.rawValue)
    }

    public func copyToClipboard(_ text: String) async {
        try? await context.writeClipboard(text: text, concealed: false)
    }

    public func reveal(_ path: String) async {
        _ = try? await context.revealPath(path)
    }

    public func open(_ path: String) async {
        _ = try? await context.openPath(path)
    }

    public func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]? {
        try? await context.pickFiles(title: title, multiple: multiple, extensions: extensions)
    }

    public func pickDirectory(title: String) async -> String? {
        try? await context.pickDirectory(title: title)
    }
}

// MARK: - Results and errors

public struct FileToolError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Thrown by prompt/picker helpers when the user cancels; never shown as an error.
public struct FileToolsCancelled: Error, Equatable, Sendable {
    public init() {}
}

public struct FileToolResult: Equatable, Sendable {
    public var ok: Bool
    public var message: String
    public var outputs: [String]
    public var revealPath: String?
    public var cancelled: Bool

    public init(
        ok: Bool = true,
        message: String,
        outputs: [String] = [],
        revealPath: String? = nil,
        cancelled: Bool = false
    ) {
        self.ok = ok
        self.message = message
        self.outputs = outputs
        self.revealPath = revealPath
        self.cancelled = cancelled
    }

    public static func success(_ message: String, outputs: [String] = [], reveal: String? = nil) -> FileToolResult {
        FileToolResult(ok: true, message: message, outputs: outputs, revealPath: reveal)
    }

    public static func failure(_ message: String) -> FileToolResult {
        FileToolResult(ok: false, message: message)
    }

    public static func cancelled() -> FileToolResult {
        FileToolResult(ok: true, message: "Cancelled", cancelled: true)
    }
}

public enum FileToolsRun {
    /// Resolve the tool id from the action value, the row payload, or a direct
    /// action id.
    public static func resolveToolID(actionID: String, actionValue: JSONValue?, itemPayload: JSONValue?) -> String? {
        if let value = actionValue?.stringValue, !value.isEmpty { return value }
        if let tool = itemPayload?.objectValue?["tool"]?.stringValue, !tool.isEmpty { return tool }
        if !["run", "invoke", "run-tool"].contains(actionID), !actionID.isEmpty { return actionID }
        return nil
    }

    /// Turn a tool result into the invoke reply: notify the outcome and reveal
    /// any output. Cancelled runs stay quiet.
    public static func finish(_ result: FileToolResult, host: any FileToolsHost) async -> PluginInvokeResult {
        if result.cancelled { return PluginInvokeResult(ok: true, message: "Cancelled") }
        await host.notify(result.message, level: result.ok ? .info : .error)
        if result.ok, let revealPath = result.revealPath {
            await host.reveal(revealPath)
        }
        return PluginInvokeResult(ok: result.ok, message: result.message)
    }

    public static func fail(_ error: Error, host: any FileToolsHost) async -> PluginInvokeResult {
        if error is FileToolsCancelled {
            return PluginInvokeResult(ok: true, message: "Cancelled")
        }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        await host.notify(message, level: .error)
        return PluginInvokeResult(ok: false, message: message)
    }
}

// MARK: - Environment

public struct FileToolsEnvironment: Sendable {
    public var home: URL
    public var stateDirectory: URL
    public var now: Date

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        stateDirectory: URL = PalettePaths.resolve().stateDir.appendingPathComponent("filetools", isDirectory: true),
        now: Date = Date()
    ) {
        self.home = home
        self.stateDirectory = stateDirectory
        self.now = now
    }
}

// MARK: - Ask helpers

public enum FileToolsAsk {
    /// Prompt for text. Returns the trimmed answer; throws `FileToolsCancelled` when cancelled.
    public static func text(
        _ host: any FileToolsHost,
        title: String,
        placeholder: String? = nil
    ) async throws -> String {
        guard let value = await host.prompt(kind: .text, title: title, placeholder: placeholder) else {
            throw FileToolsCancelled()
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prompt for a password with `secure_text`. The value is never trimmed or logged.
    public static func secret(
        _ host: any FileToolsHost,
        title: String,
        placeholder: String? = nil
    ) async throws -> String {
        guard let value = await host.prompt(kind: .secureText, title: title, placeholder: placeholder) else {
            throw FileToolsCancelled()
        }
        return value
    }

    public static func confirm(
        _ host: any FileToolsHost,
        title: String,
        message: String?,
        confirmTitle: String
    ) async -> Bool {
        await host.confirm(title: title, message: message, confirmTitle: confirmTitle)
    }
}

// MARK: - Pick helpers

public enum FileToolsPick {
    /// Native file picker. Returns nil when the user cancels.
    public static func files(
        host: any FileToolsHost,
        title: String,
        extensions: [String],
        multiple: Bool = false
    ) async throws -> [URL]? {
        guard var paths = await host.pickFiles(title: title, multiple: multiple, extensions: extensions), !paths.isEmpty else {
            return nil
        }
        if !multiple, paths.count > 1 { paths = [paths[0]] }
        var urls: [URL] = []
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw FileToolError("Selected file is missing: “\(url.lastPathComponent)”.")
            }
            urls.append(url)
        }
        return urls
    }

    /// Native folder picker. Returns nil when the user cancels.
    public static func directory(host: any FileToolsHost, title: String) async throws -> URL? {
        guard let path = await host.pickDirectory(title: title), !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FileToolError("Selected folder is missing: “\(url.lastPathComponent)”.")
        }
        return url
    }
}

// MARK: - File helpers

public enum FileToolsFiles {
    /// `name.ext` → `name 2.ext`, folders → `name 2`; never overwrites.
    public static func uniqueURL(
        for desired: URL,
        isDirectory: Bool = false,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        if !fileExists(desired.path) { return desired }
        let directory = desired.deletingLastPathComponent()
        let name = desired.lastPathComponent
        let ext = isDirectory ? "" : (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileExists(candidate.path) { return candidate }
            index += 1
        }
    }

    /// Hidden sibling path used while writing an output; never exists yet.
    public static func temporarySibling(of destination: URL, label: String = "tmp") -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).\(label)")
    }

    /// Write through a hidden temp file and rename into place. Refuses to
    /// overwrite an existing destination and removes the temp file on failure.
    public static func withAtomicOutput(at destination: URL, _ body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let temp = temporarySibling(of: destination)
        do {
            try body(temp)
            guard fm.fileExists(atPath: temp.path) else {
                throw FileToolError("Output was not created for “\(destination.lastPathComponent)”.")
            }
            guard !fm.fileExists(atPath: destination.path) else {
                throw FileToolError("Output already exists: “\(destination.lastPathComponent)”.")
            }
            try fm.moveItem(at: temp, to: destination)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    public static func writeData(_ data: Data, to destination: URL) throws {
        try withAtomicOutput(at: destination) { temp in
            try data.write(to: temp)
        }
    }

    public static func writeString(_ text: String, to destination: URL) throws {
        guard let data = text.data(using: .utf8) else {
            throw FileToolError("Could not encode text as UTF-8.")
        }
        try writeData(data, to: destination)
    }

    public static func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attrs[.size] as? NSNumber else { return 0 }
        return number.int64Value
    }
}

public enum FileToolsFormat {
    public static func bytes(_ count: Int64) -> String {
        if count < 1024 { return "\(count) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(count) / 1024.0
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024.0
            index += 1
        }
        return String(format: "%.1f %@", value, units[index])
    }

    public static func utcStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    public static func iso8601(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: date)
    }
}

public enum FileToolsNaturalOrder {
    /// Finder-like natural order: digit runs compare numerically, text runs
    /// case-insensitively, raw string breaks ties.
    public static func isOrderedBefore(_ lhs: String, _ rhs: String) -> Bool {
        let a = tokens(lhs)
        let b = tokens(rhs)
        var index = 0
        while index < a.count, index < b.count {
            let left = a[index]
            let right = b[index]
            if left.isNumber, right.isNumber {
                let ld = left.text.drop(while: { $0 == "0" })
                let rd = right.text.drop(while: { $0 == "0" })
                if ld.count != rd.count { return ld.count < rd.count }
                if ld != rd { return ld < rd }
                if left.text.count != right.text.count { return left.text.count < right.text.count }
            } else if left.isNumber != right.isNumber {
                if left.text != right.text {
                    return left.text.localizedCaseInsensitiveCompare(right.text) == .orderedAscending
                }
            } else {
                let order = left.text.localizedCaseInsensitiveCompare(right.text)
                if order != .orderedSame { return order == .orderedAscending }
            }
            index += 1
        }
        if a.count != b.count { return a.count < b.count }
        return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            ? true
            : (lhs == rhs ? false : lhs < rhs)
    }

    public static func sorted(_ urls: [URL]) -> [URL] {
        urls.enumerated().sorted { lhs, rhs in
            let names = (lhs.element.lastPathComponent, rhs.element.lastPathComponent)
            if names.0 != names.1, isOrderedBefore(names.0, names.1) { return true }
            if names.0 != names.1, isOrderedBefore(names.1, names.0) { return false }
            if lhs.element.path != rhs.element.path { return lhs.element.path < rhs.element.path }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func tokens(_ text: String) -> [(text: String, isNumber: Bool)] {
        var result: [(String, Bool)] = []
        var current = ""
        var currentDigit: Bool?
        for scalar in text.unicodeScalars {
            let isDigit = scalar.value >= 48 && scalar.value <= 57
            if let currentDigit, currentDigit != isDigit {
                result.append((current, currentDigit))
                current = ""
            }
            currentDigit = isDigit
            current.unicodeScalars.append(scalar)
        }
        if !current.isEmpty, let currentDigit {
            result.append((current, currentDigit))
        }
        return result
    }
}

// MARK: - Rows

public struct FileToolDescriptor: Equatable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var icon: String
    public var actionTitle: String
    public var keywords: [String]

    public init(
        id: String,
        title: String,
        subtitle: String,
        icon: String,
        actionTitle: String,
        keywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.actionTitle = actionTitle
        self.keywords = keywords
    }
}

public enum FileToolsTrigger {
    public static func resolve(
        trigger: String?,
        query: String,
        triggers: [String]
    ) -> (trigger: String, query: String)? {
        if let trigger {
            let word = trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if triggers.contains(word) { return (word, query) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(whereSeparator: \.isWhitespace).first else { return nil }
        var word = String(first)
        if word.hasPrefix("/") { word.removeFirst() }
        word = word.lowercased()
        guard triggers.contains(word) else { return nil }
        let remainder = trimmed.dropFirst(first.count)
        return (word, String(remainder).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public enum FileToolsRows {
    public static func search(
        pluginID: String,
        trigger: String,
        badge: String,
        tools: [FileToolDescriptor],
        query: String,
        limit: Int
    ) -> [PluginRow] {
        let cap = max(1, limit)
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let matched = tools.filter { tool in
            guard !tokens.isEmpty else { return true }
            let haystack = ([tool.id, tool.title, tool.subtitle, tool.actionTitle] + tool.keywords)
                .joined(separator: " ")
                .lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
        if matched.isEmpty {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = "No \(badge) tool matches \"\(trimmed)\". Clear the search to see all tools."
            return [PluginRow(
                id: "\(pluginID):no-match",
                title: "No matching tool",
                subtitle: subtitle,
                icon: .symbol("magnifyingglass"),
                badge: badge,
                score: 0,
                preview: .text(subtitle),
                actions: []
            )]
        }
        return Array(matched.prefix(cap)).enumerated().map { index, tool in
            PluginRow(
                id: "\(pluginID):\(tool.id)",
                title: tool.title,
                subtitle: tool.subtitle,
                icon: .symbol(tool.icon),
                badge: badge,
                score: 1_000 - Double(index),
                preview: .text(tool.subtitle),
                payload: .object([
                    "trigger": .string(trigger),
                    "tool": .string(tool.id),
                ]),
                actions: [
                    PluginAction(id: "run-tool", title: tool.actionTitle, kind: "custom", value: .string(tool.id)),
                ]
            )
        }
    }
}

// MARK: - Hashing

public enum FileToolsHashing {
    public static func sha256(of url: URL) throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw FileToolError("File not found: “\(url.lastPathComponent)”.")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw FileToolError("Could not read “\(url.lastPathComponent)”.")
        }
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 1024 * 1024)
            } catch {
                throw FileToolError("Could not read “\(url.lastPathComponent)”.")
            }
            guard let chunk, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        return hex(hash.finalize())
    }

    public static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - ImageIO helpers

public enum ImageOutputFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
    case heic
    case tiff

    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    public var isLossy: Bool { self == .jpeg || self == .heic }

    public var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    public static func parse(_ raw: String) -> ImageOutputFormat? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "png": return .png
        case "jpeg", "jpg": return .jpeg
        case "heic": return .heic
        case "tiff", "tif": return .tiff
        default: return nil
        }
    }

    public static func fromFileExtension(_ ext: String) -> ImageOutputFormat? {
        parse(ext)
    }
}

public struct DecodedImage: Sendable {
    public var image: CGImage
    public var sourceWidth: Int
    public var sourceHeight: Int

    public var width: Int { image.width }
    public var height: Int { image.height }
}

public enum FileToolsImage {
    /// Stored pixel dimensions from the image source, before orientation transforms.
    public static func sourcePixelSize(_ url: URL) throws -> (width: Int, height: Int) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FileToolError("File not found: “\(url.lastPathComponent)”.")
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw FileToolError("“\(url.lastPathComponent)” is not a readable image.")
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            throw FileToolError("Could not read the dimensions of “\(url.lastPathComponent)”.")
        }
        return (width, height)
    }

    /// Decode with EXIF orientation applied and, when `maxPixelSize` is set,
    /// downscale so the longest side is at most that many pixels.
    public static func decode(_ url: URL, maxPixelSize: Int? = nil) throws -> DecodedImage {
        let (sourceWidth, sourceHeight) = try sourcePixelSize(url)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw FileToolError("“\(url.lastPathComponent)” is not a readable image.")
        }
        let originalMax = max(sourceWidth, sourceHeight)
        let target = min(max(1, maxPixelSize ?? originalMax), originalMax)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw FileToolError("Could not decode “\(url.lastPathComponent)”.")
        }
        return DecodedImage(image: image, sourceWidth: sourceWidth, sourceHeight: sourceHeight)
    }

    public static func encode(
        _ image: CGImage,
        format: ImageOutputFormat,
        quality: Int?,
        to destination: URL
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            destination as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw FileToolError("Could not create \(format.displayName) output.")
        }
        var properties: [CFString: Any] = [:]
        if format.isLossy {
            properties[kCGImageDestinationLossyCompressionQuality] = Double(quality ?? 85) / 100.0
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw FileToolError("Could not write \(format.displayName) image “\(destination.lastPathComponent)”.")
        }
    }

    public static func format(of url: URL) -> ImageOutputFormat? {
        ImageOutputFormat.fromFileExtension(url.pathExtension)
    }
}
