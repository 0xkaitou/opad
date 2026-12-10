package org.omarchypad.shell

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
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.time.temporal.WeekFields
import java.util.Locale

data class CalendarDayCell(
    val date: LocalDate,
    val dayOfMonth: Int,
    val inMonth: Boolean,
    val isToday: Boolean,
)

data class CalendarWeekRow(
    val isoWeek: Int,
    val days: List<CalendarDayCell>,
)

object CalendarGridModel {
    val weekdayHeaders = listOf("Mo", "Tu", "We", "Th", "Fr", "Sa", "Su")

    fun buildMonth(month: YearMonth, today: LocalDate = LocalDate.now()): List<CalendarWeekRow> {
        val firstOfMonth = month.atDay(1)
        // Monday = 1 .. Sunday = 7
        val leadOffset = firstOfMonth.dayOfWeek.value - DayOfWeek.MONDAY.value
        val gridStart = firstOfMonth.minusDays(leadOffset.toLong())
        val weekFields = WeekFields.ISO

        return (0 until 6).map { weekIdx ->
            val weekStart = gridStart.plusWeeks(weekIdx.toLong())
            val isoWeek = weekStart.get(weekFields.weekOfWeekBasedYear())
            val cells = (0 until 7).map { dayOffset ->
                val d = weekStart.plusDays(dayOffset.toLong())
                CalendarDayCell(
                    date = d,
                    dayOfMonth = d.dayOfMonth,
                    inMonth = d.year == month.year && d.month == month.month,
                    isToday = d == today,
                )
            }
            CalendarWeekRow(isoWeek = isoWeek, days = cells)
        }
    }

    fun yearProgress(today: LocalDate = LocalDate.now()): Float {
        val total = today.lengthOfYear().coerceAtLeast(1)
        return (today.dayOfYear.toFloat() / total.toFloat()).coerceIn(0f, 1f)
    }
}

/**
 * 1:1 port of iPad `App/CalendarPopup.swift`:
 * Sharp 0 dp Omarchy calendar popover anchored under the Waybar Clock with
 * hero date, year progress rail, prev/next month controls, ISO week numbers,
 * and today accent highlight.
 */
@Composable
fun CalendarPopup(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val today = remember { LocalDate.now() }
    var monthOffset by remember { mutableIntStateOf(0) }
    val shownMonth = remember(monthOffset, today) {
        YearMonth.from(today).plusMonths(monthOffset.toLong())
    }
    val weeks = remember(shownMonth, today) {
        CalendarGridModel.buildMonth(shownMonth, today)
    }
    val yearProgress = remember(today) { CalendarGridModel.yearProgress(today) }
    val isoWeekToday = remember(today) { today.get(WeekFields.ISO.weekOfWeekBasedYear()) }
    val heroDate = remember(today) {
        today.format(DateTimeFormatter.ofPattern("EEEE, d MMM", Locale.US))
    }
    val monthTitle = remember(shownMonth) {
        "${shownMonth.month.getDisplayName(TextStyle.FULL, Locale.US)} ${shownMonth.year}"
    }

    AnimatedVisibility(
        visible = true,
        enter = StockMotionCompose.barPanelEnter(motion),
        exit = StockMotionCompose.barPanelExit(motion),
        modifier = modifier.testTag("calendar-popup"),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .width(316.dp)
                .background(theme.bg)
                .border(2.dp, theme.accent)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {},
                )
                .padding(14.dp),
        ) {
            // Hero row: calendar glyph + date + week/day caption
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                NerdIcon(
                    glyph = "\uF073",
                    color = theme.fg,
                    typeface = shell.assets.nerdTypeface,
                    boxSize = 28.dp,
                    inkSize = 20.dp,
                )
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = heroDate,
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                    )
                    Text(
                        text = "WEEK $isoWeekToday · DAY ${today.dayOfYear} OF ${today.lengthOfYear()}",
                        color = theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 1.sp,
                        maxLines = 1,
                    )
                }
            }

            // Year progress bar (matching iPad CalendarPopup year rail)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(4.dp)
                        .background(theme.fg.copy(alpha = 0.14f)),
                ) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth(yearProgress)
                            .height(4.dp)
                            .background(theme.accent),
                    )
                }
                Text(
                    text = "${(yearProgress * 100f).toInt()}%",
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                )
            }

            // Hairline separator
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(1.dp)
                    .background(theme.fg.copy(alpha = 0.14f)),
            )

            // Month navigation header: < Month Year >
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(26.dp)
                        .background(theme.surface)
                        .border(1.dp, theme.fg.copy(alpha = 0.18f))
                        .testTag("calendar-prev-month")
                        .clickable { monthOffset -= 1 },
                ) {
                    Text(
                        text = "‹",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }

                Text(
                    text = monthTitle,
                    color = theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier
                        .testTag("calendar-month-title")
                        .clickable { monthOffset = 0 },
                )

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(26.dp)
                        .background(theme.surface)
                        .border(1.dp, theme.fg.copy(alpha = 0.18f))
                        .testTag("calendar-next-month")
                        .clickable { monthOffset += 1 },
                ) {
                    Text(
                        text = "›",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }

            // Weekday headers (W + Mo..Su)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = "W",
                    color = theme.fgMuted.copy(alpha = 0.65f),
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.width(28.dp),
                )
                for (day in CalendarGridModel.weekdayHeaders) {
                    Text(
                        text = day,
                        color = theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.weight(1f),
                    )
                }
            }

            // 6-row month grid
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                for (week in weeks) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = week.isoWeek.toString().padStart(2, '0'),
                            color = theme.fgMuted.copy(alpha = 0.55f),
                            fontFamily = shell.fontFamily,
                            fontSize = 10.sp,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.width(28.dp),
                        )
                        for (cell in week.days) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .height(26.dp)
                                    .then(
                                        if (cell.isToday) {
                                            Modifier
                                                .background(theme.accent)
                                                .testTag("calendar-today")
                                        } else {
                                            Modifier
                                        },
                                    ),
                            ) {
                                Text(
                                    text = cell.dayOfMonth.toString(),
                                    color = when {
                                        cell.isToday -> theme.bg
                                        cell.inMonth -> theme.fg
                                        else -> theme.fgMuted.copy(alpha = 0.36f)
                                    },
                                    fontFamily = shell.fontFamily,
                                    fontSize = 11.sp,
                                    fontWeight = if (cell.isToday) FontWeight.Bold else FontWeight.Normal,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }
                    }
                }
            }

            if (monthOffset != 0) {
                Row(
                    horizontalArrangement = Arrangement.End,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = "Today",
                        color = theme.accent,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.clickable { monthOffset = 0 },
                    )
                }
            }
        }
    }
}
