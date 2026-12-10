package org.omarchypad.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class ClipboardEntry(
    val id: Long,
    val text: String,
    val source: String,
    val timestampMs: Long = System.currentTimeMillis(),
)

class ClipboardHistoryStore(private val maxItems: Int = 50) {
    private var nextId = 1L
    val items = mutableStateListOf<ClipboardEntry>()

    fun record(text: String, source: String = "System") {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        items.removeAll { it.text == text }
        items.add(0, ClipboardEntry(id = nextId++, text = text, source = source))
        while (items.size > maxItems) {
            items.removeAt(items.lastIndex)
        }
    }

    fun filtered(query: String): List<ClipboardEntry> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return items.toList()
        return items.filter {
            it.text.lowercase().contains(q) || it.source.lowercase().contains(q)
        }
    }

    fun clear() {
        items.clear()
    }
}

/**
 * 1:1 port of iPad `App/ClipboardModal.swift`:
 * Sharp 0 dp split-pane clipboard history modal (`Super + Ctrl + V`) with instant filter,
 * preview pane, copy/paste action, and StockMotionCompose fade.
 */
@Composable
fun ClipboardModalOverlay(
    shell: ShellState,
    theme: LoadedTheme,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    var query by remember { mutableStateOf("") }
    var selectedIdx by remember { mutableIntStateOf(0) }
    val entries = shell.clipboardHistory.filtered(query)
    val clampedIdx = if (entries.isEmpty()) -1 else selectedIdx.coerceIn(0, entries.lastIndex)
    val preview = entries.getOrNull(clampedIdx)

    AnimatedVisibility(
        visible = true,
        enter = StockMotionCompose.modalEnter(motion),
        exit = StockMotionCompose.modalExit(motion),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxSize()
                .background(theme.bg.copy(alpha = 0.50f))
                .testTag("clipboard-modal")
                .clickable { shell.activeModal = ShellModal.NONE }
                .padding(24.dp),
        ) {
            Column(
                modifier = Modifier
                    .width(680.dp)
                    .height(420.dp)
                    .background(theme.bg)
                    .border(2.dp, theme.accent)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = {},
                    )
                    .padding(14.dp),
            ) {
                // Header + Filter row
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = "Clipboard History",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (shell.clipboardHistory.items.isNotEmpty()) {
                            Text(
                                text = "Clear",
                                color = theme.err,
                                fontFamily = shell.fontFamily,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.clickable { shell.clipboardHistory.clear() },
                            )
                        }
                        Text(
                            text = "Esc",
                            color = theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 11.sp,
                            modifier = Modifier.clickable { shell.activeModal = ShellModal.NONE },
                        )
                    }
                }

                Spacer(Modifier.height(8.dp))

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(theme.surface)
                        .border(1.dp, theme.fg.copy(alpha = 0.2f))
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                ) {
                    if (query.isEmpty()) {
                        Text(
                            text = "Filter clipboard…",
                            color = theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                        )
                    }
                    BasicTextField(
                        value = query,
                        onValueChange = {
                            query = it
                            selectedIdx = 0
                        },
                        singleLine = true,
                        textStyle = TextStyle(
                            color = theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                        ),
                        cursorBrush = SolidColor(theme.accent),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                Spacer(Modifier.height(10.dp))

                if (entries.isEmpty()) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        Text(
                            text = "No clipboard entries yet — copy from Calculator, Notes, or Terminal.",
                            color = theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                        )
                    }
                } else {
                    Row(modifier = Modifier.fillMaxSize()) {
                        // Left: filtered list (45%)
                        LazyColumn(
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            modifier = Modifier
                                .weight(0.45f)
                                .fillMaxHeight()
                                .padding(end = 10.dp),
                        ) {
                            itemsIndexed(entries, key = { _, e -> e.id }) { idx, entry ->
                                val selected = idx == clampedIdx
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .background(if (selected) theme.surface else theme.bg)
                                        .border(
                                            1.dp,
                                            if (selected) theme.accent else theme.fg.copy(alpha = 0.08f),
                                        )
                                        .clickable {
                                            selectedIdx = idx
                                            shell.copyTextToClipboard(entry.text, source = entry.source)
                                            shell.activeModal = ShellModal.NONE
                                        }
                                        .padding(horizontal = 8.dp, vertical = 6.dp),
                                ) {
                                    Text(
                                        text = entry.text.replace("\n", " "),
                                        color = theme.fg,
                                        fontFamily = shell.fontFamily,
                                        fontSize = 11.sp,
                                        fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        text = "${entry.source} · ${formatClipTime(entry.timestampMs)}",
                                        color = theme.fgMuted,
                                        fontFamily = shell.fontFamily,
                                        fontSize = 9.sp,
                                        maxLines = 1,
                                    )
                                }
                            }
                        }

                        // Vertical divider
                        Box(
                            modifier = Modifier
                                .width(1.dp)
                                .fillMaxHeight()
                                .background(theme.fg.copy(alpha = 0.18f)),
                        )

                        // Right: full preview pane (55%)
                        Column(
                            verticalArrangement = Arrangement.SpaceBetween,
                            modifier = Modifier
                                .weight(0.55f)
                                .fillMaxHeight()
                                .padding(start = 12.dp),
                        ) {
                            Text(
                                text = preview?.text.orEmpty(),
                                color = theme.fg,
                                fontFamily = shell.fontFamily,
                                fontSize = 12.sp,
                                modifier = Modifier.weight(1f),
                            )
                            if (preview != null) {
                                Row(
                                    horizontalArrangement = Arrangement.End,
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .background(theme.accent)
                                            .clickable {
                                                shell.copyTextToClipboard(preview.text, source = preview.source)
                                                shell.activeModal = ShellModal.NONE
                                            }
                                            .padding(horizontal = 12.dp, vertical = 6.dp),
                                    ) {
                                        Text(
                                            text = "Copy to Clipboard",
                                            color = theme.bg,
                                            fontFamily = shell.fontFamily,
                                            fontSize = 11.sp,
                                            fontWeight = FontWeight.Bold,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun formatClipTime(ms: Long): String =
    SimpleDateFormat("HH:mm", Locale.US).format(Date(ms))
