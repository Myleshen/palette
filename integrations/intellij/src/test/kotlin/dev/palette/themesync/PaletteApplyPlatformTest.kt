package dev.palette.themesync

import com.intellij.openapi.editor.colors.EditorColorsManager
import com.intellij.testFramework.fixtures.BasePlatformTestCase
import com.intellij.util.ui.UIUtil
import java.nio.file.Files
import java.nio.file.Path

class PaletteApplyPlatformTest : BasePlatformTestCase() {
    // BasePlatformTestCase runs on the EDT and swaps in a headless LafManager,
    // so the editor scheme is the observable result here.
    fun testRefreshAppliesSampleFiles() {
        val previousHome = System.getProperty("user.home")
        val tempHome = Files.createTempDirectory("palette-home")
        try {
            System.setProperty("user.home", tempHome.toString())
            Files.createDirectories(PalettePaths.baseDir)
            Files.copy(Path.of("samples", "palette.theme.json"), PalettePaths.themeJson)
            Files.copy(Path.of("samples", "palette.icls"), PalettePaths.schemeXml)
            Files.writeString(PalettePaths.refreshToken, "token-${System.nanoTime()}")

            PaletteThemeRefresher.refresh("test")
            UIUtil.dispatchAllInvocationEvents()

            val manager = EditorColorsManager.getInstance()
            assertEquals("Palette", manager.globalScheme.name)

            // The same token must not re-apply and overwrite a manual scheme change.
            val otherScheme = manager.allSchemes.first { it.name != "Palette" }
            manager.setGlobalScheme(otherScheme)
            PaletteThemeRefresher.refresh("test-dedup")
            UIUtil.dispatchAllInvocationEvents()
            assertEquals(otherScheme.name, manager.globalScheme.name)

            // A new token applies again, replacing the existing Palette scheme.
            Files.writeString(PalettePaths.refreshToken, "token2-${System.nanoTime()}")
            PaletteThemeRefresher.refresh("test-reapply")
            UIUtil.dispatchAllInvocationEvents()
            assertEquals("Palette", manager.globalScheme.name)
        } finally {
            System.setProperty("user.home", previousHome)
            tempHome.toFile().deleteRecursively()
        }
    }
}
