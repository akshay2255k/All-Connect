package com.appu.allconnect.mobile_app

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Color
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.Log
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

class ScreenControlAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: ScreenControlAccessibilityService? = null

        fun disableServiceNow(): Boolean {
            val svc = instance ?: return false
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    svc.disableSelf()
                    instance = null
                    true
                } catch (_: Exception) {
                    false
                }
            } else {
                false
            }
        }

        fun isEnabled(context: Context): Boolean {
            return try {
                val enabled = Settings.Secure.getString(
                    context.contentResolver,
                    Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
                ) ?: return false
                val shortName = "${context.packageName}/.ScreenControlAccessibilityService"
                val fullName =
                    "${context.packageName}/${ScreenControlAccessibilityService::class.java.name}"
                enabled.split(':').any {
                    it.equals(shortName, ignoreCase = true) ||
                        it.equals(fullName, ignoreCase = true)
                }
            } catch (_: Exception) {
                false
            }
        }

        fun handleRemoteInput(args: Map<String, Any?>): Boolean {
            val svc = instance ?: return false
            if (!AppPowerState.isBgPrefEnabled(svc, "bg_remote_touch")) return false
            val cmd = (args["cmd"] as? String) ?: return false

            return when (cmd) {
                "tap" -> {
                    val nx = (args["x"] as? Number)?.toFloat() ?: return false
                    val ny = (args["y"] as? Number)?.toFloat() ?: return false
                    svc.performTap(nx, ny)
                }
                "swipe" -> {
                    val nx1 = (args["x1"] as? Number)?.toFloat() ?: return false
                    val ny1 = (args["y1"] as? Number)?.toFloat() ?: return false
                    val nx2 = (args["x2"] as? Number)?.toFloat() ?: return false
                    val ny2 = (args["y2"] as? Number)?.toFloat() ?: return false
                    val ms = (args["ms"] as? Number)?.toLong() ?: 220L
                    svc.performSwipe(nx1, ny1, nx2, ny2, ms)
                }
                "nav" -> {
                    val key = (args["key"] as? String) ?: return false
                    svc.performNav(key)
                }
                "text" -> {
                    val txt = (args["text"] as? String) ?: return false
                    svc.performTextInput(txt)
                }
                else -> false
            }
        }

        fun toggleQuickSettingsTile(kind: String): Boolean {
            val svc = instance ?: return false
            if (Looper.myLooper() == Looper.getMainLooper()) {
                svc.performQsTileToggleAsync(kind) {}
                return true
            }
            return svc.performQsTileToggle(kind)
        }

        fun toggleQuickSettingsTileAsync(kind: String, onDone: (Boolean) -> Unit): Boolean {
            val svc = instance ?: run {
                onDone(false)
                return false
            }
            svc.performQsTileToggleAsync(kind, onDone)
            return true
        }

        fun handleUniversalInput(args: Map<String, Any?>): Boolean {
            val svc = instance ?: return false
            if (!AppPowerState.isBgPrefEnabled(svc, "bg_remote_touch")) return false
            val cmd = (args["cmd"] as? String) ?: return false

            return when (cmd) {
                "universal_show_cursor" -> svc.showVirtualCursorNow()
                "universal_move" -> {
                    val dx = (args["dx"] as? Number)?.toFloat() ?: 0f
                    val dy = (args["dy"] as? Number)?.toFloat() ?: 0f
                    svc.moveVirtualCursor(dx, dy)
                }
                "universal_click" -> {
                    val button = (args["button"] as? String) ?: "left"
                    if (button == "back") {
                        svc.performNav("back")
                    } else {
                        svc.clickAtVirtualCursor()
                    }
                }
                "universal_scroll" -> {
                    val delta = (args["delta"] as? Number)?.toInt() ?: 0
                    svc.scrollAtVirtualCursor(delta)
                }
                "universal_text" -> {
                    val txt = (args["text"] as? String) ?: return false
                    svc.performDirectTypeNoClipboard(txt)
                }
                "universal_key" -> {
                    val key = (args["key"] as? String) ?: return false
                    when (key.lowercase()) {
                        "backspace" -> svc.performDirectTypeNoClipboard("__BACKSPACE__")
                        "back" -> svc.performNav("back")
                        "enter" -> {
                            val focused = svc.findEditableFocusNode()
                            if (focused != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                focused.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                            } else {
                                svc.performDirectTypeNoClipboard("\n")
                            }
                        }
                        "left" -> svc.performSwipe(0.75f, 0.5f, 0.25f, 0.5f, 160L)
                        "right" -> svc.performSwipe(0.25f, 0.5f, 0.75f, 0.5f, 160L)
                        "up" -> svc.performSwipe(0.5f, 0.7f, 0.5f, 0.35f, 160L)
                        "down" -> svc.performSwipe(0.5f, 0.35f, 0.5f, 0.7f, 160L)
                        "tab" -> {
                            val focused = svc.findEditableFocusNode()
                            if (focused != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                                focused.performAction(AccessibilityNodeInfo.ACTION_NEXT_HTML_ELEMENT) ||
                                    focused.performAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS) ||
                                    true
                            } else {
                                true
                            }
                        }
                        else -> false
                    }
                }
                else -> false
            }
        }
    }

    private val uiHandler = Handler(Looper.getMainLooper())
    private var cursorView: View? = null
    private var cursorLp: WindowManager.LayoutParams? = null
    private var cursorX: Float = -1f
    private var cursorY: Float = -1f
    private val hideCursorRunnable = Runnable { removeCursorOverlay() }

    override fun onCreate() {
        try {
            super.onCreate()
        } catch (_: Throwable) {
        }
    }

    override fun onServiceConnected() {
        try {
            super.onServiceConnected()
        } catch (_: Throwable) {
        }
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        try {
            if (event?.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
                val pkg = event.packageName?.toString()?.lowercase() ?: return
                PhoneAdaptiveAiEngine.onForegroundPackageChanged(this, pkg)

                // Auto-pause Screen Mirroring on UPI / Banking apps when enabled
                if (ScreenCastService.isCasting &&
                    AppPowerState.isBgPrefEnabled(this, "bg_upi_auto_pause")
                ) {
                    val isUpiOrBank = pkg == "com.google.android.apps.nbu.paisa.user" ||
                        pkg == "com.phonepe.app" ||
                        pkg == "net.one97.paytm" ||
                        pkg == "in.org.npci.upiapp" ||
                        pkg == "in.amazon.mshop.android.shopping" ||
                        pkg == "com.dreamplug.androidapp" ||
                        pkg == "com.csam.icici.bank.imobile" ||
                        pkg == "com.sbi.lotusintouch" ||
                        pkg == "com.axis.mobile" ||
                        pkg == "com.snapwork.hdfc"
                    if (isUpiOrBank) {
                        try {
                            startService(
                                android.content.Intent(this, ScreenCastService::class.java).apply {
                                    action = ScreenCastService.ACTION_STOP
                                }
                            )
                            NativeBridge.methodChannel?.invokeMethod(
                                "onScreenCastStatus",
                                mapOf(
                                    "active" to false,
                                    "w" to 0,
                                    "h" to 0,
                                    "message" to "Screen mirroring paused for UPI/Banking privacy"
                                )
                            )
                        } catch (_: Exception) {
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }
    }

    override fun onInterrupt() {
        try {
            // Keep service alive cleanly
        } catch (_: Throwable) {
        }
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        try {
            uiHandler.removeCallbacks(hideCursorRunnable)
            removeCursorOverlay()
        } catch (_: Throwable) {
        }
        if (instance === this) {
            instance = null
        }
        return try {
            super.onUnbind(intent)
        } catch (_: Throwable) {
            false
        }
    }

    override fun onDestroy() {
        try {
            qsExecutor.shutdownNow()
        } catch (_: Throwable) {
        }
        try {
            uiHandler.removeCallbacks(hideCursorRunnable)
            removeCursorOverlay()
        } catch (_: Throwable) {
        }
        if (instance === this) {
            instance = null
        }
        try {
            super.onDestroy()
        } catch (_: Throwable) {
        }
    }

    private fun ensureCursorInitialized() {
        val (w, h) = getScreenSize()
        if (cursorX < 0f || cursorY < 0f) {
            cursorX = w * 0.5f
            cursorY = h * 0.5f
        }
    }

    private fun showOrUpdateCursorOverlay() {
        ensureCursorInitialized()
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val density = resources.displayMetrics.density
        val sizePx = (20f * density).toInt().coerceAtLeast(24)

        uiHandler.removeCallbacks(hideCursorRunnable)
        uiHandler.postDelayed(hideCursorRunnable, 4500L)

        uiHandler.post {
            try {
                if (cursorView == null) {
                    val dot = View(this).apply {
                        background = GradientDrawable().apply {
                            shape = GradientDrawable.OVAL
                            setColor(Color.parseColor("#FF00E5FF"))
                            setStroke((2.5f * density).toInt(), Color.WHITE)
                        }
                    }
                    val lp = WindowManager.LayoutParams(
                        sizePx,
                        sizePx,
                        WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                        PixelFormat.TRANSLUCENT
                    ).apply {
                        gravity = Gravity.TOP or Gravity.START
                        x = (cursorX - sizePx / 2f).toInt()
                        y = (cursorY - sizePx / 2f).toInt()
                    }
                    wm.addView(dot, lp)
                    cursorView = dot
                    cursorLp = lp
                } else {
                    val lp = cursorLp ?: return@post
                    lp.x = (cursorX - sizePx / 2f).toInt()
                    lp.y = (cursorY - sizePx / 2f).toInt()
                    wm.updateViewLayout(cursorView, lp)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun removeCursorOverlay() {
        val view = cursorView ?: return
        cursorView = null
        cursorLp = null
        uiHandler.post {
            try {
                val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
                wm.removeViewImmediate(view)
            } catch (_: Exception) {
            }
        }
    }

    fun showVirtualCursorNow(): Boolean {
        uiHandler.post {
            ensureCursorInitialized()
            showOrUpdateCursorOverlay()
        }
        return true
    }

    fun moveVirtualCursor(dx: Float, dy: Float): Boolean {
        uiHandler.post {
            val (w, h) = getScreenSize()
            ensureCursorInitialized()
            cursorX = (cursorX + dx * 1.35f).coerceIn(2f, w - 2f)
            cursorY = (cursorY + dy * 1.35f).coerceIn(2f, h - 2f)
            showOrUpdateCursorOverlay()
        }
        return true
    }

    fun clickAtVirtualCursor(): Boolean {
        val (w, h) = getScreenSize()
        ensureCursorInitialized()
        showOrUpdateCursorOverlay()
        return performTap(cursorX / w.coerceAtLeast(1f), cursorY / h.coerceAtLeast(1f))
    }

    fun scrollAtVirtualCursor(delta: Int): Boolean {
        val (w, h) = getScreenSize()
        ensureCursorInitialized()
        showOrUpdateCursorOverlay()
        val nx = (cursorX / w.coerceAtLeast(1f)).coerceIn(0.1f, 0.9f)
        val ny = (cursorY / h.coerceAtLeast(1f)).coerceIn(0.2f, 0.8f)
        val step = if (delta > 0) 0.16f else -0.16f
        return performSwipe(nx, ny, nx, (ny + step).coerceIn(0.05f, 0.95f), 140L)
    }

    private fun getScreenSize(): Pair<Float, Float> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.maximumWindowMetrics.bounds
            Pair(bounds.width().toFloat(), bounds.height().toFloat())
        } else {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            Pair(dm.widthPixels.toFloat(), dm.heightPixels.toFloat())
        }
    }

    private fun dispatchGestureSafe(gesture: GestureDescription): Boolean {
        val callback = object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) {
                Log.d("AllConnectTouch", "dispatchGesture onCompleted")
            }

            override fun onCancelled(gestureDescription: GestureDescription?) {
                Log.w("AllConnectTouch", "dispatchGesture onCancelled")
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            val accepted = dispatchGesture(gesture, callback, uiHandler)
            Log.d("AllConnectTouch", "dispatchGesture(main) accepted=$accepted")
            return accepted
        }
        val accepted = AtomicBoolean(false)
        val latch = CountDownLatch(1)
        uiHandler.post {
            try {
                accepted.set(dispatchGesture(gesture, callback, uiHandler))
            } catch (e: Exception) {
                Log.w("AllConnectTouch", "dispatchGesture exception: ${e.message}")
            } finally {
                latch.countDown()
            }
        }
        try {
            latch.await(250L, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
        }
        val ok = accepted.get()
        Log.d("AllConnectTouch", "dispatchGesture(bg) accepted=$ok")
        return ok
    }

    fun performTap(normX: Float, normY: Float): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val (w, h) = getScreenSize()
        val x = (normX.coerceIn(0f, 1f) * w).coerceIn(1f, (w - 2f).coerceAtLeast(1f))
        val y = (normY.coerceIn(0f, 1f) * h).coerceIn(1f, (h - 2f).coerceAtLeast(1f))

        val path = Path().apply {
            moveTo(x, y)
            lineTo(x + 0.5f, y + 0.5f)
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0L, 75L))
            .build()
        return dispatchGestureSafe(gesture)
    }

    fun performSwipe(
        normX1: Float,
        normY1: Float,
        normX2: Float,
        normY2: Float,
        durationMs: Long
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val (w, h) = getScreenSize()
        val x1 = (normX1.coerceIn(0f, 1f) * w).coerceIn(1f, (w - 2f).coerceAtLeast(1f))
        val y1 = (normY1.coerceIn(0f, 1f) * h).coerceIn(1f, (h - 2f).coerceAtLeast(1f))
        val x2 = (normX2.coerceIn(0f, 1f) * w).coerceIn(1f, (w - 2f).coerceAtLeast(1f))
        val y2 = (normY2.coerceIn(0f, 1f) * h).coerceIn(1f, (h - 2f).coerceAtLeast(1f))
        val safeMs = durationMs.coerceIn(75L, 1200L)

        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0L, safeMs))
            .build()
        return dispatchGestureSafe(gesture)
    }

    fun performNav(key: String): Boolean {
        val actionId = when (key.lowercase()) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents" -> GLOBAL_ACTION_RECENTS
            "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
            "lock" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) GLOBAL_ACTION_LOCK_SCREEN else return false
            else -> return false
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            val ok = performGlobalAction(actionId)
            Log.d("AllConnectTouch", "performNav($key) main ok=$ok")
            return ok
        }
        val result = AtomicBoolean(false)
        val latch = CountDownLatch(1)
        uiHandler.post {
            try {
                result.set(performGlobalAction(actionId))
            } catch (e: Exception) {
                Log.w("AllConnectTouch", "performNav($key) exception: ${e.message}")
            } finally {
                latch.countDown()
            }
        }
        try {
            latch.await(250L, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
        }
        val ok = result.get()
        Log.d("AllConnectTouch", "performNav($key) bg ok=$ok")
        return ok
    }

    fun performTextInput(text: String): Boolean {
        if (text.isEmpty()) return false
        return try {
            val focused = findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return false

            if (text == "__BACKSPACE__") {
                val existing = focused.text?.toString() ?: ""
                if (existing.isNotEmpty()) {
                    val args = Bundle().apply {
                        putCharSequence(
                            AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                            existing.dropLast(1)
                        )
                    }
                    return focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                }
                return true
            }

            // Try ACTION_SET_TEXT directly when field is empty or supports it, avoiding clipboard overwrite
            val current = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && focused.isShowingHintText) {
                ""
            } else {
                focused.text?.toString() ?: ""
            }
            if (current.isEmpty()) {
                val args = Bundle().apply {
                    putCharSequence(
                        AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                        text
                    )
                }
                if (focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
                    return true
                }
            }

            KeepAliveService.markWrittenFromPc()
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("AllConnectInput", text))
            val pasted = focused.performAction(AccessibilityNodeInfo.ACTION_PASTE)
            if (pasted) return true

            val args = Bundle().apply {
                putCharSequence(
                    AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                    current + text
                )
            }
            focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        } catch (_: Exception) {
            false
        }
    }

    fun findEditableFocusNode(): AccessibilityNodeInfo? {
        findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.let { return it }
        val roots = mutableListOf<AccessibilityNodeInfo>()
        try {
            rootInActiveWindow?.let { roots.add(it) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                windows?.forEach { win ->
                    win?.root?.let { r ->
                        if (!roots.contains(r)) roots.add(r)
                    }
                }
            }
        } catch (_: Exception) {
        }
        fun dfsFocused(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (node.isEditable && (node.isFocused || node.isAccessibilityFocused)) return node
            for (i in 0 until node.childCount) {
                val c = node.getChild(i) ?: continue
                dfsFocused(c)?.let { return it }
            }
            return null
        }
        fun dfsAnyEditable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (node.isEditable && node.isEnabled && node.isFocusable && node.isVisibleToUser) {
                return node
            }
            for (i in 0 until node.childCount) {
                val c = node.getChild(i) ?: continue
                dfsAnyEditable(c)?.let { return it }
            }
            return null
        }
        for (r in roots) {
            dfsFocused(r)?.let { return it }
        }
        for (r in roots) {
            dfsAnyEditable(r)?.let { return it }
        }
        return null
    }

    fun performDirectTypeNoClipboard(text: String): Boolean {
        if (text.isEmpty()) return false
        return try {
            val focused = findEditableFocusNode() ?: return false
            val isHint = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && focused.isShowingHintText
            val current = if (isHint) "" else (focused.text?.toString() ?: "")
            val selStart = focused.textSelectionStart
            val selEnd = focused.textSelectionEnd

            if (text == "__BACKSPACE__") {
                if (current.isEmpty()) return true
                val (newText, newCaret) = if (selStart >= 0 && selEnd >= selStart && selEnd <= current.length) {
                    if (selStart != selEnd) {
                        Pair(current.removeRange(selStart, selEnd), selStart)
                    } else if (selStart > 0) {
                        Pair(current.removeRange(selStart - 1, selStart), selStart - 1)
                    } else {
                        Pair(current, 0)
                    }
                } else {
                    Pair(current.dropLast(1), (current.length - 1).coerceAtLeast(0))
                }
                val ok = focused.performAction(
                    AccessibilityNodeInfo.ACTION_SET_TEXT,
                    Bundle().apply {
                        putCharSequence(
                            AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                            newText
                        )
                    }
                )
                if (ok) {
                    focused.performAction(
                        AccessibilityNodeInfo.ACTION_SET_SELECTION,
                        Bundle().apply {
                            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, newCaret)
                            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, newCaret)
                        }
                    )
                }
                return ok
            }

            val (updated, caretPos) = if (selStart >= 0 && selEnd >= selStart && selEnd <= current.length) {
                val next = current.substring(0, selStart) + text + current.substring(selEnd)
                Pair(next, selStart + text.length)
            } else {
                val next = current + text
                Pair(next, next.length)
            }

            val ok = focused.performAction(
                AccessibilityNodeInfo.ACTION_SET_TEXT,
                Bundle().apply {
                    putCharSequence(
                        AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                        updated
                    )
                }
            )
            if (ok) {
                focused.performAction(
                    AccessibilityNodeInfo.ACTION_SET_SELECTION,
                    Bundle().apply {
                        putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, caretPos)
                        putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, caretPos)
                    }
                )
            }
            ok
        } catch (_: Exception) {
            false
        }
    }

    private val qsExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    fun performQsTileToggleAsync(kind: String, onDone: (Boolean) -> Unit) {
        val mfgLow = (Build.MANUFACTURER ?: "").lowercase()
        val brandLow = (Build.BRAND ?: "").lowercase()
        val isColorOs = mfgLow.contains("realme") || mfgLow.contains("oppo") ||
            mfgLow.contains("oneplus") || brandLow.contains("realme") || brandLow.contains("oppo")
        val isOneUi = mfgLow.contains("samsung")
        val keywords = when (kind.lowercase()) {
            "wifi" -> if (isOneUi) listOf("wi-fi", "wifi") else listOf("wi-fi", "wifi", "internet", "wlan")
            "bluetooth" -> listOf("bluetooth")
            "hotspot" -> when {
                isColorOs -> listOf("personal hotspot", "hotspot", "mobile hotspot", "tethering")
                isOneUi -> listOf("mobile hotspot", "hotspot", "tethering")
                else -> listOf("hotspot", "personal hotspot", "mobile hotspot", "tethering")
            }
            else -> {
                uiHandler.post { onDone(false) }
                return
            }
        }
        qsExecutor.execute {
            val ok = try {
                val opened = performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)
                if (!opened) {
                    false
                } else {
                    Thread.sleep(480)
                    val sysRoots = mutableListOf<AccessibilityNodeInfo>()
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                        windows?.forEach { win ->
                            val r = win?.root ?: return@forEach
                            val pkg = r.packageName?.toString() ?: ""
                            if (pkg == "com.android.systemui") {
                                sysRoots.add(r)
                            }
                        }
                    }
                    if (sysRoots.isEmpty()) {
                        rootInActiveWindow?.let { r ->
                            if (r.packageName?.toString() == "com.android.systemui") {
                                sysRoots.add(r)
                            }
                        }
                    }
                    var target: AccessibilityNodeInfo? = null
                    for (r in sysRoots) {
                        target = findQsNode(r, keywords)
                        if (target != null) break
                    }
                    val clicked = if (target != null) {
                        target.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                    } else {
                        false
                    }
                    Thread.sleep(160)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
                    } else {
                        performGlobalAction(GLOBAL_ACTION_BACK)
                    }
                    clicked
                }
            } catch (_: Exception) {
                false
            }
            uiHandler.post { onDone(ok) }
        }
    }

    fun performQsTileToggle(kind: String): Boolean {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            performQsTileToggleAsync(kind) {}
            return true
        }
        val latch = java.util.concurrent.CountDownLatch(1)
        var result = false
        performQsTileToggleAsync(kind) { ok ->
            result = ok
            latch.countDown()
        }
        return try {
            latch.await(2500L, java.util.concurrent.TimeUnit.MILLISECONDS) && result
        } catch (_: Exception) {
            false
        }
    }

    private fun findQsNode(
        node: AccessibilityNodeInfo?,
        keywords: List<String>,
        depth: Int = 0
    ): AccessibilityNodeInfo? {
        if (node == null || depth > 10) return null
        val viewId = (node.viewIdResourceName ?: "").lowercase()
        if (viewId.contains("notification") ||
            viewId.contains("expandable_notification_row") ||
            viewId.contains("status_bar_latest_event_content")
        ) {
            return null
        }
        val text = (node.text?.toString() ?: "").lowercase()
        val desc = (node.contentDescription?.toString() ?: "").lowercase()
        val matches = keywords.any { kw -> text.contains(kw) || desc.contains(kw) }
        if (matches) {
            var cur: AccessibilityNodeInfo? = node
            var hops = 0
            while (cur != null && hops < 4) {
                if (cur.isClickable) return cur
                cur = cur.parent
                hops++
            }
        }
        for (i in 0 until node.childCount) {
            val hit = findQsNode(node.getChild(i), keywords, depth + 1)
            if (hit != null) return hit
        }
        return null
    }
}
