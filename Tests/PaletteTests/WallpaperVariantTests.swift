import XCTest
@testable import PaletteCore
@testable import PalettePlatform

/// The apply-time choice between a picture's two palettes. Faithful must stay
/// byte-identical to the pipeline that shipped; Vivid keeps pywal's saturation
/// lift but replaces pywal's `--contrast` with a lightness-only pass that
/// clears a contrast band against the actual background and keeps every ANSI
/// slot distinct.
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

    /// A bright picture that extracts a light appearance.
    private let brightTones = [
        "#e8e4dc", "#e0d8c8", "#d8ccb8", "#d0c0a8",
        "#c8b498", "#c0a888", "#b89c78", "#b09068",
        "#a88458", "#a07848", "#987038", "#906828",
        "#886018", "#805808", "#784808", "#704000",
    ]

    /// Pure greyscale, no hue at all: the monochrome case Vivid has to bring
    /// back colour on without washing out.
    private let greyTones = (0..<16).map { String(format: "#%02x%02x%02x", $0 * 16, $0 * 16, $0 * 16) }

    private let slots = [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14]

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

    private func palette(
        _ colors: [String],
        _ variant: WallpaperVariant,
        appearance: String = "dark"
    ) -> PalettePalette {
        WallpaperPalette.extract(
            pixels: pixels(colors),
            appearance: appearance,
            variant: variant
        )!
    }

    private func deltaE(_ first: RGBA, _ second: RGBA) -> Double {
        let a = ThemeContrastRepair.oklab(first)
        let b = ThemeContrastRepair.oklab(second)
        return 100 * sqrt(pow(a.l - b.l, 2) + pow(a.a - b.a, 2) + pow(a.b - b.b, 2))
    }

    private func meanSaturation(_ palette: PalettePalette) -> Double {
        let values = palette.ansi.compactMap { RGBA(hex: $0)?.saturation }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Vivid's hue slots stay inside the readable band against the extracted
    /// background, never collapse onto each other, and keep the semantic
    /// selection/foreground floors.
    private func assertVivid(
        _ vivid: PalettePalette,
        faithful: PalettePalette,
        light: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let background = try XCTUnwrap(RGBA(hex: vivid.background), file: file, line: line)
        let colours = try slots.map { try XCTUnwrap(RGBA(hex: vivid.ansi[$0]), file: file, line: line) }

        for (offset, color) in colours.enumerated() {
            let slot = slots[offset]
            let ratio = color.contrast(with: background)
            XCTAssertGreaterThanOrEqual(
                ratio, WallpaperVariant.vividContrast - 0.05,
                "ansi\(slot) is below the vivid floor", file: file, line: line
            )
            XCTAssertLessThanOrEqual(
                ratio, WallpaperVariant.vividContrastCeiling + 0.05,
                "ansi\(slot) washed past the vivid ceiling", file: file, line: line
            )
            if light {
                XCTAssertLessThan(
                    color.luminance, background.luminance,
                    "light vivid ansi\(slot) did not darken", file: file, line: line
                )
            }
        }

        for (offset, first) in colours.enumerated() {
            for second in colours[(offset + 1)...] {
                XCTAssertGreaterThanOrEqual(
                    deltaE(first, second), 5 - 0.000_001,
                    "vivid ANSI slots are near-duplicates", file: file, line: line
                )
            }
        }
        for index in 0..<6 {
            XCTAssertGreaterThanOrEqual(
                deltaE(colours[index], colours[index + 6]), 5 - 0.000_001,
                "bright slot \(slots[index + 6]) collapsed onto base \(slots[index])",
                file: file, line: line
            )
        }

        let faithfulSaturation = meanSaturation(faithful)
        let vividSaturation = colours.map(\.saturation).reduce(0, +) / Double(colours.count)
        XCTAssertGreaterThan(
            vividSaturation, faithfulSaturation + 0.1,
            "vivid lifts the picture's saturation instead of washing it out",
            file: file, line: line
        )

        let selectionBackground = try XCTUnwrap(
            RGBA(hex: vivid.selectionBackground), file: file, line: line
        )
        let selectionForeground = try XCTUnwrap(
            RGBA(hex: vivid.selectionForeground), file: file, line: line
        )
        let foreground = try XCTUnwrap(RGBA(hex: vivid.foreground), file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            selectionBackground.contrast(with: background),
            ThemeContrastThresholds.selectionBackground - 0.000_001,
            "selection band lost its floor", file: file, line: line
        )
        XCTAssertGreaterThanOrEqual(
            selectionForeground.contrast(with: selectionBackground),
            ThemeContrastThresholds.selection - 0.000_001,
            "selection text lost its floor", file: file, line: line
        )
        XCTAssertGreaterThanOrEqual(
            foreground.contrast(with: background),
            ThemeContrastThresholds.muted - 0.000_001,
            "foreground lost its floor", file: file, line: line
        )
    }

    func testFaithfulKeepsTheConfiguredKnobs() {
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0, contrast: 0).saturation, 0)
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0, contrast: 0).contrast, 0)
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0.2, contrast: 3).saturation, 0.2)
        XCTAssertEqual(WallpaperVariant.faithful.resolve(saturation: 0.2, contrast: 3).contrast, 3)
    }

    func testVividFloorsSaturationAndLeavesPywalContrastOff() {
        let defaults = WallpaperVariant.vivid.resolve(saturation: 0, contrast: 0)
        XCTAssertEqual(defaults.saturation, WallpaperVariant.vividSaturation)
        XCTAssertEqual(defaults.contrast, 0, "vivid's floor runs on the background, not pywal --contrast")

        let stronger = WallpaperVariant.vivid.resolve(saturation: 0.8, contrast: 6)
        XCTAssertEqual(stronger.saturation, 0.8, "an explicit saturation above the floor wins")
        XCTAssertEqual(stronger.contrast, 0, "pywal contrast is not routed for vivid")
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
        XCTAssertGreaterThan(
            meanSaturation(vivid), meanSaturation(faithful),
            "vivid lifts the picture's saturation"
        )

        func minimumContrast(_ palette: PalettePalette) -> Double {
            guard let background = RGBA(hex: palette.background) else { return 0 }
            let hues = [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14]
            let ratios = hues.compactMap { RGBA(hex: palette.ansi[$0])?.contrast(with: background) }
            return ratios.min() ?? 0
        }
        XCTAssertGreaterThanOrEqual(
            minimumContrast(vivid), minimumContrast(faithful),
            "vivid's contrast target never lowers the darkest slot's separation"
        )
        XCTAssertGreaterThanOrEqual(
            minimumContrast(vivid), WallpaperVariant.vividContrast - 0.05,
            "the vivid floor pushes the hue slots clear of the background"
        )
    }

    func testVividDarkFixtureStaysInReadableBandAndSeparatesSlots() throws {
        let faithful = try XCTUnwrap(palette(smokedTones, .faithful))
        let vivid = try XCTUnwrap(palette(smokedTones, .vivid))
        try assertVivid(vivid, faithful: faithful, light: false)
    }

    func testVividLightFixtureDarkensAndSeparatesSlots() throws {
        let faithful = try XCTUnwrap(palette(brightTones, .faithful, appearance: "light"))
        let vivid = try XCTUnwrap(palette(brightTones, .vivid, appearance: "light"))
        try assertVivid(vivid, faithful: faithful, light: true)
    }

    func testVividMonochromeFixtureGainsSaturationWithoutWhitewashing() throws {
        for appearance in ["dark", "light"] {
            let faithful = try XCTUnwrap(palette(greyTones, .faithful, appearance: appearance))
            let vivid = try XCTUnwrap(palette(greyTones, .vivid, appearance: appearance))
            try assertVivid(vivid, faithful: faithful, light: appearance == "light")
            XCTAssertGreaterThan(
                meanSaturation(vivid), 0.2,
                "\(appearance) monochrome vivid must carry colour, not whitewash"
            )
        }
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

    func testVividExplicitSaturationWinsAndContrastDoesNotRouteThroughPywal() throws {
        let data = pixels(smokedTones)
        let plain = try XCTUnwrap(WallpaperPalette.extract(pixels: data, variant: .vivid))
        let contrasted = try XCTUnwrap(
            WallpaperPalette.extract(pixels: data, contrast: 6, variant: .vivid)
        )
        XCTAssertEqual(plain, contrasted, "vivid ignores pywal --contrast")

        let saturated = try XCTUnwrap(
            WallpaperPalette.extract(pixels: data, saturation: 0.8, variant: .vivid)
        )
        XCTAssertNotEqual(plain.ansi, saturated.ansi, "explicit saturation above the floor wins")

        let faithfulContrast = try XCTUnwrap(
            WallpaperPalette.extract(pixels: data, contrast: 4.5, variant: .faithful)
        )
        let faithfulPlain = try XCTUnwrap(WallpaperPalette.extract(pixels: data, variant: .faithful))
        XCTAssertNotEqual(faithfulContrast.ansi, faithfulPlain.ansi)
    }

    /// A fresh chooser always starts on Faithful, whatever was picked last.
    func testChooserAlwaysOpensOnFaithful() {
        var choice = WallpaperChoice()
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
