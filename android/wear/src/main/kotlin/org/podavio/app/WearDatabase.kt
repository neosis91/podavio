package org.podavio.app

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import org.podavio.app.wear.WearEpisodeSync
import org.podavio.app.wear.WearPodcastSync
import org.podavio.app.wear.WearProgressSync
import org.podavio.app.wear.mergeProgress

data class WearPodcast(
    val id: Long,
    val feedUrl: String,
    val title: String,
    val author: String,
    val imageUrl: String?,
    val subscribed: Boolean,
    val updatedAt: Long,
)

data class WearEpisode(
    val id: Long,
    val podcastId: Long,
    val feedUrl: String,
    val guid: String,
    val title: String,
    val audioUrl: String,
    val positionMs: Long,
    val played: Boolean,
    val downloadPath: String?,
    val updatedAt: Long,
    val imageUrl: String? = null,
)

class WearDatabase(context: Context) :
    SQLiteOpenHelper(context, "podavio-wear.db", null, 1) {
    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE podcasts (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              feed_url TEXT NOT NULL UNIQUE,
              title TEXT NOT NULL,
              author TEXT NOT NULL DEFAULT '',
              image_url TEXT,
              subscribed INTEGER NOT NULL DEFAULT 1,
              updated_at INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent(),
        )
        db.execSQL(
            """
            CREATE TABLE episodes (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              podcast_id INTEGER NOT NULL,
              guid TEXT NOT NULL,
              title TEXT NOT NULL,
              audio_url TEXT NOT NULL,
              position_ms INTEGER NOT NULL DEFAULT 0,
              played INTEGER NOT NULL DEFAULT 0,
              download_path TEXT,
              updated_at INTEGER NOT NULL DEFAULT 0,
              UNIQUE(podcast_id, guid)
            )
            """.trimIndent(),
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit

    fun clearLibrary() {
        writableDatabase.delete("episodes", null, null)
        writableDatabase.delete("podcasts", null, null)
    }

    fun podcasts(): List<WearPodcast> {
        val rows = ArrayList<WearPodcast>()
        readableDatabase.rawQuery(
            "SELECT id, feed_url, title, author, image_url, subscribed, updated_at FROM podcasts WHERE subscribed = 1 ORDER BY title",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                rows.add(readPodcast(cursor))
            }
        }
        return rows
    }

    fun podcast(id: Long): WearPodcast? {
        readableDatabase.rawQuery(
            "SELECT id, feed_url, title, author, image_url, subscribed, updated_at FROM podcasts WHERE id = ?",
            arrayOf(id.toString()),
        ).use { cursor ->
            return if (cursor.moveToFirst()) readPodcast(cursor) else null
        }
    }

    fun podcastByFeed(feedUrl: String): WearPodcast? {
        readableDatabase.rawQuery(
            "SELECT id, feed_url, title, author, image_url, subscribed, updated_at FROM podcasts WHERE feed_url = ?",
            arrayOf(feedUrl),
        ).use { cursor ->
            return if (cursor.moveToFirst()) readPodcast(cursor) else null
        }
    }

    fun upsertPodcast(podcast: WearPodcastSync): Long {
        val existing = podcastByFeed(podcast.feedUrl)
        val values =
            ContentValues().apply {
                put("feed_url", podcast.feedUrl)
                put("title", podcast.title.ifBlank { podcast.feedUrl })
                put("author", podcast.author)
                put("image_url", podcast.imageUrl)
                put("subscribed", if (podcast.subscribed) 1 else 0)
                put("updated_at", podcast.updatedAt)
            }
        if (existing == null) {
            return writableDatabase.insert("podcasts", null, values)
        }
        if (podcast.updatedAt >= existing.updatedAt) {
            writableDatabase.update("podcasts", values, "id = ?", arrayOf(existing.id.toString()))
        }
        return existing.id
    }

    fun episodes(podcastId: Long): List<WearEpisode> =
        queryEpisodes(
            "SELECT e.id, e.podcast_id, p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.updated_at, p.image_url FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE e.podcast_id = ? ORDER BY e.id DESC",
            arrayOf(podcastId.toString()),
        )

    fun unread(): List<WearEpisode> =
        queryEpisodes(
            "SELECT e.id, e.podcast_id, p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.updated_at, p.image_url FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE p.subscribed = 1 AND e.played = 0 ORDER BY e.id DESC LIMIT 80",
            null,
        )

    fun downloads(): List<WearEpisode> =
        queryEpisodes(
            "SELECT e.id, e.podcast_id, p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.updated_at, p.image_url FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE e.download_path IS NOT NULL ORDER BY e.id DESC",
            null,
        )

    fun episode(id: Long): WearEpisode? =
        queryEpisodes(
            "SELECT e.id, e.podcast_id, p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.updated_at, p.image_url FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE e.id = ?",
            arrayOf(id.toString()),
        ).firstOrNull()

    fun episodeByKey(feedUrl: String, guid: String): WearEpisode? =
        queryEpisodes(
            "SELECT e.id, e.podcast_id, p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.updated_at, p.image_url FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE p.feed_url = ? AND e.guid = ?",
            arrayOf(feedUrl, guid),
        ).firstOrNull()

    fun continueEpisode(): WearEpisode? =
        queryEpisodes(
            "SELECT e.id, e.podcast_id, p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.updated_at, p.image_url FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE e.position_ms > 0 AND e.played = 0 ORDER BY e.updated_at DESC LIMIT 1",
            null,
        ).firstOrNull()

    fun upsertEpisode(podcastId: Long, episode: WearEpisodeSync) {
        val existing = episodeByKey(episode.feedUrl, episode.guid)
        val progress =
            mergeProgress(
                existing?.let {
                    WearProgressSync(it.feedUrl, it.guid, it.positionMs, it.played, it.updatedAt)
                },
                WearProgressSync(
                    episode.feedUrl,
                    episode.guid,
                    episode.positionMs,
                    episode.played,
                    episode.updatedAt,
                ),
            )
        val values =
            ContentValues().apply {
                put("podcast_id", podcastId)
                put("guid", episode.guid)
                put("title", episode.title.ifBlank { episode.guid })
                put("audio_url", episode.audioUrl)
                put("position_ms", progress.positionMs)
                put("played", if (progress.played) 1 else 0)
                put("updated_at", progress.updatedAt)
                if (existing?.downloadPath != null) {
                    put("download_path", existing.downloadPath)
                } else if (episode.downloadPath != null) {
                    put("download_path", episode.downloadPath)
                }
            }
        if (existing == null) {
            writableDatabase.insert("episodes", null, values)
        } else {
            writableDatabase.update("episodes", values, "id = ?", arrayOf(existing.id.toString()))
        }
    }

    fun saveProgress(id: Long, positionMs: Long, played: Boolean, updatedAt: Long) {
        val values =
            ContentValues().apply {
                put("position_ms", positionMs)
                put("played", if (played) 1 else 0)
                put("updated_at", updatedAt)
            }
        writableDatabase.update("episodes", values, "id = ?", arrayOf(id.toString()))
    }

    fun saveDownload(id: Long, path: String?) {
        val values = ContentValues().apply { put("download_path", path) }
        writableDatabase.update("episodes", values, "id = ?", arrayOf(id.toString()))
    }

    fun applyRemoteProgress(progress: WearProgressSync) {
        val existing = episodeByKey(progress.feedUrl, progress.guid) ?: return
        val winner =
            mergeProgress(
                WearProgressSync(
                    existing.feedUrl,
                    existing.guid,
                    existing.positionMs,
                    existing.played,
                    existing.updatedAt,
                ),
                progress,
            )
        if (winner.updatedAt == existing.updatedAt && winner.positionMs == existing.positionMs) return
        saveProgress(existing.id, winner.positionMs, winner.played, winner.updatedAt)
    }

    fun watchSnapshot(now: Long): Pair<List<WearPodcastSync>, List<WearProgressSync>> {
        val podcasts =
            podcasts().map {
                WearPodcastSync(it.feedUrl, it.title, it.author, it.imageUrl, it.subscribed, it.updatedAt)
            }
        val progress = ArrayList<WearProgressSync>()
        readableDatabase.rawQuery(
            "SELECT p.feed_url, e.guid, e.position_ms, e.played, e.updated_at FROM episodes e JOIN podcasts p ON p.id = e.podcast_id WHERE e.updated_at > 0",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                progress.add(
                    WearProgressSync(
                        feedUrl = cursor.getString(0),
                        guid = cursor.getString(1),
                        positionMs = cursor.getLong(2),
                        played = cursor.getInt(3) != 0,
                        updatedAt = cursor.getLong(4),
                    ),
                )
            }
        }
        return podcasts to progress
    }

    private fun queryEpisodes(sql: String, args: Array<String>?): List<WearEpisode> {
        val rows = ArrayList<WearEpisode>()
        readableDatabase.rawQuery(sql, args).use { cursor ->
            while (cursor.moveToNext()) {
                rows.add(
                    WearEpisode(
                        id = cursor.getLong(0),
                        podcastId = cursor.getLong(1),
                        feedUrl = cursor.getString(2),
                        guid = cursor.getString(3),
                        title = cursor.getString(4),
                        audioUrl = cursor.getString(5),
                        positionMs = cursor.getLong(6),
                        played = cursor.getInt(7) != 0,
                        downloadPath = cursor.getString(8),
                        updatedAt = cursor.getLong(9),
                        imageUrl = cursor.getString(10),
                    ),
                )
            }
        }
        return rows
    }

    private fun readPodcast(cursor: android.database.Cursor) =
        WearPodcast(
            id = cursor.getLong(0),
            feedUrl = cursor.getString(1),
            title = cursor.getString(2),
            author = cursor.getString(3),
            imageUrl = cursor.getString(4),
            subscribed = cursor.getInt(5) != 0,
            updatedAt = cursor.getLong(6),
        )
}
