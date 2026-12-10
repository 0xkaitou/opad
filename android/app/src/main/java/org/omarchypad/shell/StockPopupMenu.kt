package org.omarchypad.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup

data class StockMenuAction(
    val label: String,
    val glyph: String,
    val destructive: Boolean = false,
    val onClick: () -> Unit,
)

/**
 * 1:1 port of iPad `App/StockPopupMenu.swift`:
 * Sharp 0 dp Omarchy context menu with 2 dp accent border for Dock & Floating Titlebars.
 */
@Composable
fun StockPopupMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    actions: List<StockMenuAction>,
    shell: ShellState,
    theme: LoadedTheme,
) {
    if (!expanded) return
    Popup(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .widthIn(min = 168.dp, max = 240.dp)
                .background(theme.bg)
                .border(2.dp, theme.accent)
                .testTag("stock-popup-menu")
                .padding(vertical = 4.dp),
        ) {
            for (action in actions) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable {
                            onDismiss()
                            action.onClick()
                        }
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                ) {
                    NerdIcon(
                        glyph = action.glyph,
                        color = if (action.destructive) theme.err else theme.accent,
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 18.dp,
                        inkSize = 12.dp,
                    )
                    Text(
                        text = action.label,
                        color = if (action.destructive) theme.err else theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                    )
                }
            }
        }
    }
}
