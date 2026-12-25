import CoreGraphics
import Foundation
import PDFKit
import Quartz
import PaletteCore
import PalettePluginSDK
import FileToolsCore

/// Page-range syntax shared by the split, extract, rotate and delete tools.
public struct PageRangeSegment: Equatable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    public var pages: [Int] { Array(start...end) }
}

public enum PageRangeParser {
    /// Parses `1-3,5` against a 1-based `pageCount`. Returns segments in the
    /// order written. Rejects empty, non-numeric, zero, reversed and
    /// out-of-range entries instead of guessing.
    public static func parse(_ raw: String, pageCount: Int) throws -> [PageRangeSegment] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FileToolError("Page range is empty.") }
        guard pageCount > 0 else { throw FileToolError("The PDF has no pages.") }
        let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var segments: [PageRangeSegment] = []
        for part in parts {
            guard !part.isEmpty else {
                throw FileToolError("Page range “\(trimmed)” has an empty entry. Use pages like 1-3,5.")
            }
            let pieces = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let start: Int
            let end: Int
            if pieces.count == 1 {
                guard let value = parsePageNumber(pieces[0]) else {
                    throw FileToolError("Invalid page number “\(part)”. Use pages like 1-3,5.")
                }
                start = value
                end = value
            } else if pieces.count == 2 {
                guard let first = parsePageNumber(pieces[0]), let second = parsePageNumber(pieces[1]) else {
                    throw FileToolError("Invalid page range “\(part)”. Use pages like 1-3,5.")
                }
                start = first
                end = second
            } else {
                throw FileToolError("Invalid page range “\(part)”. Use pages like 1-3,5.")
            }
            guard start >= 1, end >= 1 else {
                throw FileToolError("Page numbers start at 1 (got “\(part)”).")
            }
            guard start <= end else {
                throw FileToolError("Page range “\(part)” is reversed; write it as \(end)-\(start).")
            }
            guard end <= pageCount else {
                throw FileToolError("Page \(end) is out of range — the PDF has \(pageCount) page\(pageCount == 1 ? "" : "s").")
            }
            segments.append(PageRangeSegment(start: start, end: end))
        }
        return segments
    }

    private static func parsePageNumber(_ text: String) -> Int? {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else { return nil }
        return Int(text)
    }
}

public enum PDFCore {
    public static let pluginID = "pdf"
    public static let version = "3.3.0"
    public static let triggers = ["pdf"]

