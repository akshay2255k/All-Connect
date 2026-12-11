package com.appu.allconnect.mobile_app

import android.accessibilityservice.AccessibilityService
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

class ClipboardAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: ClipboardAccessibilityService? = null
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    @Volatile
    private var lastTriggerMs: Long = 0L

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (!AppPowerState.isEnabled(this)) return
        if (event == null) return
        if (event.packageName?.toString() == packageName) return
        if (KeepAliveService.isRecentlyWrittenFromPc()) return

        if (isCopyRelatedEvent(event)) {
            val now = System.currentTimeMillis()
            if (now - lastTriggerMs < 600L) return
            lastTriggerMs = now

            mainHandler.postDelayed(
                {
                    if (AppPowerState.isEnabled(this@ClipboardAccessibilityService)) {
                        KeepAliveService.requestClipboardRead(this@ClipboardAccessibilityService)
                    }
                },
                250L
            )
        }
    }

    private fun isCopyRelatedEvent(event: AccessibilityEvent): Boolean {
        val pkg = event.packageName?.toString()?.lowercase() ?: ""
        val cls = event.className?.toString()?.lowercase() ?: ""
        val textJoined = event.text
            ?.joinToString(" ") { it?.toString() ?: "" }
            ?.lowercase()
            ?: ""
        val desc = event.contentDescription?.toString()?.lowercase() ?: ""
        val combined = "$textJoined $desc"

        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_CLICKED -> {
                if (containsCopyWord(combined)) return true

                try {
                    val src = event.source
                    if (src != null) {
                        if (nodeContainsCopy(src, 0)) return true
                        val parent = src.parent
                        if (parent != null && nodeTextMatchesCopy(parent)) return true
                    }
                } catch (_: Exception) {
                }
            }

            AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED,
            AccessibilityEvent.TYPE_ANNOUNCEMENT -> {
                if (combined.contains("copied") ||
                    combined.contains("clipboard") ||
                    combined.contains("കോപ്പി")
                ) {
                    return true
                }
            }

            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                if (cls.contains("clipboard") ||
                    combined.contains("copied") ||
                    combined.contains("clipboard") ||
                    (pkg == "com.android.systemui" &&
                        (combined.contains("edit") || combined.contains("share") || cls.contains("clipboard")))
                ) {
                    return true
                }
            }
        }
        return false
    }

    private fun nodeTextMatchesCopy(node: AccessibilityNodeInfo): Boolean {
        val text = node.text?.toString()?.lowercase() ?: ""
        val desc = node.contentDescription?.toString()?.lowercase() ?: ""
        val resId = node.viewIdResourceName?.lowercase() ?: ""
        return containsCopyWord("$text $desc") || resId.contains("copy")
    }

    private fun nodeContainsCopy(node: AccessibilityNodeInfo?, depth: Int): Boolean {
        if (node == null || depth > 3) return false
        if (nodeTextMatchesCopy(node)) return true
        val count = node.childCount
        for (i in 0 until count) {
            if (nodeContainsCopy(node.getChild(i), depth + 1)) {
                return true
            }
        }
        return false
    }

    private fun containsCopyWord(value: String): Boolean {
        if (value.isBlank()) return false
        val cleaned = value.replace("copyright", "")
        return cleaned.contains("copy") ||
            cleaned.contains("copied") ||
            cleaned.contains("കോപ്പി")
    }

    override fun onInterrupt() {
        // No cleanup needed
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }
}
