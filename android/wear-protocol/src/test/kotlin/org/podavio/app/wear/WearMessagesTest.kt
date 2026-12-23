package org.podavio.app.wear

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class WearMessagesTest {
    @Test
    fun librarySnapshotRoundTrips() {
        val snapshot =
            WearLibrarySnapshot(
                sentAt = 10,
                podcasts =
                    listOf(
                        WearPodcastSync(
                            feedUrl = "https://example.test/feed.xml",
                            title = "Un \"titre\"",
                            author = "Autrice",
                            imageUrl = "https://example.test/cover.jpg",
                            subscribed = true,
                            updatedAt = 4,
                        ),
                    ),
                episodes =
                    listOf(
                        WearEpisodeSync(
                            feedUrl = "https://example.test/feed.xml",
                            guid = "ep-1",
                            title = "Épisode",
                            audioUrl = "https://example.test/ep.mp3",
                            positionMs = 1500,
                            played = false,
                            downloadPath = "/tmp/ep.mp3",
                            updatedAt = 8,
                        ),
                    ),
            )
        assertEquals(snapshot, WearSyncCodec.decodeLibrary(WearSyncCodec.encodeLibrary(snapshot)))
    }

    @Test
    fun watchSnapshotRoundTrips() {
        val snapshot =
            WearWatchSnapshot(
                sentAt = 11,
                podcasts =
                    listOf(
                        WearPodcastSync("https://example.test/other.xml", "Autre"),
                    ),
                progress =
                    listOf(
                        WearProgressSync(
                            feedUrl = "https://example.test/feed.xml",
                            guid = "ep-1",
                            positionMs = 4000,
                            played = true,
                            updatedAt = 20,
                        ),
                    ),
            )
        assertEquals(snapshot, WearSyncCodec.decodeWatch(WearSyncCodec.encodeWatch(snapshot)))
    }

    @Test
    fun newerRemoteProgressWins() {
        val local = WearProgressSync("https://example.test/feed.xml", "ep-1", 1000, false, 5)
        val remote = WearProgressSync("https://example.test/feed.xml", "ep-1", 8000, true, 9)
        assertEquals(remote, mergeProgress(local, remote))
        assertEquals(local, mergeProgress(local, remote.copy(updatedAt = 5)))
        assertEquals(remote, mergeProgress(null, remote))
        assertTrue(newerProgress(5, 9))
    }

    @Test
    fun fileRequestRoundTrips() {
        val request = WearFileRequest("https://example.test/feed.xml", "ep-1")
        assertEquals(request, WearSyncCodec.decodeFileRequest(WearSyncCodec.encodeFileRequest(request)))
    }

    @Test
    fun rssParserReadsChannelAndEnclosure() {
        val xml =
            """
            <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
              <channel>
                <title>Le podcast</title>
                <itunes:author>Camille</itunes:author>
                <itunes:image href="https://example.test/cover.jpg"/>
                <item>
                  <title>Premier</title>
                  <guid>g-1</guid>
                  <enclosure url="https://example.test/1.mp3" type="audio/mpeg"/>
                </item>
                <item>
                  <title>Sans audio</title>
                  <guid>skip</guid>
                </item>
              </channel>
            </rss>
            """.trimIndent().encodeToByteArray()
        val feed = RssParser.parse(xml)
        assertEquals("Le podcast", feed.title)
        assertEquals("Camille", feed.author)
        assertEquals("https://example.test/cover.jpg", feed.imageUrl)
        assertEquals(1, feed.episodes.size)
        assertEquals("g-1", feed.episodes.single().guid)
        assertEquals("https://example.test/1.mp3", feed.episodes.single().audioUrl)
    }

    @Test
    fun brokenPayloadsAreRejected() {
        assertFailsWith<IllegalArgumentException> {
            WearSyncCodec.decodeLibrary("[]".encodeToByteArray())
        }
        assertFailsWith<Exception> {
            RssParser.parse("<rss></rss>".encodeToByteArray())
        }
    }

    @Test
    fun pathsStayOnThePodavioPrefix() {
        assertEquals("/podavio/library", WearPaths.LIBRARY)
        assertEquals("/podavio/watch", WearPaths.WATCH)
        assertEquals("/podavio/sync", WearPaths.SYNC_REQUEST)
        assertEquals("/podavio/file", WearPaths.FILE_REQUEST)
        assertEquals("podavio_phone", WearPaths.PHONE)
        assertEquals("podavio_watch", WearPaths.WATCH_CAP)
    }
}
