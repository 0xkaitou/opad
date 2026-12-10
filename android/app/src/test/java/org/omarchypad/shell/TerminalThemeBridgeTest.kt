package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.opad_core.ThemePalette
import uniffi.opad_core.coreVersion
import uniffi.opad_core.parseThemePalette
import java.io.File

class TerminalThemeBridgeTest {
    @Test
    fun mapsThemePaletteToXtermThemeMapAndJson() {
        val ansi = (0 until 16).map { i -> (0x111111u * (i.toUInt() + 1u)) and 0xFFFFFFu }
        val palette = ThemePalette(
            bg = 0x1a1b26u,
            surface = 0x24283bu,
            fg = 0xa9b1d6u,
            fgMuted = 0x787c99u,
            accent = 0x7aa2f7u,
            muted = 0x414868u,
            selectionBg = 0x292e42u,
            selectionFg = 0xc0caf5u,
            cursor = 0xc0caf5u,
            ansi = ansi,
            isDark = true,
        )

        val transparent = TerminalThemeBridge.toXtermThemeMap(palette, transparentBackground = true)
        assertEquals("rgba(0, 0, 0, 0)", transparent["background"])
        assertEquals("#a9b1d6", transparent["foreground"])
        assertEquals("#c0caf5", transparent["cursor"])
        assertEquals("#1a1b26", transparent["cursorAccent"])
        assertEquals("#111111", transparent["black"])
        assertEquals("#222222", transparent["red"])
        assertTrue(transparent["selectionBackground"]!!.startsWith("rgba(41, 46, 66,"))

        val opaque = TerminalThemeBridge.toXtermThemeMap(palette, transparentBackground = false)
        assertEquals("#1a1b26", opaque["background"])

        val json = TerminalThemeBridge.toXtermThemeJson(palette, transparentBackground = true)
        assertTrue(json.startsWith("{") && json.endsWith("}"))
        assertTrue(json.contains("\"foreground\":\"#a9b1d6\""))
        assertTrue(json.contains("\"brightWhite\":\"#000000\"") || json.contains("\"brightWhite\":\"#"))
    }

    @Test
    fun mapsLiveRustTokyoNightThemeIntoXtermJson() {
        assumeTrue("Host libopad_core not on jna.library.path", runCatching { coreVersion() == "0.2.0" }.getOrDefault(false))
        val repoRoot = File(System.getProperty("opad.repo.root") ?: "..")
        val toml = File(repoRoot, "Resources/Themes/tokyo-night/colors.toml").readText()
        val palette = parseThemePalette(toml)
        val json = TerminalThemeBridge.toXtermThemeJson(palette, transparentBackground = true)
        assertTrue(json.contains("\"background\":\"rgba(0, 0, 0, 0)\""))
        assertTrue(json.contains("\"foreground\":\"#a9b1d6\""))
        assertTrue(json.contains("\"blue\":\"#7aa2f7\""))
    }
}
