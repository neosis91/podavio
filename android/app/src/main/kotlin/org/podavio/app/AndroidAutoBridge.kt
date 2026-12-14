package org.podavio.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/**
 * Pont MethodChannel entre Flutter et [PodavioMediaBrowserService].
 *
 * - [CHANNEL_TO_DART] : natif → Flutter (browse / commandes)
 * - [CHANNEL_TO_HOST] : Flutter → natif (état de lecture, catalogue prêt)
 *
 * Android Auto peut se connecter sans activité. Dans ce cas le service
 * démarre le même moteur que l’écran du téléphone, pour que la bibliothèque,
 * la lecture et les téléchargements existent déjà.
 */
object AndroidAutoBridge {
    const val CHANNEL_TO_DART = "org.podavio.app/android_auto"
    const val CHANNEL_TO_HOST = "org.podavio.app/android_auto_host"
    const val ENGINE_ID = "podavio_engine"

    private const val TAG = "PodavioAuto"
    private const val READY_TIMEOUT_MS = 25_000L

    private val main = Handler(Looper.getMainLooper())

    @Volatile
    private var service: PodavioMediaBrowserService? = null

    @Volatile
    var dartReady: Boolean = false
        private set

    private val pendingReady = mutableListOf<(Boolean) -> Unit>()

    val isConnected: Boolean
        get() = service != null

    fun registerService(service: PodavioMediaBrowserService) {
        this.service = service
    }

    fun unregisterService(service: PodavioMediaBrowserService) {
        if (this.service === service) this.service = null
    }

    fun onEngineGone() {
        dartReady = false
        service?.clearChannel()
    }

    fun attach(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_TO_HOST)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        markReady()
                        result.success(null)
                    }
                    "updatePlaybackState" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<*, *>
                        if (args != null) {
                            service?.applyPlaybackState(args)
                            runCatching { WearPlaybackFanout.dispatch?.invoke(args) }
                        }
                        result.success(null)
                    }
                    "notifyChildren" -> {
                        val parentId = call.arguments as? String
                        if (!parentId.isNullOrBlank()) {
                            service?.refreshChildren(parentId)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Démarre le moteur s’il n’existe pas, puis appelle [onReady] sur le fil
     * principal quand Dart a enregistré le catalogue.
     */
    fun whenReady(context: Context, onReady: (Boolean) -> Unit) {
        main.post {
            val cached = FlutterEngineCache.getInstance().get(ENGINE_ID)
            if (dartReady && cached != null) {
                onReady(true)
                return@post
            }
            if (!ensureEngine(context.applicationContext)) {
                onReady(false)
                return@post
            }
            if (dartReady) {
                onReady(true)
                return@post
            }
            pendingReady.add(onReady)
            main.postDelayed({
                if (pendingReady.remove(onReady)) onReady(false)
            }, READY_TIMEOUT_MS)
        }
    }

    private fun markReady() {
        dartReady = true
        val waiters = pendingReady.toList()
        pendingReady.clear()
        for (waiter in waiters) waiter(true)
    }

    private fun ensureEngine(context: Context): Boolean {
        val cache = FlutterEngineCache.getInstance()
        if (cache.get(ENGINE_ID) != null) return true
        return try {
            val args = mutableListOf<String>()
            if (MaliRenderer.disablesImpeller()) {
                args += FlutterShellArgs.ARG_DISABLE_IMPELLER
            }
            val engine = FlutterEngine(context, args.toTypedArray())
            cache.put(ENGINE_ID, engine)
            attach(engine)
            NearbySharePlugin.attach(engine, context)
            AudioDecodePlugin.attach(engine, context)
            WebCompanionPlugin.attach(engine, context)
            AnalysisPlugin.attach(engine, context)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(),
            )
            Log.i(TAG, "Moteur démarré pour Android Auto")
            true
        } catch (error: Exception) {
            Log.e(TAG, "Démarrage du moteur", error)
            cache.remove(ENGINE_ID)
            false
        }
    }
}
