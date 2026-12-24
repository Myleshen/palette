package dev.palette.themesync

import java.nio.file.Path

object PalettePaths {
    val baseDir: Path
        get() = Path.of(System.getProperty("user.home"), ".config", "palette", "theme", "intellij")
    val themeJson: Path
        get() = baseDir.resolve("palette.theme.json")
    val schemeXml: Path
        get() = baseDir.resolve("palette.icls")
    val refreshToken: Path
        get() = baseDir.resolve("refresh.token")
}
