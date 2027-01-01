package com.appu.allconnect.mobile_app

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorManager
import java.io.FileInputStream
import java.util.concurrent.atomic.AtomicBoolean
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.provider.Settings
import android.telephony.CellInfoNr
import android.telephony.SmsManager
import android.telephony.TelephonyManager
import androidx.biometric.BiometricManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

object NativeBridge {

    const val ENGINE_ID = "all_connect_engine"
    private const val CHANNEL = "all_connect/native"
    const val REQ_NOTIF = 2001
    const val REQ_PICK_FILES = 2002
    const val REQ_COMPANION_PERMS = 2003
    const val REQ_SCREEN_CAST = 2004
    const val REQ_CAMERA_PERM = 2005

    @Volatile
    private var engineRef: FlutterEngine? = null
    private val engineDestroyed = AtomicBoolean(false)

    @Volatile
    var methodChannel: MethodChannel? = null
        private set

    private var activityRef: WeakReference<MainActivity>? = null
    private val bgExecutor = Executors.newSingleThreadExecutor()
    private val ioExecutor = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var pendingDocMode: String? = null

    @Volatile
    private var pendingScreenCastOnAttach: Boolean = false

    @Volatile
    private var dynamicTorchOn: Boolean = false

    @Volatile
    var isActivityForeground: Boolean = false
        private set

    fun clearPendingScreenCast() {
        pendingScreenCastOnAttach = false
    }

    fun setActivityForeground(activity: MainActivity, foreground: Boolean) {
        if (foreground) {
            activityRef = WeakReference(activity)
            isActivityForeground = true
            if (pendingScreenCastOnAttach) {
                pendingScreenCastOnAttach = false
                CameraRequestNotifier.cancelScreenCastApproval(activity)
                mainHandler.post { launchScreenPermissionHelper(activity.applicationContext) }
            }
        } else if (activityRef?.get() === activity) {
            isActivityForeground = false
        }
    }

    fun requestScreenCastConsentFromIntent(activity: MainActivity) {
        pendingScreenCastOnAttach = false
        CameraRequestNotifier.cancelScreenCastApproval(activity)
        mainHandler.post { launchScreenPermissionHelper(activity.applicationContext) }
    }

    fun launchScreenPermissionHelper(context: Context): Boolean {
        return try {
            context.applicationContext.startActivity(
                ScreenPermissionHelperActivity.createLaunchIntent(context.applicationContext)
            )
            true
        } catch (e: Exception) {
            methodChannel?.invokeMethod(
                "onScreenCastStatus",
                mapOf(
                    "active" to false,
                    "w" to 0,
                    "h" to 0,
                    "message" to "Open All Connect on phone to allow screen cast: ${e.message}"
                )
            )
            false
        }
    }

    private fun isEngineAlive(engine: FlutterEngine?): Boolean {
        if (engine == null || engineDestroyed.get()) return false
        return try {
            engine.dartExecutor.isExecutingDart
        } catch (_: Exception) {
            false
        }
    }

    fun invokeChannelSafe(context: Context, method: String, arguments: Any?) {
        val appCtx = context.applicationContext
        if (!isEngineAlive(engineRef) || methodChannel == null) {
            getOrCreateEngine(appCtx)
        }
        mainHandler.post {
            try {
                if (!isEngineAlive(engineRef) || methodChannel == null) {
                    getOrCreateEngine(appCtx)
                }
                methodChannel?.invokeMethod(method, arguments)
            } catch (_: Exception) {
                try {
                    engineDestroyed.set(true)
                    getOrCreateEngine(appCtx)
                    methodChannel?.invokeMethod(method, arguments)
                } catch (_: Exception) {
                }
            }
        }
    }

