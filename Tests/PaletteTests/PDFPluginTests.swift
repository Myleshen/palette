import Foundation
import PDFKit
import XCTest
import PaletteCore
import PalettePluginSDK
import FileToolsCore
import PDFPluginCore

final class PDFPluginTests: XCTestCase {
    private func env(_ root: URL, now: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> FileToolsEnvironment {
        FileToolsEnvironment(home: root, stateDirectory: root.appendingPathComponent("state", isDirectory: true), now: now)
    }

    private func invoke(
        _ tool: String,
        host: FakeFileToolsHost,
        root: URL
    ) async -> PluginInvokeResult {
        await PDFCore.invoke(
            actionID: "run",
            actionValue: .string(tool),
            host: host,
            environment: env(root)
        )
    }

    private func pageTexts(_ document: PDFDocument) -> [String] {
        (0..<document.pageCount).map { (document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: - Manifest and rows

    func testManifestAndRows() throws {
        let manifest = try validateBundledManifest(
            id: "pdf",
            stubExecutable: "pdf-plugin",
            expectedTriggers: ["pdf"],
            expectedPermissions: ["notify", "files.read", "files.write"]
        )
        XCTAssertEqual(manifest.name, "PDF Toolkit")
        XCTAssertEqual(manifest.triggers.first?.label, "PDF Toolkit")
        XCTAssertEqual(manifest.groupOrder, 65)
        XCTAssertEqual(PDFCore.declaration.id, manifest.id)
        XCTAssertEqual(PDFCore.declaration.name, manifest.name)
        XCTAssertEqual(PDFCore.declaration.version, manifest.version)
        XCTAssertEqual(PDFCore.declaration.triggers.map(\.trigger), manifest.triggers.map(\.trigger))

        let all = PDFCore.search(trigger: "pdf", query: "")
        XCTAssertEqual(all.count, 11)
        XCTAssertEqual(all.map(\.payload?.objectValue?["tool"]?.stringValue), [
            "pageCount", "split", "extract", "merge", "encrypt", "decrypt",
            "imagesToPDF", "rotate", "deletePages", "extractText", "compress",
        ])
        XCTAssertTrue(all.allSatisfy { $0.actions.count == 1 && $0.actions[0].kind == "custom" && $0.actions[0].id == "run-tool" })
        XCTAssertEqual(all[0].id, "pdf:pageCount")
        XCTAssertEqual(all[1].id, "pdf:split")
        XCTAssertEqual(all[0].payload?.objectValue?["trigger"]?.stringValue, "pdf")

        let filtered = PDFCore.search(trigger: "pdf", query: "password")
        XCTAssertEqual(filtered.map(\.title), ["Add Password", "Remove Password"])
        let slash = PDFCore.search(trigger: nil, query: "/pdf merge")
        XCTAssertEqual(slash.first?.title, "Merge PDFs")
        let none = PDFCore.search(trigger: "pdf", query: "zzz-nothing")
        XCTAssertEqual(none.count, 1)
        XCTAssertEqual(none[0].id, "pdf:no-match")
        XCTAssertTrue(none[0].actions.isEmpty)
        XCTAssertEqual(PDFCore.search(trigger: "unknown", query: "").count, 0)
    }

    // MARK: - Split

    func testSplitAllAndRangeCollisionSafe() async throws {
        let root = makeFileToolsTempRoot("pdf-split")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 5)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        host.promptResults = ["all"]
        let all = await invoke("split", host: host, root: root)
        XCTAssertTrue(all.ok, all.message ?? "")
        let folder = root.appendingPathComponent("doc-pages", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), [
            "page-1.pdf", "page-2.pdf", "page-3.pdf", "page-4.pdf", "page-5.pdf",
        ])
        for index in 1...5 {
            let part = try XCTUnwrap(PDFDocument(url: folder.appendingPathComponent("page-\(index).pdf")))
            XCTAssertEqual(part.pageCount, 1)
            XCTAssertTrue((part.string ?? "").contains("Page \(index) of test document"))
        }
        XCTAssertEqual(host.revealed, [folder.path])
        XCTAssertTrue(host.messages.contains { $0.contains(folder.path) })

        // Same operation again must not overwrite: "doc-pages 2".
        let second = FakeFileToolsHost()
        second.pickFilesResults = [[source.path]]
        second.promptResults = ["all"]
        let repeated = await invoke("split", host: second, root: root)
        XCTAssertTrue(repeated.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc-pages 2/page-1.pdf").path))

        let rangeHost = FakeFileToolsHost()
        rangeHost.pickFilesResults = [[source.path]]
        rangeHost.promptResults = ["1-3,5"]
        let ranged = await invoke("split", host: rangeHost, root: root)
        XCTAssertTrue(ranged.ok, ranged.message ?? "")
        let first = try XCTUnwrap(PDFDocument(url: root.appendingPathComponent("doc-pages-1-3.pdf")))
        XCTAssertEqual(pageTexts(first), ["Page 1 of test document", "Page 2 of test document", "Page 3 of test document"])
        let last = try XCTUnwrap(PDFDocument(url: root.appendingPathComponent("doc-page-5.pdf")))
        XCTAssertEqual(pageTexts(last), ["Page 5 of test document"])

        let collideHost = FakeFileToolsHost()
        collideHost.pickFilesResults = [[source.path]]
        collideHost.promptResults = ["1-3,5"]
        let collided = await invoke("split", host: collideHost, root: root)
        XCTAssertTrue(collided.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc-pages-1-3 2.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc-page-5 2.pdf").path))
        let originalStillValid = try XCTUnwrap(PDFDocument(url: root.appendingPathComponent("doc-pages-1-3.pdf")))
        XCTAssertEqual(originalStillValid.pageCount, 3)

        // Cancel.
        let cancelHost = FakeFileToolsHost()
        cancelHost.pickFilesResults = [nil]
        let cancelled = await invoke("split", host: cancelHost, root: root)
        XCTAssertTrue(cancelled.ok)
        XCTAssertEqual(cancelled.message, "Cancelled")
        XCTAssertTrue(cancelHost.messages.isEmpty)
    }

    func testSplitRejectsBadRangesWithoutOutput() async throws {
        let root = makeFileToolsTempRoot("pdf-badrange")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 5)
        let badModes = ["", "0-2", "3-1", "1-9", "abc", "1,,3", "1-", "-2", "1-2-3", "7"]
        for bad in badModes {
            let host = FakeFileToolsHost()
            host.pickFilesResults = [[source.path]]
            host.promptResults = [bad]
            let result = await invoke("split", host: host, root: root)
            XCTAssertFalse(result.ok, "mode \(bad) should fail")
            XCTAssertEqual(host.notifications.last?.1, .error, bad)
            let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
            XCTAssertEqual(entries, ["doc.pdf"], "mode \(bad) must not leave outputs: \(entries)")
        }
    }

    // MARK: - Extract pages

    func testExtractPagesPreservesRequestedOrder() async throws {
        let root = makeFileToolsTempRoot("pdf-extract")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 5)
        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        host.promptResults = ["5,1-2"]
        let result = await invoke("extract", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("doc-extracted.pdf")
        let document = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(pageTexts(document), [
            "Page 5 of test document",
            "Page 1 of test document",
            "Page 2 of test document",
        ])
        XCTAssertEqual(host.revealed, [out.path])

        let second = FakeFileToolsHost()
        second.pickFilesResults = [[source.path]]
        second.promptResults = ["2"]
        let again = await invoke("extract", host: second, root: root)
        XCTAssertTrue(again.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc-extracted 2.pdf").path))
        XCTAssertEqual(try XCTUnwrap(PDFDocument(url: root.appendingPathComponent("doc-extracted.pdf"))).pageCount, 3)
    }

    // MARK: - Merge

    func testMergeNaturalOrderAndErrors() async throws {
        let root = makeFileToolsTempRoot("pdf-merge")
        let a = root.appendingPathComponent("a.pdf")
        let b = root.appendingPathComponent("b.pdf")
        try writeFileToolsTestPDF(url: a, pages: [("Page A1", 300, 400), ("Page A2", 300, 400)])
        try writeFileToolsTestPDF(url: b, pages: [("Page B1", 300, 400)])

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[b.path, a.path]]
        let result = await invoke("merge", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("a-merged.pdf")
        let merged = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(pageTexts(merged), ["Page A1", "Page A2", "Page B1"])
        XCTAssertEqual(host.revealed, [out.path])
        XCTAssertEqual(host.pickFilesCalls.first?.1, true)
        XCTAssertEqual(host.pickFilesCalls.first?.2, ["pdf"])

        let single = FakeFileToolsHost()
        single.pickFilesResults = [[a.path]]
        let one = await invoke("merge", host: single, root: root)
        XCTAssertFalse(one.ok)
        XCTAssertTrue(one.message?.contains("at least two") == true, one.message ?? "")

        // Corrupt input fails visibly and leaves no output.
        let bad = root.appendingPathComponent("c.pdf")
        try "not a pdf".write(to: bad, atomically: true, encoding: .utf8)
        let corrupt = FakeFileToolsHost()
        corrupt.pickFilesResults = [[a.path, bad.path]]
        let corruptResult = await invoke("merge", host: corrupt, root: root)
        XCTAssertFalse(corruptResult.ok)
        XCTAssertTrue(corruptResult.message?.contains("not a valid PDF") == true, corruptResult.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("a-merged 2.pdf").path))
    }

    // MARK: - Password

    func testAddAndRemovePasswordRoundTrip() async throws {
        let root = makeFileToolsTempRoot("pdf-password")
        let source = root.appendingPathComponent("secret.pdf")
        try writeFileToolsTestPDF(url: source, pages: [("Page 1", 300, 400), ("Page 2", 300, 400)])
        // Give page 2 a rotation to check it survives encrypt + decrypt.
        let sourceDoc = try XCTUnwrap(PDFDocument(url: source))
        sourceDoc.page(at: 1)?.rotation = 90
        XCTAssertTrue(sourceDoc.write(to: source))

        let password = "p@ss w0rd-123"
        let encryptHost = FakeFileToolsHost()
        encryptHost.pickFilesResults = [[source.path]]
        encryptHost.promptResults = [password, password]
        let encryptedResult = await invoke("encrypt", host: encryptHost, root: root)
        XCTAssertTrue(encryptedResult.ok, encryptedResult.message ?? "")
        let protected = root.appendingPathComponent("secret-protected.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: protected.path))
        let locked = try XCTUnwrap(PDFDocument(url: protected))
        XCTAssertTrue(locked.isEncrypted)
        XCTAssertTrue(locked.isLocked)
        XCTAssertFalse(locked.unlock(withPassword: "wrong"))
        XCTAssertTrue(locked.unlock(withPassword: password))
        XCTAssertEqual(locked.pageCount, 2)
        XCTAssertEqual(encryptHost.prompts.map(\.0), [.secureText, .secureText])
        XCTAssertFalse(encryptHost.messages.joined().contains(password))
        XCTAssertFalse(encryptHost.messages.joined().contains("w0rd"))
        XCTAssertTrue(encryptHost.clipboard.isEmpty)
        XCTAssertEqual(encryptHost.revealed, [protected.path])

        // Wrong password fails visibly, leaves original untouched and writes nothing.
        let wrongHost = FakeFileToolsHost()
        wrongHost.pickFilesResults = [[protected.path]]
        wrongHost.promptResults = ["not-the-password"]
        let wrong = await invoke("decrypt", host: wrongHost, root: root)
        XCTAssertFalse(wrong.ok)
        XCTAssertTrue(wrong.message?.contains("Wrong password") == true, wrong.message ?? "")
        XCTAssertEqual(wrongHost.notifications.last?.1, .error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("secret-protected-unlocked.pdf").path))
        XCTAssertFalse(wrongHost.messages.joined().contains("not-the-password"))
        XCTAssertFalse(wrongHost.messages.joined().contains(password))

        // Right password unlocks and writes a decrypted, unencrypted copy.
        let decryptHost = FakeFileToolsHost()
        decryptHost.pickFilesResults = [[protected.path]]
        decryptHost.promptResults = [password]
        let decryptedResult = await invoke("decrypt", host: decryptHost, root: root)
        XCTAssertTrue(decryptedResult.ok, decryptedResult.message ?? "")
        let unlocked = root.appendingPathComponent("secret-protected-unlocked.pdf")
        let unlockedDoc = try XCTUnwrap(PDFDocument(url: unlocked))
        XCTAssertFalse(unlockedDoc.isEncrypted)
        XCTAssertFalse(unlockedDoc.isLocked)
        XCTAssertEqual(pageTexts(unlockedDoc), ["Page 1", "Page 2"])
        XCTAssertEqual(unlockedDoc.page(at: 0)?.rotation, 0)
        XCTAssertEqual(unlockedDoc.page(at: 1)?.rotation, 90)
        XCTAssertTrue(decryptHost.clipboard.isEmpty)
        XCTAssertFalse(decryptHost.messages.joined().contains(password))
        XCTAssertEqual(decryptHost.prompts.map(\.0), [.secureText])
        XCTAssertEqual(decryptHost.revealed, [unlocked.path])
        // Original stays encrypted.
        XCTAssertTrue(try XCTUnwrap(PDFDocument(url: protected)).isLocked)

        // Remove Password on a plain PDF is a clear error.
        let plainHost = FakeFileToolsHost()
        plainHost.pickFilesResults = [[source.path]]
        let plain = await invoke("decrypt", host: plainHost, root: root)
        XCTAssertFalse(plain.ok)
        XCTAssertTrue(plain.message?.contains("not password-protected") == true, plain.message ?? "")
    }

    func testAddPasswordValidationErrors() async throws {
        let root = makeFileToolsTempRoot("pdf-encrypt-errors")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 1)

        let mismatch = FakeFileToolsHost()
        mismatch.pickFilesResults = [[source.path]]
        mismatch.promptResults = ["first", "second"]
        let mismatchResult = await invoke("encrypt", host: mismatch, root: root)
        XCTAssertFalse(mismatchResult.ok)
        XCTAssertTrue(mismatchResult.message?.contains("do not match") == true, mismatchResult.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc-protected.pdf").path))
        XCTAssertFalse(mismatch.messages.joined().contains("first"))

        let empty = FakeFileToolsHost()
        empty.pickFilesResults = [[source.path]]
        empty.promptResults = [""]
        let emptyResult = await invoke("encrypt", host: empty, root: root)
        XCTAssertFalse(emptyResult.ok)
        XCTAssertTrue(emptyResult.message?.contains("cannot be empty") == true, emptyResult.message ?? "")

        // Already-encrypted input is rejected by Add Password.
        let encryptHost = FakeFileToolsHost()
        encryptHost.pickFilesResults = [[source.path]]
        encryptHost.promptResults = ["pw1", "pw1"]
        let encryptResult = await invoke("encrypt", host: encryptHost, root: root)
        XCTAssertTrue(encryptResult.ok, encryptResult.message ?? "")
        let protected = root.appendingPathComponent("doc-protected.pdf")
        let again = FakeFileToolsHost()
        again.pickFilesResults = [[protected.path]]
        let againResult = await invoke("encrypt", host: again, root: root)
        XCTAssertFalse(againResult.ok)
        XCTAssertTrue(againResult.message?.contains("already encrypted") == true, againResult.message ?? "")
    }

    // MARK: - Images to PDF

    func testImagesToPDFPreservesPageSizesInNaturalOrder() async throws {
        let root = makeFileToolsTempRoot("pdf-images")
        let png = root.appendingPathComponent("img1.png")
        let jpg = root.appendingPathComponent("img2.jpg")
        let tiff = root.appendingPathComponent("img10.tiff")
        try writeFileToolsTestImage(to: png, width: 400, height: 300, format: .png)
        try writeFileToolsTestImage(to: jpg, width: 200, height: 100, format: .jpeg, quality: 90)
        try writeFileToolsTestImage(to: tiff, width: 120, height: 240, format: .tiff)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[tiff.path, jpg.path, png.path]]
        let result = await invoke("imagesToPDF", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("img1-images.pdf")
        let document = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 400, height: 300))
        XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox).size, CGSize(width: 200, height: 100))
        XCTAssertEqual(document.page(at: 2)?.bounds(for: .mediaBox).size, CGSize(width: 120, height: 240))
        XCTAssertEqual(host.revealed, [out.path])

