package org.podavio.app

import android.Manifest
import android.content.Context
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.test.swipeUp
import androidx.test.core.app.ActivityScenario
import androidx.test.espresso.Espresso
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import java.io.File
import java.io.FileOutputStream
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.podavio.app.wear.WearEpisodeSync
import org.podavio.app.wear.WearPodcastSync

@RunWith(AndroidJUnit4::class)
class WearE2eTest {
    @get:Rule(order = 0)
    val permissions: GrantPermissionRule =
        GrantPermissionRule.grant(Manifest.permission.POST_NOTIFICATIONS)

    @get:Rule(order = 1)
    val compose = createEmptyComposeRule()

    private val context: Context
        get() = InstrumentationRegistry.getInstrumentation().targetContext

    private var scenario: ActivityScenario<MainActivity>? = null

    @Before
    fun setUp() {
        WearStore.init(context)
        WearStore.db.clearLibrary()
        WearStore.bump()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            PlaybackService.instance?.clearPlayback()
        }
    }

    @After
    fun tearDown() {
        scenario?.close()
        scenario = null
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            PlaybackService.instance?.clearPlayback()
        }
        WearStore.db.clearLibrary()
        WearStore.bump()
    }

    @Test
    fun homeShowsPodavioBrandWhenLibraryIsEmpty() {
        launchApp()
        compose.onNodeWithContentDescription("Podavio").assertIsDisplayed()
        compose.onNodeWithText(text(R.string.nothing_playing)).assertIsDisplayed()
        compose.onNodeWithText(text(R.string.unread)).assertIsDisplayed()
    }

    @Test
    fun coversAppearOnHomeSubscriptionsListsAndPlayer() {
        val seeded = seedLibrary(downloaded = true, resume = true)
        checkNotNull(WearStore.db.continueEpisode()) { "resume episode missing" }
        launchApp()
        compose.onNodeWithText(text(R.string.continue_listening)).assertIsDisplayed()
        assertCover()

        tap(text(R.string.subscriptions))
        compose.onNodeWithText(seeded.podcastTitle).assertIsDisplayed()
        assertCover()
        pressBack()
        assertHome()

        tap(text(R.string.unread))
        compose.onNodeWithText(seeded.episodeTitle).assertIsDisplayed()
        assertCover()
        compose.onNodeWithText(seeded.episodeTitle).performClick()
        waitUntil(8_000) { PlaybackService.playback.value.episodeId == seeded.episodeId }
        assertCover()
        compose.onNodeWithText(seeded.podcastTitle).assertIsDisplayed()
    }

    @Test
    fun systemBackReturnsFromUnreadDownloadsSubscriptionsAndEpisodes() {
        val seeded = seedLibrary()
        launchApp()

        tap(text(R.string.unread))
        compose.onNodeWithText(seeded.episodeTitle).assertIsDisplayed()
        pressBack()
        assertHome()

        tap(text(R.string.downloads))
        compose.onNodeWithText(text(R.string.empty)).assertIsDisplayed()
        pressBack()
        assertHome()

        tap(text(R.string.subscriptions))
        compose.onNodeWithText(seeded.podcastTitle).assertIsDisplayed()
        compose.onNodeWithText(seeded.podcastTitle).performClick()
        compose.onNodeWithText(seeded.episodeTitle).assertIsDisplayed()
        pressBack()
        compose.onNodeWithText(seeded.podcastTitle).assertIsDisplayed()
        pressBack()
        assertHome()
    }

    @Test
    fun systemBackFromPlayerReturnsToThePreviousScreen() {
        val seeded = seedLibrary(downloaded = true)
        launchApp()

        tap(text(R.string.unread))
        compose.onNodeWithText(seeded.episodeTitle).performClick()
        waitUntil(8_000) { PlaybackService.playback.value.episodeId == seeded.episodeId }
        compose.onNodeWithText(text(R.string.pause)).assertIsDisplayed()
        pressBack()
        compose.onNodeWithText(text(R.string.unread)).assertIsDisplayed()
        compose.onNodeWithText(seeded.episodeTitle).assertIsDisplayed()
        pressBack()
        compose.onNodeWithText(text(R.string.now_playing)).assertIsDisplayed()

        tap(text(R.string.now_playing))
        compose.onNodeWithText(text(R.string.pause)).assertIsDisplayed()
        pressBack()
        compose.onNodeWithText(text(R.string.now_playing)).assertIsDisplayed()
    }

    @Test
    fun swipeBackReturnsToThePreviousScreen() {
        val seeded = seedLibrary(downloaded = true)
        launchApp()

        tap(text(R.string.unread))
        compose.onNodeWithText(seeded.episodeTitle).assertIsDisplayed()
        swipeBack()
        assertHome()

        tap(text(R.string.unread))
        compose.onNodeWithText(seeded.episodeTitle).performClick()
        waitUntil(8_000) { PlaybackService.playback.value.episodeId == seeded.episodeId }
        compose.onNodeWithText(text(R.string.pause)).assertIsDisplayed()
        swipeBack()
        compose.onNodeWithText(text(R.string.unread)).assertIsDisplayed()
        swipeBack()
        compose.onNodeWithText(text(R.string.now_playing)).assertIsDisplayed()
    }

    @Test
    fun playerSkipBackMovesThePlayheadEarlier() {
        val seeded = seedLibrary(downloaded = true, positionMs = 20_000)
        launchApp()

        tap(text(R.string.continue_listening))
        waitUntil(8_000) {
            PlaybackService.playback.value.playing &&
                PlaybackService.playback.value.positionMs >= 15_000
        }
        tap(text(R.string.skip_back))
        waitUntil(5_000) { PlaybackService.playback.value.positionMs in 1_000..10_000 }
        compose.onNodeWithText(text(R.string.skip_forward)).assertIsDisplayed()
    }

    private fun launchApp() {
        scenario = ActivityScenario.launch(MainActivity::class.java)
        compose.waitForIdle()
        waitUntil(5_000) { PlaybackService.instance != null }
        waitUntil(5_000) {
            compose.onAllNodes(hasText(text(R.string.unread)) or hasText(text(R.string.now_playing)))
                .fetchSemanticsNodes()
                .isNotEmpty()
        }
    }

    private fun assertCover() {
        waitUntil(5_000) {
            compose.onAllNodesWithTag("wear-cover", useUnmergedTree = true)
                .fetchSemanticsNodes()
                .isNotEmpty()
        }
    }

    private fun assertHome() {
        waitUntil(5_000) {
            compose.onAllNodes(hasText(text(R.string.unread))).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText(text(R.string.unread)).assertIsDisplayed()
    }

    private fun tap(label: String) {
        scrollUntilVisible(label)
        compose.onNodeWithText(label).performClick()
        compose.waitForIdle()
    }

    private fun scrollUntilVisible(label: String) {
        repeat(8) {
            val nodes = compose.onAllNodes(hasText(label)).fetchSemanticsNodes()
            if (nodes.isNotEmpty()) {
                runCatching { compose.onNodeWithText(label).performScrollTo() }
                if (compose.onAllNodes(hasText(label)).fetchSemanticsNodes().isNotEmpty()) return
            }
            compose.onRoot().performTouchInput { swipeUp() }
            compose.waitForIdle()
        }
        compose.onNodeWithText(label).assertIsDisplayed()
    }

    private fun pressBack() {
        Espresso.pressBackUnconditionally()
        compose.waitForIdle()
    }

    private fun swipeBack() {
        compose.onRoot().performTouchInput {
            swipe(
                start = Offset(2f, centerY),
                end = Offset(width * 0.95f, centerY),
                durationMillis = 700,
            )
        }
        compose.waitForIdle()
    }

    private fun text(id: Int): String = context.getString(id)

    private fun seedLibrary(
        downloaded: Boolean = false,
        resume: Boolean = false,
        positionMs: Long = if (resume) 20_000 else 0,
    ): SeededLibrary {
        val imageUrl = "android.resource://${context.packageName}/${R.drawable.ic_podavio_wave}"
        val now = System.currentTimeMillis()
        val podcastId =
            WearStore.db.upsertPodcast(
                WearPodcastSync(
                    feedUrl = FEED,
                    title = PODCAST,
                    author = "NPR",
                    imageUrl = imageUrl,
                    subscribed = true,
                    updatedAt = now,
                ),
            )
        WearStore.db.upsertEpisode(
            podcastId,
            WearEpisodeSync(
                feedUrl = FEED,
                guid = GUID,
                title = EPISODE,
                audioUrl = "https://example.com/episode.wav",
                positionMs = positionMs,
                played = false,
                updatedAt = now,
            ),
        )
        val episode = WearStore.db.episodeByKey(FEED, GUID) ?: error("episode")
        if (downloaded) {
            val file = File(context.filesDir, "e2e-episode.wav")
            writeSilentWav(file, seconds = 30)
            WearStore.db.saveDownload(episode.id, file.absolutePath)
        }
        WearStore.bump()
        return SeededLibrary(podcastId, episode.id, PODCAST, EPISODE)
    }

    private fun waitUntil(timeoutMs: Long, condition: () -> Boolean) {
        val start = System.currentTimeMillis()
        while (System.currentTimeMillis() - start < timeoutMs) {
            if (condition()) return
            Thread.sleep(50)
        }
        check(condition()) { "condition not met after ${timeoutMs}ms" }
    }

    private data class SeededLibrary(
        val podcastId: Long,
        val episodeId: Long,
        val podcastTitle: String,
        val episodeTitle: String,
    )

    companion object {
        private const val FEED = "https://example.com/e2e.xml"
        private const val PODCAST = "E2E Show"
        private const val EPISODE = "E2E Episode"
        private const val GUID = "e2e-episode"

        private fun writeSilentWav(file: File, seconds: Int, sampleRate: Int = 8_000) {
            val samples = seconds * sampleRate
            val dataSize = samples * 2
            FileOutputStream(file).use { out ->
                fun writeInt(value: Int) {
                    out.write(value and 0xff)
                    out.write(value shr 8 and 0xff)
                    out.write(value shr 16 and 0xff)
                    out.write(value shr 24 and 0xff)
                }
                fun writeShort(value: Int) {
                    out.write(value and 0xff)
                    out.write(value shr 8 and 0xff)
                }
                out.write("RIFF".toByteArray())
                writeInt(36 + dataSize)
                out.write("WAVE".toByteArray())
                out.write("fmt ".toByteArray())
                writeInt(16)
                writeShort(1)
                writeShort(1)
                writeInt(sampleRate)
                writeInt(sampleRate * 2)
                writeShort(2)
                writeShort(16)
                out.write("data".toByteArray())
                writeInt(dataSize)
                out.write(ByteArray(dataSize))
            }
        }
    }
}