    fun getOrCreateEngine(context: Context): FlutterEngine {
        val existingFast = FlutterEngineCache.getInstance().get(ENGINE_ID)
        if (existingFast != null && isEngineAlive(existingFast)) {
            engineRef = existingFast
            return existingFast
        }
        synchronized(this) {
            val existing = FlutterEngineCache.getInstance().get(ENGINE_ID)
            if (existing != null && isEngineAlive(existing)) {
                engineRef = existing
                return existing
            }
            if (existing != null) {
                try {
                    FlutterEngineCache.getInstance().remove(ENGINE_ID)
                } catch (_: Exception) {
                }
                if (methodChannel != null) methodChannel = null
                engineRef = null
                try {
                    existing.destroy()
                } catch (_: Exception) {
                }
            }
            engineDestroyed.set(false)
            val appCtx = context.applicationContext
            val loader = FlutterInjector.instance().flutterLoader()
            if (!loader.initialized()) {
                loader.startInitialization(appCtx)
                loader.ensureInitializationComplete(appCtx, null)
            }
            val engine = FlutterEngine(appCtx)
            engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() {}
                override fun onEngineWillDestroy() {
                    engineDestroyed.set(true)
                    if (engineRef === engine) {
                        engineRef = null
                        methodChannel = null
                    }
                    try {
                        if (FlutterEngineCache.getInstance().get(ENGINE_ID) === engine) {
                            FlutterEngineCache.getInstance().remove(ENGINE_ID)
                        }
                    } catch (_: Exception) {
                    }
                }
            })
            wireEngine(appCtx, engine)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault()
            )
            FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
            engineRef = engine
            return engine
        }
    }

    fun attachActivity(activity: MainActivity) {
        activityRef = WeakReference(activity)
        if (pendingScreenCastOnAttach && isActivityForeground) {
            pendingScreenCastOnAttach = false
            CameraRequestNotifier.cancelScreenCastApproval(activity)
            mainHandler.post { requestScreenCastFromActivity(activity) }
        }
    }

    fun detachActivity(activity: MainActivity) {
        if (activityRef?.get() === activity) {
            isActivityForeground = false
            activityRef = null
        }
    }

    private fun currentActivity(): MainActivity? = activityRef?.get()

    fun activeActivity(): MainActivity? = currentActivity()

    fun triggerBackgroundReconnect(context: Context) {
        val appCtx = context.applicationContext
        if (!AppPowerState.isEnabled(appCtx)) return
        if (!isEngineAlive(engineRef) || methodChannel == null) {
            getOrCreateEngine(appCtx)
        }
        invokeChannelSafe(appCtx, "onBackgroundReconnectTick", null)
    }

    fun notifyBluetoothStateChanged(context: Context) {
        val appCtx = context.applicationContext
        val connected = PhoneCompanionController.isBluetoothHfpConnected(appCtx) ||
            PhoneCompanionController.isPairedPcBluetoothNearby(appCtx)
        val bonded = PhoneCompanionController.isPcBluetoothBonded(appCtx)
        val (phoneBtMac, phoneBtName) = PhoneCompanionController.getPhoneBluetoothInfo(appCtx)
        val (pcBtMac, _) = PhoneCompanionController.getSavedPcBluetoothInfo(appCtx)
        mainHandler.post {
            methodChannel?.invokeMethod(
                "onBluetoothStateChanged",
                mapOf(
                    "connected" to connected,
                    "bonded" to bonded,
                    "pc_bt_mac" to pcBtMac,
                    "phone_bt_mac" to phoneBtMac,
                    "phone_bt_name" to phoneBtName
                )
            )
        }
    }

    fun notifyCameraRequestRejected(kind: String, reason: String) {
        mainHandler.post {
            methodChannel?.invokeMethod(
                "onCameraRequestRejected",
                mapOf("kind" to kind, "reason" to reason)
            )
        }
    }

    fun dispatchDocCaptureResult(payload: Map<String, Any?>) {
        mainHandler.post {
            methodChannel?.invokeMethod("onDocCaptureResult", payload)
        }
    }

    private fun buildDeviceCapabilities(appCtx: Context): Map<String, Any> {
        val pkg = appCtx.packageName
        val sdk = Build.VERSION.SDK_INT

        val remoteEnabled = ScreenControlAccessibilityService.isEnabled(appCtx)
        val remoteBound = ScreenControlAccessibilityService.instance != null
        val remoteState = when {
            remoteBound -> "active"
            remoteEnabled -> "not_working"
            else -> "disabled"
        }

        val autoCopyEnabled = isAccessibilityServiceEnabled(appCtx)
        val autoCopyBound = ClipboardAccessibilityService.instance != null
        val autoCopyState = when {
            autoCopyBound -> "active"
            autoCopyEnabled -> "not_working"
            else -> "disabled"
        }

        val smsReadOk = ContextCompat.checkSelfPermission(
            appCtx, Manifest.permission.READ_SMS
        ) == PackageManager.PERMISSION_GRANTED
        val smsSendOk = ContextCompat.checkSelfPermission(
            appCtx, Manifest.permission.SEND_SMS
        ) == PackageManager.PERMISSION_GRANTED

        val hasTelephony = try {
            val tm = appCtx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            appCtx.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY) ||
                (tm?.phoneType ?: TelephonyManager.PHONE_TYPE_NONE) != TelephonyManager.PHONE_TYPE_NONE
        } catch (_: Exception) {
            false
        }
        val mmsSupported = try {
            val hasSmsMgr = if (sdk >= Build.VERSION_CODES.S) {
                appCtx.getSystemService(SmsManager::class.java) != null
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault() != null
            }
            hasTelephony && hasSmsMgr
        } catch (_: Exception) {
            false
        }
        val has5gRadio = try {
            if (!hasTelephony || sdk < Build.VERSION_CODES.Q) {
                false
            } else {
                val prefs = appCtx.getSharedPreferences("all_connect_caps", Context.MODE_PRIVATE)
                var detected = prefs.getBoolean("has_5g_radio_seen", false) ||
                    PhoneAdaptiveAiEngine.networkGen == "5g"
                if (!detected) {
                    val tm = appCtx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                    val readPhoneOk = ContextCompat.checkSelfPermission(
                        appCtx, Manifest.permission.READ_PHONE_STATE
                    ) == PackageManager.PERMISSION_GRANTED
                    if (tm != null && readPhoneOk) {
                        if (tm.dataNetworkType == TelephonyManager.NETWORK_TYPE_NR) {
                            detected = true
                        }
                        if (!detected && ContextCompat.checkSelfPermission(
                                appCtx, Manifest.permission.ACCESS_FINE_LOCATION
                            ) == PackageManager.PERMISSION_GRANTED
                        ) {
                            detected = tm.allCellInfo?.any { it is CellInfoNr } == true
                        }
                    }
                }
                if (detected) {
                    prefs.edit().putBoolean("has_5g_radio_seen", true).apply()
                }
                detected
            }
        } catch (_: Exception) {
            false
        }
        val hasCamera = try {
            appCtx.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
        } catch (_: Exception) {
            true
        }
        val hasFlash = try {
            appCtx.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_FLASH)
        } catch (_: Exception) {
            false
        }
        val hasBiometrics = try {
            val bm = BiometricManager.from(appCtx)
            val res = bm.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK
            )
            res != BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE &&
                res != BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE
        } catch (_: Exception) {
            false
        }
        val isTablet = try {
            appCtx.resources.configuration.smallestScreenWidthDp >= 600
        } catch (_: Exception) {
            false
        }

        val mediaImagesGranted = if (sdk >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                appCtx, Manifest.permission.READ_MEDIA_IMAGES
            ) == PackageManager.PERMISSION_GRANTED || hasAllFilesAccess()
        } else {
            ContextCompat.checkSelfPermission(
                appCtx, Manifest.permission.READ_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED || hasAllFilesAccess()
        }

        val btAdapter = try {
            (appCtx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
        } catch (_: Exception) {
            null
        }
        val btSupported = btAdapter != null &&
            appCtx.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH)
        val btEnabled = try {
            btAdapter?.isEnabled == true
        } catch (_: Exception) {
            false
        }
        val btConnectGranted = if (sdk >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                appCtx, Manifest.permission.BLUETOOTH_CONNECT
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }

        val mfg = (Build.MANUFACTURER ?: "").trim()
        val model = (Build.MODEL ?: "").trim()
        val mfgLow = mfg.lowercase()
        val brandLow = (Build.BRAND ?: "").lowercase()
        val romFamily = when {
            mfgLow.contains("realme") || mfgLow.contains("oppo") || brandLow.contains("realme") || brandLow.contains("oppo") -> "coloros_realme_oppo"
            mfgLow.contains("oneplus") || brandLow.contains("oneplus") -> "oxygenos_oneplus"
            mfgLow.contains("xiaomi") || mfgLow.contains("redmi") || mfgLow.contains("poco") || brandLow.contains("xiaomi") -> "miui_hyperos_xiaomi"
            mfgLow.contains("samsung") -> "oneui_samsung"
            mfgLow.contains("vivo") || mfgLow.contains("iqoo") -> "funtouch_vivo"
            mfgLow.contains("google") -> "stock_pixel_aosp"
            else -> "other"
        }

        val totalRamMb = try {
            val am = appCtx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            val mi = ActivityManager.MemoryInfo()
            am?.getMemoryInfo(mi)
            (mi.totalMem / (1024L * 1024L)).toInt()
        } catch (_: Exception) {
            0
        }
        val availRamMb = try {
            val am = appCtx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            val mi = ActivityManager.MemoryInfo()
            am?.getMemoryInfo(mi)
            (mi.availMem / (1024L * 1024L)).toInt()
        } catch (_: Exception) {
            0
        }
        val cpuCores = Runtime.getRuntime().availableProcessors().coerceAtLeast(1)
        val batMgr = appCtx.getSystemService(Context.BATTERY_SERVICE) as? android.os.BatteryManager
        val batPct = batMgr?.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)?.takeIf { it in 0..100 } ?: 100
        val isCharging = if (sdk >= Build.VERSION_CODES.M) (batMgr?.isCharging ?: false) else false
        val thermalStatus = if (sdk >= Build.VERSION_CODES.Q) {
            try {
                val pwr = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                when (pwr?.currentThermalStatus ?: PowerManager.THERMAL_STATUS_NONE) {
                    PowerManager.THERMAL_STATUS_NONE -> "none"
                    PowerManager.THERMAL_STATUS_LIGHT -> "light"
                    PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
                    else -> "severe"
                }
            } catch (_: Exception) {
                "none"
            }
        } else {
            "none"
        }
        val perfTier = when {
            totalRamMb in 1..4096 -> "low"
            totalRamMb in 4097..6144 -> "mid"
            else -> "high"
        }
        val phoneOptTier = when {
            perfTier == "low" || thermalStatus == "moderate" || thermalStatus == "severe" || (!isCharging && batPct <= 15) -> "eco"
            perfTier == "high" && thermalStatus == "none" && (isCharging || batPct > 25) -> "ultra"
            else -> "balanced"
        }
        ScreenCastService.applyOptimizationTier(phoneOptTier)
        PhoneCameraService.applyOptimizationTier(phoneOptTier)

        val sm = appCtx.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val hasGyro = sm?.getDefaultSensor(Sensor.TYPE_GYROSCOPE) != null
        val hasRotVec = sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR) != null
        val hasProx = sm?.getDefaultSensor(Sensor.TYPE_PROXIMITY) != null
        val hasAccel = sm?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) != null
        val oemKillerAggressiveness = when (romFamily) {
            "coloros_realme_oppo", "oxygenos_oneplus", "miui_hyperos_xiaomi", "funtouch_vivo", "oneui_samsung" -> "high"
            else -> "normal"
        }
        PhoneAdaptiveAiEngine.updateHardwareProfile(perfTier, oemKillerAggressiveness)
        val heavyGlassBlur = totalRamMb > 4096 && perfTier != "low"
        val mirror4kAllowed = totalRamMb > 4096 && sdk >= Build.VERSION_CODES.Q && perfTier != "low"
        val phoneFeatureVisibility = mapOf<String, Boolean>(
            "calls_and_sms" to hasTelephony,
            "five_g_unrestricted_label" to has5gRadio,
            "gyro_air_pointer" to (hasGyro || hasRotVec),
            "biometric_unlock_prompt" to hasBiometrics,
            "pocket_power_saver" to (hasProx || hasAccel),
            "bluetooth_pairing_ui" to btSupported,
            "flashlight_action" to hasFlash,
            "camera_tools" to hasCamera,
            "dynamics_processing_booster" to (sdk >= Build.VERSION_CODES.P),
            "remote_end_call" to (sdk >= Build.VERSION_CODES.P && hasTelephony),
            "heavy_glass_blur" to heavyGlassBlur,
            "mirror_4k_allowed" to mirror4kAllowed
        )

        val pm = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val batteryUnrestricted = if (sdk >= Build.VERSION_CODES.M && pm != null) {
            pm.isIgnoringBatteryOptimizations(pkg)
        } else {
            true
        }

        val oemGuidance = when (romFamily) {
            "coloros_realme_oppo", "oxygenos_oneplus" ->
                "Allow Background / Auto-Launch & Restricted Settings in App Info for uninterrupted sync"
            "miui_hyperos_xiaomi" ->
                "Enable Autostart and set Battery Saver to No Restrictions in App Info"
            "oneui_samsung" ->
                "Add All Connect to Never Sleeping Apps under Battery & Device Care"
            "funtouch_vivo" ->
                "Allow High Background Power Consumption & Autostart in iManager / App Info"
            else ->
                "Keep Battery Optimization Unrestricted for reliable 24/7 background sync"
        }

        return mapOf(
            "sdk_int" to sdk,
            "package_name" to pkg,
            "manufacturer" to mfg,
            "model" to model,
            "rom_family" to romFamily,
            "total_ram_mb" to totalRamMb,
            "available_ram_mb" to availRamMb,
            "cpu_cores" to cpuCores,
            "battery_percent" to batPct,
            "is_charging" to isCharging,
            "thermal_status" to thermalStatus,
            "performance_tier" to perfTier,
            "phone_optimization_tier" to phoneOptTier,
            "stream_profile" to when (perfTier) {
                "low" -> "light"
                "mid" -> "balanced"
                else -> "ultra"
            },
            "has_gyroscope" to hasGyro,
            "has_rotation_vector" to hasRotVec,
            "has_proximity_sensor" to hasProx,
            "has_accelerometer" to hasAccel,
            "has_telephony" to hasTelephony,
            "has_5g_radio" to has5gRadio,
            "has_camera" to hasCamera,
            "has_flash" to hasFlash,
            "has_biometrics" to hasBiometrics,
            "is_tablet" to isTablet,
            "oem_killer_aggressiveness" to oemKillerAggressiveness,
            "phone_feature_visibility" to phoneFeatureVisibility,
            "battery_unrestricted" to batteryUnrestricted,
            "oem_guidance" to oemGuidance,
            "notification_listener_enabled" to PhoneNotificationListenerService.isAccessGranted(appCtx),
            "accessibility_remote_enabled" to remoteEnabled,
            "accessibility_remote_bound" to remoteBound,
            "accessibility_remote_state" to remoteState,
            "accessibility_autocopy_state" to autoCopyState,
            "sms_read_granted" to smsReadOk,
            "sms_send_granted" to smsSendOk,
            "mms_supported" to mmsSupported,
            "media_images_granted" to mediaImagesGranted,
            "bluetooth_supported" to btSupported,
            "bluetooth_enabled" to btEnabled,
            "bluetooth_connect_granted" to btConnectGranted,
            "wireless_debug_supported" to (sdk >= Build.VERSION_CODES.R),
            "dynamics_processing_supported" to (sdk >= Build.VERSION_CODES.P)
        )
    }

    private fun isAccessibilityServiceEnabled(context: Context): Boolean {
        return try {
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            val expectedShort = "${context.packageName}/.ClipboardAccessibilityService"
            val expectedFull = "${context.packageName}/${ClipboardAccessibilityService::class.java.name}"
            enabled.split(':').any {
                it.equals(expectedShort, ignoreCase = true) ||
                    it.equals(expectedFull, ignoreCase = true)
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun hasAllFilesAccess(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            true
        }
    }

    fun stopAllBackgroundServicesNow(context: Context) {
        val appCtx = context.applicationContext
        TurboTransferEngine.cancelCurrentTransfer()
        try {
            PhoneCompanionController.executeControl(
                appCtx,
                "ring_phone",
                mapOf("ring" to false)
            )
        } catch (_: Exception) {
        }
        try {
            appCtx.stopService(Intent(appCtx, ScreenCastService::class.java))
        } catch (_: Exception) {
        }
        try {
            appCtx.stopService(Intent(appCtx, PhoneCameraService::class.java))
        } catch (_: Exception) {
        }
        try {
            CameraRequestNotifier.cancelWebcamApproval(appCtx)
            CameraRequestNotifier.cancelScanApproval(appCtx)
            CameraRequestNotifier.cancelScreenCastApproval(appCtx)
            pendingScreenCastOnAttach = false
        } catch (_: Exception) {
        }
        try {
            KeepAliveService.cancelRestartAlarm(appCtx)
            PhoneAdaptiveAiEngine.stop(appCtx)
        } catch (_: Exception) {
        }
        try {
            appCtx.stopService(Intent(appCtx, KeepAliveService::class.java))
        } catch (_: Exception) {
        }
        try {
            PhoneCallMonitor.stop(appCtx)
        } catch (_: Exception) {
        }
        try {
            PhoneNotificationListenerService.unbindNow()
        } catch (_: Exception) {
        }
        try {
            val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancelAll()
        } catch (_: Exception) {
        }
    }

    private fun requestScreenCastFromActivity(activity: MainActivity): Boolean {
        return launchScreenPermissionHelper(activity.applicationContext)
    }

    fun requestSmsPermissionsFromIntent(activity: Activity) {
        CameraRequestNotifier.cancelSmsPermissionPrompt(activity)
        val needed = arrayOf(
            Manifest.permission.READ_SMS,
            Manifest.permission.SEND_SMS,
            Manifest.permission.READ_CONTACTS
        ).filter {
            ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
        }
        if (needed.isNotEmpty()) {
            ActivityCompat.requestPermissions(activity, needed.toTypedArray(), REQ_COMPANION_PERMS)
        } else {
            val pkg = activity.packageName
            try {
                activity.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                        data = Uri.parse("package:$pkg")
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                )
            } catch (_: Exception) {
            }
        }
    }

    private fun launchDocCaptureActivity(appCtx: Context, mode: String) {
        try {
            val intent = Intent(appCtx, DocCaptureActivity::class.java).apply {
                putExtra(DocCaptureActivity.EXTRA_MODE, mode)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appCtx.startActivity(intent)
        } catch (e: Exception) {
            methodChannel?.invokeMethod(
                "onDocCaptureResult",
                mapOf("ok" to false, "mode" to mode, "message" to "Launch error: ${e.message}")
            )
        }
    }

    private fun openAppNotificationSettings(appCtx: Context) {
        val pkg = appCtx.packageName
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$pkg")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            }
            appCtx.startActivity(intent)
        } catch (_: Exception) {
            try {
                appCtx.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                        data = Uri.parse("package:$pkg")
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                )
            } catch (_: Exception) {
            }
        }
    }

    private fun openAppBatterySettings(appCtx: Context) {
        val pkg = appCtx.packageName
        try {
            appCtx.startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$pkg")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            )
        } catch (_: Exception) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    appCtx.startActivity(
                        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                    )
                }
            } catch (_: Exception) {
            }
        }
    }

    fun handleActivityResult(
        context: Context,
        requestCode: Int,
        resultCode: Int,
        data: Intent?
    ): Boolean {
        val appCtx = context.applicationContext
        if (requestCode == REQ_SCREEN_CAST) {
            if (resultCode == Activity.RESULT_OK && data != null) {
                val serviceIntent = Intent(appCtx, ScreenCastService::class.java).apply {
                    action = ScreenCastService.ACTION_START
                    putExtra(ScreenCastService.EXTRA_RESULT_CODE, resultCode)
                    putExtra(ScreenCastService.EXTRA_RESULT_DATA, data)
                }
                try {
                    ContextCompat.startForegroundService(appCtx, serviceIntent)
                } catch (e: Exception) {
                    methodChannel?.invokeMethod(
                        "onScreenCastStatus",
                        mapOf(
                            "active" to false,
                            "w" to 0,
                            "h" to 0,
                            "message" to "Could not start screen cast service: ${e.message}"
                        )
                    )
                }
            } else {
                methodChannel?.invokeMethod(
                    "onScreenCastStatus",
                    mapOf(
                        "active" to false,
                        "w" to 0,
                        "h" to 0,
                        "message" to "Screen capture permission denied on phone"
                    )
                )
            }
            return true
        }

        if (requestCode == REQ_PICK_FILES && resultCode == Activity.RESULT_OK && data != null) {
            val uris = mutableListOf<Uri>()
            data.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i).uri?.let { uris.add(it) }
                }
            }
            if (uris.isEmpty()) {
                data.data?.let { uris.add(it) }
            }
            if (uris.isNotEmpty()) {
                val serviceIntent = Intent(appCtx, KeepAliveService::class.java).apply {
                    action = KeepAliveService.ACTION_SEND_FILES
                    putParcelableArrayListExtra(KeepAliveService.EXTRA_FILE_URIS, ArrayList(uris))
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    val clip = ClipData.newUri(appCtx.contentResolver, "AllConnectFiles", uris.first())
                    for (i in 1 until uris.size) {
                        clip.addItem(ClipData.Item(uris[i]))
                    }
                    clipData = clip
                }
                try {
                    ContextCompat.startForegroundService(appCtx, serviceIntent)
                } catch (_: Exception) {
                }
            }
            return true
        }
        return false
    }

    fun handleRequestPermissionsResult(
        context: Context,
        requestCode: Int,
        grantResults: IntArray
    ) {
        if (requestCode == REQ_COMPANION_PERMS) {
            PhoneCallMonitor.start(context.applicationContext)
        } else if (requestCode == REQ_CAMERA_PERM) {
            val mode = pendingDocMode ?: return
            pendingDocMode = null
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted) {
                launchDocCaptureActivity(context.applicationContext, mode)
            } else {
                methodChannel?.invokeMethod(
                    "onDocCaptureResult",
                    mapOf("ok" to false, "mode" to mode, "message" to "Camera permission denied")
                )
            }
        }
    }

    private fun wireEngine(appCtx: Context, engine: FlutterEngine) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel = channel

        KeepAliveService.onClipboardCaptured = { text ->
            if (AppPowerState.isEnabled(appCtx)) {
                methodChannel?.invokeMethod("onNativeClipboard", mapOf("text" to text))
            }
        }

        KeepAliveService.onClipboardImageCaptured = { imgB64 ->
            if (AppPowerState.isEnabled(appCtx)) {
                methodChannel?.invokeMethod(
                    "onNativeClipboardImage",
                    mapOf("image_b64" to imgB64)
                )
            }
        }

        KeepAliveService.onLinkShared = { url ->
            if (AppPowerState.isEnabled(appCtx)) {
                methodChannel?.invokeMethod("onSharedLink", mapOf("url" to url))
            }
        }

        KeepAliveService.onTransferProgress = { data ->
            methodChannel?.invokeMethod("onTransferProgress", data)
        }

        KeepAliveService.onNetworkChanged = { transport ->
            if (AppPowerState.isEnabled(appCtx)) {
                methodChannel?.invokeMethod("onNetworkChanged", mapOf("transport" to transport))
            }
        }

        KeepAliveService.onBackgroundReconnectTick = {
            triggerBackgroundReconnect(appCtx)
        }

        PhoneNotificationListenerService.onNotificationPosted = { data ->
            if (AppPowerState.isEnabled(appCtx)) {
                methodChannel?.invokeMethod("onPhoneNotification", data)
            }
        }

        PhoneNotificationListenerService.onNotificationRemovedCallback = { notifKey ->
            if (AppPowerState.isEnabled(appCtx)) {
                methodChannel?.invokeMethod(
                    "onPhoneNotificationRemoved",
                    mapOf("notifKey" to notifKey)
                )
            }
        }

        PhoneCallMonitor.onCallStateChanged = { callState ->
            if (AppPowerState.isEnabled(appCtx)) {
                mainHandler.post {
                    methodChannel?.invokeMethod("onCallStateChanged", callState)
                }
            }
        }
        PhoneMediaController.onMediaStateChanged = { mediaState ->
            if (AppPowerState.isEnabled(appCtx)) {
                mainHandler.post {
                    methodChannel?.invokeMethod("onPhoneMediaState", mediaState)
                }
            }
        }
        if (AppPowerState.isEnabled(appCtx)) {
            PhoneCallMonitor.start(appCtx)
            PhoneMediaController.attachSessionListener(appCtx)
        } else {
            PhoneCallMonitor.stop(appCtx)
            PhoneMediaController.detachSessionListener()
        }

        if (AppPowerState.isEnabled(appCtx)) {
            PhoneNotificationListenerService.requestRebindNow(appCtx)
        } else {
            PhoneNotificationListenerService.unbindNow()
        }

        ScreenCastService.onFrameBytes = { jpgBytes, w, h ->
            if (AppPowerState.isEnabled(appCtx)) {
                invokeChannelSafe(
                    appCtx,
                    "onScreenFrame",
                    mapOf("jpg_bytes" to jpgBytes, "w" to w, "h" to h)
                )
            }
        }

        ScreenCastService.onFrameCaptured = { jpgB64, w, h ->
            if (AppPowerState.isEnabled(appCtx)) {
                invokeChannelSafe(
                    appCtx,
                    "onScreenFrame",
                    mapOf("jpg_b64" to jpgB64, "w" to w, "h" to h)
                )
            }
        }

        ScreenCastService.onStatusChanged = { active, w, h, message ->
            invokeChannelSafe(
                appCtx,
                "onScreenCastStatus",
                mapOf("active" to active, "w" to w, "h" to h, "message" to message)
            )
        }
        PhoneCameraService.onFrameBytes = { jpgBytes, w, h, orient ->
            methodChannel?.invokeMethod(
                "onCameraFrame",
                mapOf(
                    "frame_bytes" to jpgBytes,
                    "w" to w,
                    "h" to h,
                    "sensor_orientation" to orient
                )
            )
        }
        PhoneCameraService.onFrameCaptured = { jpgB64, w, h, orient ->
            methodChannel?.invokeMethod(
                "onCameraFrame",
                mapOf(
                    "frame_b64" to jpgB64,
                    "w" to w,
                    "h" to h,
                    "sensor_orientation" to orient
                )
            )
        }
        PhoneCameraService.onStatusChanged = { active, lens, torch, message ->
            methodChannel?.invokeMethod(
                "onCameraStatus",
                mapOf(
                    "active" to active,
                    "lens" to lens,
                    "torch" to torch,
                    "message" to message
                )
            )
        }

        channel.setMethodCallHandler { call, result ->
            val pkg = appCtx.packageName
            when (call.method) {
                "setMasterPowerState" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    AppPowerState.setEnabled(appCtx, enabled)
                    if (enabled) {
                        PhoneNotificationListenerService.requestRebindNow(appCtx)
                        PhoneCallMonitor.start(appCtx)
                        PhoneMediaController.attachSessionListener(appCtx)
                    } else {
                        PhoneMediaController.detachSessionListener()
                        stopAllBackgroundServicesNow(appCtx)
                    }
                    result.success(true)
                }
                "fullShutdownApp" -> {
                    AppPowerState.setEnabled(appCtx, false)
                    stopAllBackgroundServicesNow(appCtx)
                    result.success(true)
                    mainHandler.postDelayed({
                        currentActivity()?.let { act ->
                            try {
                                act.finishAndRemoveTask()
                            } catch (_: Exception) {
                                try {
                                    act.finishAffinity()
                                } catch (_: Exception) {
                                }
                            }
                        }
                        mainHandler.postDelayed({
                            Process.killProcess(Process.myPid())
                        }, 180L)
                    }, 180L)
                }
                "startService" -> {
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else {
                        val status = call.argument<String>("status") ?: "Background sync active"
                        val intent = Intent(appCtx, KeepAliveService::class.java).apply {
                            action = KeepAliveService.ACTION_START
                            putExtra(KeepAliveService.EXTRA_STATUS, status)
                        }
                        try {
                            ContextCompat.startForegroundService(appCtx, intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "updateNotification" -> {
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else {
                        val status = call.argument<String>("status") ?: "Background sync active"
                        val intent = Intent(appCtx, KeepAliveService::class.java).apply {
                            action = KeepAliveService.ACTION_UPDATE
                            putExtra(KeepAliveService.EXTRA_STATUS, status)
                        }
                        try {
                            appCtx.startService(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "stopService" -> {
                    try {
                        appCtx.stopService(Intent(appCtx, KeepAliveService::class.java))
                    } catch (_: Exception) {
                    }
                    result.success(true)
                }
                "sendToBackground" -> {
                    currentActivity()?.moveTaskToBack(true)
                    result.success(true)
                }
                "setClipboardText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val ok = KeepAliveService.writeClipboardFromPc(appCtx, text)
                    result.success(ok)
                }
                "setClipboardImage" -> {
                    val imgB64 = call.argument<String>("image_b64") ?: ""
                    bgExecutor.execute {
                        val ok = KeepAliveService.writeClipboardImageFromPc(appCtx, imgB64)
                        mainHandler.post { result.success(ok) }
                    }
                }
                "showBatteryAlert" -> {
                    val title = call.argument<String>("title") ?: "Battery Alert"
                    val body = call.argument<String>("body") ?: ""
                    KeepAliveService.showBatteryAlertNotification(appCtx, title, body)
                    result.success(true)
                }
                "phoneFsOperation" -> {
                    val op = call.argument<String>("op") ?: ""
                    val path = call.argument<String>("path") ?: ""
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    bgExecutor.execute {
                        val resp: Map<String, Any> = when (op) {
                            "list" -> PhoneStorageHelper.listDirectory(path)
                            "thumb" -> PhoneStorageHelper.getThumbnailB64(path)
                            "delete" -> PhoneStorageHelper.deletePaths(paths)
                            "pull" -> {
                                val uris = ArrayList<Uri>()
                                for (raw in paths) {
                                    val f = java.io.File(raw)
                                    if (f.exists() && f.isFile) {
                                        uris.add(Uri.fromFile(f))
                                    }
                                }
                                if (uris.isEmpty()) {
                                    mapOf("ok" to false, "message" to "No valid files selected")
                                } else {
                                    val intent = Intent(appCtx, KeepAliveService::class.java).apply {
                                        action = KeepAliveService.ACTION_SEND_FILES
                                        putParcelableArrayListExtra(KeepAliveService.EXTRA_FILE_URIS, uris)
                                    }
                                    try {
                                        ContextCompat.startForegroundService(appCtx, intent)
                                        mapOf(
                                            "ok" to true,
                                            "message" to "Transferring ${uris.size} file(s) to laptop..."
                                        )
                                    } catch (e: Exception) {
                                        mapOf("ok" to false, "message" to (e.message ?: "Transfer start failed"))
                                    }
                                }
                            }
                            else -> mapOf("ok" to false, "message" to "Unknown storage operation")
                        }
                        mainHandler.post { result.success(resp) }
                    }
                }
                "smsOperation" -> {
                    val op = call.argument<String>("op") ?: ""
                    val query = call.argument<String>("query") ?: ""
                    val threadId = call.argument<String>("thread_id") ?: ""
                    val address = call.argument<String>("address") ?: ""
                    val body = call.argument<String>("body") ?: ""
                    val imageB64 = call.argument<String>("image_b64") ?: ""
                    val imageMime = call.argument<String>("image_mime") ?: "image/jpeg"
                    bgExecutor.execute {
                        val resp = when (op) {
                            "threads" -> PhoneSmsHelper.getSmsThreads(appCtx, query)
                            "messages" -> PhoneSmsHelper.getSmsMessages(appCtx, threadId, address)
                            "send" -> PhoneSmsHelper.sendSms(appCtx, address, body)
                            "send_mms" -> PhoneSmsHelper.sendMms(appCtx, address, body, imageB64, imageMime)
                            else -> mapOf("ok" to false, "message" to "Unknown SMS operation")
                        }
                        if (resp["permission_missing"] == true) {
                            mainHandler.post {
                                val act = currentActivity()
                                val needRuntime = listOf(
                                    Manifest.permission.READ_SMS,
                                    Manifest.permission.SEND_SMS,
                                    Manifest.permission.READ_CONTACTS
                                ).filter {
                                    ContextCompat.checkSelfPermission(appCtx, it) != PackageManager.PERMISSION_GRANTED
                                }
                                if (act != null && isActivityForeground && needRuntime.isNotEmpty()) {
                                    ActivityCompat.requestPermissions(
                                        act,
                                        needRuntime.toTypedArray(),
                                        REQ_COMPANION_PERMS
                                    )
                                } else {
                                    val pcLabel = TurboTransferEngine.loadConfig(appCtx)?.pcName ?: "Windows PC"
                                    CameraRequestNotifier.showSmsPermissionPrompt(appCtx, pcLabel)
                                }
                            }
                        } else if (resp["ok"] == true) {
                            CameraRequestNotifier.cancelSmsPermissionPrompt(appCtx)
                        }
                        mainHandler.post { result.success(resp) }
                    }
                }
                "mediaOperation" -> {
                    val op = call.argument<String>("op") ?: "get_state"
                    val cmd = call.argument<String>("command") ?: "play_pause"
                    val stream = call.argument<String>("stream") ?: "media"
                    val percent = call.argument<Int>("percent") ?: 50
                    val mode = call.argument<String>("mode") ?: "normal"
                    bgExecutor.execute {
                        val resp = when (op) {
                            "get_state" -> PhoneMediaController.getState(appCtx)
                            "control" -> PhoneMediaController.sendMediaCommand(appCtx, cmd)
                            "set_volume" -> PhoneMediaController.setVolume(appCtx, stream, percent)
                            "set_ringer_mode" -> PhoneMediaController.setRingerMode(appCtx, mode)
                            "toggle_mute" -> PhoneMediaController.toggleMute(appCtx)
                            else -> mapOf("ok" to false, "message" to "Unknown media operation: $op")
                        }
                        mainHandler.post { result.success(resp) }
                    }
                }
                "appsOperation" -> {
                    val op = call.argument<String>("op") ?: ""
                    val pkgName = call.argument<String>("package") ?: ""
                    val refresh = call.argument<Boolean>("refresh") ?: false
                    bgExecutor.execute {
                        val resp = when (op) {
                            "list" -> PhoneAppsHelper.getInstalledApps(appCtx, refresh)
                            "launch" -> PhoneAppsHelper.launchApp(appCtx, pkgName)
                            else -> mapOf("ok" to false, "message" to "Unknown apps operation")
                        }
                        mainHandler.post { result.success(resp) }
                    }
                }
                "handleUniversalInput" -> {
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else {
                        @Suppress("UNCHECKED_CAST")
                        val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        result.success(ScreenControlAccessibilityService.handleUniversalInput(args))
                    }
                }
                "startDocCapture" -> {
                    val mode = call.argument<String>("mode") ?: "scan_image"
                    DocCaptureActivity.onResult = { payload ->
                        mainHandler.post {
                            methodChannel?.invokeMethod("onDocCaptureResult", payload)
                        }
                    }
                    val needsCam = mode != "ocr_gallery"
                    val camGranted = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.CAMERA
                    ) == PackageManager.PERMISSION_GRANTED
                    if (needsCam && !camGranted) {
                        val act = currentActivity()
                        if (act != null) {
                            pendingDocMode = mode
                            ActivityCompat.requestPermissions(
                                act,
                                arrayOf(Manifest.permission.CAMERA),
                                REQ_CAMERA_PERM
                            )
                            result.success(true)
                        } else {
                            methodChannel?.invokeMethod(
                                "onDocCaptureResult",
                                mapOf("ok" to false, "mode" to mode, "message" to "Grant Camera permission in All Connect")
                            )
                            result.success(false)
                        }
                    } else {
                        launchDocCaptureActivity(appCtx, mode)
                        result.success(true)
                    }
                }
                "setPresentationMode" -> {
                    val active = call.argument<Boolean>("active") ?: false
                    val laser = call.argument<Boolean>("laser") ?: false
                    val recenter = call.argument<Boolean>("recenter") ?: false
                    val useSensor = call.argument<Boolean>("useSensor") ?: true
                    val mode = currentActivity()?.handlePresentationMode(active, laser, recenter, useSensor) ?: "none"
                    result.success(mode)
                }
                "nudgePresentationLaser" -> {
                    val dx = (call.argument<Number>("dx"))?.toFloat() ?: 0f
                    val dy = (call.argument<Number>("dy"))?.toFloat() ?: 0f
                    currentActivity()?.nudgeLaserPointer(dx, dy)
                    result.success(true)
                }
                "consumePendingSharedLink" -> {
                    val pending = KeepAliveService.pendingSharedLink
                    KeepAliveService.pendingSharedLink = null
                    result.success(pending)
                }
                "getBgPrefs" -> {
                    result.success(AppPowerState.getAllBgPrefs(appCtx))
                }
                "setBgPref" -> {
                    val key = call.argument<String>("key") ?: ""
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    if (key.isNotEmpty()) {
                        AppPowerState.setBgPrefEnabled(appCtx, key, enabled)
                    }
                    result.success(true)
                }
                "replyToNotification" -> {
                    val notifKey = call.argument<String>("notifKey") ?: ""
                    val replyText = call.argument<String>("replyText") ?: ""
                    val (ok, msg) = PhoneNotificationListenerService.sendDirectReply(
                        appCtx,
                        notifKey,
                        replyText
                    )
                    result.success(mapOf("ok" to ok, "message" to msg))
                }
                "dismissNotification" -> {
                    val notifKey = call.argument<String>("notifKey") ?: ""
                    val ok = PhoneNotificationListenerService.cancelNotificationByKey(
                        appCtx,
                        notifKey
                    )
                    result.success(ok)
                }
                "getPhoneTelemetry" -> {
                    result.success(PhoneCompanionController.getTelemetry(appCtx))
                }
                "getPhoneAiState" -> {
                    result.success(PhoneAdaptiveAiEngine.getStateMap(appCtx))
                }
                "setPhoneAiOption" -> {
                    val key = call.argument<String>("key") ?: ""
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    result.success(PhoneAdaptiveAiEngine.setOption(appCtx, key, enabled))
                }
                "setPhonePerformanceMode" -> {
                    val mode = call.argument<String>("mode") ?: "balanced"
                    PhoneAdaptiveAiEngine.updateSyncedPerformanceMode(mode)
                    result.success(true)
                }
                "toggleQuickSetting" -> {
                    val kind = call.argument<String>("kind") ?: ""
                    bgExecutor.execute {
                        val res = PhoneCompanionController.toggleQuickSetting(appCtx, kind)
                        mainHandler.post { result.success(res) }
                    }
                }
                "clearSentIconCache" -> {
                    PhoneNotificationListenerService.clearSentIconCache()
                    result.success(true)
                }
                "getPhoneWallpaper" -> {
                    bgExecutor.execute {
                        val b64 = PhoneCompanionController.getWallpaperBase64(appCtx)
                        mainHandler.post { result.success(b64) }
                    }
                }
                "getPhoneContacts" -> {
                    bgExecutor.execute {
                        val list = PhoneCompanionController.getContacts(appCtx)
                        mainHandler.post { result.success(list) }
                    }
                }
                "getPhoneCallLog" -> {
                    bgExecutor.execute {
                        val list = PhoneCompanionController.getCallLog(appCtx)
                        mainHandler.post { result.success(list) }
                    }
                }
                "executePhoneControl" -> {
                    val command = call.argument<String>("command") ?: ""
                    @Suppress("UNCHECKED_CAST")
                    val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                    result.success(PhoneCompanionController.executeControl(appCtx, command, args))
                }
                "answerCallOnPc" -> {
                    result.success(PhoneCallMonitor.onAnswerOnPcTriggered(appCtx))
                }
                "declineCall", "endCall" -> {
                    result.success(PhoneCompanionController.endCall(appCtx))
                }
                "setCallAudioRoute" -> {
                    val toPc = call.argument<Boolean>("toPc") ?: false
                    result.success(PhoneCallMonitor.setAudioOnPc(appCtx, toPc))
                }
                "setCallMute" -> {
                    val muted = call.argument<Boolean>("muted") ?: false
                    result.success(PhoneCallMonitor.setCallMute(appCtx, muted))
                }
                "setCallSpeaker" -> {
                    val speakerOn = call.argument<Boolean>("speakerOn") ?: false
                    result.success(PhoneCallMonitor.setCallSpeaker(appCtx, speakerOn))
                }
                "getCallState" -> {
                    result.success(PhoneCallMonitor.getCurrentCallState(appCtx))
                }
                "startScreenCast" -> {
                    val pcName = call.argument<String>("pc_name") ?: "Windows PC"
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else if (ScreenCastService.isCasting) {
                        result.success(true)
                    } else {
                        val act = currentActivity()
                        if (act != null && isActivityForeground) {
                            CameraRequestNotifier.cancelScreenCastApproval(appCtx)
                            result.success(requestScreenCastFromActivity(act))
                        } else {
                            // Android 10-15 blocks background startActivityForResult; post high-priority
                            // notification so user taps once to grant MediaProjection cleanly.
                            pendingScreenCastOnAttach = true
                            CameraRequestNotifier.showScreenCastApproval(appCtx, pcName)
                            methodChannel?.invokeMethod(
                                "onScreenCastStatus",
                                mapOf(
                                    "active" to false,
                                    "w" to 0,
                                    "h" to 0,
                                    "message" to "Tap 'PC requested Phone Screen' notification on phone to Allow"
                                )
                            )
                            result.success(true)
                        }
                    }
                }
                "stopScreenCast" -> {
                    pendingScreenCastOnAttach = false
                    CameraRequestNotifier.cancelScreenCastApproval(appCtx)
                    val intent = Intent(appCtx, ScreenCastService::class.java).apply {
                        action = ScreenCastService.ACTION_STOP
                    }
                    try {
                        appCtx.startService(intent)
                    } catch (_: Exception) {
                    }
                    result.success(true)
                }
                "requestRemoteDocScanApproval" -> {
                    val mode = call.argument<String>("mode") ?: "scan_image"
                    val pcName = call.argument<String>("pc_name") ?: "Windows PC"
                    val reason = call.argument<String>("reason") ?: "Quick Scan / Snap (Ctrl+Alt+C)"
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else if (mode == "ocr_gallery") {
                        DocCaptureActivity.onResult = { payload ->
                            dispatchDocCaptureResult(payload)
                        }
                        launchDocCaptureActivity(appCtx, mode)
                        result.success(true)
                    } else {
                        DocCaptureActivity.onResult = { payload ->
                            dispatchDocCaptureResult(payload)
                        }
                        CameraRequestNotifier.showScanApproval(appCtx, mode, pcName, reason)
                        result.success(true)
                    }
                }
                "requestPhoneCameraWithApproval", "startPhoneCamera" -> {
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else {
                        val lens = call.argument<String>("lens") ?: "back"
                        val torch = call.argument<Boolean>("torch") ?: false
                        val pcName = call.argument<String>("pc_name") ?: "Windows PC"
                        val reason = call.argument<String>("reason") ?: "Windows Virtual Camera"
                        if (PhoneCameraService.isStreaming) {
                            val intent = Intent(appCtx, PhoneCameraService::class.java).apply {
                                action = PhoneCameraService.ACTION_UPDATE
                                putExtra(PhoneCameraService.EXTRA_LENS, lens)
                                putExtra(PhoneCameraService.EXTRA_TORCH, torch)
                            }
                            try {
                                appCtx.startService(intent)
                            } catch (_: Exception) {
                            }
                            result.success(true)
                        } else {
                            // Security rule: NEVER open Phone Camera silently without explicit user Allow tap
                            CameraRequestNotifier.showWebcamApproval(appCtx, lens, torch, pcName, reason)
                            result.success(true)
                        }
                    }
                }
                "updatePhoneCamera" -> {
                    val lens = call.argument<String>("lens")
                    val intent = Intent(appCtx, PhoneCameraService::class.java).apply {
                        action = PhoneCameraService.ACTION_UPDATE
                        if (lens != null) {
                            putExtra(PhoneCameraService.EXTRA_LENS, lens)
                        }
                        if (call.hasArgument("torch")) {
                            putExtra(PhoneCameraService.EXTRA_TORCH, call.argument<Boolean>("torch") ?: false)
                        }
                    }
                    try {
                        appCtx.startService(intent)
                    } catch (_: Exception) {
                    }
                    result.success(true)
                }
                "stopPhoneCamera" -> {
                    CameraRequestNotifier.cancelWebcamApproval(appCtx)
                    val intent = Intent(appCtx, PhoneCameraService::class.java).apply {
                        action = PhoneCameraService.ACTION_STOP
                    }
                    try {
                        appCtx.startService(intent)
                    } catch (_: Exception) {
                        try {
                            appCtx.stopService(Intent(appCtx, PhoneCameraService::class.java))
                        } catch (_: Exception) {
                        }
                    }
                    result.success(true)
                }
                "handleRemoteScreenInput" -> {
                    if (!AppPowerState.isEnabled(appCtx)) {
                        result.success(false)
                    } else {
                        @Suppress("UNCHECKED_CAST")
                        val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        result.success(ScreenControlAccessibilityService.handleRemoteInput(args))
                    }
                }
                "requestCompanionPermissions" -> {
                    val act = currentActivity()
                    if (act == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val perms = mutableListOf(
                        Manifest.permission.READ_PHONE_STATE,
                        Manifest.permission.CALL_PHONE,
                        Manifest.permission.READ_CONTACTS,
                        Manifest.permission.READ_CALL_LOG,
                        Manifest.permission.READ_SMS,
                        Manifest.permission.SEND_SMS,
                        Manifest.permission.CAMERA
                    )
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        perms.add(Manifest.permission.ANSWER_PHONE_CALLS)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        perms.add(Manifest.permission.BLUETOOTH_CONNECT)
                        perms.add(Manifest.permission.BLUETOOTH_SCAN)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        perms.add(Manifest.permission.READ_MEDIA_IMAGES)
                    } else {
                        perms.add(Manifest.permission.READ_EXTERNAL_STORAGE)
                    }
                    val missing = perms.filter {
                        ContextCompat.checkSelfPermission(act, it) != PackageManager.PERMISSION_GRANTED
                    }
                    if (missing.isNotEmpty()) {
                        ActivityCompat.requestPermissions(act, missing.toTypedArray(), REQ_COMPANION_PERMS)
                    } else {
                        PhoneCallMonitor.start(appCtx)
                    }
                    result.success(true)
                }
                "openAllFilesAccessSettings" -> {
                    OemSettingsRouter.openAllFilesAccessSettings(appCtx)
                    result.success(true)
                }
                "openDndSettings" -> {
                    OemSettingsRouter.openDndSettings(appCtx)
                    result.success(true)
                }
                "saveTransferConfig" -> {
                    val cfg = TransferTargetConfig(
                        localIp = call.argument<String>("localIp") ?: "",
                        localPort = call.argument<Int>("localPort") ?: 8766,
                        globalWsUrl = call.argument<String>("globalWsUrl") ?: "",
                        globalHost = call.argument<String>("globalHost") ?: "",
                        globalPort = call.argument<Int>("globalPort") ?: 8766,
                        deviceId = call.argument<String>("deviceId") ?: "",
                        transferKeyB64 = call.argument<String>("transferKey") ?: "",
                        sharedKeyB64 = call.argument<String>("sharedKey") ?: "",
                        activeHttpBase = call.argument<String>("activeHttpBase") ?: "",
                        connectionMode = call.argument<String>("connectionMode") ?: "local",
                        pcName = call.argument<String>("pcName") ?: "Laptop"
                    )
                    TurboTransferEngine.saveConfig(appCtx, cfg)
                    result.success(true)
                }
                "clearTransferConfig" -> {
                    TurboTransferEngine.clearConfig(appCtx)
                    result.success(true)
                }
                "enrollBiometricUnlockKey" -> {
                    val reset = call.argument<Boolean>("reset") ?: false
                    bgExecutor.execute {
                        val res = BiometricUnlockManager.ensureOrCreateKeyPair(reset = reset)
                        mainHandler.post { result.success(res) }
                    }
                }
                "signUnlockChallenge" -> {
                    val challengeBytes = call.argument<ByteArray>("challenge")
                    val pcName = call.argument<String>("pc_name") ?: "Windows PC"
                    val act = currentActivity()
                    if (act == null) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "error" to "Open All Connect screen to scan fingerprint"
                            )
                        )
                    } else if (challengeBytes == null || challengeBytes.isEmpty()) {
                        result.success(mapOf("ok" to false, "error" to "Empty unlock challenge"))
                    } else {
                        mainHandler.post {
                            BiometricUnlockManager.signChallenge(act, challengeBytes, pcName) { res ->
                                result.success(res)
                            }
                        }
                    }
                }
                "hasBiometricUnlockKey" -> {
                    bgExecutor.execute {
                        val hasKey = BiometricUnlockManager.hasEnrolledKey()
                        mainHandler.post { result.success(hasKey) }
                    }
                }
                "verifyBiometricPrompt" -> {
                    val pcName = call.argument<String>("pc_name") ?: "Windows PC"
                    val subtitle = call.argument<String>("subtitle")
                        ?: "Verify your fingerprint to unlock your Windows PC"
                    val act = currentActivity()
                    if (act == null) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "error" to "Open All Connect screen to scan fingerprint"
                            )
                        )
                    } else {
                        mainHandler.post {
                            BiometricUnlockManager.verifyBiometricOnly(act, pcName, subtitle) { res ->
                                result.success(res)
                            }
                        }
                    }
                }
                "pickAndSendFiles" -> {
                    val act = currentActivity()
                    if (!AppPowerState.isEnabled(appCtx) || act == null) {
                        result.success(false)
                    } else {
                        val pickIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        }
                        try {
                            @Suppress("DEPRECATION")
                            act.startActivityForResult(pickIntent, REQ_PICK_FILES)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "receiveFilesFromPc" -> {
                    val batchId = call.argument<String>("batchId") ?: ""
                    val targetDir = call.argument<String>("targetDir") ?: ""
                    if (AppPowerState.isEnabled(appCtx) && batchId.isNotBlank()) {
                        if (targetDir.isNotBlank()) {
                            TurboTransferEngine.setBatchTargetDir(batchId, targetDir)
                        }
                        val intent = Intent(appCtx, KeepAliveService::class.java).apply {
                            action = KeepAliveService.ACTION_RECEIVE_FILES
                            putExtra(KeepAliveService.EXTRA_BATCH_ID, batchId)
                        }
                        try {
                            ContextCompat.startForegroundService(appCtx, intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    } else {
                        result.success(false)
                    }
                }
                "downloadFilesHttp" -> {
                    val rawPaths = call.argument<List<*>>("paths") ?: emptyList<Any>()
                    val paths = ArrayList<String>(rawPaths.mapNotNull { it?.toString() }.filter { it.isNotBlank() })
                    val baseUrl = call.argument<String>("baseUrl") ?: ""
                    val devId = call.argument<String>("deviceId") ?: ""
                    val sharedKey = call.argument<String>("sharedKey") ?: ""
                    val pcName = call.argument<String>("pcName") ?: "PC"
                    if (AppPowerState.isEnabled(appCtx) && paths.isNotEmpty() && baseUrl.isNotBlank() && sharedKey.isNotBlank()) {
                        val intent = Intent(appCtx, KeepAliveService::class.java).apply {
                            action = KeepAliveService.ACTION_DOWNLOAD_FILES_HTTP
                            putStringArrayListExtra(KeepAliveService.EXTRA_PATHS, paths)
                            putExtra(KeepAliveService.EXTRA_BASE_URL, baseUrl)
                            putExtra(KeepAliveService.EXTRA_DEVICE_ID, devId)
                            putExtra(KeepAliveService.EXTRA_SHARED_KEY, sharedKey)
                            putExtra(KeepAliveService.EXTRA_PC_NAME, pcName)
                        }
                        try {
                            ContextCompat.startForegroundService(appCtx, intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    } else {
                        result.success(false)
                    }
                }
                "setAdaptiveStreamQuality" -> {
                    val kind = call.argument<String>("kind") ?: ""
                    val slow = call.argument<Boolean>("slow") ?: false
                    val tier = call.argument<String>("tier")
                    val maxDim = call.argument<Number>("maxDim")?.toInt()
                        ?: call.argument<Number>("maxWidth")?.toInt()
                    val quality = call.argument<Number>("quality")?.toInt()
                    val fpsCap = call.argument<Number>("fpsCap")?.toInt() ?: 35
                    if (kind == "webcam") {
                        PhoneCameraService.adaptiveSlowMode = slow
                    } else if (kind == "screen" || kind.isEmpty()) {
                        ScreenCastService.adaptiveSlowMode = slow
                        if (!tier.isNullOrBlank()) {
                            ScreenCastService.setQualityTier(tier)
                        } else if (maxDim != null && quality != null) {
                            ScreenCastService.applyCustomProfile(maxDim, quality, fpsCap)
                        }
                    }
                    result.success(true)
                }
                "setMirrorQuality" -> {
                    val tier = call.argument<String>("tier") ?: "auto"
                    ScreenCastService.setQualityTier(tier)
                    result.success(
                        mapOf(
                            "ok" to true,
                            "tier" to ScreenCastService.currentTier,
                            "maxDim" to ScreenCastService.adaptiveMaxDim,
                            "quality" to ScreenCastService.adaptiveJpegQuality,
                        )
                    )
                }
                "cancelTransfer" -> {
                    TurboTransferEngine.cancelCurrentTransfer()
                    result.success(true)
                }
                "getLastTransferState" -> {
                    result.success(KeepAliveService.lastTransferEvent)
                }
                "getDeviceCapabilities" -> {
                    result.success(buildDeviceCapabilities(appCtx))
                }
                "getPermissionsStatus" -> {
                    val notifOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        ContextCompat.checkSelfPermission(
                            appCtx,
                            Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                    } else {
                        true
                    }
                    val pm = appCtx.getSystemService(Context.POWER_SERVICE) as PowerManager
                    val batteryOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        pm.isIgnoringBatteryOptimizations(pkg)
                    } else {
                        true
                    }
                    val overlayOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        Settings.canDrawOverlays(appCtx)
                    } else {
                        true
                    }
                    val dndOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        nm.isNotificationPolicyAccessGranted
                    } else {
                        true
                    }
                    val readLogsOk = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.READ_LOGS
                    ) == PackageManager.PERMISSION_GRANTED
                    val smsOk = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.READ_SMS
                    ) == PackageManager.PERMISSION_GRANTED &&
                        ContextCompat.checkSelfPermission(
                            appCtx,
                            Manifest.permission.SEND_SMS
                        ) == PackageManager.PERMISSION_GRANTED
                    val cameraOk = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.CAMERA
                    ) == PackageManager.PERMISSION_GRANTED
                    val phoneStateOk = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.READ_PHONE_STATE
                    ) == PackageManager.PERMISSION_GRANTED
                    val contactsOk = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.READ_CONTACTS
                    ) == PackageManager.PERMISSION_GRANTED
                    val callLogOk = ContextCompat.checkSelfPermission(
                        appCtx,
                        Manifest.permission.READ_CALL_LOG
                    ) == PackageManager.PERMISSION_GRANTED
                    val bluetoothOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        ContextCompat.checkSelfPermission(
                            appCtx,
                            Manifest.permission.BLUETOOTH_CONNECT
                        ) == PackageManager.PERMISSION_GRANTED
                    } else {
                        true
                    }
                    val installUnknownOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            appCtx.packageManager.canRequestPackageInstalls()
                        } catch (_: Exception) {
                            false
                        }
                    } else {
                        true
                    }

                    result.success(
                        mapOf(
                            "notifications" to notifOk,
                            "batteryUnrestricted" to batteryOk,
                            "overlay" to overlayOk,
                            "accessibility" to isAccessibilityServiceEnabled(appCtx),
                            "screenControl" to ScreenControlAccessibilityService.isEnabled(appCtx),
                            "screenCasting" to ScreenCastService.isCasting,
                            "allFilesAccess" to hasAllFilesAccess(),
                            "notificationAccess" to PhoneNotificationListenerService.isAccessGranted(appCtx),
                            "dndAccess" to dndOk,
                            "readLogs" to readLogsOk,
                            "sms" to smsOk,
                            "camera" to cameraOk,
                            "phoneState" to phoneStateOk,
                            "contacts" to contactsOk,
                            "callLog" to callLogOk,
                            "bluetooth" to bluetoothOk,
                            "installUnknownApps" to installUnknownOk,
                            "pcBtBonded" to PhoneCompanionController.isPcBluetoothBonded(appCtx),
                            "manufacturer" to OemSettingsRouter.manufacturer(),
                            "oemBackgroundGuide" to OemSettingsRouter.getOemBackgroundGuide(),
                            "masterEnabled" to AppPowerState.isEnabled(appCtx),
                            "packageName" to pkg
                        )
                    )
                }
                "requestNotificationPermission" -> {
                    val alreadyGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                        ContextCompat.checkSelfPermission(
                            appCtx,
                            Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                    val act = currentActivity()
                    if (!alreadyGranted && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && act != null) {
                        ActivityCompat.requestPermissions(
                            act,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            REQ_NOTIF
                        )
                    } else {
                        openAppNotificationSettings(appCtx)
                    }
                    result.success(true)
                }
                "openNotificationSettings" -> {
                    OemSettingsRouter.openNotificationSettings(appCtx)
                    result.success(true)
                }
                "requestBatteryExemption" -> {
                    OemSettingsRouter.openBatteryUnrestrictedSettings(appCtx, preferPrompt = true)
                    result.success(true)
                }
                "openBatterySettings" -> {
                    OemSettingsRouter.openBatteryUnrestrictedSettings(appCtx, preferPrompt = false)
                    result.success(true)
                }
                "openAutoStartSettings" -> {
                    OemSettingsRouter.openAutoStartSettings(appCtx)
                    result.success(true)
                }
                "openOverlaySettings" -> {
                    OemSettingsRouter.openOverlaySettings(appCtx)
                    result.success(true)
                }
                "openAccessibilitySettings" -> {
                    OemSettingsRouter.openAccessibilitySettings(appCtx)
                    result.success(true)
                }
                "disableAllConnectAccessibility" -> {
                    val autoCopyOff = ClipboardAccessibilityService.disableServiceNow()
                    val remoteCtrlOff = ScreenControlAccessibilityService.disableServiceNow()
                    val stillAutoCopy = isAccessibilityServiceEnabled(appCtx)
                    val stillRemoteCtrl = ScreenControlAccessibilityService.isEnabled(appCtx)
                    val remaining = (if (stillAutoCopy) 1 else 0) + (if (stillRemoteCtrl) 1 else 0)
                    result.success(
                        mapOf(
                            "ok" to (remaining == 0 || autoCopyOff || remoteCtrlOff),
                            "autoCopyDisabled" to autoCopyOff,
                            "remoteControlDisabled" to remoteCtrlOff,
                            "autoCopyEnabled" to stillAutoCopy,
                            "remoteControlEnabled" to stillRemoteCtrl,
                            "remaining" to remaining
                        )
                    )
                }
                "openNotificationListenerSettings" -> {
                    OemSettingsRouter.openNotificationListenerSettings(appCtx)
                    result.success(true)
                }
                "openBluetoothSettings" -> {
                    OemSettingsRouter.openBluetoothSettings(appCtx)
                    result.success(true)
                }
                "openAppPermissionsSettings" -> {
                    OemSettingsRouter.openAppDetailsSettings(appCtx)
                    result.success(true)
                }
                "openInstallUnknownAppsSettings" -> {
                    OemSettingsRouter.openInstallUnknownAppsSettings(appCtx)
                    result.success(true)
                }
                "canInstallPackages" -> {
                    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            appCtx.packageManager.canRequestPackageInstalls()
                        } catch (_: Exception) {
                            false
                        }
                    } else {
                        true
                    }
                    result.success(allowed)
                }
                "getUpdateDownloadDir" -> {
                    val dir = java.io.File(appCtx.cacheDir, "updates")
                    if (!dir.exists()) dir.mkdirs()
                    result.success(dir.absolutePath)
                }
                "getPersistentDataDir" -> {
                    result.success(appCtx.filesDir.absolutePath)
                }
                "installApk" -> {
                    val filePath = call.argument<String>("filePath") ?: ""
                    val apkFile = java.io.File(filePath)
                    if (filePath.isBlank() || !apkFile.exists() || apkFile.length() <= 5L * 1024L * 1024L) {
                        result.success(mapOf("ok" to false, "message" to "Downloaded APK is missing or incomplete. Please retry download."))
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !try { appCtx.packageManager.canRequestPackageInstalls() } catch (_: Exception) { false }
                    ) {
                        OemSettingsRouter.openInstallUnknownAppsSettings(appCtx)
                        result.success(
                            mapOf(
                                "ok" to false,
                                "needsPermission" to true,
                                "message" to "Allow 'Install unknown apps' for All Connect, then tap Install Update again."
                            )
                        )
                    } else {
                        bgExecutor.execute {
                            installApkWithPackageInstaller(appCtx, apkFile, result)
                        }
                    }
                }
                "openExternalUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    result.success(OemSettingsRouter.openExternalUrl(appCtx, url))
                }
                "getActiveNetworkTransport" -> {
                    result.success(KeepAliveService.detectActiveTransport(appCtx))
                }
                "savePcBluetoothInfo" -> {
                    val mac = call.argument<String>("mac") ?: ""
                    val name = call.argument<String>("name") ?: ""
                    PhoneCompanionController.savePcBluetoothInfo(appCtx, mac, name)
                    result.success(PhoneCompanionController.isPcBluetoothBonded(appCtx, mac, name))
                }
                "getBluetoothBondStatus" -> {
                    val mac = call.argument<String>("mac") ?: ""
                    val name = call.argument<String>("name") ?: ""
                    result.success(PhoneCompanionController.isPcBluetoothBonded(appCtx, mac, name))
                }
                "pairPcBluetooth" -> {
                    val mac = call.argument<String>("mac") ?: ""
                    val name = call.argument<String>("name") ?: ""
                    result.success(PhoneCompanionController.bondWithPcBluetooth(appCtx, mac, name))
                }
                "reconnectPcBluetooth" -> {
                    PhoneCompanionController.reconnectPcBluetoothProfiles(appCtx, force = true)
                    result.success(true)
                }
                "getVolumeBoosterState" -> {
                    result.success(VolumeBoosterEngine.getState(appCtx))
                }
                "setVolumeBooster" -> {
                    val pct = (call.argument<Number>("boost_percent")?.toInt() ?: 100).coerceIn(100, VolumeBoosterEngine.MAX_BOOST_PERCENT)
                    val clarity = call.argument<Boolean>("ai_clarity") ?: true
                    val enabledArg = call.argument<Boolean>("enabled")
                    bgExecutor.execute {
                        val resp = VolumeBoosterEngine.setBoost(appCtx, pct, clarity, enabledArg)
                        if (enabledArg != false && pct > 100 && AppPowerState.isEnabled(appCtx)) {
                            resumeKeepAliveIfEnabled(appCtx)
                        }
                        mainHandler.post { result.success(resp) }
                    }
                }
                "vibrateShort" -> {
                    val ms = (call.argument<Number>("ms")?.toLong() ?: 40L).coerceIn(10L, 400L)
                    try {
                        val vib = appCtx.getSystemService(Context.VIBRATOR_SERVICE) as? android.os.Vibrator
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            vib?.vibrate(android.os.VibrationEffect.createOneShot(ms, android.os.VibrationEffect.DEFAULT_AMPLITUDE))
                        } else {
                            @Suppress("DEPRECATION")
                            vib?.vibrate(ms)
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "toggleFlashlight" -> {
                    try {
                        val cm = appCtx.getSystemService(Context.CAMERA_SERVICE) as? android.hardware.camera2.CameraManager
                        val camId = cm?.cameraIdList?.firstOrNull { id ->
                            val chars = cm.getCameraCharacteristics(id)
                            chars.get(android.hardware.camera2.CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                        }
                        if (cm != null && camId != null) {
                            val next = call.argument<Boolean>("enabled") ?: !dynamicTorchOn
                            cm.setTorchMode(camId, next)
                            dynamicTorchOn = next
                            result.success(next)
                        } else {
                            result.success(false)
                        }
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "openSettingsTarget" -> {
                    val target = (call.argument<String>("target") ?: "app").lowercase()
                    when (target) {
                        "wifi" -> try {
                            appCtx.startActivity(
                                Intent(android.provider.Settings.ACTION_WIFI_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                        } catch (_: Exception) {
                            OemSettingsRouter.openAppDetailsSettings(appCtx)
                        }
                        "bluetooth" -> OemSettingsRouter.openBluetoothSettings(appCtx)
                        "battery" -> OemSettingsRouter.openBatteryUnrestrictedSettings(appCtx, preferPrompt = false)
                        "accessibility" -> OemSettingsRouter.openAccessibilitySettings(appCtx)
                        "notifications" -> OemSettingsRouter.openNotificationSettings(appCtx)
                        else -> OemSettingsRouter.openAppDetailsSettings(appCtx)
                    }
                    result.success(true)
                }
                "resetVolumeBooster" -> {
                    bgExecutor.execute {
                        VolumeBoosterEngine.resetAndRelease(appCtx)
                        mainHandler.post { result.success(true) }
                    }
                }
                "extractZip" -> {
                    val zipPath = call.argument<String>("zipPath") ?: ""
                    val destDir = call.argument<String>("destDir") ?: ""
                    bgExecutor.execute {
                        try {
                            val zf = java.io.File(zipPath)
                            val targetRoot = java.io.File(destDir)
                            if (!zf.isFile) {
                                mainHandler.post { result.success(false) }
                                return@execute
                            }
                            if (!targetRoot.exists()) targetRoot.mkdirs()
                            val canonicalRoot = targetRoot.canonicalPath + java.io.File.separator
                            java.util.zip.ZipInputStream(java.io.FileInputStream(zf)).use { zis ->
                                var entry = zis.nextEntry
                                val buf = ByteArray(16384)
                                while (entry != null) {
                                    val outFile = java.io.File(targetRoot, entry.name)
                                    val canonicalOut = outFile.canonicalPath
                                    if (!canonicalOut.startsWith(canonicalRoot) && canonicalOut != targetRoot.canonicalPath) {
                                        throw SecurityException("Unsafe zip entry: ${entry.name}")
                                    }
                                    if (entry.isDirectory) {
                                        outFile.mkdirs()
                                    } else {
                                        outFile.parentFile?.mkdirs()
                                        java.io.FileOutputStream(outFile).use { fos ->
                                            while (true) {
                                                val read = zis.read(buf)
                                                if (read <= 0) break
                                                fos.write(buf, 0, read)
                                            }
                                        }
                                    }
                                    zis.closeEntry()
                                    entry = zis.nextEntry
                                }
                            }
                            mainHandler.post { result.success(true) }
                        } catch (_: Exception) {
                            mainHandler.post { result.success(false) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun resumeKeepAliveIfEnabled(appCtx: Context) {
        if (!AppPowerState.isEnabled(appCtx)) return
        try {
            val intent = Intent(appCtx, KeepAliveService::class.java).apply {
                action = KeepAliveService.ACTION_START
                putExtra(KeepAliveService.EXTRA_STATUS, "Background sync active")
            }
            ContextCompat.startForegroundService(appCtx, intent)
        } catch (_: Exception) {
        }
    }

    private fun launchApkViaFileProvider(
        appCtx: Context,
        apkFile: java.io.File,
        result: MethodChannel.Result,
        responded: AtomicBoolean
    ) {
        try {
            val authority = "${appCtx.packageName}.fileprovider"
            val contentUri = androidx.core.content.FileProvider.getUriForFile(appCtx, authority, apkFile)
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            mainHandler.post {
                try {
                    (currentActivity() ?: appCtx).startActivity(installIntent)
                    if (responded.compareAndSet(false, true)) {
                        result.success(mapOf("ok" to true, "message" to "Installer launched"))
                    }
                } catch (e: Exception) {
                    resumeKeepAliveIfEnabled(appCtx)
                    if (responded.compareAndSet(false, true)) {
                        result.success(mapOf("ok" to false, "message" to "Installer failed: ${e.message}"))
                    }
                }
            }
        } catch (e: Exception) {
            resumeKeepAliveIfEnabled(appCtx)
            mainHandler.post {
                if (responded.compareAndSet(false, true)) {
                    result.success(mapOf("ok" to false, "message" to "Installer failed: ${e.message}"))
                }
            }
        }
    }

    private fun installApkWithPackageInstaller(
        appCtx: Context,
        apkFile: java.io.File,
        result: MethodChannel.Result
    ) {
        // Stop foreground service cleanly and wait briefly off the UI thread before package replacement.
        try {
            KeepAliveService.cancelRestartAlarm(appCtx)
            PhoneAdaptiveAiEngine.stop(appCtx)
        } catch (_: Exception) {
        }
        try {
            appCtx.stopService(Intent(appCtx, KeepAliveService::class.java))
        } catch (_: Exception) {
        }
        try {
            Thread.sleep(350)
        } catch (_: InterruptedException) {
        }

        val responded = AtomicBoolean(false)
        var session: PackageInstaller.Session? = null
        var receiver: BroadcastReceiver? = null
        val receiverUnregistered = AtomicBoolean(false)

        fun safeUnregister() {
            val rec = receiver ?: return
            if (receiverUnregistered.compareAndSet(false, true)) {
                try {
                    appCtx.unregisterReceiver(rec)
                } catch (_: Exception) {
                }
            }
        }

        try {
            val pi = appCtx.packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    setAppPackageName(appCtx.packageName)
                }
            }
            val sessionId = pi.createSession(params)
            session = pi.openSession(sessionId)

            FileInputStream(apkFile).use { input ->
                session.openWrite("base.apk", 0, apkFile.length()).use { out ->
                    val buf = ByteArray(65536)
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        out.write(buf, 0, read)
                    }
                    session.fsync(out)
                }
            }

            val action = "${appCtx.packageName}.ACTION_INSTALL_COMMIT_$sessionId"
            receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, cbIntent: Intent?) {
                    if (cbIntent == null) return
                    val status = cbIntent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                    val extraMsg = cbIntent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)?.trim().orEmpty()

                    when (status) {
                        PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                            val confirmIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                cbIntent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                            } else {
                                @Suppress("DEPRECATION")
                                cbIntent.getParcelableExtra(Intent.EXTRA_INTENT)
                            }
                            if (confirmIntent != null) {
                                confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                try {
                                    (currentActivity() ?: appCtx).startActivity(confirmIntent)
                                    if (responded.compareAndSet(false, true)) {
                                        result.success(
                                            mapOf(
                                                "ok" to true,
                                                "pendingUserAction" to true,
                                                "message" to "Confirm the update prompt to complete installation."
                                            )
                                        )
                                    }
                                    return
                                } catch (e: Exception) {
                                    safeUnregister()
                                    launchApkViaFileProvider(appCtx, apkFile, result, responded)
                                    return
                                }
                            } else {
                                safeUnregister()
                                launchApkViaFileProvider(appCtx, apkFile, result, responded)
                            }
                        }

                        PackageInstaller.STATUS_SUCCESS -> {
                            safeUnregister()
                            if (responded.compareAndSet(false, true)) {
                                result.success(mapOf("ok" to true, "message" to "Update installed successfully."))
                            } else {
                                methodChannel?.invokeMethod(
                                    "onInstallUpdateResult",
                                    mapOf("ok" to true, "message" to "Update installed successfully.")
                                )
                            }
                        }

                        else -> {
                            safeUnregister()
                            val reason = when (status) {
                                PackageInstaller.STATUS_FAILURE_ABORTED -> "Update cancelled."
                                PackageInstaller.STATUS_FAILURE_BLOCKED -> "Update blocked by system or policy${if (extraMsg.isNotEmpty()) ": $extraMsg" else "."}"
                                PackageInstaller.STATUS_FAILURE_CONFLICT -> "Update conflicts with existing app signature${if (extraMsg.isNotEmpty()) ": $extraMsg" else "."}"
                                PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "Incompatible APK package${if (extraMsg.isNotEmpty()) ": $extraMsg" else "."}"
                                PackageInstaller.STATUS_FAILURE_INVALID -> "Invalid APK file${if (extraMsg.isNotEmpty()) ": $extraMsg" else "."}"
                                PackageInstaller.STATUS_FAILURE_STORAGE -> "Insufficient phone storage for update."
                                else -> if (extraMsg.isNotEmpty()) "Install failed: $extraMsg" else "Install failed (code $status)."
                            }
                            resumeKeepAliveIfEnabled(appCtx)
                            if (responded.compareAndSet(false, true)) {
                                result.success(mapOf("ok" to false, "message" to reason))
                            } else {
                                methodChannel?.invokeMethod(
                                    "onInstallUpdateResult",
                                    mapOf("ok" to false, "message" to reason)
                                )
                            }
                        }
                    }
                }
            }

            ContextCompat.registerReceiver(
                appCtx,
                receiver,
                IntentFilter(action),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )

            val callbackIntent = Intent(action).setPackage(appCtx.packageName)
            val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getBroadcast(appCtx, sessionId, callbackIntent, piFlags)

            mainHandler.postDelayed({
                if (!responded.get()) {
                    launchApkViaFileProvider(appCtx, apkFile, result, responded)
                }
            }, 12_000L)
            mainHandler.postDelayed({
                safeUnregister()
            }, 120_000L)

            session.commit(pendingIntent.intentSender)
            session.close()
        } catch (_: Exception) {
            safeUnregister()
            try {
                session?.abandon()
            } catch (_: Exception) {
            }
            launchApkViaFileProvider(appCtx, apkFile, result, responded)
        }
    }
}
