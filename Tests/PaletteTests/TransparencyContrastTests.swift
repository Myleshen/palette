import XCTest
@testable import PaletteCore
@testable import PalettePlatform

/// Wallpaper extraction against a translucent backdrop: floors hold against
/// the opaque palette background and against the wallpaper seen through it.
final class TransparencyContrastTests: XCTestCase {
    /// Bright, slightly cool grey picture: average around #9eaab4, the case
    /// where a dark palette washed out behind 0.6 opacity.
    private let brightBackdropTones = [
        "#5a6771", "#636f79", "#6c7882", "#75818b",
        "#7e8a94", "#87939d", "#909ca6", "#99a5af",
        "#a2aeb8", "#abb7c1", "#b4c0ca", "#bdc9d3",
        "#c6d2dc", "#cfdbe5", "#d8e4ee", "#e1edf7",
    ]

    /// Mid-grey picture whose average linear luminance is below the old 0.35
    /// dark threshold, so auto picked dark before transparency was considered.
    private let midGreyTones = [
        "#3f464b", "#464d52", "#4d5459", "#545b60",
        "#5b6267", "#62696e", "#697075", "#70777c",
        "#777e83", "#7e858a", "#858c91", "#8c9398",
        "#939a9f", "#9aa1a6", "#a1a8ad", "#a8afb4",
    ]

    private let greyTones = (0..<16).map { String(format: "#%02x%02x%02x", $0 * 16, $0 * 16, $0 * 16) }

