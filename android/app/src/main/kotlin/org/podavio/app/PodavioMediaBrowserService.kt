package org.podavio.app

import android.os.Bundle
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.MediaDescriptionCompat
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import androidx.media.MediaBrowserServiceCompat
import androidx.media.utils.MediaConstants
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

/**
 * Catalogue et commandes pour Android Auto.
 *
 * La voiture n’affiche pas de widgets Flutter. Les abonnements sont une grille,
 * les épisodes une liste. Le bouton de chaque épisode est une action de
 * parcours ; pendant un téléchargement, la barre native
 * ([MediaConstants.DESCRIPTION_EXTRAS_KEY_COMPLETION_PERCENTAGE]) tient lieu
 * d’anneau.
 *
 * La lecture reste dans Flutter. Si l’activité n’est pas ouverte, le moteur
 * est démarré ici.
 */
class PodavioMediaBrowserService : MediaBrowserServiceCompat() {
    private lateinit var session: MediaSessionCompat
    private var channel: MethodChannel? = null

    override fun onCreate() {
        super.onCreate()
        session = MediaSessionCompat(this, "PodavioAuto").apply {
            setFlags(
                MediaSessionCompat.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSessionCompat.FLAG_HANDLES_TRANSPORT_CONTROLS,
            )
            setCallback(SessionCallback())
            setPlaybackState(
                PlaybackStateCompat.Builder()
                    .setActions(BASE_ACTIONS)
                    .setState(PlaybackStateCompat.STATE_NONE, 0, 1f)
                    .build(),
            )
            isActive = true
        }
        sessionToken = session.sessionToken
        AndroidAutoBridge.registerService(this)
        AndroidAutoBridge.whenReady(this) { }
    }

    override fun onDestroy() {
        AndroidAutoBridge.unregisterService(this)
        session.isActive = false
        session.release()
        super.onDestroy()
        AnalysisKeepAlive.releaseIfIdle()
    }

    fun clearChannel() {
        channel = null
    }

    fun refreshChildren(parentId: String) {
        notifyChildrenChanged(parentId)
    }

    override fun onGetRoot(
        clientPackageName: String,
        clientUid: Int,
        rootHints: Bundle?,
    ): BrowserRoot {
        val extras = Bundle().apply {
            putInt(
                MediaConstants.DESCRIPTION_EXTRAS_KEY_CONTENT_STYLE_BROWSABLE,
                MediaConstants.DESCRIPTION_EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM,
            )
            putInt(
                MediaConstants.DESCRIPTION_EXTRAS_KEY_CONTENT_STYLE_PLAYABLE,
                MediaConstants.DESCRIPTION_EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM,
            )
            putParcelableArrayList(
                MediaConstants.BROWSER_SERVICE_EXTRAS_KEY_CUSTOM_BROWSER_ACTION_ROOT_LIST,
                arrayListOf(
                    browseAction("download", "Télécharger", "ic_auto_download"),
                    browseAction("downloaded", "Téléchargé", "ic_auto_downloaded"),
                ),
            )
        }
        return BrowserRoot(ROOT_ID, extras)
    }

