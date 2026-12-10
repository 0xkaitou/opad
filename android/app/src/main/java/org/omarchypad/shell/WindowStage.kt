package org.omarchypad.shell

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import uniffi.opad_core.WmTilePlacement

@Composable
fun WindowStage(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val density = LocalDensity.current

    AnimatedContent(
        targetState = shell.activeWorkspaceIndex,
        transitionSpec = {
            val dir = if (targetState > initialState) 1 else -1
            if (motion.reduceMotion) {
                fadeIn(StockMotionCompose.fadeLayersIn(motion)) togetherWith
                    fadeOut(StockMotionCompose.fadeLayersOut(motion))
            } else {
                slideInHorizontally(
                    animationSpec = StockMotionCompose.workspaceSlide(motion),
                    initialOffsetX = { fullWidth -> dir * fullWidth },
                ) togetherWith slideOutHorizontally(
                    animationSpec = StockMotionCompose.workspaceSlide(motion),
                    targetOffsetX = { fullWidth -> -dir * fullWidth },
                )
            }
        },
        label = "workspace-slide",
        modifier = modifier.fillMaxSize(),
    ) { _ ->
        val visible = shell.placements
            .filter { !it.hidden && !it.minimized }
            .sortedBy { it.zIndex }

        Box(modifier = Modifier.fillMaxSize()) {
            for (placement in visible) {
                val borderColor = if (placement.focused) theme.accent else theme.muted.copy(alpha = 0.72f)
                val borderWidth = if (placement.focused) 2.dp else 1.dp
                val titlebarH = if (placement.floatingChrome) 30.dp else 0.dp
                val targetTopY = if (placement.floatingChrome) {
                    (placement.rect.y - 30.0).coerceAtLeast(0.0).dp
                } else {
                    placement.rect.y.dp
                }
                val targetTotalH = placement.rect.h.dp + titlebarH

                val animX by animateDpAsState(
                    targetValue = placement.rect.x.dp,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-x-${placement.id}",
                )
                val animY by animateDpAsState(
                    targetValue = targetTopY,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-y-${placement.id}",
                )
                val animW by animateDpAsState(
                    targetValue = placement.rect.w.dp,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-w-${placement.id}",
                )
                val animH by animateDpAsState(
                    targetValue = targetTotalH,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-h-${placement.id}",
                )

                Box(
                    modifier = Modifier
                        .zIndex(placement.zIndex.toFloat())
                        .offset(x = animX, y = animY)
                        .width(animW)
                        .height(animH)
                        .background(theme.bg.copy(alpha = if (placement.kind == "terminal") 0.86f else 0.96f))
                        .border(borderWidth, borderColor)
                        .testTag("tile-${placement.id}")
                        .then(
                            if (placement.kind == "terminal") Modifier
                            else Modifier.clickable { shell.focusTile(placement.id) },
                        ),
                ) {
                    Column(modifier = Modifier.fillMaxSize()) {
                        if (placement.floatingChrome) {
                            FloatingTitlebar(
                                placement = placement,
                                shell = shell,
                                theme = theme,
                                onDragDp = { dxDp, dyDp ->
                                    shell.moveFloating(placement.id, dxDp, dyDp)
                                },
                            )
                        }
                        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                            TileContent(placement = placement, shell = shell, theme = theme)
                        }
                    }

                    if (placement.floatingChrome) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .size(18.dp)
                                .pointerInput(placement.id) {
                                    detectDragGestures { change, dragAmount ->
                                        change.consume()
                                        val dw = with(density) { dragAmount.x.toDp().value }
                                        val dh = with(density) { dragAmount.y.toDp().value }
                                        shell.resizeFloating(placement.id, dw, dh)
                                    }
                                },
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FloatingTitlebar(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
    onDragDp: (Float, Float) -> Unit,
) {
    val density = LocalDensity.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
        modifier = Modifier
            .fillMaxWidth()
            .height(30.dp)
            .background(theme.surface)
            .padding(horizontal = 8.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .weight(1f)
                .combinedClickable(
                    onClick = { shell.focusTile(placement.id) },
                    onDoubleClick = {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.ToggleFullscreen)
                    },
                )
                .pointerInput(placement.id) {
                    detectDragGestures { change, dragAmount ->
                        change.consume()
                        val dx = with(density) { dragAmount.x.toDp().value }
                        val dy = with(density) { dragAmount.y.toDp().value }
                        onDragDp(dx, dy)
                    }
                },
        ) {
            NerdIcon(
                glyph = OPadGlyphs.tileGlyph(placement.kind),
                color = if (placement.focused) theme.accent else theme.fgMuted,
                typeface = shell.assets.nerdTypeface,
                boxSize = 18.dp,
                inkSize = 12.dp,
            )
            CenteredMonoText(
                text = placement.title,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                fontWeight = if (placement.focused) FontWeight.Bold else FontWeight.Normal,
            )
        }

        // Exact 1:1 iPad monochrome right-side titlebar controls (Minimize / Tile / Pop-out-Pin / Close)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            val iconColor = if (placement.focused) theme.fg.copy(alpha = 0.78f) else theme.fgMuted
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-min-${placement.id}")
                    .clickable {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.MinimizeFocused)
                    },
            ) {
                NerdIcon(glyph = OPadGlyphs.minus, color = iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-tile-${placement.id}")
                    .clickable {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.TogglePopout)
                    },
            ) {
                NerdIcon(glyph = OPadGlyphs.layoutTiling, color = iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-pin-${placement.id}")
                    .clickable {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.TogglePin)
                    },
            ) {
                NerdIcon(glyph = OPadGlyphs.layoutFloating, color = if (placement.pinned) theme.accent else iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-close-${placement.id}")
                    .clickable { shell.closeTile(placement.id) },
            ) {
                NerdIcon(glyph = OPadGlyphs.close, color = iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
        }
    }
}
