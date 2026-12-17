package org.podavio.app

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer

/**
 * Décode un épisode téléchargé en PCM mono 16 bits, en écrivant au fil
 * de l’eau. Les URI `content:` passent par le ContentResolver.
 */
object AudioDecodePlugin {
    const val CHANNEL = "org.podavio.app/audio_decode"

    @Volatile
    private var progressSink: EventChannel.EventSink? = null

    /** Incrémenté à chaque décodage. L’arrêt ne vise que cette valeur. */
    @Volatile
    private var decodeGeneration = 0

    /** Les fils dont le numéro est inférieur ou égal s’arrêtent. */
    @Volatile
    private var cancelledThrough = 0
    private var lastProgressAt = 0L

    /** La lecture en cours : le décodage qui suit un téléchargement reste discret. */
    @Volatile
    var playing: Boolean = false

    @Volatile
    var downloading: Boolean = false

    /** L’écran d’analyse est ouvert au premier plan. */
    @Volatile
    var waiting: Boolean = false

    private var appContext: Context? = null

    private var lastPinAt = 0L

    fun attach(engine: FlutterEngine, context: Context) {
        appContext = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        EventChannel(engine.dartExecutor.binaryMessenger, "$CHANNEL/progress")
            .setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                        progressSink = events
                    }

