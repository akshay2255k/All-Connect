package com.appu.allconnect.mobile_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Handles user Allow / Reject taps from mandatory camera security notifications.
 */
class CameraApprovalReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val appCtx = context.applicationContext
        when (intent?.action) {
            CameraRequestNotifier.ACTION_VCAM_REJECT -> {
                CameraRequestNotifier.cancelWebcamApproval(appCtx)
                try {
                    appCtx.stopService(Intent(appCtx, PhoneCameraService::class.java))
                } catch (_: Exception) {
                }
                NativeBridge.notifyCameraRequestRejected(
                    kind = "vcam",
                    reason = "User rejected opening camera for PC Webcam"
                )
            }

            CameraRequestNotifier.ACTION_DOC_REJECT -> {
                CameraRequestNotifier.cancelScanApproval(appCtx)
                NativeBridge.notifyCameraRequestRejected(
                    kind = "doc_scan",
                    reason = "User rejected opening camera for Quick Scan / Snap"
                )
            }
        }
    }
}
