package org.omarchypad.shell

import android.view.inputmethod.InputMethodManager
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Pure modifier transformation for sticky CTRL / OPT on software keyboard input
 * (matching `App/QuickKeys.swift` CSI modifier encoding).
 */
object QuickKeysEncoder {
    fun encodeKey(label: String, ctrl: Boolean, opt: Boolean): ByteArray {
        val dirFinal = when (label) {
            "↑" -> "A"
            "↓" -> "B"
            "→" -> "C"
            "←" -> "D"
            else -> null
        }
        if (dirFinal != null) {
            val mod = 1 + (if (ctrl) 4 else 0) + (if (opt) 2 else 0)
            val seq = if (mod == 1) "\u001b[$dirFinal" else "\u001b[1;$mod$dirFinal"
            return seq.toByteArray(Charsets.UTF_8)
        }
        val code: Byte = when (label) {
            "ESC" -> 0x1B
            "TAB" -> 0x09
            "CTRL+C" -> 0x03
            "/" -> '/'.code.toByte()
            "-" -> '-'.code.toByte()
            "|" -> '|'.code.toByte()
            else -> return label.toByteArray(Charsets.UTF_8)
        }
        return if (opt) byteArrayOf(0x1B, code) else byteArrayOf(code)
    }

    fun applyStickyModifiers(bytes: ByteArray, ctrl: Boolean, opt: Boolean): ByteArray {
        if (!ctrl && !opt) return bytes
        if (bytes.size == 1) {
            val ch = bytes[0].toInt() and 0xFF
            val modified = if (ctrl && ch in 64..127) (ch and 0x1F).toByte() else bytes[0]
            return if (opt) byteArrayOf(0x1B, modified) else byteArrayOf(modified)
        }
        return if (opt) byteArrayOf(0x1B) + bytes else bytes
    }
}

/**
 * Sharp 0 dp Omarchy touch accessory bar (`App/QuickKeys.swift`) sitting flush above the Fold IME
 * when a Terminal tile is focused.
 */
@Composable
fun QuickKeysBar(
    shell: ShellState,
    theme: LoadedTheme,
    visible: Boolean,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val context = LocalContext.current
    val view = LocalView.current

    AnimatedVisibility(
        visible = visible,
        enter = StockMotionCompose.barPanelEnter(motion),
        exit = StockMotionCompose.barPanelExit(motion),
        modifier = modifier
            .fillMaxWidth()
            .imePadding()
            .testTag("quickkeys-bar"),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceEvenly,
            modifier = Modifier
                .fillMaxWidth()
                .height(38.dp)
                .background(theme.surface)
                .border(1.dp, theme.accent.copy(alpha = 0.55f))
                .padding(horizontal = 4.dp),
        ) {
            fun sendQuick(label: String) {
                val bytes = QuickKeysEncoder.encodeKey(label, shell.stickyCtrl, shell.stickyOpt)
                shell.sendBytesToFocusedTerminal(bytes)
                shell.clearStickyQuickModifiers()
            }

            QuickKeyButton("ESC", active = false, shell = shell, theme = theme, tag = "qk-esc") { sendQuick("ESC") }
            QuickKeyButton("TAB", active = false, shell = shell, theme = theme, tag = "qk-tab") { sendQuick("TAB") }
            QuickKeyButton("CTRL", active = shell.stickyCtrl, shell = shell, theme = theme, tag = "qk-ctrl") {
                shell.stickyCtrl = !shell.stickyCtrl
            }
            QuickKeyButton("OPT", active = shell.stickyOpt, shell = shell, theme = theme, tag = "qk-opt") {
                shell.stickyOpt = !shell.stickyOpt
            }
            QuickKeyButton("←", active = false, shell = shell, theme = theme, tag = "qk-left") { sendQuick("←") }
            QuickKeyButton("↓", active = false, shell = shell, theme = theme, tag = "qk-down") { sendQuick("↓") }
            QuickKeyButton("↑", active = false, shell = shell, theme = theme, tag = "qk-up") { sendQuick("↑") }
            QuickKeyButton("→", active = false, shell = shell, theme = theme, tag = "qk-right") { sendQuick("→") }
            QuickKeyButton("/", active = false, shell = shell, theme = theme, tag = "qk-slash") { sendQuick("/") }
            QuickKeyButton("|", active = false, shell = shell, theme = theme, tag = "qk-pipe") { sendQuick("|") }
            QuickKeyButton("^C", active = false, shell = shell, theme = theme, tag = "qk-ctrlc") {
                shell.sendBytesToFocusedTerminal(byteArrayOf(0x03))
                shell.clearStickyQuickModifiers()
            }
            QuickKeyButton("⌨", active = false, shell = shell, theme = theme, tag = "qk-ime") {
                val imm = context.getSystemService(InputMethodManager::class.java)
                imm?.hideSoftInputFromWindow(view.windowToken, 0)
            }
        }
    }
}

@Composable
private fun QuickKeyButton(
    label: String,
    active: Boolean,
    shell: ShellState,
    theme: LoadedTheme,
    tag: String,
    onClick: () -> Unit,
) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .height(30.dp)
            .width(if (label.length >= 3) 48.dp else 36.dp)
            .background(if (active) theme.accent else theme.bg.copy(alpha = 0.72f))
            .border(1.dp, if (active) theme.accent else theme.fg.copy(alpha = 0.16f))
            .testTag(tag)
            .clickable { onClick() },
    ) {
        Text(
            text = label,
            color = if (active) theme.bg else theme.fg,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
        )
    }
}
