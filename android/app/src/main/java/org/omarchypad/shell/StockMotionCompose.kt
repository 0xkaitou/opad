package org.omarchypad.shell

import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.InfiniteRepeatableSpec
import androidx.compose.animation.core.KeyframesSpec
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.keyframes
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import uniffi.opad_core.MotionCurve
import uniffi.opad_core.MotionLeaf
import uniffi.opad_core.UiMotionSpec
import uniffi.opad_core.uiMotionSpec

/**
 * Single source of Omarchy 4.6 Compose animation specs, backed directly by Rust
 * `opad_core::motion::ui_motion_spec(reduce_motion)`.
 *
 * Mirrors `App/StockMotion.swift` verbatim. No other Kotlin file may hardcode
 * `tween(...)`, `CubicBezierEasing(...)`, or `keyframes(...)`.
 */
object StockMotionCompose {

    fun spec(animationsEnabled: Boolean): UiMotionSpec = uiMotionSpec(reduceMotion = !animationsEnabled)

    fun easing(curve: MotionCurve): Easing {
        if (curve.x1 == 0.0 && curve.y1 == 0.0 && curve.x2 == 1.0 && curve.y2 == 1.0) {
            return LinearEasing
        }
        return CubicBezierEasing(
            curve.x1.toFloat(),
            curve.y1.toFloat(),
            curve.x2.toFloat(),
            curve.y2.toFloat(),
        )
    }

    fun floatTween(leaf: MotionLeaf): FiniteAnimationSpec<Float> =
        tween(durationMillis = leaf.durationMs.toInt(), easing = easing(leaf.curve))

    fun dpTween(leaf: MotionLeaf): FiniteAnimationSpec<Dp> =
        tween(durationMillis = leaf.durationMs.toInt(), easing = easing(leaf.curve))

    fun intOffsetTween(leaf: MotionLeaf): FiniteAnimationSpec<IntOffset> =
        tween(durationMillis = leaf.durationMs.toInt(), easing = easing(leaf.curve))

    fun layersIn(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.layersIn)
    fun layersOut(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.layersOut)
    fun fadeLayersIn(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.fadeLayersIn)
    fun fadeLayersOut(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.fadeLayersOut)
    fun notificationIn(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.notificationIn)
    fun notificationOut(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.notificationOut)
    fun dockTuckOut(spec: UiMotionSpec): FiniteAnimationSpec<Dp> = dpTween(spec.dockTuckOut)
    fun dockTuckIn(spec: UiMotionSpec): FiniteAnimationSpec<Dp> = dpTween(spec.dockTuckIn)
    fun dockHover(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.dockHover)
    fun barPress(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.barPress)
    fun barPanelIn(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.barPanelIn)
    fun barPanelOut(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.barPanelOut)
    fun wallpaperCut(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.wallpaperCut)
    fun workspaceSlide(spec: UiMotionSpec): FiniteAnimationSpec<IntOffset> = intOffsetTween(spec.workspaceSlide)
    fun arrowIn(spec: UiMotionSpec): FiniteAnimationSpec<Float> = floatTween(spec.arrowIn)
    fun windows(spec: UiMotionSpec): FiniteAnimationSpec<Dp> = dpTween(spec.windows)

    fun onboardingBob(spec: UiMotionSpec): InfiniteRepeatableSpec<Float> = infiniteRepeatable(
        animation = tween(
            durationMillis = spec.onboardingBob.durationMs.toInt().coerceAtLeast(1),
            easing = easing(spec.onboardingBob.curve),
        ),
        repeatMode = RepeatMode.Reverse,
    )

    fun lockShake(spec: UiMotionSpec): KeyframesSpec<Float> {
        val total = spec.lockShake.sumOf { it.durationMs.toInt() }
        return keyframes {
            durationMillis = total
            var t = 0
            for (kf in spec.lockShake) {
                t += kf.durationMs.toInt()
                kf.offsetDp.toFloat() at t using LinearEasing
            }
        }
    }

    fun modalEnter(spec: UiMotionSpec): EnterTransition =
        fadeIn(animationSpec = fadeLayersIn(spec))

    fun modalExit(spec: UiMotionSpec): ExitTransition =
        fadeOut(animationSpec = fadeLayersOut(spec))

    fun barPanelEnter(spec: UiMotionSpec): EnterTransition =
        fadeIn(animationSpec = barPanelIn(spec)) +
            scaleIn(
                initialScale = spec.barPanelIn.scaleFrom.toFloat(),
                animationSpec = barPanelIn(spec),
            )

    fun barPanelExit(spec: UiMotionSpec): ExitTransition =
        fadeOut(animationSpec = barPanelOut(spec)) +
            scaleOut(
                targetScale = spec.barPanelOut.scaleTo.toFloat(),
                animationSpec = barPanelOut(spec),
            )

    fun notificationEnter(spec: UiMotionSpec, density: Density): EnterTransition {
        val dropPx = with(density) { spec.notificationIn.travelDp.dp.roundToPx() }
        return fadeIn(animationSpec = notificationIn(spec)) +
            slideInVertically(
                animationSpec = intOffsetTween(spec.notificationIn),
                initialOffsetY = { -dropPx },
            )
    }

    fun notificationExit(spec: UiMotionSpec, density: Density): ExitTransition {
        val risePx = with(density) { spec.notificationOut.travelDp.dp.roundToPx() }
        return fadeOut(animationSpec = notificationOut(spec)) +
            slideOutVertically(
                animationSpec = intOffsetTween(spec.notificationOut),
                targetOffsetY = { -risePx },
            )
    }

    fun arrowEnter(spec: UiMotionSpec, density: Density): EnterTransition {
        val risePx = with(density) { spec.arrowIn.travelDp.dp.roundToPx() }
        return fadeIn(animationSpec = arrowIn(spec)) +
            slideInVertically(
                animationSpec = intOffsetTween(spec.arrowIn),
                initialOffsetY = { risePx },
            )
    }

    fun arrowExit(spec: UiMotionSpec): ExitTransition =
        fadeOut(animationSpec = fadeLayersOut(spec))
}

@Composable
fun rememberStockMotion(animationsEnabled: Boolean): UiMotionSpec =
    remember(animationsEnabled) { StockMotionCompose.spec(animationsEnabled) }
