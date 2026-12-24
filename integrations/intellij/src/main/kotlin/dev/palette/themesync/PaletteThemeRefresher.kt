package dev.palette.themesync

import com.intellij.openapi.application.ApplicationManager
import com.intellij.openapi.diagnostic.thisLogger
import com.intellij.openapi.progress.ProcessCanceledException
import java.nio.file.Files

object PaletteThemeRefresher {
    private val logger = thisLogger()
    private val requiredFiles = listOf(PalettePaths.themeJson, PalettePaths.schemeXml, PalettePaths.refreshToken)
    private var appliedTokenDigest: String? = null

    fun refresh(reason: String) {
        val app = ApplicationManager.getApplication() ?: return
        if (app.isDisposed) return

        app.invokeLater {
            if (!app.isDisposed) applyCurrentFiles(reason)
        }
    }

    fun watcherFailed(error: Throwable) {
        val app = ApplicationManager.getApplication() ?: return
        if (app.isDisposed) return

        runCatching {
            app.invokeLater {
                if (!app.isDisposed) {
                    PaletteNotifications.error(
                        "Palette theme hot reload stopped",
                        "Palette will not react to theme changes until the IDE restarts: ${error.describe()}",
                    )
                }
            }
        }
    }

    private fun applyCurrentFiles(reason: String) {
        val missing = requiredFiles.filterNot(Files::isRegularFile)
        if (missing.isNotEmpty()) {
            val names = missing.joinToString(", ") { it.fileName.toString() }
            logger.info("Palette theme refresh skipped ($reason): missing $names in ${PalettePaths.baseDir}")
            PaletteNotifications.warning(
                "Palette theme missing",
                "Expected $names in ${PalettePaths.baseDir}. Apply a theme in Palette first.",
            )
            return
        }

        val tokenDigest = try {
            PaletteTokens.digest(PalettePaths.refreshToken)
        } catch (e: ProcessCanceledException) {
            throw e
        } catch (t: Throwable) {
            logger.warn("Failed reading Palette refresh token ($reason)", t)
            PaletteNotifications.error(
                "Palette theme apply failed",
                "Could not read ${PalettePaths.refreshToken}: ${t.describe()}",
            )
            return
        }

        if (tokenDigest == appliedTokenDigest) {
            logger.info("Palette theme refresh skipped ($reason): refresh.token unchanged")
            return
        }

        val firstLoad = appliedTokenDigest == null
        logger.info("Palette theme refresh triggered by $reason")
        try {
            val themeName = PaletteUiThemeApplier.apply()
            PaletteEditorSchemeApplier.apply()
            appliedTokenDigest = tokenDigest
            PaletteNotifications.info(
                if (firstLoad) "Palette theme loaded" else "Palette theme refreshed",
                "Applied \"$themeName\" from ${PalettePaths.baseDir}.",
            )
        } catch (e: ProcessCanceledException) {
            throw e
        } catch (t: Throwable) {
            logger.warn("Failed applying Palette theme ($reason)", t)
            PaletteNotifications.error(
                "Palette theme apply failed",
                "Could not apply Palette theme ($reason): ${t.describe()}",
            )
        }
    }

    private fun Throwable.describe(): String = message?.takeIf { it.isNotBlank() } ?: javaClass.simpleName
}
