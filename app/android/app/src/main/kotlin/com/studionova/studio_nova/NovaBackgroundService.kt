package com.studionova.studio_nova

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Persistent foreground microphone service so Nova stays listening in the background
 * even after the user swipes away or closes the main window.
 * Forwards events to Flutter when UI is attached, and runs Gemini Live headlessly when detached.
 */
class NovaBackgroundService : Service() {
    companion object {
        const val ACTION_START = "com.studionova.ACTION_START"
        const val ACTION_TOGGLE_MUTE = "com.studionova.ACTION_TOGGLE_MUTE"
        const val ACTION_STOP_SERVICE = "com.studionova.ACTION_STOP_SERVICE"

        private const val CHANNEL_ID = "nova_listening_channel"
        private const val NOTIF_ID = 4201

        @Volatile
        var instance: NovaBackgroundService? = null

        @Volatile
        var uiEventSink: ((Map<String, Any>) -> Unit)? = null
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    lateinit var audioEngine: VoiceAudioEngine
        private set
    lateinit var wsManager: LiveWebSocketManager
        private set
    private lateinit var keystore: KeystoreHelper
    private lateinit var actions: DeviceActionHandler
    private var wakeLock: PowerManager.WakeLock? = null

    private val headlessConnecting = AtomicBoolean(false)
    @Volatile
    private var headlessLiveActive = false
    private var headlessConnId = 10000
    private var headlessSilenceHandler: Runnable? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        keystore = KeystoreHelper(this)
        actions = DeviceActionHandler(this)

        audioEngine = VoiceAudioEngine(this) { evt ->
            handleAudioEvent(evt)
        }
        wsManager = LiveWebSocketManager { evt ->
            handleWsEvent(evt)
        }

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Nova::WakeWordLock").apply {
            setReferenceCounted(false)
        }

        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP_SERVICE -> {
                audioEngine.stopAll()
                wsManager.disconnect()
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_TOGGLE_MUTE -> {
                val nextMuted = !audioEngine.isMuted()
                audioEngine.setMuted(nextMuted)
                if (nextMuted) {
                    wsManager.disconnect()
                    headlessLiveActive = false
                    audioEngine.stopAll()
                    releaseWakeLock()
                } else {
                    acquireWakeLock()
                    audioEngine.startIdleWakeWord()
                }
                updateNotification(nextMuted)
                dispatchToUi(mapOf("type" to "mute_changed", "muted" to nextMuted))
                return START_STICKY
            }
            else -> {
                promoteToForeground()
                loadPrefsAndStartIdle()
                return START_STICKY
            }
        }
    }

    private fun loadPrefsAndStartIdle() {
        val rawJson = getSharedPreferences("studio_nova_prefs", MODE_PRIVATE)
            .getString("settings_json", null)
        var threshold = 0.55f
        var wakeEnabled = true
        var muted = false
        if (!rawJson.isNullOrBlank()) {
            try {
                val obj = JSONObject(rawJson)
                threshold = obj.optDouble("wakeThreshold", 0.55).toFloat()
                val name = obj.optString("assistantName", "Nova").trim().lowercase()
                wakeEnabled = obj.optBoolean("wakeWordEnabled", true) && name == "nova"
                muted = obj.optBoolean("muted", false)
            } catch (_: Exception) {}
        }
        audioEngine.setWakeThreshold(threshold)
        audioEngine.setWakeWordEnabled(wakeEnabled)
        audioEngine.setMuted(muted)
        updateNotification(muted)

        if (!muted && wakeEnabled && audioEngine.getMode() == AudioMode.STOPPED) {
            acquireWakeLock()
            audioEngine.startIdleWakeWord()
        }
    }

    private fun handleAudioEvent(evt: Map<String, Any>) {
        val type = evt["type"] as? String
        val uiListener = uiEventSink
        if (uiListener != null) {
            mainHandler.post { uiListener(evt) }
            return
        }

        // Headless background mode (Flutter UI closed/swiped away)
        when (type) {
            "wake_word" -> {
                if (!headlessLiveActive && !headlessConnecting.get()) {
                    startHeadlessLiveSession()
                }
            }
            "audio_chunk" -> {
                if (headlessLiveActive) {
                    val pcm = evt["data"] as? ByteArray ?: return
                    val msg = JSONObject().apply {
                        put("realtimeInput", JSONObject().apply {
                            put("audio", JSONObject().apply {
                                put("data", Base64.encodeToString(pcm, Base64.NO_WRAP))
                                put("mimeType", "audio/pcm;rate=16000")
                            })
                        })
                    }
                    wsManager.send(msg.toString())
                }
            }
        }
    }

    private fun handleWsEvent(evt: Map<String, Any>) {
        val uiListener = uiEventSink
        if (uiListener != null) {
            mainHandler.post { uiListener(evt) }
            return
        }

        // Headless background Gemini Live event handling
        val type = evt["type"] as? String
        when (type) {
            "ws_open" -> {
                val model = readPreferredLiveModel()
                val setup = buildHeadlessSetupJson(model)
                wsManager.send(setup)
            }
            "ws_message" -> {
                val text = evt["text"] as? String ?: return
                handleHeadlessServerJson(text)
            }
            "ws_closed", "ws_error" -> {
                endHeadlessLiveSession()
            }
        }
    }

    private fun startHeadlessLiveSession() {
        val apiKey = keystore.loadApiKey()?.trim()
        if (apiKey.isNullOrEmpty()) return

        headlessConnecting.set(true)
        audioEngine.speakCue("Yes?")
        val connId = ++headlessConnId
        val url =
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        wsManager.connect(connId, url, mapOf("x-goog-api-key" to apiKey))
    }

    private fun handleHeadlessServerJson(raw: String) {
        try {
            val obj = JSONObject(raw)
            if (obj.has("setupComplete")) {
                headlessConnecting.set(false)
                headlessLiveActive = true
                audioEngine.startLiveStreaming()
                scheduleHeadlessIdleTimeout(25_000L)
                return
            }

            if (obj.has("toolCall")) {
                val calls = obj.getJSONObject("toolCall").optJSONArray("functionCalls") ?: JSONArray()
                for (i in 0 until calls.length()) {
                    val call = calls.getJSONObject(i)
                    handleHeadlessToolCall(call)
                }
            }

            if (obj.has("serverContent")) {
                val sc = obj.getJSONObject("serverContent")
                if (sc.optBoolean("interrupted", false)) {
                    audioEngine.flushPlayback()
                    scheduleHeadlessIdleTimeout(20_000L)
                    return
                }
                val modelTurn = sc.optJSONObject("modelTurn")
                if (modelTurn != null) {
                    val parts = modelTurn.optJSONArray("parts") ?: JSONArray()
                    for (i in 0 until parts.length()) {
                        val part = parts.optJSONObject(i) ?: continue
                        val inlineData = part.optJSONObject("inlineData")
                        if (inlineData != null && inlineData.has("data")) {
                            val bytes = Base64.decode(inlineData.getString("data"), Base64.DEFAULT)
                            audioEngine.playPcm24k(bytes)
                        }
                    }
                }
                if (sc.optBoolean("turnComplete", false)) {
                    scheduleHeadlessIdleTimeout(12_000L)
                }
            }
        } catch (_: Exception) {}
    }

    private fun handleHeadlessToolCall(call: JSONObject) {
        val id = call.optString("id")
        val name = call.optString("name")
        val args = call.optJSONObject("args") ?: JSONObject()

        if (name == "ask_specialist_helper") {
            audioEngine.speakCue("Checking, Director")
            val apiKey = keystore.loadApiKey()?.trim().orEmpty()
            val prompt = args.optString("task_prompt")
            thread(start = true) {
                val answer = callFlashHelperHeadless(apiKey, prompt)
                sendHeadlessToolResponse(id, JSONObject().put("ok", true).put("answer", answer))
            }
            return
        }

        val lower = name.lowercase()
        if (lower.contains("delete") || lower.contains("send") || lower.contains("buy") ||
            lower.contains("install") || lower.contains("terminal")
        ) {
            sendHeadlessToolResponse(
                id,
                JSONObject().put("ok", false).put("confirmation_required", true)
                    .put("message", "Open Nova on screen to confirm destructive or sending actions.")
            )
            return
        }

        val resMap = when (name) {
            "open_app" -> actions.openApp(args.optString("app_name"))
            "open_website" -> actions.openWebsite(args.optString("url"))
            "control_volume" -> actions.controlVolume(
                args.optString("action", "up"),
                if (args.has("level_percent")) args.optInt("level_percent") else null
            )
            "create_note" -> actions.createNote(args.optString("title", "Quick Note"), args.optString("body"))
            "search_files" -> actions.searchFiles(args.optString("query"))
            else -> mapOf("ok" to false, "message" to "Unsupported action")
        }
        sendHeadlessToolResponse(id, JSONObject(resMap))
    }

    private fun sendHeadlessToolResponse(callId: String, output: JSONObject) {
        val env = JSONObject().put(
            "toolResponse",
            JSONObject().put(
                "functionResponses",
                JSONArray().put(
                    JSONObject()
                        .put("id", callId)
                        .put("response", JSONObject().put("output", output))
                )
            )
        )
        wsManager.send(env.toString())
    }

    private fun callFlashHelperHeadless(apiKey: String, prompt: String): String {
        val model = readPreferredHelperModel()
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL("https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15000
                readTimeout = 40000
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("x-goog-api-key", apiKey)
                doOutput = true
                val body = JSONObject().put(
                    "contents",
                    JSONArray().put(
                        JSONObject().put("role", "user").put(
                            "parts",
                            JSONArray().put(JSONObject().put("text", prompt))
                        )
                    )
                )
                outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            }
            if (conn.responseCode == 200) {
                val txt = BufferedReader(InputStreamReader(conn.inputStream)).use { it.readText() }
                val cand = JSONObject(txt).optJSONArray("candidates")?.optJSONObject(0)
                cand?.optJSONObject("content")?.optJSONArray("parts")?.optJSONObject(0)?.optString("text")
                    ?: "Done."
            } else {
                "Gemini helper returned ${conn.responseCode}."
            }
        } catch (e: Exception) {
            "Connection error: ${e.message}"
        } finally {
            conn?.disconnect()
        }
    }

    private fun scheduleHeadlessIdleTimeout(delayMs: Long) {
        headlessSilenceHandler?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { endHeadlessLiveSession() }
        headlessSilenceHandler = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun endHeadlessLiveSession() {
        headlessSilenceHandler?.let { mainHandler.removeCallbacks(it) }
        headlessConnecting.set(false)
        headlessLiveActive = false
        wsManager.disconnect()
        if (!audioEngine.isMuted()) {
            audioEngine.startIdleWakeWord()
        }
    }

    private fun readPreferredLiveModel(): String {
        val raw = getSharedPreferences("studio_nova_prefs", MODE_PRIVATE).getString("settings_json", null)
        return try {
            JSONObject(raw ?: "{}").optString("preferredLiveModel", "gemini-4-live").ifBlank { "gemini-4-live" }
        } catch (_: Exception) {
            "gemini-4-live"
        }
    }

    private fun readPreferredHelperModel(): String {
        val raw = getSharedPreferences("studio_nova_prefs", MODE_PRIVATE).getString("settings_json", null)
        return try {
            JSONObject(raw ?: "{}").optString("preferredHelperModel", "gemini-3.8-flash").ifBlank { "gemini-3.8-flash" }
        } catch (_: Exception) {
            "gemini-3.8-flash"
        }
    }

    private fun buildHeadlessSetupJson(model: String): String {
        return JSONObject().put(
            "setup",
            JSONObject()
                .put("model", "models/$model")
                .put(
                    "generationConfig",
                    JSONObject()
                        .put("responseModalities", JSONArray().put("AUDIO"))
                        .put(
                            "speechConfig",
                            JSONObject().put(
                                "voiceConfig",
                                JSONObject().put(
                                    "prebuiltVoiceConfig",
                                    JSONObject().put("voiceName", "Puck")
                                )
                            )
                        )
                )
                .put(
                    "realtimeInputConfig",
                    JSONObject().put(
                        "automaticActivityDetection",
                        JSONObject()
                            .put("startOfSpeechSensitivity", "START_SENSITIVITY_HIGH")
                            .put("endOfSpeechSensitivity", "END_SENSITIVITY_HIGH")
                            .put("silenceDurationMs", 650)
                    )
                )
                .put(
                    "systemInstruction",
                    JSONObject().put(
                        "parts",
                        JSONArray().put(
                            JSONObject().put(
                                "text",
                                "You are Nova, a fast voice assistant. Reply concisely in the same language the user speaks. For coding/analysis/long writing, call ask_specialist_helper once. Never delete, send, buy, install, or run terminal commands without confirmation."
                            )
                        )
                    )
                )
        ).toString()
    }

    private fun promoteToForeground() {
        val notif = buildNotification(audioEngine.isMuted())
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(NOTIF_ID, notif)
        }
    }

    private fun updateNotification(muted: Boolean) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIF_ID, buildNotification(muted))
    }

    private fun buildNotification(muted: Boolean): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            1,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val muteIntent = PendingIntent.getService(
            this,
            2,
            Intent(this, NovaBackgroundService::class.java).setAction(ACTION_TOGGLE_MUTE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stopIntent = PendingIntent.getService(
            this,
            3,
            Intent(this, NovaBackgroundService::class.java).setAction(ACTION_STOP_SERVICE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Nova by Arpit JR")
            .setContentText(
                if (muted) "Muted — microphone paused" else "Listening in background for \"Nova\""
            )
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)
            .setContentIntent(openIntent)
            .addAction(
                Notification.Action.Builder(
                    null,
                    if (muted) "Unmute" else "Mute",
                    muteIntent
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    null,
                    "Stop",
                    stopIntent
                ).build()
            )
            .build()
    }

    private fun createNotificationChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ch = NotificationChannel(
            CHANNEL_ID,
            "Nova Background Listening",
            NotificationManager.IMPORTANCE_LOW
        )
        nm.createNotificationChannel(ch)
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == false) {
            wakeLock?.acquire(12 * 60 * 60 * 1000L)
        }
    }

    private fun releaseWakeLock() {
        if (wakeLock?.isHeld == true) {
            wakeLock?.release()
        }
    }

    private fun dispatchToUi(evt: Map<String, Any>) {
        val uiListener = uiEventSink ?: return
        mainHandler.post { uiListener(evt) }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Keep service alive in background even when user swipes app away from Recents
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        instance = null
        releaseWakeLock()
        audioEngine.destroy()
        wsManager.disconnect()
        super.onDestroy()
    }
}
