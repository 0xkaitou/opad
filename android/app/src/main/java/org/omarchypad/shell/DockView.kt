package org.omarchypad.shell

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import uniffi.opad_core.DockEntry
import uniffi.opad_core.DockPositionMode
import uniffi.opad_core.DockVisibilityMode
import uniffi.opad_core.WmRect
import kotlin.math.max
import kotlin.math.round

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun DockView(
    shell: ShellState,
    theme: LoadedTheme,
    stageBounds: WmRect,
    modifier: Modifier = Modifier,
) {
    if (shell.dockVisibility == DockVisibilityMode.OFF) return

    val motion = rememberStockMotion(shell.animationsEnabled)
    val entries = shell.dockEntries()
    val geom = shell.dockGeometry(stageBounds)
    val isVertical = shell.dockPosition == DockPositionMode.LEFT || shell.dockPosition == DockPositionMode.RIGHT

    val tuckDistance = if (geom.tucked) (motion.dockTuckOut.travelDp + geom.edgeGap).dp else 0.dp
    val animatedTuck by animateDpAsState(
        targetValue = tuckDistance,
        animationSpec = if (geom.tucked) {
            StockMotionCompose.dockTuckOut(motion)
        } else {
            StockMotionCompose.dockTuckIn(motion)
        },
        label = "dock-tuck",
    )

    val tuckOffsetMod = when (shell.dockPosition) {
        DockPositionMode.BOTTOM -> Modifier.offset(y = animatedTuck)
        DockPositionMode.TOP -> Modifier.offset(y = -animatedTuck)
        DockPositionMode.LEFT -> Modifier.offset(x = -animatedTuck)
        DockPositionMode.RIGHT -> Modifier.offset(x = animatedTuck)
    }

    val shelfModifier = if (geom.showsShelf) {
        Modifier
            .background(
                color = theme.bg.copy(alpha = 0.64f),
                shape = RoundedCornerShape(10.dp),
            )
            .border(
                width = 1.dp,
                color = theme.fg.copy(alpha = 0.14f),
                shape = RoundedCornerShape(10.dp),
            )
            .padding(
                horizontal = if (isVertical) 0.dp else 4.dp,
                vertical = if (isVertical) 4.dp else 0.dp,
            )
    } else {
        Modifier
    }

    val outerPadding = when (shell.dockPosition) {
        DockPositionMode.TOP -> Modifier.padding(top = geom.edgeGap.dp)
        DockPositionMode.BOTTOM -> Modifier.padding(bottom = geom.edgeGap.dp)
        DockPositionMode.LEFT -> Modifier.padding(start = geom.edgeGap.dp)
        DockPositionMode.RIGHT -> Modifier.padding(end = geom.edgeGap.dp)
    }

    Box(contentAlignment = Alignment.Center, modifier = modifier) {
        // Invisible edge reveal strip when tucked (matches App/DockView.swift:165-192)
        if (geom.tucked && shell.dockPosition == DockPositionMode.BOTTOM) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth(0.55f)
                    .height(14.dp)
                    .testTag("dock-edge-strip")
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) { shell.dockRevealed = true }
                    .pointerInput(Unit) {
                        detectVerticalDragGestures { _, dragAmount ->
                            if (dragAmount < -12f) shell.dockRevealed = true
                        }
                    },
            )
        }

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .then(outerPadding)
                .then(tuckOffsetMod)
                .testTag("dock-body")
                .let {
                    if (isVertical) it.width(geom.slotSize.dp) else it.height(geom.slotSize.dp)
                },
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .let {
                        if (isVertical) it.width(geom.shelfHeight.dp) else it.height(geom.shelfHeight.dp)
                    }
                    .then(shelfModifier),
            ) {
                if (isVertical) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(0.dp),
                    ) {
                        for (entry in entries) {
                            DockSlot(
                                entry = entry,
                                shell = shell,
                                theme = theme,
                                slotSizeDp = geom.slotSize.toFloat(),
                                position = shell.dockPosition,
                            )
                        }
                    }
                } else {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(0.dp),
                    ) {
                        for (entry in entries) {
                            DockSlot(
                                entry = entry,
                                shell = shell,
                                theme = theme,
                                slotSizeDp = geom.slotSize.toFloat(),
                                position = shell.dockPosition,
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun DockSlot(
    entry: DockEntry,
    shell: ShellState,
    theme: LoadedTheme,
    slotSizeDp: Float,
    position: DockPositionMode,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val interaction = remember(entry.id) { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) motion.dockHover.scaleTo.toFloat() else 1f,
        animationSpec = StockMotionCompose.dockHover(motion),
        label = "dock-hover-${entry.id}",
    )

    val tag = when {
        entry.isAppsSlot -> "dock-apps-grid"
        entry.minimized -> "dock-minimized-${entry.kind}"
        else -> "dock-item-${entry.kind}"
    }

    var showContextMenu by remember(entry.kind) { mutableStateOf(false) }

    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(slotSizeDp.dp)
            .graphicsLayer(scaleX = scale, scaleY = scale)
            .testTag(tag)
            .combinedClickable(
                interactionSource = interaction,
                indication = null,
                onClick = { handleDockClick(entry, shell) },
                onLongClick = { showContextMenu = true },
            ),
    ) {
        StockPopupMenu(
            expanded = showContextMenu,
            onDismiss = { showContextMenu = false },
            actions = if (entry.isAppsSlot) {
                listOf(
                    StockMenuAction("App Grid", OPadGlyphs.tileGlyph("terminal")) { shell.performAction(ShellAction.OpenAppGrid) },
                    StockMenuAction("Clipboard History", "") { shell.performAction(ShellAction.OpenClipboard) },
                    StockMenuAction("Dock & Appearance", OPadGlyphs.tileGlyph("settings")) { shell.openSettings(SettingsTab.APPEARANCE) },
                )
            } else {
                listOf(
                    StockMenuAction("New ${entry.title}", OPadGlyphs.tileGlyph(entry.kind)) { shell.openTile(entry.kind, entry.title) },
                    StockMenuAction("Cycle Dock Visibility", OPadGlyphs.tileGlyph("settings")) { shell.cycleDockVisibility() },
                )
            },
            shell = shell,
            theme = theme,
        )
        if (entry.isAppsSlot) {
            AppsGridIcon(color = theme.fg)
        } else {
            val bundledName = OPadGlyphs.dockBundledImageName(entry.kind)
            val bundledImage = remember(bundledName) {
                bundledName?.let { shell.assets.loadAppIcon(it) }
            }
            if (bundledImage != null) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.size(36.dp),
                ) {
                    Image(
                        bitmap = bundledImage,
                        contentDescription = entry.title,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.size(34.dp),
                    )
                }
            } else {
                val badgeBg = theme.ansiColor(OPadGlyphs.dockBadgeAnsiIndex(entry.kind))
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(32.dp)
                        .background(if (entry.minimized) badgeBg.copy(alpha = 0.65f) else badgeBg),
                ) {
                    NerdIcon(
                        glyph = OPadGlyphs.tileGlyph(entry.kind),
                        color = theme.bg,
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 32.dp,
                        inkSize = 21.dp,
                    )
                }
            }

            // Exact 1:1 iPad DockView running dot (`App/DockView.swift:536-545`): 4 dp Circle in fg (running) or fgMuted (minimized)
            if (entry.runningCount > 0u) {
                val indicatorAlign = when (position) {
                    DockPositionMode.LEFT -> Alignment.CenterStart
                    DockPositionMode.RIGHT -> Alignment.CenterEnd
                    DockPositionMode.TOP -> Alignment.TopCenter
                    DockPositionMode.BOTTOM -> Alignment.BottomCenter
                }
                Box(
                    modifier = Modifier
                        .align(indicatorAlign)
                        .padding(
                            bottom = if (position == DockPositionMode.BOTTOM) 1.dp else 0.dp,
                            top = if (position == DockPositionMode.TOP) 1.dp else 0.dp,
                            start = if (position == DockPositionMode.LEFT) 1.dp else 0.dp,
                            end = if (position == DockPositionMode.RIGHT) 1.dp else 0.dp,
                        )
                        .size(4.dp)
                        .background(
                            color = if (entry.minimized) theme.fgMuted else theme.fg,
                            shape = CircleShape,
                        ),
                )
            }
        }
    }
}

