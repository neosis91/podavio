package org.podavio.app

import org.junit.Assert.assertEquals
import org.junit.Test

class DecodePaceTest {
    @Test
    fun playingStaysQuiet() {
        assertEquals(
            DecodePace.QUIET,
            wantedDecodePace(
                downloading = false,
                playing = true,
                waiting = true,
                heat = AnalysisHeat.COOL,
            ),
        )
    }

    @Test
    fun aDownloadKeepsNormalPriorityWhilePlaying() {
        assertEquals(
            DecodePace.NORMAL,
            wantedDecodePace(
                downloading = true,
                playing = true,
                waiting = false,
                heat = AnalysisHeat.COOL,
            ),
        )
        assertEquals(
            DecodePace.NORMAL,
            wantedDecodePace(
                downloading = true,
                playing = false,
                waiting = false,
                heat = AnalysisHeat.COOL,
            ),
        )
    }

    @Test
    fun idleAnalysisStaysOffTheFastCores() {
        assertEquals(
            DecodePace.QUIET,
            wantedDecodePace(
                downloading = false,
                playing = false,
                waiting = false,
                heat = AnalysisHeat.COOL,
            ),
        )
    }

    @Test
    fun theAnalysisScreenUsesTheFastCoresWhileCool() {
        assertEquals(
            DecodePace.FAST,
            wantedDecodePace(
                downloading = false,
                playing = false,
                waiting = true,
                heat = AnalysisHeat.COOL,
            ),
        )
    }

    @Test
    fun warmthAndHeatDropToQuiet() {
        assertEquals(
            DecodePace.QUIET,
            wantedDecodePace(
                downloading = false,
                playing = false,
                waiting = true,
                heat = AnalysisHeat.WARM,
            ),
        )
        assertEquals(
            DecodePace.QUIET,
            wantedDecodePace(
                downloading = true,
                playing = false,
                waiting = true,
                heat = AnalysisHeat.HOT,
            ),
        )
    }

    @Test
    fun thermalStatusMapsOntoTheThreeLevels() {
        assertEquals(AnalysisHeat.COOL, heatOf(0))
        assertEquals(AnalysisHeat.COOL, heatOf(1))
        assertEquals(AnalysisHeat.WARM, heatOf(2))
        assertEquals(AnalysisHeat.HOT, heatOf(3))
        assertEquals(AnalysisHeat.HOT, heatOf(6))
        assertEquals("cool", heatName(AnalysisHeat.COOL))
        assertEquals("warm", heatName(AnalysisHeat.WARM))
        assertEquals("hot", heatName(AnalysisHeat.HOT))
    }
}
