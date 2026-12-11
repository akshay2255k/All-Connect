package com.appu.allconnect.mobile_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_LOCKED_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == "android.intent.action.QUICKBOOT_POWERON"
        ) {
            val appCtx = context.applicationContext
            if (!AppPowerState.isEnabled(appCtx)) {
                return
            }
            NativeBridge.getOrCreateEngine(appCtx)
            val svcIntent = Intent(appCtx, KeepAliveService::class.java).apply {
                this.action = KeepAliveService.ACTION_START
                putExtra(KeepAliveService.EXTRA_STATUS, "Background sync active")
            }
            try {
                ContextCompat.startForegroundService(appCtx, svcIntent)
            } catch (_: Exception) {
            }
        }
    }
}
