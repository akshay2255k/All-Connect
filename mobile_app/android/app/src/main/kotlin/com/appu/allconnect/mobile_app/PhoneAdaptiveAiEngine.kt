package com.appu.allconnect.mobile_app

import android.app.ActivityManager
import android.app.NotificationManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.telephony.PhoneStateListener
import android.telephony.TelephonyCallback
import android.telephony.TelephonyDisplayInfo
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import java.io.File
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lightweight, zero-lag on-device Phone AI engine running inside KeepAliveService:
 * - Auto Game Mode (suspend heavy tasks during games; 3s debounce auto-resume after exit)
 * - Thermal Guard (40°C moderate / 43°C high) + strict <= 15% discharging Auto Master-OFF
 * - Heavy Task & Low-Memory Detection
 * - Zero-Lag onTrimMemory cache trimming
 * - 5 Smart Phone AI Modules:
 *     1. Pocket & Face-Down Power Saver (prox + accel, no constant wake-lock)
 *     2. Data-Saver Guard (STRICTLY 4G/3G/2G ONLY — 5G NR UNRESTRICTED!)
 *     3. Smart Charging Fast-Connect (< 38°C & charging)
 *     4. Call & Camera Priority Shield
 *     5. Overnight Deep-Sleep (23:30-06:30, <2s instant wake on unlock)
 */
object PhoneAdaptiveAiEngine {

    const val OPT_GAME_MODE = "ai_phone_game_mode"
    const val OPT_BATTERY_OFF_15 = "ai_battery_auto_off_15"
    const val OPT_THERMAL_GUARD = "ai_thermal_guard"
    const val OPT_HEAVY_TASK = "ai_heavy_task_guard"
    const val OPT_POCKET_SAVER = "ai_pocket_saver"
    const val OPT_DATA_SAVER_4G = "ai_data_saver_4g"
    const val OPT_SMART_CHARGING_SYNC = "ai_smart_charging_sync"
    const val OPT_CALL_CAMERA_SHIELD = "ai_call_camera_shield"
    const val OPT_OVERNIGHT_SLEEP = "ai_overnight_sleep"

    val ALL_OPTION_KEYS = listOf(
        OPT_GAME_MODE,
        OPT_BATTERY_OFF_15,
        OPT_THERMAL_GUARD,
        OPT_HEAVY_TASK,
        OPT_POCKET_SAVER,
        OPT_DATA_SAVER_4G,
        OPT_SMART_CHARGING_SYNC,
        OPT_CALL_CAMERA_SHIELD,
        OPT_OVERNIGHT_SLEEP
    )

    private const val GAME_ENTER_DEBOUNCE_MS = 1500L
    private const val GAME_EXIT_DEBOUNCE_MS = 3000L
    private const val THERMAL_MOD_C = 40.0f
    private const val THERMAL_HIGH_C = 43.0f
    private const val SMART_CHARGE_MAX_C = 38.0f

    private val TRANSIENT_OVERLAY_PACKAGES = setOf(
        "com.android.systemui",
        "android",
        "com.google.android.permissioncontroller",
        "com.android.permissioncontroller",
        "com.android.incallui",
        "com.google.android.dialer",
        "com.oplus.games",
        "com.coloros.gamespace",
        "com.heytap.games",
        "com.xiaomi.joyose",
        "com.miui.securitycenter",
        "com.samsung.android.game.gametools",
        "com.vivo.gamecube"
    )

    private val KNOWN_GAME_TOKENS = listOf(
        "com.pubg", "bgmi", "com.dts.freefire", "freefire",
        "com.activision.callofduty", "codm", "com.mihoyo.genshin",
        "genshin", "com.supercell.", "clashroyale", "clashofclans",
        "brawlstars", "asphalt", "com.gameloft.android.anmp.glofta9",
        "com.roblox.client", "com.mojang.minecraftpe", "com.mobile.legends",
        "com.tencent.ig", "com.ea.gp.fifamobile", "com.epicgames.fortnite",
        "com.riotgames.league.wildrift", "com.kurogame.wutheringwaves"
    )

