import Foundation
import PaletteCore
import XCTest
@testable import PaletteProviders

final class EmojiUsageTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-emoji-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testRecordCountsUsesAndUpdatesLastUsed() {
        let clock = UtilityClock(utilityDate("2026-12-01T00:00:00Z"))
        let store = EmojiUsageStore(now: { clock.now })
        store.record(glyph: "🚀")
        clock.advance(60)
        store.record(glyph: "🚀")
        XCTAssertEqual(store.usageCount(for: "🚀"), 2)
        XCTAssertEqual(store.usageCount(for: "😂"), 0)
        XCTAssertGreaterThan(store.boost(for: "🚀"), store.boost(for: "😂"))
        XCTAssertEqual(store.boost(for: "😂"), 0)
    }

    func testFrecencyDecaysWithAHalfLife() {
        let base = utilityDate("2026-12-01T00:00:00Z")
        let once = EmojiUsageStore.frecency(uses: 1, lastUsed: base, now: base)
        XCTAssertEqual(once, log1p(1), accuracy: 0.0001)
        let later = EmojiUsageStore.frecency(uses: 1, lastUsed: base, now: base.addingTimeInterval(14 * 86_400))
        XCTAssertEqual(later, once * 0.5, accuracy: 0.0001)
        let muchLater = EmojiUsageStore.frecency(uses: 1, lastUsed: base, now: base.addingTimeInterval(56 * 86_400))
        XCTAssertEqual(muchLater, once / 16, accuracy: 0.0001)
        XCTAssertEqual(EmojiUsageStore.frecency(uses: 0, lastUsed: base, now: base), 0)
        // A future timestamp (clock skew) never scores above a fresh use.
        XCTAssertEqual(
            EmojiUsageStore.frecency(uses: 1, lastUsed: base.addingTimeInterval(3600), now: base),
            once,
            accuracy: 0.0001
        )
        // More uses score higher at the same age.
        XCTAssertGreaterThan(
            EmojiUsageStore.frecency(uses: 10, lastUsed: base, now: base),
            EmojiUsageStore.frecency(uses: 2, lastUsed: base, now: base)
        )
    }

    func testPersistsToFileAndReloads() throws {
        let file = directory.appendingPathComponent("state/emoji-usage.json")
        let clock = UtilityClock(utilityDate("2026-12-01T00:00:00Z"))
        let store = EmojiUsageStore(fileURL: file, now: { clock.now })
        store.record(glyph: "🚀")
        store.record(glyph: "🔥")
        store.record(glyph: "🚀")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let reloaded = EmojiUsageStore(fileURL: file, now: { clock.now })
        XCTAssertEqual(reloaded.usageCount(for: "🚀"), 2)
        XCTAssertEqual(reloaded.usageCount(for: "🔥"), 1)
        XCTAssertEqual(reloaded.boost(for: "🚀"), store.boost(for: "🚀"))
    }

    func testCorruptFileStartsEmpty() throws {
        let file = directory.appendingPathComponent("emoji-usage.json")
        try "{not json".write(to: file, atomically: true, encoding: .utf8)
        let store = EmojiUsageStore(fileURL: file)
        XCTAssertEqual(store.usageCount(for: "🚀"), 0)
        store.record(glyph: "🚀")
        XCTAssertEqual(EmojiUsageStore(fileURL: file).usageCount(for: "🚀"), 1)
    }

    func testProviderRanksRecentAndFrequentEmojiFirst() async throws {
        let clock = UtilityClock(utilityDate("2026-12-01T00:00:00Z"))
        let store = EmojiUsageStore(now: { clock.now })
        let provider = EmojiProvider(usageStore: store)

        let cold = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(cold.first?.id, EmojiCatalog.searchIndex.first?.glyph)

        store.record(glyph: "🚀")
        let recent = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(recent.first?.id, "🚀")
        XCTAssertTrue(recent.first?.title.contains("🚀") == true)

        // Frequency beats recency once it is clearly higher.
        clock.advance(3600)
        for _ in 0..<5 { store.record(glyph: "😂") }
        let frequent = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(frequent.first?.id, "😂")
        XCTAssertEqual(frequent.dropFirst().first?.id, "🚀")

        // A keyword query still ranks by text match, with history lifting ties.
        let rocket = try await provider.search(SearchRequest(text: "rocket", isBound: true))
        XCTAssertEqual(rocket.first?.id, "🚀")
        let joy = try await provider.search(SearchRequest(text: "tears of joy", isBound: true))
        XCTAssertEqual(joy.first?.id, "😂")
    }

    func testDidPerformRecordsPasteAndCopyOnly() async throws {
        let clock = UtilityClock(utilityDate("2026-12-01T00:00:00Z"))
        let store = EmojiUsageStore(now: { clock.now })
        let provider = EmojiProvider(usageStore: store)
        let rocketValue = try await provider.search(SearchRequest(text: "rocket", isBound: true)).first { $0.id == "🚀" }
        let rocket = try XCTUnwrap(rocketValue)
        let paste = try XCTUnwrap(rocket.actions.first)

        await provider.didPerform(item: rocket, action: paste)
        XCTAssertEqual(store.usageCount(for: "🚀"), 1)

        await provider.didPerform(item: rocket, action: PaletteAction(id: "copy-emoji", title: "Copy Emoji", kind: .copyText, value: .text("🚀")))
        XCTAssertEqual(store.usageCount(for: "🚀"), 2)

        await provider.didPerform(item: rocket, action: PaletteAction(id: "other", title: "Other", kind: .custom, value: .text("🚀")))
        XCTAssertEqual(store.usageCount(for: "🚀"), 2)
    }

    func testProviderFromUsageFilePersistsAcrossInstances() async throws {
        let file = directory.appendingPathComponent("emoji-usage.json")
        let first = EmojiProvider(usageFile: file)
        let rocketValue = try await first.search(SearchRequest(text: "rocket", isBound: true)).first { $0.id == "🚀" }
        let rocket = try XCTUnwrap(rocketValue)
        await first.didPerform(item: rocket, action: try XCTUnwrap(rocket.actions.first))

        let second = EmojiProvider(usageFile: file)
        let items = try await second.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.first?.id, "🚀")
    }
}
