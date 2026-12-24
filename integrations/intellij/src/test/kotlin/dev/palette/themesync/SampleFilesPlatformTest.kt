package dev.palette.themesync

import com.intellij.ide.ui.UITheme
import com.intellij.openapi.editor.colors.EditorColorsManager
import com.intellij.openapi.editor.colors.impl.EditorColorsSchemeImpl
import com.intellij.openapi.util.JDOMUtil
import com.intellij.testFramework.fixtures.BasePlatformTestCase
import java.nio.file.Files
import java.nio.file.Path

class SampleFilesPlatformTest : BasePlatformTestCase() {
    fun testSampleThemeJsonLoads() {
        val sample = Path.of("samples", "palette.theme.json")
        val theme = Files.newInputStream(sample).use {
            UITheme.Companion.loadTempThemeFromJson(it, "Palette")
        }
        assertEquals("Palette", theme.name)
        assertTrue(theme.isDark)
    }

    fun testSampleIclsLoads() {
        val sample = Path.of("samples", "palette.icls")
        val manager = EditorColorsManager.getInstance()
        val scheme = EditorColorsSchemeImpl(manager.schemeForCurrentUITheme)
        scheme.readExternal(JDOMUtil.load(sample))
        assertEquals("Palette", scheme.name)
    }
}
