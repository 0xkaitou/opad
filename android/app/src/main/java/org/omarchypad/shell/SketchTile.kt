package org.omarchypad.shell

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

data class SketchStroke(
    val points: List<Offset>,
    val color: Color,
    val widthPx: Float,
    val alpha: Float = 1f,
)

enum class SketchTool(val label: String, val widthPx: Float, val alpha: Float) {
    PEN("Pen", 6f, 1f),
    MARKER("Marker", 16f, 0.45f),
    ERASER("Eraser", 28f, 1f),
}

@Composable
fun SketchTile(
    shell: ShellState,
    theme: LoadedTheme,
) {
    val strokes = remember { mutableStateListOf<SketchStroke>() }
    val redoStack = remember { mutableStateListOf<SketchStroke>() }
    var activePoints by remember { mutableStateOf<List<Offset>>(emptyList()) }
    var activeTool by remember { mutableStateOf(SketchTool.PEN) }
    var colorIdx by remember { mutableIntStateOf(0) }
    var strokeScale by remember { mutableFloatStateOf(1f) }

    val palette = listOf(
        theme.accent,
        theme.fg,
        theme.ok,
        theme.warn,
        theme.err,
        theme.ansiColor(5),
    )
    val chosenColor = if (activeTool == SketchTool.ERASER) theme.bg else palette[colorIdx % palette.size]

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg)
            .testTag("sketch-tile"),
    ) {
        // Drawing Canvas (touch & stylus)
        Canvas(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .testTag("sketch-canvas")
                .pointerInput(activeTool, colorIdx, strokeScale) {
                    detectDragGestures(
                        onDragStart = { start ->
                            redoStack.clear()
                            activePoints = listOf(start)
                        },
                        onDrag = { change, _ ->
                            change.consume()
                            activePoints = activePoints + change.position
                        },
                        onDragEnd = {
                            if (activePoints.isNotEmpty()) {
                                strokes.add(
                                    SketchStroke(
                                        points = activePoints,
                                        color = chosenColor,
                                        widthPx = activeTool.widthPx * strokeScale,
                                        alpha = activeTool.alpha,
                                    ),
                                )
                                activePoints = emptyList()
                            }
                        },
                        onDragCancel = {
                            activePoints = emptyList()
                        },
                    )
                },
        ) {
            // Subtle dot grid matching Omarchy Sketchpad
            val step = 32f
            val dotColor = theme.fg.copy(alpha = 0.08f)
            var y = step
            while (y < size.height) {
                var x = step
                while (x < size.width) {
                    drawCircle(color = dotColor, radius = 1.5f, center = Offset(x, y))
                    x += step
                }
                y += step
            }

            fun drawStroke(pts: List<Offset>, color: Color, width: Float, alpha: Float) {
                if (pts.isEmpty()) return
                if (pts.size == 1) {
                    drawCircle(color = color.copy(alpha = alpha), radius = width / 2f, center = pts[0])
                    return
                }
                val path = Path().apply {
                    moveTo(pts[0].x, pts[0].y)
                    for (i in 1 until pts.size) {
                        lineTo(pts[i].x, pts[i].y)
                    }
                }
                drawPath(
                    path = path,
                    color = color.copy(alpha = alpha),
                    style = Stroke(width = width, cap = StrokeCap.Round, join = StrokeJoin.Round),
                )
            }

            for (stroke in strokes) {
                drawStroke(stroke.points, stroke.color, stroke.widthPx, stroke.alpha)
            }
            if (activePoints.isNotEmpty()) {
                drawStroke(activePoints, chosenColor, activeTool.widthPx * strokeScale, activeTool.alpha)
            }
        }

        // Sharp Omarchy bottom toolbar matching Core/SketchToolbar.swift
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier
                .fillMaxWidth()
                .height(42.dp)
                .background(theme.surface)
                .border(1.dp, theme.fg.copy(alpha = 0.16f))
                .padding(horizontal = 10.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                for (tool in SketchTool.entries) {
                    val selected = activeTool == tool
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .height(28.dp)
                            .background(if (selected) theme.accent else theme.bg)
                            .border(1.dp, if (selected) theme.accent else theme.fg.copy(alpha = 0.2f))
                            .clickable { activeTool = tool }
                            .padding(horizontal = 10.dp),
                    ) {
                        Text(
                            text = tool.label,
                            color = if (selected) theme.bg else theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }

            // ANSI Color swatches
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                palette.forEachIndexed { idx, col ->
                    val selected = idx == colorIdx && activeTool != SketchTool.ERASER
                    Box(
                        modifier = Modifier
                            .size(20.dp)
                            .background(col)
                            .border(if (selected) 2.dp else 1.dp, if (selected) theme.fg else theme.bg)
                            .clickable {
                                colorIdx = idx
                                if (activeTool == SketchTool.ERASER) activeTool = SketchTool.PEN
                            },
                    )
                }
            }

            // Undo / Redo / Clear
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                SketchActionChip("Undo", shell, theme) {
                    if (strokes.isNotEmpty()) redoStack.add(strokes.removeAt(strokes.lastIndex))
                }
                SketchActionChip("Redo", shell, theme) {
                    if (redoStack.isNotEmpty()) strokes.add(redoStack.removeAt(redoStack.lastIndex))
                }
                SketchActionChip("Clear", shell, theme) {
                    strokes.clear()
                    redoStack.clear()
                    activePoints = emptyList()
                }
            }
        }
    }
}

@Composable
private fun SketchActionChip(
    label: String,
    shell: ShellState,
    theme: LoadedTheme,
    onClick: () -> Unit,
) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .height(28.dp)
            .background(theme.bg)
            .border(1.dp, theme.fg.copy(alpha = 0.2f))
            .clickable { onClick() }
            .padding(horizontal = 8.dp),
    ) {
        Text(
            text = label,
            color = theme.fg,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
        )
    }
}