    public static let declaration = PluginDeclaration(
        id: pluginID,
        name: "PDF Toolkit",
        version: version,
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "pdf", capability: "command", label: "PDF Toolkit"),
        ]
    )

    public static let tools: [FileToolDescriptor] = [
        FileToolDescriptor(
            id: "pageCount",
            title: "PDF Page Count",
            subtitle: "Show how many pages a PDF has.",
            icon: "number",
            actionTitle: "Choose PDF…",
            keywords: ["pages", "page count", "count", "length", "info"]
        ),
        FileToolDescriptor(
            id: "split",
            title: "Split PDF",
            subtitle: "One PDF per page, or separate PDFs for ranges like 1-3,5; saved beside the source.",
            icon: "scissors",
            actionTitle: "Choose PDF…",
            keywords: ["split", "pages", "separate", "range", "extract"]
        ),
        FileToolDescriptor(
            id: "extract",
            title: "Extract Pages",
            subtitle: "Pull pages (e.g. 1-3,5) into one new PDF beside the source.",
            icon: "doc.on.doc",
            actionTitle: "Choose PDF…",
            keywords: ["extract", "pages", "range", "subset", "copy"]
        ),
        FileToolDescriptor(
            id: "merge",
            title: "Merge PDFs",
            subtitle: "Combine multiple PDFs into one, ordered naturally by filename.",
            icon: "arrow.triangle.merge",
            actionTitle: "Choose PDFs…",
            keywords: ["merge", "combine", "join", "concatenate"]
        ),
        FileToolDescriptor(
            id: "encrypt",
            title: "Add Password",
            subtitle: "Encrypt a PDF with a password typed securely; the password is never saved or logged.",
            icon: "lock",
            actionTitle: "Choose PDF…",
            keywords: ["password", "encrypt", "protect", "lock", "secure"]
        ),
        FileToolDescriptor(
            id: "decrypt",
            title: "Remove Password",
            subtitle: "Unlock a PDF with its current password and save an unencrypted copy beside it.",
            icon: "lock.open",
            actionTitle: "Choose PDF…",
            keywords: ["password", "decrypt", "unlock", "remove", "locked"]
        ),
        FileToolDescriptor(
            id: "imagesToPDF",
            title: "Images to PDF",
            subtitle: "Turn PNG, JPEG, HEIC, TIFF, BMP or WebP images into one PDF, ordered naturally by filename.",
            icon: "photo.on.rectangle",
            actionTitle: "Choose Images…",
            keywords: ["images", "photos", "png", "jpeg", "heic", "tiff", "convert", "pdf"]
        ),
        FileToolDescriptor(
            id: "rotate",
            title: "Rotate Pages",
            subtitle: "Rotate all or selected pages by 90, 180 or 270 degrees.",
            icon: "rotate.right",
            actionTitle: "Choose PDF…",
            keywords: ["rotate", "turn", "orientation", "pages"]
        ),
        FileToolDescriptor(
            id: "deletePages",
            title: "Delete Pages",
            subtitle: "Remove a page range (e.g. 2-4) and save a copy; all pages cannot be removed.",
            icon: "trash",
            actionTitle: "Choose PDF…",
            keywords: ["delete", "remove", "pages", "drop", "trim"]
        ),
        FileToolDescriptor(
            id: "extractText",
            title: "Extract Text",
            subtitle: "Save the PDF's selectable text as a .txt file beside the source.",
            icon: "doc.plaintext",
            actionTitle: "Choose PDF…",
            keywords: ["text", "extract", "copy", "txt", "content"]
        ),
        FileToolDescriptor(
            id: "compress",
            title: "Compress PDF",
            subtitle: "Best-effort recompress; only writes a copy when it is smaller than the original.",
            icon: "arrow.down.circle",
            actionTitle: "Choose PDF…",
            keywords: ["compress", "shrink", "reduce", "optimize", "size"]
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
            badge: "PDF",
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
            return await FileToolsRun.fail(FileToolError("Unknown PDF tool '\(actionID)'."), host: host)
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
        case "pageCount": return try await pageCount(host: host)
        case "split": return try await split(host: host)
        case "extract": return try await extract(host: host)
        case "merge": return try await merge(host: host)
        case "encrypt": return try await encrypt(host: host)
        case "decrypt": return try await decrypt(host: host)
        case "imagesToPDF": return try await imagesToPDF(host: host)
        case "rotate": return try await rotate(host: host)
        case "deletePages": return try await deletePages(host: host)
        case "extractText": return try await extractText(host: host)
        case "compress": return try await compress(host: host)
        default: throw FileToolError("Unknown PDF tool '\(toolID)'.")
        }
    }

    // MARK: - Split

    private static func split(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to split")
        let document = try loadUnlocked(source)
        let mode = try await FileToolsAsk.text(
            host,
            title: "Split “\(source.lastPathComponent)” — mode",
            placeholder: "all, or page ranges like 1-3,5"
        )
        let directory = source.deletingLastPathComponent()
        let base = baseName(source)
        if mode.lowercased() == "all" {
            let pages = document.pageCount
            let desired = FileToolsFiles.uniqueURL(
                for: directory.appendingPathComponent("\(base)-pages", isDirectory: true),
                isDirectory: true
            )
            let fm = FileManager.default
            let temp = directory.appendingPathComponent(".\(desired.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: true)
            do {
                try fm.createDirectory(at: temp, withIntermediateDirectories: true)
                for index in 0..<pages {
                    guard let page = document.page(at: index) else {
                        throw FileToolError("Could not read page \(index + 1) of “\(source.lastPathComponent)”.")
                    }
                    let single = PDFDocument()
                    single.insert(copyPage(page), at: 0)
                    let file = temp.appendingPathComponent("page-\(index + 1).pdf")
                    guard single.write(to: file) else {
                        throw FileToolError("Could not write page \(index + 1).")
                    }
                }
                guard !fm.fileExists(atPath: desired.path) else {
                    throw FileToolError("Output folder already exists: “\(desired.lastPathComponent)”.")
                }
                try fm.moveItem(at: temp, to: desired)
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
            return .success(
                "Split “\(source.lastPathComponent)” into \(pages) page PDFs → \(desired.path)",
                outputs: [desired.path],
                reveal: desired.path
            )
        }
        let segments = try PageRangeParser.parse(mode, pageCount: document.pageCount)
        var outputs: [URL] = []
        do {
            for segment in segments {
                let name = segment.start == segment.end
                    ? "\(base)-page-\(segment.start).pdf"
                    : "\(base)-pages-\(segment.start)-\(segment.end).pdf"
                let destination = FileToolsFiles.uniqueURL(for: directory.appendingPathComponent(name))
                let part = PDFDocument()
                for number in segment.start...segment.end {
                    guard let page = document.page(at: number - 1) else {
                        throw FileToolError("Could not read page \(number) of “\(source.lastPathComponent)”.")
                    }
                    part.insert(copyPage(page), at: part.pageCount)
                }
                try write(part, to: destination)
                outputs.append(destination)
            }
        } catch {
            for url in outputs { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        let names = outputs.map(\.lastPathComponent).joined(separator: ", ")
        return .success(
            "Split “\(source.lastPathComponent)” into \(outputs.count) file\(outputs.count == 1 ? "" : "s") beside the source: \(names)",
            outputs: outputs.map(\.path),
            reveal: outputs.first?.path
        )
    }

    // MARK: - Extract pages

    private static func extract(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to extract pages from")
        let document = try loadUnlocked(source)
        let raw = try await FileToolsAsk.text(
            host,
            title: "Pages to extract from “\(source.lastPathComponent)”",
            placeholder: "e.g. 1-3,5"
        )
        let segments = try PageRangeParser.parse(raw, pageCount: document.pageCount)
        let output = PDFDocument()
        for segment in segments {
            for number in segment.start...segment.end {
                guard let page = document.page(at: number - 1) else {
                    throw FileToolError("Could not read page \(number) of “\(source.lastPathComponent)”.")
                }
                output.insert(copyPage(page), at: output.pageCount)
            }
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-extracted.pdf", of: source)
        )
        try write(output, to: destination)
        return .success(
            "Extracted \(output.pageCount) page\(output.pageCount == 1 ? "" : "s") from “\(source.lastPathComponent)” → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Merge

    private static func merge(host: any FileToolsHost) async throws -> FileToolResult {
        guard let selected = try await FileToolsPick.files(
            host: host,
            title: "Choose PDFs to merge",
            extensions: ["pdf"],
            multiple: true
        ), !selected.isEmpty else {
            throw FileToolsCancelled()
        }
        guard selected.count >= 2 else {
            throw FileToolError("Select at least two PDFs to merge.")
        }
        let ordered = FileToolsNaturalOrder.sorted(selected)
        var documents: [PDFDocument] = []
        for url in ordered {
            documents.append(try loadUnlocked(url))
        }
        let first = ordered[0]
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(first))-merged.pdf", of: first)
        )
        let output = PDFDocument()
        for document in documents {
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                output.insert(copyPage(page), at: output.pageCount)
            }
        }
        try write(output, to: destination)
        return .success(
            "Merged \(documents.count) PDFs (\(output.pageCount) pages) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Add password

    private static func encrypt(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to password-protect")
        guard let document = PDFDocument(url: source) else {
            throw FileToolError("“\(source.lastPathComponent)” is not a valid PDF (it may be corrupt).")
        }
        if document.isLocked || document.isEncrypted {
            throw FileToolError("“\(source.lastPathComponent)” is already encrypted. Remove its password first.")
        }
        guard document.pageCount > 0 else {
            throw FileToolError("“\(source.lastPathComponent)” has no pages.")
        }
        let password = try await FileToolsAsk.secret(
            host,
            title: "Password for “\(source.lastPathComponent)”",
            placeholder: "Password"
        )
        guard !password.isEmpty else { throw FileToolError("Password cannot be empty.") }
        let confirmation = try await FileToolsAsk.secret(
            host,
            title: "Confirm password for “\(source.lastPathComponent)”",
            placeholder: "Repeat password"
        )
        guard password == confirmation else { throw FileToolError("Passwords do not match.") }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-protected.pdf", of: source)
        )
        let options: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: password,
            .ownerPasswordOption: password,
        ]
        try write(document, to: destination, options: options)
        guard let check = PDFDocument(url: destination), check.isLocked else {
            try? FileManager.default.removeItem(at: destination)
            throw FileToolError("PDFKit could not encrypt “\(source.lastPathComponent)”.")
        }
        guard check.unlock(withPassword: password), check.pageCount == document.pageCount else {
            try? FileManager.default.removeItem(at: destination)
            throw FileToolError("The encrypted copy of “\(source.lastPathComponent)” did not verify.")
        }
        return .success(
            "Added password to “\(source.lastPathComponent)” (\(document.pageCount) pages) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Remove password

    private static func decrypt(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a password-protected PDF")
        guard let document = PDFDocument(url: source) else {
            throw FileToolError("“\(source.lastPathComponent)” is not a valid PDF (it may be corrupt).")
        }
        guard document.isEncrypted else {
            throw FileToolError("“\(source.lastPathComponent)” is not password-protected.")
        }
        var password = ""
        if document.isLocked {
            password = try await FileToolsAsk.secret(
                host,
                title: "Current password for “\(source.lastPathComponent)”",
                placeholder: "Password"
            )
            guard !password.isEmpty else { throw FileToolError("Password cannot be empty.") }
            guard document.unlock(withPassword: password) else {
                throw FileToolError("Wrong password — could not unlock “\(source.lastPathComponent)”.")
            }
        }
        guard !document.isLocked else {
            throw FileToolError("Could not unlock “\(source.lastPathComponent)”.")
        }
        guard let cgDocument = CGPDFDocument(source as CFURL) else {
            throw FileToolError("Could not read “\(source.lastPathComponent)”.")
        }
        if !cgDocument.isUnlocked, !cgDocument.unlockWithPassword(password) {
            throw FileToolError("Wrong password — could not unlock “\(source.lastPathComponent)”.")
        }
        guard cgDocument.isUnlocked else {
            throw FileToolError("Could not unlock “\(source.lastPathComponent)”.")
        }
        let pageCount = cgDocument.numberOfPages
        guard pageCount > 0 else {
            throw FileToolError("“\(source.lastPathComponent)” has no pages.")
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-unlocked.pdf", of: source)
        )
        try FileToolsFiles.withAtomicOutput(at: destination) { temp in
            // Rewriting an unlocked encrypted document with document.write() keeps it
            // encrypted. Copy its pages into a fresh document for a real unencrypted
            // copy that keeps annotations and metadata, then fall back to redraw only
            // when that copy cannot be verified.
            let fresh = PDFDocument()
            var copiedAll = false
            if document.pageCount == pageCount {
                for index in 0..<pageCount {
                    guard let page = document.page(at: index),
                          let copied = page.copy() as? PDFPage else { break }
                    fresh.insert(copied, at: fresh.pageCount)
                }
                copiedAll = fresh.pageCount == pageCount
            }
            if copiedAll {
                fresh.documentAttributes = document.documentAttributes
                fresh.outlineRoot = document.outlineRoot
                if fresh.write(to: temp),
                   let direct = PDFDocument(url: temp),
                   !direct.isEncrypted,
                   !direct.isLocked,
                   direct.pageCount == pageCount {
                    return
                }
            }
            let fm = FileManager.default
            let intermediate = temp.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).cg.pdf")
            defer { try? fm.removeItem(at: intermediate) }
            var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let context = CGContext(intermediate as CFURL, mediaBox: &defaultBox, nil) else {
                throw FileToolError("Could not rewrite “\(source.lastPathComponent)” without encryption.")
            }
            for number in 1...pageCount {
                guard let page = cgDocument.page(at: number) else { continue }
                var box = page.getBoxRect(.mediaBox)
                if box.isEmpty { box = CGRect(x: 0, y: 0, width: 612, height: 792) }
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                let info: [CFString: Any] = [kCGPDFContextMediaBox: boxData]
                context.beginPDFPage(info as CFDictionary)
                context.drawPDFPage(page)
                context.endPDFPage()
            }
            context.closePDF()
            guard let rewritten = PDFDocument(url: intermediate) else {
                throw FileToolError("Could not rewrite “\(source.lastPathComponent)” without encryption.")
            }
            guard rewritten.pageCount == pageCount else {
                throw FileToolError("Could not rewrite every page of “\(source.lastPathComponent)”.")
            }
            for index in 0..<pageCount {
                if let rotation = document.page(at: index)?.rotation, rotation != 0 {
                    rewritten.page(at: index)?.rotation = rotation
                }
            }
            guard rewritten.write(to: temp) else {
                throw FileToolError("Could not write “\(destination.lastPathComponent)”.")
            }
        }
        guard let check = PDFDocument(url: destination), !check.isEncrypted, !check.isLocked, check.pageCount == pageCount else {
            try? FileManager.default.removeItem(at: destination)
            throw FileToolError("The unlocked copy of “\(source.lastPathComponent)” did not verify.")
        }
        return .success(
            "Removed password from “\(source.lastPathComponent)” (\(pageCount) pages) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Images to PDF

    private static func pageCount(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to inspect")
        var count = PDFDocument(url: source)?.pageCount ?? 0
        if count == 0 {
            count = CGPDFDocument(source as CFURL)?.numberOfPages ?? 0
        }
        guard count > 0 else {
            throw FileToolError("“\(source.lastPathComponent)” is not a valid PDF (it may be corrupt).")
        }
        return .success("“\(source.lastPathComponent)” has \(count) page\(count == 1 ? "" : "s").")
    }

    private static func imagesToPDF(host: any FileToolsHost) async throws -> FileToolResult {
        guard let selected = try await FileToolsPick.files(
            host: host,
            title: "Choose images to combine into a PDF",
            extensions: ["png", "jpg", "jpeg", "heic", "tiff", "tif", "bmp", "webp"],
            multiple: true
        ), !selected.isEmpty else {
            throw FileToolsCancelled()
        }
        let ordered = FileToolsNaturalOrder.sorted(selected)
        var images: [DecodedImage] = []
        for url in ordered {
            images.append(try FileToolsImage.decode(url))
        }
        let first = ordered[0]
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(first))-images.pdf", of: first)
        )
        try FileToolsFiles.withAtomicOutput(at: destination) { temp in
            var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let context = CGContext(temp as CFURL, mediaBox: &defaultBox, nil) else {
                throw FileToolError("Could not create the PDF.")
            }
            for image in images {
                let width = CGFloat(image.width)
                let height = CGFloat(image.height)
                var box = CGRect(x: 0, y: 0, width: width, height: height)
                let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
                context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
                context.draw(image.image, in: box)
                context.endPDFPage()
            }
            context.closePDF()
        }
        guard let check = PDFDocument(url: destination), check.pageCount == images.count else {
            try? FileManager.default.removeItem(at: destination)
            throw FileToolError("The image PDF did not verify.")
        }
        return .success(
            "Combined \(images.count) image\(images.count == 1 ? "" : "s") into a PDF (\(images.count) page\(images.count == 1 ? "" : "s")) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Rotate

    private static func rotate(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to rotate pages in")
        let document = try loadUnlocked(source)
        let rawDegrees = try await FileToolsAsk.text(
            host,
            title: "Rotation for “\(source.lastPathComponent)”",
            placeholder: "90, 180 or 270"
        )
        guard let degrees = Int(rawDegrees), [90, 180, 270].contains(degrees) else {
            throw FileToolError("Rotation must be 90, 180 or 270 degrees (got “\(rawDegrees)”).")
        }
        let rawPages = try await FileToolsAsk.text(
            host,
            title: "Pages to rotate",
            placeholder: "Leave empty for all pages, or e.g. 1-3,5"
        )
        let numbers: [Int]
        if rawPages.isEmpty {
            numbers = Array(1...document.pageCount)
        } else {
            let segments = try PageRangeParser.parse(rawPages, pageCount: document.pageCount)
            numbers = Array(Set(segments.flatMap(\.pages))).sorted()
        }
        for number in numbers {
            guard let page = document.page(at: number - 1) else { continue }
            page.rotation = ((page.rotation + degrees) % 360 + 360) % 360
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-rotated.pdf", of: source)
        )
        try write(document, to: destination)
        return .success(
            "Rotated \(numbers.count) page\(numbers.count == 1 ? "" : "s") of “\(source.lastPathComponent)” by \(degrees)° → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Delete pages

    private static func deletePages(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to delete pages from")
        let document = try loadUnlocked(source)
        let raw = try await FileToolsAsk.text(
            host,
            title: "Pages to delete from “\(source.lastPathComponent)”",
            placeholder: "e.g. 2-4"
        )
        let segments = try PageRangeParser.parse(raw, pageCount: document.pageCount)
        let removed = Set(segments.flatMap(\.pages))
        guard removed.count < document.pageCount else {
            throw FileToolError("Cannot delete all \(document.pageCount) page\(document.pageCount == 1 ? "" : "s") — at least one page must remain.")
        }
        let output = PDFDocument()
        for number in 1...document.pageCount where !removed.contains(number) {
            guard let page = document.page(at: number - 1) else { continue }
            output.insert(copyPage(page), at: output.pageCount)
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-trimmed.pdf", of: source)
        )
        try write(output, to: destination)
        return .success(
            "Deleted \(removed.count) page\(removed.count == 1 ? "" : "s") from “\(source.lastPathComponent)”; \(output.pageCount) remain → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Extract text

    private static func extractText(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to extract text from")
        let document = try loadUnlocked(source)
        let text = document.string ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FileToolError("No extractable text found in “\(source.lastPathComponent)” — it may be scanned images.")
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source)).txt", of: source)
        )
        try FileToolsFiles.writeString(text, to: destination)
        return .success(
            "Extracted \(text.count) characters from “\(source.lastPathComponent)” → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    // MARK: - Compress

    private static func compress(host: any FileToolsHost) async throws -> FileToolResult {
        let source = try await pickOnePDF(host: host, title: "Choose a PDF to compress")
        let document = try loadUnlocked(source)
        let fm = FileManager.default
        let originalSize = FileToolsFiles.fileSize(source)
        let directory = source.deletingLastPathComponent()
        let token = UUID().uuidString
        let pdfKitCandidate = directory.appendingPathComponent(".\(source.lastPathComponent).\(token).pdfkit.pdf")
        let quartzCandidate = directory.appendingPathComponent(".\(source.lastPathComponent).\(token).quartz.pdf")
        defer {
            try? fm.removeItem(at: pdfKitCandidate)
            try? fm.removeItem(at: quartzCandidate)
        }

        var best: (url: URL, size: Int64, label: String)?
        func consider(_ url: URL, label: String) {
            guard let size = validCandidateSize(url, original: document) else { return }
            if let current = best {
                if size < current.size { best = (url, size, label) }
            } else {
                best = (url, size, label)
            }
        }

        // Candidate 1: PDFKit re-write with image optimization options.
        let options: [PDFDocumentWriteOption: Any] = [
            .saveImagesAsJPEGOption: true,
            .optimizeImagesForScreenOption: true,
        ]
        if document.write(to: pdfKitCandidate, withOptions: options) {
            consider(pdfKitCandidate, label: "PDFKit image optimization")
        }

        // Candidate 2: re-render through CoreGraphics with the system Reduce
        // File Size Quartz filter. Skipped when any page has annotations or
        // the document has outlines so links, forms and bookmarks are not flattened.
        let hasAnnotations = (0..<document.pageCount).contains { index in
            !(document.page(at: index)?.annotations.isEmpty ?? true)
        }
        let hasOutline = document.outlineRoot != nil
        if !hasAnnotations, !hasOutline, FileManager.default.isReadableFile(atPath: quartzFilterPath),
           let cgDocument = CGPDFDocument(source as CFURL), cgDocument.isUnlocked,
           rewriteWithQuartzFilter(cgDocument, to: quartzCandidate, filterPath: quartzFilterPath) {
            consider(quartzCandidate, label: "Reduce File Size")
        }

        guard let best, best.size < originalSize, originalSize > 0 else {
            let reason: String
            if let best {
                reason = "the best recompressed copy (\(FileToolsFormat.bytes(best.size))) was not smaller than the original (\(FileToolsFormat.bytes(originalSize)))"
            } else {
                reason = "the recompressed copies could not be written"
            }
            return .success("Kept original “\(source.lastPathComponent)” (\(FileToolsFormat.bytes(originalSize))): \(reason). No file was changed.")
        }
        let destination = FileToolsFiles.uniqueURL(
            for: sibling("\(baseName(source))-compressed.pdf", of: source)
        )
        do {
            guard !fm.fileExists(atPath: destination.path) else {
                throw FileToolError("Output already exists: “\(destination.lastPathComponent)”.")
            }
            try fm.moveItem(at: best.url, to: destination)
        } catch let error as FileToolError {
            throw error
        } catch {
            throw FileToolError("Could not save the compressed PDF: \(error.localizedDescription)")
        }
        let saved = originalSize - best.size
        let percent = Int((Double(saved) / Double(originalSize) * 100).rounded())
        return .success(
            "Compressed “\(source.lastPathComponent)”: \(FileToolsFormat.bytes(originalSize)) → \(FileToolsFormat.bytes(best.size)) (saved \(percent)%, \(best.label)) → \(destination.path)",
            outputs: [destination.path],
            reveal: destination.path
        )
    }

    private static let quartzFilterPath = "/System/Library/Filters/Reduce File Size.qfilter"

    /// Returns the candidate's size when it opens, stays unlocked, keeps the
    /// page count and preserves the original selectable text.
    /// Counts outline items recursively so compression cannot silently drop bookmarks.
    private static func outlineItemCount(_ outline: PDFOutline?) -> Int {
        guard let outline else { return 0 }
        var count = 0
        for index in 0..<outline.numberOfChildren {
            if let child = outline.child(at: index) {
                count += 1 + outlineItemCount(child)
            }
        }
        return count
    }

    private static func validCandidateSize(_ url: URL, original: PDFDocument) -> Int64? {
        let size = FileToolsFiles.fileSize(url)
        guard size > 0, let check = PDFDocument(url: url), !check.isLocked,
              check.pageCount == original.pageCount else { return nil }
        let originalText = normalizedText(original.string ?? "")
        let candidateText = normalizedText(check.string ?? "")
        guard originalText.isEmpty || originalText == candidateText else { return nil }
        guard outlineItemCount(check.outlineRoot) == outlineItemCount(original.outlineRoot) else { return nil }
        for index in 0..<original.pageCount {
            guard let originalPage = original.page(at: index),
                  let candidatePage = check.page(at: index),
                  originalPage.annotations.count == candidatePage.annotations.count else { return nil }
        }
        return size
    }

    private static func rewriteWithQuartzFilter(_ document: CGPDFDocument, to url: URL, filterPath: String) -> Bool {
        guard document.numberOfPages > 0,
              let filter = QuartzFilter(url: URL(fileURLWithPath: filterPath)) else { return false }
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &defaultBox, nil) else { return false }
        guard filter.apply(to: context) else { return false }
        for number in 1...document.numberOfPages {
            guard let page = document.page(at: number) else { return false }
            var box = page.getBoxRect(.mediaBox)
            if box.isEmpty { box = CGRect(x: 0, y: 0, width: 612, height: 792) }
            let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
            let info: [CFString: Any] = [kCGPDFContextMediaBox: boxData]
            context.beginPDFPage(info as CFDictionary)
            context.drawPDFPage(page)
            context.endPDFPage()
        }
        context.closePDF()
        return true
    }

    private static func normalizedText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Helpers

    private static func pickOnePDF(host: any FileToolsHost, title: String) async throws -> URL {
        guard let urls = try await FileToolsPick.files(host: host, title: title, extensions: ["pdf"], multiple: false),
              let first = urls.first else {
            throw FileToolsCancelled()
        }
        return first
    }

    private static func loadUnlocked(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else {
            throw FileToolError("“\(url.lastPathComponent)” is not a valid PDF (it may be corrupt).")
        }
        if document.isLocked {
            throw FileToolError("“\(url.lastPathComponent)” is password-protected. Use Remove Password first.")
        }
        guard document.pageCount > 0 else {
            throw FileToolError("“\(url.lastPathComponent)” has no pages.")
        }
        return document
    }

    private static func write(
        _ document: PDFDocument,
        to destination: URL,
        options: [PDFDocumentWriteOption: Any]? = nil
    ) throws {
        try FileToolsFiles.withAtomicOutput(at: destination) { temp in
            let wrote: Bool
            if let options {
                wrote = document.write(to: temp, withOptions: options)
            } else {
                wrote = document.write(to: temp)
            }
            guard wrote else {
                throw FileToolError("Could not write “\(destination.lastPathComponent)”.")
            }
        }
    }

    private static func copyPage(_ page: PDFPage) -> PDFPage {
        (page.copy() as? PDFPage) ?? page
    }

    private static func baseName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }

    private static func sibling(_ name: String, of url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(name)
    }
}
