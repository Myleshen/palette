package dev.palette.themesync

/**
 * Reports a new token digest once it has stayed unchanged for [debounceNanos].
 * A `null` digest means the token file is absent.
 */
internal class TokenChangeDebouncer(
    private val debounceNanos: Long,
    initialDigest: String? = null,
) {
    private var observed: String? = initialDigest
    private var pending: String? = null
    private var pendingSinceNanos: Long = 0

    fun observe(digest: String?, nowNanos: Long): Boolean {
        if (digest == null) {
            observed = null
            pending = null
            return false
        }
        if (digest == observed) {
            pending = null
            return false
        }
        if (digest != pending) {
            pending = digest
            pendingSinceNanos = nowNanos
            return false
        }
        if (nowNanos - pendingSinceNanos < debounceNanos) return false

        observed = digest
        pending = null
        return true
    }
}
