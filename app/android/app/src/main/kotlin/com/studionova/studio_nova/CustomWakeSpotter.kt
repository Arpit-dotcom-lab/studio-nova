package com.studionova.studio_nova

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import kotlin.math.min

/**
 * On-device speech wake-word spotter for any custom assistant name (e.g. "Jennifer").
 * Stops cleanly before VoiceAudioEngine takes over the microphone for Gemini Live.
 */
class CustomWakeSpotter(
    private val context: Context,
    private val onWakeMatched: (trailingCommand: String?) -> Unit
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var active = false
    private var targetName = "nova"
    private var restartRunnable: Runnable? = null
    private var partialTriggerRunnable: Runnable? = null
    private var lastPartialMatchText: String? = null

    fun start(assistantName: String) {
        val cleaned = assistantName.trim().lowercase()
        if (cleaned.isEmpty()) return
        mainHandler.post {
            targetName = cleaned
            active = true
            startListeningCycle()
        }
    }

    fun stop() {
        mainHandler.post {
            active = false
            restartRunnable?.let { mainHandler.removeCallbacks(it) }
            partialTriggerRunnable?.let { mainHandler.removeCallbacks(it) }
            restartRunnable = null
            partialTriggerRunnable = null
            lastPartialMatchText = null
            destroyRecognizer()
        }
    }

    private fun destroyRecognizer() {
        try {
            recognizer?.stopListening()
        } catch (_: Exception) {}
        try {
            recognizer?.cancel()
        } catch (_: Exception) {}
        try {
            recognizer?.destroy()
        } catch (_: Exception) {}
        recognizer = null
    }

    private fun startListeningCycle() {
        if (!active) return
        destroyRecognizer()

        val rec = createBestRecognizer() ?: return
        recognizer = rec
        rec.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) = Unit
            override fun onBeginningOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) = Unit
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onEndOfSpeech() = Unit
            override fun onEvent(eventType: Int, params: Bundle?) = Unit

            override fun onError(error: Int) {
                if (!active) return
                val delayMs = when (error) {
                    SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> 600L
                    SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> 3000L
                    else -> 320L
                }
                scheduleRestart(delayMs)
            }

            override fun onPartialResults(partialResults: Bundle?) {
                if (!active) return
                val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION) ?: return
                val best = matches.firstOrNull { extractTrailingIfMatched(it, targetName).matched } ?: return
                lastPartialMatchText = best
                // Give user 450ms to finish a quick phrase right after their wake name
                partialTriggerRunnable?.let { mainHandler.removeCallbacks(it) }
                val r = Runnable {
                    if (!active) return@Runnable
                    val snapshot = lastPartialMatchText ?: return@Runnable
                    val res = extractTrailingIfMatched(snapshot, targetName)
                    if (res.matched) {
                        triggerAndPause(res.trailingCommand)
                    }
                }
                partialTriggerRunnable = r
                mainHandler.postDelayed(r, 450L)
            }

            override fun onResults(results: Bundle?) {
                if (!active) return
                partialTriggerRunnable?.let { mainHandler.removeCallbacks(it) }
                val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION) ?: emptyList()
                for (text in matches) {
                    val res = extractTrailingIfMatched(text, targetName)
                    if (res.matched) {
                        triggerAndPause(res.trailingCommand)
                        return
                    }
                }
                scheduleRestart(180L)
            }
        })

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 1500L)
        }

        silenceBeepBriefly()
        try {
            rec.startListening(intent)
        } catch (_: Exception) {
            scheduleRestart(800L)
        }
    }

    private fun createBestRecognizer(): SpeechRecognizer? {
        return try {
            if (Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) {
                SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            } else if (SpeechRecognizer.isRecognitionAvailable(context)) {
                SpeechRecognizer.createSpeechRecognizer(context)
            } else {
                null
            }
        } catch (_: Exception) {
            if (SpeechRecognizer.isRecognitionAvailable(context)) {
                SpeechRecognizer.createSpeechRecognizer(context)
            } else {
                null
            }
        }
    }

    private fun silenceBeepBriefly() {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        try {
            am.adjustStreamVolume(AudioManager.STREAM_NOTIFICATION, AudioManager.ADJUST_MUTE, 0)
            mainHandler.postDelayed({
                try {
                    am.adjustStreamVolume(AudioManager.STREAM_NOTIFICATION, AudioManager.ADJUST_UNMUTE, 0)
                } catch (_: Exception) {}
            }, 260L)
        } catch (_: Exception) {}
    }

    private fun scheduleRestart(delayMs: Long) {
        restartRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { startListeningCycle() }
        restartRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun triggerAndPause(trailingCommand: String?) {
        active = false
        restartRunnable?.let { mainHandler.removeCallbacks(it) }
        partialTriggerRunnable?.let { mainHandler.removeCallbacks(it) }
        destroyRecognizer()
        onWakeMatched(trailingCommand)
    }

    private data class MatchOutcome(val matched: Boolean, val trailingCommand: String?)

    private fun extractTrailingIfMatched(spoken: String, wakeName: String): MatchOutcome {
        val normalized = spoken.lowercase().replace(Regex("[^a-z0-9\\s]"), " ").replace(Regex("\\s+"), " ").trim()
        if (normalized.isEmpty()) return MatchOutcome(false, null)

        val targetTokens = wakeName.split(" ").filter { it.isNotEmpty() }
        if (targetTokens.isEmpty()) return MatchOutcome(false, null)

        val words = normalized.split(" ").filter { it.isNotEmpty() }
        if (targetTokens.size == 1) {
            val target = targetTokens[0]
            for (i in words.indices) {
                val w = words[i]
                val maxDist = if (target.length >= 6) 2 else if (target.length >= 4) 1 else 0
                if (w == target || levenshtein(w, target) <= maxDist) {
                    val tail = words.drop(i + 1).joinToString(" ").trim()
                    return MatchOutcome(true, tail.ifEmpty { null })
                }
            }
        } else if (normalized.contains(wakeName)) {
            val idx = normalized.indexOf(wakeName)
            val tail = normalized.substring(idx + wakeName.length).trim()
            return MatchOutcome(true, tail.ifEmpty { null })
        }
        return MatchOutcome(false, null)
    }

    private fun levenshtein(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        val prev = IntArray(b.length + 1) { it }
        val curr = IntArray(b.length + 1)
        for (i in a.indices) {
            curr[0] = i + 1
            for (j in b.indices) {
                val cost = if (a[i] == b[j]) 0 else 1
                curr[j + 1] = min(min(curr[j] + 1, prev[j + 1] + 1), prev[j] + cost)
            }
            System.arraycopy(curr, 0, prev, 0, curr.size)
        }
        return prev[b.length]
    }
}
