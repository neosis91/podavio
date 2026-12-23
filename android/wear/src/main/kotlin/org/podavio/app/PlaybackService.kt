package org.podavio.app

import android.content.Intent
import android.net.Uri
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow

data class WearPlayback(
    val episodeId: Long = 0,
    val title: String = "",
    val podcast: String = "",
    val playing: Boolean = false,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val speed: Float = 1f,
    val imageUrl: String? = null,
)

class PlaybackService : MediaSessionService() {
    private var player: ExoPlayer? = null
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        WearStore.init(this)
        val exo =
            ExoPlayer.Builder(this)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(C.USAGE_MEDIA)
                        .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                        .build(),
                    true,
                )
                .setHandleAudioBecomingNoisy(true)
                .build()
        exo.addListener(
            object : Player.Listener {
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    publish()
                    if (isPlaying) {
                        OngoingPlayback.show(this@PlaybackService, playback.value)
                    } else {
                        persist()
                        OngoingPlayback.hide(this@PlaybackService)
                    }
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    publish()
                    if (playbackState == Player.STATE_ENDED) {
                        persist(played = true)
                        OngoingPlayback.hide(this@PlaybackService)
                    }
                }
            },
        )
        player = exo
        session = MediaSession.Builder(this, exo).build()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val episodeId = intent?.getLongExtra("episodeId", 0L) ?: 0L
        if (episodeId != 0L) {
            WearStore.db.episode(episodeId)?.let { playEpisode(it) }
        }
        return super.onStartCommand(intent, flags, startId)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onDestroy() {
        persist()
        session?.release()
        player?.release()
        session = null
        player = null
        instance = null
        super.onDestroy()
    }

    fun playEpisode(episode: WearEpisode) {
        val exo = player ?: return
        persist()
        currentEpisodeId = episode.id
        val uri =
            episode.downloadPath?.let { path ->
                val file = File(path)
                if (file.isFile) file.toURI().toString() else episode.audioUrl
            } ?: episode.audioUrl
        val podcast = WearStore.db.podcast(episode.podcastId)
        exo.setMediaItem(
            MediaItem.Builder()
                .setUri(uri)
                .setMediaMetadata(
                    MediaMetadata.Builder()
                        .setTitle(episode.title)
                        .setArtist(podcast?.title.orEmpty())
                        .setArtworkUri(podcast?.imageUrl?.let(Uri::parse))
                        .build(),
                )
                .build(),
        )
        exo.prepare()
        if (episode.positionMs > 0 && !episode.played) {
            exo.seekTo(episode.positionMs)
        }
        exo.play()
        publish()
    }

    fun toggle() {
        val exo = player ?: return
        if (exo.isPlaying) exo.pause() else exo.play()
        publish()
    }

    fun clearPlayback() {
        val exo = player ?: return
        persist()
        exo.stop()
        exo.clearMediaItems()
        currentEpisodeId = 0
        playback.value = WearPlayback()
        OngoingPlayback.hide(this)
    }

    fun skip(deltaMs: Long) {
        val exo = player ?: return
        val duration = exo.duration.takeIf { it > 0 } ?: Long.MAX_VALUE
        exo.seekTo((exo.currentPosition + deltaMs).coerceIn(0, duration))
        persist()
        publish()
    }

    fun cycleSpeed() {
        val exo = player ?: return
        val next =
            when (exo.playbackParameters.speed) {
                1f -> 1.2f
                1.2f -> 1.5f
                1.5f -> 2f
                else -> 1f
            }
        exo.setPlaybackSpeed(next)
        publish()
    }

    fun persist(played: Boolean = false) {
        val exo = player ?: return
        val id = currentEpisodeId
        if (id == 0L) return
        val ended = played || exo.playbackState == Player.STATE_ENDED
        WearStore.db.saveProgress(
            id,
            if (ended) 0 else exo.currentPosition.coerceAtLeast(0),
            ended,
            System.currentTimeMillis(),
        )
        WearStore.bump()
        WatchSync.pushWatch(this)
    }

    private fun publish() {
        val exo = player ?: return
        val id = currentEpisodeId
        val episode = if (id == 0L) null else WearStore.db.episode(id)
        val podcast = episode?.let { WearStore.db.podcast(it.podcastId) }
        playback.value =
            WearPlayback(
                episodeId = id,
                title = episode?.title.orEmpty(),
                podcast = podcast?.title.orEmpty(),
                playing = exo.isPlaying,
                positionMs = exo.currentPosition.coerceAtLeast(0),
                durationMs = exo.duration.coerceAtLeast(0),
                speed = exo.playbackParameters.speed,
                imageUrl = podcast?.imageUrl ?: episode?.imageUrl,
            )
        if (exo.isPlaying) OngoingPlayback.show(this, playback.value)
    }

    companion object {
        val playback = MutableStateFlow(WearPlayback())

        @Volatile
        var instance: PlaybackService? = null

        @Volatile
        var currentEpisodeId: Long = 0

        fun start(context: android.content.Context) {
            try {
                context.startService(Intent(context, PlaybackService::class.java))
            } catch (_: IllegalStateException) {
                // Android refuses a background start until an activity is visible.
            }
        }
    }
}
