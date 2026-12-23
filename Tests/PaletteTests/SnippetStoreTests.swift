import XCTest
import Foundation
import PaletteCore

final class SnippetStoreTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-snippet-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func snippetURL() throws -> URL {
        try makeTempDirectory().appendingPathComponent("config/nested/snippets.toml")
    }

    // MARK: CRUD

    func testCreateUpdateDeleteList() throws {
        let url = try snippetURL()
        let store = SnippetStore(fileURL: url)
        XCTAssertEqual(store.fileURL, url)
        XCTAssertEqual(try store.list(), [])

        let created = try store.save(
            id: nil,
            title: "  Hello  ",
            text: "Hi",
            keywords: ["greeting"],
            language: "swift"
        )
        XCTAssertEqual(created.id, "0-Hello")
        XCTAssertEqual(created.title, "Hello")
        XCTAssertEqual(try store.list(), [created])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        let updated = try store.save(
            id: "0-Hello",
            title: "World",
            text: "Bye",
            keywords: [],
            language: nil
        )
        XCTAssertEqual(updated.id, "0-World")
        XCTAssertEqual(updated.text, "Bye")
        XCTAssertNil(updated.language)
        XCTAssertEqual(try store.list(), [updated])

        let second = try store.save(
            id: nil,
            title: "Second",
            text: "two",
            keywords: [],
            language: "sh"
        )
        XCTAssertEqual(second.id, "1-Second")
        XCTAssertEqual(try store.list().map(\.id), ["0-World", "1-Second"])

        let removed = try store.delete(id: "0-World")
        XCTAssertEqual(removed.id, "0-World")
        XCTAssertEqual(removed.title, "World")
        XCTAssertEqual(try store.list().map(\.id), ["0-Second"])

        // `snip:` row-style ids are accepted like the plugin.
        XCTAssertEqual(try store.delete(id: "snip:0-Second").id, "0-Second")
        XCTAssertEqual(try store.list(), [])

        XCTAssertThrowsError(try store.save(id: "missing", title: "X", text: "", keywords: [], language: nil)) { error in
            XCTAssertEqual(error as? SnippetStoreError, .notFound)
        }
        XCTAssertThrowsError(try store.save(id: nil, title: "   ", text: "x", keywords: [], language: nil)) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTitle)
        }
        XCTAssertThrowsError(try store.delete(id: "9-missing")) { error in
            XCTAssertEqual(error as? SnippetStoreError, .notFound)
        }
    }

    func testKeywordsAndLanguageNormalization() throws {
        let store = SnippetStore(fileURL: try snippetURL())
        let created = try store.save(
            id: nil,
            title: "  Title  ",
            text: "body",
            keywords: [" one ", "", "  ", "two"],
            language: "  swift  "
        )
        XCTAssertEqual(created.title, "Title")
        XCTAssertEqual(created.keywords, ["one", "two"])
        XCTAssertEqual(created.language, "swift")

        let updated = try store.save(
            id: created.id,
            title: "Title",
            text: "body",
            keywords: ["", "  "],
            language: "   "
        )
        XCTAssertEqual(updated.keywords, [])
        XCTAssertNil(updated.language)
        XCTAssertEqual(try store.load(), [updated])
    }

    // MARK: TOML rendering and roundtrip

    func testRenderMatchesSnippetPluginFormat() {
        let records = [
            SnippetRecord(id: "0-A", title: "A", keywords: ["x", "y"], text: "line1\nline2", language: "swift"),
            SnippetRecord(id: "1-B", title: "B", keywords: [], text: "plain", language: nil),
        ]
        let expected = """
        [[snippet]]
        title = "A"
        keywords = ["x", "y"]
        text = "line1\\nline2"
        language = "swift"

        [[snippet]]
        title = "B"
        keywords = []
        text = "plain"
        """ + "\n"
        XCTAssertEqual(SnippetStore.render(records), expected)
        XCTAssertEqual(SnippetStore.renderTOML(records), expected)
        XCTAssertEqual(SnippetStore.render([]), "")
        XCTAssertEqual(SnippetStore.quote("a\"b\\c\n\r\t\u{08}\u{0C}\u{01}\u{7F}"), "\"a\\\"b\\\\c\\n\\r\\t\\b\\f\\u0001\\u007F\"")
    }

    func testSpecialCharsAndControlNewlinesRoundtrip() throws {
        let store = SnippetStore(fileURL: try snippetURL())
        let title = "He said \"hi\" \\ slash"
        let record = SnippetRecord(
            id: "0-\(title)",
            title: title,
            keywords: ["quote\"", "back\\slash", "tab\t"],
            text: "line1\nline2\r\n\ttabbed\u{01}\u{08}\u{0C}\u{7F}\"\\ end",
            language: "swift"
        )
        try store.save([record])
        XCTAssertEqual(try store.load(), [record])
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertTrue(raw.contains("\\u0001"))
        XCTAssertTrue(raw.contains("\\u007F"))
        XCTAssertTrue(raw.contains("\\n"))
        XCTAssertFalse(raw.contains("\u{01}"))
    }

    func testNULIsRejectedRatherThanTruncated() throws {
        let store = SnippetStore(fileURL: try snippetURL())
        let record = SnippetRecord(id: "0-bad", title: "bad", text: "before\u{00}after")
        XCTAssertThrowsError(try store.save([record])) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidContent)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        XCTAssertEqual(try store.load(), [])
    }

    // MARK: Malformed and missing files

    func testMalformedTOMLThrowsAndDoesNotOverwriteExistingFile() throws {
        let url = try snippetURL()
        let store = SnippetStore(fileURL: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = "this is = [not toml"
        try corrupt.write(to: url, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTOML)
        }
        XCTAssertThrowsError(try store.delete(id: "0-Anything")) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTOML)
        }
        XCTAssertThrowsError(try store.save(id: nil, title: "New", text: "x", keywords: [], language: nil)) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTOML)
        }
        XCTAssertThrowsError(try store.save([SnippetRecord(id: "0-New", title: "New", text: "x")])) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTOML)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), corrupt)

        // Wrong-shape `snippet` key is also treated as malformed.
        try "snippet = \"nope\"\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? SnippetStoreError, .invalidTOML)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "snippet = \"nope\"\n")
    }

    func testUnreadableFileThrowsAndDoesNotOverwrite() throws {
        let url = try snippetURL()
        let store = SnippetStore(fileURL: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalidUTF8 = Data([0xFF, 0xFE, 0x00])
        try invalidUTF8.write(to: url)

        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? SnippetStoreError, .readFailed)
        }
        XCTAssertThrowsError(try store.save([SnippetRecord(id: "0-New", title: "New", text: "x")])) { error in
            XCTAssertEqual(error as? SnippetStoreError, .readFailed)
        }
        XCTAssertEqual(try Data(contentsOf: url), invalidUTF8)
    }

    func testEmptyMissingAndCommentsOnlyFiles() throws {
        let url = try snippetURL()
        let store = SnippetStore(fileURL: url)
        XCTAssertEqual(try store.load(), [])

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(try store.load(), [])

        try "# only a comment\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(try store.load(), [])

        try store.save([])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "")
        XCTAssertEqual(try store.load(), [])
    }

    // MARK: ID compatibility and parsing

    func testIDsMatchEnumeratedSnippetIndexFormat() throws {
        let url = try snippetURL()
        let store = SnippetStore(fileURL: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = """
        [[snippet]]
        keywords = ["no-title"]
        text = "drops but consumes index zero"

        [[snippet]]
        title = "  Second  "
        keywords = "not-an-array"
        text = "Body"
        language = " swift "
        """
        try raw.write(to: url, atomically: true, encoding: .utf8)

        let records = try store.load()
        XCTAssertEqual(records, [
            SnippetRecord(
                id: "1-Second",
                title: "Second",
                keywords: [],
                text: "Body",
                language: "swift"
            ),
        ])
    }

    func testRoundtripLoadsPluginStyleFile() throws {
        let url = try snippetURL()
        let store = SnippetStore(fileURL: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = """
        # ~/.config/palette/snippets.toml
        [[snippet]]
        title = "Email signature"
        keywords = ["mail", "signature"]
        text = "Best,\\nMyles\\n{{date}}"
        language = "markdown"
        """
        try raw.write(to: url, atomically: true, encoding: .utf8)
        let records = try store.load()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].id, "0-Email signature")
        XCTAssertEqual(records[0].title, "Email signature")
        XCTAssertEqual(records[0].keywords, ["mail", "signature"])
        XCTAssertEqual(records[0].text, "Best,\nMyles\n{{date}}")
        XCTAssertEqual(records[0].language, "markdown")
    }
}
