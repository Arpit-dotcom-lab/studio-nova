package com.studionova.studio_nova

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.provider.MediaStore
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Executes safe, sandboxed Android actions: opening apps/websites, searching local MediaStore files,
 * managing local notes, and adjusting media volume.
 */
class DeviceActionHandler(private val context: Context) {
    private val notesFile = File(context.filesDir, "nova_notes.json")

    fun openWebsite(url: String): Map<String, Any> {
        val normalized = if (url.startsWith("http://") || url.startsWith("https://")) url else "https://$url"
        val uri = Uri.parse(normalized)
        if (uri.scheme != "https" && uri.scheme != "http") {
            return mapOf("ok" to false, "message" to "Only http/https websites can be opened safely.")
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
        val query = appName.trim().lowercase()
        if (query.isEmpty()) return mapOf("ok" to false, "message" to "No app name given.")

        if (query == "settings" || query == "android settings") {
            val intent = Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            return mapOf("ok" to true, "message" to "Opened Android Settings.")
        }

        val pm = context.packageManager
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = pm.queryIntentActivities(mainIntent, 0)
        val match = apps.firstOrNull {
            val label = it.loadLabel(pm).toString().lowercase()
            label == query || label.contains(query)
        }
        if (match != null) {
            val launch = pm.getLaunchIntentForPackage(match.activityInfo.packageName)
            if (launch != null) {
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(launch)
                return mapOf("ok" to true, "message" to "Opened ${match.loadLabel(pm)}.")
            }
        }
        return mapOf("ok" to false, "message" to "App '$appName' was not found on this phone.")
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
        // Search local app notes first
        for (note in listNotes()) {
            val t = (note["title"] as? String).orEmpty()
            val b = (note["body"] as? String).orEmpty()
            if (t.lowercase().contains(clean) || b.lowercase().contains(clean)) {
                results.add("Note: $t")
            }
        }
        // Query MediaStore Files metadata safely (titles only)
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
