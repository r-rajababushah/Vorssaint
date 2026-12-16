package com.maclink.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import kotlin.math.hypot

class MacLinkAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: MacLinkAccessibilityService? = null
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var downX: Float = 0f
    private var downY: Float = 0f
    private var downTime: Long = 0L

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    private fun screenDimensions(): Pair<Float, Float> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            bounds.width().toFloat() to bounds.height().toFloat()
        } else {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(metrics)
            metrics.widthPixels.toFloat() to metrics.heightPixels.toFloat()
        }
    }

    fun handleRemoteTouch(action: String, normX: Double, normY: Double) {
        mainHandler.post {
            val (w, h) = screenDimensions()
            val px = (normX.coerceIn(0.0, 1.0) * w).toFloat().coerceIn(1f, w - 2f)
            val py = (normY.coerceIn(0.0, 1.0) * h).toFloat().coerceIn(1f, h - 2f)

            when (action) {
                "DOWN" -> {
                    downX = px
                    downY = py
                    downTime = System.currentTimeMillis()
                }
                "MOVE" -> {}
                "UP" -> {
                    val dist = hypot((px - downX).toDouble(), (py - downY).toDouble())
                    val path = Path()
                    val duration: Long
                    if (dist < 12.0) {
                        path.moveTo(px, py)
                        path.lineTo((px + 1f).coerceAtMost(w - 1f), (py + 1f).coerceAtMost(h - 1f))
                        duration = 60L
                    } else {
                        path.moveTo(downX, downY)
                        path.lineTo(px, py)
                        duration = (System.currentTimeMillis() - downTime).coerceIn(100L, 600L)
                    }
                    val stroke = GestureDescription.StrokeDescription(path, 0L, duration)
                    dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
                }
                "SCROLL_UP" -> performScroll(px, py, dy = 420f, maxH = h)
                "SCROLL_DOWN" -> performScroll(px, py, dy = -420f, maxH = h)
            }
        }
    }

    private fun performScroll(cx: Float, cy: Float, dy: Float, maxH: Float) {
        val targetY = (cy + dy).coerceIn(10f, maxH - 10f)
        val path = Path().apply {
            moveTo(cx, cy)
            lineTo(cx, targetY)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 180L)
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun handleInputText(text: String) {
        if (text.isEmpty()) return
        mainHandler.post {
            val root = rootInActiveWindow ?: return@post
            val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return@post
            val currentText = focused.text?.toString() ?: ""
            val args = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, currentText + text)
            }
            focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        }
    }

    fun handleNavAction(action: String) {
        mainHandler.post {
            when (action) {
                "BACK" -> performGlobalAction(GLOBAL_ACTION_BACK)
                "HOME" -> performGlobalAction(GLOBAL_ACTION_HOME)
                "RECENTS" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
                "NOTIFICATIONS" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
                "LOCK" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                }
                "VOL_UP" -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
                }
                "VOL_DOWN" -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
                }
            }
        }
    }
}
