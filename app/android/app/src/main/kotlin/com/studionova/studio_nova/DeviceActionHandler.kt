package com.studionova.studio_nova

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Executes safe Android actions: opening apps/websites (with BAL-safe checks),
 * searching local MediaStore files, managing local notes, and adjusting media volume.
 */
class DeviceActionHandler(private val context: Context) {
    private val notesFile = File(context.filesDir, "nova_notes.json")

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
        return Settings.canDrawOverlays(context) || isAppInForeground()
    }

    private fun isAppInForeground(): Boolean {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
        val procs = am.runningAppProcesses ?: return false
        return procs.any {
            it.processName == context.packageName &&
                it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
        }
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
        if (!canLaunchFromBackground()) {
            return mapOf(
                "ok" to false,
                "missing_overlay_permission" to true,
                "message" to "Android blocked opening a browser from background. Enable 'Display over other apps' in NOVA Settings for seamless switching."
            )
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            mapOf("ok" to true, "message" to "Opened $normalized")
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Could not open website: ${e.message}")
        }
    }

    fun openApp(appName: String): Map<String, Any> {
        val raw = appName.trim()
        val query = raw.lowercase().replace(Regex("[^a-z0-9 ]"), " ").replace(Regex("\\s+"), " ").trim()
        if (query.isEmpty()) return mapOf("ok" to false, "message" to "No app name given.")

        if (!canLaunchFromBackground()) {
            return mapOf(
                "ok" to false,
                "missing_overlay_permission" to true,
                "message" to "Android blocked opening $raw while NOVA is in the background. Turn on 'Display over other apps' in NOVA Settings so NOVA can switch between WhatsApp, Instagram, and Snapchat seamlessly."
            )
        }

        if (query == "settings" || query == "android settings" || query == "phone settings") {
            return try {
                val intent = Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                mapOf("ok" to true, "message" to "Opened Android Settings.")
            } catch (e: Exception) {
                mapOf("ok" to false, "message" to "Could not open Settings: ${e.message}")
            }
        }

        val pm = context.packageManager

        val candidates = knownPackages[query]
            ?: knownPackages.entries.firstOrNull { query.contains(it.key) || it.key.contains(query) }?.value
            ?: emptyList()

        for (pkg in candidates) {
            val launch = pm.getLaunchIntentForPackage(pkg)
            if (launch != null) {
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
                return try {
                    context.startActivity(launch)
                    mapOf("ok" to true, "message" to "Opened $raw ($pkg).")
                } catch (e: Exception) {
                    mapOf("ok" to false, "message" to "Android blocked launching $raw: ${e.message}")
                }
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
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
                return try {
                    context.startActivity(launch)
                    mapOf("ok" to true, "message" to "Opened ${match.loadLabel(pm)}.")
                } catch (e: Exception) {
                    mapOf("ok" to false, "message" to "Could not launch ${match.loadLabel(pm)}: ${e.message}")
                }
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
}
