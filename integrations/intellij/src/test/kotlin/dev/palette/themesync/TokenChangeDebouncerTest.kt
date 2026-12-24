package dev.palette.themesync

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TokenChangeDebouncerTest {
    @Test
    fun reportsDigestOnlyAfterStableWindow() {
        val debouncer = TokenChangeDebouncer(debounceNanos = 350)

        assertFalse(debouncer.observe("a", 0))
        assertFalse(debouncer.observe("a", 349))
        assertTrue(debouncer.observe("a", 350))
        assertFalse(debouncer.observe("a", 1_000))
    }

    @Test
    fun resetsWindowWhenDigestChanges() {
        val debouncer = TokenChangeDebouncer(debounceNanos = 350)

        assertFalse(debouncer.observe("a", 0))
        assertFalse(debouncer.observe("b", 100))
        assertFalse(debouncer.observe("b", 449))
        assertTrue(debouncer.observe("b", 450))
    }

    @Test
    fun revertingToObservedDigestCancelsPendingChange() {
        val debouncer = TokenChangeDebouncer(debounceNanos = 350, initialDigest = "a")

        assertFalse(debouncer.observe("b", 0))
        assertFalse(debouncer.observe("a", 50))
        assertFalse(debouncer.observe("a", 1_000))
    }

    @Test
    fun absenceResetsState() {
        val debouncer = TokenChangeDebouncer(debounceNanos = 350, initialDigest = "a")

        assertFalse(debouncer.observe(null, 0))
        assertFalse(debouncer.observe("b", 100))
        assertFalse(debouncer.observe("b", 449))
        assertTrue(debouncer.observe("b", 450))
    }

    @Test
    fun initialDigestIsNotReportedAgain() {
        val debouncer = TokenChangeDebouncer(debounceNanos = 350, initialDigest = "a")

        assertFalse(debouncer.observe("a", 0))
        assertFalse(debouncer.observe("a", 1_000))
    }
}
