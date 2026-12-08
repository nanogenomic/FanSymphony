package com.nanogenomic.fansymphony.audio

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import kotlin.math.max

/**
 * 48 kHz mono PCM16 microphone capture with a lock-protected ring buffer and
 * per-chunk callback. The DSP engine consumes [latestSamples] on demand; the
 * chunk listener lets the UI show live level/waterfall updates.
 *
 * Caller must hold RECORD_AUDIO permission (see MainActivity).
 */
class AndroidMicCapture(private val sampleRate: Int = 48000) {

    /** 8 seconds of mono float ring buffer. */
    private val ringCapacity = sampleRate * 8
    private val ring = FloatArray(ringCapacity)
    private var ringWrite = 0
    private var ringCount = 0
    private val lock = Any()

    @Volatile
    var running: Boolean = false
        private set

    /** Invoked on the capture thread with each decoded PCM chunk (mono floats). */
    var chunkListener: ((FloatArray) -> Unit)? = null

    private var recordThread: Thread? = null

    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        if (running) return true
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuf <= 0) return false
        val record = AudioRecord(
            MediaRecorder.AudioSource.MIC,
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            max(minBuf, minBuf * 4)
        )
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            return false
        }
        synchronized(lock) {
            ringWrite = 0
            ringCount = 0
        }
        running = true
        val pcm = ShortArray(max(minBuf, 4800))
        record.startRecording()
        recordThread = Thread {
            try {
                while (running) {
                    val n = record.read(pcm, 0, pcm.size)
                    if (n <= 0) continue
                    val chunk = FloatArray(n) { pcm[it] / 32768.0f }
                    push(chunk)
                    chunkListener?.invoke(chunk)
                }
            } finally {
                try {
                    record.stop()
                } finally {
                    record.release()
                }
            }
        }.apply { isDaemon = true; name = "fansymphony-mic" }
        recordThread?.start()
        return true
    }

    fun stop() {
        running = false
        recordThread?.join(500)
        recordThread = null
    }

    private fun push(chunk: FloatArray) {
        synchronized(lock) {
            for (v in chunk) {
                ring[ringWrite] = v
                ringWrite = (ringWrite + 1) % ringCapacity
            }
            ringCount = minOf(ringCount + chunk.size, ringCapacity)
        }
    }

    /** Most recent [seconds] of audio, oldest-first (zero-padded if short). */
    fun latestSamples(seconds: Float): FloatArray {
        val want = (seconds * sampleRate).toInt().coerceIn(1, ringCapacity)
        synchronized(lock) {
            val out = FloatArray(want)
            val avail = minOf(want, ringCount)
            // Read backwards from the write cursor.
            var src = (ringWrite - 1 + ringCapacity) % ringCapacity
            for (i in avail - 1 downTo 0) {
                out[i] = ring[src]
                src = (src - 1 + ringCapacity) % ringCapacity
            }
            return out
        }
    }
}