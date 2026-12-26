package com.studionova.studio_nova

import android.Manifest
import android.app.Activity
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import kotlin.concurrent.thread
import kotlin.math.max

class MainActivity : FlutterActivity() {
    companion object {
        @Volatile
        var isUiVisible: Boolean = false
    }

    private val methodChannelName = "com.studionova/native"
    private val eventChannelName = "com.studionova/audio_events"
    private val permRequestCode = 9001
    private val pickAttachmentCode = 9002
    private val assistantRoleCode = 9003
    private val allPermsRequestCode = 9005

    private lateinit var keystore: KeystoreHelper
    private lateinit var actions: DeviceActionHandler
    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingAllPermsResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSharedPayload: Map<String, Any>? = null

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

    override fun onResume() {
        super.onResume()
        isUiVisible = true
        val incoming = intent
        val act = incoming?.action
        if (act == Intent.ACTION_ASSIST || act == "android.intent.action.VOICE_COMMAND") {
            incoming?.action = null
            if (hasRecordAudio()) {
                ensureServiceStarted()
                Handler(Looper.getMainLooper()).postDelayed({
                    NovaBackgroundService.instance?.startLiveSession()
                }, 120)
            }
        } else if (act == Intent.ACTION_SEND) {
            handleIncomingShareIntent(incoming)
        }
    }

    private fun handleIncomingShareIntent(incoming: Intent) {
        incoming.action = null
        val sharedText = incoming.getStringExtra(Intent.EXTRA_TEXT)
        @Suppress("DEPRECATION")
        val streamUri = incoming.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        if (!sharedText.isNullOrBlank()) {
            val payload = mapOf(
                "ok" to true,
                "kind" to "text",
                "name" to "Shared message",
                "mimeType" to "text/plain",
                "originalBytes" to sharedText.length,
                "optimizedBytes" to sharedText.length,
                "textContent" to sharedText
            )
            deliverSharedPayload(payload)
        } else if (streamUri != null) {
            thread(start = true, name = "NovaShareIntake") {
                val payload = processPickedUri(streamUri)
                if (payload["ok"] == true) {
                    Handler(Looper.getMainLooper()).post { deliverSharedPayload(payload) }
                }
            }
        }
    }

    private fun deliverSharedPayload(payload: Map<String, Any>) {
        val sink = NovaBackgroundService.uiEventSink
        if (sink != null) {
            sink(mapOf("type" to "shared_content", "attachment" to payload))
        } else {
            pendingSharedPayload = payload
        }
    }

