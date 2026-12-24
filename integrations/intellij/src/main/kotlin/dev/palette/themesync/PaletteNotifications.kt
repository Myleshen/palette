package dev.palette.themesync

import com.intellij.notification.NotificationGroupManager
import com.intellij.notification.NotificationType

object PaletteNotifications {
    private const val GROUP_ID = "Palette Theme Sync Notifications"

    fun info(title: String, content: String) = notify(title, content, NotificationType.INFORMATION)

    fun warning(title: String, content: String) = notify(title, content, NotificationType.WARNING)

    fun error(title: String, content: String) = notify(title, content, NotificationType.ERROR)

    private fun notify(title: String, content: String, type: NotificationType) {
        // Callers are already on the EDT.
        NotificationGroupManager.getInstance()
            .getNotificationGroup(GROUP_ID)
            .createNotification(title, content, type)
            .notify(null)
    }
}
