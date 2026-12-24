import CoreGraphics
import CoreText
import Foundation
import ImageIO
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore

enum FileToolsTestError: Error {
    case message(String)
}

final class FakeFileToolsHost: FileToolsHost, @unchecked Sendable {
    private let lock = NSLock()
    var pickFilesResults: [[String]?] = []
    var pickDirectoryResults: [String?] = []
    var promptResults: [String?] = []
    var confirmResults: [Bool] = []

    private var notificationsStorage: [(String, FileToolsNotifyLevel)] = []
    private var clipboardStorage: [String] = []
    private var revealedStorage: [String] = []
    private var openedStorage: [String] = []
    private var promptsStorage: [(FileToolsPromptKind, String)] = []
    private var pickFilesStorage: [(String, Bool, [String])] = []
    private var pickDirectoryStorage: [String] = []

    func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]? {
        lock.withLock {
            pickFilesStorage.append((title, multiple, extensions))
            return pickFilesResults.isEmpty ? nil : pickFilesResults.removeFirst()
        }
    }

    func pickDirectory(title: String) async -> String? {
        lock.withLock {
            pickDirectoryStorage.append(title)
            return pickDirectoryResults.isEmpty ? nil : pickDirectoryResults.removeFirst()
        }
    }

    func prompt(kind: FileToolsPromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock {
            promptsStorage.append((kind, title))
            return promptResults.isEmpty ? nil : promptResults.removeFirst()
        }
    }

    func confirm(title: String, message: String?, confirmTitle: String?) async -> Bool {
        lock.withLock {
            confirmTitlesStorage.append((title, message, confirmTitle))
            return confirmResults.isEmpty ? false : confirmResults.removeFirst()
        }
    }

    private var confirmTitlesStorage: [(String, String?, String?)] = []

    func notify(_ message: String, level: FileToolsNotifyLevel) async {
        lock.withLock { notificationsStorage.append((message, level)) }
    }

    func copyToClipboard(_ text: String) async {
        lock.withLock { clipboardStorage.append(text) }
    }

    func reveal(_ path: String) async {
        lock.withLock { revealedStorage.append(path) }
    }

    func open(_ path: String) async {
        lock.withLock { openedStorage.append(path) }
    }

    var notifications: [(String, FileToolsNotifyLevel)] { lock.withLock { notificationsStorage } }
    var messages: [String] { lock.withLock { notificationsStorage.map(\.0) } }
    var clipboard: [String] { lock.withLock { clipboardStorage } }
    var revealed: [String] { lock.withLock { revealedStorage } }
    var opened: [String] { lock.withLock { openedStorage } }
    var prompts: [(FileToolsPromptKind, String)] { lock.withLock { promptsStorage } }
    var pickFilesCalls: [(String, Bool, [String])] { lock.withLock { pickFilesStorage } }
    var pickDirectoryCalls: [String] { lock.withLock { pickDirectoryStorage } }
    var confirms: [(String, String?, String?)] { lock.withLock { confirmTitlesStorage } }
}

extension XCTestCase {
    func makeFileToolsTempRoot(_ label: String = "filetools") -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("palette-\(label)-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: root) }
        return root
    }

