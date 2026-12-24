import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import ImagePluginCore

final class ImagePluginTests: XCTestCase {
    private func invoke(_ tool: String, host: FakeFileToolsHost, root: URL) async -> PluginInvokeResult {
        await ImageCore.invoke(
            actionID: "run",
            actionValue: .string(tool),
            host: host,
            environment: FileToolsEnvironment(home: root, stateDirectory: root.appendingPathComponent("state"))
        )
    }

    func testManifestAndRows() throws {
        let manifest = try validateBundledManifest(
            id: "image",
            stubExecutable: "image-plugin",
            expectedTriggers: ["image"],
            expectedPermissions: ["notify", "files.read", "files.write"]
        )
        XCTAssertEqual(manifest.name, "Image Tools")
        XCTAssertEqual(manifest.triggers.first?.label, "Image Tools")
        XCTAssertEqual(manifest.groupOrder, 66)
        XCTAssertEqual(ImageCore.declaration.id, manifest.id)
        XCTAssertEqual(ImageCore.declaration.name, manifest.name)
        XCTAssertEqual(ImageCore.declaration.version, manifest.version)
        XCTAssertEqual(ImageCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))

        let rows = ImageCore.search(trigger: "image", query: "")
        XCTAssertEqual(rows.map(\.title), ["Convert Image", "Resize Image", "Compress Image"])
        XCTAssertEqual(rows.map(\.payload?.objectValue?["tool"]?.stringValue), ["convert", "resize", "compress"])
        XCTAssertTrue(rows.allSatisfy { $0.actions.count == 1 && $0.actions[0].kind == "custom" && $0.actions[0].value?.stringValue != nil })
        XCTAssertEqual(ImageCore.search(trigger: nil, query: "/image resize").map(\.title), ["Resize Image"])
        XCTAssertEqual(ImageCore.search(trigger: "image", query: "quality").map(\.title), ["Convert Image", "Compress Image"])
        XCTAssertEqual(ImageCore.search(trigger: "image", query: "nope").first?.id, "image:no-match")
        XCTAssertTrue(ImageCore.search(trigger: "image", query: "nope").first?.actions.isEmpty == true)
        XCTAssertTrue(ImageCore.search(trigger: "other", query: "").isEmpty)
    }

    func testConvertFormatsAndDefaults() async throws {
        let root = makeFileToolsTempRoot("image-convert")
        let source = root.appendingPathComponent("sample.png")
        try writeFileToolsTestImage(to: source, width: 320, height: 200, format: .png)
        let originalBytes = try Data(contentsOf: source)

        let jpegHost = FakeFileToolsHost()
        jpegHost.pickFilesResults = [[source.path]]
        jpegHost.promptResults = ["jpeg", "70"]
        let jpegResult = await invoke("convert", host: jpegHost, root: root)
        XCTAssertTrue(jpegResult.ok, jpegResult.message ?? "")
        let jpegURL = root.appendingPathComponent("sample.jpeg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: jpegURL.path))
        let jpegDecoded = try FileToolsImage.decode(jpegURL)
        XCTAssertEqual(jpegDecoded.width, 320)
        XCTAssertEqual(jpegDecoded.height, 200)
        XCTAssertEqual(FileToolsImage.format(of: jpegURL), .jpeg)
        XCTAssertEqual(jpegHost.revealed, [jpegURL.path])
        XCTAssertEqual(jpegHost.messages.last?.contains(jpegURL.path), true)
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(jpegHost.picksOrPromptKinds(jpegHost), [.text, .text])

        // Empty format defaults to jpeg, empty quality to 85; collision-safe output.
        let defaultHost = FakeFileToolsHost()
        defaultHost.pickFilesResults = [[source.path]]
        defaultHost.promptResults = ["", ""]
        let defaultResult = await invoke("convert", host: defaultHost, root: root)
        XCTAssertTrue(defaultResult.ok, defaultResult.message ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("sample 2.jpeg").path))
        XCTAssertEqual(try FileToolsImage.decode(root.appendingPathComponent("sample 2.jpeg")).width, 320)

        // Lossless format asks no quality prompt; same-extension output is collision-safe.
        let pngHost = FakeFileToolsHost()
        pngHost.pickFilesResults = [[source.path]]
        pngHost.promptResults = ["png"]
        let pngResult = await invoke("convert", host: pngHost, root: root)
        XCTAssertTrue(pngResult.ok, pngResult.message ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("sample 2.png").path))
        XCTAssertEqual(pngHost.prompts.count, 1, "PNG must not ask for a lossy quality")

        let tiffHost = FakeFileToolsHost()
        tiffHost.pickFilesResults = [[source.path]]
        tiffHost.promptResults = ["tiff"]
        let tiffResult = await invoke("convert", host: tiffHost, root: root)
        XCTAssertTrue(tiffResult.ok, tiffResult.message ?? "")
        let tiffURL = root.appendingPathComponent("sample.tiff")
        XCTAssertEqual(try FileToolsImage.decode(tiffURL).width, 320)

        let heicHost = FakeFileToolsHost()
        heicHost.pickFilesResults = [[source.path]]
        heicHost.promptResults = ["heic", "60"]
        let heicResult = await invoke("convert", host: heicHost, root: root)
        XCTAssertTrue(heicResult.ok, heicResult.message ?? "")
        let heicURL = root.appendingPathComponent("sample.heic")
        let heicDecoded = try FileToolsImage.decode(heicURL)
        XCTAssertEqual(heicDecoded.width, 320)
        XCTAssertEqual(heicDecoded.height, 200)
    }

    func testConvertValidationAndErrors() async throws {
        let root = makeFileToolsTempRoot("image-errors")
        let source = root.appendingPathComponent("sample.png")
        try writeFileToolsTestImage(to: source, width: 100, height: 80, format: .png)

        for (prompts, expected) in [
            (["gif"], "Unsupported format"),
            (["jpeg", "0"], "Quality must be a whole number from 1 to 100"),
            (["jpeg", "101"], "Quality must be a whole number from 1 to 100"),
            (["jpeg", "abc"], "Quality must be a whole number from 1 to 100"),
        ] {
            let host = FakeFileToolsHost()
            host.pickFilesResults = [[source.path]]
            host.promptResults = prompts
            let result = await invoke("convert", host: host, root: root)
            XCTAssertFalse(result.ok, "\(prompts)")
            XCTAssertTrue(result.message?.contains(expected) == true, result.message ?? "")
            XCTAssertEqual(host.notifications.last?.1, .error)
        }
        // A partial prompt sequence cancelled midway stays quiet.
        let cancelHost = FakeFileToolsHost()
        cancelHost.pickFilesResults = [[source.path]]
        cancelHost.promptResults = ["jpeg"]
        let cancelled = await invoke("convert", host: cancelHost, root: root)
        XCTAssertTrue(cancelled.ok)
        XCTAssertEqual(cancelled.message, "Cancelled")
        XCTAssertTrue(cancelHost.messages.isEmpty)

        // Picker cancel.
        let pickCancel = FakeFileToolsHost()
        let pickCancelled = await invoke("convert", host: pickCancel, root: root)
        XCTAssertEqual(pickCancelled.message, "Cancelled")
        XCTAssertTrue(pickCancel.messages.isEmpty)

        // Unreadable image fails with a visible error.
        let fake = root.appendingPathComponent("fake.png")
        try "not an image".write(to: fake, atomically: true, encoding: .utf8)
        let fakeHost = FakeFileToolsHost()
        fakeHost.pickFilesResults = [[fake.path]]
        let fakeResult = await invoke("convert", host: fakeHost, root: root)
        XCTAssertFalse(fakeResult.ok)
        XCTAssertTrue(fakeResult.message?.contains("not a readable image") == true, fakeResult.message ?? "")
        XCTAssertEqual(fakeHost.notifications.last?.1, .error)

        // Nothing converted.
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertEqual(entries, ["fake.png", "sample.png"])
    }

    func testResizePreservesAspectAndValidates() async throws {
        let root = makeFileToolsTempRoot("image-resize")
        let source = root.appendingPathComponent("sample.png")
        try writeFileToolsTestImage(to: source, width: 400, height: 300, format: .png)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        host.promptResults = ["160", ""]
        let result = await invoke("resize", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("sample-resized.png")
        let decoded = try FileToolsImage.decode(out)
        XCTAssertEqual(decoded.width, 160)
        XCTAssertEqual(decoded.height, 120)
        XCTAssertEqual(host.revealed, [out.path])
        XCTAssertEqual(host.prompts.count, 2, "PNG resize must not ask for quality")

        // JPEG source: empty format keeps jpeg, then asks quality (empty = 85).
        let jpegSource = root.appendingPathComponent("photo.jpg")
        try writeFileToolsTestImage(to: jpegSource, width: 400, height: 300, format: .jpeg, quality: 95)
        let jpegHost = FakeFileToolsHost()
        jpegHost.pickFilesResults = [[jpegSource.path]]
        jpegHost.promptResults = ["200", "", "50"]
        let jpegResult = await invoke("resize", host: jpegHost, root: root)
        XCTAssertTrue(jpegResult.ok, jpegResult.message ?? "")
        let jpegOut = root.appendingPathComponent("photo-resized.jpeg")
        let jpegDecoded = try FileToolsImage.decode(jpegOut)
        XCTAssertEqual(jpegDecoded.width, 200)
        XCTAssertEqual(jpegDecoded.height, 150)
        XCTAssertEqual(jpegHost.prompts.count, 3)

        // Resizing a PNG to JPEG asks for quality.
        let pngToJpeg = FakeFileToolsHost()
        pngToJpeg.pickFilesResults = [[source.path]]
        pngToJpeg.promptResults = ["100", "jpeg", "70"]
        let converted = await invoke("resize", host: pngToJpeg, root: root)
        XCTAssertTrue(converted.ok, converted.message ?? "")
        let convertedImage = try FileToolsImage.decode(root.appendingPathComponent("sample-resized.jpeg"))
        XCTAssertEqual(convertedImage.width, 100)
        XCTAssertEqual(convertedImage.height, 75)

        for (prompts, expected) in [
            (["800"], "already 400×300"),
            (["400"], "already 400×300"),
            (["0"], "positive whole number"),
            (["-5"], "positive whole number"),
            (["abc"], "positive whole number"),
        ] {
            let badHost = FakeFileToolsHost()
            badHost.pickFilesResults = [[source.path]]
            badHost.promptResults = prompts
            let bad = await invoke("resize", host: badHost, root: root)
            XCTAssertFalse(bad.ok, "\(prompts)")
            XCTAssertTrue(bad.message?.contains(expected) == true, bad.message ?? "")
            XCTAssertEqual(badHost.notifications.last?.1, .error)
        }
    }

    func testCompressQualityAndHonestFallback() async throws {
        let root = makeFileToolsTempRoot("image-compress")
        let noisy = root.appendingPathComponent("noisy.jpg")
        try writeFileToolsTestImage(to: noisy, width: 400, height: 300, format: .jpeg, quality: 100, noisy: true)
        let originalSize = FileToolsFiles.fileSize(noisy)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[noisy.path]]
        host.promptResults = ["10"]
        let result = await invoke("compress", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("noisy-compressed.jpeg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), result.message ?? "")
        XCTAssertLessThan(FileToolsFiles.fileSize(out), originalSize)
        XCTAssertTrue(result.message?.contains("Compressed") == true)
        let decoded = try FileToolsImage.decode(out)
        XCTAssertEqual(decoded.width, 400)
        XCTAssertEqual(decoded.height, 300)
        XCTAssertEqual(host.revealed, [out.path])
        XCTAssertEqual(try FileToolsImage.decode(noisy).width, 400, "original untouched")

        // PNG source re-encodes to JPEG.
        let png = root.appendingPathComponent("shot.png")
        try writeFileToolsTestImage(to: png, width: 500, height: 400, format: .png, noisy: true)
        let pngSize = FileToolsFiles.fileSize(png)
        let pngHost = FakeFileToolsHost()
        pngHost.pickFilesResults = [[png.path]]
        pngHost.promptResults = ["15"]
        let pngResult = await invoke("compress", host: pngHost, root: root)
        XCTAssertTrue(pngResult.ok, pngResult.message ?? "")
        let pngOut = root.appendingPathComponent("shot-compressed.jpeg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pngOut.path), pngResult.message ?? "")
        XCTAssertLessThan(FileToolsFiles.fileSize(pngOut), pngSize)
        XCTAssertEqual(pngHost.revealed, [pngOut.path])

        // Tiny image cannot shrink: fallback reports honestly and writes nothing.
        let tiny = root.appendingPathComponent("tiny.jpg")
        try writeFileToolsTestImage(to: tiny, width: 4, height: 4, format: .jpeg, quality: 100)
        let tinySize = FileToolsFiles.fileSize(tiny)
        let tinyHost = FakeFileToolsHost()
        tinyHost.pickFilesResults = [[tiny.path]]
        tinyHost.promptResults = ["90"]
        let tinyResult = await invoke("compress", host: tinyHost, root: root)
        XCTAssertTrue(tinyResult.ok, tinyResult.message ?? "")
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("tiny-compressed.jpeg").path) {
            XCTAssertLessThan(FileToolsFiles.fileSize(root.appendingPathComponent("tiny-compressed.jpeg")), tinySize)
        } else {
            XCTAssertTrue(tinyResult.message?.contains("Kept original") == true, tinyResult.message ?? "")
            XCTAssertEqual(FileToolsFiles.fileSize(tiny), tinySize)
            XCTAssertTrue(tinyHost.revealed.isEmpty)
        }

        // Invalid quality is rejected.
        for bad in ["0", "101", "high"] {
            let badHost = FakeFileToolsHost()
            badHost.pickFilesResults = [[noisy.path]]
            badHost.promptResults = [bad]
            let badResult = await invoke("compress", host: badHost, root: root)
            XCTAssertFalse(badResult.ok, bad)
            XCTAssertTrue(badResult.message?.contains("Quality") == true, badResult.message ?? "")
        }
    }

    func testConvertAppliesExifOrientation() async throws {
        let root = makeFileToolsTempRoot("image-orient")
        let oriented = root.appendingPathComponent("oriented.jpg")
        try writeFileToolsTestImage(to: oriented, width: 300, height: 200, format: .jpeg, quality: 95, orientation: 6)
        let decoded = try FileToolsImage.decode(oriented)
        XCTAssertEqual(decoded.width, 200)
        XCTAssertEqual(decoded.height, 300)
        XCTAssertEqual(decoded.sourceWidth, 300)
        XCTAssertEqual(decoded.sourceHeight, 200)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[oriented.path]]
        host.promptResults = ["png"]
        let result = await invoke("convert", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = try FileToolsImage.decode(root.appendingPathComponent("oriented.png"))
        XCTAssertEqual(out.width, 200)
        XCTAssertEqual(out.height, 300)
    }
}

private extension FakeFileToolsHost {
    func picksOrPromptKinds(_ host: FakeFileToolsHost) -> [FileToolsPromptKind] {
        host.prompts.map(\.0)
    }
}
