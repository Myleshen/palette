import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore

public enum ImageCore {
    public static let pluginID = "image"
    public static let version = "3.3.0"
    public static let triggers = ["image"]

    public static let declaration = PluginDeclaration(
        id: pluginID,
        name: "Image Tools",
        version: version,
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "image", capability: "command", label: "Image Tools"),
        ]
    )

    public static let tools: [FileToolDescriptor] = [
        FileToolDescriptor(
            id: "convert",
            title: "Convert Image",
            subtitle: "Convert an image to PNG, JPEG, HEIC or TIFF; optional quality for lossy formats.",
            icon: "arrow.triangle.2.circlepath",
            actionTitle: "Choose Image…",
            keywords: ["convert", "format", "png", "jpeg", "jpg", "heic", "tiff", "export"]
        ),
        FileToolDescriptor(
            id: "resize",
            title: "Resize Image",
            subtitle: "Downscale an image so its longest side matches your pixel limit, keeping aspect ratio.",
            icon: "arrow.down.right.and.arrow.up.left",
            actionTitle: "Choose Image…",
            keywords: ["resize", "scale", "dimension", "pixels", "shrink"]
        ),
        FileToolDescriptor(
            id: "compress",
            title: "Compress Image",
            subtitle: "Re-encode as JPEG/HEIC with a chosen quality; only writes a copy when it is smaller.",
            icon: "arrow.down.circle",
            actionTitle: "Choose Image…",
            keywords: ["compress", "quality", "reduce", "optimize", "re-encode"]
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
            badge: "IMAGE",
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
            return await FileToolsRun.fail(FileToolError("Unknown image tool '\(actionID)'."), host: host)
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
        case "convert": return try await convert(host: host)
        case "resize": return try await resize(host: host)
        case "compress": return try await compress(host: host)
        default: throw FileToolError("Unknown image tool '\(toolID)'.")
        }
    }

    private static let sourceExtensions = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "bmp", "webp", "gif"]

    // MARK: - Convert

    private static func convert(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickImage(host: host, title: "Choose an image to convert")
        let size = try FileToolsImage.sourcePixelSize(source)
        let format = try await askFormat(
            host: host,
            title: "Output format for “\(source.lastPathComponent)”",
            defaultFormat: .jpeg
        )
        let quality = try await askQualityIfNeeded(host: host, format: format)
        let decoded = try FileToolsImage.decode(source)
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source)).\(format.fileExtension)", of: source)
        )
        try FileToolsFiles.withAtomicOutput(at: destination) { temp in
            try FileToolsImage.encode(decoded.image, format: format, quality: quality, to: temp)
        }
        return .success(
            "Converted “\(source.lastPathComponent)” (\(size.width)×\(size.height)) to \(format.displayName) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Resize

    private static func resize(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickImage(host: host, title: "Choose an image to resize")
        let size = try FileToolsImage.sourcePixelSize(source)
        let longestSide = max(size.width, size.height)
        let rawMax = try await FileToolsAsk.text(
            host,
            title: "Max dimension for “\(source.lastPathComponent)” (\(size.width)×\(size.height))",
            placeholder: "Longest side in pixels, e.g. 1600"
        )
        let maxDimension = try parseMaxDimension(rawMax)
        guard maxDimension < longestSide else {
            throw FileToolError("“\(source.lastPathComponent)” is already \(size.width)×\(size.height) — max dimension must be smaller than \(longestSide) px.")
        }
        let sourceFormat = FileToolsImage.format(of: source) ?? .jpeg
        let format = try await askFormat(
            host: host,
            title: "Output format (empty keeps \(sourceFormat.displayName))",
            defaultFormat: sourceFormat
        )
        let quality = try await askQualityIfNeeded(host: host, format: format)
        let decoded = try FileToolsImage.decode(source, maxPixelSize: maxDimension)
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-resized.\(format.fileExtension)", of: source)
        )
        try FileToolsFiles.withAtomicOutput(at: destination) { temp in
            try FileToolsImage.encode(decoded.image, format: format, quality: quality, to: temp)
        }
        return .success(
            "Resized “\(source.lastPathComponent)” to \(decoded.width)×\(decoded.height) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Compress

    private static func compress(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickImage(host: host, title: "Choose an image to compress")
        let sourceFormat = FileToolsImage.format(of: source)
        let target: ImageOutputFormat = (sourceFormat == .jpeg || sourceFormat == .heic) ? sourceFormat! : .jpeg
        let rawQuality = try await FileToolsAsk.text(
            host,
            title: "Quality 1-100 for \(target.displayName) (default 85)",
            placeholder: "85"
        )
        let quality = try parseQuality(rawQuality, defaultQuality: 85)
        let decoded = try FileToolsImage.decode(source)
        let fm = FileManager.default
        let originalSize = FileToolsFiles.fileSize(source)
        let temp = source.deletingLastPathComponent()
            .appendingPathComponent(".\(source.lastPathComponent).\(UUID().uuidString).compressed.\(target.fileExtension)")
        defer { try? fm.removeItem(at: temp) }
        try FileToolsImage.encode(decoded.image, format: target, quality: quality, to: temp)
        let newSize = FileToolsFiles.fileSize(temp)
        guard newSize > 0, newSize < originalSize, originalSize > 0 else {
            let detail = newSize > 0
                ? "the re-encoded copy (\(FileToolsFormat.bytes(newSize))) was not smaller than the original (\(FileToolsFormat.bytes(originalSize)))"
                : "the re-encoded copy could not be written"
            return .success("Kept original “\(source.lastPathComponent)” (\(FileToolsFormat.bytes(originalSize))): \(detail). No file was changed.")
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-compressed.\(target.fileExtension)", of: source)
        )
        guard !fm.fileExists(atPath: destination.path) else {
            throw FileToolError("Output already exists: “\(destination.lastPathComponent)”.")
        }
        do {
            try fm.moveItem(at: temp, to: destination)
        } catch {
            throw FileToolError("Could not save the compressed image: \(error.localizedDescription)")
        }
        let saved = originalSize - newSize
        let percent = Int((Double(saved) / Double(originalSize) * 100).rounded())
        return .success(
            "Compressed “\(source.lastPathComponent)” (\(decoded.width)×\(decoded.height)): \(FileToolsFormat.bytes(originalSize)) → \(FileToolsFormat.bytes(newSize)) (saved \(percent)%) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Prompts

    private static func pickImage(host: any FileToolsHost, title: String) async throws -> URL {
        guard let urls = try await FileToolsPick.files(
            host: host,
            title: title,
            extensions: sourceExtensions,
            multiple: false
        ), let first = urls.first else {
            throw FileToolsCancelled()
        }
        return first
    }

    private static func askFormat(
        host: any FileToolsHost,
        title: String,
        defaultFormat: ImageOutputFormat
    ) async throws -> ImageOutputFormat {
        let raw = try await FileToolsAsk.text(
            host,
            title: title,
            placeholder: "png, jpeg, heic or tiff (default \(defaultFormat.rawValue))"
        )
        if raw.isEmpty { return defaultFormat }
        guard let format = ImageOutputFormat.parse(raw) else {
            throw FileToolError("Unsupported format “\(raw)”. Use png, jpeg, heic or tiff.")
        }
        return format
    }

    private static func askQualityIfNeeded(host: any FileToolsHost, format: ImageOutputFormat) async throws -> Int? {
        guard format.isLossy else { return nil }
        let raw = try await FileToolsAsk.text(
            host,
            title: "Quality 1-100 for \(format.displayName) (default 85)",
            placeholder: "85"
        )
        return try parseQuality(raw, defaultQuality: 85)
    }

    private static func parseQuality(_ raw: String, defaultQuality: Int) throws -> Int {
        if raw.isEmpty { return defaultQuality }
        guard let value = parseDigits(raw), (1...100).contains(value) else {
            throw FileToolError("Quality must be a whole number from 1 to 100 (got “\(raw)”).")
        }
        return value
    }

    private static func parseMaxDimension(_ raw: String) throws -> Int {
        guard let value = parseDigits(raw), value > 0 else {
            throw FileToolError("Max dimension must be a positive whole number like 1600 (got “\(raw)”).")
        }
        guard value <= 100_000 else {
            throw FileToolError("Max dimension is too large (maximum 100000 px).")
        }
        return value
    }

    private static func parseDigits(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else { return nil }
        return Int(raw)
    }

    private static func baseName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }

    private static func sibling(_ name: String, of url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(name)
    }
}
