package dev.palette.themesync

import java.nio.file.Files
import java.nio.file.Path
import java.security.MessageDigest
import java.util.HexFormat

object PaletteTokens {
    fun digest(bytes: ByteArray): String =
        HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes))

    fun digest(path: Path): String = digest(Files.readAllBytes(path))
}
