package org.omarchypad.shell

import android.graphics.Bitmap
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import kotlin.math.abs

/**
 * Exact Omarchy 4.6 `-0.18` slanted diagonal curtain-cut clip shape (`Core/WallpaperTransition.swift:19-33`,
 * `Background.qml:595-612`): incoming wallpaper opens symmetrically outward from a `-0.18` slanted centre line.
 */
class OmarchySlantedCutShape(
    private val progress: Float,
    private val slope: Float = -0.18f,
) : Shape {
    override fun createOutline(
        size: Size,
        layoutDirection: LayoutDirection,
        density: Density,
    ): Outline {
        val clamped = progress.coerceIn(0f, 1f)
        val w = size.width.coerceAtLeast(0f)
        val h = size.height.coerceAtLeast(0f)
        val edgeOverrun = 4f
        val centerTop = w / 2f - slope * h / 2f
        val centerBottom = w / 2f + slope * h / 2f
        val reach = w / 2f + abs(slope) * h / 2f + edgeOverrun
        val spread = reach * clamped
        val path = Path().apply {
            moveTo(centerTop - spread, 0f)
            lineTo(centerTop + spread, 0f)
            lineTo(centerBottom + spread, h)
            lineTo(centerBottom - spread, h)
            close()
        }
        return Outline.Generic(path)
    }
}

@Composable
fun WallpaperBackdrop(
    currentTheme: LoadedTheme,
    currentWallpaper: Bitmap?,
    previousTheme: LoadedTheme?,
    previousWallpaper: Bitmap?,
    transitionEpoch: Int,
    animationsEnabled: Boolean = true,
    overrideProgress: Float? = null,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(animationsEnabled)
    val progress = remember { Animatable(1f) }

    LaunchedEffect(transitionEpoch, animationsEnabled, overrideProgress) {
        if (overrideProgress != null) {
            progress.snapTo(overrideProgress.coerceIn(0f, 1f))
            return@LaunchedEffect
        }
        if (transitionEpoch > 0 && previousTheme != null && !motion.reduceMotion) {
            progress.snapTo(0f)
            progress.animateTo(
                targetValue = 1f,
                animationSpec = StockMotionCompose.wallpaperCut(motion),
            )
        } else {
            progress.snapTo(1f)
        }
    }

    val effectiveProgress = overrideProgress?.coerceIn(0f, 1f) ?: progress.value

    Box(modifier = modifier.fillMaxSize()) {
        if (previousTheme != null && effectiveProgress < 0.999f) {
            WallpaperLayer(theme = previousTheme, bitmap = previousWallpaper)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clip(
                        OmarchySlantedCutShape(
                            progress = effectiveProgress,
                            slope = motion.wallpaperSlantSlope.toFloat(),
                        ),
                    ),
            ) {
                WallpaperLayer(theme = currentTheme, bitmap = currentWallpaper)
            }
        } else {
            WallpaperLayer(theme = currentTheme, bitmap = currentWallpaper)
        }
    }
}

@Composable
private fun WallpaperLayer(theme: LoadedTheme, bitmap: Bitmap?) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg),
    ) {
        if (bitmap != null) {
            Image(
                bitmap = bitmap.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        }
    }
}
