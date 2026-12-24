package dev.palette.themesync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import java.nio.file.Files

class PaletteTokensTest {
    @Test
    fun digestMatchesFileContents() {
        val file = Files.createTempFile("palette-token", ".txt")
        try {
            Files.writeString(file, "token-1")
            assertEquals(PaletteTokens.digest("token-1".toByteArray()), PaletteTokens.digest(file))

            Files.writeString(file, "token-2")
            assertNotEquals(PaletteTokens.digest("token-1".toByteArray()), PaletteTokens.digest(file))
        } finally {
            Files.deleteIfExists(file)
        }
    }
}
