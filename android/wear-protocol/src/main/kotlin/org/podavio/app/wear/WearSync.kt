package org.podavio.app.wear

/** Chemins Data Layer et capacités partagés par le téléphone et la montre. */
object WearPaths {
    const val LIBRARY = "/podavio/library"
    const val WATCH = "/podavio/watch"
    const val SYNC_REQUEST = "/podavio/sync"
    const val FILE_REQUEST = "/podavio/file"
    const val FILE_CHANNEL = "/podavio/file-channel"
    const val PHONE = "podavio_phone"
    const val WATCH_CAP = "podavio_watch"
}

data class WearPodcastSync(
    val feedUrl: String,
    val title: String,
    val author: String = "",
    val imageUrl: String? = null,
    val subscribed: Boolean = true,
    val updatedAt: Long = 0,
)

data class WearEpisodeSync(
    val feedUrl: String,
    val guid: String,
    val title: String,
    val audioUrl: String,
    val positionMs: Long = 0,
    val played: Boolean = false,
    val downloadPath: String? = null,
    val updatedAt: Long = 0,
)

data class WearProgressSync(
    val feedUrl: String,
    val guid: String,
    val positionMs: Long,
    val played: Boolean,
    val updatedAt: Long,
)

data class WearLibrarySnapshot(
    val sentAt: Long,
    val podcasts: List<WearPodcastSync>,
    val episodes: List<WearEpisodeSync>,
)

data class WearWatchSnapshot(
    val sentAt: Long,
    val podcasts: List<WearPodcastSync>,
    val progress: List<WearProgressSync>,
)

data class WearFileRequest(
    val feedUrl: String,
    val guid: String,
)

object WearSyncCodec {
    fun encodeLibrary(snapshot: WearLibrarySnapshot): ByteArray {
        return buildString {
            append("{\"sentAt\":")
            append(snapshot.sentAt)
            append(",\"podcasts\":[")
            snapshot.podcasts.forEachIndexed { index, podcast ->
                if (index > 0) append(',')
                append(encodePodcast(podcast))
            }
            append("],\"episodes\":[")
            snapshot.episodes.forEachIndexed { index, episode ->
                if (index > 0) append(',')
                append(encodeEpisode(episode))
            }
            append("]}")
        }.toByteArray(Charsets.UTF_8)
    }

    fun decodeLibrary(bytes: ByteArray): WearLibrarySnapshot {
        val map = jsonObject(bytes)
        return WearLibrarySnapshot(
            sentAt = longOf(map["sentAt"]),
            podcasts = maps(map["podcasts"]).map(::podcastFromMap),
            episodes = maps(map["episodes"]).map(::episodeFromMap),
        )
    }

    fun encodeWatch(snapshot: WearWatchSnapshot): ByteArray {
        return buildString {
            append("{\"sentAt\":")
            append(snapshot.sentAt)
            append(",\"podcasts\":[")
            snapshot.podcasts.forEachIndexed { index, podcast ->
                if (index > 0) append(',')
                append(encodePodcast(podcast))
            }
            append("],\"progress\":[")
            snapshot.progress.forEachIndexed { index, row ->
                if (index > 0) append(',')
                append(encodeProgress(row))
            }
            append("]}")
        }.toByteArray(Charsets.UTF_8)
    }

    fun decodeWatch(bytes: ByteArray): WearWatchSnapshot {
        val map = jsonObject(bytes)
        return WearWatchSnapshot(
            sentAt = longOf(map["sentAt"]),
            podcasts = maps(map["podcasts"]).map(::podcastFromMap),
            progress = maps(map["progress"]).map(::progressFromMap),
        )
    }

    fun encodeFileRequest(request: WearFileRequest): ByteArray {
        return buildString {
            append("{\"feedUrl\":")
            append(jsonQuote(request.feedUrl))
            append(",\"guid\":")
            append(jsonQuote(request.guid))
            append('}')
        }.toByteArray(Charsets.UTF_8)
    }

    fun decodeFileRequest(bytes: ByteArray): WearFileRequest {
        val map = jsonObject(bytes)
        val feedUrl = map["feedUrl"] as? String ?: throw IllegalArgumentException("feedUrl")
        val guid = map["guid"] as? String ?: throw IllegalArgumentException("guid")
        return WearFileRequest(feedUrl, guid)
    }

