package com.appu.allconnect.mobile_app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import androidx.core.content.ContextCompat

/**
 * Invisible, zero-animation helper Activity that requests Android MediaProjection
 * permission WITHOUT bringing MainActivity (All Connect UI) over the user's current app.
 * Finishes immediately inside onActivityResult and delivers the grant straight to ScreenCastService.
 */
class ScreenPermissionHelperActivity : Activity() {

    companion object {
        private const val REQ_SCREEN_CAST = 4401

        fun createLaunchIntent(context: Context): Intent {
            return Intent(context.applicationContext, ScreenPermissionHelperActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_NO_ANIMATION or
                        Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                )
            }
        }
    }

    private var launched = false

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        overridePendingTransition(0, 0)
        if (!AppPowerState.isEnabled(applicationContext)) {
            finishSilently()
            return
        }
        if (savedInstanceState != null && savedInstanceState.getBoolean("launched", false)) {
            return
        }
        launched = true
        try {
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val captureIntent = mpm.createScreenCaptureIntent()
            startActivityForResult(captureIntent, REQ_SCREEN_CAST)
            overridePendingTransition(0, 0)
        } catch (e: Exception) {
            CameraRequestNotifier.cancelScreenCastApproval(applicationContext)
            NativeBridge.methodChannel?.invokeMethod(
                "onScreenCastStatus",
                mapOf(
                    "active" to false,
                    "w" to 0,
                    "h" to 0,
                    "message" to "Screen capture permission failed: ${e.message}"
                )
            )
            finishSilently()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("launched", launched)
        super.onSaveInstanceState(outState)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_SCREEN_CAST) {
            CameraRequestNotifier.cancelScreenCastApproval(applicationContext)
            NativeBridge.clearPendingScreenCast()
            if (resultCode == RESULT_OK && data != null) {
                val svcIntent = Intent(applicationContext, ScreenCastService::class.java).apply {
                    action = ScreenCastService.ACTION_START
                    putExtra(ScreenCastService.EXTRA_RESULT_CODE, resultCode)
                    putExtra(ScreenCastService.EXTRA_RESULT_DATA, data)
                }
                try {
                    ContextCompat.startForegroundService(applicationContext, svcIntent)
                } catch (_: Exception) {
                    try {
                        startService(svcIntent)
                    } catch (_: Exception) {
                    }
                }
            } else {
                NativeBridge.methodChannel?.invokeMethod(
                    "onScreenCastStatus",
                    mapOf(
                        "active" to false,
                        "w" to 0,
                        "h" to 0,
                        "message" to "Screen mirror permission denied"
                    )
                )
            }
            finishSilently()
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
        finishSilently()
    }

    @Suppress("DEPRECATION")
    private fun finishSilently() {
        finish()
        overridePendingTransition(0, 0)
    }
}
