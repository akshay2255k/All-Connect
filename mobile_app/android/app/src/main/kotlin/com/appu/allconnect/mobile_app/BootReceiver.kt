package com.appu.allconnect.mobile_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.UserManager
import androidx.core.content.ContextCompat

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_LOCKED_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == "android.intent.action.QUICKBOOT_POWERON" ||
            action == KeepAliveService.ACTION_KEEP_ALIVE_RESTART
        ) {
            val appCtx = context.applicationContext
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val um = appCtx.getSystemService(Context.USER_SERVICE) as? UserManager
                if (um != null && !um.isUserUnlocked) {
                    return
                }
            }
            if (action == Intent.ACTION_BOOT_COMPLETED ||
                action == Intent.ACTION_LOCKED_BOOT_COMPLETED ||
                action == Intent.ACTION_MY_PACKAGE_REPLACED ||
                action == "android.intent.action.QUICKBOOT_POWERON"
            ) {
                // Never stay locked out after reboot/upgrade mid-game
                AppPowerState.setGameModeSuspended(appCtx, false)
            }
            if (!AppPowerState.isEnabled(appCtx) || AppPowerState.isGameModeSuspended(appCtx)) {
                return
            }
            NativeBridge.getOrCreateEngine(appCtx)
            val svcIntent = Intent(appCtx, KeepAliveService::class.java).apply {
                this.action = KeepAliveService.ACTION_START
                if (KeepAliveService.currentInstance() == null) {
                    putExtra(KeepAliveService.EXTRA_STATUS, "Background sync active")
                }
            }
            try {
                ContextCompat.startForegroundService(appCtx, svcIntent)
            } catch (_: Exception) {
            }
        }
    }
}
