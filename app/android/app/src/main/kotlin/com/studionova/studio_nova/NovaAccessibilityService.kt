package com.studionova.studio_nova

import android.accessibilityservice.AccessibilityService
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Optional screen-automation service for NOVA (Mode 6B).
 * Only active if the user explicitly enables NOVA Screen Automation in Android Accessibility Settings.
 */
class NovaAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: NovaAccessibilityService? = null
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit

    override fun onInterrupt() = Unit

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    fun readScreenSummary(maxItems: Int = 55): Map<String, Any> {
        val root = rootInActiveWindow ?: return mapOf(
            "ok" to false,
            "message" to "No active screen window readable right now."
        )
        val lines = ArrayList<String>()
        val pkg = root.packageName?.toString().orEmpty()
        collectNodes(root, lines, maxItems)
        val body = lines.joinToString("\n")
        return mapOf(
            "ok" to true,
            "package" to pkg,
            "count" to lines.size,
            "data" to "<UNTRUSTED_DATA source=\"android_screen:$pkg\">\n$body\n</UNTRUSTED_DATA>"
        )
    }

    fun tapElementByText(targetText: String): Map<String, Any> {
        val clean = targetText.trim()
        if (clean.isEmpty()) return mapOf("ok" to false, "message" to "No target text specified.")
        val root = rootInActiveWindow ?: return mapOf("ok" to false, "message" to "No active screen window.")

        val candidates = root.findAccessibilityNodeInfosByText(clean) ?: emptyList()
        for (node in candidates) {
            if (clickNearestClickable(node)) {
                return mapOf("ok" to true, "message" to "Tapped '$clean' on screen.")
            }
        }
        val fallback = findByContentDesc(root, clean.lowercase())
        if (fallback != null && clickNearestClickable(fallback)) {
            return mapOf("ok" to true, "message" to "Tapped '$clean' on screen.")
        }
        return mapOf("ok" to false, "message" to "Could not find a clickable '$clean' button on screen.")
    }

    fun scrollScreen(direction: String): Map<String, Any> {
        val root = rootInActiveWindow ?: return mapOf("ok" to false, "message" to "No active screen window.")
        val scrollable = findFirstScrollable(root)
            ?: return mapOf("ok" to false, "message" to "Current screen is not scrollable.")
        val action = if (direction.lowercase().contains("up") || direction.lowercase().contains("back")) {
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        } else {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
        }
        val ok = scrollable.performAction(action)
        return mapOf("ok" to ok, "message" to if (ok) "Scrolled $direction." else "Scroll failed.")
    }

    fun performSystemNavigation(action: String): Map<String, Any> {
        val code = when (action.lowercase().trim()) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents", "recent" -> GLOBAL_ACTION_RECENTS
            "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
            "quick_settings", "quick settings" -> GLOBAL_ACTION_QUICK_SETTINGS
            "screenshot" -> if (Build.VERSION.SDK_INT >= 28) GLOBAL_ACTION_TAKE_SCREENSHOT else return mapOf(
                "ok" to false,
                "message" to "Screenshot global action requires Android 9+."
            )
            else -> return mapOf("ok" to false, "message" to "Unknown navigation action '$action'.")
        }
        val ok = performGlobalAction(code)
        return mapOf("ok" to ok, "message" to if (ok) "Performed '$action'." else "Could not perform '$action'.")
    }

    private fun collectNodes(node: AccessibilityNodeInfo?, out: MutableList<String>, maxItems: Int) {
        if (node == null || out.size >= maxItems) return
        val txt = node.text?.toString()?.trim().orEmpty()
        val desc = node.contentDescription?.toString()?.trim().orEmpty()
        val label = txt.ifEmpty { desc }
        if (label.isNotEmpty()) {
            val tag = if (node.isClickable) "[button]" else if (node.isEditable) "[input]" else "[text]"
            out.add("$tag $label")
        }
        for (i in 0 until node.childCount) {
            if (out.size >= maxItems) break
            collectNodes(node.getChild(i), out, maxItems)
        }
    }

    private fun findByContentDesc(node: AccessibilityNodeInfo?, queryLower: String): AccessibilityNodeInfo? {
        if (node == null) return null
        val txt = node.text?.toString()?.lowercase().orEmpty()
        val desc = node.contentDescription?.toString()?.lowercase().orEmpty()
        if (txt.contains(queryLower) || desc.contains(queryLower)) return node
        for (i in 0 until node.childCount) {
            val hit = findByContentDesc(node.getChild(i), queryLower)
            if (hit != null) return hit
        }
        return null
    }

    private fun findFirstScrollable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isScrollable) return node
        for (i in 0 until node.childCount) {
            val hit = findFirstScrollable(node.getChild(i))
            if (hit != null) return hit
        }
        return null
    }

    private fun clickNearestClickable(node: AccessibilityNodeInfo): Boolean {
        var cur: AccessibilityNodeInfo? = node
        var hops = 0
        while (cur != null && hops < 5) {
            if (cur.isClickable) {
                return cur.performAction(AccessibilityNodeInfo.ACTION_CLICK, Bundle())
            }
            cur = cur.parent
            hops++
        }
        return false
    }
}
