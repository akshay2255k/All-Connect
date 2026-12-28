package com.appu.allconnect.mobile_app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat

/**
 * Invisible, zero-animation helper Activity that requests Android MediaProjection
 * permission WITHOUT bringing MainActivity (All Connect UI) over the user's current app.
 * Note: MUST NOT use android:noHistory="true" in AndroidManifest or Android destroys
 * this Activity before onActivityResult() delivers the MediaProjection grant!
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
    private val mainHandler = Handler(Looper.getMainLooper())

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
        CameraRequestNotifier.cancelScreenCastApproval(applicationContext)
        NativeBridge.clearPendingScreenCast()
        try {
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val captureIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                mpm.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else {
                mpm.createScreenCaptureIntent()
            }
            startActivityForResult(captureIntent, REQ_SCREEN_CAST)
            overridePendingTransition(0, 0)
        } catch (e: Exception) {
            CameraRequestNotifier.cancelScreenCastApproval(applicationContext)
            NativeBridge.clearPendingScreenCast()
            NativeBridge.invokeChannelSafe(
                applicationContext,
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
            var startedService = false
            if (resultCode == RESULT_OK && data != null) {
                val svcIntent = Intent(applicationContext, ScreenCastService::class.java).apply {
                    action = ScreenCastService.ACTION_START
                    putExtra(ScreenCastService.EXTRA_RESULT_CODE, resultCode)
                    putExtra(ScreenCastService.EXTRA_RESULT_DATA, data)
                }
                try {
                    ContextCompat.startForegroundService(applicationContext, svcIntent)
                    startedService = true
                } catch (e: Exception) {
                    NativeBridge.invokeChannelSafe(
                        applicationContext,
                        "onScreenCastStatus",
                        mapOf(
                            "active" to false,
                            "w" to 0,
                            "h" to 0,
                            "message" to "Screen mirror service start failed: ${e.message}"
                        )
                    )
                }
            } else {
                NativeBridge.invokeChannelSafe(
                    applicationContext,
                    "onScreenCastStatus",
                    mapOf(
                        "active" to false,
                        "w" to 0,
                        "h" to 0,
                        "message" to "Screen mirror permission denied"
                    )
                )
            }
            if (startedService) {
                // Delay finish so Android 14/15/16 keeps the FGS launch token alive until
                // ScreenCastService.onStartCommand() completes startForeground(MEDIA_PROJECTION).
                mainHandler.postDelayed({
                    if (!isFinishing && !isDestroyed) {
                        finishSilently()
                    }
                }, 350L)
            } else {
                finishSilently()
            }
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
