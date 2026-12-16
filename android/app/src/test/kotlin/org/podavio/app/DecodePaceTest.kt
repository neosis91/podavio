package org.podavio.app

import org.junit.Assert.assertEquals
import org.junit.Test

class DecodePaceTest {
    @Test
    fun playingStaysQuiet() {
        assertEquals(
            DecodePace.QUIET,
            wantedDecodePace(downloading = false, playing = true),
        )
    }

    @Test
    fun aDownloadKeepsNormalPriorityWhilePlaying() {
        assertEquals(
            DecodePace.NORMAL,
            wantedDecodePace(downloading = true, playing = true),
        )
        assertEquals(
            DecodePace.NORMAL,
            wantedDecodePace(downloading = true, playing = false),
        )
    }

    @Test
    fun idleAnalysisUsesTheFastCores() {
        assertEquals(
            DecodePace.FAST,
            wantedDecodePace(downloading = false, playing = false),
        )
    }
}
