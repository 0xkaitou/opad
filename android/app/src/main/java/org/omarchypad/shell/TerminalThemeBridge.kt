package org.omarchypad.shell

import uniffi.opad_core.ThemePalette

/**
 * Pure bridge mapping Rust `opad_core::ThemePalette` to an `xterm.js` ITheme JSON payload.
 */
object TerminalThemeBridge {
    fun toHex(rgb: UInt): String = String.format("#%06x", rgb.toInt() and 0xFFFFFF)

    fun toRgba(rgb: UInt, alpha: Double): String {
        val v = rgb.toInt()
        val r = (v shr 16) and 0xFF
        val g = (v shr 8) and 0xFF
        val b = v and 0xFF
        return String.format(java.util.Locale.US, "rgba(%d, %d, %d, %.2f)", r, g, b, alpha.coerceIn(0.0, 1.0))
    }

    fun toXtermThemeMap(palette: ThemePalette, transparentBackground: Boolean = true): Map<String, String> {
        fun ansi(index: Int): String = toHex(palette.ansi.getOrElse(index) { palette.fg })
        return linkedMapOf(
            "background" to if (transparentBackground) "rgba(0, 0, 0, 0)" else toHex(palette.bg),
            "foreground" to toHex(palette.fg),
            "cursor" to toHex(palette.cursor),
            "cursorAccent" to toHex(palette.bg),
            "selectionBackground" to toRgba(palette.selectionBg, 0.55),
            "selectionForeground" to toHex(palette.selectionFg),
            "black" to ansi(0),
            "red" to ansi(1),
            "green" to ansi(2),
            "yellow" to ansi(3),
            "blue" to ansi(4),
            "magenta" to ansi(5),
            "cyan" to ansi(6),
            "white" to ansi(7),
            "brightBlack" to ansi(8),
            "brightRed" to ansi(9),
            "brightGreen" to ansi(10),
            "brightYellow" to ansi(11),
            "brightBlue" to ansi(12),
            "brightMagenta" to ansi(13),
            "brightCyan" to ansi(14),
            "brightWhite" to ansi(15),
        )
    }

    fun toXtermThemeJson(palette: ThemePalette, transparentBackground: Boolean = true): String {
        val entries = toXtermThemeMap(palette, transparentBackground).entries.joinToString(",") { (k, v) ->
            "\"$k\":\"$v\""
        }
        return "{$entries}"
    }
}
