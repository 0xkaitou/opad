package org.omarchypad.shell

import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Exact 1:1 port of iPad `DockTerminalArrow` (`App/DockTerminalArrow.swift:1-116`,
 * `Core/TerminalOnboarding.swift`):
 * Accent callout ("Get Started" / "Click here or press ⌥ + Return") + straight mitered
 * downward arrow pointing directly at the Terminal slot on the Dock.
 * Rises `14 dp` over `420 ms` (`StockMotionCompose.arrowIn`) and bobs `4 dp` over `900 ms`
 * (`StockMotionCompose.onboardingBob`); zero bob under Reduce Motion.
 */
@Composable
fun DockTerminalArrow(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val bobDp = if (motion.reduceMotion) {
        0f
    } else {
        val inf = rememberInfiniteTransition(label = "dock-arrow-bob")
        val v by inf.animateFloat(
            initialValue = 0f,
            targetValue = motion.onboardingBob.travelDp.toFloat(),
            animationSpec = StockMotionCompose.onboardingBob(motion),
            label = "bob",
        )
        v
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .offset(y = bobDp.dp)
            .testTag("dock-terminal-arrow"),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(3.dp),
            modifier = Modifier
                .background(theme.bg.copy(alpha = 0.92f))
                .border(1.dp, theme.accent)
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            Text(
                text = "Get Started",
                color = theme.accent,
                fontFamily = shell.fontFamily,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
            )
            Text(
                text = "Click here or press ${shell.leaderMode.glyph} + Return",
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                maxLines = 1,
            )
        }

        Canvas(modifier = Modifier.size(width = 18.dp, height = 28.dp)) {
            val midX = size.width / 2f
            val head = 7.dp.toPx()
            val stroke = Stroke(
                width = 2.5.dp.toPx(),
                cap = StrokeCap.Square,
                join = StrokeJoin.Miter,
            )
            val p = androidx.compose.ui.graphics.Path().apply {
                moveTo(midX, 0f)
                lineTo(midX, size.height)
                moveTo(midX - head, size.height - head)
                lineTo(midX, size.height)
                lineTo(midX + head, size.height - head)
            }
            drawPath(path = p, color = theme.accent, style = stroke)
        }
    }
}
