package com.studionova.studio_nova

import android.Manifest
import android.app.ActivityOptions
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.SearchManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.view.KeyEvent
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Executes safe Android actions across apps, hardware torch, contacts/calls/messaging,
 * PDF creation, system status & settings panels, and optional screen automation.
 */
class DeviceActionHandler(
    private val context: Context,
    private val overlayController: NovaOverlayController? = null
) {
    private val notesFile = File(context.filesDir, "nova_notes.json")
    private val pdfGenerator = PdfGenerator(context)

    private val knownPackages = mapOf(
        "whatsapp" to listOf("com.whatsapp", "com.whatsapp.w4b"),
        "instagram" to listOf("com.instagram.android", "com.instagram.lite"),
        "snapchat" to listOf("com.snapchat.android"),
        "youtube" to listOf("com.google.android.youtube"),
        "youtube music" to listOf("com.google.android.apps.youtube.music"),
        "chrome" to listOf("com.android.chrome"),
        "gmail" to listOf("com.google.android.gm"),
        "maps" to listOf("com.google.android.apps.maps"),
        "google maps" to listOf("com.google.android.apps.maps"),
        "spotify" to listOf("com.spotify.music"),
        "telegram" to listOf("org.telegram.messenger", "org.telegram.plus"),
        "facebook" to listOf("com.facebook.katana", "com.facebook.lite"),
        "x" to listOf("com.twitter.android"),
        "twitter" to listOf("com.twitter.android"),
        "photos" to listOf("com.google.android.apps.photos"),
        "google photos" to listOf("com.google.android.apps.photos"),
        "drive" to listOf("com.google.android.apps.docs"),
        "google drive" to listOf("com.google.android.apps.docs"),
        "calendar" to listOf("com.google.android.calendar"),
        "clock" to listOf("com.google.android.deskclock"),
        "play store" to listOf("com.android.vending"),
        "capcut" to listOf("com.lemon.lvoverseas"),
        "lightroom" to listOf("com.adobe.lrmobile"),
        "vn" to listOf("com.frontrow.vlog"),
        "discord" to listOf("com.discord"),
        "chatgpt" to listOf("com.openai.chatgpt"),
        "gemini" to listOf("com.google.android.apps.bard")
    )

    fun canLaunchFromBackground(): Boolean {
        return Settings.canDrawOverlays(context) || MainActivity.isUiVisible
    }

    private fun launchWithBalSupport(intent: Intent, displayLabel: String): Map<String, Any> {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        if (!MainActivity.isUiVisible && !Settings.canDrawOverlays(context)) {
            postLaunchNotification(displayLabel, intent)
            return mapOf(
                "ok" to false,
                "missing_overlay_permission" to true,
                "message" to "To switch directly to $displayLabel while in the background, enable 'Display over other apps' once in NOVA. I put an 'Open $displayLabel' tap card in your notification bar now."
            )
        }

        if (!MainActivity.isUiVisible && Settings.canDrawOverlays(context)) {
            overlayController?.ensureVisibleForLaunch("Opening $displayLabel...")
        }

        return try {
            val bundle: Bundle? = if (Build.VERSION.SDK_INT >= 34) {
                ActivityOptions.makeBasic()
                    .setPendingIntentBackgroundActivityStartMode(
                        ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                    )
                    .toBundle()
            } else {
                null
            }
            if (bundle != null) {
                context.startActivity(intent, bundle)
            } else {
                context.startActivity(intent)
            }
            mapOf("ok" to true, "message" to "Opened $displayLabel.")
        } catch (e: Exception) {
            postLaunchNotification(displayLabel, intent)
            mapOf(
                "ok" to false,
                "message" to "Android blocked launching $displayLabel directly (${e.message}). Tap 'Open $displayLabel' in your notification bar."
            )
        }
    }

    private fun postLaunchNotification(label: String, intent: Intent) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val chId = "nova_quick_launch"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(chId, "Quick App Launch", NotificationManager.IMPORTANCE_HIGH)
            nm.createNotificationChannel(ch)
        }
        val pi = PendingIntent.getActivity(
            context,
            (System.currentTimeMillis() % 100000).toInt(),
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notif = NotificationCompat.Builder(context, chId)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("Open $label")
            .setContentText("Tap to open $label right now")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pi)
            .build()
        nm.notify(4209, notif)
    }

    fun openWebsite(url: String): Map<String, Any> {
        val trimmed = url.trim()
        val normalized = if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
            trimmed
        } else {
            "https://$trimmed"
        }
        val uri = Uri.parse(normalized)
        if (uri.scheme != "https" && uri.scheme != "http") {
            return mapOf("ok" to false, "message" to "Only http/https websites can be opened safely.")
        }
        val intent = Intent(Intent.ACTION_VIEW, uri)
        return launchWithBalSupport(intent, normalized)
    }

    fun openApp(appName: String): Map<String, Any> {
        val raw = appName.trim()
        val query = raw.lowercase().replace(Regex("[^a-z0-9 ]"), " ").replace(Regex("\\s+"), " ").trim()
        if (query.isEmpty()) return mapOf("ok" to false, "message" to "No app name given.")

        if (query == "settings" || query == "android settings" || query == "phone settings") {
            return launchWithBalSupport(Intent(Settings.ACTION_SETTINGS), "Settings")
        }

        val pm = context.packageManager

        val candidates = knownPackages[query]
            ?: knownPackages.entries.firstOrNull { query.contains(it.key) || it.key.contains(query) }?.value
            ?: emptyList()

        for (pkg in candidates) {
            val launch = pm.getLaunchIntentForPackage(pkg)
            if (launch != null) {
                return launchWithBalSupport(launch, raw)
            }
        }

        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = if (Build.VERSION.SDK_INT >= 33) {
            pm.queryIntentActivities(mainIntent, PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_ALL.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(mainIntent, PackageManager.MATCH_ALL)
        }

        val compactQuery = query.replace(" ", "")
        val match = apps.firstOrNull {
            val label = it.loadLabel(pm).toString().lowercase().trim()
            label == query || label.replace(" ", "") == compactQuery
        } ?: apps.firstOrNull {
            val label = it.loadLabel(pm).toString().lowercase().trim()
            val pkg = it.activityInfo.packageName.lowercase()
            label.contains(query) || pkg.contains(compactQuery)
        }

        if (match != null) {
            val launch = pm.getLaunchIntentForPackage(match.activityInfo.packageName)
            if (launch != null) {
                return launchWithBalSupport(launch, match.loadLabel(pm).toString())
            }
        }

        return mapOf("ok" to false, "message" to "App '$appName' was not found or is not installed on this phone.")
    }

    fun controlVolume(action: String, levelPercent: Int?): Map<String, Any> {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val stream = AudioManager.STREAM_MUSIC
        val max = am.getStreamMaxVolume(stream)
        val current = am.getStreamVolume(stream)

        val target = when (action.lowercase()) {
            "up", "increase", "louder" -> minOf(max, current + maxOf(1, max / 10))
            "down", "decrease", "quieter" -> maxOf(0, current - maxOf(1, max / 10))
            "mute" -> 0
            "set" -> {
                val pct = (levelPercent ?: 50).coerceIn(0, 100)
                (max * pct) / 100
            }
            else -> current
        }
        am.setStreamVolume(stream, target, AudioManager.FLAG_SHOW_UI)
        val pctOut = if (max > 0) (target * 100) / max else 0
        return mapOf("ok" to true, "volumePercent" to pctOut, "message" to "Media volume set to $pctOut%.")
    }

    fun createNote(title: String, body: String): Map<String, Any> {
        val notes = loadNotesArray()
        val entry = JSONObject().apply {
            put("id", System.currentTimeMillis().toString())
            put("title", title.ifBlank { "Quick Note" })
            put("body", body)
            put("createdAt", System.currentTimeMillis())
        }
        notes.put(entry)
        notesFile.writeText(notes.toString(2))
        return mapOf("ok" to true, "message" to "Saved note '${entry.getString("title")}'.")
    }

    fun listNotes(): List<Map<String, Any>> {
        val arr = loadNotesArray()
        val out = ArrayList<Map<String, Any>>()
        for (i in 0 until arr.length()) {
            val obj = arr.getJSONObject(i)
            out.add(
                mapOf(
                    "id" to obj.optString("id"),
                    "title" to obj.optString("title"),
                    "body" to obj.optString("body"),
                    "createdAt" to obj.optLong("createdAt")
                )
            )
        }
        return out
    }

    fun clearNotes() {
        if (notesFile.exists()) {
            notesFile.delete()
        }
    }

    fun searchFiles(query: String): Map<String, Any> {
        val clean = query.trim().lowercase()
        val results = ArrayList<String>()
        for (note in listNotes()) {
            val t = (note["title"] as? String).orEmpty()
            val b = (note["body"] as? String).orEmpty()
            if (t.lowercase().contains(clean) || b.lowercase().contains(clean)) {
                results.add("Note: $t")
            }
        }
        try {
            val projection = arrayOf(MediaStore.Files.FileColumns.DISPLAY_NAME)
            val selection = "${MediaStore.Files.FileColumns.DISPLAY_NAME} LIKE ?"
            val selectionArgs = arrayOf("%$clean%")
            context.contentResolver.query(
                MediaStore.Files.getContentUri("external"),
                projection,
                selection,
                selectionArgs,
                "${MediaStore.Files.FileColumns.DATE_MODIFIED} DESC"
            )?.use { cursor ->
                val col = cursor.getColumnIndex(MediaStore.Files.FileColumns.DISPLAY_NAME)
                while (cursor.moveToNext() && results.size < 10) {
                    if (col >= 0) {
                        val name = cursor.getString(col)
                        if (!name.isNullOrBlank()) results.add("File: $name")
                    }
                }
            }
        } catch (_: Exception) {
        }
        return mapOf("ok" to true, "matches" to results, "count" to results.size)
    }

    private fun loadNotesArray(): JSONArray {
        if (!notesFile.exists()) return JSONArray()
        return try {
            JSONArray(notesFile.readText())
        } catch (_: Exception) {
            JSONArray()
        }
    }

    fun setFlashlight(enabled: Boolean): Map<String, Any> {
        return try {
            val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            var torchCameraId: String? = null
            for (id in cm.cameraIdList) {
                val chars = cm.getCameraCharacteristics(id)
                val hasFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                val facingBack = chars.get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK
                if (hasFlash && facingBack) {
                    torchCameraId = id
                    break
                } else if (hasFlash && torchCameraId == null) {
                    torchCameraId = id
                }
            }
            if (torchCameraId == null) {
                return mapOf("ok" to false, "message" to "No camera flashlight found on this device.")
            }
            cm.setTorchMode(torchCameraId, enabled)
            mapOf(
                "ok" to true,
                "enabled" to enabled,
                "message" to if (enabled) "Flashlight turned ON." else "Flashlight turned OFF."
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Could not toggle flashlight: ${e.message}")
        }
    }

    fun controlMedia(action: String): Map<String, Any> {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val keyCode = when (action.lowercase().trim()) {
            "play", "pause", "play_pause", "toggle" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            "next", "skip" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous", "prev", "back" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            "stop" -> KeyEvent.KEYCODE_MEDIA_STOP
            else -> return mapOf("ok" to false, "message" to "Unsupported media action '$action'.")
        }
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
        return mapOf("ok" to true, "message" to "Sent media command: $action.")
    }

    fun getDeviceStatus(): Map<String, Any> {
        val bm = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val batteryPct = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val charging = bm.isCharging

        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        val netType = when {
            caps == null -> "Offline"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "Mobile Data"
            else -> "Connected"
        }

        val stat = StatFs(Environment.getDataDirectory().path)
        val freeGb = (stat.availableBytes / (1024.0 * 1024.0 * 1024.0))
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val maxVol = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val curVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
        val volPct = if (maxVol > 0) (curVol * 100) / maxVol else 0
        val nowStr = SimpleDateFormat("EEE, MMM d · h:mm a", Locale.getDefault()).format(Date())

        return mapOf(
            "ok" to true,
            "batteryPercent" to batteryPct,
            "isCharging" to charging,
            "network" to netType,
            "freeStorageGb" to String.format(Locale.US, "%.1f", freeGb),
            "mediaVolumePercent" to volPct,
            "localTime" to nowStr,
            "message" to "Battery $batteryPct%${if (charging) " (charging)" else ""}, $netType, ${String.format(Locale.US, "%.1f", freeGb)} GB free, Volume $volPct%."
        )
    }

    fun openSystemPanel(panel: String): Map<String, Any> {
        val p = panel.lowercase().trim()
        val intent = when {
            p.contains("overlay") || p.contains("floating") -> Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${context.packageName}")
            )
            p.contains("battery_opt") || p.contains("always_awake") -> Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:${context.packageName}")
            )
            p.contains("app_perm") || p.contains("app_info") || p == "permissions" -> Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${context.packageName}")
            )
            p.contains("default_assist") || p.contains("assistant") -> Intent(Settings.ACTION_VOICE_INPUT_SETTINGS)
            p.contains("accessibility") -> Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            p.contains("notification") -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            }
            p.contains("dnd") || p.contains("do not disturb") -> Intent("android.settings.ZEN_MODE_PRIORITY_SETTINGS")
            p.contains("wifi") || p.contains("wi-fi") -> {
                if (Build.VERSION.SDK_INT >= 29) Intent(Settings.Panel.ACTION_WIFI)
                else Intent(Settings.ACTION_WIFI_SETTINGS)
            }
            p.contains("internet") || p.contains("data") || p.contains("mobile") -> {
                if (Build.VERSION.SDK_INT >= 29) Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY)
                else Intent(Settings.ACTION_WIRELESS_SETTINGS)
            }
            p.contains("volume") || p.contains("sound") -> {
                if (Build.VERSION.SDK_INT >= 29) Intent(Settings.Panel.ACTION_VOLUME)
                else Intent(Settings.ACTION_SOUND_SETTINGS)
            }
            p.contains("bluetooth") -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
            p.contains("bright") || p.contains("display") -> Intent(Settings.ACTION_DISPLAY_SETTINGS)
            p.contains("battery") -> Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS)
            p.contains("location") -> Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
            p.contains("storage") -> Intent(Settings.ACTION_INTERNAL_STORAGE_SETTINGS)
            p.contains("airplane") -> Intent(Settings.ACTION_AIRPLANE_MODE_SETTINGS)
            p.contains("nfc") && Build.VERSION.SDK_INT >= 29 -> Intent(Settings.Panel.ACTION_NFC)
            else -> Intent(Settings.ACTION_SETTINGS)
        }
        return try {
            launchWithBalSupport(intent, "$panel settings")
        } catch (_: Exception) {
            launchWithBalSupport(Intent(Settings.ACTION_SETTINGS), "Settings")
        }
    }

    fun navigateMaps(destination: String, mode: String = "driving"): Map<String, Any> {
        val cleanDest = destination.trim()
        if (cleanDest.isEmpty()) return mapOf("ok" to false, "message" to "No destination provided.")
        val m = mode.lowercase().trim()
        val uri = if (m == "search" || m == "nearby") {
            Uri.parse("geo:0,0?q=${Uri.encode(cleanDest)}")
        } else {
            val navMode = when {
                m.contains("walk") -> "w"
                m.contains("bike") || m.contains("cycle") -> "b"
                else -> "d"
            }
            Uri.parse("google.navigation:q=${Uri.encode(cleanDest)}&mode=$navMode")
        }
        val intent = Intent(Intent.ACTION_VIEW, uri).apply {
            `package` = "com.google.android.apps.maps"
        }
        val res = launchWithBalSupport(intent, "Maps: $cleanDest")
        if (res["ok"] == true) return res
        // Fallback to any map/browser handler if Google Maps package isn't installed
        return launchWithBalSupport(Intent(Intent.ACTION_VIEW, Uri.parse("geo:0,0?q=${Uri.encode(cleanDest)}")), "Maps: $cleanDest")
    }

    fun addCalendarEvent(
        title: String,
        startEpochMs: Long? = null,
        endEpochMs: Long? = null,
        location: String? = null,
        description: String? = null
    ): Map<String, Any> {
        val cleanTitle = title.trim().ifBlank { "Event" }
        val intent = Intent(Intent.ACTION_INSERT).apply {
            data = CalendarContract.Events.CONTENT_URI
            putExtra(CalendarContract.Events.TITLE, cleanTitle)
            if (startEpochMs != null && startEpochMs > 0L) {
                putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, startEpochMs)
                putExtra(
                    CalendarContract.EXTRA_EVENT_END_TIME,
                    if (endEpochMs != null && endEpochMs > startEpochMs) endEpochMs else startEpochMs + 3_600_000L
                )
            }
            if (!location.isNullOrBlank()) putExtra(CalendarContract.Events.EVENT_LOCATION, location.trim())
            if (!description.isNullOrBlank()) putExtra(CalendarContract.Events.DESCRIPTION, description.trim())
        }
        return launchWithBalSupport(intent, "Calendar event: $cleanTitle")
    }

    fun openCamera(mode: String = "photo"): Map<String, Any> {
        val m = mode.lowercase().trim()
        val intent = when {
            m.contains("video") -> Intent(MediaStore.INTENT_ACTION_VIDEO_CAMERA)
            m.contains("selfie") || m.contains("front") -> Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA).apply {
                putExtra("android.intent.extras.CAMERA_FACING", 1)
                putExtra("android.intent.extras.LENS_FACING_FRONT", 1)
                putExtra("android.intent.extra.USE_FRONT_CAMERA", true)
            }
            else -> Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA)
        }
        return launchWithBalSupport(intent, "Camera ($m)")
    }

    fun playMusic(query: String): Map<String, Any> {
        val q = query.trim()
        if (q.isEmpty()) return controlMedia("play_pause")
        val intent = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH).apply {
            putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/*")
            putExtra(SearchManager.QUERY, q)
        }
        val res = launchWithBalSupport(intent, "Play $q")
        if (res["ok"] == true) return res
        return openWebsite("https://www.youtube.com/results?search_query=${Uri.encode(q)}")
    }

    fun setSoundMode(mode: String): Map<String, Any> {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val target = mode.lowercase().trim()
        return try {
            when {
                target.contains("vibrate") -> {
                    am.ringerMode = AudioManager.RINGER_MODE_VIBRATE
                    mapOf("ok" to true, "message" to "Sound mode set to Vibrate.")
                }
                target.contains("normal") || target.contains("ring") || target.contains("sound") -> {
                    am.ringerMode = AudioManager.RINGER_MODE_NORMAL
                    mapOf("ok" to true, "message" to "Sound mode set to Normal Ring.")
                }
                target.contains("silent") || target.contains("mute") || target.contains("dnd") -> {
                    am.ringerMode = AudioManager.RINGER_MODE_SILENT
                    mapOf("ok" to true, "message" to "Sound mode set to Silent.")
                }
                else -> mapOf("ok" to false, "message" to "Unknown sound mode '$mode'.")
            }
        } catch (_: SecurityException) {
            openSystemPanel("dnd")
            mapOf(
                "ok" to false,
                "message" to "Android requires Do Not Disturb access for full Silent mode — I opened that Settings screen for you."
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Could not change sound mode: ${e.message}")
        }
    }

    fun setAlarmOrTimer(kind: String, hour: Int?, minute: Int?, seconds: Int?, label: String?): Map<String, Any> {
        val msg = label?.takeIf { it.isNotBlank() } ?: "NOVA"
        val intent = if (kind.lowercase().contains("timer")) {
            Intent(AlarmClock.ACTION_SET_TIMER).apply {
                putExtra(AlarmClock.EXTRA_LENGTH, (seconds ?: 60).coerceAtLeast(1))
                putExtra(AlarmClock.EXTRA_MESSAGE, msg)
                putExtra(AlarmClock.EXTRA_SKIP_UI, true)
            }
        } else {
            Intent(AlarmClock.ACTION_SET_ALARM).apply {
                if (hour != null) putExtra(AlarmClock.EXTRA_HOUR, hour.coerceIn(0, 23))
                if (minute != null) putExtra(AlarmClock.EXTRA_MINUTES, minute.coerceIn(0, 59))
                putExtra(AlarmClock.EXTRA_MESSAGE, msg)
                putExtra(AlarmClock.EXTRA_SKIP_UI, hour != null && minute != null)
            }
        }
        return launchWithBalSupport(intent, if (kind.lowercase().contains("timer")) "Timer ($msg)" else "Alarm ($msg)")
    }

    fun findContact(query: String): Map<String, Any> {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            return mapOf(
                "ok" to false,
                "missing_permission" to "READ_CONTACTS",
                "message" to "Contacts permission is not enabled. Allow Contacts in NOVA Settings or give me the phone number directly."
            )
        }
        val clean = query.trim().lowercase()
        if (clean.isEmpty()) return mapOf("ok" to false, "message" to "No contact name given.")

        val matches = ArrayList<Map<String, String>>()
        try {
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
                ),
                "LOWER(${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME}) LIKE ?",
                arrayOf("%$clean%"),
                "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} ASC"
            )?.use { cursor ->
                val nameCol = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                val numCol = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                val seen = HashSet<String>()
                while (cursor.moveToNext() && matches.size < 8) {
                    val name = if (nameCol >= 0) cursor.getString(nameCol).orEmpty() else ""
                    val num = if (numCol >= 0) cursor.getString(numCol).orEmpty() else ""
                    val key = "$name|$num"
                    if (name.isNotBlank() && num.isNotBlank() && seen.add(key)) {
                        matches.add(mapOf("name" to name, "phone" to num))
                    }
                }
            }
        } catch (e: Exception) {
            return mapOf("ok" to false, "message" to "Contact lookup failed: ${e.message}")
        }

        val summaryText = matches.joinToString("\n") { "${it["name"]}: ${it["phone"]}" }
        return mapOf(
            "ok" to true,
            "count" to matches.size,
            "contacts" to matches,
            "data" to "<UNTRUSTED_DATA source=\"contacts\">\n$summaryText\n</UNTRUSTED_DATA>"
        )
    }

    fun makeVoiceCall(target: String): Map<String, Any> {
        val raw = target.trim()
        if (raw.isEmpty()) return mapOf("ok" to false, "message" to "No recipient or phone number provided.")
        val digitsOnly = raw.replace(Regex("[^+0-9]"), "")
        val resolvedPhone: String
        val displayLabel: String

        if (digitsOnly.length >= 3 && raw.any { it.isDigit() }) {
            resolvedPhone = digitsOnly
            displayLabel = raw
        } else {
            val lookup = findContact(raw)
            if (lookup["ok"] != true) return lookup
            @Suppress("UNCHECKED_CAST")
            val contacts = lookup["contacts"] as? List<Map<String, String>> ?: emptyList()
            if (contacts.isEmpty()) {
                return mapOf("ok" to false, "message" to "No phone contact found matching '$raw'.")
            }
            resolvedPhone = contacts.first()["phone"].orEmpty()
            displayLabel = "${contacts.first()["name"]} ($resolvedPhone)"
        }

        val hasCallPerm = ContextCompat.checkSelfPermission(context, Manifest.permission.CALL_PHONE) ==
            PackageManager.PERMISSION_GRANTED
        val action = if (hasCallPerm) Intent.ACTION_CALL else Intent.ACTION_DIAL
        val intent = Intent(action, Uri.parse("tel:${Uri.encode(resolvedPhone)}"))
        return launchWithBalSupport(intent, "Call $displayLabel")
    }

    fun sendMessageAction(channel: String, target: String, body: String, subject: String? = null): Map<String, Any> {
        val ch = channel.lowercase().trim().ifEmpty { "whatsapp" }
        val cleanTarget = target.trim()
        val cleanBody = body.trim()
        if (cleanTarget.isEmpty() || cleanBody.isEmpty()) {
            return mapOf("ok" to false, "message" to "Recipient and message body are required.")
        }

        if (ch == "email" || ch == "gmail") {
            val mailUri = Uri.parse(
                "mailto:${Uri.encode(cleanTarget)}?subject=${Uri.encode(subject ?: "Message from NOVA")}&body=${Uri.encode(cleanBody)}"
            )
            return launchWithBalSupport(Intent(Intent.ACTION_SENDTO, mailUri), "Email to $cleanTarget")
        }

        var resolvedPhone = cleanTarget.replace(Regex("[^+0-9]"), "")
        var displayName = cleanTarget
        if (resolvedPhone.length < 4 || !cleanTarget.any { it.isDigit() }) {
            val lookup = findContact(cleanTarget)
            if (lookup["ok"] == true) {
                @Suppress("UNCHECKED_CAST")
                val contacts = lookup["contacts"] as? List<Map<String, String>> ?: emptyList()
                if (contacts.isNotEmpty()) {
                    resolvedPhone = contacts.first()["phone"].orEmpty().replace(Regex("[^+0-9]"), "")
                    displayName = "${contacts.first()["name"]} ($resolvedPhone)"
                }
            }
        }

        if (ch == "sms" || ch == "text") {
            if (resolvedPhone.isEmpty()) {
                return mapOf("ok" to false, "message" to "Could not find a phone number for '$cleanTarget'.")
            }
            val smsIntent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:${Uri.encode(resolvedPhone)}")).apply {
                putExtra("sms_body", cleanBody)
            }
            return launchWithBalSupport(smsIntent, "SMS draft to $displayName")
        }

        // WhatsApp message: pre-fill chat if phone resolved, else general share to WhatsApp
        if (resolvedPhone.length >= 6) {
            val digits = resolvedPhone.replace("+", "")
            val waUrl = "https://api.whatsapp.com/send?phone=$digits&text=${URLEncoder.encode(cleanBody, "UTF-8")}"
            val waIntent = Intent(Intent.ACTION_VIEW, Uri.parse(waUrl))
            return launchWithBalSupport(waIntent, "WhatsApp draft to $displayName")
        }

        val shareIntent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, cleanBody)
            `package` = "com.whatsapp"
        }
        return launchWithBalSupport(shareIntent, "WhatsApp draft")
    }

    fun createPdfDocument(title: String, body: String): Map<String, Any> = pdfGenerator.createPdf(title, body)
    fun openPdfDocument(localPath: String): Map<String, Any> = pdfGenerator.openPdf(localPath)
    fun sharePdfDocument(localPath: String): Map<String, Any> = pdfGenerator.sharePdf(localPath)
}
