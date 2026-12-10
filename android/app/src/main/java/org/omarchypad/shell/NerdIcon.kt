package org.omarchypad.shell

import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import uniffi.opad_core.BarGlyphs
import uniffi.opad_core.uiBarGlyphs
import uniffi.opad_core.uiBatteryGlyph
import uniffi.opad_core.uiDockGlyphForKind

/**
 * Single source of truth for UI glyphs & Dock specs backed directly by Rust `opad_core::ui_catalog`.
 */
object OPadGlyphs {
    val bar: BarGlyphs by lazy { uiBarGlyphs() }

    val archLauncher: String get() = bar.archLauncher
    val layoutTiling: String get() = bar.layoutTiling
    val layoutScrolling: String get() = bar.layoutScrolling
    val layoutFloating: String get() = bar.layoutFloating
    val wifi: String get() = bar.wifi
    val wifiOff: String get() = bar.wifiOff
    val palette: String get() = bar.palette
    val cog: String get() = bar.cog
    val keyboard: String get() = bar.keyboard
    val server: String get() = bar.server
    val lock: String get() = bar.lock
    val pin: String get() = bar.pin
    val close: String get() = bar.close
    val minus: String get() = bar.minus
    val plus: String get() = bar.plus
    val magnify: String get() = bar.magnify
    val chevronLeft: String get() = bar.chevronLeft
    val chevronRight: String get() = bar.chevronRight
    val check: String get() = bar.check
    val delete: String get() = bar.delete
    val plugin: String get() = bar.plugin
    val notification: String get() = bar.notification
    val linuxTux: String get() = bar.linuxTux
    val eye: String get() = bar.hoverPreview

    fun battery(percent: Int, charging: Boolean = false): String =
        uiBatteryGlyph(percent.coerceIn(0, 100).toUByte(), charging)

    fun tileGlyph(kind: String): String = uiDockGlyphForKind(kind).glyph

    fun dockBadgeAnsiIndex(kind: String): Int = uiDockGlyphForKind(kind).ansiIndex.toInt()

    fun dockBundledImageName(kind: String): String? = uiDockGlyphForKind(kind).bundledImage
}

/**
 * Pixel-dead-center Nerd Font icon renderer.
 * Measures actual ink bounds via `Paint.getTextBounds`, scales optically to `inkSize`
 * (matching iPad `OpticalGlyph` / `DockGlyph`), and centers the ink dead-center in `boxSize`.
 */
@Composable
fun NerdIcon(
    glyph: String,
    color: Color,
    typeface: Typeface,
    modifier: Modifier = Modifier,
    boxSize: Dp = 18.dp,
    inkSize: Dp = 13.dp,
) {
    val colorInt = color.toArgb()
    val bounds = remember { Rect() }
    Canvas(modifier = modifier.size(boxSize)) {
        val targetPx = inkSize.toPx().coerceAtLeast(1f)
        val probeSize = targetPx * 1.25f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
            this.typeface = typeface
            this.textSize = probeSize
            this.color = colorInt
            this.textAlign = Paint.Align.LEFT
        }
        paint.getTextBounds(glyph, 0, glyph.length, bounds)
        val maxSide = maxOf(bounds.width(), bounds.height()).toFloat()
        if (maxSide > 0f) {
            paint.textSize = probeSize * (targetPx / maxSide)
            paint.getTextBounds(glyph, 0, glyph.length, bounds)
        }
        val x = (size.width - bounds.width()) / 2f - bounds.left
        val y = (size.height - bounds.height()) / 2f - bounds.top
        drawContext.canvas.nativeCanvas.drawText(glyph, x, y, paint)
    }
}

/**
 * Crisp single-line text with `includeFontPadding = false` and trimmed centered line height
 * so Waybar numerals, labels, and segmented controls sit vertically centered on Android.
 */
@Composable
fun CenteredMonoText(
    text: String,
    color: Color,
    fontFamily: FontFamily,
    fontSize: TextUnit,
    modifier: Modifier = Modifier,
    fontWeight: FontWeight = FontWeight.Normal,
    maxLines: Int = 1,
) {
    Text(
        text = text,
        color = color,
        style = TextStyle(
            fontFamily = fontFamily,
            fontSize = fontSize,
            fontWeight = fontWeight,
            platformStyle = PlatformTextStyle(includeFontPadding = false),
            lineHeightStyle = LineHeightStyle(
                alignment = LineHeightStyle.Alignment.Center,
                trim = LineHeightStyle.Trim.Both,
            ),
        ),
        maxLines = maxLines,
        overflow = TextOverflow.Ellipsis,
        modifier = modifier,
    )
}