    private val KNOWN_HEAVY_TOKENS = listOf(
        "com.lemon.lvoverseas", "capcut", "com.frontrow.vlog",
        "com.camerasideas.instashot", "inshot", "com.nexstreaming.app.kinemasterfree",
        "kinemaster", "com.alightcreative.motion", "com.adobe.lrmobile",
        "com.adobe.premiere", "com.android.camera", "com.google.android.googlecamera",
        "com.oplus.camera", "com.samsung.android.app.camera", "com.miui.camera",
        "com.oneplus.camera", "com.canva.editor", "com.lightricks.videoleap"
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val aiExecutor = Executors.newSingleThreadExecutor()
    private val started = AtomicBoolean(false)
    private val autoShutdownTriggered = AtomicBoolean(false)

    @Volatile private var appContext: Context? = null
    @Volatile var gameModeActive: Boolean = false; private set
    @Volatile var gameModeSuspended: Boolean = false; private set
    @Volatile var activeGamePackage: String = ""; private set
    @Volatile var screenOff: Boolean = false; private set
    @Volatile var heavyTaskActive: Boolean = false; private set
    @Volatile var activeHeavyPackage: String = ""; private set
    @Volatile var batteryPercent: Int = -1; private set
    @Volatile var isCharging: Boolean = false; private set
    @Volatile var batteryTempC: Float = 0.0f; private set
    @Volatile var thermalLevel: String = "normal"; private set // normal | moderate | high
    @Volatile var pocketOrFaceDown: Boolean = false; private set
    @Volatile var networkGen: String = "wifi"; private set // wifi | 5g | 4g | 3g | 2g | none
    @Volatile var dataSaver4gActive: Boolean = false; private set
    @Volatile var smartChargingSyncReady: Boolean = false; private set
    @Volatile var callOrCameraActive: Boolean = false; private set
    @Volatile var overnightDeepSleep: Boolean = false; private set
    @Volatile var lastTrimReason: String = ""; private set
    @Volatile var hardwarePerfTier: String = "mid"; private set
    @Volatile var oemKillerAggressiveness: String = "normal"; private set
    @Volatile var syncedPerformanceMode: String = "balanced"; private set

    fun updateHardwareProfile(perfTier: String, oemAggressiveness: String) {
        val pt = perfTier.trim().lowercase(Locale.US)
        if (pt in setOf("low", "mid", "high")) {
            hardwarePerfTier = pt
        }
        oemKillerAggressiveness = if (oemAggressiveness.equals("high", ignoreCase = true)) "high" else "normal"
    }

    fun updateSyncedPerformanceMode(mode: String) {
        val m = mode.trim().lowercase(Locale.US)
        if (m in setOf("quiet", "balanced", "performance")) {
            syncedPerformanceMode = m
        }
    }
    @Volatile private var nrOverrideActive: Boolean = false
    @Volatile private var externalCameraOpenCount: Int = 0
    @Volatile private var proxNear: Boolean = false
    @Volatile private var faceDown: Boolean = false
    @Volatile private var lastEmitMs: Long = 0L
    @Volatile private var lastChargingSyncNotifyMs: Long = 0L
    @Volatile private var lastGameExitCandidateMs: Long = 0L
    @Volatile private var pendingGameEnterPkg: String = ""
    @Volatile private var lastA11yEventMs: Long = 0L
    @Volatile private var pendingSavedMirrorTier: String = ""

    private var batteryReceiver: BroadcastReceiver? = null
    private var screenReceiver: BroadcastReceiver? = null
    private var displayInfoCallback: Any? = null
    private var cameraCallback: CameraManager.AvailabilityCallback? = null
    private var sensorManager: SensorManager? = null
    private var proxSensor: Sensor? = null
    private var accelSensor: Sensor? = null
    private var sensorsRegistered = false

    private val gameEnterRunnable = Runnable {
        val ctx = appContext ?: return@Runnable
        val pkg = pendingGameEnterPkg
        if (pkg.isEmpty() || !AppPowerState.isEnabled(ctx) || !isOptEnabled(ctx, OPT_GAME_MODE)) return@Runnable
        if (gameModeActive && activeGamePackage == pkg && gameModeSuspended) return@Runnable
        enterGameModeFullStop(ctx, pkg)
    }

    private val gameExitRunnable = Runnable {
        val ctx = appContext ?: return@Runnable
        if (gameModeActive && lastGameExitCandidateMs > 0L) {
            exitGameModeFullResume(ctx)
        }
    }

    private val usageStatsPollRunnable = object : Runnable {
        override fun run() {
            val ctx = appContext ?: return
            if (!started.get() || screenOff || !AppPowerState.isEnabled(ctx)) return
            val now = System.currentTimeMillis()
            // Only use UsageStats fallback when Accessibility hasn't reported recently
            if (isOptEnabled(ctx, OPT_GAME_MODE) && (now - lastA11yEventMs) > 4_000L) {
                aiExecutor.execute {
                    val fg = queryForegroundPackageUsageStats(ctx)
                    if (!fg.isNullOrEmpty()) {
                        mainHandler.post { onForegroundPackageChanged(ctx, fg, fromUsageStats = true) }
                    }
                }
            }
            mainHandler.postDelayed(this, 2_500L)
        }
    }

    private fun enterGameModeFullStop(ctx: Context, pkg: String) {
        gameModeActive = true
        gameModeSuspended = true
        activeGamePackage = pkg
        lastGameExitCandidateMs = 0L
        AppPowerState.setGameModeSuspended(ctx, true)

        // Step 1: Notify Dart (best-effort 300ms to send encrypted notice to PC)
        mainHandler.post {
            NativeBridge.methodChannel?.invokeMethod(
                "onPhoneGameModeFullStop",
                mapOf("game_package" to pkg)
            )
        }
        // Step 2: After brief grace for PC notice, execute true native full-stop
        mainHandler.postDelayed({
            if (!gameModeSuspended) return@postDelayed
            suspendMirrorForShield(ctx, "Game Mode Full-Stop active")
            try { ctx.stopService(Intent(ctx, PhoneCameraService::class.java)) } catch (_: Exception) {}
            try {
                ctx.startService(Intent(ctx, KeepAliveService::class.java).apply {
                    action = KeepAliveService.ACTION_STOP
                })
            } catch (_: Exception) {
                try { ctx.stopService(Intent(ctx, KeepAliveService::class.java)) } catch (_: Exception) {}
            }
            try {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.cancelAll()
            } catch (_: Exception) {}
        }, 320L)
        emitStateChanged(immediate = true, reason = "game_enter_full_stop")
    }

    private fun exitGameModeFullResume(ctx: Context) {
        mainHandler.removeCallbacks(gameEnterRunnable)
        mainHandler.removeCallbacks(gameExitRunnable)
        pendingGameEnterPkg = ""
        lastGameExitCandidateMs = 0L
        gameModeActive = false
        gameModeSuspended = false
        activeGamePackage = ""
        AppPowerState.setGameModeSuspended(ctx, false)

        // NEVER restart if manual Master Power is OFF or Battery Auto-OFF triggered
        if (!AppPowerState.isEnabled(ctx)) {
            emitStateChanged(immediate = true, reason = "game_exit_master_off")
            return
        }

        restoreMirrorIfNeeded()
        // Restart KeepAliveService safely handling Android 12+ ForegroundServiceStartNotAllowedException
        try {
            ContextCompat.startForegroundService(
                ctx,
                Intent(ctx, KeepAliveService::class.java).apply {
                    action = KeepAliveService.ACTION_START
                    putExtra(KeepAliveService.EXTRA_STATUS, "Reconnecting...")
                }
            )
        } catch (_: Exception) {
            // Gracefully fall back to headless Dart reconnect below
        }
        mainHandler.post {
            NativeBridge.methodChannel?.invokeMethod("onPhoneGameModeResumed", emptyMap<String, Any>())
        }
        emitStateChanged(immediate = true, reason = "game_exit_resume")
    }

    private fun queryForegroundPackageUsageStats(ctx: Context): String? {
        return try {
            val usm = ctx.getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager ?: return null
            val end = System.currentTimeMillis()
            val start = end - 10_000L
            val events = usm.queryEvents(start, end) ?: return null
            val ev = UsageEvents.Event()
            var lastPkg: String? = null
            while (events.hasNextEvent()) {
                events.getNextEvent(ev)
                @Suppress("DEPRECATION")
                if (ev.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND ||
                    (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && ev.eventType == UsageEvents.Event.ACTIVITY_RESUMED)
                ) {
                    if (!ev.packageName.isNullOrEmpty()) {
                        lastPkg = ev.packageName
                    }
                }
            }
            lastPkg
        } catch (_: Exception) {
            null
        }
    }

    private val periodicEvalRunnable = object : Runnable {
        override fun run() {
            val ctx = appContext ?: return
            if (!started.get() || !AppPowerState.isEnabled(ctx)) return
            aiExecutor.execute {
                evaluateNetworkAndDataSaver(ctx)
                evaluateOvernightSleep(ctx)
                evaluateCallAndCameraShield(ctx)
                evaluateMemoryPressure(ctx)
            }
            mainHandler.postDelayed(this, 15_000L)
        }
    }

    private val sensorListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            val ctx = appContext ?: return
            if (!isOptEnabled(ctx, OPT_POCKET_SAVER)) {
                if (pocketOrFaceDown) {
                    pocketOrFaceDown = false
                    emitStateChanged(immediate = false, reason = "pocket_off")
                }
                return
            }
            when (event.sensor.type) {
                Sensor.TYPE_PROXIMITY -> {
                    val maxR = proxSensor?.maximumRange ?: 5f
                    proxNear = event.values[0] < minOf(maxR, 3.0f)
                }
                Sensor.TYPE_ACCELEROMETER -> {
                    // Phone face-down on flat surface: Z gravity strongly negative (< -7.5 m/s^2)
                    faceDown = event.values[2] < -7.5f
                }
            }
            val next = proxNear || faceDown
            if (next != pocketOrFaceDown) {
                pocketOrFaceDown = next
                emitStateChanged(immediate = false, reason = if (next) "pocket_enter" else "pocket_exit")
            }
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    fun isOptEnabled(context: Context, key: String): Boolean {
        return AppPowerState.isBgPrefEnabled(context, key)
    }

    fun setOption(context: Context, key: String, enabled: Boolean): Map<String, Any> {
        if (key in ALL_OPTION_KEYS) {
            AppPowerState.setBgPrefEnabled(context, key, enabled)
            if (key == OPT_GAME_MODE && !enabled && gameModeActive) {
                mainHandler.removeCallbacks(gameExitRunnable)
                gameModeActive = false
                activeGamePackage = ""
                restoreMirrorIfNeeded()
            }
            if (key == OPT_DATA_SAVER_4G) {
                evaluateNetworkAndDataSaver(context)
            }
            if (key == OPT_POCKET_SAVER) {
                if (enabled) registerSensors(context) else unregisterSensors()
            }
            emitStateChanged(immediate = true, reason = "option_changed")
        }
        return getStateMap(context)
    }

    fun shouldSuspendHeavyTasks(context: Context): Boolean {
        if (!AppPowerState.isEnabled(context)) return true
        return gameModeActive ||
            thermalLevel == "high" ||
            overnightDeepSleep ||
            (isOptEnabled(context, OPT_DATA_SAVER_4G) && dataSaver4gActive)
    }

    fun shouldThrottleBackground(): Boolean {
        return gameModeActive ||
            heavyTaskActive ||
            thermalLevel != "normal" ||
            pocketOrFaceDown ||
            callOrCameraActive ||
            overnightDeepSleep
    }

    fun start(context: Context) {
        val ctx = context.applicationContext
        appContext = ctx
        if (!started.compareAndSet(false, true)) return
        autoShutdownTriggered.set(false)

        registerBatteryReceiver(ctx)
        registerScreenReceiver(ctx)
        registerTelephonyDisplayInfo(ctx)
        registerCameraAvailability(ctx)
        if (isOptEnabled(ctx, OPT_POCKET_SAVER)) {
            registerSensors(ctx)
        }
        aiExecutor.execute {
            evaluateNetworkAndDataSaver(ctx)
            evaluateOvernightSleep(ctx)
            evaluateCallAndCameraShield(ctx)
            evaluateMemoryPressure(ctx)
        }
        mainHandler.postDelayed(periodicEvalRunnable, 8_000L)
        mainHandler.postDelayed(usageStatsPollRunnable, 2_500L)
    }

    fun stop(context: Context) {
        started.set(false)
        mainHandler.removeCallbacks(gameEnterRunnable)
        mainHandler.removeCallbacks(gameExitRunnable)
        mainHandler.removeCallbacks(periodicEvalRunnable)
        mainHandler.removeCallbacks(usageStatsPollRunnable)
        unregisterSensors()
        batteryReceiver?.let { r ->
            try { context.applicationContext.unregisterReceiver(r) } catch (_: Exception) {}
        }
        batteryReceiver = null
        screenReceiver?.let { r ->
            try { context.applicationContext.unregisterReceiver(r) } catch (_: Exception) {}
        }
        screenReceiver = null
        unregisterTelephonyDisplayInfo(context.applicationContext)
        cameraCallback?.let { cb ->
            try {
                val cm = context.applicationContext.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
                cm?.unregisterAvailabilityCallback(cb)
            } catch (_: Exception) {}
        }
        cameraCallback = null
    }

    fun onForegroundPackageChanged(
        context: Context,
        packageName: String,
        fromUsageStats: Boolean = false
    ) {
        val ctx = context.applicationContext
        appContext = ctx
        if (!AppPowerState.isEnabled(ctx)) return
        if (!fromUsageStats) {
            lastA11yEventMs = System.currentTimeMillis()
        }
        val pkg = packageName.trim().lowercase(Locale.US)
        if (pkg.isEmpty()) return

        // Opening All Connect explicitly triggers INSTANT game-mode exit & resume!
        if (pkg == ctx.packageName.lowercase(Locale.US)) {
            if (gameModeActive || gameModeSuspended) {
                exitGameModeFullResume(ctx)
            }
            return
        }

        // Ignore transient system / game-helper overlays so volume/quick-settings/Game Space never exit Game Mode
        if (pkg in TRANSIENT_OVERLAY_PACKAGES ||
            pkg.contains("inputmethod") ||
            pkg.contains("keyboard")
        ) {
            return
        }

        val isGame = isOptEnabled(ctx, OPT_GAME_MODE) && isGamePackage(ctx, pkg)
        val isHeavy = !isGame && isOptEnabled(ctx, OPT_HEAVY_TASK) && isHeavyPackage(pkg)

        if (isGame) {
            mainHandler.removeCallbacks(gameExitRunnable)
            lastGameExitCandidateMs = 0L
            if (!gameModeActive || activeGamePackage != pkg) {
                pendingGameEnterPkg = pkg
                mainHandler.removeCallbacks(gameEnterRunnable)
                mainHandler.postDelayed(gameEnterRunnable, GAME_ENTER_DEBOUNCE_MS)
            }
        } else {
            if (pendingGameEnterPkg.isNotEmpty() && !gameModeActive) {
                pendingGameEnterPkg = ""
                mainHandler.removeCallbacks(gameEnterRunnable)
            }
            if (gameModeActive) {
                lastGameExitCandidateMs = System.currentTimeMillis()
                mainHandler.removeCallbacks(gameExitRunnable)
                mainHandler.postDelayed(gameExitRunnable, GAME_EXIT_DEBOUNCE_MS)
            }
        }

        if (isHeavy != heavyTaskActive) {
            heavyTaskActive = isHeavy
            activeHeavyPackage = if (isHeavy) pkg else ""
            if (isHeavy && ScreenCastService.isCasting) {
                ScreenCastService.adaptiveSlowMode = true
            } else if (!isHeavy && thermalLevel == "normal") {
                ScreenCastService.adaptiveSlowMode = false
            }
            emitStateChanged(immediate = false, reason = if (isHeavy) "heavy_enter" else "heavy_exit")
        }
    }

    fun isGamePackage(context: Context, pkg: String): Boolean {
        val low = pkg.lowercase(Locale.US)
        if (KNOWN_GAME_TOKENS.any { low.contains(it) }) return true
        return try {
            val ai = context.packageManager.getApplicationInfo(pkg, 0)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && ai.category == ApplicationInfo.CATEGORY_GAME) {
                true
            } else {
                @Suppress("DEPRECATION")
                (ai.flags and ApplicationInfo.FLAG_IS_GAME) != 0
            }
        } catch (_: PackageManager.NameNotFoundException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    fun isHeavyPackage(pkg: String): Boolean {
        val low = pkg.lowercase(Locale.US)
        return KNOWN_HEAVY_TOKENS.any { low.contains(it) }
    }

    fun onBatteryChanged(
        context: Context,
        percent: Int,
        charging: Boolean,
        tempC: Float
    ) {
        val ctx = context.applicationContext
        batteryPercent = percent
        isCharging = charging
        batteryTempC = tempC

        if (charging && percent > 18) {
            autoShutdownTriggered.set(false)
        }

        // Thermal scaling
        val prevThermal = thermalLevel
        thermalLevel = if (!isOptEnabled(ctx, OPT_THERMAL_GUARD)) {
            "normal"
        } else {
            when {
                tempC >= THERMAL_HIGH_C -> "high"
                tempC >= THERMAL_MOD_C -> "moderate"
                tempC <= 38.5f -> "normal"
                else -> thermalLevel
            }
        }
        if (thermalLevel != prevThermal) {
            when (thermalLevel) {
                "high" -> suspendMirrorForShield(ctx, "Thermal High (${"%.1f".format(tempC)}°C) — pausing heavy tasks")
                "moderate" -> {
                    ScreenCastService.adaptiveSlowMode = true
                    if (ScreenCastService.isCasting) {
                        ScreenCastService.applyCustomProfile(1080, 72, 18)
                    }
                }
                else -> {
                    ScreenCastService.adaptiveSlowMode = false
                    restoreMirrorIfNeeded()
                }
            }
            emitStateChanged(immediate = true, reason = "thermal_$thermalLevel")
        }

        // Smart Charging Fast-Connect (charging + < 38°C + not 4G restricted)
        val nextSmartCharge = isOptEnabled(ctx, OPT_SMART_CHARGING_SYNC) &&
            charging &&
            tempC < SMART_CHARGE_MAX_C &&
            !dataSaver4gActive
        if (nextSmartCharge != smartChargingSyncReady) {
            smartChargingSyncReady = nextSmartCharge
            if (nextSmartCharge) {
                val now = System.currentTimeMillis()
                if (now - lastChargingSyncNotifyMs > 120_000L) {
                    lastChargingSyncNotifyMs = now
                    mainHandler.post {
                        NativeBridge.methodChannel?.invokeMethod(
                            "onSmartChargingSyncReady",
                            mapOf("battery_percent" to percent, "temp_c" to tempC.toDouble())
                        )
                    }
                }
            }
        }

        // STRICT 15% Battery Auto Master-OFF (only when discharging <= 15%)
        if (!charging &&
            percent in 1..15 &&
            isOptEnabled(ctx, OPT_BATTERY_OFF_15) &&
            AppPowerState.isEnabled(ctx) &&
            autoShutdownTriggered.compareAndSet(false, true)
        ) {
            triggerLowBatteryAutoMasterOff(ctx, percent)
        }
    }

    private fun triggerLowBatteryAutoMasterOff(ctx: Context, percent: Int) {
        val msg = "Phone battery hit $percent% — All Connect shutting down automatically to save battery"
        mainHandler.post {
            NativeBridge.methodChannel?.invokeMethod(
                "onPhoneAiBatteryShutdown",
                mapOf("battery_percent" to percent, "message" to msg)
            )
        }
        // Give the encrypted notice 650ms to flush to Laptop before clean full shutdown
        mainHandler.postDelayed({
            AppPowerState.setEnabled(ctx, false)
            KeepAliveService.cancelRestartAlarm(ctx)
            try {
                ctx.stopService(Intent(ctx, ScreenCastService::class.java))
            } catch (_: Exception) {}
            try {
                ctx.stopService(Intent(ctx, PhoneCameraService::class.java))
            } catch (_: Exception) {}
            try {
                NativeBridge.stopAllBackgroundServicesNow(ctx)
            } catch (_: Exception) {}
        }, 650L)
    }

    /**
     * Pure helper determining whether a cellular generation should be data-saved.
     * STRICT CONTRACT: 5G (NR / NR_NSA / NR_ADVANCED) and Wi-Fi are NEVER restricted!
     */
    fun shouldRestrictForNetworkGen(gen: String, saverEnabled: Boolean): Boolean {
        if (!saverEnabled) return false
        return when (gen.lowercase(Locale.US)) {
            "4g", "3g", "2g" -> true
            "5g", "wifi", "ethernet", "none" -> false
            else -> false
        }
    }

    private fun evaluateNetworkAndDataSaver(ctx: Context) {
        val nextGen = detectNetworkGeneration(ctx)
        val saverOn = isOptEnabled(ctx, OPT_DATA_SAVER_4G)
        val nextRestrict = shouldRestrictForNetworkGen(nextGen, saverOn)
        val changed = nextGen != networkGen || nextRestrict != dataSaver4gActive
        networkGen = nextGen
        dataSaver4gActive = nextRestrict

        if (nextRestrict) {
            if (ScreenCastService.currentTier == "4k" || ScreenCastService.adaptiveMaxDim > 1080) {
                if (pendingSavedMirrorTier.isEmpty()) {
                    pendingSavedMirrorTier = ScreenCastService.currentTier
                }
                ScreenCastService.applyCustomProfile(1080, 74, 24)
            }
        } else if (pendingSavedMirrorTier.isNotEmpty() && thermalLevel == "normal" && !gameModeActive) {
            restoreMirrorIfNeeded()
        }

        if (changed) {
            emitStateChanged(immediate = false, reason = "network_$nextGen")
        }
    }

    @Suppress("MissingPermission")
    private fun detectNetworkGeneration(ctx: Context): String {
        return try {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return "none"
            val net = cm.activeNetwork ?: return "none"
            val caps = cm.getNetworkCapabilities(net) ?: return "none"
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            ) {
                return "wifi"
            }
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                return "none"
            }
            if (nrOverrideActive) return "5g"
            val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager ?: return "4g"
            val dataType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try { tm.dataNetworkType } catch (_: SecurityException) { tm.networkType }
            } else {
                @Suppress("DEPRECATION")
                tm.networkType
            }
            when (dataType) {
                TelephonyManager.NETWORK_TYPE_NR -> "5g"
                TelephonyManager.NETWORK_TYPE_LTE -> "4g"
                TelephonyManager.NETWORK_TYPE_HSPAP,
                TelephonyManager.NETWORK_TYPE_HSPA,
                TelephonyManager.NETWORK_TYPE_HSDPA,
                TelephonyManager.NETWORK_TYPE_HSUPA,
                TelephonyManager.NETWORK_TYPE_UMTS,
                TelephonyManager.NETWORK_TYPE_EVDO_0,
                TelephonyManager.NETWORK_TYPE_EVDO_A,
                TelephonyManager.NETWORK_TYPE_EVDO_B,
                TelephonyManager.NETWORK_TYPE_EHRPD -> "3g"
                TelephonyManager.NETWORK_TYPE_EDGE,
                TelephonyManager.NETWORK_TYPE_GPRS,
                TelephonyManager.NETWORK_TYPE_CDMA,
                TelephonyManager.NETWORK_TYPE_1xRTT,
                TelephonyManager.NETWORK_TYPE_IDEN -> "2g"
                else -> "4g"
            }
        } catch (_: Exception) {
            "none"
        }
    }

    private fun evaluateOvernightSleep(ctx: Context) {
        if (!isOptEnabled(ctx, OPT_OVERNIGHT_SLEEP)) {
            if (overnightDeepSleep) {
                overnightDeepSleep = false
                emitStateChanged(immediate = false, reason = "overnight_off")
            }
            return
        }
        val cal = Calendar.getInstance()
        val minutesOfDay = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
        val inWindow = minutesOfDay >= (23 * 60 + 30) || minutesOfDay < (6 * 60 + 30)
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val screenOff = pm?.isInteractive == false
        val nextSleep = inWindow && screenOff
        if (nextSleep != overnightDeepSleep) {
            overnightDeepSleep = nextSleep
            emitStateChanged(immediate = false, reason = if (nextSleep) "overnight_enter" else "overnight_wake")
        }
    }

    private fun evaluateCallAndCameraShield(ctx: Context) {
        if (!isOptEnabled(ctx, OPT_CALL_CAMERA_SHIELD)) {
            if (callOrCameraActive) {
                callOrCameraActive = false
                emitStateChanged(immediate = false, reason = "shield_off")
            }
            return
        }
        val am = ctx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val inComm = am != null && (
            am.mode == AudioManager.MODE_IN_CALL ||
                am.mode == AudioManager.MODE_IN_COMMUNICATION
            )
        val externalCam = externalCameraOpenCount > 0 && !PhoneCameraService.isStreaming
        val next = inComm || externalCam
        if (next != callOrCameraActive) {
            callOrCameraActive = next
            if (next && ScreenCastService.isCasting) {
                ScreenCastService.adaptiveSlowMode = true
            } else if (!next && thermalLevel == "normal" && !heavyTaskActive) {
                ScreenCastService.adaptiveSlowMode = false
            }
            emitStateChanged(immediate = false, reason = if (next) "call_cam_shield_on" else "call_cam_shield_off")
        }
    }

    private fun evaluateMemoryPressure(ctx: Context) {
        try {
            val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return
            val mi = ActivityManager.MemoryInfo()
            am.getMemoryInfo(mi)
            val lowMem = mi.lowMemory || (mi.totalMem > 0L && (mi.availMem.toDouble() / mi.totalMem.toDouble()) < 0.14)
            if (lowMem && !heavyTaskActive) {
                heavyTaskActive = true
                activeHeavyPackage = "low_memory"
                trimCaches(ctx, "low_memory_guard")
            } else if (!lowMem && heavyTaskActive && activeHeavyPackage == "low_memory") {
                heavyTaskActive = false
                activeHeavyPackage = ""
            }
        } catch (_: Exception) {
        }
    }

    fun onTrimMemory(context: Context, level: Int) {
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE) {
            trimCaches(context.applicationContext, "trim_level_$level")
        }
    }

    private fun trimCaches(ctx: Context, reason: String) {
        lastTrimReason = reason
        aiExecutor.execute {
            try {
                val clipDir = File(ctx.cacheDir, "clipboard_images")
                if (clipDir.isDirectory) {
                    clipDir.listFiles()?.sortedByDescending { it.lastModified() }?.drop(2)?.forEach {
                        try { it.delete() } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun suspendMirrorForShield(ctx: Context, message: String) {
        if (ScreenCastService.isCasting) {
            try {
                ctx.startService(
                    Intent(ctx, ScreenCastService::class.java).apply {
                        action = ScreenCastService.ACTION_STOP
                    }
                )
                mainHandler.post {
                    NativeBridge.methodChannel?.invokeMethod(
                        "onScreenCastStatus",
                        mapOf("active" to false, "w" to 0, "h" to 0, "message" to message)
                    )
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun restoreMirrorIfNeeded() {
        val saved = pendingSavedMirrorTier
        if (saved.isNotEmpty()) {
            pendingSavedMirrorTier = ""
            ScreenCastService.setQualityTier(saved)
        }
    }

    private fun registerBatteryReceiver(ctx: Context) {
        val rec = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent == null) return
                val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
                val pct = if (level >= 0) ((level * 100) / scale) else -1
                val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
                val tempTenths = intent.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0)
                val tempC = tempTenths / 10.0f
                if (pct > 0) {
                    onBatteryChanged(ctx, pct, charging, tempC)
                }
            }
        }
        try {
            val filter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
            val sticky = ContextCompat.registerReceiver(ctx, rec, filter, ContextCompat.RECEIVER_EXPORTED)
            batteryReceiver = rec
            sticky?.let { rec.onReceive(ctx, it) }
        } catch (_: Exception) {
        }
    }

    private fun registerScreenReceiver(ctx: Context) {
        val rec = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> {
                        screenOff = false
                        if (overnightDeepSleep) {
                            overnightDeepSleep = false
                            emitStateChanged(immediate = true, reason = "overnight_wake")
                        }
                        if (AppPowerState.isEnabled(ctx) && !AppPowerState.isGameModeSuspended(ctx)) {
                            // <2s fast wake reconnect!
                            NativeBridge.triggerBackgroundReconnect(ctx)
                        }
                        if (isOptEnabled(ctx, OPT_POCKET_SAVER)) {
                            registerSensors(ctx)
                        }
                        mainHandler.removeCallbacks(usageStatsPollRunnable)
                        mainHandler.postDelayed(usageStatsPollRunnable, 2_500L)
                    }
                    Intent.ACTION_SCREEN_OFF -> {
                        screenOff = true
                        mainHandler.removeCallbacks(usageStatsPollRunnable)
                        unregisterSensors()
                        aiExecutor.execute { evaluateOvernightSleep(ctx) }
                    }
                }
            }
        }
        try {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_USER_PRESENT)
            }
            ContextCompat.registerReceiver(ctx, rec, filter, ContextCompat.RECEIVER_EXPORTED)
            screenReceiver = rec
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun registerTelephonyDisplayInfo(ctx: Context) {
        try {
            val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val cb = object : TelephonyCallback(), TelephonyCallback.DisplayInfoListener {
                    override fun onDisplayInfoChanged(info: TelephonyDisplayInfo) {
                        val ov = info.overrideNetworkType
                        nrOverrideActive = (ov == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA ||
                            ov == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED ||
                            info.networkType == TelephonyManager.NETWORK_TYPE_NR)
                        evaluateNetworkAndDataSaver(ctx)
                    }
                }
                tm.registerTelephonyCallback(aiExecutor, cb)
                displayInfoCallback = cb
            } else if (Build.VERSION.SDK_INT == Build.VERSION_CODES.R) {
                val listener = object : PhoneStateListener() {
                    override fun onDisplayInfoChanged(info: TelephonyDisplayInfo) {
                        val ov = info.overrideNetworkType
                        nrOverrideActive = (ov == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA ||
                            ov == TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED ||
                            info.networkType == TelephonyManager.NETWORK_TYPE_NR)
                        evaluateNetworkAndDataSaver(ctx)
                    }
                }
                tm.listen(listener, PhoneStateListener.LISTEN_DISPLAY_INFO_CHANGED)
                displayInfoCallback = listener
            }
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun unregisterTelephonyDisplayInfo(ctx: Context) {
        val cb = displayInfoCallback ?: return
        displayInfoCallback = null
        try {
            val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && cb is TelephonyCallback) {
                tm.unregisterTelephonyCallback(cb)
            } else if (cb is PhoneStateListener) {
                tm.listen(cb, PhoneStateListener.LISTEN_NONE)
            }
        } catch (_: Exception) {
        }
    }

    private fun registerCameraAvailability(ctx: Context) {
        try {
            val cm = ctx.getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
            val cb = object : CameraManager.AvailabilityCallback() {
                override fun onCameraUnavailable(cameraId: String) {
                    if (!PhoneCameraService.isStreaming) {
                        externalCameraOpenCount++
                        evaluateCallAndCameraShield(ctx)
                    }
                }

                override fun onCameraAvailable(cameraId: String) {
                    if (externalCameraOpenCount > 0) externalCameraOpenCount--
                    evaluateCallAndCameraShield(ctx)
                }
            }
            cm.registerAvailabilityCallback(cb, mainHandler)
            cameraCallback = cb
        } catch (_: Exception) {
        }
    }

    private fun registerSensors(ctx: Context) {
        if (sensorsRegistered) return
        try {
            val sm = ctx.getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
            sensorManager = sm
            proxSensor = sm.getDefaultSensor(Sensor.TYPE_PROXIMITY)
            accelSensor = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            proxSensor?.let { sm.registerListener(sensorListener, it, SensorManager.SENSOR_DELAY_NORMAL) }
            accelSensor?.let { sm.registerListener(sensorListener, it, SensorManager.SENSOR_DELAY_NORMAL) }
            sensorsRegistered = true
        } catch (_: Exception) {
        }
    }

    private fun unregisterSensors() {
        if (!sensorsRegistered) return
        try {
            sensorManager?.unregisterListener(sensorListener)
        } catch (_: Exception) {
        }
        sensorsRegistered = false
        pocketOrFaceDown = false
    }

    fun getStateMap(context: Context): Map<String, Any> {
        val opts = HashMap<String, Boolean>()
        for (k in ALL_OPTION_KEYS) {
            opts[k] = isOptEnabled(context, k)
        }
        return mapOf(
            "phone_game_mode" to gameModeActive,
            "game_mode_suspended" to gameModeSuspended,
            "screen_off" to screenOff,
            "active_game_package" to activeGamePackage,
            "heavy_task_active" to heavyTaskActive,
            "active_heavy_package" to activeHeavyPackage,
            "battery_percent" to batteryPercent,
            "is_charging" to isCharging,
            "battery_temp_c" to batteryTempC.toDouble(),
            "thermal_level" to thermalLevel,
            "pocket_power_saver_active" to pocketOrFaceDown,
            "network_gen" to networkGen,
            "data_saver_4g_active" to dataSaver4gActive,
            "five_g_unrestricted" to (networkGen == "5g" || networkGen == "wifi"),
            "smart_charging_sync_ready" to smartChargingSyncReady,
            "call_camera_shield_active" to callOrCameraActive,
            "overnight_deep_sleep" to overnightDeepSleep,
            "last_trim_reason" to lastTrimReason,
            "hardware_perf_tier" to hardwarePerfTier,
            "oem_killer_aggressiveness" to oemKillerAggressiveness,
            "synced_performance_mode" to syncedPerformanceMode,
            "options" to opts
        )
    }

    private fun emitStateChanged(immediate: Boolean, reason: String) {
        val ctx = appContext ?: return
        val now = System.currentTimeMillis()
        if (!immediate && now - lastEmitMs < 1500L) return
        lastEmitMs = now
        val map = getStateMap(ctx) + mapOf("reason" to reason)
        mainHandler.post {
            NativeBridge.methodChannel?.invokeMethod("onPhoneAiStateChanged", map)
        }
    }
}