    private fun encodePodcast(podcast: WearPodcastSync): String =
        buildString {
            append("{\"feedUrl\":")
            append(jsonQuote(podcast.feedUrl))
            append(",\"title\":")
            append(jsonQuote(podcast.title))
            append(",\"author\":")
            append(jsonQuote(podcast.author))
            if (podcast.imageUrl != null) {
                append(",\"imageUrl\":")
                append(jsonQuote(podcast.imageUrl))
            }
            append(",\"subscribed\":")
            append(if (podcast.subscribed) "true" else "false")
            append(",\"updatedAt\":")
            append(podcast.updatedAt)
            append('}')
        }

    private fun encodeEpisode(episode: WearEpisodeSync): String =
        buildString {
            append("{\"feedUrl\":")
            append(jsonQuote(episode.feedUrl))
            append(",\"guid\":")
            append(jsonQuote(episode.guid))
            append(",\"title\":")
            append(jsonQuote(episode.title))
            append(",\"audioUrl\":")
            append(jsonQuote(episode.audioUrl))
            append(",\"positionMs\":")
            append(episode.positionMs)
            append(",\"played\":")
            append(if (episode.played) "true" else "false")
            if (episode.downloadPath != null) {
                append(",\"downloadPath\":")
                append(jsonQuote(episode.downloadPath))
            }
            append(",\"updatedAt\":")
            append(episode.updatedAt)
            append('}')
        }

    private fun encodeProgress(row: WearProgressSync): String =
        buildString {
            append("{\"feedUrl\":")
            append(jsonQuote(row.feedUrl))
            append(",\"guid\":")
            append(jsonQuote(row.guid))
            append(",\"positionMs\":")
            append(row.positionMs)
            append(",\"played\":")
            append(if (row.played) "true" else "false")
            append(",\"updatedAt\":")
            append(row.updatedAt)
            append('}')
        }

    private fun podcastFromMap(map: Map<*, *>): WearPodcastSync {
        val feedUrl = map["feedUrl"] as? String ?: throw IllegalArgumentException("feedUrl")
        return WearPodcastSync(
            feedUrl = feedUrl,
            title = map["title"]?.toString().orEmpty(),
            author = map["author"]?.toString().orEmpty(),
            imageUrl = map["imageUrl"] as? String,
            subscribed = map["subscribed"] != false,
            updatedAt = longOf(map["updatedAt"]),
        )
    }

    private fun episodeFromMap(map: Map<*, *>): WearEpisodeSync {
        val feedUrl = map["feedUrl"] as? String ?: throw IllegalArgumentException("feedUrl")
        val guid = map["guid"] as? String ?: throw IllegalArgumentException("guid")
        return WearEpisodeSync(
            feedUrl = feedUrl,
            guid = guid,
            title = map["title"]?.toString().orEmpty(),
            audioUrl = map["audioUrl"]?.toString().orEmpty(),
            positionMs = longOf(map["positionMs"]),
            played = map["played"] == true,
            downloadPath = map["downloadPath"] as? String,
            updatedAt = longOf(map["updatedAt"]),
        )
    }

    private fun progressFromMap(map: Map<*, *>): WearProgressSync {
        val feedUrl = map["feedUrl"] as? String ?: throw IllegalArgumentException("feedUrl")
        val guid = map["guid"] as? String ?: throw IllegalArgumentException("guid")
        return WearProgressSync(
            feedUrl = feedUrl,
            guid = guid,
            positionMs = longOf(map["positionMs"]),
            played = map["played"] == true,
            updatedAt = longOf(map["updatedAt"]),
        )
    }

    private fun jsonObject(bytes: ByteArray): Map<*, *> {
        val value = WearJson.parse(bytes)
        return value as? Map<*, *> ?: throw IllegalArgumentException("object")
    }

    private fun maps(value: Any?): List<Map<*, *>> =
        (value as? List<*>).orEmpty().mapNotNull { it as? Map<*, *> }
}

internal fun longOf(value: Any?): Long =
    when (value) {
        is Long -> value
        is Int -> value.toLong()
        is Number -> value.toLong()
        is String -> value.toLongOrNull() ?: 0L
        else -> 0L
    }

/** Le plus récent gagne. À égalité, l’état déjà en place reste. */
fun newerProgress(localUpdatedAt: Long, remoteUpdatedAt: Long): Boolean =
    remoteUpdatedAt > localUpdatedAt

fun mergeProgress(
    local: WearProgressSync?,
    remote: WearProgressSync,
): WearProgressSync {
    if (local == null) return remote
    return if (newerProgress(local.updatedAt, remote.updatedAt)) remote else local
}
