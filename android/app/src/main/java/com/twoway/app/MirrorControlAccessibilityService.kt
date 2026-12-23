package com.twoway.app

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

class MirrorControlAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: MirrorControlAccessibilityService? = null
            private set
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No-op; we only dispatch gestures and global actions on demand from Mac.
    }

    override fun onInterrupt() {}

    fun performTap(normX: Double, normY: Double) {
        val dm = resources.displayMetrics
        val x = (normX.coerceIn(0.0, 1.0) * dm.widthPixels).toFloat()
        val y = (normY.coerceIn(0.0, 1.0) * dm.heightPixels).toFloat()
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 45L)
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun performSwipe(normX1: Double, normY1: Double, normX2: Double, normY2: Double, durationMs: Long = 240L) {
        val dm = resources.displayMetrics
        val x1 = (normX1.coerceIn(0.0, 1.0) * dm.widthPixels).toFloat()
        val y1 = (normY1.coerceIn(0.0, 1.0) * dm.heightPixels).toFloat()
        val x2 = (normX2.coerceIn(0.0, 1.0) * dm.widthPixels).toFloat()
        val y2 = (normY2.coerceIn(0.0, 1.0) * dm.heightPixels).toFloat()
        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs.coerceIn(80L, 1200L))
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun performNav(action: String) {
        when (action.uppercase()) {
            "BACK" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "HOME" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "RECENTS" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
        }
    }

    fun inputText(text: String) {
        val root = rootInActiveWindow ?: return
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return
        val existing = focused.text?.toString() ?: ""
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, existing + text)
        }
        focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }
}
