# Tasks

- [x] 1.1 Add a named selection-background contrast floor (2.0:1) beside the existing selection threshold.
- [x] 1.2 Enforce the floor in wallpaper pipeline selection-band derivation, then derive selection text on the new band.
- [x] 1.3 Repair a theme's selection background against `bg` before its selection foreground; add a validation warning for a sub-floor band.
- [x] 1.4 Regenerate the bundled theme catalogue with `ThemeRepair` and update built-in theme palettes to the repaired values.
- [x] 1.5 Generate `fish_color_search_match` from the selection background and foreground instead of `elevated`.
- [x] 1.6 Add tests for wallpaper selection contrast, curated-theme gates, repair dark/light and idempotence, validation diagnostic, nvim Visual pair and fish search match.
- [x] 1.7 Update THEMING.md contrast table and the OpenSpec change; validate strict, build with zero warnings and run the test suite.