    override fun onLoadChildren(
        parentId: String,
        result: Result<MutableList<MediaBrowserCompat.MediaItem>>,
    ) {
        result.detach()
        AndroidAutoBridge.whenReady(this) { ready ->
            if (!ready) {
                sendItems(result, mutableListOf(startFailedItem()))
                return@whenReady
            }
            val ch = ensureChannel()
            if (ch == null) {
                sendItems(result, mutableListOf(startFailedItem()))
                return@whenReady
            }
            ch.invokeMethod(
                "getChildren",
                parentId,
                object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        @Suppress("UNCHECKED_CAST")
                        val rows = value as? List<Map<String, Any?>> ?: emptyList()
                        sendItems(result, rows.map { toMediaItem(it) }.toMutableList())
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        Log.w(TAG, "getChildren($parentId) error: $code $message")
                        sendItems(result, mutableListOf())
                    }

                    override fun notImplemented() {
                        sendItems(result, mutableListOf(startFailedItem()))
                    }
                },
            )
        }
    }

    override fun onLoadItem(
        itemId: String,
        result: Result<MediaBrowserCompat.MediaItem>,
    ) {
        result.detach()
        AndroidAutoBridge.whenReady(this) { ready ->
            if (!ready) {
                sendItem(result, null)
                return@whenReady
            }
            val ch = ensureChannel()
            if (ch == null) {
                sendItem(result, null)
                return@whenReady
            }
            ch.invokeMethod(
                "getItem",
                itemId,
                object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        @Suppress("UNCHECKED_CAST")
                        val row = value as? Map<String, Any?>
                        sendItem(result, row?.let { toMediaItem(it) })
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        sendItem(result, null)
                    }

                    override fun notImplemented() {
                        sendItem(result, null)
                    }
                },
            )
        }
    }

    override fun onCustomAction(
        action: String,
        extras: Bundle?,
        result: Result<Bundle>,
    ) {
        val mediaId = extras?.getString(
            MediaConstants.EXTRAS_KEY_CUSTOM_BROWSER_ACTION_MEDIA_ITEM_ID,
        )
        result.detach()
        AndroidAutoBridge.whenReady(this) { ready ->
            if (!ready) {
                sendAction(result, Bundle())
                return@whenReady
            }
            val ch = ensureChannel()
            if (ch == null) {
                sendAction(result, Bundle())
                return@whenReady
            }
            ch.invokeMethod(
                "customAction",
                mapOf("action" to action, "mediaId" to mediaId),
                object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        val row = value as? Map<*, *>
                        val bundle = Bundle()
                        val message = row?.get("message") as? String
                        if (!message.isNullOrBlank()) {
                            bundle.putString(
                                MediaConstants.EXTRAS_KEY_CUSTOM_BROWSER_ACTION_RESULT_MESSAGE,
                                message,
                            )
                        }
                        if (row?.get("refresh") == true && !mediaId.isNullOrBlank()) {
                            bundle.putString(
                                MediaConstants.EXTRAS_KEY_CUSTOM_BROWSER_ACTION_RESULT_REFRESH_ITEM,
                                mediaId,
                            )
                        }
                        sendAction(result, bundle)
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        sendAction(result, Bundle())
                    }

                    override fun notImplemented() {
                        sendAction(result, Bundle())
                    }
                },
            )
        }
    }

    fun applyPlaybackState(args: Map<*, *>) {
        val title = args["title"] as? String ?: ""
        val artist = args["artist"] as? String ?: ""
        val artworkUri = args["artworkUri"] as? String
        val durationMs = (args["durationMs"] as? Number)?.toLong() ?: 0L
        val positionMs = (args["positionMs"] as? Number)?.toLong() ?: 0L
        val playing = args["playing"] as? Boolean ?: false
        val hasEpisode = args["hasEpisode"] as? Boolean ?: false

        if (hasEpisode) {
            val meta = MediaMetadataCompat.Builder()
                .putString(MediaMetadataCompat.METADATA_KEY_TITLE, title)
                .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, artist)
                .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, artist)
                .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, durationMs)
            if (!artworkUri.isNullOrBlank()) {
                meta.putString(MediaMetadataCompat.METADATA_KEY_ALBUM_ART_URI, artworkUri)
                meta.putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_ICON_URI, artworkUri)
            }
            session.setMetadata(meta.build())
        }

        val state = when {
            !hasEpisode -> PlaybackStateCompat.STATE_NONE
            playing -> PlaybackStateCompat.STATE_PLAYING
            else -> PlaybackStateCompat.STATE_PAUSED
        }
        val playback = PlaybackStateCompat.Builder()
            .setActions(BASE_ACTIONS)
            .setState(state, positionMs, if (playing) 1f else 0f)
        if (hasEpisode && args["skipSegment"] == true) {
            playback.addCustomAction(
                PlaybackStateCompat.CustomAction.Builder(
                    ACTION_SKIP_SEGMENT,
                    "Sauter",
                    R.drawable.ic_auto_skip_segment,
                ).build(),
            )
        }
        session.setPlaybackState(playback.build())
    }

    private fun ensureChannel(): MethodChannel? {
        channel?.let { return it }
        val engine = FlutterEngineCache.getInstance().get(AndroidAutoBridge.ENGINE_ID)
            ?: return null
        channel = MethodChannel(
            engine.dartExecutor.binaryMessenger,
            AndroidAutoBridge.CHANNEL_TO_DART,
        )
        return channel
    }

    private fun invokeDart(method: String, args: Any? = null) {
        AndroidAutoBridge.whenReady(this) { ready ->
            if (!ready) return@whenReady
            ensureChannel()?.invokeMethod(method, args)
        }
    }

    private fun browseAction(id: String, label: String, drawable: String): Bundle {
        return Bundle().apply {
            putString(MediaConstants.EXTRAS_KEY_CUSTOM_BROWSER_ACTION_ID, id)
            putString(MediaConstants.EXTRAS_KEY_CUSTOM_BROWSER_ACTION_LABEL, label)
            putString(
                MediaConstants.EXTRAS_KEY_CUSTOM_BROWSER_ACTION_ICON_URI,
                "android.resource://$packageName/drawable/$drawable",
            )
        }
    }

    private inner class SessionCallback : MediaSessionCompat.Callback() {
        override fun onPlay() = invokeDart("play")
        override fun onPause() = invokeDart("pause")
        override fun onStop() = invokeDart("pause")
        override fun onSkipToNext() = invokeDart("skipForward")
        override fun onSkipToPrevious() = invokeDart("skipBack")
        override fun onSeekTo(pos: Long) = invokeDart("seek", pos)
        override fun onPlayFromMediaId(mediaId: String?, extras: Bundle?) {
            if (mediaId.isNullOrBlank()) return
            invokeDart("playFromMediaId", mediaId)
        }
        override fun onFastForward() = invokeDart("skipForward")
        override fun onRewind() = invokeDart("skipBack")
        override fun onCustomAction(action: String?, extras: Bundle?) {
            if (action == ACTION_SKIP_SEGMENT) invokeDart("skipSegment")
        }
    }

    companion object {
        private const val TAG = "PodavioAuto"
        const val ROOT_ID = "root"
        private const val ACTION_SKIP_SEGMENT = "skip_segment"

        private const val BASE_ACTIONS =
            PlaybackStateCompat.ACTION_PLAY or
                PlaybackStateCompat.ACTION_PAUSE or
                PlaybackStateCompat.ACTION_PLAY_PAUSE or
                PlaybackStateCompat.ACTION_SKIP_TO_NEXT or
                PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS or
                PlaybackStateCompat.ACTION_SEEK_TO or
                PlaybackStateCompat.ACTION_FAST_FORWARD or
                PlaybackStateCompat.ACTION_REWIND or
                PlaybackStateCompat.ACTION_PLAY_FROM_MEDIA_ID

        private fun sendItems(
            result: Result<MutableList<MediaBrowserCompat.MediaItem>>,
            items: MutableList<MediaBrowserCompat.MediaItem>,
        ) {
            try {
                result.sendResult(items)
            } catch (error: IllegalStateException) {
                Log.w(TAG, "Résultat déjà envoyé", error)
            }
        }

        private fun sendItem(
            result: Result<MediaBrowserCompat.MediaItem>,
            item: MediaBrowserCompat.MediaItem?,
        ) {
            try {
                result.sendResult(item)
            } catch (error: IllegalStateException) {
                Log.w(TAG, "Résultat déjà envoyé", error)
            }
        }

        private fun sendAction(result: Result<Bundle>, bundle: Bundle) {
            try {
                result.sendResult(bundle)
            } catch (error: IllegalStateException) {
                Log.w(TAG, "Résultat déjà envoyé", error)
            }
        }

        private fun startFailedItem(): MediaBrowserCompat.MediaItem {
            val desc = MediaDescriptionCompat.Builder()
                .setMediaId("hint:start")
                .setTitle("Podavio n’a pas pu démarrer")
                .setSubtitle("Réessayez dans un instant")
                .build()
            return MediaBrowserCompat.MediaItem(
                desc,
                MediaBrowserCompat.MediaItem.FLAG_BROWSABLE,
            )
        }

        private fun toMediaItem(row: Map<String, Any?>): MediaBrowserCompat.MediaItem {
            val id = row["id"] as? String ?: ""
            val title = row["title"] as? String ?: ""
            val subtitle = row["subtitle"] as? String
            val playable = row["playable"] as? Boolean ?: false
            val artworkUri = row["artworkUri"] as? String
            val builder = MediaDescriptionCompat.Builder()
                .setMediaId(id)
                .setTitle(title)
            if (!subtitle.isNullOrBlank()) builder.setSubtitle(subtitle)
            if (!artworkUri.isNullOrBlank()) {
                builder.setIconUri(android.net.Uri.parse(artworkUri))
            }
            val extras = Bundle()
            val group = row["groupTitle"] as? String
            if (!group.isNullOrBlank()) {
                extras.putString(
                    MediaConstants.DESCRIPTION_EXTRAS_KEY_CONTENT_STYLE_GROUP_TITLE,
                    group,
                )
            }
            extras.putInt(
                MediaConstants.DESCRIPTION_EXTRAS_KEY_CONTENT_STYLE_SINGLE_ITEM,
                MediaConstants.DESCRIPTION_EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM,
            )
            // La barre de la ligne est l’anneau côté voiture : téléchargement
            // d’abord, sinon avancement de l’écoute.
            val downloadProgress = (row["downloadProgress"] as? Number)?.toDouble()
            val played = row["played"] as? Boolean ?: false
            val playedFraction = (row["playedFraction"] as? Number)?.toDouble()
            when {
                downloadProgress != null -> {
                    extras.putInt(
                        MediaConstants.DESCRIPTION_EXTRAS_KEY_COMPLETION_STATUS,
                        MediaConstants.DESCRIPTION_EXTRAS_VALUE_COMPLETION_STATUS_PARTIALLY_PLAYED,
                    )
                    extras.putDouble(
                        MediaConstants.DESCRIPTION_EXTRAS_KEY_COMPLETION_PERCENTAGE,
                        downloadProgress.coerceIn(0.0, 1.0),
                    )
                }
                played -> extras.putInt(
                    MediaConstants.DESCRIPTION_EXTRAS_KEY_COMPLETION_STATUS,
                    MediaConstants.DESCRIPTION_EXTRAS_VALUE_COMPLETION_STATUS_FULLY_PLAYED,
                )
                playedFraction != null && playedFraction > 0.0 -> {
                    extras.putInt(
                        MediaConstants.DESCRIPTION_EXTRAS_KEY_COMPLETION_STATUS,
                        MediaConstants.DESCRIPTION_EXTRAS_VALUE_COMPLETION_STATUS_PARTIALLY_PLAYED,
                    )
                    extras.putDouble(
                        MediaConstants.DESCRIPTION_EXTRAS_KEY_COMPLETION_PERCENTAGE,
                        playedFraction.coerceIn(0.0, 1.0),
                    )
                }
            }
            val actions = (row["actions"] as? List<*>)?.mapNotNull { it as? String }
            if (!actions.isNullOrEmpty()) {
                extras.putStringArrayList(
                    MediaConstants.DESCRIPTION_EXTRAS_KEY_CUSTOM_BROWSER_ACTION_ID_LIST,
                    ArrayList(actions),
                )
            }
            if (!extras.isEmpty) builder.setExtras(extras)
            val flags = if (playable) {
                MediaBrowserCompat.MediaItem.FLAG_PLAYABLE
            } else {
                MediaBrowserCompat.MediaItem.FLAG_BROWSABLE
            }
            return MediaBrowserCompat.MediaItem(builder.build(), flags)
        }
    }
}