    override fun onPause() {
        isUiVisible = false
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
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
                    NovaBackgroundService.instance?.refreshWakeMode()
                    result.success(true)
                }
                "loadSettingsJson" -> {
                    val json = getSharedPreferences("studio_nova_prefs", MODE_PRIVATE)
                        .getString("settings_json", null)
                    result.success(json)
                }
                "deleteAllData" -> {
                    NovaBackgroundService.instance?.workflowBridge?.clearHistory()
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
                "requestAllCorePermissions" -> {
                    val needed = ArrayList<String>()
                    if (!hasRecordAudio()) needed.add(Manifest.permission.RECORD_AUDIO)
                    if (Build.VERSION.SDK_INT >= 33 &&
                        ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) {
                        needed.add(Manifest.permission.POST_NOTIFICATIONS)
                    }
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
                        needed.add(Manifest.permission.READ_CONTACTS)
                    }
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
                        needed.add(Manifest.permission.CALL_PHONE)
                    }
                    if (needed.isEmpty()) {
                        ensureServiceStarted()
                        result.success(buildPermissionsMap())
                    } else {
                        pendingAllPermsResult = result
                        ActivityCompat.requestPermissions(this, needed.toTypedArray(), allPermsRequestCode)
                    }
                }
                "consumePendingShare" -> {
                    val payload = pendingSharedPayload
                    pendingSharedPayload = null
                    result.success(payload)
                }
                "openSystemRedirect" -> {
                    val target = call.argument<String>("target") ?: "app_permissions"
                    result.success(actions.openSystemPanel(target))
                }
                "canDrawOverlays" -> result.success(Settings.canDrawOverlays(this))
                "requestOverlayPermission" -> {
                    try {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "openAppSettings" -> {
                    try {
                        val intent = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "isAssistantRoleHeld" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val rm = getSystemService(RoleManager::class.java)
                        result.success(rm?.isRoleHeld(RoleManager.ROLE_ASSISTANT) == true)
                    } else {
                        result.success(false)
                    }
                }
                "requestAssistantRole" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val rm = getSystemService(RoleManager::class.java)
                        if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT) && !rm.isRoleHeld(RoleManager.ROLE_ASSISTANT)) {
                            @Suppress("DEPRECATION")
                            startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_ASSISTANT), assistantRoleCode)
                            result.success(true)
                        } else {
                            try {
                                startActivity(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS))
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    } else {
                        result.success(false)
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
                "injectLiveContext" -> {
                    val contextText = call.argument<String>("contextText").orEmpty()
                    NovaBackgroundService.instance?.injectLiveContext(contextText)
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
                    NovaBackgroundService.instance?.refreshWakeMode()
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
                    val text = call.argument<String>("text") ?: "Let me check that."
                    NovaBackgroundService.instance?.audioEngine?.speakCue(text)
                    result.success(true)
                }
                "toggleFlashlight" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    result.success(actions.setFlashlight(enabled))
                }
                "createPdf" -> {
                    val title = call.argument<String>("title").orEmpty()
                    val body = call.argument<String>("body").orEmpty()
                    result.success(actions.createPdfDocument(title, body))
                }
                "openPdf" -> {
                    val path = call.argument<String>("localPath").orEmpty()
                    result.success(actions.openPdfDocument(path))
                }
                "sharePdf" -> {
                    val path = call.argument<String>("localPath").orEmpty()
                    result.success(actions.sharePdfDocument(path))
                }
                "getWorkflowSnapshot" -> {
                    val snap = NovaBackgroundService.instance?.workflowBridge?.getCurrentSnapshot()
                        ?: mapOf("status" to "idle", "goal" to "", "steps" to emptyList<Any>())
                    result.success(snap)
                }
                "exportWorkflowMarkdown" -> {
                    val md = NovaBackgroundService.instance?.workflowBridge?.exportHistoryMarkdown() ?: "# NOVA Workflow History\n\nNo workflows recorded yet."
                    result.success(md)
                }
                "testIdeBridge" -> {
                    val url = call.argument<String>("url").orEmpty()
                    val bridge = NovaBackgroundService.instance?.workflowBridge ?: IdeWorkflowBridge(this) {}
                    val mainHandler = Handler(Looper.getMainLooper())
                    thread(start = true, name = "NovaIdeTest") {
                        val res = bridge.testIdeBridgeConnection(url)
                        mainHandler.post { result.success(res) }
                    }
                }
                "hasOptionalPermissions" -> result.success(buildPermissionsMap())
                "requestOptionalPermissions" -> {
                    val perms = arrayListOf<String>()
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
                        perms.add(Manifest.permission.READ_CONTACTS)
                    }
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
                        perms.add(Manifest.permission.CALL_PHONE)
                    }
                    if (perms.isEmpty()) {
                        result.success(true)
                    } else {
                        ActivityCompat.requestPermissions(this, perms.toTypedArray(), 9004)
                        result.success(true)
                    }
                }
                "pickAttachment" -> {
                    val kind = call.argument<String>("kind") ?: "any"
                    pendingPickResult?.success(null)
                    pendingPickResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = when (kind) {
                            "image" -> "image/*"
                            "pdf" -> "application/pdf"
                            else -> "*/*"
                        }
                        if (kind == "any") {
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf("image/*", "application/pdf", "text/*")
                            )
                        }
                    }
                    startActivityForResult(intent, pickAttachmentCode)
                }
                "getAppVersion" -> {
                    val pInfo = packageManager.getPackageInfo(packageName, 0)
                    result.success(mapOf("versionName" to (pInfo.versionName ?: "1.0.8")))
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

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == pickAttachmentCode) {
            val cb = pendingPickResult
            pendingPickResult = null
            if (cb == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                cb.success(null)
                return
            }
            val uri = data.data!!
            thread(start = true, name = "NovaAttachmentOptimize") {
                val payload = processPickedUri(uri)
                Handler(Looper.getMainLooper()).post { cb.success(payload) }
            }
        }
    }

    private fun processPickedUri(uri: Uri): Map<String, Any> {
        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
        var displayName = "attachment"
        var rawSize = 0L
        contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameIdx >= 0) displayName = cursor.getString(nameIdx) ?: displayName
                if (sizeIdx >= 0) rawSize = cursor.getLong(sizeIdx)
            }
        }

        return try {
            if (mime.startsWith("image/")) {
                optimizeImageUri(uri, displayName, rawSize)
            } else if (mime == "application/pdf" || displayName.lowercase().endsWith(".pdf")) {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: ByteArray(0)
                if (bytes.size > 10 * 1024 * 1024) {
                    return mapOf("ok" to false, "error" to "PDF is larger than 10 MB limit for free-tier analysis.")
                }
                mapOf(
                    "ok" to true,
                    "kind" to "pdf",
                    "name" to displayName,
                    "mimeType" to "application/pdf",
                    "base64" to Base64.encodeToString(bytes, Base64.NO_WRAP),
                    "originalBytes" to bytes.size,
                    "optimizedBytes" to bytes.size
                )
            } else {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: ByteArray(0)
                val clipped = if (bytes.size > 100 * 1024) bytes.copyOf(100 * 1024) else bytes
                mapOf(
                    "ok" to true,
                    "kind" to "text",
                    "name" to displayName,
                    "mimeType" to "text/plain",
                    "textContent" to String(clipped, Charsets.UTF_8),
                    "originalBytes" to bytes.size,
                    "optimizedBytes" to clipped.size
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "Could not read file: ${e.message}")
        }
    }

    /**
     * Downscales photos to max 1280px and compresses to clean 82% JPEG (strips EXIF)
     * for fast mobile uploads and accurate Gemini vision analysis.
     */
    private fun optimizeImageUri(uri: Uri, name: String, rawSize: Long): Map<String, Any> {
        val rawBytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            ?: return mapOf("ok" to false, "error" to "Could not open image.")

        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, boundsOpts)
        val maxDim = max(boundsOpts.outWidth, boundsOpts.outHeight)
        var sampleSize = 1
        while (maxDim / sampleSize > 2048) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        val decoded = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
            ?: return mapOf("ok" to false, "error" to "Unsupported image format.")

        val w = decoded.width
        val h = decoded.height
        val targetMax = 1280
        val scaled = if (max(w, h) > targetMax) {
            val scale = targetMax.toFloat() / max(w, h).toFloat()
            Bitmap.createScaledBitmap(decoded, (w * scale).toInt(), (h * scale).toInt(), true)
        } else {
            decoded
        }
        if (scaled != decoded) decoded.recycle()

        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 82, out)
        val finalW = scaled.width
        val finalH = scaled.height
        scaled.recycle()
        val optimized = out.toByteArray()

        return mapOf(
            "ok" to true,
            "kind" to "image",
            "name" to name,
            "mimeType" to "image/jpeg",
            "base64" to Base64.encodeToString(optimized, Base64.NO_WRAP),
            "originalBytes" to (if (rawSize > 0) rawSize.toInt() else rawBytes.size),
            "optimizedBytes" to optimized.size,
            "width" to finalW,
            "height" to finalH
        )
    }

    private fun buildPermissionsMap(): Map<String, Boolean> {
        val contacts = ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED
        val callPhone = ContextCompat.checkSelfPermission(this, Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED
        return mapOf(
            "mic" to hasRecordAudio(),
            "overlay" to Settings.canDrawOverlays(this),
            "contacts" to contacts,
            "callPhone" to callPhone,
            "battery" to (getSystemService(Context.POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(packageName)
        )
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
        } else if (requestCode == allPermsRequestCode) {
            if (hasRecordAudio()) {
                ensureServiceStarted()
            }
            pendingAllPermsResult?.success(buildPermissionsMap())
            pendingAllPermsResult = null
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
        NovaBackgroundService.uiEventSink = null
        super.onDestroy()
    }
}