        let again = FakeFileToolsHost()
        again.pickFilesResults = [[png.path, jpg.path]]
        let second = await invoke("imagesToPDF", host: again, root: root)
        XCTAssertTrue(second.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("img1-images 2.pdf").path))

        // Unreadable image fails with a visible error and no output.
        let fake = root.appendingPathComponent("fake.png")
        try "not an image".write(to: fake, atomically: true, encoding: .utf8)
        let badHost = FakeFileToolsHost()
        badHost.pickFilesResults = [[fake.path]]
        let bad = await invoke("imagesToPDF", host: badHost, root: root)
        XCTAssertFalse(bad.ok)
        XCTAssertTrue(bad.message?.contains("not a readable image") == true, bad.message ?? "")
        XCTAssertEqual(badHost.notifications.last?.1, .error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("fake-images.pdf").path))
    }

    // MARK: - Rotate

    func testRotatePages() async throws {
        let root = makeFileToolsTempRoot("pdf-rotate")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 3)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        host.promptResults = ["90", "1-2"]
        let first = await invoke("rotate", host: host, root: root)
        XCTAssertTrue(first.ok, first.message ?? "")
        let firstDoc = try XCTUnwrap(PDFDocument(url: root.appendingPathComponent("doc-rotated.pdf")))
        XCTAssertEqual((0..<3).map { firstDoc.page(at: $0)?.rotation ?? -1 }, [90, 90, 0])

        let allHost = FakeFileToolsHost()
        allHost.pickFilesResults = [[source.path]]
        allHost.promptResults = ["180", ""]
        let second = await invoke("rotate", host: allHost, root: root)
        XCTAssertTrue(second.ok)
        let secondDoc = try XCTUnwrap(PDFDocument(url: root.appendingPathComponent("doc-rotated 2.pdf")))
        XCTAssertEqual((0..<3).map { secondDoc.page(at: $0)?.rotation ?? -1 }, [180, 180, 180])

        let badAngle = FakeFileToolsHost()
        badAngle.pickFilesResults = [[source.path]]
        badAngle.promptResults = ["45"]
        let bad = await invoke("rotate", host: badAngle, root: root)
        XCTAssertFalse(bad.ok)
        XCTAssertTrue(bad.message?.contains("90, 180 or 270") == true, bad.message ?? "")

        let badRange = FakeFileToolsHost()
        badRange.pickFilesResults = [[source.path]]
        badRange.promptResults = ["90", "4"]
        let badRangeResult = await invoke("rotate", host: badRange, root: root)
        XCTAssertFalse(badRangeResult.ok)
        XCTAssertTrue(badRangeResult.message?.contains("out of range") == true, badRangeResult.message ?? "")
    }

    // MARK: - Delete pages

    func testDeletePages() async throws {
        let root = makeFileToolsTempRoot("pdf-delete")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 4)

        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        host.promptResults = ["2-3"]
        let result = await invoke("deletePages", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("doc-trimmed.pdf")
        let trimmed = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(pageTexts(trimmed), ["Page 1 of test document", "Page 4 of test document"])
        XCTAssertEqual(host.revealed, [out.path])
        // Source is untouched.
        XCTAssertEqual(try XCTUnwrap(PDFDocument(url: source)).pageCount, 4)

        let all = FakeFileToolsHost()
        all.pickFilesResults = [[source.path]]
        all.promptResults = ["1-4"]
        let allResult = await invoke("deletePages", host: all, root: root)
        XCTAssertFalse(allResult.ok)
        XCTAssertTrue(allResult.message?.contains("Cannot delete all 4 pages") == true, allResult.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc-trimmed 2.pdf").path))

        let bad = FakeFileToolsHost()
        bad.pickFilesResults = [[source.path]]
        bad.promptResults = ["9"]
        let badResult = await invoke("deletePages", host: bad, root: root)
        XCTAssertFalse(badResult.ok)
    }

    // MARK: - Extract text

    func testExtractText() async throws {
        let root = makeFileToolsTempRoot("pdf-text")
        let source = root.appendingPathComponent("doc.pdf")
        try writeFileToolsTestPDF(url: source, pages: [("Hello PDF text", 300, 400), ("Second page words", 300, 400)])
        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        let result = await invoke("extractText", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let out = root.appendingPathComponent("doc.txt")
        let text = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(text.contains("Hello PDF text"), text)
        XCTAssertTrue(text.contains("Second page words"), text)
        XCTAssertEqual(host.revealed, [out.path])

        let again = FakeFileToolsHost()
        again.pickFilesResults = [[source.path]]
        let second = await invoke("extractText", host: again, root: root)
        XCTAssertTrue(second.ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc 2.txt").path))
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), text)

        // No selectable text -> visible error, no txt output.
        let blank = root.appendingPathComponent("blank.pdf")
        try writeFileToolsTestPDF(url: blank, pages: [("", 300, 400)])
        let blankHost = FakeFileToolsHost()
        blankHost.pickFilesResults = [[blank.path]]
        let blankResult = await invoke("extractText", host: blankHost, root: root)
        XCTAssertFalse(blankResult.ok)
        XCTAssertTrue(blankResult.message?.contains("No extractable text") == true, blankResult.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("blank.txt").path))
    }

    // MARK: - Compress and locked/corrupt inputs

    func testCompressNeverWritesABiggerFileAndReportsHonestly() async throws {
        let root = makeFileToolsTempRoot("pdf-compress")
        let textPDF = root.appendingPathComponent("text.pdf")
        try writeFileToolsTestPDF(url: textPDF, pageCount: 2)
        let originalTextData = try Data(contentsOf: textPDF)

        let textHost = FakeFileToolsHost()
        textHost.pickFilesResults = [[textPDF.path]]
        let textResult = await invoke("compress", host: textHost, root: root)
        XCTAssertTrue(textResult.ok, textResult.message ?? "")
        let compressedURL = root.appendingPathComponent("text-compressed.pdf")
        if FileManager.default.fileExists(atPath: compressedURL.path) {
            XCTAssertTrue(textResult.message?.contains("Compressed") == true, textResult.message ?? "")
            let size = FileToolsFiles.fileSize(compressedURL)
            XCTAssertLessThan(size, Int64(originalTextData.count))
            let doc = try XCTUnwrap(PDFDocument(url: compressedURL))
            XCTAssertEqual(doc.pageCount, 2)
            XCTAssertEqual(textHost.revealed, [compressedURL.path])
        } else {
            XCTAssertTrue(textResult.message?.contains("Kept original") == true, textResult.message ?? "")
            let unchangedData = try Data(contentsOf: textPDF)
            XCTAssertEqual(unchangedData, originalTextData)
            XCTAssertTrue(textHost.revealed.isEmpty)
        }

        let imagePDF = root.appendingPathComponent("photo.pdf")
        try writeFileToolsTestImagePDF(url: imagePDF, pageCount: 1, width: 700, height: 700)
        let originalImageSize = FileToolsFiles.fileSize(imagePDF)
        let imageHost = FakeFileToolsHost()
        imageHost.pickFilesResults = [[imagePDF.path]]
        let imageResult = await invoke("compress", host: imageHost, root: root)
        XCTAssertTrue(imageResult.ok, imageResult.message ?? "")
        let imageCompressed = root.appendingPathComponent("photo-compressed.pdf")
        let hasQuartzFilter = FileManager.default.isReadableFile(atPath: "/System/Library/Filters/Reduce File Size.qfilter")
        if FileManager.default.fileExists(atPath: imageCompressed.path) {
            XCTAssertTrue(imageResult.message?.contains("Compressed") == true, imageResult.message ?? "")
            XCTAssertLessThan(FileToolsFiles.fileSize(imageCompressed), originalImageSize)
            let doc = try XCTUnwrap(PDFDocument(url: imageCompressed))
            XCTAssertEqual(doc.pageCount, 1)
            XCTAssertFalse(doc.isEncrypted)
            XCTAssertEqual(imageHost.revealed, [imageCompressed.path])
            if hasQuartzFilter {
                XCTAssertTrue(imageResult.message?.contains("saved") == true, imageResult.message ?? "")
            }
        } else {
            XCTAssertFalse(hasQuartzFilter, "Reduce File Size filter should shrink the image PDF: \(imageResult.message ?? "")")
            XCTAssertTrue(imageResult.message?.contains("Kept original") == true, imageResult.message ?? "")
            XCTAssertEqual(FileToolsFiles.fileSize(imagePDF), originalImageSize)
            XCTAssertTrue(imageHost.revealed.isEmpty)
        }
        // No hidden temp files remain beside the sources.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") }
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
    }

    // MARK: - Page count and structure preservation

    func testPageCountReportsPageCount() async throws {
        let root = makeFileToolsTempRoot("pdf-count")
        let source = root.appendingPathComponent("count.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 3)
        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        let result = await invoke("pageCount", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        XCTAssertTrue(result.message?.contains("count.pdf") == true, result.message ?? "")
        XCTAssertTrue(result.message?.contains("3 pages") == true, result.message ?? "")
        XCTAssertTrue(host.revealed.isEmpty)
        XCTAssertTrue(host.clipboard.isEmpty)
    }

    func testRemovePasswordPreservesAnnotations() async throws {
        let root = makeFileToolsTempRoot("pdf-preserve")
        let source = root.appendingPathComponent("structured.pdf")
        try writeStructuredTestPDF(url: source)
        let sourceCheck = try XCTUnwrap(PDFDocument(url: source))
        XCTAssertEqual(sourceCheck.page(at: 0)?.annotations.count, 1, "source annotations")
        let password = "structured-pass-1"

        let encryptHost = FakeFileToolsHost()
        encryptHost.pickFilesResults = [[source.path]]
        encryptHost.promptResults = [password, password]
        let encrypted = await invoke("encrypt", host: encryptHost, root: root)
        XCTAssertTrue(encrypted.ok, encrypted.message ?? "")
        let protected = root.appendingPathComponent("structured-protected.pdf")
        let protectedCheck = try XCTUnwrap(PDFDocument(url: protected))
        XCTAssertTrue(protectedCheck.unlock(withPassword: password))
        XCTAssertEqual(protectedCheck.page(at: 0)?.annotations.count, 1, "encrypted annotations")

        let decryptHost = FakeFileToolsHost()
        decryptHost.pickFilesResults = [[protected.path]]
        decryptHost.promptResults = [password]
        let decrypted = await invoke("decrypt", host: decryptHost, root: root)
        XCTAssertTrue(decrypted.ok, decrypted.message ?? "")
        let unlocked = root.appendingPathComponent("structured-protected-unlocked.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: unlocked))
        XCTAssertFalse(doc.isEncrypted)
        XCTAssertEqual(doc.page(at: 0)?.annotations.count, 1)
        XCTAssertEqual(pageTexts(doc), ["Page 1", "Page 2"])
    }

    func testCompressPreservesAnnotations() async throws {
        let root = makeFileToolsTempRoot("pdf-compress-structure")
        let source = root.appendingPathComponent("structured.pdf")
        try writeStructuredTestPDF(url: source)
        let host = FakeFileToolsHost()
        host.pickFilesResults = [[source.path]]
        let result = await invoke("compress", host: host, root: root)
        XCTAssertTrue(result.ok, result.message ?? "")
        let compressed = root.appendingPathComponent("structured-compressed.pdf")
        if FileManager.default.fileExists(atPath: compressed.path) {
            let doc = try XCTUnwrap(PDFDocument(url: compressed))
            XCTAssertEqual(doc.page(at: 0)?.annotations.count, 1)
            XCTAssertEqual(pageTexts(doc), ["Page 1", "Page 2"])
        } else {
            XCTAssertTrue(result.message?.contains("Kept original") == true, result.message ?? "")
        }
    }

    func testLockedAndCorruptInputsFailVisibly() async throws {
        let root = makeFileToolsTempRoot("pdf-errors")
        let corrupt = root.appendingPathComponent("bad.pdf")
        try "not a pdf at all".write(to: corrupt, atomically: true, encoding: .utf8)
        let corruptHost = FakeFileToolsHost()
        corruptHost.pickFilesResults = [[corrupt.path]]
        corruptHost.promptResults = ["all"]
        let corruptResult = await invoke("split", host: corruptHost, root: root)
        XCTAssertFalse(corruptResult.ok)
        XCTAssertTrue(corruptResult.message?.contains("not a valid PDF") == true, corruptResult.message ?? "")
        XCTAssertEqual(corruptHost.notifications.last?.1, .error)

        let source = root.appendingPathComponent("locked.pdf")
        try writeFileToolsTestPDF(url: source, pageCount: 1)
        let encryptHost = FakeFileToolsHost()
        encryptHost.pickFilesResults = [[source.path]]
        encryptHost.promptResults = ["pw", "pw"]
        let encryptResult = await invoke("encrypt", host: encryptHost, root: root)
        XCTAssertTrue(encryptResult.ok, encryptResult.message ?? "")
        let locked = root.appendingPathComponent("locked-protected.pdf")
        let lockedHost = FakeFileToolsHost()
        lockedHost.pickFilesResults = [[locked.path]]
        lockedHost.promptResults = ["all"]
        let lockedResult = await invoke("split", host: lockedHost, root: root)
        XCTAssertFalse(lockedResult.ok)
        XCTAssertTrue(lockedResult.message?.contains("password-protected") == true, lockedResult.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("locked-protected-pages").path))
    }
    private func writeStructuredTestPDF(url: URL) throws {
        try writeFileToolsTestPDF(url: url, pages: [
            ("Page 1", 300, 400),
            ("Page 2", 300, 400),
        ])
        let document = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(document.page(at: 0))
        let annotation = PDFAnnotation(
            bounds: CGRect(x: 20, y: 20, width: 80, height: 20),
            forType: .square,
            withProperties: nil
        )
        annotation.color = .red
        page.addAnnotation(annotation)
        XCTAssertTrue(document.write(to: url))
    }

}
