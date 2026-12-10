package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

class CalendarGridModelTest {
    @Test
    fun buildMonthProducesSixIsoWeeksWithTodayMarked() {
        val today = LocalDate.of(2026, 12, 10)
        val weeks = CalendarGridModel.buildMonth(YearMonth.of(2026, 12), today)
        assertEquals(6, weeks.size)
        assertTrue(weeks.all { it.days.size == 7 })
        val allDays = weeks.flatMap { it.days }
        val todayCells = allDays.filter { it.isToday }
        assertEquals(1, todayCells.size)
        assertEquals(today, todayCells.first().date)
        assertTrue(todayCells.first().inMonth)
        // Dec 10, 2026 is ISO week 50
        assertTrue(weeks.any { it.isoWeek == 50 })
    }

    @Test
    fun yearProgressIsBoundedAndMonotonic() {
        val jan1 = CalendarGridModel.yearProgress(LocalDate.of(2026, 1, 1))
        val dec31 = CalendarGridModel.yearProgress(LocalDate.of(2026, 12, 31))
        assertTrue(jan1 in 0.0f..0.02f)
        assertEquals(1.0f, dec31, 0.001f)
    }
}
