package com.studionova.studio_nova

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import io.flutter.plugin.common.EventChannel
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

enum class AudioMode {
    STOPPED,
    IDLE_WAKEWORD,
    LIVE_STREAMING
}

/**
 * Manages duplex Android audio capture (16kHz PCM16), offline openWakeWord inference,
 * 24kHz PCM16 streaming playback with instant barge-in flush, and local TTS cues.
 */
class VoiceAudioEngine(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mode = AtomicReference(AudioMode.STOPPED)
    private val muted = AtomicBoolean(false)
    private val running = AtomicBoolean(false)

    @Volatile
    private var wakeThreshold: Float = 0.78f

    @Volatile
    private var wakeWordEnabled: Boolean = true

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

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

    fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun setWakeThreshold(threshold: Float) {
        wakeThreshold = threshold.coerceIn(0.35f, 0.98f)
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

    fun playPcm24k(bytes: ByteArray) {
        if (muted.get() || bytes.isEmpty()) return
        val track = ensurePlaybackTrack() ?: return
        if (track.playState != AudioTrack.PLAYSTATE_PLAYING) {
            track.play()
        }
        track.write(bytes, 0, bytes.size)
    }

    @Synchronized
    fun flushPlayback() {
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

    @SuppressLint("MissingPermission")
    private fun ensureCaptureLoop() {
        if (running.get()) return
        val sampleRate = 16000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val bufBytes = maxOf(minBuf, 1280 * 2 * 4)
        val rec = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            bufBytes
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            emitEvent(mapOf("type" to "error", "message" to "Microphone initialization failed."))
            rec.release()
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
            val shortChunk = ShortArray(1280) // 80ms @ 16kHz
            val byteBuf = ByteBuffer.allocate(shortChunk.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            var tick = 0
            while (running.get()) {
                val read = rec.read(shortChunk, 0, shortChunk.size)
                if (read <= 0) continue
                if (muted.get()) continue

                tick++
                if (tick % 3 == 0) {
                    var sumAbs = 0L
                    for (i in 0 until read) {
                        val v = shortChunk[i].toInt()
                        sumAbs += if (v < 0) -v else v
                    }
                    val level = (sumAbs.toFloat() / (read * 6000f)).coerceIn(0f, 1f)
                    emitEvent(mapOf("type" to "mic_level", "level" to level.toDouble()))
                }

                when (mode.get()) {
                    AudioMode.IDLE_WAKEWORD -> {
                        if (!wakeWordEnabled) continue
                        val detector = wakeDetector ?: continue
                        val slice = if (read == shortChunk.size) shortChunk else shortChunk.copyOf(read)
                        val (score, triggered) = detector.processChunk(slice, wakeThreshold)
                        if (triggered) {
                            emitEvent(mapOf("type" to "wake_word", "score" to score.toDouble()))
                        }
                    }
                    AudioMode.LIVE_STREAMING -> {
                        byteBuf.clear()
                        for (i in 0 until read) {
                            byteBuf.putShort(shortChunk[i])
                        }
                        val pcmBytes = ByteArray(read * 2)
                        byteBuf.flip()
                        byteBuf.get(pcmBytes)
                        emitEvent(mapOf("type" to "audio_chunk", "data" to pcmBytes))
                    }
                    AudioMode.STOPPED -> Unit
                }
            }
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
            .setBufferSizeInBytes(maxOf(minBuf, 24000))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        audioTrack = track
        return track
    }

    private fun releaseRecorder() {
        try { aec?.release() } catch (_: Exception) {}
        try { ns?.release() } catch (_: Exception) {}
        aec = null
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

    private fun emitEvent(event: Map<String, Any>) {
        mainHandler.post {
            eventSink?.success(event)
        }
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
