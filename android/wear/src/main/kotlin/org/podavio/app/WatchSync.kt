package org.podavio.app

import android.content.Context
import com.google.android.gms.wearable.ChannelClient
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.tasks.await
import org.podavio.app.wear.WearPaths
import org.podavio.app.wear.WearSyncCodec
import org.podavio.app.wear.WearWatchSnapshot

class WatchListenerService : WearableListenerService() {
    override fun onCreate() {
        super.onCreate()
        WearStore.init(this)
        WatchSync.install(this)
    }

    override fun onDataChanged(events: DataEventBuffer) {
        WatchSync.onDataChanged(this, events)
    }

    override fun onChannelOpened(channel: ChannelClient.Channel) {
        WatchSync.onChannelOpened(this, channel)
    }
}

object WatchSync {
    val phoneReachable = MutableStateFlow(false)
    val status = MutableStateFlow("")

    @Volatile
    private var pendingFile: Pair<String, String>? = null

    @Volatile
    private var appContext: Context? = null

    fun install(context: Context) {
        appContext = context.applicationContext
        WearStore.init(context)
    }

    fun onDataChanged(context: Context, events: DataEventBuffer) {
        WearStore.init(context)
        for (event in events) {
            if (event.type != DataEvent.TYPE_CHANGED) continue
            if (event.dataItem.uri.path != WearPaths.LIBRARY) continue
            val payload = DataMapItem.fromDataItem(event.dataItem).dataMap.getByteArray("payload") ?: continue
            val snapshot = runCatching { WearSyncCodec.decodeLibrary(payload) }.getOrNull() ?: continue
            for (podcast in snapshot.podcasts) {
                val id = WearStore.db.upsertPodcast(podcast)
                for (episode in snapshot.episodes.filter { it.feedUrl == podcast.feedUrl }) {
                    WearStore.db.upsertEpisode(id, episode)
                }
            }
            WearStore.bump()
            status.value = context.getString(R.string.sync_done)
        }
    }

    fun onChannelOpened(context: Context, channel: ChannelClient.Channel) {
        if (!channel.path.startsWith(WearPaths.FILE_CHANNEL)) return
        val key = pendingFile ?: return
        Thread {
            runCatching { receiveFile(context, channel, key.first, key.second) }
        }.start()
    }

    suspend fun requestLibrary(context: Context) {
        val node = phoneNode(context) ?: return
        Wearable.getMessageClient(context)
            .sendMessage(node, WearPaths.SYNC_REQUEST, ByteArray(0))
            .await()
        pushWatch(context)
    }

    suspend fun requestFile(context: Context, episode: WearEpisode) {
        val node = phoneNode(context) ?: return
        val payload =
            WearSyncCodec.encodeFileRequest(
                org.podavio.app.wear.WearFileRequest(episode.feedUrl, episode.guid),
            )
        pendingFile = episode.feedUrl to episode.guid
        Wearable.getMessageClient(context)
            .sendMessage(node, WearPaths.FILE_REQUEST, payload)
            .await()
        status.value = context.getString(R.string.file_requested)
    }

    fun pushWatch(context: Context) {
        WearStore.init(context)
        val (podcasts, progress) = WearStore.db.watchSnapshot(System.currentTimeMillis())
        val snapshot = WearWatchSnapshot(System.currentTimeMillis(), podcasts, progress)
        val request = PutDataMapRequest.create(WearPaths.WATCH)
        request.dataMap.putByteArray("payload", WearSyncCodec.encodeWatch(snapshot))
        request.dataMap.putLong("sentAt", snapshot.sentAt)
        Wearable.getDataClient(context).putDataItem(request.asPutDataRequest().setUrgent())
    }

    private suspend fun phoneNode(context: Context): String? {
        return try {
            val info =
                Wearable.getCapabilityClient(context)
                    .getCapability(WearPaths.PHONE, com.google.android.gms.wearable.CapabilityClient.FILTER_REACHABLE)
                    .await()
            val id = info.nodes.firstOrNull()?.id
            phoneReachable.value = id != null
            id
        } catch (_: Exception) {
            phoneReachable.value = false
            null
        }
    }

    private fun receiveFile(
        context: Context,
        channel: ChannelClient.Channel,
        feedUrl: String,
        guid: String,
    ) {
        val episode = WearStore.db.episodeByKey(feedUrl, guid) ?: return
        val dir = File(context.filesDir, "downloads").apply { mkdirs() }
        val target = File(dir, "phone-${episode.id}.audio")
        Wearable.getChannelClient(context).getInputStream(channel).awaitBlocking().use { input ->
            target.outputStream().use { output -> input.copyTo(output) }
        }
        WearStore.db.saveDownload(episode.id, target.absolutePath)
        WearStore.bump()
        Wearable.getChannelClient(context).close(channel)
    }
}

private fun <T> com.google.android.gms.tasks.Task<T>.awaitBlocking(): T =
    com.google.android.gms.tasks.Tasks.await(this)
