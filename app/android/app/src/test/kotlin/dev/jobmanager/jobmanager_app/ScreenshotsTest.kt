package dev.jobmanager.jobmanager_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ScreenshotsTest {
    @Test
    fun ordinaryScreenshotsStayWhole() = assertEquals(listOf(0 to 2000), Screenshots.pieces(1080, 2000))

    @Test
    fun longOnesAreCutWithoutGaps() {
        val cuts = Screenshots.pieces(1080, 9000)
        assertEquals(0, cuts.first().first)
        assertEquals(9000, cuts.last().let { it.first + it.second })
        for ((a, b) in cuts.zipWithNext()) assertTrue(b.first < a.first + a.second)
    }
}
