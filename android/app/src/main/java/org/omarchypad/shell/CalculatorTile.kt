package org.omarchypad.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.math.BigDecimal
import java.math.MathContext
import kotlin.math.floor

/**
 * Pure Omarchy calculator state machine matching `Core/CalculatorState.swift`.
 */
object CalculatorEngine {
    fun evaluate(expression: String): String {
        val clean = expression.replace("×", "*").replace("÷", "/").replace("−", "-").trim()
        if (clean.isEmpty()) return "0"
        return runCatching {
            val value = Parser(clean).parseExpression()
            formatNumber(value)
        }.getOrElse { "Error" }
    }

    fun formatNumber(v: Double): String {
        if (v.isNaN() || v.isInfinite()) return "Error"
        if (floor(v) == v && kotlin.math.abs(v) < 1e14) {
            return v.toLong().toString()
        }
        return BigDecimal(v, MathContext(10)).stripTrailingZeros().toPlainString()
    }

    private class Parser(private val src: String) {
        private var pos = 0

        private fun skipWs() {
            while (pos < src.length && src[pos].isWhitespace()) pos++
        }

        fun parseExpression(): Double {
            var x = parseTerm()
            while (true) {
                skipWs()
                x = when {
                    match('+') -> x + parseTerm()
                    match('-') -> x - parseTerm()
                    else -> return x
                }
            }
        }

        private fun parseTerm(): Double {
            var x = parseFactor()
            while (true) {
                skipWs()
                x = when {
                    match('*') -> x * parseFactor()
                    match('/') -> {
                        val d = parseFactor()
                        if (d == 0.0) throw ArithmeticException("div0")
                        x / d
                    }
                    match('%') -> x * 0.01
                    else -> return x
                }
            }
        }

        private fun parseFactor(): Double {
            skipWs()
            if (match('+') ) return parseFactor()
            if (match('-')) return -parseFactor()
            if (match('(')) {
                val x = parseExpression()
                skipWs()
                match(')')
                return x
            }
            val start = pos
            while (pos < src.length && (src[pos].isDigit() || src[pos] == '.')) pos++
            if (start == pos) throw IllegalArgumentException("Expected number")
            return src.substring(start, pos).toDouble()
        }

        private fun match(ch: Char): Boolean {
            skipWs()
            if (pos < src.length && src[pos] == ch) {
                pos++
                return true
            }
            return false
        }
    }
}

@Composable
fun CalculatorTile(
    shell: ShellState,
    theme: LoadedTheme,
) {
    var expression by remember { mutableStateOf("") }
    var display by remember { mutableStateOf("0") }
    var lastExpr by remember { mutableStateOf("") }

    fun tapKey(key: String) {
        when (key) {
            "C" -> {
                expression = ""
                display = "0"
                lastExpr = ""
            }
            "⌫" -> {
                if (expression.isNotEmpty()) {
                    expression = expression.dropLast(1)
                    display = expression.ifEmpty { "0" }
                }
            }
            "=" -> {
                if (expression.isNotEmpty()) {
                    lastExpr = expression
                    val result = CalculatorEngine.evaluate(expression)
                    display = result
                    expression = if (result == "Error") "" else result
                }
            }
            "COPY" -> {
                shell.copyTextToClipboard(display, source = "Calculator")
            }
            else -> {
                expression += key
                display = expression
            }
        }
    }

    val rows = listOf(
        listOf("C", "⌫", "%", "÷"),
        listOf("7", "8", "9", "×"),
        listOf("4", "5", "6", "−"),
        listOf("1", "2", "3", "+"),
        listOf("0", ".", "COPY", "="),
    )

    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg)
            .testTag("calculator-tile")
            .padding(12.dp),
    ) {
        // Readout box (sharp 0 dp Omarchy)
        Column(
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.Bottom,
            modifier = Modifier
                .fillMaxWidth()
                .height(86.dp)
                .background(theme.surface)
                .border(1.dp, theme.fg.copy(alpha = 0.2f))
                .padding(horizontal = 14.dp, vertical = 10.dp),
        ) {
            Text(
                text = lastExpr.ifEmpty { "Calculator" },
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = display,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 28.sp,
                fontWeight = FontWeight.Bold,
                textAlign = TextAlign.End,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.testTag("calc-display"),
            )
        }

        // Sharp Omarchy 5x4 keypad
        for (row in rows) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
            ) {
                for (key in row) {
                    val isAccent = key == "="
                    val isOp = key in setOf("÷", "×", "−", "+", "%", "C", "⌫")
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxSize()
                            .background(
                                when {
                                    isAccent -> theme.accent
                                    isOp -> theme.surface
                                    else -> theme.bg
                                },
                            )
                            .border(
                                1.dp,
                                if (isAccent) theme.accent else theme.fg.copy(alpha = 0.22f),
                            )
                            .testTag("calc-key-$key")
                            .clickable { tapKey(key) },
                    ) {
                        Text(
                            text = key,
                            color = when {
                                isAccent -> theme.bg
                                isOp -> theme.accent
                                else -> theme.fg
                            },
                            fontFamily = shell.fontFamily,
                            fontSize = if (key == "COPY") 11.sp else 16.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }
        }
    }
}
