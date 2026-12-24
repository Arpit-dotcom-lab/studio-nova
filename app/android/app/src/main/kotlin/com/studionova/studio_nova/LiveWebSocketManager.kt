package com.studionova.studio_nova

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import java.util.concurrent.TimeUnit

/**
 * Native Android OkHttp WebSocket client for Gemini Live.
 * Uses Android OS DNS, IPv4/IPv6 Happy Eyeballs, and system TLS cleanly.
 */
class LiveWebSocketManager(
    private val onEvent: (Map<String, Any>) -> Unit
) {
    private val client = OkHttpClient.Builder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS) // Streaming WebSocket
        .pingInterval(20, TimeUnit.SECONDS)
        .build()

    @Volatile
    private var webSocket: WebSocket? = null

    @Volatile
    private var activeId: Int = 0

    @Synchronized
    fun connect(connId: Int, url: String, headers: Map<String, String>) {
        disconnect()
        activeId = connId
        val reqBuilder = Request.Builder().url(url)
        headers.forEach { (k, v) -> reqBuilder.addHeader(k, v) }

        webSocket = client.newWebSocket(reqBuilder.build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                if (activeId != connId) return
                onEvent(mapOf("type" to "ws_open", "connId" to connId))
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (activeId != connId) return
                onEvent(mapOf("type" to "ws_message", "connId" to connId, "text" to text))
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                if (activeId != connId) return
                onEvent(mapOf("type" to "ws_message", "connId" to connId, "text" to bytes.utf8()))
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(code, reason)
                if (activeId != connId) return
                onEvent(mapOf("type" to "ws_closed", "connId" to connId, "code" to code, "reason" to reason))
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (activeId != connId) return
                onEvent(mapOf("type" to "ws_closed", "connId" to connId, "code" to code, "reason" to reason))
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                if (activeId != connId) return
                val httpInfo = if (response != null) "HTTP ${response.code}: ${response.message}" else ""
                val msg = listOf(httpInfo, t.message ?: t.javaClass.simpleName)
                    .filter { it.isNotBlank() }
                    .joinToString(" — ")
                onEvent(mapOf("type" to "ws_error", "connId" to connId, "message" to msg))
            }
        })
    }

    fun send(text: String): Boolean {
        return webSocket?.send(text) ?: false
    }

    @Synchronized
    fun disconnect() {
        activeId = -1
        try {
            webSocket?.close(1000, "client_disconnect")
        } catch (_: Exception) {
        }
        webSocket = null
    }
}
