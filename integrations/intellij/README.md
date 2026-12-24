# Palette Theme Sync (IntelliJ Platform plugin)

IntelliJ plugin **Palette Theme Sync** (`dev.palette.theme-sync`) hot-reloads Palette's UI theme and editor color scheme into a running JetBrains IDE.

The compiled, single-file plugin JAR lives at [`Resources/Integrations/intellij/palette-theme-sync.jar`](../../Resources/Integrations/intellij/palette-theme-sync.jar).

## Runtime contract

The plugin watches `~/.config/palette/theme/intellij/` (resolved via `user.home`):

| File | Purpose |
| --- | --- |
| `palette.theme.json` | IntelliJ UI theme JSON, loaded with `UITheme.loadTempThemeFromJson(input, "Palette")` |
| `palette.icls` | IntelliJ editor color scheme XML |
| `refresh.token` | Written **last** by Palette on every apply; its SHA-256 digest is the trigger/dedup key |

Behaviour:

- Polls `refresh.token` every 100 ms. A changed digest must stay stable for 350 ms before a refresh is scheduled (macOS `WatchService` can be slow, so polling is used deliberately).
- All apply and notification work runs on the EDT via `ApplicationManager.getApplication().invokeLater`.
- A token digest already applied successfully is skipped (writing the same token twice does not re-apply).
- `PaletteAppLifecycleListener.appStarted()` starts the watcher and schedules one refresh, so restarting the IDE applies the current files.
- Missing files show a warning balloon. Parse/apply/read failures show an error balloon and do not record the token, so the next refresh or restart retries.
- A successful apply shows an info balloon (`Palette theme loaded` on startup, `Palette theme refreshed` afterwards).
- `~/.config/palette/theme/intellij/refresh.token` is not created by the plugin; Palette owns that directory.

Because only the token is monitored, Palette must write `palette.theme.json` and `palette.icls` completely before writing `refresh.token`.

## Build and verify

