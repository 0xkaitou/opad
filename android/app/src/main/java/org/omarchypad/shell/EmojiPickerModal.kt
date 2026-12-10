package org.omarchypad.shell

import android.content.Context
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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

data class EmojiCatalogItem(
    val glyph: String,
    val keywords: String,
)

object EmojiCatalogLoader {
    private val pairRegex = Regex("\\{\"e\":\"([^\"]+)\",\"k\":\"([^\"]*)\"\\}")

    fun parseJson(raw: String): List<EmojiCatalogItem> {
        val out = ArrayList<EmojiCatalogItem>(1024)
        for (m in pairRegex.findAll(raw)) {
            val glyph = unescapeUnicode(m.groupValues[1])
            val kw = m.groupValues[2]
            if (glyph.isNotEmpty()) {
                out.add(EmojiCatalogItem(glyph = glyph, keywords = kw))
            }
        }
        return out
    }

    fun loadFromAssets(context: Context): List<EmojiCatalogItem> {
        return runCatching {
            val raw = context.assets.open("Catalog/emojis.json").bufferedReader().use { it.readText() }
            parseJson(raw)
        }.getOrElse { fallbackDefaults() }
    }

    fun filter(items: List<EmojiCatalogItem>, query: String): List<EmojiCatalogItem> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return items.take(120)
        return items.filter { it.keywords.lowercase().contains(q) || it.glyph.contains(q) }.take(120)
    }

    private fun unescapeUnicode(src: String): String {
        val sb = StringBuilder(src.length)
        var i = 0
        while (i < src.length) {
            if (src[i] == 92.toChar() && i + 5 < src.length && src[i + 1] == 117.toChar()) {
                val hex = src.substring(i + 2, i + 6).toIntOrNull(16)
                if (hex != null) {
                    sb.append(hex.toChar())
                    i += 6
                    continue
                }
            }
            sb.append(src[i])
            i++
        }
        return sb.toString()
    }

    private fun fallbackDefaults(): List<EmojiCatalogItem> = listOf(
        EmojiCatalogItem("🚀", "rocket launch ship"),
        EmojiCatalogItem("🔥", "fire lit hot"),
        EmojiCatalogItem("✨", "sparkles magic"),
        EmojiCatalogItem("💻", "laptop computer code"),
        EmojiCatalogItem("🐧", "penguin linux"),
        EmojiCatalogItem("⚡", "zap lightning fast"),
        EmojiCatalogItem("🎯", "target bullseye"),
        EmojiCatalogItem("✅", "check ok done"),
    )
}

@Composable
fun EmojiPickerModalOverlay(
    shell: ShellState,
    theme: LoadedTheme,
) {
    val context = LocalContext.current
    val motion = rememberStockMotion(shell.animationsEnabled)
    val allEmojis = remember { EmojiCatalogLoader.loadFromAssets(context) }
    var query by remember(shell.emojiInitialQuery) { mutableStateOf(shell.emojiInitialQuery) }
    val visible = remember(allEmojis, query) { EmojiCatalogLoader.filter(allEmojis, query) }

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
                .testTag("emoji-picker-modal")
                .clickable { shell.activeModal = ShellModal.NONE }
                .padding(24.dp),
        ) {
            Column(
                modifier = Modifier
                    .width(560.dp)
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
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = "Emoji Picker (${visible.size} of ${allEmojis.size})",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        text = "Esc",
                        color = theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                        modifier = Modifier.clickable { shell.activeModal = ShellModal.NONE },
                    )
                }

                Spacer(Modifier.height(8.dp))

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(theme.surface)
                        .border(1.dp, theme.accent.copy(alpha = 0.55f))
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                ) {
                    if (query.isEmpty()) {
                        Text(
                            text = "Filter emoji (rocket, fire, linux, code…)",
                            color = theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                        )
                    }
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it },
                        singleLine = true,
                        cursorBrush = SolidColor(theme.accent),
                        textStyle = TextStyle(
                            color = theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                        ),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("emoji-search-input"),
                    )
                }

                Spacer(Modifier.height(10.dp))

                LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = 56.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    items(visible) { item ->
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .height(48.dp)
                                .background(theme.surface)
                                .border(1.dp, theme.fg.copy(alpha = 0.12f))
                                .clickable {
                                    shell.copyTextToClipboard(item.glyph, source = "Emoji")
                                    shell.sendBytesToFocusedTerminal(item.glyph.toByteArray(Charsets.UTF_8))
                                    shell.activeModal = ShellModal.NONE
                                },
                        ) {
                            Text(
                                text = item.glyph,
                                fontSize = 24.sp,
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
            }
        }
    }
}
