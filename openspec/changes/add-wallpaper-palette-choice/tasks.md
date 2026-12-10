# Tasks

- [x] 1.1 Add `WallpaperVariant` with the Faithful/Vivid knob resolution in
      `PaletteCore`.
- [x] 1.2 Pass the variant through `applyWallpaper`/`previewWallpaper`
      (default Faithful) and record it in `palette.json` as diagnostics only.
- [x] 1.3 Extract both variants from one picture decode for the chooser and the
      Settings card.
- [x] 1.4 Settings wallpaper card: two swatch rows, "Apply Faithful" and
      "Apply Vivid", inline failure.
- [x] 1.5 Deck chooser overlay: both palettes, Faithful focused first, arrows
      or Tab to switch, Return applies, Escape returns.
- [x] 1.6 Tests: vivid differs on a smoked-black fixture, faithful byte-equal,
      chooser default focus, one decode, metadata records the variant, default
      apply is Faithful.
- [x] 1.7 Build and test (`swift build` 0 warnings, `swift test` 852/852).
- [ ] 1.8 Install and check the chooser and the Settings card on the real
      machine.
