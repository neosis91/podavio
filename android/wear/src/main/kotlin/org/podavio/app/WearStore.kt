package org.podavio.app

import android.content.Context
import java.io.File
import java.security.MessageDigest
import kotlinx.coroutines.flow.MutableStateFlow
import okhttp3.OkHttpClient
import okhttp3.Request
import org.podavio.app.wear.RssParser
import org.podavio.app.wear.WearEpisodeSync
import org.podavio.app.wear.WearPodcastSync

object WearStore {
    lateinit var db: WearDatabase
        private set

    val revision = MutableStateFlow(0)
    val http = OkHttpClient()

    fun init(context: Context) {
        if (::db.isInitialized) return
        db = WearDatabase(context.applicationContext)
    }

    fun bump() {
        revision.value = revision.value + 1
    }

    fun subscribe(feedUrl: String): WearPodcast {
        val xml = fetch(feedUrl)
        val feed = RssParser.parse(xml)
        val now = System.currentTimeMillis()
        val podcastId =
            db.upsertPodcast(
                WearPodcastSync(
                    feedUrl = feedUrl,
                    title = feed.title,
                    author = feed.author,
                    imageUrl = feed.imageUrl,
                    subscribed = true,
                    updatedAt = now,
                ),
            )
        for (episode in feed.episodes.take(80)) {
            db.upsertEpisode(
                podcastId,
                WearEpisodeSync(
                    feedUrl = feedUrl,
                    guid = episode.guid,
                    title = episode.title,
                    audioUrl = episode.audioUrl,
                    updatedAt = 0,
                ),
            )
        }
        bump()
        return db.podcast(podcastId) ?: error("podcast")
    }

    fun refreshAll() {
        for (podcast in db.podcasts()) {
            runCatching { subscribe(podcast.feedUrl) }
        }
    }

    fun download(context: Context, episode: WearEpisode): File {
        val dir = File(context.filesDir, "downloads").apply { mkdirs() }
        val target = File(dir, fileName(episode.feedUrl, episode.guid, episode.audioUrl))
        val request = Request.Builder().url(episode.audioUrl).header("User-Agent", "Podavio/0.1").build()
        http.newCall(request).execute().use { response ->
            if (!response.isSuccessful) error("HTTP ${response.code}")
            val body = response.body ?: error("body")
            target.outputStream().use { output -> body.byteStream().copyTo(output) }
        }
        db.saveDownload(episode.id, target.absolutePath)
        bump()
        return target
    }

    private fun fetch(feedUrl: String): ByteArray {
        val request = Request.Builder().url(feedUrl).header("User-Agent", "Podavio/0.1").build()
        http.newCall(request).execute().use { response ->
            if (!response.isSuccessful) error("HTTP ${response.code}")
            return response.body?.bytes() ?: error("body")
        }
    }

    private fun fileName(feedUrl: String, guid: String, audioUrl: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val hash = digest.digest("$feedUrl|$guid".toByteArray()).joinToString("") { "%02x".format(it) }
        val ext = audioUrl.substringAfterLast('.', "mp3").substringBefore('?').take(4)
        return "$hash.$ext"
    }
}
