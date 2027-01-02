package com.appu.allconnect.mobile_app

import android.content.Context

object AppPowerState {
    private const val PREFS_NAME = "all_connect_master_power"
    private const val KEY_ENABLED = "master_enabled"
    private const val KEY_GAME_MODE_SUSPENDED = "game_mode_suspended"

    val BG_PREF_KEYS = listOf(
        "bg_wallpaper_sync",
        "bg_persistent_notif",
        "bg_battery_unrestricted",
        "bg_overlay_copy",
        "bg_auto_copy",
        "bg_remote_touch",
        "bg_notif_otp",
        "bg_dnd_control",
        "bg_upi_auto_pause",
        PhoneAdaptiveAiEngine.OPT_GAME_MODE,
        PhoneAdaptiveAiEngine.OPT_BATTERY_OFF_15,
        PhoneAdaptiveAiEngine.OPT_THERMAL_GUARD,
        PhoneAdaptiveAiEngine.OPT_HEAVY_TASK,
        PhoneAdaptiveAiEngine.OPT_POCKET_SAVER,
        PhoneAdaptiveAiEngine.OPT_DATA_SAVER_4G,
        PhoneAdaptiveAiEngine.OPT_SMART_CHARGING_SYNC,
        PhoneAdaptiveAiEngine.OPT_CALL_CAMERA_SHIELD,
        PhoneAdaptiveAiEngine.OPT_OVERNIGHT_SLEEP
    )

    fun isEnabled(context: Context): Boolean {
        return try {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            prefs.getBoolean(KEY_ENABLED, true)
        } catch (_: Exception) {
            true
        }
    }

    fun isGameModeSuspended(context: Context): Boolean {
        return try {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            prefs.getBoolean(KEY_GAME_MODE_SUSPENDED, false)
        } catch (_: Exception) {
            false
        }
    }

    fun setGameModeSuspended(context: Context, suspended: Boolean) {
        try {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            prefs.edit().putBoolean(KEY_GAME_MODE_SUSPENDED, suspended).commit()
        } catch (_: Exception) {
        }
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        try {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            prefs.edit().putBoolean(KEY_ENABLED, enabled).commit()
        } catch (_: Exception) {
        }
    }

    fun isBgPrefEnabled(context: Context, key: String): Boolean {
        return try {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            prefs.getBoolean(key, true)
        } catch (_: Exception) {
            true
        }
    }

    fun setBgPrefEnabled(context: Context, key: String, enabled: Boolean) {
        try {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE
            )
            prefs.edit().putBoolean(key, enabled).commit()
        } catch (_: Exception) {
        }
    }

    fun getAllBgPrefs(context: Context): Map<String, Boolean> {
        val result = HashMap<String, Boolean>()
        for (k in BG_PREF_KEYS) {
            result[k] = isBgPrefEnabled(context, k)
        }
        return result
    }
}
