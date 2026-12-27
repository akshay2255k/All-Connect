package com.appu.allconnect.mobile_app

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.provider.Settings
import java.util.Locale

object OemSettingsRouter {

    fun manufacturer(): String = (Build.MANUFACTURER ?: "").trim().lowercase(Locale.US)

    fun getOemBackgroundGuide(): String {
        val m = manufacturer()
        val b = (Build.BRAND ?: "").trim().lowercase(Locale.US)
        return when {
            m.contains("realme") || m.contains("oppo") || b.contains("realme") || b.contains("oppo") ->
                "ColorOS: Enable Auto-Launch & Allow Background Activity in App Info → Battery usage"
            m.contains("oneplus") || b.contains("oneplus") ->
                "OxygenOS: Enable Allow Auto-Launch & Allow Background Activity in Battery optimization"
            m.contains("xiaomi") || m.contains("redmi") || m.contains("poco") || b.contains("xiaomi") ->
                "HyperOS/MIUI: Enable Autostart and set Battery Saver to No Restrictions"
            m.contains("samsung") ->
                "OneUI: Add All Connect to Never Sleeping Apps in Battery & Device Care"
            m.contains("vivo") || m.contains("iqoo") ->
                "Funtouch/OriginOS: Enable High Background Power Consumption & Autostart in iManager"
            else ->
                "Stock Android: Keep Battery Usage set to Unrestricted for 24/7 background sync"
        }
    }

    private fun tryStart(context: Context, intent: Intent): Boolean {
        return try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun tryComponents(context: Context, vararg pairs: Pair<String, String>): Boolean {
        for ((pkg, cls) in pairs) {
            val intent = Intent().apply {
                component = ComponentName(pkg, cls)
            }
            if (tryStart(context, intent)) return true
        }
        return false
    }

    fun openAppDetailsSettings(context: Context) {
        val pkg = context.packageName
        tryStart(
            context,
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$pkg")
            }
        )
    }

    fun openAutoStartSettings(context: Context) {
        val m = manufacturer()
        val opened = when {
            m.contains("xiaomi") || m.contains("redmi") || m.contains("poco") ->
                tryComponents(
                    context,
                    "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
                    "com.miui.securitycenter" to "com.miui.powercenter.PowerSettings"
                )
            m.contains("oppo") || m.contains("realme") || m.contains("oneplus") ->
                tryComponents(
                    context,
                    "com.oplus.battery" to "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity",
                    "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
                    "com.coloros.safecenter" to "com.coloros.safecenter.startupapp.StartupAppListActivity",
                    "com.oppo.safe" to "com.oppo.safe.permission.startup.StartupAppListActivity"
                )
            m.contains("vivo") || m.contains("iqoo") ->
                tryComponents(
                    context,
                    "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity",
                    "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
                    "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"
                )
            m.contains("samsung") ->
                tryComponents(
                    context,
                    "com.samsung.android.lool" to "com.samsung.android.sm.battery.ui.BatteryActivity",
                    "com.samsung.android.sm_cn" to "com.samsung.android.sm.battery.ui.BatteryActivity",
                    "com.samsung.android.sm" to "com.samsung.android.sm.ui.battery.BatteryActivity"
                )
            else -> false
        }
        if (!opened) {
            openBatteryUnrestrictedSettings(context)
        }
    }

    fun openBatteryUnrestrictedSettings(context: Context, preferPrompt: Boolean = false) {
        val pkg = context.packageName
        if (preferPrompt && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!pm.isIgnoringBatteryOptimizations(pkg)) {
                if (tryStart(
                        context,
                        Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                            data = Uri.parse("package:$pkg")
                        }
                    )
                ) {
                    return
                }
            }
        }

        val m = manufacturer()
        if (m.contains("samsung")) {
            if (tryComponents(
                    context,
                    "com.samsung.android.lool" to "com.samsung.android.sm.battery.ui.BatteryActivity",
                    "com.samsung.android.sm" to "com.samsung.android.sm.ui.battery.BatteryActivity"
                )
            ) {
                return
            }
        } else if (m.contains("xiaomi") || m.contains("redmi") || m.contains("poco")) {
            if (tryComponents(
                    context,
                    "com.miui.powerkeeper" to "com.miui.powerkeeper.ui.HiddenAppsConfigActivity"
                )
            ) {
                return
            }
        } else if (m.contains("oneplus") || m.contains("oppo") || m.contains("realme")) {
            if (tryComponents(
                    context,
                    "com.oplus.battery" to "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity",
                    "com.coloros.oppoguardelf" to "com.coloros.powermanager.fuelgaue.PowerUsageModelActivity"
                )
            ) {
                return
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (tryStart(context, Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))) {
                return
            }
        }
        openAppDetailsSettings(context)
    }

    fun openNotificationSettings(context: Context) {
        val pkg = context.packageName
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (tryStart(
                    context,
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    }
                )
            ) {
                return
            }
        }
        openAppDetailsSettings(context)
    }

    fun openNotificationListenerSettings(context: Context) {
        if (!tryStart(context, Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))) {
            openAppDetailsSettings(context)
        }
    }

    fun openOverlaySettings(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (tryStart(
                    context,
                    Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION).apply {
                        data = Uri.parse("package:${context.packageName}")
                    }
                )
            ) {
                return
            }
        }
        openAppDetailsSettings(context)
    }

    fun openAccessibilitySettings(context: Context) {
        if (!tryStart(context, Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))) {
            openAppDetailsSettings(context)
        }
    }

    fun openBluetoothSettings(context: Context) {
        if (!tryStart(context, Intent(Settings.ACTION_BLUETOOTH_SETTINGS))) {
            openAppDetailsSettings(context)
        }
    }

    fun openInstallUnknownAppsSettings(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (tryStart(
                    context,
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                        data = Uri.parse("package:${context.packageName}")
                    }
                )
            ) {
                return
            }
        }
        openAppDetailsSettings(context)
    }

    fun openDndSettings(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (tryStart(context, Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))) {
                return
            }
        }
        openAppDetailsSettings(context)
    }

    fun openAllFilesAccessSettings(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            if (tryStart(
                    context,
                    Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                        data = Uri.parse("package:${context.packageName}")
                    }
                )
            ) {
                return
            }
            if (tryStart(context, Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))) {
                return
            }
        }
        openAppDetailsSettings(context)
    }

    fun openExternalUrl(context: Context, url: String): Boolean {
        val clean = url.trim()
        if (clean.isEmpty()) return false
        return tryStart(context, Intent(Intent.ACTION_VIEW, Uri.parse(clean)))
    }
}
