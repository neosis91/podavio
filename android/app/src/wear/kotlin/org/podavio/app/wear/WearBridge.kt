package org.podavio.app.wear

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import com.google.android.gms.wearable.CapabilityClient
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import com.google.android.gms.wearable.WearableListenerService
import java.util.concurrent.Executors

/** Démarre la sync au lancement du processus. */
class WearBridgeProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        context?.let { WearBridge.install(it) }
        return true
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}

/** Reçoit les demandes de la montre et pousse la bibliothèque. */
class PodavioWearListenerService : WearableListenerService() {
    override fun onMessageReceived(event: MessageEvent) {
        val app = applicationContext
        when (event.path) {
            WearPaths.SYNC_REQUEST -> WearBridge.pushLibrary(app)
            WearPaths.FILE_REQUEST -> {
                val request = runCatching { WearSyncCodec.decodeFileRequest(event.data) }.getOrNull() ?: return
                WearBridge.sendFile(app, event.sourceNodeId, request)
            }
        }
    }

    override fun onDataChanged(events: DataEventBuffer) {
        val app = applicationContext
        for (event in events) {
            if (event.type != DataEvent.TYPE_CHANGED) continue
            if (event.dataItem.uri.path != WearPaths.WATCH) continue
            val payload = DataMapItem.fromDataItem(event.dataItem).dataMap.getByteArray("payload") ?: continue
            val snapshot = runCatching { WearSyncCodec.decodeWatch(payload) }.getOrNull() ?: continue
            WearBridge.executor.execute {
                runCatching { PhoneLibrary.applyWatch(app, snapshot) }
            }
        }
    }
}

object WearBridge {
    val executor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "podavio-wear").apply { isDaemon = true }
        }

    fun install(context: Context) {
        val app = context.applicationContext
        executor.execute { runCatching { pushLibrary(app) } }
        runCatching {
            Wearable.getCapabilityClient(app).addListener(
                { info ->
                    if (info.nodes.isNotEmpty()) {
                        executor.execute { runCatching { pushLibrary(app) } }
                    }
                },
                Uri.parse("wear://*/${WearPaths.WATCH_CAP}"),
                CapabilityClient.FILTER_REACHABLE,
            )
        }
    }

    fun pushLibrary(context: Context) {
        val snapshot = PhoneLibrary.snapshot(context)
        val request = PutDataMapRequest.create(WearPaths.LIBRARY)
        request.dataMap.putByteArray("payload", WearSyncCodec.encodeLibrary(snapshot))
        request.dataMap.putLong("sentAt", snapshot.sentAt)
        Wearable.getDataClient(context).putDataItem(request.asPutDataRequest().setUrgent())
    }

    fun sendFile(context: Context, nodeId: String, request: WearFileRequest) {
        executor.execute {
            val file = PhoneLibrary.downloadFile(context, request.feedUrl, request.guid) ?: return@execute
            runCatching {
                val channel =
                    com.google.android.gms.tasks.Tasks.await(
                        Wearable.getChannelClient(context).openChannel(nodeId, WearPaths.FILE_CHANNEL),
                    )
                Wearable.getChannelClient(context).getOutputStream(channel).continueWith { task ->
                    task.result.use { output ->
                        file.inputStream().use { input -> input.copyTo(output) }
                    }
                    Wearable.getChannelClient(context).close(channel)
                }
            }
        }
    }
}
