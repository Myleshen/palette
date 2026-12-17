# Tasks

- [x] 1.1 Keep Faithful byte-identical and resolve Vivid's pywal knobs as
      saturation floor `max(saturation, 0.4)` with pywal contrast turned off.
- [x] 1.2 Add the Vivid ANSI transform: hue/saturation-preserving HSL lightness
      movement into the 4.5:1–12:1 band against the actual background, with
      bright slots 9–14 a further lightness step from base slots 1–6.
- [x] 1.3 Run `distinctANSI` after the transform with the Vivid contrast band
      and hue-preserving fallbacks so colliding slots stay distinct and
      readable; keep Faithful's `distinctANSI` path untouched.
- [x] 1.4 Thread the variant through extraction call sites so previews, the
      Settings wallpapers card, the deck chooser and applies all use the same
      transform and metadata still records the variant.
- [x] 1.5 Add dark, light and monochrome fixture regressions: contrast band,
      saturation lift, slot distinctness, selection and foreground floors,
      explicit saturation/contrast behaviour, and Faithful parity.
- [x] 1.6 Update THEMING.md's wallpaper variant description and the theming
      specification delta; validate with `openspec validate --all --strict`.
- [x] 1.7 Run `swift build` with zero warnings and the full `swift test` suite;
      commit locally.
