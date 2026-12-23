package org.podavio.app.wear

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import java.io.File

/** Lit et écrit la base Drift du téléphone, sans moteur Flutter. */
object PhoneLibrary {
    private const val EPISODE_LIMIT = 40

    fun databaseFile(context: Context): File =
        File(File(context.applicationInfo.dataDir, "app_flutter"), "podavio.sqlite")

    fun snapshot(context: Context): WearLibrarySnapshot {
        val file = databaseFile(context)
        if (!file.isFile) {
            return WearLibrarySnapshot(System.currentTimeMillis(), emptyList(), emptyList())
        }
        val db = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY)
        try {
            val podcasts = ArrayList<WearPodcastSync>()
            db.rawQuery(
                "SELECT feed_url, title, author, image_url, subscribed FROM podcasts WHERE subscribed = 1",
                null,
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    podcasts.add(
                        WearPodcastSync(
                            feedUrl = cursor.getString(0),
                            title = cursor.getString(1) ?: "",
                            author = cursor.getString(2) ?: "",
                            imageUrl = cursor.getString(3),
                            subscribed = cursor.getInt(4) != 0,
                            updatedAt = 0,
                        ),
                    )
                }
            }
            val episodes = ArrayList<WearEpisodeSync>()
            db.rawQuery(
                """
                SELECT p.feed_url, e.guid, e.title, e.audio_url, e.position_ms, e.played, e.download_path, e.last_played_at
                FROM episodes e
                JOIN podcasts p ON p.id = e.podcast_id
                WHERE p.subscribed = 1
                ORDER BY e.published_at DESC
                LIMIT ?
                """.trimIndent(),
                arrayOf((EPISODE_LIMIT * podcasts.size.coerceAtLeast(1)).toString()),
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    val lastPlayed = cursor.getLong(7)
                    episodes.add(
                        WearEpisodeSync(
                            feedUrl = cursor.getString(0),
                            guid = cursor.getString(1),
                            title = cursor.getString(2) ?: "",
                            audioUrl = cursor.getString(3) ?: "",
                            positionMs = cursor.getLong(4),
                            played = cursor.getInt(5) != 0,
                            downloadPath = cursor.getString(6),
                            updatedAt = if (cursor.isNull(7)) 0 else lastPlayed * 1000,
                        ),
                    )
                }
            }
            return WearLibrarySnapshot(System.currentTimeMillis(), podcasts, episodes)
        } finally {
            db.close()
        }
    }

    fun applyWatch(context: Context, snapshot: WearWatchSnapshot) {
        val file = databaseFile(context)
        if (!file.isFile) return
        val db = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READWRITE)
        try {
            db.beginTransaction()
            for (podcast in snapshot.podcasts) {
                upsertPodcast(db, podcast)
            }
            for (progress in snapshot.progress) {
                applyProgress(db, progress)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
            db.close()
        }
    }

    fun downloadFile(context: Context, feedUrl: String, guid: String): File? {
        val file = databaseFile(context)
        if (!file.isFile) return null
        val db = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY)
        try {
            db.rawQuery(
                """
                SELECT e.download_path FROM episodes e
                JOIN podcasts p ON p.id = e.podcast_id
                WHERE p.feed_url = ? AND e.guid = ?
                """.trimIndent(),
                arrayOf(feedUrl, guid),
            ).use { cursor ->
                if (!cursor.moveToFirst()) return null
                val path = cursor.getString(0) ?: return null
                val audio = File(path)
                return if (audio.isFile) audio else null
            }
        } finally {
            db.close()
        }
    }

    private fun upsertPodcast(db: SQLiteDatabase, podcast: WearPodcastSync) {
        db.rawQuery("SELECT id FROM podcasts WHERE feed_url = ?", arrayOf(podcast.feedUrl)).use { cursor ->
            if (cursor.moveToFirst()) return
        }
        val nowSeconds = System.currentTimeMillis() / 1000
        val values =
            ContentValues().apply {
                put("feed_url", podcast.feedUrl)
                put("title", podcast.title.ifBlank { podcast.feedUrl })
                put("title_fold", podcast.title.lowercase())
                put("author", podcast.author)
                put("description", "")
                put("image_url", podcast.imageUrl)
                put("subscribed_at", nowSeconds)
                put("subscribed", 1)
            }
        db.insert("podcasts", null, values)
    }

    private fun applyProgress(db: SQLiteDatabase, progress: WearProgressSync) {
        db.rawQuery(
            """
            SELECT e.id, e.last_played_at FROM episodes e
            JOIN podcasts p ON p.id = e.podcast_id
            WHERE p.feed_url = ? AND e.guid = ?
            """.trimIndent(),
            arrayOf(progress.feedUrl, progress.guid),
        ).use { cursor ->
            if (!cursor.moveToFirst()) return
            val episodeId = cursor.getLong(0)
            val localUpdated =
                if (cursor.isNull(1)) 0L else cursor.getLong(1) * 1000
            if (!newerProgress(localUpdated, progress.updatedAt)) return
            val values =
                ContentValues().apply {
                    put("position_ms", progress.positionMs)
                    put("played", if (progress.played) 1 else 0)
                    put("last_played_at", progress.updatedAt / 1000)
                }
            db.update("episodes", values, "id = ?", arrayOf(episodeId.toString()))
            val position = ContentValues().apply {
                put("episode_id", episodeId)
                put("position_ms", progress.positionMs)
            }
            db.insertWithOnConflict(
                "playback_positions",
                null,
                position,
                SQLiteDatabase.CONFLICT_REPLACE,
            )
        }
    }
}
