import Foundation
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore

final class FileToolsCoreTests: XCTestCase {
    func testUniqueURLUsesSpaceNumberSuffix() throws {
        let root = makeFileToolsTempRoot("core-unique")
        let fm = FileManager.default
        let desired = root.appendingPathComponent("report.pdf")
        XCTAssertEqual(FileToolsFiles.uniqueURL(for: desired).lastPathComponent, "report.pdf")
        try Data().write(to: desired)
        XCTAssertEqual(FileToolsFiles.uniqueURL(for: desired).lastPathComponent, "report 2.pdf")
        try Data().write(to: root.appendingPathComponent("report 2.pdf"))
        XCTAssertEqual(FileToolsFiles.uniqueURL(for: desired).lastPathComponent, "report 3.pdf")

        let folder = root.appendingPathComponent("folder", isDirectory: true)
        XCTAssertEqual(FileToolsFiles.uniqueURL(for: folder, isDirectory: true).lastPathComponent, "folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(FileToolsFiles.uniqueURL(for: folder, isDirectory: true).lastPathComponent, "folder 2")

        let noExt = root.appendingPathComponent("Makefile")
        try Data().write(to: noExt)
        XCTAssertEqual(FileToolsFiles.uniqueURL(for: noExt).lastPathComponent, "Makefile 2")
    }

    func testAtomicWriteRefusesOverwriteAndCleansTemporaryFile() throws {
        let root = makeFileToolsTempRoot("core-atomic")
        let dest = root.appendingPathComponent("out.txt")
        try FileToolsFiles.writeString("first", to: dest)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "first")

        XCTAssertThrowsError(try FileToolsFiles.writeString("second", to: dest)) { error in
            XCTAssertTrue(error.localizedDescription.contains("already exists"), error.localizedDescription)
        }
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "first")