Prerequisites: Java 25 for Gradle (mise's active JDK) and network access on the first run. The Gradle wrapper is checked in and uses Gradle 9.9.1.

```bash
cd integrations/intellij
./gradlew test             # unit tests + IntelliJ Platform tests (9 tests)
./gradlew verifyPlugin     # IntelliJ Plugin Verifier against 2024.3 and 2026.3.2
./gradlew copyPluginJar    # builds the JAR and copies it to Resources/Integrations/intellij/
```

`copyPluginJar` copies the composed plugin JAR (the same JAR that `buildPlugin`/`verifyPlugin` use) to `../../Resources/Integrations/intellij/palette-theme-sync.jar`; `buildPlugin` also creates `build/distributions/palette-theme-sync-1.0.0.zip`.

Build settings:

- IntelliJ Platform Gradle Plugin `2.20.1`, Kotlin `2.4.21`, Gradle `9.9.1`.
- Compiles against IntelliJ IDEA Ultimate `2026.3.2` (build `263.9005.84`); only `com.intellij.modules.platform` APIs are used.
- Emits Java 21 bytecode (class version 65).
- `kotlin.stdlib.default.dependency=false`: the Kotlin stdlib is **not** bundled in the JAR; the IntelliJ Platform supplies Kotlin at runtime (`lib/util-8.jar` contains the platform Kotlin runtime). This keeps the JAR ~18 KB and avoids shipping a conflicting Kotlin stdlib.

## Compatibility and API caveats

- Declared range: `since-build="243"` (2024.3) with no upper bound. `verifyPlugin` reports **Compatible** against `IC-243.21565.193` (2024.3) and `IU-263.9005.84` (2026.3.2).
- Internal APIs used (same approach as `fchtngr/intellij-omarchy-theme-sync`):
  - `com.intellij.ide.ui.UITheme.Companion.loadTempThemeFromJson` (internal)
  - `com.intellij.ide.ui.laf.UIThemeLookAndFeelInfoImpl` (implements experimental `UIThemeLookAndFeelInfo`)
  - `com.intellij.ide.AppLifecycleListener.appStarted` (internal)
- Plugin Verifier reports these as internal/experimental API usages but not as compatibility problems. A future IDE release could change them; run `./gradlew verifyPlugin` when bumping `platformVersion` in `gradle.properties`.
- `UITheme.loadTempThemeFromJson` is resolved against the running IDE's bundled themes. If `parentTheme` is present it must be a theme ID known to that IDE (for example `Darcula`, `IntelliJ`, `ExperimentalDark`, `ExperimentalLight`). Omitting `parentTheme` makes the platform pick its default parent from `dark`; the sample omits it for portability.

## Theme file formats

Valid samples that load in the platform tests are in [`samples/palette.theme.json`](samples/palette.theme.json) and [`samples/palette.icls`](samples/palette.icls).

### `palette.theme.json`

Minimum shape:

```json
{
  "name": "Palette",
  "author": "Palette",
  "dark": true,
  "colors": {
    "bg": "#1e1e2e",
    "fg": "#cdd6f4",
    "accent": "#cba6f7",
    "accentFg": "#1e1e2e",
    "border": "#45475a",
    "sel": "#585b70"
  },
  "ui": {
    "*": {
      "background": "bg",
      "foreground": "fg",
      "borderColor": "border"
    },
    "Panel": {
      "background": "bg"
    },
    "Tree": {
      "background": "bg",
      "selectionBackground": "sel",
      "selectionForeground": "fg"
    },
    "Button": {
      "default": {
        "startBackground": "accent",
        "endBackground": "accent",
        "foreground": "accentFg"
      }
    }
  }
}
```

Constraints from the IntelliJ parser (`UIThemeBean`):

- Top-level JSON object. Recognised top-level keys include `name`, `author`, `dark`, `parentTheme`, `editorScheme`, `colors`, `icons`, `iconColorsOnSelection`, `background`, `emptyFrameBackground`, `ui`; unknown top-level fields are ignored with a warning.
- `colors` maps palette names to colors. Values like `#RRGGBB` / `#AARRGGBB` are parsed as colors; another string becomes a named color reference.
- `ui` keys may be nested (`"Button": {"default": {...}}`) or flat dotted strings (`"Button.default.startBackground": ...`); IntelliJ flattens nested objects. A `*` key produces `*.<name>` wildcard patterns.
- `ui` string values are either colors (hex or a key from `colors`), numeric/boolean values, or platform UI strings; `EditorScheme` is not needed because `palette.icls` is applied separately.

### `palette.icls`

```xml
<?xml version="1.0" encoding="UTF-8"?>
<scheme name="Palette" version="142" parent_scheme="Darcula">
  <metaInfo>
    <property name="originalScheme">Palette</property>
  </metaInfo>
  <colors>
    <option name="CARET_COLOR" value="cba6f7" />
    <option name="CARET_ROW_COLOR" value="313244" />
    <option name="SELECTION_BACKGROUND" value="585b70" />
    <option name="SELECTION_FOREGROUND" value="cdd6f4" />
    <option name="GUTTER_BACKGROUND" value="1e1e2e" />
    <option name="LINE_NUMBERS_COLOR" value="a6adc8" />
  </colors>
  <attributes>
    <option name="TEXT">
      <value>
        <option name="FOREGROUND" value="cdd6f4" />
        <option name="BACKGROUND" value="1e1e2e" />
      </value>
    </option>
    <option name="DEFAULT_KEYWORD">
      <value>
        <option name="FOREGROUND" value="cba6f7" />
      </value>
    </option>
    <option name="DEFAULT_LINE_COMMENT">
      <value>
        <option name="FOREGROUND" value="a6adc8" />
        <option name="FONT_TYPE" value="2" />
      </value>
    </option>
    <option name="ERRORS_ATTRIBUTES">
      <value>
        <option name="EFFECT_COLOR" value="f38ba8" />
        <option name="EFFECT_TYPE" value="2" />
      </value>
    </option>
  </attributes>
</scheme>
```

Constraints:

- Root `<scheme name="Palette" version="142" parent_scheme="Darcula">` (use `Default` for light schemes); keep `name="Palette"` stable so reapplying replaces the same scheme.
- Color values are hex without `#` (`RRGGBB` or `AARRGGBB`); `FONT_TYPE` is `0`–`3` (plain, bold, italic, bold italic), `EFFECT_TYPE` is numeric (for example `2` = boxed).
- The plugin reads the file with `JDOMUtil.load`, calls `EditorColorsSchemeImpl.readExternal`, then `EditorColorsManager.addColorScheme` and `setGlobalScheme`.

## Installing on macOS

JetBrains IDEs load user plugins from the configuration directory:

```text
~/Library/Application Support/JetBrains/<Product><Version>/plugins/<plugin-folder>/lib/<jar>
```

For this plugin:

```text
~/Library/Application Support/JetBrains/IntelliJIdea2026.3/plugins/dev.palette.theme-sync/lib/palette-theme-sync.jar
```

Copy `Resources/Integrations/intellij/palette-theme-sync.jar` into that `lib` directory (create the directories if needed). A `.jar` in `plugins/<folder>/lib/` is enough; no `.zip` is required. Restart the IDE once after installing or updating the plugin, then apply a theme in Palette.

Product directory codes include `IntelliJIdea` (Ultimate), `IdeaIC` (Community), `WebStorm`, `PyCharm` / `PyCharmCE`, `PhpStorm`, `GoLand`, `CLion`, `RubyMine`, `Rider`, `DataGrip`, `RustRover`, `Aqua`, each followed by the version (for example `2026.3`). Android Studio uses a separate `Google/AndroidStudio<Version>` config root and is not included in the JetBrains scan.

### Detecting installed IDE config dirs from Palette

1. Scan immediate children of `~/Library/Application Support/JetBrains/`.
2. Keep directories whose name matches `^(IntelliJIdea|IdeaIC|WebStorm|PyCharmCE|PyCharm|PhpStorm|GoLand|CLion|RubyMine|Rider|DataGrip|RustRover|Aqua)(\d{4}\.\d+)$` and whose version is at least `2024.3`.
3. Optional confidence check: require `plugins/`, `options/`, or `disabled_plugins.txt` inside the directory. Do not require `plugins/` to already exist; create `plugins/dev.palette.theme-sync/lib/` when installing.
4. JetBrains Toolbox installs IDEs under `~/Library/Application Support/JetBrains/Toolbox/apps/...`, but per JetBrains documentation user plugins for Toolbox-installed IDEs still live in the standard `~/Library/Application Support/JetBrains/<Product><Version>/plugins` directory. Skip the `Toolbox` directory itself when scanning config dirs.
5. Install by staging a directory containing `lib/palette-theme-sync.jar`, then replacing `<configDir>/plugins/dev.palette.theme-sync` with it. Uninstall by deleting that plugin directory.
6. If a user has set `idea.config.path` / `idea.plugins.path` to a custom location in `idea.properties`, the default scan will not find it; that requires an explicit path override.

## What was verified

- `./gradlew clean test`: 9 tests pass (5 debouncer tests, 1 token digest test, 2 platform tests loading the sample files, 1 platform test applying the samples through `PaletteThemeRefresher` to `EditorColorsManager` and confirming an unchanged token does not re-apply).
- `./gradlew verifyPlugin`: Compatible against `IC-243.21565.193` and `IU-263.9005.84`.
- `./gradlew copyPluginJar`: produced the 18 KB `Resources/Integrations/intellij/palette-theme-sync.jar`.

Not exercised here: a real GUI IDE session (no IntelliJ installation exists on this machine), so live balloon rendering, event-loop responsiveness on macOS, and visual theme appearance were not observed end-to-end. Platform tests use the headless `LafManager`, which is a no-op for UI updates, so the editor scheme result is asserted while UI theme loading is covered by the parse/apply call path.