@Composable
private fun AppsGridIcon(color: Color) {
    Canvas(modifier = Modifier.size(36.dp)) {
        val iconPx = size.width
        val cell = round(iconPx * 0.185f)
        val gap = round(iconPx * 0.09f)
        val corner = max(1f, round(cell * 0.2f))
        val gridSpan = cell * 3f + gap * 2f
        val originX = round((size.width - gridSpan) / 2f)
        val originY = round((size.height - gridSpan) / 2f)
        for (row in 0..2) {
            for (col in 0..2) {
                drawRoundRect(
                    color = color,
                    topLeft = Offset(originX + col * (cell + gap), originY + row * (cell + gap)),
                    size = Size(cell, cell),
                    cornerRadius = CornerRadius(corner, corner),
                )
            }
        }
    }
}

private fun handleDockClick(entry: DockEntry, shell: ShellState) {
    if (entry.isAppsSlot) {
        // Exact 1:1 iPad behavior (`App/DockView.swift:360`): Dock 3x3 AppsGrid opens AppGrid, NEVER OmarchyMenu!
        shell.dockRevealed = false
        shell.performAction(ShellAction.OpenAppGrid)
        return
    }
    if (entry.kind == "settings") {
        shell.dockRevealed = false
        shell.openSettings(SettingsTab.HOSTS)
        return
    }
    val hiddenBefore = shell.activeWorkspace.tiles.count { it.minimized }
    val matchingTile = shell.activeWorkspace.tiles.firstOrNull { it.kind == entry.kind && it.minimized }
        ?: shell.activeWorkspace.tiles.firstOrNull { it.kind == entry.kind }
    if (matchingTile != null) {
        if (matchingTile.minimized) {
            shell.unminimizeTile(matchingTile.id)
        } else {
            shell.focusTile(matchingTile.id)
        }
    } else {
        shell.openTile(entry.kind, entry.title)
    }
    val hiddenAfter = shell.activeWorkspace.tiles.count { it.minimized }
    // Keep dock revealed if other minimized windows remain (matches DockModel.staysOutAfterActivate)
    if (!(hiddenBefore > hiddenAfter && hiddenAfter > 0)) {
        shell.dockRevealed = false
    }
}