                    override fun onCancel(arguments: Any?) {
                        progressSink = null
                    }
                },
            )
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "setDecodeLoad") {
                playing = call.argument<Boolean>("playing") == true
                downloading = call.argument<Boolean>("downloading") == true
                waiting = call.argument<Boolean>("waiting") == true
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "thermalStatus") {
                result.success(heatName(readHeat()))
                return@setMethodCallHandler
            }
            if (call.method == "cancelDecode") {
                cancelledThrough = decodeGeneration
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method != "decodeToPcm") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")?.trim().orEmpty()
            val sampleRate = call.argument<Int>("sampleRate") ?: 11025
            val deadlineMs = call.argument<Int>("deadlineMs") ?: 360_000
            val untilBytes = when (val raw = call.argument<Any>("untilBytes")) {
                is Int -> raw.toLong()
                is Long -> raw
                else -> 0L
            }
            if (path.isEmpty()) {
                result.success(null)
                return@setMethodCallHandler
            }
            val generation = ++decodeGeneration
            if (cancelledThrough < generation - 1) cancelledThrough = generation - 1
            // Jamais le thread principal : MediaCodec synchrone y provoque un ANR.
            Thread {
                // Un téléchargement en cours garde la priorité normale, sans
                // les cœurs rapides. Hors de l’écran d’analyse, ou dès que
                // le téléphone chauffe, le fil reste en arrière-plan.
                android.os.Process.setThreadPriority(
                    when (
                        wantedDecodePace(
                            downloading = downloading,
                            playing = playing,
                            waiting = waiting,
                            heat = readHeat(),
                        )
                    ) {
                        DecodePace.NORMAL -> android.os.Process.THREAD_PRIORITY_DEFAULT
                        DecodePace.QUIET -> android.os.Process.THREAD_PRIORITY_BACKGROUND
                        DecodePace.FAST -> android.os.Process.THREAD_PRIORITY_URGENT_AUDIO
                    },
                )
                try {
                    val decoded = decode(
                        context,
                        path,
                        sampleRate,
                        deadlineMs.toLong(),
                        untilBytes,
                        generation,
                    )
                    main.post { result.success(decoded) }
                } catch (error: Exception) {
                    main.post { result.error("decode", error.message, null) }
                }
            }.start()
        }
    }

    private fun decode(
        context: Context,
        path: String,
        targetRate: Int,
        deadlineMs: Long,
        untilBytes: Long,
        generation: Int,
    ): Map<String, Any?>? {
        if (abandoned(generation)) return null
        if (untilBytes > 0L) {
            val growing = File(path)
            if (growing.exists() && growing.length() < untilBytes) {
                return decodeGrowingMp3(
                    growing,
                    targetRate,
                    deadlineMs,
                    untilBytes,
                    generation,
                )
            }
        }
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var outFile: File? = null
        try {
            if (path.startsWith("content:")) {
                extractor.setDataSource(context, Uri.parse(path), null)
            } else {
                extractor.setDataSource(path)
            }
            var track = -1
            var format: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val candidate = extractor.getTrackFormat(index)
                val mime = candidate.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    track = index
                    format = candidate
                    break
                }
            }
            if (track < 0 || format == null) return null
            extractor.selectTrack(track)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: return null
            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()
            outFile = File.createTempFile("podavio-pcm-", ".pcm", context.cacheDir)
            reportPcmPath(outFile.absolutePath)
            FileOutputStream(outFile).use { stream ->
                val writer = PcmWriter(targetRate, stream)
                try {
                if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE) ||
                    format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)
                ) {
                    writer.update(format)
                }
                val info = MediaCodec.BufferInfo()
                var inputDone = false
                var outputDone = false
                var idle = 0
                var emptyReads = 0
                var failed = false
                val deadline = SystemClock.elapsedRealtime() + deadlineMs.coerceAtLeast(1_000)
                var paced: DecodePace? = null
                val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                    format.getLong(MediaFormat.KEY_DURATION)
                } else {
                    0L
                }
                val expected = if (durationUs > 0L) {
                    durationUs * targetRate / 1_000_000L
                } else {
                    0L
                }
                while (!outputDone) {
                    if (abandoned(generation) ||
                        SystemClock.elapsedRealtime() >= deadline
                    ) {
                        failed = true
                        break
                    }
                    paced = paceDecode(paced)
                    var progressed = false
                    if (!inputDone) {
                        val inIndex = codec.dequeueInputBuffer(10_000)
                        if (inIndex >= 0) {
                            val buffer = codec.getInputBuffer(inIndex)
                            if (buffer == null) {
                                codec.queueInputBuffer(inIndex, 0, 0, 0, 0)
                            } else {
                                val size = extractor.readSampleData(buffer, 0)
                                if (size == 0) emptyReads += 1
                                if (size > 0) emptyReads = 0
                                val exhausted = size < 0 || emptyReads >= 8
                                if (exhausted) {
                                    codec.queueInputBuffer(
                                        inIndex,
                                        0,
                                        0,
                                        0,
                                        MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                    )
                                    inputDone = true
                                } else {
                                    codec.queueInputBuffer(
                                        inIndex,
                                        0,
                                        size.coerceAtLeast(0),
                                        extractor.sampleTime.coerceAtLeast(0),
                                        0,
                                    )
                                    extractor.advance()
                                }
                            }
                            progressed = true
                        }
                    }
                    when (val outIndex = codec.dequeueOutputBuffer(info, 10_000)) {
                        MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                        MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            writer.update(codec.outputFormat)
                            progressed = true
                        }
                        else -> {
                            if (outIndex >= 0) {
                                val config = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                                if (!config && info.size > 0) {
                                    codec.getOutputBuffer(outIndex)?.let { buffer ->
                                        writer.write(buffer, info)
                                    }
                                }
                                val end = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                                codec.releaseOutputBuffer(outIndex, false)
                                progressed = true
                                if (end) outputDone = true
                            }
                        }
                    }
                    if (progressed) {
                        idle = 0
                        reportProgress(writer.written, expected, targetRate)
                    } else {
                        idle += 1
                        // 200 essais après la fin d’entrée, 500 si elle n’arrive pas.
                        // Même politique que test/codec_drain_test.dart.
                        if (inputDone && idle > 200) outputDone = true
                        if (!inputDone && idle > 500) {
                            failed = true
                            outputDone = true
                        }
                    }
                }
                writer.finish()
                if (failed || writer.written <= 0L) {
                    forgetPcm(outFile)
                    return null
                }
                markPcmReady(outFile)
                return writer.decoded(outFile.absolutePath, targetRate)
                } finally {
                    writer.close()
                }
            }
        } catch (error: Exception) {
            forgetPcm(outFile)
            throw error
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {
            }
            codec?.release()
            extractor.release()
        }
    }

    /// Décode un MP3 encore en cours d’écriture. Quand la lecture
    /// rattrape le téléchargement, le fil s’endort au lieu de brûler
    /// un cœur. Le fichier fini repasse par MediaExtractor.
    private fun decodeGrowingMp3(
        file: File,
        targetRate: Int,
        deadlineMs: Long,
        untilBytes: Long,
        generation: Int,
    ): Map<String, Any?>? {
        val deadline = SystemClock.elapsedRealtime() + deadlineMs.coerceAtLeast(1_000)
        val input = RandomAccessFile(file, "r")
        val reader = Mp3Reader(input)
        var outFile: File? = null
        var codec: MediaCodec? = null
        try {
            val first = waitFrame(reader, file, untilBytes, deadline, generation)
                ?: return postponedOrNull(
                file,
                untilBytes,
            )
            val header = first.copyOf(4)
            val format = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_MPEG,
                Mp3Frames.sampleRateOf(header),
                Mp3Frames.channelsOf(header),
            )
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16 * 1024)
            val decoder = MediaCodec.createDecoderByType(
                MediaFormat.MIMETYPE_AUDIO_MPEG,
            )
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()
            outFile = File.createTempFile("podavio-pcm-", ".pcm", file.parentFile)
            reportPcmPath(outFile.absolutePath)
            FileOutputStream(outFile).use { stream ->
                val writer = PcmWriter(targetRate, stream)
                try {
                val info = MediaCodec.BufferInfo()
                var pending: ByteArray? = first
                var pts = 0L
                var inputDone = false
                var outputDone = false
                var idle = 0
                var failed = false
                var waiting = false
                var paced: DecodePace? = null
                var lastLength = file.length()
                var lastGrowth = SystemClock.elapsedRealtime()
                while (!outputDone) {
                    if (abandoned(generation) ||
                        SystemClock.elapsedRealtime() >= deadline
                    ) {
                        failed = true
                        break
                    }
                    var progressed = false
                    if (!inputDone) {
                        val length = file.length()
                        if (length != lastLength) {
                            lastLength = length
                            lastGrowth = SystemClock.elapsedRealtime()
                        }
                        paced = paceDecode(paced)
                        // Le lecteur trame par trame reste derrière MediaExtractor.
                        // Si le fichier est fini et qu’on n’en a lu qu’une part,
                        // on s’arrête : l’analyse reprend sur le fichier complet.
                        if (length >= untilBytes && reader.offset * 100 < untilBytes * 80) {
                            writer.close()
                            forgetPcm(outFile)
                            return mapOf("postponed" to true)
                        }
                        val frame = pending
                        if (frame == null) {
                            val next = reader.pullFrame(length)
                            if (next != null) {
                                pending = next
                            } else if (length >= untilBytes) {
                                if (queueEnd(decoder)) {
                                    inputDone = true
                                    progressed = true
                                }
                            } else if (SystemClock.elapsedRealtime() - lastGrowth > 90_000L) {
                                writer.close()
                                forgetPcm(outFile)
                                return mapOf("postponed" to true)
                            } else {
                                waiting = true
                                Thread.sleep(if (playing) 150L else 40L)
                            }
                        }
                        val ready = pending
                        if (ready != null) {
                            val index = decoder.dequeueInputBuffer(10_000)
                            if (index >= 0) {
                                val buffer = decoder.getInputBuffer(index)
                                if (buffer == null) {
                                    decoder.queueInputBuffer(index, 0, 0, 0, 0)
                                } else {
                                    buffer.clear()
                                    buffer.put(ready)
                                    decoder.queueInputBuffer(index, 0, ready.size, pts, 0)
                                    pts += Mp3Frames.samplesOf(ready) * 1_000_000L /
                                        Mp3Frames.sampleRateOf(ready).coerceAtLeast(1)
                                }
                                pending = null
                                progressed = true
                            }
                        }
                    }
                    when (val outIndex = decoder.dequeueOutputBuffer(info, 10_000)) {
                        MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                        MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            writer.update(decoder.outputFormat)
                            progressed = true
                        }
                        else -> {
                            if (outIndex >= 0) {
                                val config = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                                if (!config && info.size > 0) {
                                    decoder.getOutputBuffer(outIndex)?.let { buffer ->
                                        writer.write(buffer, info)
                                    }
                                }
                                val end = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                                decoder.releaseOutputBuffer(outIndex, false)
                                progressed = true
                                if (end) outputDone = true
                            }
                        }
                    }
                    if (progressed) {
                        idle = 0
                        waiting = false
                        reportProgress(writer.written, 0L, targetRate)
                    } else if (waiting) {
                        waiting = false
                    } else {
                        idle += 1
                        if (inputDone && idle > 200) outputDone = true
                        if (!inputDone && idle > 800) {
                            failed = true
                            outputDone = true
                        }
                    }
                }
                writer.finish()
                if (failed || writer.written <= 0L) {
                    forgetPcm(outFile)
                    return null
                }
                markPcmReady(outFile)
                return writer.decoded(outFile.absolutePath, targetRate)
                } finally {
                    writer.close()
                }
            }
        } catch (_: Mp3Rejected) {
            forgetPcm(outFile)
            return mapOf("postponed" to true)
        } catch (error: Exception) {
            forgetPcm(outFile)
            throw error
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {
            }
            codec?.release()
            input.close()
        }
    }

    private fun abandoned(generation: Int) = generation <= cancelledThrough

    private fun waitFrame(
        reader: Mp3Reader,
        file: File,
        untilBytes: Long,
        deadline: Long,
        generation: Int,
    ): ByteArray? {
        var lastLength = -1L
        var lastGrowth = SystemClock.elapsedRealtime()
        while (!abandoned(generation) &&
            SystemClock.elapsedRealtime() < deadline
        ) {
            val length = file.length()
            if (length != lastLength) {
                lastLength = length
                lastGrowth = SystemClock.elapsedRealtime()
            } else if (length < untilBytes &&
                SystemClock.elapsedRealtime() - lastGrowth > 90_000L
            ) {
                return null
            }
            val frame = reader.pullFrame(length)
            if (frame != null) return frame
            if (length >= untilBytes) return null
            Thread.sleep(if (playing) 150L else 40L)
        }
        return null
    }

    private fun postponedOrNull(file: File, untilBytes: Long): Map<String, Any?>? {
        if (file.length() >= untilBytes) return null
        return mapOf("postponed" to true)
    }

    private fun queueEnd(codec: MediaCodec): Boolean {
        val index = codec.dequeueInputBuffer(10_000)
        if (index < 0) return false
        codec.queueInputBuffer(
            index,
            0,
            0,
            0,
            MediaCodec.BUFFER_FLAG_END_OF_STREAM,
        )
        return true
    }

    /// Tant qu’un téléchargement est en cours, le décodage reste à la
    /// priorité normale sur tous les cœurs. Pendant la lecture, même d’un
    /// fichier déjà complet, il reste discret. Les gros cœurs ne sont
    /// repris que devant l’écran d’analyse, et reposés si l’écran éteint
    /// les a déplacés. La chaleur ramène tout de suite au rythme discret.
    private fun paceDecode(applied: DecodePace?): DecodePace {
        val want = wantedDecodePace(
            downloading = downloading,
            playing = playing,
            waiting = waiting,
            heat = readHeat(),
        )
        val now = SystemClock.elapsedRealtime()
        if (applied == want) {
            if (want == DecodePace.FAST && now - lastPinAt >= 2_000L) {
                PcmNative.pinFastCores()
                lastPinAt = now
            }
            return want
        }
        when (want) {
            DecodePace.NORMAL -> {
                android.os.Process.setThreadPriority(
                    android.os.Process.THREAD_PRIORITY_DEFAULT,
                )
                PcmNative.shareCores()
            }
            DecodePace.QUIET -> {
                android.os.Process.setThreadPriority(
                    android.os.Process.THREAD_PRIORITY_BACKGROUND,
                )
                PcmNative.relaxCores()
            }
            DecodePace.FAST -> {
                android.os.Process.setThreadPriority(
                    android.os.Process.THREAD_PRIORITY_URGENT_AUDIO,
                )
                PcmNative.pinFastCores()
                lastPinAt = now
            }
        }
        return want
    }

    private fun readHeat(): AnalysisHeat {
        val context = appContext ?: return AnalysisHeat.COOL
        if (Build.VERSION.SDK_INT < 29) return AnalysisHeat.COOL
        val status = context.getSystemService(PowerManager::class.java)
            ?.currentThermalStatus
            ?: return AnalysisHeat.COOL
        return heatOf(status)
    }

    private fun reportPcmPath(path: String) {
        val sink = progressSink ?: return
        Handler(Looper.getMainLooper()).post {
            if (progressSink !== sink) return@post
            sink.success(mapOf("path" to path))
        }
    }

    private fun markPcmReady(file: File) {
        File(file.absolutePath + ".done").writeText("")
    }

    private fun forgetPcm(file: File?) {
        if (file == null) return
        File(file.absolutePath + ".fail").writeText("")
        file.delete()
        File(file.absolutePath + ".done").delete()
    }

    /// Échantillons déjà écrits, au plus toutes les 400 ms.
    private fun reportProgress(samples: Long, expected: Long, sampleRate: Int) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastProgressAt < 400L) return
        lastProgressAt = now
        val sink = progressSink ?: return
        Handler(Looper.getMainLooper()).post {
            if (progressSink !== sink) return@post
            sink.success(
                mapOf(
                    "samples" to samples,
                    "expected" to expected,
                    "sampleRate" to sampleRate,
                ),
            )
        }
    }
}

