package org.omarchypad.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

data class OsdContent(
    val glyph: String,
    val label: String,
    val progress: Float? = null,
    val isError: Boolean = false,
)

/**
 * 1:1 port of iPad `App/OSDView.swift`:
 * Sharp 0 dp swayosd-style pill with `2 dp` accent border, bottom-center, fade-only via `StockMotionCompose`.
 */
@Composable
fun OsdPillOverlay(
    content: OsdContent?,
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    AnimatedVisibility(
        visible = content != null,
        enter = StockMotionCompose.modalEnter(motion),
        exit = StockMotionCompose.modalExit(motion),
        modifier = modifier
            .padding(bottom = 76.dp)
            .testTag("osd-pill"),
    ) {
        val current = content ?: return@AnimatedVisibility
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .background(theme.bg.copy(alpha = 0.94f))
                .border(2.dp, theme.accent)
                .padding(horizontal = 16.dp, vertical = 10.dp),
        ) {
            NerdIcon(
                glyph = current.glyph,
                color = if (current.isError) theme.err else theme.fg,
                typeface = shell.assets.nerdTypeface,
                boxSize = 22.dp,
                inkSize = 16.dp,
            )
            if (current.progress != null) {
                Box(
                    modifier = Modifier
                        .width(140.dp)
                        .height(6.dp)
                        .background(theme.fg.copy(alpha = 0.16f)),
                ) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth(current.progress.coerceIn(0f, 1f))
                            .height(6.dp)
                            .background(theme.accent),
                    )
                }
            }
            Text(
                text = current.label,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
            )
        }
    }
}
