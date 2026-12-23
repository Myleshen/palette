import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

final class DictionaryProviderTests: XCTestCase {
    func testEmptyAndWhitespaceDefinitionsHaveNoFormat() {
        XCTAssertNil(DictionaryProvider.format(definition: nil))
        XCTAssertNil(DictionaryProvider.format(definition: ""))
        XCTAssertNil(DictionaryProvider.format(definition: "   \n\t  "))
        XCTAssertEqual(DictionaryProvider.singleLine("a\n  b\t c "), "a b c")
    }

    func testLongDefinitionSplitsIntoTitleSubtitleAndKeepsPreview() {
        let first = String(repeating: "a", count: 120)
        let tail = "and the rest of the definition"
        let raw = "  \(first)\n\(tail)\n  "
        let formatted = DictionaryProvider.format(definition: raw)
        let value = try! XCTUnwrap(formatted)
        XCTAssertLessThanOrEqual(value.title.count, 96)
        XCTAssertTrue(value.title.hasSuffix("…"))
        XCTAssertTrue(value.subtitle.contains("and the rest"))
        XCTAssertTrue(value.preview.hasPrefix(first))
        XCTAssertTrue(value.preview.contains("\n\(tail)"))
        XCTAssertFalse(value.preview.hasSuffix(" "))
    }

    func testShortDefinitionIsASingleRow() {
        let formatted = DictionaryProvider.format(definition: "serendipity | noun | good luck")
        let value = try! XCTUnwrap(formatted)
        XCTAssertEqual(value.title, "serendipity | noun | good luck")
        XCTAssertEqual(value.subtitle, "Copy to clipboard")
        XCTAssertEqual(value.preview, "serendipity | noun | good luck")
    }

    func testTruncateAddsEllipsisOnlyWhenNeeded() {
        XCTAssertEqual(DictionaryProvider.truncate("hello", to: 10), "hello")
        XCTAssertEqual(DictionaryProvider.truncate("hello world", to: 8), "hello w…")
        XCTAssertEqual(DictionaryProvider.truncate("hello", to: 0), "hello")
    }

    func testSearchShowsDefinitionRowWithCopyActions() async throws {
        let provider = DictionaryProvider(lookup: { word in
            word == "serendipity" ? "serendipity | noun | the occurrence of happy accidents" : nil
        })
        let items = try await provider.search(SearchRequest(text: "  serendipity ", isBound: true))
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(item.id, "dict:serendipity")
        XCTAssertTrue(item.title.hasPrefix("serendipity | noun"))
        XCTAssertEqual(item.actions.map(\.id), ["copy-definition", "copy-word"])
        XCTAssertEqual(item.actions[0].kind, .copyText)
        XCTAssertEqual(item.actions[0].value.text, "serendipity | noun | the occurrence of happy accidents")
        XCTAssertEqual(item.actions[1].value.text, "serendipity")
    }

    func testMissingDefinitionAndEmptyQueryShowHelpfulRows() async throws {
        let provider = DictionaryProvider(lookup: { _ in "   \n" })
        let missing = try await provider.search(SearchRequest(text: "zzzznotaword", isBound: true))
        let missingRow = try XCTUnwrap(missing.first)
        XCTAssertEqual(missingRow.id, "dict-missing")
        XCTAssertTrue(missingRow.title.contains("No definition"))
        XCTAssertTrue(missingRow.title.contains("zzzznotaword"))
        XCTAssertTrue(missingRow.actions.isEmpty)

        let hint = try await provider.search(SearchRequest(text: "   ", isBound: true))
        XCTAssertEqual(hint.first?.id, "dict-hint")
        XCTAssertTrue(hint.first?.actions.isEmpty == true)
    }

    func testSystemLookupReturnsNilForBlankInput() async {
        let blank = await DictionaryProvider.systemLookup("   ")
        XCTAssertNil(blank)
    }
}