    func fileToolsRepoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func validateBundledManifest(
        id: String,
        stubExecutable: String,
        expectedTriggers: [String],
        expectedPermissions: [String],
        expectedPriority: Int = 54
    ) throws -> PluginManifest {
        let fm = FileManager.default
        let root = makeFileToolsTempRoot("manifest-\(id)")
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = fileToolsRepoRoot().appendingPathComponent("Resources/Plugins/\(id)/plugin.toml")
        try fm.copyItem(at: source, to: directory.appendingPathComponent("plugin.toml"))
        let stub = directory.appendingPathComponent(stubExecutable)
        try "#!/bin/sh\nexit 0\n".write(to: stub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let loaded = PluginManifestLoader.load(fromDirectory: directory)
        XCTAssertTrue(loaded.isValid, "\(loaded.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(loaded.manifest)
        XCTAssertEqual(manifest.id, id)
        XCTAssertEqual(manifest.name.count > 0, true)
        XCTAssertEqual(manifest.version, "3.3.0")
        XCTAssertEqual(manifest.capabilities, ["command"])
        XCTAssertEqual(manifest.permissions, expectedPermissions)
        XCTAssertEqual(manifest.triggers.map(\.trigger), expectedTriggers)
        XCTAssertTrue(manifest.triggers.allSatisfy { $0.capability == "command" })
        XCTAssertTrue(manifest.triggers.allSatisfy {
            ($0.label?.isEmpty == false) && ($0.shortName?.isEmpty == false) && ($0.icon?.isEmpty == false)
        })
        XCTAssertEqual(manifest.priority, expectedPriority)
        return manifest
    }
}

// MARK: - Fixtures

func makeFileToolsTestImage(width: Int, height: Int, noisy: Bool = false) -> CGImage {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    var state: UInt64 = 0x9E3779B97F4A7C15
    for y in 0..<height {
        for x in 0..<width {
            let offset = (y * width + x) * 4
            if noisy {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let value = UInt8((state >> 33) & 0xFF)
                pixels[offset] = value
                pixels[offset + 1] = value &* 3 &+ UInt8(x % 7)
                pixels[offset + 2] = UInt8((Int(value) + y) & 0xFF)
                pixels[offset + 3] = 255
            } else {
                pixels[offset] = UInt8((x * 255) / max(1, width - 1))
                pixels[offset + 1] = UInt8((y * 255) / max(1, height - 1))
                pixels[offset + 2] = 90
                pixels[offset + 3] = 255
            }
        }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )!
}

func writeFileToolsTestImage(
    to url: URL,
    width: Int,
    height: Int,
    format: ImageOutputFormat = .png,
    quality: Int? = nil,
    noisy: Bool = false,
    orientation: Int? = nil,
    alpha: Bool = false
) throws {
    let image: CGImage
    if alpha {
        // CGImageDestination writes the alpha channel of the source directly.
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 200
            pixels[i + 1] = 80
            pixels[i + 2] = 40
            pixels[i + 3] = 128
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    } else {
        image = makeFileToolsTestImage(width: width, height: height, noisy: noisy)
    }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil) else {
        throw FileToolsTestError.message("could not create image destination for \(url.lastPathComponent)")
    }
    var props: [CFString: Any] = [:]
    if let quality { props[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100.0 }
    if let orientation { props[kCGImagePropertyOrientation] = orientation }
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw FileToolsTestError.message("could not encode \(url.lastPathComponent)")
    }
}

func writeFileToolsTestPDF(url: URL, pages: [(text: String, width: CGFloat, height: CGFloat)]) throws {
    let fm = FileManager.default
    try? fm.removeItem(at: url)
    var defaultBox = CGRect(x: 0, y: 0, width: 300, height: 400)
    guard let context = CGContext(url as CFURL, mediaBox: &defaultBox, nil) else {
        throw FileToolsTestError.message("could not create PDF context")
    }
    for page in pages {
        var box = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
        if !page.text.isEmpty {
            let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
            let attributed = NSAttributedString(
                string: page.text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 20, y: page.height - 40)
            CTLineDraw(line, context)
        }
        context.endPDFPage()
    }
    context.closePDF()
}

func writeFileToolsTestPDF(url: URL, pageCount: Int) throws {
    let pages: [(text: String, width: CGFloat, height: CGFloat)] = (1...max(1, pageCount)).map {
        ("Page \($0) of test document", 300, 400)
    }
    try writeFileToolsTestPDF(url: url, pages: pages)
}

func writeFileToolsTestImagePDF(url: URL, pageCount: Int = 1, width: Int = 700, height: Int = 700) throws {
    let fm = FileManager.default
    try? fm.removeItem(at: url)
    var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let context = CGContext(url as CFURL, mediaBox: &defaultBox, nil) else {
        throw FileToolsTestError.message("could not create image PDF context")
    }
    let image = makeFileToolsTestImage(width: width, height: height, noisy: true)
    for _ in 0..<pageCount {
        var box = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
        context.draw(image, in: box)
        context.endPDFPage()
    }
    context.closePDF()
}
