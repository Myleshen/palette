package dev.palette.themesync

import com.intellij.ide.ui.LafManager
import com.intellij.ide.ui.UITheme
import com.intellij.ide.ui.laf.UIThemeLookAndFeelInfoImpl
import com.intellij.openapi.diagnostic.thisLogger
import java.nio.file.Files

object PaletteUiThemeApplier {
    private val logger = thisLogger()

    fun apply(): String {
        Files.newInputStream(PalettePaths.themeJson).use { input ->
            val theme = UITheme.Companion.loadTempThemeFromJson(input, "Palette")
            val laf = UIThemeLookAndFeelInfoImpl(theme)
            val manager = LafManager.getInstance()
            manager.setCurrentUIThemeLookAndFeel(laf)
            manager.updateUI()
            val name = theme.name ?: "Palette"
            logger.info("Applied Palette UI theme: $name")
            return name
        }
    }
}
