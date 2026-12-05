package fr.podavio.podavio

import java.io.RandomAccessFile

/** Le flux n’est pas un MP3 exploitable. L’analyse reprendra sur le fichier fini. */
internal class Mp3Rejected : Exception()

/** Taille d’une trame MPEG layer 3, en-tête compris. 0 si l’en-tête est invalide. */
internal object Mp3Frames {
    private val mpeg1Bitrate = intArrayOf(
        0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0,
    )
    private val mpeg2Bitrate = intArrayOf(
        0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0,
    )

    fun length(header: ByteArray): Int {
        if (header.size < 4) return 0
        val b0 = header[0].toInt() and 0xFF
        val b1 = header[1].toInt() and 0xFF
        val b2 = header[2].toInt() and 0xFF
        if (b0 != 0xFF || b1 and 0xE0 != 0xE0) return 0
        val version = b1 shr 3 and 0x3
        val layer = b1 shr 1 and 0x3
        if (version == 1 || layer != 1) return 0
        val bitrateIndex = b2 shr 4 and 0xF
        val sampleIndex = b2 shr 2 and 0x3
        val padding = b2 shr 1 and 0x1
        if (bitrateIndex == 0 || bitrateIndex == 15 || sampleIndex == 3) return 0
        val mpeg1 = version == 3
        val bitrate = (if (mpeg1) mpeg1Bitrate else mpeg2Bitrate)[bitrateIndex] * 1000
        val sampleRate = sampleRate(version, sampleIndex)
        if (sampleRate <= 0 || bitrate <= 0) return 0
        val base = if (mpeg1) 144 * bitrate / sampleRate else 72 * bitrate / sampleRate
        return base + padding
    }

    fun sampleRateOf(header: ByteArray): Int {
        val version = header[1].toInt() shr 3 and 0x3
        val sampleIndex = header[2].toInt() shr 2 and 0x3
        return sampleRate(version, sampleIndex)
    }

    fun channelsOf(header: ByteArray): Int {
        val mode = header[3].toInt() shr 6 and 0x3
        return if (mode == 3) 1 else 2
    }

    fun samplesOf(header: ByteArray): Int {
        val version = header[1].toInt() shr 3 and 0x3
        return if (version == 3) 1152 else 576
    }

    private fun sampleRate(version: Int, index: Int): Int {
        val rates = when (version) {
            3 -> intArrayOf(44100, 48000, 32000)
            2 -> intArrayOf(22050, 24000, 16000)
            else -> intArrayOf(11025, 12000, 8000)
        }
        if (index < 0 || index >= rates.size) return 0
        return rates[index]
    }
}

/**
 * Lit un MP3 qui grandit encore. [pullFrame] rend null tant que la
 * prochaine trame n’est pas entièrement sur le disque.
 */
internal class Mp3Reader(private val file: RandomAccessFile) {
    var offset = 0L
        private set
    private var prepared = false
    private val window = ByteArray(64 * 1024)
    private var windowStart = -1L
    private var windowSize = 0

    fun pullFrame(available: Long): ByteArray? {
        if (!prepare(available)) return null
        var skipped = 0
        while (true) {
            if (available - offset < 4) return null
            val header = readAt(offset, 4) ?: return null
            val length = Mp3Frames.length(header)
            if (length <= 0) {
                offset += 1
                skipped += 1
                if (skipped > 4096) throw Mp3Rejected()
                continue
            }
            if (available - offset < length) return null
            val frame = readAt(offset, length) ?: return null
            offset += length
            return frame
        }
    }

    private fun prepare(available: Long): Boolean {
        if (prepared) return true
        if (available - offset < 3) return false
        val marker = readAt(offset, 3) ?: return false
        val id3 = marker[0] == 'I'.code.toByte() &&
            marker[1] == 'D'.code.toByte() &&
            marker[2] == '3'.code.toByte()
        if (!id3) {
            prepared = true
            return true
        }
        if (available - offset < 10) return false
        val header = readAt(offset, 10) ?: return false
        var size = synchsafe(header)
        if (header[5].toInt() and 0x10 != 0) size += 10
        val end = offset + 10 + size
        if (available < end) return false
        offset = end
        prepared = true
        return true
    }

    private fun synchsafe(header: ByteArray): Int {
        var size = 0
        for (index in 6 until 10) {
            size = size shl 7 or (header[index].toInt() and 0x7F)
        }
        return size
    }

    private fun readAt(at: Long, length: Int): ByteArray? {
        if (length <= 0) return null
        if (windowStart >= 0 &&
            at >= windowStart &&
            at + length <= windowStart + windowSize
        ) {
            val start = (at - windowStart).toInt()
            return window.copyOfRange(start, start + length)
        }
        val available = file.length()
        if (available < at + length) return null
        val want = minOf(window.size.toLong(), available - at).toInt()
        file.seek(at)
        var read = 0
        while (read < want) {
            val n = file.read(window, read, want - read)
            if (n < 0) break
            read += n
        }
        if (read < length) return null
        windowStart = at
        windowSize = read
        return window.copyOfRange(0, length)
    }
}