    private let ansiSlots = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]
    private let hueSlots = [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14]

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

    private func backdrop(_ pixels: WallpaperPixels, opacity: Double = 0.6) -> TransparencyBackdrop {
        WallpaperPalette.transparencyBackdrop(pixels: pixels, opacity: opacity)
    }

    private func deltaE(_ first: RGBA, _ second: RGBA) -> Double {
        let a = ThemeContrastRepair.oklab(first)
        let b = ThemeContrastRepair.oklab(second)
        return 100 * sqrt(pow(a.l - b.l, 2) + pow(a.a - b.a, 2) + pow(a.b - b.b, 2))
    }

    private func assertFloors(
        _ palette: PalettePalette,
        backdrop: TransparencyBackdrop,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let background = try XCTUnwrap(RGBA(hex: palette.background), file: file, line: line)
        let effective = backdrop.effectiveBackground(for: background)
        let backgrounds = [background, effective]
        let foreground = try XCTUnwrap(RGBA(hex: palette.foreground), file: file, line: line)
        let muted = try XCTUnwrap(RGBA(hex: palette.muted), file: file, line: line)
        let cursor = try XCTUnwrap(RGBA(hex: palette.cursor), file: file, line: line)
        let cursorText = try XCTUnwrap(RGBA(hex: palette.cursorText), file: file, line: line)
        let selection = try XCTUnwrap(RGBA(hex: palette.selectionBackground), file: file, line: line)
        let selectionFg = try XCTUnwrap(RGBA(hex: palette.selectionForeground), file: file, line: line)

        for surface in backgrounds {
            XCTAssertGreaterThanOrEqual(
                foreground.contrast(with: surface), 4.5 - 0.000_1,
                "foreground on \(PalettePalette.hex(surface))", file: file, line: line
            )
            XCTAssertGreaterThanOrEqual(
                muted.contrast(with: surface), WallpaperContrastFloors.transparent.muted - 0.000_1,
                "muted on \(PalettePalette.hex(surface))", file: file, line: line
            )
            XCTAssertGreaterThanOrEqual(
                cursor.contrast(with: surface), WallpaperContrastFloors.transparent.cursor - 0.000_1,
                "cursor on \(PalettePalette.hex(surface))", file: file, line: line
            )
            for slot in ansiSlots {
                let colour = try XCTUnwrap(RGBA(hex: palette.ansi[slot]), file: file, line: line)
                XCTAssertGreaterThanOrEqual(
                    colour.contrast(with: surface), 4.5 - 0.000_1,
                    "ansi\(slot) on \(PalettePalette.hex(surface))", file: file, line: line
                )
            }
            XCTAssertGreaterThanOrEqual(
                selection.contrast(with: surface), ThemeContrastThresholds.selectionBackground - 0.000_1,
                "selection band on \(PalettePalette.hex(surface))", file: file, line: line
            )
        }
        XCTAssertGreaterThanOrEqual(selectionFg.contrast(with: selection), 4.5 - 0.000_1, file: file, line: line)
        XCTAssertGreaterThanOrEqual(cursorText.contrast(with: cursor), 4.5 - 0.000_1, file: file, line: line)
    }

    func testEffectiveBackgroundBlendsPaletteOverWallpaperAverage() throws {
        let background = try XCTUnwrap(RGBA(hex: "#03121e"))
        let wallpaper = try XCTUnwrap(RGBA(hex: "#9aa8b0"))
        let effective = TransparencyBackdrop(wallpaperAverage: wallpaper, opacity: 0.6)
            .effectiveBackground(for: background)
        XCTAssertEqual(PalettePalette.hex(effective), "#3f4e58")
        XCTAssertEqual(WallpaperPalette.effectiveBackground(background, over: wallpaper, opacity: 1),
                       background)
    }

    func testDarkPaletteClearsFloorsAgainstBrightBackdrop() throws {
        let data = pixels(brightBackdropTones)
        let backdrop = backdrop(data)
        for variant in WallpaperVariant.allCases {
            let opaque = try XCTUnwrap(
                WallpaperPalette.extract(pixels: data, appearance: "dark", variant: variant)
            )
            let adjusted = try XCTUnwrap(
                WallpaperPalette.extract(
                    pixels: data, appearance: "dark", variant: variant, backdrop: backdrop
                )
            )
            let opaqueBg = try XCTUnwrap(RGBA(hex: opaque.background))
            let effective = backdrop.effectiveBackground(for: opaqueBg)
            let body = try XCTUnwrap(RGBA(hex: adjusted.foreground))
            // The fixture really exercises the bug: the opaque palette's body
            // or ANSI would fail against the blended backdrop.
            let opaqueWorst = ([opaque.foreground, opaque.muted, opaque.cursor] + opaque.ansi[1...14])
                .compactMap { RGBA(hex: $0)?.contrast(with: effective) }.min() ?? 0
            XCTAssertLessThan(opaqueWorst, 4.5, "\(variant) fixture must fail before the fix")
            XCTAssertNotEqual(adjusted.ansi[1...14], opaque.ansi[1...14])
            XCTAssertGreaterThanOrEqual(body.contrast(with: effective), 4.5 - 0.000_1)
            try assertFloors(adjusted, backdrop: backdrop)
        }
    }

    func testLightPaletteClearsFloorsAgainstBrightBackdrop() throws {
        let data = pixels(brightBackdropTones)
        let backdrop = backdrop(data)
        for variant in WallpaperVariant.allCases {
            let palette = try XCTUnwrap(
                WallpaperPalette.extract(
                    pixels: data, appearance: "light", variant: variant, backdrop: backdrop
                )
            )
            try assertFloors(palette, backdrop: backdrop)
        }
    }

    func testMidGreyWallpaperClearsFloorsInBothAppearances() throws {
        let data = pixels(midGreyTones)
        let backdrop = backdrop(data)
        for appearance in ["dark", "light"] {
            for variant in WallpaperVariant.allCases {
                let palette = try XCTUnwrap(
                    WallpaperPalette.extract(
                        pixels: data, appearance: appearance, variant: variant, backdrop: backdrop
                    )
                )
                try assertFloors(palette, backdrop: backdrop)
            }
        }
    }

    /// Vivid's ceiling still holds when the backdrop is translucent.
    func testVividStaysInContrastBandAgainstBlendedBackdrop() throws {
        let data = pixels(brightBackdropTones)
        let backdrop = backdrop(data)
        for appearance in ["dark", "light"] {
            let palette = try XCTUnwrap(
                WallpaperPalette.extract(
                    pixels: data, appearance: appearance, variant: .vivid, backdrop: backdrop
                )
            )
            let bg = try XCTUnwrap(RGBA(hex: palette.background))
            for slot in hueSlots {
                let colour = try XCTUnwrap(RGBA(hex: palette.ansi[slot]))
                let ratio = colour.contrast(with: bg)
                XCTAssertGreaterThanOrEqual(ratio, 4.5 - 0.05, "ansi\(slot) below vivid floor")
                XCTAssertLessThanOrEqual(
                    ratio, WallpaperVariant.vividContrastCeiling + 0.05,
                    "ansi\(slot) washed out"
                )
            }
        }
    }

    /// No transparency keeps Faithful byte-identical: the backdrop is the only
    /// gate on the extra adjustment.
    func testFaithfulWithoutTransparencyIsUnchangedByBackdropSupport() throws {
        let data = pixels(brightBackdropTones)
        let plain = try XCTUnwrap(WallpaperPalette.extract(pixels: data, appearance: "dark"))
        let explicitNil = try XCTUnwrap(
            WallpaperPalette.extract(pixels: data, appearance: "dark", backdrop: nil)
        )
        let fullOpacity = try XCTUnwrap(
            WallpaperPalette.extract(
                pixels: data,
                appearance: "dark",
                backdrop: TransparencyBackdrop(
                    wallpaperAverage: WallpaperPalette.averageColor(of: data),
                    opacity: 1
                )
            )
        )
        XCTAssertEqual(plain, explicitNil)
        XCTAssertEqual(plain, fullOpacity)
    }

    // MARK: Vivid monochrome

    func testVividGreyscaleUsesCoolHueNotInventedRed() throws {
        let data = pixels(greyTones)
        for appearance in ["dark", "light"] {
            let vivid = try XCTUnwrap(
                WallpaperPalette.extract(pixels: data, appearance: appearance, variant: .vivid)
            )
            let background = try XCTUnwrap(RGBA(hex: vivid.background))
            let backgroundHLS = background.hls
            if backgroundHLS.saturation > 0.05 {
                let degrees = backgroundHLS.hue * 360
                XCTAssertTrue(
                    degrees > 170 && degrees < 260,
                    "\(appearance) background hue \(degrees) should be cool, not red"
                )
            }
            for slot in hueSlots {
                let colour = try XCTUnwrap(RGBA(hex: vivid.ansi[slot]))
                let hls = colour.hls
                XCTAssertGreaterThan(hls.saturation, 0.15, "ansi\(slot) lost its saturation")
                let degrees = hls.hue * 360
                XCTAssertTrue(
                    degrees > 170 && degrees < 260,
                    "\(appearance) ansi\(slot) hue \(degrees) invented a warm/red tint"
                )
                let ratio = colour.contrast(with: background)
                XCTAssertGreaterThanOrEqual(ratio, 4.5 - 0.05)
                XCTAssertLessThanOrEqual(ratio, WallpaperVariant.vividContrastCeiling + 0.05)
            }
            let colours = try hueSlots.map { try XCTUnwrap(RGBA(hex: vivid.ansi[$0])) }
            for (offset, first) in colours.enumerated() {
                for second in colours[(offset + 1)...] {
                    XCTAssertGreaterThanOrEqual(deltaE(first, second), 5 - 0.000_001)
                }
            }
            XCTAssertGreaterThanOrEqual(
                Set(hueSlots.map { vivid.ansi[$0] }).count, 10,
                "varied lightness keeps monochrome slots distinct"
            )
        }
    }

    func testVividMonochromeWithTransparencyClearsBlendedFloors() throws {
        let data = pixels(greyTones)
        let backdrop = backdrop(data, opacity: 0.6)
        for appearance in ["dark", "light"] {
            let vivid = try XCTUnwrap(
                WallpaperPalette.extract(
                    pixels: data, appearance: appearance, variant: .vivid, backdrop: backdrop
                )
            )
            try assertFloors(vivid, backdrop: backdrop)
            for slot in [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13, 14] {
                let hls = try XCTUnwrap(RGBA(hex: vivid.ansi[slot])).hls
                let degrees = hls.hue * 360
                XCTAssertTrue(degrees > 170 && degrees < 260, "ansi\(slot) hue \(degrees)")
            }
        }
    }

    func testVividDerivesHueFromTheDominantChromaticPixels() throws {
        // Mostly grey with a single saturated green block.
        var tones = greyTones
        tones[5] = "#18b45a"
        let data = pixels(tones)
        let vivid = try XCTUnwrap(
            WallpaperPalette.extract(pixels: data, appearance: "dark", variant: .vivid)
        )
        let colours = try hueSlots.compactMap { RGBA(hex: vivid.ansi[$0]) }
        let greenish = colours.filter { colour in
            let degrees = colour.hls.hue * 360
            return colour.hls.saturation > 0.05 && degrees > 90 && degrees < 180
        }
        XCTAssertGreaterThanOrEqual(greenish.count, 6, "dominant green hue should colour neutral slots")
        for colour in colours where colour.hls.saturation > 0.1 {
            let degrees = colour.hls.hue * 360
            XCTAssertFalse(degrees < 30 || degrees > 330, "red hue invented: \(degrees)")
        }
    }

    // MARK: Auto appearance

    func testAutoAppearanceWithTransparencyPicksBetterWorstCaseContrast() throws {
        let data = pixels(midGreyTones)
        let backdrop = backdrop(data)
        XCTAssertEqual(
            WallpaperPalette.suggestedAppearance(pixels: data), "dark",
            "the old luminance rule picked dark for this mid-grey picture"
        )
        for variant in WallpaperVariant.allCases {
            let dark = try XCTUnwrap(
                WallpaperPalette.extract(
                    pixels: data, appearance: "dark", variant: variant, backdrop: backdrop
                )
            )
            let light = try XCTUnwrap(
                WallpaperPalette.extract(
                    pixels: data, appearance: "light", variant: variant, backdrop: backdrop
                )
            )
            func score(_ palette: PalettePalette) -> (worst: Double, mean: Double) {
                let bg = RGBA(hex: palette.background)!
                let effective = backdrop.effectiveBackground(for: bg)
                let ratios = ([palette.foreground, palette.muted, palette.cursor] + palette.ansi[1...14])
                    .compactMap { RGBA(hex: $0)?.contrast(with: effective) }
                return (ratios.min() ?? 0, ratios.reduce(0, +) / Double(ratios.count))
            }
            let darkScore = score(dark)
            let lightScore = score(light)
            let expected: String
            if abs(darkScore.worst - lightScore.worst) > 0.05 {
                expected = darkScore.worst > lightScore.worst ? "dark" : "light"
            } else {
                expected = darkScore.mean >= lightScore.mean ? "dark" : "light"
            }
            let chosen = WallpaperPalette.suggestedAppearance(
                pixels: data,
                variant: variant,
                saturation: 0,
                contrast: 0,
                backdrop: backdrop
            )
            XCTAssertEqual(chosen, expected, "\(variant) worst \(darkScore) vs \(lightScore)")
            XCTAssertEqual(chosen, "light", "\(variant) transparency makes the mid-grey backdrop favour light")
            // The chosen palette must clear the blended floors.
            let palette = chosen == "dark" ? dark : light
            try assertFloors(palette, backdrop: backdrop)
        }
    }

    @MainActor
    func testAutoWallpaperPaletteUsesBackdropAndExplicitStaysExplicit() async throws {
        let data = pixels(midGreyTones)
        let auto = await ThemingEngine.wallpaperPalette(
            from: URL(fileURLWithPath: "/tmp/mid.png"),
            appearance: "auto",
            saturation: 0,
            contrast: 0,
            backdropOpacity: 0.6,
            readPixels: { _ in data }
        )
        XCTAssertNotNil(auto)
        let explicitDark = await ThemingEngine.wallpaperPalette(
            from: URL(fileURLWithPath: "/tmp/mid.png"),
            appearance: "dark",
            saturation: 0,
            contrast: 0,
            backdropOpacity: 0.6,
            readPixels: { _ in data }
        )
        XCTAssertEqual(explicitDark?.appearance, "dark")
        // Auto without transparency still uses the luminance rule (dark here).
        let opaqueAuto = await ThemingEngine.wallpaperPalette(
            from: URL(fileURLWithPath: "/tmp/mid.png"),
            appearance: "auto",
            saturation: 0,
            contrast: 0,
            readPixels: { _ in data }
        )
        XCTAssertEqual(opaqueAuto?.appearance, "dark")
        XCTAssertNotNil(auto?.appearance)
    }
}
