package com.appu.allconnect.mobile_app

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager

class ClipboardReaderActivity : Activity() {
    private var handled = false
    private val handler = Handler(Looper.getMainLooper())
    private val timeoutRunnable = Runnable { finishSilently() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }

        window.apply {
            setLayout(1, 1)
            setGravity(Gravity.TOP or Gravity.START)
            setDimAmount(0f)
            addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL)
        }

        handler.postDelayed(timeoutRunnable, 1000L)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !handled) {
            handled = true
            handler.removeCallbacks(timeoutRunnable)
            handler.postDelayed({
                if (readAndDeliver()) {
                    finishSilently()
                } else {
                    handler.postDelayed({
                        readAndDeliver()
                        finishSilently()
                    }, 180L)
                }
            }, 80L)
        }
    }

    private fun readAndDeliver(): Boolean {
        return try {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val clip = cm.primaryClip
            if (clip != null && clip.itemCount > 0) {
                val text = clip.getItemAt(0).coerceToText(this)?.toString() ?: ""
                if (text.isNotEmpty()) {
                    KeepAliveService.deliverCapturedClipboard(text)
                    return true
                }
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun finishSilently() {
        if (!isFinishing) {
            finish()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
            } else {
                @Suppress("DEPRECATION")
                overridePendingTransition(0, 0)
            }
        }
    }

    override fun onDestroy() {
        handler.removeCallbacks(timeoutRunnable)
        super.onDestroy()
    }
}