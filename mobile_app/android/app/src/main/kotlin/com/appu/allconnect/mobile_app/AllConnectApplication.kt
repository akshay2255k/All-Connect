package com.appu.allconnect.mobile_app

import android.app.Application
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.UserManager
import androidx.core.content.ContextCompat

class AllConnectApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val um = getSystemService(Context.USER_SERVICE) as? UserManager
            if (um != null && !um.isUserUnlocked) {
                return
            }
        }
        // Clear any stale game-mode suspend flag on cold launch so a mid-game reboot never locks out the user
        AppPowerState.setGameModeSuspended(this, false)
        NativeBridge.getOrCreateEngine(this)
        if (AppPowerState.isEnabled(this)) {
            val intent = Intent(this, KeepAliveService::class.java).apply {
                action = KeepAliveService.ACTION_START
                putExtra(KeepAliveService.EXTRA_STATUS, "Background sync active")
            }
            try {
                ContextCompat.startForegroundService(this, intent)
            } catch (_: Exception) {
            }
        }
    }
}