        let failing = root.appendingPathComponent("never.txt")
        XCTAssertThrowsError(try FileToolsFiles.withAtomicOutput(at: failing) { temp in
            try Data("partial".utf8).write(to: temp)
            throw FileToolError("boom")
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: failing.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") }
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")

        let unchanged = root.appendingPathComponent("quiet.txt")
        XCTAssertThrowsError(try FileToolsFiles.withAtomicOutput(at: unchanged) { _ in
            // Body never creates the temp file.
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: unchanged.path))
    }

    func testNaturalOrder() {
        let names = ["file10.txt", "file2.txt", "File1.txt", "file02.txt", "file1.txt", "alpha.txt"]
        let sorted = names.sorted { FileToolsNaturalOrder.isOrderedBefore($0, $1) }
        XCTAssertEqual(sorted, ["alpha.txt", "File1.txt", "file1.txt", "file2.txt", "file02.txt", "file10.txt"])
        XCTAssertTrue(FileToolsNaturalOrder.isOrderedBefore("img2.png", "img10.png"))
        XCTAssertTrue(FileToolsNaturalOrder.isOrderedBefore("a", "B"))

        let root = makeFileToolsTempRoot("core-natural")
        let urls = ["f10.pdf", "f2.pdf", "f1.pdf"].map { root.appendingPathComponent($0) }
        XCTAssertEqual(FileToolsNaturalOrder.sorted(urls).map(\.lastPathComponent), ["f1.pdf", "f2.pdf", "f10.pdf"])
    }

    func testFormatBytes() {
        XCTAssertEqual(FileToolsFormat.bytes(0), "0 B")
        XCTAssertEqual(FileToolsFormat.bytes(1023), "1023 B")
        XCTAssertEqual(FileToolsFormat.bytes(1024), "1.0 KB")
        XCTAssertEqual(FileToolsFormat.bytes(1536), "1.5 KB")
        XCTAssertEqual(FileToolsFormat.bytes(1024 * 1024), "1.0 MB")
    }

    func testTriggerResolutionAndRowFiltering() {
        let triggers = ["pdf"]
        let withHint = FileToolsTrigger.resolve(trigger: "PDF", query: "split", triggers: triggers)
        XCTAssertEqual(withHint?.trigger, "pdf")
        XCTAssertEqual(withHint?.query, "split")
        let slash = FileToolsTrigger.resolve(trigger: nil, query: "/pdf split pages", triggers: triggers)
        XCTAssertEqual(slash?.trigger, "pdf")
        XCTAssertEqual(slash?.query, "split pages")
        let word = FileToolsTrigger.resolve(trigger: nil, query: "pdf merge", triggers: triggers)
        XCTAssertEqual(word?.query, "merge")
        XCTAssertNil(FileToolsTrigger.resolve(trigger: nil, query: "pdf", triggers: ["other"]))
        XCTAssertNil(FileToolsTrigger.resolve(trigger: "other", query: "", triggers: triggers))
        XCTAssertNil(FileToolsTrigger.resolve(trigger: nil, query: "   ", triggers: triggers))

        let tools = [
            FileToolDescriptor(id: "one", title: "Split PDF", subtitle: "Every page", icon: "scissors", actionTitle: "Choose…", keywords: ["pages"]),
            FileToolDescriptor(id: "two", title: "Merge PDF", subtitle: "Combine", icon: "plus", actionTitle: "Choose…", keywords: ["join"]),
        ]
        let all = FileToolsRows.search(pluginID: "demo", trigger: "pdf", badge: "PDF", tools: tools, query: "", limit: 20)
        XCTAssertEqual(all.map(\.id), ["demo:one", "demo:two"])
        XCTAssertEqual(all[0].actions.map(\.id), ["run-tool"])
        XCTAssertEqual(all[0].actions[0].kind, "custom")
        XCTAssertEqual(all[0].actions[0].value?.stringValue, "one")
        XCTAssertEqual(all[0].payload?.objectValue?["trigger"]?.stringValue, "pdf")
        XCTAssertEqual(all[0].payload?.objectValue?["tool"]?.stringValue, "one")
        XCTAssertEqual(all[0].score, 1_000)

        let filtered = FileToolsRows.search(pluginID: "demo", trigger: "pdf", badge: "PDF", tools: tools, query: "JOIN", limit: 20)
        XCTAssertEqual(filtered.map(\.id), ["demo:two"])
        let limited = FileToolsRows.search(pluginID: "demo", trigger: "pdf", badge: "PDF", tools: tools, query: "", limit: 1)
        XCTAssertEqual(limited.map(\.id), ["demo:one"])
        let none = FileToolsRows.search(pluginID: "demo", trigger: "pdf", badge: "PDF", tools: tools, query: "zzz", limit: 20)
        XCTAssertEqual(none.map(\.id), ["demo:no-match"])
        XCTAssertTrue(none[0].actions.isEmpty)
    }

    func testToolIDResolution() {
        XCTAssertEqual(FileToolsRun.resolveToolID(actionID: "run", actionValue: .string("split"), itemPayload: nil), "split")
        XCTAssertEqual(FileToolsRun.resolveToolID(actionID: "run", actionValue: nil, itemPayload: .object(["tool": .string("merge")])), "merge")
        XCTAssertEqual(FileToolsRun.resolveToolID(actionID: "split", actionValue: nil, itemPayload: nil), "split")
        XCTAssertNil(FileToolsRun.resolveToolID(actionID: "run", actionValue: nil, itemPayload: nil))
        XCTAssertNil(FileToolsRun.resolveToolID(actionID: "", actionValue: nil, itemPayload: nil))
    }

    func testPickerAndPromptHelpers() async throws {
        let root = makeFileToolsTempRoot("core-helpers")
        let file = root.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: file)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[file.path, root.appendingPathComponent("missing").path]]
        // Single-select keeps only the first path.
        let single = try await FileToolsPick.files(host: host, title: "Pick", extensions: [], multiple: false)
        XCTAssertEqual(single?.map(\.path), [file.standardizedFileURL.path])
        // Multi-select validates every path.
        let multiHost = FakeFileToolsHost()
        multiHost.pickFilesResults = [[file.path, root.appendingPathComponent("missing").path]]
        do {
            _ = try await FileToolsPick.files(host: multiHost, title: "Pick", extensions: [], multiple: true)
            XCTFail("expected missing file error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("missing"), error.localizedDescription)
        }
        // A directory returned as a file is rejected.
        let dirHost = FakeFileToolsHost()
        dirHost.pickFilesResults = [[root.path]]
        do {
            _ = try await FileToolsPick.files(host: dirHost, title: "Pick", extensions: [], multiple: false)
            XCTFail("expected directory error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("missing"), error.localizedDescription)
        }
        // Empty list is treated as cancellation.
        let emptyHost = FakeFileToolsHost()
        emptyHost.pickFilesResults = [[]]
        let emptyPicked = try await FileToolsPick.files(host: emptyHost, title: "Pick", extensions: [], multiple: false)
        XCTAssertNil(emptyPicked)

        // Directory helper.
        let dir = FakeFileToolsHost()
        dir.pickDirectoryResults = [root.path]
        let picked = try await FileToolsPick.directory(host: dir, title: "Folder")
        XCTAssertEqual(picked?.path, root.standardizedFileURL.path)
        let missingDir = FakeFileToolsHost()
        missingDir.pickDirectoryResults = [root.appendingPathComponent("gone").path]
        do {
            _ = try await FileToolsPick.directory(host: missingDir, title: "Folder")
            XCTFail("expected missing folder error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("missing"), error.localizedDescription)
        }

        // Ask helpers trim text, preserve secrets verbatim, and throw cancellation.
        let askHost = FakeFileToolsHost()
        askHost.promptResults = ["  value  ", "  secret  "]
        askHost.confirmResults = [true]
        let text = try await FileToolsAsk.text(askHost, title: "T")
        XCTAssertEqual(text, "value")
        let secret = try await FileToolsAsk.secret(askHost, title: "S")
        XCTAssertEqual(secret, "  secret  ")
        XCTAssertEqual(askHost.prompts.map(\.0), [.text, .secureText])
        let confirmed = await FileToolsAsk.confirm(askHost, title: "C", message: "M", confirmTitle: "Go")
        XCTAssertTrue(confirmed)

        do {
            _ = try await FileToolsAsk.text(FakeFileToolsHost(), title: "T")
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is FileToolsCancelled)
        }
    }

    func testImageDecodeEncodeQualityOrientationAndAlpha() throws {
        let root = makeFileToolsTempRoot("core-image")
        let source = root.appendingPathComponent("source.png")
        try writeFileToolsTestImage(to: source, width: 240, height: 120, format: .png)

        let decoded = try FileToolsImage.decode(source)
        XCTAssertEqual(decoded.width, 240)
        XCTAssertEqual(decoded.height, 120)
        XCTAssertEqual(decoded.sourceWidth, 240)
        XCTAssertEqual(decoded.sourceHeight, 120)
        let resized = try FileToolsImage.decode(source, maxPixelSize: 60)
        XCTAssertEqual(resized.width, 60)
        XCTAssertEqual(resized.height, 30)

        // Encode JPEG at two qualities: lower quality is smaller.
        let high = root.appendingPathComponent("high.jpeg")
        let low = root.appendingPathComponent("low.jpeg")
        let noisy = makeFileToolsTestImage(width: 200, height: 150, noisy: true)
        try FileToolsImage.encode(noisy, format: .jpeg, quality: 95, to: high)
        try FileToolsImage.encode(noisy, format: .jpeg, quality: 10, to: low)
        XCTAssertLessThan(FileToolsFiles.fileSize(low), FileToolsFiles.fileSize(high))
        XCTAssertEqual(try FileToolsImage.decode(low).width, 200)

        // PNG keeps an alpha channel; JPEG output is opaque.
        let alphaSource = root.appendingPathComponent("alpha.png")
        try writeFileToolsTestImage(to: alphaSource, width: 40, height: 40, format: .png, alpha: true)
        let alphaDecoded = try FileToolsImage.decode(alphaSource)
        let alphaInfo = alphaDecoded.image.alphaInfo
        XCTAssertTrue([.premultipliedLast, .premultipliedFirst, .last, .first].contains(alphaInfo))

        // Orientation metadata is applied while decoding.
        let oriented = root.appendingPathComponent("oriented.jpg")
        try writeFileToolsTestImage(to: oriented, width: 300, height: 200, format: .jpeg, quality: 95, orientation: 6)
        let orientedDecoded = try FileToolsImage.decode(oriented)
        XCTAssertEqual(orientedDecoded.width, 200)
        XCTAssertEqual(orientedDecoded.height, 300)

        // Missing and non-image inputs produce clear errors.
        XCTAssertThrowsError(try FileToolsImage.decode(root.appendingPathComponent("gone.png")))
        let fake = root.appendingPathComponent("fake.png")
        try "nope".write(to: fake, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try FileToolsImage.decode(fake)) { error in
            XCTAssertTrue(error.localizedDescription.contains("not a readable image"), error.localizedDescription)
        }
        XCTAssertEqual(ImageOutputFormat.parse("JPG"), .jpeg)
        XCTAssertEqual(ImageOutputFormat.parse(" tif "), .tiff)
        XCTAssertNil(ImageOutputFormat.parse("bmp"))
    }

    func testSHA256HelperMatchesKnownVector() throws {
        let root = makeFileToolsTempRoot("core-hash")
        let file = root.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(
            try FileToolsHashing.sha256(of: file),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertThrowsError(try FileToolsHashing.sha256(of: root.appendingPathComponent("gone.txt")))
    }
}
