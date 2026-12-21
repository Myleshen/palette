import XCTest
@testable import PalettePlatform

final class AllSpacesWallpaperTests: XCTestCase {
    private let picture = "/Users/x/wallpapers/one.jpg"

    private func configuration(for path: String) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: ["type": "imageFile", "url": ["relative": "file://\(path)"]],
            format: .binary, options: 0
        )
    }

    private func configurationData(_ data: Data) -> String? {
        guard let blob = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let url = blob["url"] as? [String: Any] else { return nil }
        return url["relative"] as? String
    }

    private func entry(_ path: String?, lastSet: TimeInterval = 0) throws -> [String: Any] {
        var desktop: [String: Any] = ["LastSet": Date(timeIntervalSince1970: lastSet)]
        if let path {
            desktop["Content"] = ["Choices": [["Configuration": try configuration(for: path)]]]
        } else {
            desktop["Content"] = ["Choices": [["Configuration": Data()]]]
        }
        return ["Type": "individual", "Desktop": desktop]
    }

    private func store(lastSets: [String: TimeInterval] = [:]) throws -> Data {
        let root: [String: Any] = [
            "Spaces": [
                "A": ["Displays": ["D1": try entry(picture, lastSet: lastSets["A"] ?? 0)]],
                "B": ["Displays": ["D2": try entry("/Users/x/wallpapers/other.jpg", lastSet: lastSets["B"] ?? 0)]],
                "C": ["Displays": ["D1": try entry(nil)]],
            ],
            "Displays": ["D1": try entry(picture)],
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    private func decoded(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any]
        )
    }

    private func desktopEntry(_ root: [String: Any], space: String, display: String) throws -> [String: Any] {
        let spaces = try XCTUnwrap(root["Spaces"] as? [String: Any])
        let body = try XCTUnwrap(spaces[space] as? [String: Any])
        let displays = try XCTUnwrap(body["Displays"] as? [String: Any])
        return try XCTUnwrap((displays[display] as? [String: Any])?["Desktop"] as? [String: Any])
    }

    private func storedPath(in desktop: [String: Any]) throws -> String? {
        let choices = try XCTUnwrap((desktop["Content"] as? [String: Any])?["Choices"] as? [[String: Any]])
        let blob = try XCTUnwrap(choices.first?["Configuration"] as? Data)
        return configurationData(blob)
    }

    func testEverySpaceAndDisplayGetsTheChosenPicture() throws {
        let rewritten = try XCTUnwrap(
            try AllSpacesWallpaper.rewrite(try store(), picturePath: picture)
        )
        let root = try decoded(rewritten)
        let spaces = try XCTUnwrap(root["Spaces"] as? [String: Any])
        for (space, body) in spaces {
            let displays = try XCTUnwrap((body as? [String: Any])?["Displays"] as? [String: Any])
            for (display, raw) in displays {
                let desktop = try XCTUnwrap((raw as? [String: Any])?["Desktop"] as? [String: Any])
                let choices = try XCTUnwrap((desktop["Content"] as? [String: Any])?["Choices"] as? [[String: Any]])
                let blob = try XCTUnwrap(choices.first?["Configuration"] as? Data)
                guard let path = configurationData(blob) else { continue } // non-file choice
                XCTAssertEqual(path, AllSpacesWallpaper.fileURLString(forPath: picture), "\(space)/\(display) still points elsewhere")
            }
        }
        let displays = try XCTUnwrap(root["Displays"] as? [String: Any])
        let desktop = try XCTUnwrap((displays["D1"] as? [String: Any])?["Desktop"] as? [String: Any])
        let blob = try XCTUnwrap(((desktop["Content"] as? [String: Any])?["Choices"] as? [[String: Any]])?.first?["Configuration"] as? Data)
        XCTAssertEqual(configurationData(blob), AllSpacesWallpaper.fileURLString(forPath: picture))
        XCTAssertEqual(AllSpacesWallpaper.count(in: rewritten), 3)
    }

    /// A Space whose choice cannot be retargeted still ends up on the same
    /// picture as the rest: the canonical entry is copied over it.
    func testUnusualEntriesAdoptTheCanonicalPicture() throws {
        let rewritten = try XCTUnwrap(try AllSpacesWallpaper.rewrite(try store(), picturePath: picture))
        let root = try decoded(rewritten)
        let desktop = try desktopEntry(root, space: "C", display: "D1")
        XCTAssertEqual(try storedPath(in: desktop), AllSpacesWallpaper.fileURLString(forPath: picture))
    }

    /// Every retargetable display keeps its own Desktop dictionary (LastSet,
    /// per-display options) instead of being overwritten by the canonical one.
    func testPerEntryRetargetPreservesPerDisplayConfig() throws {
        let rewritten = try XCTUnwrap(
            try AllSpacesWallpaper.rewrite(try store(lastSets: ["A": 10, "B": 20]), picturePath: picture)
        )
        let root = try decoded(rewritten)
        let a = try desktopEntry(root, space: "A", display: "D1")
        let b = try desktopEntry(root, space: "B", display: "D2")
        let c = try desktopEntry(root, space: "C", display: "D1")
        XCTAssertEqual((a["LastSet"] as? Date)?.timeIntervalSince1970, 10)
        XCTAssertEqual((b["LastSet"] as? Date)?.timeIntervalSince1970, 20, "B keeps its own LastSet")
        XCTAssertEqual(try storedPath(in: a), AllSpacesWallpaper.fileURLString(forPath: picture))
        XCTAssertEqual(try storedPath(in: b), AllSpacesWallpaper.fileURLString(forPath: picture))
        XCTAssertEqual((c["LastSet"] as? Date)?.timeIntervalSince1970, 10, "non-file entry adopts canonical")
        XCTAssertEqual(try storedPath(in: c), AllSpacesWallpaper.fileURLString(forPath: picture))
    }

    func testPicturePathIsPercentEncodedAndDecodesBack() throws {
        let spaced = "/Users/x/My Wallpapers/café 壁.jpg"
        let rewritten = try XCTUnwrap(try AllSpacesWallpaper.rewrite(try store(), picturePath: spaced))
        let root = try decoded(rewritten)
        let desktop = try desktopEntry(root, space: "B", display: "D2")
        let stored = try XCTUnwrap(try storedPath(in: desktop))
        XCTAssertEqual(stored, AllSpacesWallpaper.fileURLString(forPath: spaced))
        XCTAssertTrue(stored.contains("%20"))
        XCTAssertFalse(stored.contains(" "))
        XCTAssertEqual(AllSpacesWallpaper.filePath(fromRelative: stored), spaced)
    }

    func testLegacyUnencodedFileURLsStillDecodeAndMatch() throws {
        let spaced = "/Users/x/My Wallpapers/café 壁.jpg"
        let legacy = "file://\(spaced)"
        let root: [String: Any] = [
            "Spaces": ["A": ["Displays": ["D1": try entry(spaced)]]],
            "Displays": ["D1": try entry(spaced)],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        XCTAssertEqual(AllSpacesWallpaper.filePath(fromRelative: legacy), spaced)
        XCTAssertFalse(
            AllSpacesWallpaper.needsSpread(data, picturePath: spaced),
            "a legacy unencoded path that names the intended picture is not rewritten"
        )
        let rewritten = try XCTUnwrap(try AllSpacesWallpaper.rewrite(data, picturePath: spaced))
        let desktop = try desktopEntry(try decoded(rewritten), space: "A", display: "D1")
        XCTAssertEqual(try storedPath(in: desktop), AllSpacesWallpaper.fileURLString(forPath: spaced))
    }

    func testNeedsSpreadDetectsStaleEntryAndSkipsMatchingStore() throws {
        let rewritten = try XCTUnwrap(try AllSpacesWallpaper.rewrite(try store(), picturePath: picture))
        XCTAssertFalse(AllSpacesWallpaper.needsSpread(rewritten, picturePath: picture))
        XCTAssertTrue(
            AllSpacesWallpaper.needsSpread(try store(), picturePath: picture),
            "B still points at another picture"
        )
        // A store whose every entry already matches the picture needs no write.
        let matching = try PropertyListSerialization.data(
            fromPropertyList: [
                "Spaces": ["A": ["Displays": ["D1": try entry(picture)]]],
                "Displays": ["D1": try entry(picture)],
            ],
            format: .binary, options: 0
        )
        XCTAssertFalse(AllSpacesWallpaper.needsSpread(matching, picturePath: picture))
    }

    func testNoFileBackedEntryReturnsNil() throws {
        let nonFile: [String: Any] = [
            "Spaces": [
                "A": ["Displays": ["D1": try entry(nil)]],
                "B": ["Displays": ["D2": try entry(nil)]],
            ],
            "Displays": ["D1": try entry(nil)],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: nonFile, format: .binary, options: 0)
        XCTAssertNil(try AllSpacesWallpaper.rewrite(data, picturePath: picture))

        let empty = try PropertyListSerialization.data(
            fromPropertyList: ["Spaces": [String: Any](), "Displays": [String: Any]()],
            format: .binary, options: 0
        )
        XCTAssertNil(try AllSpacesWallpaper.rewrite(empty, picturePath: picture))
    }

    func testRootDisplaysCanProvideTheCanonicalEntry() throws {
        let root: [String: Any] = [
            "Spaces": ["A": ["Displays": ["D1": try entry(nil)]]],
            "Displays": ["D1": try entry(picture, lastSet: 30)],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let rewritten = try XCTUnwrap(try AllSpacesWallpaper.rewrite(data, picturePath: "/Users/x/new.jpg"))
        let result = try decoded(rewritten)
        let entryDesktop = try desktopEntry(result, space: "A", display: "D1")
        XCTAssertEqual(try storedPath(in: entryDesktop), AllSpacesWallpaper.fileURLString(forPath: "/Users/x/new.jpg"))
        XCTAssertEqual((entryDesktop["LastSet"] as? Date)?.timeIntervalSince1970, 30)
    }

    func testNonFileURLStringsAreNotRetargeted() throws {
        let root: [String: Any] = [
            "Spaces": [
                "A": ["Displays": ["D1": try entry(nil)]],
                "B": ["Displays": ["D2": [
                    "Desktop": [
                        "LastSet": Date(timeIntervalSince1970: 1),
                        "Content": ["Choices": [[
                            "Configuration": try PropertyListSerialization.data(
                                fromPropertyList: [
                                    "type": "dynamic",
                                    "url": ["relative": "https://example.com/a.heic"],
                                ],
                                format: .binary,
                                options: 0
                            ),
                        ]]],
                    ],
                ] as [String: Any]]],
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        XCTAssertNil(try AllSpacesWallpaper.rewrite(data, picturePath: picture))
        XCTAssertTrue(AllSpacesWallpaper.needsSpread(data, picturePath: picture))
    }
}