/**
 * Mélange vers le mono et rééchantillonne, sans garder le PCM source.
 *
 * La boucle d’échantillons est dans libpcm_convert : un APK debug
 * interprète le Kotlin, et cette interprétation prenait l’essentiel
 * des vingt minutes.
 */
private class PcmWriter(
    private val targetRate: Int,
    stream: FileOutputStream,
) {
    private val out = stream.buffered()
    private val native = PcmNative.create(targetRate)
    private val analysis = if (targetRate == 11025) PcmNative.analysisCreate() else 0L
    private var sink = ByteBuffer.allocateDirect(4096)
    private var scratch = ByteBuffer.allocateDirect(0)
    private var transfer = ByteArray(8192)
    private var closed = false
    var sourceRate = targetRate
        private set
    var channels = 1
        private set
    private var floatPcm = false
    var written = 0L
        private set

    fun update(format: MediaFormat) {
        if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
            sourceRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE).coerceAtLeast(1)
        }
        if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
            channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
        }
        if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
            floatPcm = format.getInteger(MediaFormat.KEY_PCM_ENCODING) ==
                AudioFormat.ENCODING_PCM_FLOAT
        }
    }

    fun write(buffer: ByteBuffer, info: MediaCodec.BufferInfo) {
        val frameBytes = (if (floatPcm) 4 else 2) * channels
        if (frameBytes <= 0 || info.size < frameBytes) return
        val frames = info.size / frameBytes
        val rawSize = frames * frameBytes
        val (src, srcOffset) = directInput(buffer, info.offset, rawSize)
        ensureSink(maxOut(frames))
        val samples = PcmNative.convert(
            native,
            src,
            srcOffset,
            rawSize,
            sourceRate,
            channels,
            floatPcm,
            sink,
        )
        if (samples < 0) error("Conversion PCM impossible")
        take(samples)
    }

    fun finish() {
        ensureSink(8)
        val samples = PcmNative.finish(native, sink)
        if (samples < 0) error("Conversion PCM impossible")
        take(samples)
        out.flush()
    }

    fun close() {
        if (closed) return
        closed = true
        PcmNative.destroy(native)
        PcmNative.analysisDestroy(analysis)
    }

    private fun maxOut(frames: Int): Int {
        val rate = sourceRate.coerceAtLeast(1)
        // Une trame déjà en attente peut encore produire target/source échantillons.
        val extra = targetRate / rate + 8
        val scaled = (frames.toLong() * targetRate / rate).toInt() + extra
        return maxOf(scaled, frames + extra)
    }

    private fun directInput(buffer: ByteBuffer, offset: Int, rawSize: Int): Pair<ByteBuffer, Int> {
        if (buffer.isDirect) return buffer to offset
        if (scratch.capacity() < rawSize) scratch = ByteBuffer.allocateDirect(rawSize)
        val dup = buffer.duplicate()
        dup.position(offset)
        dup.limit(offset + rawSize)
        scratch.clear()
        scratch.put(dup)
        return scratch to 0
    }

    private fun ensureSink(samples: Int) {
        val need = samples * 2
        if (need <= sink.capacity()) return
        var cap = sink.capacity().coerceAtLeast(4096)
        while (cap < need) cap *= 2
        sink = ByteBuffer.allocateDirect(cap)
    }

    private fun take(samples: Int) {
        if (samples <= 0) return
        val nbytes = samples * 2
        if (transfer.size < nbytes) transfer = ByteArray(nbytes)
        sink.position(0)
        sink.limit(nbytes)
        sink.get(transfer, 0, nbytes)
        out.write(transfer, 0, nbytes)
        written += samples.toLong()
        if (analysis != 0L) PcmNative.analysisAdd(analysis, transfer, nbytes)
    }

    /// Empreinte et log-mel des échantillons déjà écrits. Vide si le cœur
    /// n’a pas pu démarrer : Dart reprend alors le calcul.
    fun decoded(path: String, rate: Int): Map<String, Any?> {
        val map = linkedMapOf<String, Any?>(
            "path" to path,
            "sampleRate" to rate,
            "samples" to written,
            "durationMs" to written * 1000L / rate.coerceAtLeast(1),
        )
        if (analysis == 0L) return map
        val native = PcmNative.analysisFinish(analysis) ?: return map
        map["fingerprint"] = native.fingerprint
        map["fingerprintMs"] = native.fingerprintMs
        map["logMelMs"] = native.logMelMs
        if (native.logMel != null) map["logMel"] = native.logMel
        return map
    }
}

private object PcmNative {
    init {
        System.loadLibrary("pcm_convert")
    }

    @JvmStatic
    external fun create(targetRate: Int): Long

    @JvmStatic
    external fun convert(
        handle: Long,
        input: ByteBuffer,
        offset: Int,
        size: Int,
        sourceRate: Int,
        channels: Int,
        floatPcm: Boolean,
        output: ByteBuffer,
    ): Int

    @JvmStatic
    external fun finish(handle: Long, output: ByteBuffer): Int

    @JvmStatic
    external fun destroy(handle: Long)

    @JvmStatic
    external fun pinFastCores()

    @JvmStatic
    external fun shareCores()

    @JvmStatic
    external fun relaxCores()

    @JvmStatic
    external fun analysisCreate(): Long

    @JvmStatic
    external fun analysisAdd(handle: Long, bytes: ByteArray, length: Int)

    @JvmStatic
    external fun analysisFinish(handle: Long): NativeAnalysis?

    @JvmStatic
    external fun analysisDestroy(handle: Long)
}

/** Octets d’empreinte et de log-mel, produits pendant le décodage. */
class NativeAnalysis(
    val fingerprint: ByteArray,
    val logMel: ByteArray?,
    val fingerprintMs: Int,
    val logMelMs: Int,
)
