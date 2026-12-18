package com.appu.allconnect.mobile_app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Mandatory security gate before opening any phone camera from PC.
 * Posts an urgent notification with explicit reason + Allow / Reject buttons.
 */
object CameraRequestNotifier {

    const val CHANNEL_ID = "all_connect_camera_security_v1"
    const val NOTIF_ID_VCAM = 4410
    const val NOTIF_ID_SCAN = 4411
    const val NOTIF_ID_SCREEN_CAST = 4412
    const val NOTIF_ID_SMS_PERM = 4413

    @Volatile
    private var lastSmsPromptAtMs: Long = 0L

    const val ACTION_VCAM_ALLOW = "com.appu.allconnect.ACTION_VCAM_ALLOW"
    const val ACTION_VCAM_REJECT = "com.appu.allconnect.ACTION_VCAM_REJECT"
    const val ACTION_DOC_REJECT = "com.appu.allconnect.ACTION_DOC_REJECT"

    @Volatile
    var pendingVcamApproval: Boolean = false

    @Volatile
    var lastScanPcName: String = "Windows PC"

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val existing = nm.getNotificationChannel(CHANNEL_ID)
            if (existing == null || existing.importance < NotificationManager.IMPORTANCE_HIGH) {
                val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "Camera Access Security Alerts",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Asks for Allow or Reject before opening phone camera from PC"
                    enableVibration(true)
                    setSound(soundUri, attrs)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    setShowBadge(true)
                }
                nm.createNotificationChannel(channel)
            }
        }
    }

    fun showWebcamApproval(
        context: Context,
        lens: String,
        torch: Boolean,
        pcName: String,
        reason: String
    ) {
        val appCtx = context.applicationContext
        ensureChannel(appCtx)
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val alreadyPending = pendingVcamApproval
        pendingVcamApproval = true

        val lensLabel = if (lens == "front") "Front Camera" else "Back Camera"
        val cleanPc = pcName.ifBlank { "Windows PC" }
        val cleanReason = reason.ifBlank { "Windows Virtual Camera (Camera / Meet / Zoom)" }
        val summary = "$cleanPc wants to turn on your $lensLabel for $cleanReason."
        val detail = "$summary\n\nTap Allow to stream live video to PC, or Reject to block camera access."

        val hasCamPerm = ContextCompat.checkSelfPermission(
            appCtx,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED

        val allowPi: PendingIntent = if (hasCamPerm) {
            val svcIntent = Intent(appCtx, PhoneCameraService::class.java).apply {
                action = PhoneCameraService.ACTION_START
                putExtra(PhoneCameraService.EXTRA_LENS, lens)
                putExtra(PhoneCameraService.EXTRA_TORCH, torch)
                putExtra(PhoneCameraService.EXTRA_FROM_APPROVAL, true)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(
                    appCtx,
                    44101,
                    svcIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            } else {
                PendingIntent.getService(
                    appCtx,
                    44101,
                    svcIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            }
        } else {
            val uiIntent = Intent(appCtx, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            PendingIntent.getActivity(
                appCtx,
                44101,
                uiIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        val rejectIntent = Intent(appCtx, CameraApprovalReceiver::class.java).apply {
            action = ACTION_VCAM_REJECT
        }
        val rejectPi = PendingIntent.getBroadcast(
            appCtx,
            44102,
            rejectIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notif = NotificationCompat.Builder(appCtx, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Allow Camera for PC Webcam?")
            .setContentText(summary)
            .setStyle(NotificationCompat.BigTextStyle().bigText(detail))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setDefaults(Notification.DEFAULT_ALL)
            .setOnlyAlertOnce(alreadyPending)
            .setAutoCancel(false)
            .addAction(0, "Allow", allowPi)
            .addAction(0, "Reject", rejectPi)
            .setDeleteIntent(rejectPi)
            .build()

        nm.notify(NOTIF_ID_VCAM, notif)
    }

    fun showScanApproval(
        context: Context,
        mode: String,
        pcName: String,
        reason: String
    ) {
        val appCtx = context.applicationContext
        ensureChannel(appCtx)
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val cleanPc = pcName.ifBlank { "Windows PC" }
        lastScanPcName = cleanPc
        val cleanReason = reason.ifBlank { "Quick Scan / Snap (Ctrl+Alt+C)" }
        val modeLabel = when (mode) {
            "scan_pdf" -> "Document Scan (PDF)"
            "snap_photo" -> "Snap Photo"
            "ocr_camera" -> "Photo OCR Scan"
            else -> "Document Scan (Image)"
        }
        val summary = "$cleanPc requested $modeLabel ($cleanReason)."
        val detail = "$cleanPc wants to open your Phone Camera for $modeLabel ($cleanReason) and send the capture straight to your laptop.\n\nTap Allow to open camera now, or Reject to block."

        val docIntent = Intent(appCtx, DocCaptureActivity::class.java).apply {
            putExtra(DocCaptureActivity.EXTRA_MODE, mode)
            putExtra(DocCaptureActivity.EXTRA_FROM_REMOTE, true)
            putExtra(DocCaptureActivity.EXTRA_CANCEL_NOTIF_ID, NOTIF_ID_SCAN)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val allowPi = PendingIntent.getActivity(
            appCtx,
            44111,
            docIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val rejectIntent = Intent(appCtx, CameraApprovalReceiver::class.java).apply {
            action = ACTION_DOC_REJECT
        }
        val rejectPi = PendingIntent.getBroadcast(
            appCtx,
            44112,
            rejectIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notif = NotificationCompat.Builder(appCtx, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Allow Camera for Scan / Snap?")
            .setContentText(summary)
            .setStyle(NotificationCompat.BigTextStyle().bigText(detail))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setDefaults(Notification.DEFAULT_ALL)
            .setAutoCancel(false)
            .addAction(0, "Allow", allowPi)
            .addAction(0, "Reject", rejectPi)
            .setDeleteIntent(rejectPi)
            .build()

        nm.notify(NOTIF_ID_SCAN, notif)
    }

    fun showScreenCastApproval(context: Context, pcName: String) {
        val appCtx = context.applicationContext
        ensureChannel(appCtx)
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val cleanPc = pcName.ifBlank { "Windows PC" }
        val openIntent = Intent(appCtx, MainActivity::class.java).apply {
            putExtra("request_screen_cast", true)
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        }
        val tapPi = PendingIntent.getActivity(
            appCtx,
            44121,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val summary = "$cleanPc requested live Phone Screen mirroring. Tap to Allow."
        val builder = NotificationCompat.Builder(appCtx, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("PC requested Phone Screen — Tap to Allow")
            .setContentText(summary)
            .setStyle(NotificationCompat.BigTextStyle().bigText(summary))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setDefaults(Notification.DEFAULT_ALL)
            .setAutoCancel(true)
            .setContentIntent(tapPi)
            .addAction(0, "Allow Screen Mirror", tapPi)

        try {
            builder.setFullScreenIntent(tapPi, true)
        } catch (_: Exception) {
        }

        nm.notify(NOTIF_ID_SCREEN_CAST, builder.build())
    }

    fun cancelScreenCastApproval(context: Context) {
        val nm = context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_SCREEN_CAST)
    }

    fun showSmsPermissionPrompt(context: Context, pcName: String = "Windows PC") {
        val now = System.currentTimeMillis()
        if (now - lastSmsPromptAtMs < 45_000L) return
        lastSmsPromptAtMs = now
        val appCtx = context.applicationContext
        ensureChannel(appCtx)
        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val openIntent = Intent(appCtx, MainActivity::class.java).apply {
            putExtra("request_sms_permission", true)
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        }
        val tapPi = PendingIntent.getActivity(
            appCtx,
            44131,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val cleanPc = pcName.ifBlank { "Windows PC" }
        val summary = "$cleanPc tried to sync SMS messages. Tap to grant SMS permission."
        val notif = NotificationCompat.Builder(appCtx, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("SMS Permission Required")
            .setContentText(summary)
            .setStyle(NotificationCompat.BigTextStyle().bigText(summary))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(tapPi)
            .addAction(0, "Grant SMS Access", tapPi)
            .build()
        nm.notify(NOTIF_ID_SMS_PERM, notif)
    }

    fun cancelSmsPermissionPrompt(context: Context) {
        val nm = context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_SMS_PERM)
    }

    fun cancelWebcamApproval(context: Context) {
        pendingVcamApproval = false
        val nm = context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_VCAM)
    }

    fun cancelScanApproval(context: Context) {
        val nm = context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_SCAN)
    }
}
