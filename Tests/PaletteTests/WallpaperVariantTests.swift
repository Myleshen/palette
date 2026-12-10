import XCTest
@testable import PaletteCore
@testable import PalettePlatform

/// The apply-time choice between a picture's two palettes. Faithful must stay
/// byte-identical to the pipeline that shipped; Vivid is the same pipeline with
/// pywal's saturate/contrast knobs raised, inside the extraction and before the
/// UI-role readability pass.
final class WallpaperVariantTests: XCTestCase {
    /// A smoked-black, near-monochrome picture with a faint blue tint: the case
    /// Vivid exists for.
    private let smokedTones = [
        "#0c0d10", "#121418", "#171a20", "#1c2028",
        "#22262e", "#282d36", "#2f343e", "#373c46",
        "#3f444f", "#484d58", "#525762", "#5c616c",
        "#676c76", "#727781", "#7e838c", "#8a8f98",
    ]

    /// A different picture, so "derived from the picture" is observable.
    private let warmTones = [
        "#140d0a", "#1c1210", "#241815", "#2c1e1a",
        "#342420", "#3c2a25", "#44302b", "#4c3631",
        "#543c37", "#5c423d", "#644843", "#6c4e49",
        "#74544f", "#7c5a55", "#845f5a", "#8c6560",
    ]

    private func pixels(_ colors: [String]) -> WallpaperPixels {
        let side = 64
        let block = side / 4
        var values: [RGBA] = []
        for y in 0..<side {
            for x in 0..<side {
                let index = (y / block) * 4 + (x / block)
                values.append(RGBA(hex: colors[index])!)
            }
        }
        return WallpaperPixels(width: side, height: side, pixels: values)
    }

    private func palette(_ colors: [String], _ variant: WallpaperVariant) -> PalettePalette {
        let knobs = variant.resolve(saturation: 0, contrast: 0)
        return WallpaperPalette.extract(
            pixels: pixels(colors),
            appearance: "dark",
            saturation: knobs.saturation,
            contrast: knobs.contrast
        )!
    }

    func testFaithfulKeepsTheConfiguredKnobs() {
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0, contrast: 0).saturation, 0)
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0, contrast: 0).contrast, 0)
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0.2, contrast: 3).saturation, 0.2)
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0.2, contrast: 3).contrast, 3)
    }

    func testVividFloorsSaturationAndFillsAnUnsetContrast() {
        let defaults = WallpaperVariant.vivid.resolve(saturation: 0, contrast: 0)
        XCTAssertEqual(defaults.saturation, WallpaperVariant.vividSaturation)
        XCTAssertEqual(defaults.contrast, WallpaperVariant.vividContrast)

        let stronger = WallpaperVariant.vivid.resolve(saturation: 0.8, contrast: 6)
        XCTAssertEqual(stronger.saturation, 0.8, "an explicit saturation above the floor wins")
        XCTAssertEqual(stronger.contrast, 6, "an explicit contrast wins over the target")
    }

    /// Faithful output is exactly what today's caller gets from the raw
    /// pipeline: same pixels, same appearance, knobs untouched.
    func testFaithfulIsByteIdenticalToTheRawPipeline() throws {
        let faithful = try XCTUnwrap(palette(smokedTones, .faithful))
        let raw = try XCTUnwrap(WallpaperPalette.extract(
            pixels: pixels(smokedTones),
            appearance: "dark"
        ))
        XCTAssertEqual(faithful, raw)
    }

    func testVividDiffersFromFaithfulOnASmokedBlackPicture() throws {
        let faithful = try XCTUnwrap(palette(smokedTones, .faithful))
        let vivid = try XCTUnwrap(palette(smokedTones, .vivid))

        XCTAssertNotEqual(vivid.ansi, faithful.ansi)

        func meanSaturation(_ palette: PalettePalette) -> Double {
            let values = palette.ansi.compactMap { RGBA(hex: $0)?.saturation }
            return values.reduce(0, +) / Double(values.count)
        }
        XCTAssertGreaterThan(
            meanSaturation(vivid), meanSaturation(faithful),
            "vivid lifts the picture's saturation"
        )

        func minimumContrast(_ palette: PalettePalette) -> Double {
            guard let background = RGBA(hex: palette.background) else { return 0 }
            let ratios = palette.ansi[1...14].compactMap { RGBA(hex: $0)?.contrast(with: background) }
            return ratios.min() ?? 0
        }
        XCTAssertGreaterThanOrEqual(
            minimumContrast(vivid), minimumContrast(faithful),
            "vivid's contrast target never lowers the darkest slot's separation"
        )
        XCTAssertGreaterThanOrEqual(
            minimumContrast(vivid), 4.5 - 0.05,
            "the vivid contrast target pushes slots 1...14 to 4.5:1"
        )
    }

    /// The ANSI slots still come from the picture: same knobs over a different
    /// wallpaper give different colours.
    func testVividANSIIsStillWallpaperDerived() throws {
        let smoked = try XCTUnwrap(palette(smokedTones, .vivid))
        let warm = try XCTUnwrap(palette(warmTones, .vivid))
        XCTAssertNotEqual(smoked.ansi, warm.ansi)
        XCTAssertEqual(smoked.ansi.count, 16)
        XCTAssertNotEqual(smoked.ansi, PalettePalette(theme: .defaultDark).ansi)
    }

    /// A fresh chooser always starts on Faithful, whatever was picked last.
    func testChooserAlwaysOpensOnFaithful() {        var choice = WallpaperChoice()
        XCTAssertEqual(choice.focused, .faithful)

        choice.move(by: 1)
        XCTAssertEqual(choice.focused, .vivid)
        choice.move(by: 1)
        XCTAssertEqual(choice.focused, .faithful)
        choice.move(by: -1)
        XCTAssertEqual(choice.focused, .vivid)

        XCTAssertEqual(WallpaperChoice().focused, .faithful, "no memory between opens")
        choice.focus(.faithful)
        XCTAssertEqual(choice.focused, .faithful)
    }

    /// `palette.json` records which variant produced the file, for diagnostics
    /// only. A theme apply carries no variant.
    func testMetadataRecordsTheVariant() throws {
        let palette = try XCTUnwrap(PalettePalette(theme: .defaultDark).self)
        let vivid = PaletteMetadata(
            source: "wallpaper",
            theme: "Wallpaper",
            appearance: "dark",
            wallpaperVariant: .vivid
        )
        let json = ThemingRenderer.paletteJSON(palette: palette, metadata: vivid)
        XCTAssertTrue(json.contains("\"wallpaper_variant\" : \"vivid\""), json)

        let theme = PaletteMetadata(source: "theme", theme: "Default Dark", appearance: "dark")
        XCTAssertFalse(
            ThemingRenderer.paletteJSON(palette: palette, metadata: theme)
                .contains("wallpaper_variant")
        )
    }

    /// The chooser preview reads the picture once and returns both palettes;
    /// the pipeline decides each one, not a second copy of the image.
    func testVariantPreviewDecodesThePictureOnce() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let counter = Counter()
        let sample = pixels(smokedTones)
        let palettes = await ThemingEngine.wallpaperPalettes(
            from: URL(fileURLWithPath: "/tmp/never-read.png"),
            appearance: "dark",
            saturation: 0,
            contrast: 0,
            readPixels: { _ in
                counter.bump()
                return sample
            }
        )

        XCTAssertEqual(counter.count, 1, "one decode feeds both variants")
        XCTAssertEqual(palettes[.faithful], palette(smokedTones, .faithful))
        XCTAssertEqual(palettes[.vivid], palette(smokedTones, .vivid))
    }
}
