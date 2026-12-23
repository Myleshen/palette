import XCTest
@testable import PaletteCore

final class URLSchemeTests: XCTestCase {
    func testSearchLinks() {
        XCTAssertEqual(PaletteURL.parse("palette://search?q=hello%20world"), .search(query: "hello world"))
        XCTAssertEqual(PaletteURL.parse("palette://search?q=calc%202%2B2"), .search(query: "calc 2+2"))
        XCTAssertEqual(PaletteURL.parse("PALETTE://Search?q=Hi"), .search(query: "Hi"))
        XCTAssertEqual(PaletteURL.parse("palette://search?q=%2Fclip"), .search(query: "/clip"))
    }

    func testProviderLinks() {
        XCTAssertEqual(
            PaletteURL.parse("palette://provider/gh?q=swift%20ui"),
            .provider(trigger: "gh", query: "swift ui")
        )
        XCTAssertEqual(PaletteURL.parse("palette://provider/calc"), .provider(trigger: "calc", query: ""))
        XCTAssertEqual(
            PaletteURL.parse("palette://provider/gh?q="),
            .provider(trigger: "gh", query: "")
        )
    }

    func testQuicklinkLinks() {
        XCTAssertEqual(
            PaletteURL.parse("palette://quicklink/gh?arg=palette%20ui"),
            .quicklink(keyword: "gh", argument: "palette ui")
        )
        XCTAssertEqual(PaletteURL.parse("palette://quicklink/gh"), .quicklink(keyword: "gh", argument: ""))
        XCTAssertEqual(
            PaletteURL.parse("palette://quicklink/repo?arg=owner%2Frepo"),
            .quicklink(keyword: "repo", argument: "owner/repo")
        )
    }

    func testRejectsUnknownAndMalformedLinks() {
        let rejected = [
            "",
            "https://example.com/search?q=x",
            "palette:search?q=x",
            "palette:///search?q=x",
            "palette://search",
            "palette://search?q=",
            "palette://search?q=%20%20",
            "palette://search?q=a%0Ab",
            "palette://other?q=x",
            "palette://settings",
            "palette://provider",
            "palette://provider/",
            "palette://provider/a/b?q=x",
            "palette://provider/gh%20x?q=x",
            "palette://provider/gh?q=a%0Ab",
            "palette://quicklink",
            "palette://quicklink/",
            "palette://quicklink/a/b?arg=x",
            "palette://quicklink/gh%20x?arg=x",
            "palette://search?q=" + String(repeating: "a", count: 2001),
            "palette://search?q=" + String(repeating: "a", count: 4000),
        ]
        for raw in rejected {
            XCTAssertNil(PaletteURL.parse(raw), raw)
        }
        XCTAssertNotNil(PaletteURL.parse("palette://search?q=ok"))
        XCTAssertNotNil(PaletteURL.parse("palette://search?q=" + String(repeating: "a", count: 1999)))
        XCTAssertNotNil(PaletteURL.parse("palette://search?q=" + String(repeating: "a", count: 2000)))
        XCTAssertNil(PaletteURL.parse("palette://search?q=ok&pad=" + String(repeating: "x", count: 4200)))

        // Two query values: the first wins; extra values are ignored.
        XCTAssertEqual(PaletteURL.parse("palette://search?q=first&q=second"), .search(query: "first"))
        // A leading/trailing newline around the link itself is trimmed.
        XCTAssertEqual(PaletteURL.parse("  palette://search?q=ok\n"), .search(query: "ok"))
    }

    func testCommandMapsToInternalQuery() {
        XCTAssertEqual(PaletteURL.query(for: .search(query: "calc 2+2"), prefix: "/"), "calc 2+2")
        XCTAssertEqual(
            PaletteURL.query(for: .provider(trigger: "gh", query: "swift"), prefix: "/"),
            "/gh swift"
        )
        XCTAssertEqual(
            PaletteURL.query(for: .provider(trigger: "calc", query: ""), prefix: "/"),
            "/calc "
        )
        XCTAssertEqual(
            PaletteURL.query(for: .quicklink(keyword: "gh", argument: "palette ui"), prefix: "/"),
            "/ql gh palette ui"
        )
        XCTAssertEqual(
            PaletteURL.query(for: .quicklink(keyword: "gh", argument: "  "), prefix: "/"),
            "/ql gh"
        )
        XCTAssertEqual(
            PaletteURL.query(for: .provider(trigger: "gh", query: "x"), prefix: ":"),
            ":gh x"
        )
        XCTAssertEqual(
            PaletteURL.query(for: .provider(trigger: "gh", query: "x"), prefix: ""),
            "/gh x"
        )
        XCTAssertEqual(
            PaletteURL.query(for: .quicklink(keyword: "k", argument: "a"), prefix: "/", quicklinkTrigger: "quick"),
            "/quick k a"
        )
    }

    func testTokenRules() {
        for valid in ["gh", "ql", "my-link", "a.b_c", "A1"] {
            XCTAssertTrue(PaletteURL.isValidToken(valid), valid)
        }
        for invalid in ["", "a b", "a/b", "a?b", "a=b", "..%2F"] {
            XCTAssertFalse(PaletteURL.isValidToken(invalid), invalid)
        }
        XCTAssertFalse(PaletteURL.isValidToken(String(repeating: "a", count: 65)))
    }
}
