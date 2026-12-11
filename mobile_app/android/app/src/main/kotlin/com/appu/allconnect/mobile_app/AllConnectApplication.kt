package com.appu.allconnect.mobile_app

import android.app.Application
import android.content.Intent
import androidx.core.content.ContextCompat

class AllConnectApplication : Application() {
    override fun onCreate() {
        super.onCreate()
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
