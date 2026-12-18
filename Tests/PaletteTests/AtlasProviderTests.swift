import XCTest
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteProviders

private actor AtlasBridge: HostBridge {
    private var notes: [String] = []
    private var prompts: [String] = []
    private let confirmAnswer: String?

    init(confirmAnswer: String? = nil) {
        self.confirmAnswer = confirmAnswer
    }

    func lastNotification() -> String? { notes.last }
    func promptTitles() -> [String] { prompts }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        prompts.append(title)
        return kind == .confirm ? confirmAnswer : nil
    }

    func notify(_ message: String) async {
        notes.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

final class AtlasProviderTests: XCTestCase {
    private var home: URL!
    private var stateFile: URL!
    private var previewDir: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-atlas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        stateFile = home.appendingPathComponent(".config/atlas/state.json")
        previewDir = home.appendingPathComponent(".cache/atlas/preview", isDirectory: true)
        try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: - Atlas compatibility

    func testFrontMatterAndMarkerMatchAtlas() {
        // Expected values come from atlas's own strip_front_matter/has_marker.
        let cases: [(String, Bool, String)] = [
            ("---\nreview: true\n---\n# Title\n\nBody\n", true, "# Title\n\nBody"),
            ("---\nreview: false\n---\n# T\n", false, "# T"),
            ("---\nreview: 1\n...\nbody\n", true, "body"),
            ("---\nreview: \"yes\"\n---\nbody\n", true, "body"),
            ("# T\n---\nreview: true\n---\n", false, "# T\n---\nreview: true\n---\n"),
            ("# Title\n\nreview: true\n", false, "# Title\n\nreview: true\n"),
            // CRLF closing fences do not match atlas's `^---[ \t]*$`.
            ("---\r\nreview: 1\r\n---\r\nbody\r\n", false, "body"),
        ]
        for (text, marked, stripped) in cases {
            XCTAssertEqual(AtlasProvider.hasMarker(text, isMarkdown: true), marked, text)
            XCTAssertEqual(AtlasProvider.stripFrontMatter(text), stripped, text)
        }

        XCTAssertTrue(AtlasProvider.hasMarker("<p>a</p>\n<meta name=\"atlas-review\" content=\"1\">\n", isMarkdown: false))
        XCTAssertTrue(AtlasProvider.hasMarker("<meta content=\"1\" name=\"ATLAS-REVIEW\">", isMarkdown: false))
        XCTAssertTrue(AtlasProvider.hasMarker("<meta name='atlas-review' content='x'>", isMarkdown: false))
        XCTAssertFalse(AtlasProvider.hasMarker("<meta name=\"other\" content=\"1\">", isMarkdown: false))
    }

    func testPreviewDigestMatchesAtlasRecipe() {
        XCTAssertEqual(AtlasProvider.previewDigest(path: "/tmp/a.md", text: "hello"), "0f13fb1db42251c7")
        XCTAssertEqual(
            AtlasProvider.previewDigest(
                path: "/Users/myleshen/dev/x.md",
                text: "---\nreview: true\n---\n# T\n"
            ),
            "d9c52868b021274b"
        )
    }

    // MARK: - Rows

    func testRowsPreviewAndInboxRule() async throws {
        let marked = try write("marked.md", "---\nreview: true\n---\n# Marked\n")
        let edited = try write("edited.md", "# Edited\n")
        let reviewed = try write("reviewed.md", "# Reviewed\n")
        let page = try write("page.html", "<meta name=\"atlas-review\" content=\"1\">")
        let doc = try write("README.md", "# Readme\n")

        // Atlas queues only files that carry the marker; acked files have it
        // stripped, so `reviewed` and `edited` stay out of the inbox.
        try writeState([
            marked.path: ["title": "Marked", "kind": "artifact"],
            edited.path: ["title": "Edited", "kind": "artifact"],
            reviewed.path: ["title": "Reviewed", "kind": "artifact"],
            page.path: ["title": "Page", "kind": "artifact"],
            doc.path: ["title": "Readme", "kind": "doc"],
        ])
        // Atlas writes a wrapped GitHub-rendered preview next to the digest hash.
        try writePreview(for: marked)
        try writePreview(for: reviewed)

        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)
        let rows = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(Set(rows.map(\.id)), [marked.path, edited.path, reviewed.path, page.path, doc.path])
        let byTitle = Dictionary(uniqueKeysWithValues: rows.map { ($0.title, $0) })

        // Inbox: only the two files that still carry the marker.
        XCTAssertEqual(byTitle["Marked"]?.badge, "review")
        XCTAssertEqual(byTitle["Page"]?.badge, "review")
        // Acked files and repo docs are not in the inbox.
        XCTAssertNil(byTitle["Edited"]?.badge)
        XCTAssertNil(byTitle["Reviewed"]?.badge)
        XCTAssertNil(byTitle["Readme"]?.badge)
        // Inbox rows sort first.
        XCTAssertEqual(rows.prefix(2).compactMap(\.badge), ["review", "review"])

        XCTAssertEqual(byTitle["Marked"]?.subtitle, "proj · proj/marked.md")
        XCTAssertEqual(byTitle["Marked"]?.group, "proj")
        XCTAssertEqual(byTitle["Marked"]?.icon, .file(marked.path))

        // Markdown is previewed as its own source: the generated HTML page renders
        // at a fraction of its size in the pane and is unreadable there.
        guard case .text(let body)? = byTitle["Marked"]?.preview else {
            return XCTFail("Marked should preview its markdown source")
        }
        XCTAssertTrue(body.contains("# Marked"), body)
        // HTML artifacts still use the document renderer.
        XCTAssertEqual(byTitle["Page"]?.preview, .document(url: page.path, kind: "html"))
        guard case .text(let editedBody)? = byTitle["Edited"]?.preview else {
            return XCTFail("Edited should preview its markdown source")
        }
        XCTAssertTrue(editedBody.contains("# Edited"), editedBody)
        guard case .text(let reviewedBody)? = byTitle["Reviewed"]?.preview else {
            return XCTFail("Reviewed should preview its markdown source")
        }
        XCTAssertTrue(reviewedBody.contains("# Reviewed"), reviewedBody)
    }

    func testSearchRanksAndFilters() async throws {
        let goroutines = try write("goroutines.md", "# Goroutines\n", in: "learning/go")
        let rust = try write("ownership.md", "# Ownership\n", in: "learning/go")
        try writeState([
            goroutines.path: ["title": "Goroutines", "summary": "channels and scheduling", "kind": "artifact"],
            rust.path: ["title": "Ownership", "summary": "borrow checker", "kind": "artifact"],
        ])
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)

        let filtered = try await provider.search(SearchRequest(text: "borrow", isBound: false))
        XCTAssertEqual(filtered.map(\.title), ["Ownership"])
        let bound = try await provider.search(SearchRequest(text: "borrow", isBound: true))
        XCTAssertEqual(bound.map(\.title), ["Ownership"])
        let byPath = try await provider.search(SearchRequest(text: "go/goroutines", isBound: false))
        XCTAssertEqual(byPath.map(\.title), ["Goroutines"])
        XCTAssertEqual(byPath.first?.subtitle, "go · go/goroutines.md")
        let none = try await provider.search(SearchRequest(text: "nomatch", isBound: false))
        XCTAssertTrue(none.isEmpty)
    }

    func testSetupRowOnlyWhenBound() async throws {
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)
        let global = try await provider.search(SearchRequest(text: "", isBound: false))
        XCTAssertTrue(global.isEmpty)
        let bound = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(bound.first?.badge, "SETUP")
        XCTAssertEqual(bound.first?.id, "atlas:setup")
    }

    func testReviewActionValue() async throws {
        // Only inbox artifacts (review: true) can be marked reviewed.
        let file = try write("note.md", "---\nreview: true\n---\n# Note\n")
        try writeState([file.path: ["title": "Note", "kind": "artifact"]])
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)
        let rows = try await provider.search(SearchRequest(text: "", isBound: true))
        let review = try XCTUnwrap(rows.first?.actions.first { $0.id == "review" })
        XCTAssertEqual(review.kind, .custom)
        XCTAssertEqual(review.value.text, "review:\(file.path)")
        XCTAssertEqual(rows.first?.actions.first?.kind, .openPath)
    }

    func testReviewedArtifactsDropTheReviewAction() async throws {
        let file = try write("plain.md", "# Plain\n")
        try writeState([file.path: ["title": "Plain", "kind": "artifact"]])
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)
        let rows = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertNil(rows.first?.actions.first { $0.id == "review" })
    }

    // MARK: - Review scope

    func testReviewScopeRowsAreInboxOnlyAndSelectable() async throws {
        let marked = try write("marked.md", "---\nreview: true\n---\n# Marked\n")
        let other = try write("other.md", "---\nreview: yes\n---\n# Other\n")
        let acked = try write("acked.md", "# Acked\n")
        let doc = try write("README.md", "# Readme\n")
        try writeState([
            marked.path: ["title": "Marked", "kind": "artifact", "last_seen": "2026-01-02"],
            other.path: ["title": "Other", "kind": "artifact", "last_seen": "2026-01-01"],
            acked.path: ["title": "Acked", "kind": "artifact"],
            doc.path: ["title": "Readme", "kind": "doc"],
        ])
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)

        XCTAssertEqual(AtlasProvider.reviewFilter(query: "review", isBound: true), "")
        XCTAssertEqual(AtlasProvider.reviewFilter(query: "review marked", isBound: true), "marked")
        XCTAssertNil(AtlasProvider.reviewFilter(query: "reviewer", isBound: true))
        XCTAssertNil(AtlasProvider.reviewFilter(query: "review", isBound: false))

        let rows = try await provider.search(SearchRequest(text: "review", isBound: true))
        XCTAssertEqual(rows.map(\.title), ["Mark all 2 reviewed", "Marked", "Other"])
        XCTAssertEqual(rows.first?.id, "atlas:review-all")
        XCTAssertEqual(rows.first?.actions.first?.id, "review-all")
        XCTAssertEqual(rows.first?.actions.first?.kind, .custom)
        XCTAssertEqual(rows.first?.actions.first?.value, ActionValue.none)
        XCTAssertFalse(rows.first?.isSelectable ?? true)
        XCTAssertEqual(rows.dropFirst().map(\.id), [marked.path, other.path])
        XCTAssertTrue(rows.dropFirst().allSatisfy(\.isSelectable))
        XCTAssertTrue(rows.dropFirst().allSatisfy { $0.badge == "review" })

        // The normal /atlas scope keeps no checkboxes and its inbox-first rows.
        let normal = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(normal.count, 4)
        XCTAssertTrue(normal.allSatisfy { !$0.isSelectable })
    }

    func testReviewScopeFilterAndSelectionPayload() async throws {
        let alpha = try write("alpha.md", "---\nreview: true\n---\n# Alpha\n")
        let beta = try write("beta.md", "---\nreview: true\n---\n# Beta\n")
        let acked = try write("acked.md", "# Acked\n")
        try writeState([
            alpha.path: ["title": "Alpha", "kind": "artifact", "last_seen": "2026-01-02"],
            beta.path: ["title": "Beta", "kind": "artifact", "last_seen": "2026-01-01"],
            acked.path: ["title": "Acked", "kind": "artifact"],
        ])
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)

        // No selection: only the whole-inbox row.
        let none = try await provider.search(SearchRequest(text: "review", isBound: true))
        XCTAssertFalse(none.contains { $0.id == "atlas:review-selected" })

        let filtered = try await provider.search(SearchRequest(
            text: "review alpha",
            isBound: true,
            selectedIDs: [alpha.path, beta.path, acked.path, "/nope.md"]
        ))
        XCTAssertEqual(filtered.map(\.title), ["Review 1 selected", "Mark all 2 reviewed", "Alpha"])
        let filteredAction = try XCTUnwrap(filtered.first?.actions.first)
        XCTAssertEqual(filteredAction.id, "review-selected")
        XCTAssertEqual(filteredAction.value, .list([alpha.path]))

        let both = try await provider.search(SearchRequest(
            text: "review",
            isBound: true,
            selectedIDs: [alpha.path, beta.path, acked.path]
        ))
        XCTAssertEqual(both.first?.title, "Review 2 selected")
        XCTAssertEqual(both.first?.actions.first?.value, .list([alpha.path, beta.path]))
        XCTAssertEqual(both.dropFirst(2).map(\.id), [alpha.path, beta.path])
    }

    func testReviewScopeEmptyInbox() async throws {
        let doc = try write("README.md", "# Readme\n")
        try writeState([doc.path: ["title": "Readme", "kind": "doc"]])
        let provider = AtlasProvider(bridge: nil, stateFile: stateFile, previewDirectory: previewDir, home: home.path)
        let rows = try await provider.search(SearchRequest(text: "review", isBound: true, selectedIDs: [doc.path]))
        XCTAssertTrue(rows.isEmpty)
    }

    func testBatchReviewRunsOneAtlasCallWithSelectedPaths() async throws {
        let alpha = try write("alpha.md", "---\nreview: true\n---\n# Alpha\n")
        let spaced = try write("beta note.md", "---\nreview: true\n---\n# Beta\n")
        try writeState([
            alpha.path: ["title": "Alpha", "kind": "artifact", "last_seen": "2026-01-02"],
            spaced.path: ["title": "Beta", "kind": "artifact", "last_seen": "2026-01-01"],
        ])
        let log = home.appendingPathComponent("review.log")
        let fake = try writeTool(loggingTo: log)
        let bridge = AtlasBridge(confirmAnswer: "true")
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { fake.path }
        )
        let rows = try await provider.search(SearchRequest(
            text: "review",
            isBound: true,
            selectedIDs: [alpha.path, spaced.path]
        ))
        let item = try XCTUnwrap(rows.first)
        let action = try XCTUnwrap(item.actions.first)
        XCTAssertEqual(item.title, "Review 2 selected")
        try await provider.activate(item, action: action)

        XCTAssertEqual(try logLines(log), ["CALL", "review", alpha.path, spaced.path])
        let prompts = await bridge.promptTitles()
        let note = await bridge.lastNotification()
        XCTAssertEqual(prompts, ["Mark 2 documents reviewed?"])
        XCTAssertEqual(note, "Reviewed 2 documents")
    }

    func testBatchReviewAllUsesFlag() async throws {
        let alpha = try write("alpha.md", "---\nreview: true\n---\n# Alpha\n")
        let beta = try write("beta.md", "---\nreview: true\n---\n# Beta\n")
        try writeState([
            alpha.path: ["title": "Alpha", "kind": "artifact"],
            beta.path: ["title": "Beta", "kind": "artifact"],
        ])
        let log = home.appendingPathComponent("review.log")
        let fake = try writeTool(loggingTo: log)
        let bridge = AtlasBridge(confirmAnswer: "true")
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { fake.path }
        )
        let rows = try await provider.search(SearchRequest(text: "review", isBound: true))
        let item = try XCTUnwrap(rows.first)
        try await provider.activate(item, action: try XCTUnwrap(item.actions.first))

        XCTAssertEqual(try logLines(log), ["CALL", "review", "--all"])
        let prompts = await bridge.promptTitles()
        let note = await bridge.lastNotification()
        XCTAssertEqual(prompts, ["Mark all 2 reviewed?"])
        XCTAssertEqual(note, "Reviewed 2 documents")
    }

    func testBatchReviewCancelDoesNotRunAtlas() async throws {
        let alpha = try write("alpha.md", "---\nreview: true\n---\n# Alpha\n")
        try writeState([alpha.path: ["title": "Alpha", "kind": "artifact"]])
        let log = home.appendingPathComponent("review.log")
        let fake = try writeTool(loggingTo: log)
        let bridge = AtlasBridge(confirmAnswer: nil)
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { fake.path }
        )
        let rows = try await provider.search(SearchRequest(
            text: "review",
            isBound: true,
            selectedIDs: [alpha.path]
        ))
        let item = try XCTUnwrap(rows.first)
        do {
            try await provider.activate(item, action: try XCTUnwrap(item.actions.first))
            XCTFail("cancelled review should not run atlas")
        } catch {
            XCTAssertEqual(error as? ProviderError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        let note = await bridge.lastNotification()
        XCTAssertNil(note)
    }

    func testBatchReviewFailureNotifies() async throws {
        let alpha = try write("alpha.md", "---\nreview: true\n---\n# Alpha\n")
        try writeState([alpha.path: ["title": "Alpha", "kind": "artifact"]])
        let log = home.appendingPathComponent("review.log")
        let fake = try writeTool(loggingTo: log, stderr: "boom\n", exitCode: 1)
        let bridge = AtlasBridge(confirmAnswer: "true")
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { fake.path }
        )
        let rows = try await provider.search(SearchRequest(
            text: "review",
            isBound: true,
            selectedIDs: [alpha.path]
        ))
        let item = try XCTUnwrap(rows.first)
        do {
            try await provider.activate(item, action: try XCTUnwrap(item.actions.first))
            XCTFail("failing atlas review should throw")
        } catch {
            XCTAssertEqual(error as? ProviderError, .failed("boom"))
        }
        let note = await bridge.lastNotification()
        XCTAssertEqual(note, "atlas review failed: boom")
    }

    func testBatchReviewEmptySelectionAndInboxAreNoOps() async throws {
        let log = home.appendingPathComponent("review.log")
        let fake = try writeTool(loggingTo: log)
        let bridge = AtlasBridge(confirmAnswer: "true")
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { fake.path }
        )
        let dummy = PaletteItem(id: "atlas:review-selected", title: "Review 0 selected", providerID: "atlas")
        try await provider.activate(
            dummy,
            action: PaletteAction(id: "review-selected", title: "Review", kind: .custom, value: .list([]))
        )
        try await provider.activate(
            dummy,
            action: PaletteAction(id: "review-all", title: "All", kind: .custom)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        let prompts = await bridge.promptTitles()
        XCTAssertTrue(prompts.isEmpty)
    }

    func testBatchReviewWithoutAtlasNotifies() async throws {
        let alpha = try write("alpha.md", "---\nreview: true\n---\n# Alpha\n")
        try writeState([alpha.path: ["title": "Alpha", "kind": "artifact"]])
        let bridge = AtlasBridge(confirmAnswer: "true")
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { nil }
        )
        let rows = try await provider.search(SearchRequest(
            text: "review",
            isBound: true,
            selectedIDs: [alpha.path]
        ))
        let item = try XCTUnwrap(rows.first)
        do {
            try await provider.activate(item, action: try XCTUnwrap(item.actions.first))
            XCTFail("batch review should fail without atlas")
        } catch {
            XCTAssertEqual(error as? ProviderError, .toolMissing("atlas"))
        }
        let note = await bridge.lastNotification()
        XCTAssertEqual(note, "atlas is not installed")
    }

    // MARK: - Tool resolution

    func testReviewResolvesAtlasThroughToolLocator() async throws {
        let file = try write("note.md", "---\nreview: true\n---\n# Note\n")
        try writeState([file.path: ["title": "Note", "kind": "artifact"]])

        // atlas may exist in /opt/homebrew/bin, which ToolLocator probes after
        // PATH, so shadow PATH with the directory holding the fake binary.
        let tools = home.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let log = home.appendingPathComponent("review.log")
        let fake = tools.appendingPathComponent("atlas")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(log.path)'\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let originalPath = ProcessInfo.processInfo.environment["PATH"]
        setenv("PATH", tools.path, 1)
        ToolLocator.shared.configure(extraPaths: [tools.path])
        defer {
            setenv("PATH", originalPath ?? "/usr/bin:/bin", 1)
            ToolLocator.shared.configure(extraPaths: [])
        }
        XCTAssertEqual(ToolLocator.shared.path(for: "atlas"), fake.path)

        let bridge = AtlasBridge()
        let provider = AtlasProvider(bridge: bridge, stateFile: stateFile, previewDirectory: previewDir, home: home.path)
        let rows = try await provider.search(SearchRequest(text: "", isBound: true))
        let item = try XCTUnwrap(rows.first)
        let review = try XCTUnwrap(item.actions.first { $0.id == "review" })
        try await provider.activate(item, action: review)

        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "review\n\(file.path)\n")
        let note = await bridge.lastNotification()
        XCTAssertEqual(note, "Reviewed Note")
    }

    func testReviewWithoutAtlasNotifies() async throws {
        let file = try write("note.md", "---\nreview: true\n---\n# Note\n")
        try writeState([file.path: ["title": "Note", "kind": "artifact"]])
        let bridge = AtlasBridge()
        // The binary cannot be removed from this machine, so the lookup is
        // stubbed empty instead of relying on atlas being absent.
        let provider = AtlasProvider(
            bridge: bridge,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { nil }
        )
        let rows = try await provider.search(SearchRequest(text: "", isBound: true))
        let item = try XCTUnwrap(rows.first)
        let review = try XCTUnwrap(item.actions.first { $0.id == "review" })
        do {
            try await provider.activate(item, action: review)
            XCTFail("review should fail without atlas")
        } catch {
            XCTAssertEqual(error as? ProviderError, .toolMissing("atlas"))
        }
        let note = await bridge.lastNotification()
        XCTAssertEqual(note, "atlas is not installed")
    }

    func testSetupRowSaysInstallWhenAtlasIsMissing() async throws {
        let missing = AtlasProvider(
            bridge: nil,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { nil }
        )
        let missingRow = try await missing.search(SearchRequest(text: "", isBound: true)).first
        XCTAssertEqual(missingRow?.title, "Install atlas")
        XCTAssertEqual(missingRow?.badge, "SETUP")

        let present = AtlasProvider(
            bridge: nil,
            stateFile: stateFile,
            previewDirectory: previewDir,
            home: home.path,
            toolPath: { "/opt/homebrew/bin/atlas" }
        )
        let presentRow = try await present.search(SearchRequest(text: "", isBound: true)).first
        XCTAssertEqual(presentRow?.title, "Atlas state not found — run `atlas`")
    }

    // MARK: - Fixtures

    /// The state key is the real, absolute path atlas would store.
    private func write(_ name: String, _ contents: String, in subdir: String = "dev/proj") throws -> URL {
        let url = home.appendingPathComponent("\(subdir)/\(name)")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return URL(fileURLWithPath: (url.path as NSString).standardizingPath)
    }

    private func previewPath(for url: URL) -> String {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return previewDir.appendingPathComponent(AtlasProvider.previewDigest(path: url.path, text: text) + ".html").path
    }

    private func writePreview(for url: URL) throws {
        try "<p>rendered</p>".write(to: URL(fileURLWithPath: previewPath(for: url)), atomically: true, encoding: .utf8)
    }

    /// Fake atlas binary that appends each argv line after a CALL marker.
    private func writeTool(
        loggingTo log: URL,
        stderr: String = "",
        exitCode: Int = 0
    ) throws -> URL {
        let tools = home.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let fake = tools.appendingPathComponent("atlas")
        var script = "#!/bin/sh\nprintf 'CALL\\n' >> '\(log.path)'\nprintf '%s\\n' \"$@\" >> '\(log.path)'\n"
        if !stderr.isEmpty {
            script += "printf '\(stderr)' >&2\n"
        }
        if exitCode != 0 {
            script += "exit \(exitCode)\n"
        }
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return URL(fileURLWithPath: fake.path)
    }

    private func logLines(_ log: URL) throws -> [String] {
        try String(contentsOf: log, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
    }

    private func writeState(_ files: [String: [String: Any]]) throws {
        try FileManager.default.createDirectory(
            at: stateFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONSerialization.data(withJSONObject: ["version": 2, "files": files])
        try data.write(to: stateFile)
    }
}
