package dev.palette.themesync

import com.intellij.ide.AppLifecycleListener

class PaletteAppLifecycleListener : AppLifecycleListener {
    override fun appStarted() {
        PaletteThemeWatcher.ensureStarted()
        PaletteThemeRefresher.refresh("startup")
    }
}
