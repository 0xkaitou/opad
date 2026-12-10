package org.omarchypad.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import uniffi.opad_core.PluginKind
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

data class AppGridEntry(
    val id: String,
    val label: String,
    val glyph: String,
    val ansiColorIndex: Int,
    val category: String,
    val keywords: String = "",
    val launch: (ShellState) -> Unit,
)

/**
 * Exact 1:1 port of iPad `AppGridView` (`App/Pickers.swift:80-223`, `dock/AppGrid.qml`):
 * Full-screen `bg @ 0.5` scrim, sharp `0 dp` `theme.bg` card with `2 dp` `theme.fg` border,
 * `18 dp` padding, `36 dp` search row (`fg @ 0.06`), `123 x 123 dp` cells (`56 dp` icon +
 * 2-line centered `12 sp` label), listing Apps, WebApps, and Games.
 */
@Composable
fun AppGridOverlay(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    var query by remember { mutableStateOf("") }
    var selectedIdx by remember { mutableIntStateOf(0) }

    val allEntries = remember(shell.pluginCatalog, shell.installedPlugins) {
        buildAppGridCatalog(shell)
    }
    val filtered = remember(allEntries, query) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) allEntries
        else allEntries.filter {
            it.label.lowercase().contains(q) ||
                it.category.lowercase().contains(q) ||
                it.keywords.lowercase().contains(q)
        }
    }

    LaunchedEffect(filtered.size) {
        if (selectedIdx >= filtered.size) selectedIdx = 0
    }

    // Consume hardware arrow / enter / esc navigation routed via ShellState.menuNavSignal
    LaunchedEffect(shell.menuNavSignal) {
        val sig = shell.menuNavSignal ?: return@LaunchedEffect
        if (shell.activeModal != ShellModal.APP_GRID) return@LaunchedEffect
        when (sig.second) {
            "up" -> if (filtered.isNotEmpty()) selectedIdx = (selectedIdx - 1 + filtered.size) % filtered.size
            "down" -> if (filtered.isNotEmpty()) selectedIdx = (selectedIdx + 1) % filtered.size
            "enter" -> filtered.getOrNull(selectedIdx)?.let { it.launch(shell) }
            "back" -> {
                if (query.isNotEmpty()) query = "" else shell.performAction(ShellAction.DismissOverlay)
            }
        }
    }

    val cellDp = 112f
    val padDp = 18f
    val maxCols = 7
    val maxRows = 4

    BoxWithConstraints(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .fillMaxSize()
            .background(theme.bg.copy(alpha = 0.50f))
            .testTag("app-grid-overlay")
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
            ) { shell.performAction(ShellAction.DismissOverlay) },
    ) {
        val availW = maxWidth.value
        val cols = max(1, min(maxCols, floor((availW - 24f - padDp * 2f) / cellDp).toInt()))
        val rows = max(1, min(maxRows, (filtered.size + cols - 1) / cols))
        val cardW = (cols * cellDp + padDp * 2f).dp
        val gridH = (rows * cellDp).dp

        Column(
            modifier = Modifier
                .width(cardW)
                .background(theme.bg)
                .border(2.dp, theme.fg)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                ) {}
                .padding(padDp.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            // 36 dp header search bar (`fg @ 0.06`, matching `App/Pickers.swift:108-112`)
            Box(
                contentAlignment = Alignment.CenterStart,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(36.dp)
                    .background(theme.fg.copy(alpha = 0.06f))
                    .padding(horizontal = 10.dp),
            ) {
                if (query.isEmpty()) {
                    Text(
                        text = "Search apps…",
                        color = theme.fg.copy(alpha = 0.58f),
                        fontFamily = shell.fontFamily,
                        fontSize = 15.sp,
                        maxLines = 1,
                    )
                }
                BasicTextField(
                    value = query,
                    onValueChange = { query = it; selectedIdx = 0 },
                    singleLine = true,
                    textStyle = TextStyle(
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 15.sp,
                    ),
                    cursorBrush = SolidColor(theme.accent),
                    modifier = Modifier.fillMaxWidth().testTag("app-grid-search"),
                )
            }

            if (filtered.isEmpty()) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.fillMaxWidth().height(gridH),
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        NerdIcon(
                            glyph = "\uDB80\uDE09", // U+F0209
                            color = theme.fg.copy(alpha = 0.70f),
                            typeface = shell.assets.nerdTypeface,
                            boxSize = 32.dp,
                            inkSize = 26.dp,
                        )
                        Text(
                            text = "No matches for \"$query\"",
                            color = theme.fg.copy(alpha = 0.70f),
                            fontFamily = shell.fontFamily,
                            fontSize = 13.sp,
                        )
                    }
                }
            } else {
                LazyVerticalGrid(
                    columns = GridCells.Fixed(cols),
                    modifier = Modifier.fillMaxWidth().height(gridH),
                ) {
                    itemsIndexed(filtered, key = { _, item -> item.id }) { idx, item ->
                        val isSelected = idx == selectedIdx
                        AppGridCell(
                            item = item,
                            selected = isSelected,
                            shell = shell,
                            theme = theme,
                            cellSizeDp = cellDp,
                            reduceMotion = motion.reduceMotion,
                            onClick = {
                                selectedIdx = idx
                                item.launch(shell)
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AppGridCell(
    item: AppGridEntry,
    selected: Boolean,
    shell: ShellState,
    theme: LoadedTheme,
    cellSizeDp: Float,
    reduceMotion: Boolean,
    onClick: () -> Unit,
) {
    val motion = rememberStockMotion(!reduceMotion)
    val interaction = remember(item.id) { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        targetValue = if (pressed) motion.barPress.scaleTo.toFloat() else 1f,
        animationSpec = StockMotionCompose.barPress(motion),
        label = "appgrid-press-${item.id}",
    )
    val badgeBg = theme.ansiColor(item.ansiColorIndex)
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = Modifier
            .size(cellSizeDp.dp)
            .background(if (selected) theme.fg.copy(alpha = 0.12f) else theme.bg.copy(alpha = 0f))
            .then(if (selected) Modifier.border(1.dp, theme.accent) else Modifier)
            .graphicsLayer(scaleX = pressScale, scaleY = pressScale)
            .testTag("app-grid-item-${item.id}")
            .clickable(interactionSource = interaction, indication = null) { onClick() }
            .padding(horizontal = 6.dp, vertical = 6.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(52.dp)
                .background(badgeBg),
        ) {
            NerdIcon(
                glyph = item.glyph,
                color = theme.bg,
                typeface = shell.assets.nerdTypeface,
                boxSize = 52.dp,
                inkSize = 32.dp,
            )
        }
        Spacer(modifier = Modifier.height(6.dp))
        Text(
            text = item.label,
            color = if (selected) theme.fg else theme.fg.copy(alpha = 0.88f),
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
            fontWeight = if (selected && !reduceMotion) FontWeight.SemiBold else FontWeight.Normal,
            textAlign = TextAlign.Center,
            maxLines = 2,
            minLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

fun buildAppGridCatalog(shell: ShellState): List<AppGridEntry> {
    val list = mutableListOf(
        AppGridEntry("terminal", "Terminal", OPadGlyphs.tileGlyph("terminal"), OPadGlyphs.dockBadgeAnsiIndex("terminal"), "App", "shell ssh arch linux") {
            it.openTile("terminal", "Terminal")
        },
        AppGridEntry("web", "Browser", OPadGlyphs.tileGlyph("web"), OPadGlyphs.dockBadgeAnsiIndex("web"), "App", "internet web") {
            it.openTile("web", "Browser", "https://omarchy.org")
        },
        AppGridEntry("files", "Files", OPadGlyphs.tileGlyph("files"), OPadGlyphs.dockBadgeAnsiIndex("files"), "App", "folio folder manager") {
            it.openTile("files", "Files")
        },
        AppGridEntry("notes", "Notes", OPadGlyphs.tileGlyph("notes"), OPadGlyphs.dockBadgeAnsiIndex("notes"), "App", "markdown editor") {
            it.openTile("notes", "Notes")
        },
        AppGridEntry("pencil", "Sketch", OPadGlyphs.tileGlyph("pencil"), OPadGlyphs.dockBadgeAnsiIndex("pencil"), "App", "draw canvas") {
            it.openTile("pencil", "Sketch")
        },
        AppGridEntry("calculator", "Calculator", "", 3, "App", "math calc numbers") {
            it.openTile("calculator", "Calculator")
        },
        AppGridEntry("clipboard", "Clipboard", "", 6, "System", "history copy paste") {
            it.activeModal = ShellModal.CLIPBOARD
        },
        AppGridEntry("emoji", "Emoji Picker", "", 3, "System", "emoji icons reaction") {
            it.emojiInitialQuery = ""
            it.activeModal = ShellModal.EMOJI_PICKER
        },
        AppGridEntry("games", "Game Vibes", OPadGlyphs.tileGlyph("games"), 13, "Games", "vibes arcade threejs") {
            it.openTile("games", "Game Vibes")
        },
        AppGridEntry("settings", "Settings", OPadGlyphs.tileGlyph("settings"), OPadGlyphs.dockBadgeAnsiIndex("settings"), "System", "hosts config") {
            it.openSettings(SettingsTab.HOSTS)
        },
        AppGridEntry("plugin-store", "Plugin Store", OPadGlyphs.plugin, 6, "System", "themes widgets webapps") {
            it.activeModal = ShellModal.PLUGIN_STORE
        },
        AppGridEntry("setup-tui", "Setup TUI", OPadGlyphs.linuxTux, 2, "System", "permissions wizard /setup") {
            it.openSetupTui()
        },
        AppGridEntry("themes", "Themes", OPadGlyphs.palette, 5, "Appearance", "colors wallpaper") {
            it.activeModal = ShellModal.THEME_SWITCHER
        },
        AppGridEntry("keybindings", "Keybindings", OPadGlyphs.keyboard, 3, "Learn", "shortcuts cheatsheet") {
            it.activeModal = ShellModal.KEYBINDINGS
        },
    )

    // Installed WebApps from Plugin Store + stock Omarchy WebApps
    val installedWebApps = shell.pluginCatalog.filter {
        it.kind == PluginKind.WEB_APP && it.slug in shell.installedPlugins && !it.webApp?.url.isNullOrBlank()
    }
    for (p in installedWebApps) {
        val url = p.webApp?.url ?: continue
        list.add(
            AppGridEntry(
                id = "webapp-${p.slug}",
                label = p.name,
                glyph = OPadGlyphs.tileGlyph("web"),
                ansiColorIndex = 4,
                category = "WebApp",
                keywords = "${p.slug} webapp ${p.summary}",
            ) { s -> s.openTile("web", p.name, url) },
        )
    }

    // Stock WebApps (matching Core/StockWebApps.swift) if not already in installed plugins
    val existingIds = list.map { it.id }.toSet()
    val stockWebApps = listOf(
        Triple("github", "GitHub", "https://github.com"),
        Triple("excalidraw", "Excalidraw", "https://excalidraw.com"),
        Triple("youtube", "YouTube", "https://youtube.com"),
    )
    for ((slug, name, url) in stockWebApps) {
        if ("webapp-$slug" !in existingIds) {
            list.add(
                AppGridEntry(
                    id = "webapp-$slug",
                    label = name,
                    glyph = OPadGlyphs.tileGlyph("web"),
                    ansiColorIndex = 4,
                    category = "WebApp",
                    keywords = "$slug webapp",
                ) { s -> s.openTile("web", name, url) },
            )
        }
    }

    return list
}
