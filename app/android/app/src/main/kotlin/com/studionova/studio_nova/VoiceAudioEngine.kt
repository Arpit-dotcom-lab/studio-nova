package com.studionova.studio_nova

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.math.sqrt

enum class AudioMode {
    STOPPED,
    IDLE_WAKEWORD,
    LIVE_STREAMING
}

/**
 * Low-latency duplex Android audio engine.
 * - Captures 16kHz PCM16 with adaptive low-volume boost and echo-gating during speaker output.
 * - Streams live chunks directly via [onLivePcmBytes] on the capture thread (zero UI thread round-trip).
 * - Plays 24kHz PCM16 audio via [AudioTrack] with instant barge-in flush.
 */
class VoiceAudioEngine(
    private val context: Context,
    private val onEvent: (Map<String, Any>) -> Unit,
    private val onLivePcmBytes: (ByteArray) -> Unit
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mode = AtomicReference(AudioMode.STOPPED)
    private val muted = AtomicBoolean(false)
    private val running = AtomicBoolean(false)
    private val lastSpeakerWriteMs = AtomicLong(0L)
    private val playbackEpoch = AtomicInteger(0)

    @Volatile
    private var wakeThreshold: Float = 0.50f

    @Volatile
    private var wakeWordEnabled: Boolean = true

    // Smooth continuous AGC gain (never abrupt 80ms step-jumps that distort openWakeWord)
    private var smoothGain: Float = 1.4f
    // Rolling 2.2s circular ring of 16kHz PCM16 bytes so post-wake speech is never clipped while WS connects
    private val preRollLock = Any()
    private val preRollChunks = ArrayDeque<ByteArray>()
    private val maxPreRollChunks = 28 // 28 * 80ms = ~2.24 seconds

    private var wakeDetector: WakeWordDetector? = null
    private var captureThread: Thread? = null
    private var audioRecord: AudioRecord? = null
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var audioTrack: AudioTrack? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false

    init {
        tts = TextToSpeech(context) { status ->
            if (status == TextToSpeech.SUCCESS) {
                tts?.language = Locale.US
                ttsReady = true
            }
        }
    }

    fun getMode(): AudioMode = mode.get()
    fun isMuted(): Boolean = muted.get()

    fun setWakeThreshold(threshold: Float) {
        wakeThreshold = threshold.coerceIn(0.25f, 0.90f)
    }

    fun drainPreRollPcm(): List<ByteArray> {
        synchronized(preRollLock) {
            val copy = preRollChunks.toList()
            preRollChunks.clear()
            return copy
        }
    }

    fun setWakeWordEnabled(enabled: Boolean) {
        wakeWordEnabled = enabled
    }

    fun setMuted(isMuted: Boolean) {
        muted.set(isMuted)
        if (isMuted) {
            flushPlayback()
        }
    }

    fun speakCue(text: String) {
        if (!ttsReady || muted.get()) return
        lastSpeakerWriteMs.set(System.currentTimeMillis() + 500)
        mainHandler.post {
            tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "nova_cue_${System.currentTimeMillis()}")
        }
    }

    @Synchronized
    fun startIdleWakeWord() {
        if (wakeDetector == null) {
            wakeDetector = WakeWordDetector(context)
        }
        wakeDetector?.reset()
        mode.set(AudioMode.IDLE_WAKEWORD)
        ensureCaptureLoop()
    }

    @Synchronized
    fun startLiveStreaming() {
        ensurePlaybackTrack()
        mode.set(AudioMode.LIVE_STREAMING)
        ensureCaptureLoop()
    }

    @Synchronized
    fun stopAll() {
        mode.set(AudioMode.STOPPED)
        running.set(false)
        try { captureThread?.join(500) } catch (_: Exception) {}
        captureThread = null
        releaseRecorder()
        releasePlayer()
    }

    fun currentPlaybackEpoch(): Int = playbackEpoch.get()

    fun playPcm24k(bytes: ByteArray, epoch: Int = playbackEpoch.get()) {
        if (muted.get() || bytes.isEmpty() || epoch != playbackEpoch.get()) return
        val track = ensurePlaybackTrack() ?: return
        if (track.playState != AudioTrack.PLAYSTATE_PLAYING) {
            track.play()
        }
        var offset = 0
        val sliceSize = 2400
        while (offset < bytes.size) {
            if (muted.get() || epoch != playbackEpoch.get()) return
            val len = minOf(sliceSize, bytes.size - offset)
            lastSpeakerWriteMs.set(System.currentTimeMillis())
            track.write(bytes, offset, len)
            offset += len
        }
    }

    fun flushPlayback() {
        playbackEpoch.incrementAndGet()
        lastSpeakerWriteMs.set(0L)
        synchronized(this) {
            try {
                tts?.stop()
            } catch (_: Exception) {}
            try {
                audioTrack?.let { track ->
                    if (track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                        track.pause()
                    }
                    track.flush()
                }
            } catch (_: Exception) {
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun ensureCaptureLoop() {
        if (running.get()) return
        val sampleRate = 16000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val bufBytes = maxOf(minBuf, 640 * 2 * 6)

        val rec = createAudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, sampleRate, bufBytes)
            ?: createAudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, sampleRate, bufBytes)
            ?: createAudioRecord(MediaRecorder.AudioSource.MIC, sampleRate, bufBytes)

        if (rec == null || rec.state != AudioRecord.STATE_INITIALIZED) {
            onEvent(mapOf("type" to "error", "message" to "Microphone initialization failed."))
            rec?.release()
            return
        }

        if (AcousticEchoCanceler.isAvailable()) {
            aec = AcousticEchoCanceler.create(rec.audioSessionId)?.apply { enabled = true }
        }
        if (NoiseSuppressor.isAvailable()) {
            ns = NoiseSuppressor.create(rec.audioSessionId)?.apply { enabled = true }
        }

        audioRecord = rec
        running.set(true)
        rec.startRecording()

        captureThread = thread(start = true, name = "NovaAudioCapture") {
            val shortChunk = ShortArray(640) // 40ms @ 16kHz for smooth low-latency streaming
            val boostedChunk = ShortArray(640)
            val wakeAccum = ShortArray(1280)
            var wakeAccumCount = 0
            val byteBuf = ByteBuffer.allocate(shortChunk.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            var tick = 0
            var bargeInSpeechStreak = 0

            while (running.get()) {
                val read = rec.read(shortChunk, 0, shortChunk.size)
                if (read <= 0) continue
                if (muted.get()) continue

                var sumSq = 0.0
                var peak = 0
                for (i in 0 until read) {
                    val s = shortChunk[i].toInt()
                    val abs = if (s < 0) -s else s
                    if (abs > peak) peak = abs
                    sumSq += s.toDouble() * s.toDouble()
                }
                val rms = sqrt(sumSq / read)

                val speakerActive = (System.currentTimeMillis() - lastSpeakerWriteMs.get()) < 260L
                val aecEnabled = aec?.enabled == true
                val isLowResidual = speakerActive && rms < (if (aecEnabled) 320.0 else 480.0)

                // Instant client-side barge-in: if user speaks clearly over NOVA for >= 80ms, stop speaker NOW
                if (mode.get() == AudioMode.LIVE_STREAMING && speakerActive && rms >= 720.0) {
                    bargeInSpeechStreak++
                    if (bargeInSpeechStreak >= 2) {
                        bargeInSpeechStreak = 0
                        flushPlayback()
                        onEvent(mapOf("type" to "barge_in"))
                    }
                } else {
                    bargeInSpeechStreak = 0
                }

                // Smooth exponential AGC (never cuts normal human interruption speech to zero!)
                val desiredGain = when {
                    peak < 40 -> 1.4f
                    peak < 2500 -> minOf(3.0f, 9000f / maxOf(peak, 400))
                    peak < 8000 -> 1.4f
                    else -> 1.0f
                }
                smoothGain = smoothGain * 0.85f + desiredGain * 0.15f
                val activeGain = if (isLowResidual) 0.2f else smoothGain

                for (i in 0 until read) {
                    val scaled = (shortChunk[i] * activeGain).toInt()
                    boostedChunk[i] = scaled.coerceIn(-32767, 32767).toShort()
                }

                tick++
                if (tick % 4 == 0) {
                    val visualLevel = if (isLowResidual) 0.05f else ((rms * activeGain) / 3600.0).toFloat().coerceIn(0f, 1f)
                    onEvent(mapOf("type" to "mic_level", "level" to visualLevel.toDouble()))
                }

                byteBuf.clear()
                for (i in 0 until read) {
                    byteBuf.putShort(boostedChunk[i])
                }
                val pcmBytes = ByteArray(read * 2)
                byteBuf.flip()
                byteBuf.get(pcmBytes)

                when (mode.get()) {
                    AudioMode.IDLE_WAKEWORD -> {
                        if (!wakeWordEnabled || isLowResidual) continue
                        synchronized(preRollLock) {
                            preRollChunks.addLast(pcmBytes)
                            while (preRollChunks.size > maxPreRollChunks * 2) {
                                preRollChunks.removeFirst()
                            }
                        }
                        val detector = wakeDetector ?: continue
                        var idx = 0
                        while (idx < read) {
                            val space = wakeAccum.size - wakeAccumCount
                            val copyLen = minOf(space, read - idx)
                            System.arraycopy(boostedChunk, idx, wakeAccum, wakeAccumCount, copyLen)
                            wakeAccumCount += copyLen
                            idx += copyLen
                            if (wakeAccumCount == wakeAccum.size) {
                                wakeAccumCount = 0
                                val (score, triggered) = detector.processChunk(wakeAccum, wakeThreshold)
                                // Require clear vocal energy (>= 110 RMS) so faint room hum doesn't wake while sleeping
                                if (triggered && rms >= 110.0) {
                                    onEvent(mapOf("type" to "wake_word", "score" to score.toDouble()))
                                }
                            }
                        }
                    }
                    AudioMode.LIVE_STREAMING -> {
                        onLivePcmBytes(pcmBytes)
                    }
                    AudioMode.STOPPED -> Unit
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun createAudioRecord(source: Int, sampleRate: Int, bufBytes: Int): AudioRecord? {
        return try {
            val rec = AudioRecord(
                source,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bufBytes
            )
            if (rec.state == AudioRecord.STATE_INITIALIZED) rec else {
                rec.release()
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun ensurePlaybackTrack(): AudioTrack? {
        val existing = audioTrack
        if (existing != null && existing.state == AudioTrack.STATE_INITIALIZED) {
            return existing
        }
        val sampleRate = 24000
        val minBuf = AudioTrack.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setBufferSizeInBytes(maxOf(minBuf, 4800))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        audioTrack = track
        return track
    }

    private fun releaseRecorder() {
        try { aec?.release() } catch (_: Exception) {}
        aec = null
        try { ns?.release() } catch (_: Exception) {}
        ns = null
        try {
            audioRecord?.stop()
        } catch (_: Exception) {}
        try {
            audioRecord?.release()
        } catch (_: Exception) {}
        audioRecord = null
    }

    private fun releasePlayer() {
        try {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.release()
        } catch (_: Exception) {}
        audioTrack = null
    }

    fun destroy() {
        stopAll()
        wakeDetector?.close()
        wakeDetector = null
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Exception) {}
        tts = null
    }
}
