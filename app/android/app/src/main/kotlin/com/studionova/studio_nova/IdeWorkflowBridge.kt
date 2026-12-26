package com.studionova.studio_nova

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import kotlin.concurrent.thread

/**
 * Tracks Antigravity-style multi-step workflow runs locally and streams live status updates
 * to both the Android UI and an optional Antigravity IDE Bridge on the user's private Wi-Fi.
 */
class IdeWorkflowBridge(
    private val context: Context,
    private val onWorkflowChanged: (Map<String, Any>) -> Unit
) {
    private val historyFile = File(context.filesDir, "workflow_history.json")
    private val lock = Any()

    private var currentRunId: String = ""
    private var currentGoal: String = ""
    private var currentMode: String = "agent"
    private var currentStatus: String = "idle"
    private var updatedAtMs: Long = 0L
    private val steps = ArrayList<MutableMap<String, String>>()

    fun setMode(mode: String) {
        synchronized(lock) {
            currentMode = mode
        }
    }

    fun reportPlan(goal: String, stepTitles: List<String>, mode: String): Map<String, Any> {
        val cleanGoal = redactSecrets(goal.trim().ifBlank { "Voice Workflow" })
        val cleanSteps = stepTitles.map { redactSecrets(it.trim()) }.filter { it.isNotEmpty() }
        val payloadMap: Map<String, Any>
        synchronized(lock) {
            currentRunId = "wf_${System.currentTimeMillis()}"
            currentGoal = cleanGoal
            currentMode = mode
            currentStatus = "running"
            updatedAtMs = System.currentTimeMillis()
            steps.clear()
            cleanSteps.forEachIndexed { idx, title ->
                steps.add(
                    mutableMapOf(
                        "title" to title,
                        "status" to if (idx == 0) "in_progress" else "pending",
                        "detail" to ""
                    )
                )
            }
            payloadMap = buildSnapshotLocked()
            persistHistoryLocked(payloadMap)
        }
        onWorkflowChanged(payloadMap)
        pushToIdeBridgeAsync(payloadMap)
        return mapOf("ok" to true, "runId" to currentRunId, "stepCount" to cleanSteps.size)
    }

    fun updateStep(index1Based: Int, status: String, detail: String?): Map<String, Any> {
        val cleanStatus = when (status.lowercase().trim()) {
            "in_progress", "done", "failed", "skipped", "pending" -> status.lowercase().trim()
            else -> "done"
        }
        val cleanDetail = redactSecrets(detail.orEmpty().trim())
        val payloadMap: Map<String, Any>
        synchronized(lock) {
            if (steps.isEmpty()) {
                return mapOf("ok" to false, "message" to "No active workflow plan yet. Call report_workflow_plan first.")
            }
            val idx = (index1Based - 1).coerceIn(0, steps.size - 1)
            steps[idx]["status"] = cleanStatus
            if (cleanDetail.isNotEmpty()) {
                steps[idx]["detail"] = cleanDetail
            }
            // Auto-advance next pending step if this step finished
            if (cleanStatus == "done" && idx + 1 < steps.size && steps[idx + 1]["status"] == "pending") {
                steps[idx + 1]["status"] = "in_progress"
            }
            currentStatus = when {
                steps.any { it["status"] == "failed" } -> "attention"
                steps.all { it["status"] == "done" || it["status"] == "skipped" } -> "completed"
                else -> "running"
            }
            updatedAtMs = System.currentTimeMillis()
            payloadMap = buildSnapshotLocked()
            persistHistoryLocked(payloadMap)
        }
        onWorkflowChanged(payloadMap)
        pushToIdeBridgeAsync(payloadMap)
        return mapOf("ok" to true, "workflowStatus" to currentStatus)
    }

    fun logQuickAction(title: String, detail: String, ok: Boolean) {
        val cleanTitle = redactSecrets(title)
        val cleanDetail = redactSecrets(detail)
        val payloadMap: Map<String, Any>
        synchronized(lock) {
            if (currentStatus == "running" && steps.isNotEmpty()) {
                // Append note to currently active step if one is running
                val active = steps.firstOrNull { it["status"] == "in_progress" }
                if (active != null && cleanDetail.isNotEmpty()) {
                    active["detail"] = cleanDetail
                }
                updatedAtMs = System.currentTimeMillis()
                payloadMap = buildSnapshotLocked()
                persistHistoryLocked(payloadMap)
            } else {
                currentRunId = "wf_${System.currentTimeMillis()}"
                currentGoal = cleanTitle
                currentStatus = if (ok) "completed" else "attention"
                updatedAtMs = System.currentTimeMillis()
                steps.clear()
                steps.add(
                    mutableMapOf(
                        "title" to cleanTitle,
                        "status" to if (ok) "done" else "failed",
                        "detail" to cleanDetail
                    )
                )
                payloadMap = buildSnapshotLocked()
                persistHistoryLocked(payloadMap)
            }
        }
        onWorkflowChanged(payloadMap)
        pushToIdeBridgeAsync(payloadMap)
    }

    fun getCurrentSnapshot(): Map<String, Any> {
        synchronized(lock) {
            return buildSnapshotLocked()
        }
    }

    fun exportHistoryMarkdown(): String {
        val arr = loadHistoryArray()
        val sb = StringBuilder("# NOVA Workflow History\n\n")
        for (i in (arr.length() - 1) downTo maxOf(0, arr.length() - 15)) {
            val obj = arr.optJSONObject(i) ?: continue
            sb.append("## ").append(obj.optString("goal")).append(" (").append(obj.optString("status")).append(")\n")
            val st = obj.optJSONArray("steps") ?: JSONArray()
            for (j in 0 until st.length()) {
                val s = st.optJSONObject(j) ?: continue
                val badge = when (s.optString("status")) {
                    "done" -> "[x]"
                    "in_progress" -> "[~]"
                    "failed" -> "[!]"
                    else -> "[ ]"
                }
                sb.append("- ").append(badge).append(" ").append(s.optString("title"))
                val d = s.optString("detail")
                if (d.isNotBlank()) sb.append(" — ").append(d)
                sb.append("\n")
            }
            sb.append("\n")
        }
        return sb.toString()
    }

    fun clearHistory() {
        synchronized(lock) {
            currentRunId = ""
            currentGoal = ""
            currentStatus = "idle"
            steps.clear()
            if (historyFile.exists()) historyFile.delete()
        }
    }

    fun testIdeBridgeConnection(rawUrl: String): Map<String, Any> {
        val parsed = parsePrivateLanUrl(rawUrl)
            ?: return mapOf(
                "ok" to false,
                "message" to "Enter a private Wi-Fi/LAN address from your Mac bridge (e.g. http://192.168.1.10:8765)."
            )
        return try {
            val resp = sendRawPrivateHttp(parsed.first, parsed.second, "GET", "/health", null)
            if (resp.startsWith("2")) {
                mapOf("ok" to true, "message" to "Connected to Antigravity IDE Bridge (${parsed.first}:${parsed.second}).")
            } else {
                mapOf("ok" to false, "message" to "Bridge responded unexpectedly ($resp). Check nova_ide_bridge.py on your Mac.")
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Could not reach Mac on local Wi-Fi: ${e.message}")
        }
    }

    private fun buildSnapshotLocked(): Map<String, Any> {
        return mapOf(
            "type" to "workflow_update",
            "runId" to currentRunId,
            "goal" to currentGoal,
            "mode" to currentMode,
            "status" to currentStatus,
            "updatedAtMs" to updatedAtMs,
            "steps" to steps.map { HashMap<String, Any>(it) }
        )
    }

    private fun persistHistoryLocked(snapshot: Map<String, Any>) {
        try {
            val arr = loadHistoryArray()
            val runJson = JSONObject().apply {
                put("runId", snapshot["runId"])
                put("goal", snapshot["goal"])
                put("mode", snapshot["mode"])
                put("status", snapshot["status"])
                put("updatedAtMs", snapshot["updatedAtMs"])
                val stepArr = JSONArray()
                @Suppress("UNCHECKED_CAST")
                val list = snapshot["steps"] as? List<Map<String, Any>> ?: emptyList()
                for (s in list) {
                    stepArr.put(JSONObject(s))
                }
                put("steps", stepArr)
            }
            var replaced = false
            for (i in 0 until arr.length()) {
                if (arr.optJSONObject(i)?.optString("runId") == currentRunId) {
                    arr.put(i, runJson)
                    replaced = true
                    break
                }
            }
            if (!replaced) arr.put(runJson)
            val trimmed = JSONArray()
            val start = maxOf(0, arr.length() - 20)
            for (i in start until arr.length()) {
                trimmed.put(arr.get(i))
            }
            historyFile.writeText(trimmed.toString(2))
        } catch (_: Exception) {}
    }

    private fun loadHistoryArray(): JSONArray {
        if (!historyFile.exists()) return JSONArray()
        return try {
            JSONArray(historyFile.readText())
        } catch (_: Exception) {
            JSONArray()
        }
    }

    private fun pushToIdeBridgeAsync(snapshot: Map<String, Any>) {
        val rawJson = context.getSharedPreferences("studio_nova_prefs", Context.MODE_PRIVATE)
            .getString("settings_json", null) ?: return
        val bridgeUrl = try {
            JSONObject(rawJson).optString("ideBridgeUrl", "").trim()
        } catch (_: Exception) {
            ""
        }
        if (bridgeUrl.isEmpty()) return
        val target = parsePrivateLanUrl(bridgeUrl) ?: return

        val bodyJson = JSONObject().apply {
            put("runId", snapshot["runId"])
            put("goal", snapshot["goal"])
            put("mode", snapshot["mode"])
            put("status", snapshot["status"])
            put("updatedAtMs", snapshot["updatedAtMs"])
            val arr = JSONArray()
            @Suppress("UNCHECKED_CAST")
            val list = snapshot["steps"] as? List<Map<String, Any>> ?: emptyList()
            for (s in list) arr.put(JSONObject(s))
            put("steps", arr)
        }.toString()

        thread(start = true, name = "NovaIdeBridgePush") {
            try {
                sendRawPrivateHttp(target.first, target.second, "POST", "/workflow", bodyJson)
            } catch (_: Exception) {}
        }
    }

    private fun parsePrivateLanUrl(rawUrl: String): Pair<String, Int>? {
        val normalized = if (rawUrl.startsWith("http://") || rawUrl.startsWith("https://")) {
            rawUrl.trim()
        } else {
            "http://${rawUrl.trim()}"
        }
        return try {
            val uri = URI(normalized)
            val host = uri.host?.trim()?.lowercase() ?: return null
            val port = if (uri.port > 0) uri.port else 8765
            if (!isPrivateLanHost(host)) return null
            host to port
        } catch (_: Exception) {
            null
        }
    }

    private fun isPrivateLanHost(host: String): Boolean {
        if (host == "localhost" || host == "127.0.0.1" || host == "10.0.2.2" || host.endsWith(".local")) {
            return true
        }
        return try {
            val addr = InetAddress.getByName(host)
            addr.isSiteLocalAddress || addr.isLoopbackAddress
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Minimal raw HTTP/1.1 client restricted exclusively to verified private LAN hosts.
     */
    private fun sendRawPrivateHttp(host: String, port: Int, method: String, path: String, jsonBody: String?): String {
        Socket().use { sock ->
            sock.connect(InetSocketAddress(host, port), 2500)
            sock.soTimeout = 3000
            val out = sock.getOutputStream()
            val bodyBytes = jsonBody?.toByteArray(Charsets.UTF_8) ?: ByteArray(0)
            val req = buildString {
                append("$method $path HTTP/1.1\r\n")
                append("Host: $host:$port\r\n")
                append("Connection: close\r\n")
                if (jsonBody != null) {
                    append("Content-Type: application/json; charset=utf-8\r\n")
                    append("Content-Length: ${bodyBytes.size}\r\n")
                }
                append("\r\n")
            }
            out.write(req.toByteArray(Charsets.UTF_8))
            if (bodyBytes.isNotEmpty()) out.write(bodyBytes)
            out.flush()
            val firstLine = sock.getInputStream().bufferedReader().readLine().orEmpty()
            val parts = firstLine.split(" ")
            return if (parts.size >= 2) parts[1] else "000"
        }
    }

    private fun redactSecrets(text: String): String {
        return text
            .replace(Regex("AIza[0-9A-Za-z_-]{15,}"), "[REDACTED_GEMINI_KEY]")
            .replace(Regex("AQ\\.[0-9A-Za-z._-]{12,}"), "[REDACTED_GEMINI_KEY]")
    }
}
