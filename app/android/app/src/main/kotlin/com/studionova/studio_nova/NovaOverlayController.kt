package com.studionova.studio_nova

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Siri-style Tahoe Liquid Glass floating capsule (TYPE_APPLICATION_OVERLAY).
 * On Android 15/16 (API 35/36), keeping a visible overlay window attached legally
 * satisfies the Visible Overlay BAL exemption so sequential app-open commands succeed.
 */
class NovaOverlayController(
    private val context: Context,
    private val onSleepTap: () -> Unit
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val wm = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager

    private var containerView: LinearLayout? = null
    private var dotView: android.view.View? = null
    private var labelView: TextView? = null

    @Volatile
    var isVisible: Boolean = false
        private set

    fun show(statusText: String, accentHex: Int = 0xFF96C7F8.toInt()) {
        if (!Settings.canDrawOverlays(context) || wm == null) return
        mainHandler.post { showOnMain(statusText, accentHex) }
    }

    fun hide() {
        if (wm == null) return
        mainHandler.post {
            val view = containerView ?: return@post
            try {
                wm.removeViewImmediate(view)
            } catch (_: Exception) {
                try {
                    wm.removeView(view)
                } catch (_: Exception) {}
            }
            containerView = null
            dotView = null
            labelView = null
            isVisible = false
        }
    }

    /**
     * Ensures the visible overlay window is attached and laid out before calling startActivity
     * from a background service on Android 14/15/16.
     */
    fun ensureVisibleForLaunch(statusText: String) {
        if (!Settings.canDrawOverlays(context) || wm == null) return
        if (Looper.myLooper() == Looper.getMainLooper()) {
            showOnMain(statusText, 0xFF83D9BA.toInt())
            return
        }
        val alreadyUp = isVisible
        val latch = CountDownLatch(1)
        mainHandler.post {
            showOnMain(statusText, 0xFF83D9BA.toInt())
            latch.countDown()
        }
        try {
            latch.await(250, TimeUnit.MILLISECONDS)
            if (!alreadyUp) {
                Thread.sleep(90)
            }
        } catch (_: InterruptedException) {}
    }

    private fun showOnMain(statusText: String, accentHex: Int) {
        if (!Settings.canDrawOverlays(context) || wm == null) return
        if (containerView != null && isVisible) {
            labelView?.text = statusText
            (dotView?.background as? GradientDrawable)?.setColor(accentHex)
            return
        }

        val density = context.resources.displayMetrics.density
        fun dp(v: Int): Int = (v * density).toInt()

        val pillBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(999).toFloat()
            setColor(Color.parseColor("#EC0B0F17"))
            setStroke(dp(1), Color.parseColor("#44FFFFFF"))
        }

        val root = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = pillBg
            elevation = dp(12).toFloat()
            setPadding(dp(14), dp(9), dp(14), dp(9))
        }

        val dotDrawable = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(accentHex)
        }
        val dot = android.view.View(context).apply {
            background = dotDrawable
        }
        val dotLp = LinearLayout.LayoutParams(dp(9), dp(9)).apply {
            marginEnd = dp(9)
        }
        root.addView(dot, dotLp)

        val label = TextView(context).apply {
            text = statusText
            setTextColor(Color.parseColor("#F3F6FC"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            maxLines = 1
        }
        root.addView(label)

        val divider = TextView(context).apply {
            text = "  ·  "
            setTextColor(Color.parseColor("#66FFFFFF"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        }
        root.addView(divider)

        val sleepBtn = TextView(context).apply {
            text = "Sleep"
            setTextColor(Color.parseColor("#FFA9C1E8"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(dp(4), dp(2), dp(2), dp(2))
            setOnClickListener {
                onSleepTap()
            }
        }
        root.addView(sleepBtn)

        root.setOnClickListener {
            val openApp = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            try {
                context.startActivity(openApp)
            } catch (_: Exception) {}
        }

        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = dp(42)
        }

        try {
            wm.addView(root, params)
            containerView = root
            dotView = dot
            labelView = label
            isVisible = true
        } catch (_: Exception) {
            isVisible = false
        }
    }
}
