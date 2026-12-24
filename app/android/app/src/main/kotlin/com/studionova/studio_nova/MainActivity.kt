package com.studionova.studio_nova

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val methodChannelName = "com.studionova/native"
    private val eventChannelName = "com.studionova/audio_events"
    private val permRequestCode = 9001

    private lateinit var keystore: KeystoreHelper
    private lateinit var actions: DeviceActionHandler
    private var pendingPermResult: MethodChannel.Result? = null

    private fun hasRecordAudio(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun ensureServiceStarted(): NovaBackgroundService? {
        if (!hasRecordAudio()) return null
        if (NovaBackgroundService.instance == null) {
            val intent = Intent(this, NovaBackgroundService::class.java)
                .setAction(NovaBackgroundService.ACTION_START)
            ContextCompat.startForegroundService(this, intent)
        }
        return NovaBackgroundService.instance
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        keystore = KeystoreHelper(this)
        actions = DeviceActionHandler(this)

        if (hasRecordAudio()) {
            ensureServiceStarted()
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, eventChannelName).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    NovaBackgroundService.uiEventSink = { evt ->
                        events?.success(evt)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    NovaBackgroundService.uiEventSink = null
                }
            }
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, methodChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveApiKey" -> {
                    val key = call.argument<String>("apiKey").orEmpty()
                    keystore.saveApiKey(key)
                    result.success(true)
                }
                "loadApiKey" -> result.success(keystore.loadApiKey())
                "saveSettingsJson" -> {
                    val json = call.argument<String>("json").orEmpty()
                    getSharedPreferences("studio_nova_prefs", MODE_PRIVATE)
                        .edit().putString("settings_json", json).apply()
                    result.success(true)
                }
                "loadSettingsJson" -> {
                    val json = getSharedPreferences("studio_nova_prefs", MODE_PRIVATE)
                        .getString("settings_json", null)
                    result.success(json)
                }
                "deleteAllData" -> {
                    startService(
                        Intent(this, NovaBackgroundService::class.java)
                            .setAction(NovaBackgroundService.ACTION_STOP_SERVICE)
                    )
                    keystore.clearAll()
                    actions.clearNotes()
                    result.success(true)
                }
                "hasMicPermission" -> result.success(hasRecordAudio())
                "requestPermissions" -> {
                    val needed = ArrayList<String>()
                    if (!hasRecordAudio()) {
                        needed.add(Manifest.permission.RECORD_AUDIO)
                    }
                    if (Build.VERSION.SDK_INT >= 33 &&
                        ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) {
                        needed.add(Manifest.permission.POST_NOTIFICATIONS)
                    }
                    if (needed.isEmpty()) {
                        ensureServiceStarted()
                        result.success(true)
                    } else {
                        pendingPermResult = result
                        ActivityCompat.requestPermissions(this, needed.toTypedArray(), permRequestCode)
                    }
                }
                "startBackgroundService" -> {
                    ensureServiceStarted()
                    result.success(hasRecordAudio())
                }
                "stopBackgroundService" -> {
                    startService(
                        Intent(this, NovaBackgroundService::class.java)
                            .setAction(NovaBackgroundService.ACTION_STOP_SERVICE)
                    )
                    result.success(true)
                }
                "isIgnoringBatteryOptimizations" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(pm.isIgnoringBatteryOptimizations(packageName))
                }
                "requestIgnoreBatteryOptimizations" -> {
                    try {
                        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                            data = Uri.parse("package:$packageName")
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "startIdleWakeWord" -> {
                    ensureServiceStarted()
                    Handler(Looper.getMainLooper()).postDelayed({
                        NovaBackgroundService.instance?.audioEngine?.startIdleWakeWord()
                    }, 120)
                    result.success(true)
                }
                "startLiveStreaming" -> {
                    ensureServiceStarted()
                    NovaBackgroundService.instance?.audioEngine?.startLiveStreaming()
                    result.success(true)
                }
                "stopAudio" -> {
                    NovaBackgroundService.instance?.audioEngine?.stopAll()
                    result.success(true)
                }
                "setMuted" -> {
                    val isMuted = call.argument<Boolean>("muted") ?: false
                    NovaBackgroundService.instance?.setMutedState(isMuted)
                    result.success(true)
                }
                "startLiveSession" -> {
                    val assistantName = call.argument<String>("assistantName")
                    val preferredModel = call.argument<String>("preferredModel")
                    ensureServiceStarted()
                    Handler(Looper.getMainLooper()).postDelayed({
                        NovaBackgroundService.instance?.startLiveSession(assistantName, preferredModel)
                    }, 120)
                    result.success(true)
                }
                "endLiveSession" -> {
                    NovaBackgroundService.instance?.endLiveSession(restartIdle = true)
                    result.success(true)
                }
                "sendLiveTextTurn" -> {
                    val text = call.argument<String>("text").orEmpty()
                    NovaBackgroundService.instance?.sendLiveTextTurn(text)
                    result.success(true)
                }
                "resolveConfirmation" -> {
                    val approved = call.argument<Boolean>("approved") ?: false
                    NovaBackgroundService.instance?.resolvePendingConfirmation(approved)
                    result.success(true)
                }
                "interruptPlayback" -> {
                    NovaBackgroundService.instance?.interruptPlayback()
                    result.success(true)
                }
                "setWakeThreshold" -> {
                    val t = call.argument<Double>("threshold") ?: 0.55
                    NovaBackgroundService.instance?.audioEngine?.setWakeThreshold(t.toFloat())
                    result.success(true)
                }
                "setWakeWordEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    NovaBackgroundService.instance?.audioEngine?.setWakeWordEnabled(enabled)
                    result.success(true)
                }
                "playPcm24k" -> {
                    val bytes = call.argument<ByteArray>("data") ?: ByteArray(0)
                    NovaBackgroundService.instance?.audioEngine?.playPcm24k(bytes)
                    result.success(true)
                }
                "flushPlayback" -> {
                    NovaBackgroundService.instance?.audioEngine?.flushPlayback()
                    result.success(true)
                }
                "speakCue" -> {
                    val text = call.argument<String>("text") ?: "Checking, Director"
                    NovaBackgroundService.instance?.audioEngine?.speakCue(text)
                    result.success(true)
                }
                "openWebsite" -> {
                    val url = call.argument<String>("url").orEmpty()
                    result.success(actions.openWebsite(url))
                }
                "openApp" -> {
                    val name = call.argument<String>("name").orEmpty()
                    result.success(actions.openApp(name))
                }
                "controlVolume" -> {
                    val action = call.argument<String>("action").orEmpty()
                    val level = call.argument<Int>("level")
                    result.success(actions.controlVolume(action, level))
                }
                "createNote" -> {
                    val title = call.argument<String>("title").orEmpty()
                    val body = call.argument<String>("body").orEmpty()
                    result.success(actions.createNote(title, body))
                }
                "listNotes" -> result.success(actions.listNotes())
                "searchFiles" -> {
                    val query = call.argument<String>("query").orEmpty()
                    result.success(actions.searchFiles(query))
                }
                "httpRequest" -> {
                    val method = call.argument<String>("method") ?: "GET"
                    val url = call.argument<String>("url").orEmpty()
                    val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                    val body = call.argument<String>("body")
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 20000
                    performHttpRequest(method, url, headers, body, timeoutMs, result)
                }
                "wsConnect" -> {
                    val connId = call.argument<Int>("connId") ?: 0
                    val url = call.argument<String>("url").orEmpty()
                    val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                    ensureServiceStarted()
                    NovaBackgroundService.instance?.wsManager?.connect(connId, url, headers)
                    result.success(true)
                }
                "wsSend" -> {
                    val text = call.argument<String>("text").orEmpty()
                    val ok = NovaBackgroundService.instance?.wsManager?.send(text) ?: false
                    result.success(ok)
                }
                "wsDisconnect" -> {
                    NovaBackgroundService.instance?.wsManager?.disconnect()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == permRequestCode) {
            val micGranted = hasRecordAudio()
            if (micGranted) {
                ensureServiceStarted()
            }
            pendingPermResult?.success(micGranted)
            pendingPermResult = null
        }
    }

    private fun performHttpRequest(
        method: String,
        urlStr: String,
        headers: Map<String, String>,
        body: String?,
        timeoutMs: Int,
        result: MethodChannel.Result
    ) {
        val mainHandler = Handler(Looper.getMainLooper())
        thread(start = true, name = "NovaHttp") {
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                    requestMethod = method
                    connectTimeout = minOf(timeoutMs, 15000)
                    readTimeout = timeoutMs
                    useCaches = false
                    headers.forEach { (k, v) -> setRequestProperty(k, v) }
                    if (body != null && method != "GET") {
                        doOutput = true
                        outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                    }
                }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                val respBody = if (stream != null) {
                    BufferedReader(InputStreamReader(stream, Charsets.UTF_8)).use { it.readText() }
                } else {
                    ""
                }
                mainHandler.post {
                    result.success(mapOf("statusCode" to code, "body" to respBody))
                }
            } catch (_: SocketTimeoutException) {
                mainHandler.post {
                    result.success(mapOf("statusCode" to -2, "error" to "timeout"))
                }
            } catch (_: UnknownHostException) {
                mainHandler.post {
                    result.success(mapOf("statusCode" to -1, "error" to "network"))
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.success(mapOf("statusCode" to -1, "error" to (e.message ?: "network")))
                }
            } finally {
                conn?.disconnect()
            }
        }
    }

    override fun onDestroy() {
        // Detach UI callback only; keep NovaBackgroundService listening in the background!
        NovaBackgroundService.uiEventSink = null
        super.onDestroy()
    }
}
