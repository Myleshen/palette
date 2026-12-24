package dev.palette.themesync

import com.intellij.openapi.application.ApplicationManager
import com.intellij.openapi.diagnostic.thisLogger
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

object PaletteThemeWatcher {
    private val logger = thisLogger()
    private const val POLL_INTERVAL_MS = 100L
    private const val DEBOUNCE_MS = 350L
    private val started = AtomicBoolean(false)

    fun ensureStarted() {
        if (!started.compareAndSet(false, true)) return

        // Capture before the startup refresh reads the token; any later change is observed.
        val initialDigest = runCatching { readTokenDigest() }.getOrNull()
        thread(name = "palette-theme-watcher", isDaemon = true) {
            try {
                // Polling avoids platform WatchService latency differences on macOS.
                val debouncer = TokenChangeDebouncer(DEBOUNCE_MS * 1_000_000L, initialDigest)
                while (!Thread.currentThread().isInterrupted) {
                    val app = ApplicationManager.getApplication()
                    if (app == null || app.isDisposed) return@thread

                    if (debouncer.observe(readTokenDigest(), System.nanoTime())) {
                        PaletteThemeRefresher.refresh("file-watch")
                    }
                    Thread.sleep(POLL_INTERVAL_MS)
                }
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            } catch (t: Throwable) {
                logger.warn("Palette theme watcher stopped", t)
                PaletteThemeRefresher.watcherFailed(t)
            }
        }
    }

    private fun readTokenDigest(): String? {
        val token = PalettePaths.refreshToken
        return try {
            if (Files.isRegularFile(token)) PaletteTokens.digest(token) else null
        } catch (_: NoSuchFileException) {
            null
        }
    }
}
