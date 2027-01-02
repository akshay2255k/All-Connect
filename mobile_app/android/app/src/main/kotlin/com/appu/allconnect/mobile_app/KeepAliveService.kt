package com.appu.allconnect.mobile_app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.Executors

class KeepAliveService : Service() {

    companion object {
        const val CHANNEL_ID = "all_connect_keep_alive"
        const val TRANSFER_PROGRESS_CHANNEL_ID = "all_connect_transfer_progress"
        const val TRANSFER_DONE_CHANNEL_ID = "all_connect_transfer_done"
        const val BATTERY_ALERTS_CHANNEL_ID = "all_connect_battery_alerts"

        const val NOTIF_ID = 1001
        const val TRANSFER_PROGRESS_NOTIF_ID = 1002
        const val TRANSFER_DONE_NOTIF_ID = 1003
        const val BATTERY_ALERT_NOTIF_ID = 1004

        const val ACTION_START = "all_connect.ACTION_START"
        const val ACTION_KEEP_ALIVE_RESTART = "all_connect.ACTION_KEEP_ALIVE_RESTART"
        const val ACTION_UPDATE = "all_connect.ACTION_UPDATE"
        const val ACTION_STOP = "all_connect.ACTION_STOP"
        const val ACTION_SYNC_CLIPBOARD = "all_connect.ACTION_SYNC_CLIPBOARD"
        const val ACTION_SEND_FILES = "all_connect.ACTION_SEND_FILES"
        const val ACTION_RECEIVE_FILES = "all_connect.ACTION_RECEIVE_FILES"
        const val ACTION_DOWNLOAD_FILES_HTTP = "all_connect.ACTION_DOWNLOAD_FILES_HTTP"
        const val ACTION_CANCEL_TRANSFER = "all_connect.ACTION_CANCEL_TRANSFER"
        const val ACTION_HANDOFF_LINK = "all_connect.ACTION_HANDOFF_LINK"

        const val EXTRA_STATUS = "status"
        const val EXTRA_FILE_URIS = "file_uris"
        const val EXTRA_BATCH_ID = "batch_id"
        const val EXTRA_HANDOFF_URL = "handoff_url"
        const val EXTRA_PATHS = "paths"
        const val EXTRA_BASE_URL = "base_url"
        const val EXTRA_DEVICE_ID = "device_id"
        const val EXTRA_SHARED_KEY = "shared_key"
        const val EXTRA_PC_NAME = "pc_name"

        @Volatile
        private var runningInstance: KeepAliveService? = null

        fun currentInstance(): KeepAliveService? = runningInstance

        fun scheduleRestartAlarm(context: Context, delayMs: Long = 1500L) {
            val appCtx = context.applicationContext
            if (!AppPowerState.isEnabled(appCtx)) return
            try {
                val am = appCtx.getSystemService(Context.ALARM_SERVICE) as? android.app.AlarmManager ?: return
                val intent = Intent(appCtx, BootReceiver::class.java).apply {
                    action = ACTION_KEEP_ALIVE_RESTART
                }
                val pi = PendingIntent.getBroadcast(
                    appCtx,
                    9015,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                val triggerAt = System.currentTimeMillis() + delayMs.coerceAtLeast(1000L)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am.setAndAllowWhileIdle(android.app.AlarmManager.RTC_WAKEUP, triggerAt, pi)
                } else {
                    am.set(android.app.AlarmManager.RTC_WAKEUP, triggerAt, pi)
                }
            } catch (_: Exception) {
            }
        }

        fun cancelRestartAlarm(context: Context) {
            try {
                val appCtx = context.applicationContext
                val am = appCtx.getSystemService(Context.ALARM_SERVICE) as? android.app.AlarmManager ?: return
                val intent = Intent(appCtx, BootReceiver::class.java).apply {
                    action = ACTION_KEEP_ALIVE_RESTART
                }
                val pi = PendingIntent.getBroadcast(
                    appCtx,
                    9015,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                am.cancel(pi)
            } catch (_: Exception) {
            }
        }

        @Volatile
        var onClipboardCaptured: ((String) -> Unit)? = null

        @Volatile
        var onClipboardImageCaptured: ((String) -> Unit)? = null

        @Volatile
        var onLinkShared: ((String) -> Unit)? = null

        @Volatile
        var pendingSharedLink: String? = null

        @Volatile
        var onTransferProgress: ((Map<String, Any>) -> Unit)? = null

        @Volatile
        var onNetworkChanged: ((String) -> Unit)? = null

        @Volatile
        var onBackgroundReconnectTick: (() -> Unit)? = null

        @Volatile
        var lastTransferEvent: Map<String, Any>? = null

        @Volatile
        private var peakBatchId: String = ""

        @Volatile
        private var peakSpeedMBps: Double = 0.0

        @Volatile
        private var lastPcWriteMs: Long = 0L

        @Volatile
        private var lastCapturedText: String = ""

        @Volatile
        private var lastCapturedImageHash: String = ""

        @Volatile
        private var lastReaderLaunchMs: Long = 0L

        @JvmStatic
        fun markWrittenFromPc() {
            lastPcWriteMs = System.currentTimeMillis()
        }

        fun isRecentlyWrittenFromPc(): Boolean {
            return System.currentTimeMillis() - lastPcWriteMs < 2500L
        }

        @JvmStatic
        fun detectActiveTransport(context: Context): String {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                return ""
            }
            return try {
                val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                    ?: return "none"
                val net = cm.activeNetwork ?: return "none"
                val caps = cm.getNetworkCapabilities(net) ?: return "none"
                when {
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "wifi"
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "wifi"
                    else -> "none"
                }
            } catch (_: Exception) {
                "none"
            }
        }

        fun writeClipboardFromPc(context: Context, text: String): Boolean {
            if (!AppPowerState.isEnabled(context)) return false
            return try {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                lastPcWriteMs = System.currentTimeMillis()
                lastCapturedText = text
                cm.setPrimaryClip(ClipData.newPlainText("All Connect", text))
                true
            } catch (_: Exception) {
                false
            }
        }

        private fun sha256Hex(bytes: ByteArray): String {
            return try {
                val md = MessageDigest.getInstance("SHA-256")
                md.digest(bytes).joinToString("") { "%02x".format(it) }
            } catch (_: Exception) {
                bytes.size.toString()
            }
        }

        fun writeClipboardImageFromPc(context: Context, imageB64: String): Boolean {
            if (!AppPowerState.isEnabled(context) || imageB64.isBlank()) return false
            return try {
                val raw = Base64.decode(imageB64, Base64.DEFAULT)
                val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size) ?: return false
                val dir = File(context.cacheDir, "clipboard_images")
                if (!dir.exists()) dir.mkdirs()

 // 
                dir.listFiles()?.sortedByDescending { it.lastModified() }?.drop(4)?.forEach {
                    try {
                        it.delete()
                    } catch (_: Exception) {
                    }
                }

                val outFile = File(dir, "clip_${System.currentTimeMillis()}.png")
                FileOutputStream(outFile).use { fos ->
                    bmp.compress(Bitmap.CompressFormat.PNG, 100, fos)
                }

                val authority = "${context.packageName}.fileprovider"
                val contentUri = FileProvider.getUriForFile(context, authority, outFile)
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                lastPcWriteMs = System.currentTimeMillis()
                lastCapturedImageHash = sha256Hex(raw)
                cm.setPrimaryClip(ClipData.newUri(context.contentResolver, "All Connect Image", contentUri))
                true
            } catch (_: Exception) {
                false
            }
        }

        fun showBatteryAlertNotification(context: Context, title: String, body: String) {
            if (!AppPowerState.isEnabled(context)) return
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                    nm.getNotificationChannel(BATTERY_ALERTS_CHANNEL_ID) == null
                ) {
                    val ch = NotificationChannel(
                        BATTERY_ALERTS_CHANNEL_ID,
                        "Smart Battery Alerts",
                        NotificationManager.IMPORTANCE_DEFAULT
                    ).apply {
                        description = "Alerts when laptop battery is full or low"
                    }
                    nm.createNotificationChannel(ch)
                }

                val openIntent = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                }
                val openPending = PendingIntent.getActivity(
                    context,
                    22,
                    openIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                val notif = NotificationCompat.Builder(context, BATTERY_ALERTS_CHANNEL_ID)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setSmallIcon(R.mipmap.ic_launcher)
                    .setAutoCancel(true)
                    .setContentIntent(openPending)
                    .build()
                nm.notify(BATTERY_ALERT_NOTIF_ID, notif)
            } catch (_: Exception) {
            }
        }

        fun deliverCapturedClipboard(text: String) {
            if (text.isEmpty() || text == lastCapturedText) return
            if (isRecentlyWrittenFromPc()) return
            lastCapturedText = text
            Handler(Looper.getMainLooper()).post {
                onClipboardCaptured?.invoke(text)
            }
        }

        fun tryReadClipboardDirect(context: Context): Boolean {
            if (!AppPowerState.isEnabled(context)) return false
            if (!AppPowerState.isBgPrefEnabled(context, "bg_auto_copy")) return false
            if (isRecentlyWrittenFromPc()) return false
            return try {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                val clip = cm.primaryClip
                if (clip != null && clip.itemCount > 0) {
                    val item = clip.getItemAt(0)
                    val uri = item.uri
                    val mimeType = if (uri != null) context.contentResolver.getType(uri) else null
                    val isImage = (mimeType?.startsWith("image/", ignoreCase = true) == true) ||
                        (uri != null && clip.description?.hasMimeType("image/*") == true)
                    if (isImage && uri != null) {
                        val b64 = readImageUriCompressedB64(context, uri)
                        if (!b64.isNullOrEmpty()) {
                            return true
                        }
                    }

                    val directText = item.text?.toString() ?: ""
                    if (directText.isNotEmpty()) {
                        if (directText != lastCapturedText) {
                            deliverCapturedClipboard(directText)
                        }
                        return true
                    }

                    // Avoid coerceToText on non-text content URIs (prevents "unable to be received from content URI" warning)
                    val canReadAsText = uri == null || (mimeType?.startsWith("text/", ignoreCase = true) == true)
                    if (canReadAsText) {
                        val text = item.coerceToText(context)?.toString() ?: ""
                        if (text.isNotEmpty()) {
                            if (text != lastCapturedText) {
                                deliverCapturedClipboard(text)
                            }
                            return true
                        }
                    }
                }
                false
            } catch (_: Exception) {
                false
            }
        }

        private fun readImageUriCompressedB64(context: Context, uri: Uri): String? {
            return try {
                val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    ?: return null
                if (bytes.isEmpty() || bytes.size > 20 * 1024 * 1024) return null
                val rawBmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
                val maxDim = 1600f
                val scale = minOf(
                    maxDim / rawBmp.width.coerceAtLeast(1),
                    maxDim / rawBmp.height.coerceAtLeast(1),
                    1.0f
                )
                val scaled = if (scale < 0.99f) {
                    Bitmap.createScaledBitmap(
                        rawBmp,
                        (rawBmp.width * scale).toInt().coerceAtLeast(1),
                        (rawBmp.height * scale).toInt().coerceAtLeast(1),
                        true
                    )
                } else {
                    rawBmp
                }
                val baos = ByteArrayOutputStream()
                scaled.compress(Bitmap.CompressFormat.JPEG, 85, baos)
                val compressed = baos.toByteArray()
                val hash = sha256Hex(compressed)
                if (hash == lastCapturedImageHash) return ""
                lastCapturedImageHash = hash
                val b64 = Base64.encodeToString(compressed, Base64.NO_WRAP)
                Handler(Looper.getMainLooper()).post {
                    onClipboardImageCaptured?.invoke(b64)
                }
                b64
            } catch (_: Exception) {
                null
            }
        }

        fun requestClipboardRead(context: Context, forceActivity: Boolean = false) {
            if (!AppPowerState.isEnabled(context)) return
            if (!AppPowerState.isBgPrefEnabled(context, "bg_auto_copy")) return
            if (isRecentlyWrittenFromPc()) return
            if (!forceActivity && tryReadClipboardDirect(context)) {
                return
            }
            if (!forceActivity && !AppPowerState.isBgPrefEnabled(context, "bg_overlay_copy")) {
                return
            }

            val now = System.currentTimeMillis()
            if (!forceActivity && now - lastReaderLaunchMs < 700L) return
            lastReaderLaunchMs = now

            val canOverlay =
                Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context)
            if (!forceActivity && !canOverlay) return

            try {
                val intent = Intent(context, ClipboardReaderActivity::class.java).apply {
                    addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_NO_ANIMATION or
                            Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                    )
                }
                context.startActivity(intent)
            } catch (_: Exception) {
            }
        }
    }

    private var wifiLock: WifiManager.WifiLock? = null
    private var clipboardManager: ClipboardManager? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var lastTransportType: Int = -1
    @Volatile
    private var lastActiveNetworkHandle: Long = -1L
    @Volatile
    private var lastTransportCategory: String = ""
    private var logProcess: Process? = null
    private var logThread: Thread? = null
    private val transferExecutor = Executors.newSingleThreadExecutor()
    private val screenshotExecutor = Executors.newSingleThreadExecutor()

    @Volatile
    private var isRunning = false

    @Volatile
    private var isForegroundStarted = false

    @Volatile
    private var lastTriggerMs: Long = 0L

    private var currentStatus = "Background sync active"
    private val mainHandler = Handler(Looper.getMainLooper())

    private fun getActiveTransportName(): String {
        val detected = detectActiveTransport(this)
        if (detected.isNotEmpty()) {
            return detected
        }
        return when (lastTransportType) {
            2 -> "cellular"
            1, 3 -> "wifi"
            else -> "none"
        }
    }

    private val networkNotifyRunnable = Runnable {
        if (isRunning && AppPowerState.isEnabled(this)) {
            onNetworkChanged?.invoke(getActiveTransportName())
        }
    }

    private val directPollRunnable = object : Runnable {
        override fun run() {
            if (!isRunning || !AppPowerState.isEnabled(this@KeepAliveService)) return
            if (NativeBridge.isActivityForeground && !PhoneAdaptiveAiEngine.gameModeActive) {
                tryReadClipboardDirect(this@KeepAliveService)
            }
            val delay = when {
                PhoneAdaptiveAiEngine.shouldThrottleBackground() -> 4500L
                PhoneAdaptiveAiEngine.syncedPerformanceMode == "quiet" ||
                    PhoneAdaptiveAiEngine.hardwarePerfTier == "low" -> 3200L
                PhoneAdaptiveAiEngine.syncedPerformanceMode == "performance" -> 1000L
                else -> 1500L
            }
            mainHandler.postDelayed(this, delay)
        }
    }

    private var bgReconnectWakeLock: PowerManager.WakeLock? = null

    private fun acquireBgReconnectWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            if (bgReconnectWakeLock == null) {
                bgReconnectWakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "AllConnect:BgReconnect"
                ).apply {
                    setReferenceCounted(false)
                }
            }
            val lockMs = when {
                PhoneAdaptiveAiEngine.syncedPerformanceMode == "quiet" ||
                    PhoneAdaptiveAiEngine.hardwarePerfTier == "low" -> 12_000L
                PhoneAdaptiveAiEngine.oemKillerAggressiveness == "high" -> 18_000L
                else -> 15_000L
            }
            bgReconnectWakeLock?.acquire(lockMs)
        } catch (_: Exception) {
        }
    }

    private val reconnectTickRunnable = object : Runnable {
        override fun run() {
            if (!isRunning ||
                !AppPowerState.isEnabled(this@KeepAliveService) ||
                AppPowerState.isGameModeSuspended(this@KeepAliveService)
            ) return
            if (!PhoneAdaptiveAiEngine.overnightDeepSleep && !PhoneAdaptiveAiEngine.gameModeActive) {
                acquireBgReconnectWakeLock()
                NativeBridge.triggerBackgroundReconnect(this@KeepAliveService)
            }
            val delay = when {
                PhoneAdaptiveAiEngine.overnightDeepSleep -> 90_000L
                PhoneAdaptiveAiEngine.screenOff -> 45_000L
                PhoneAdaptiveAiEngine.pocketOrFaceDown -> 45_000L
                PhoneAdaptiveAiEngine.gameModeActive -> 35_000L
                PhoneAdaptiveAiEngine.syncedPerformanceMode == "quiet" -> 30_000L
                PhoneAdaptiveAiEngine.oemKillerAggressiveness == "high" -> 15_000L
                PhoneAdaptiveAiEngine.syncedPerformanceMode == "performance" -> 12_000L
                else -> 20_000L
            }
            mainHandler.postDelayed(this, delay)
        }
    }

    private val clipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!AppPowerState.isEnabled(this) || AppPowerState.isGameModeSuspended(this)) return@OnPrimaryClipChangedListener
        if (PhoneAdaptiveAiEngine.gameModeActive) return@OnPrimaryClipChangedListener
        if (!AppPowerState.isBgPrefEnabled(this, "bg_auto_copy")) return@OnPrimaryClipChangedListener
        if (isRecentlyWrittenFromPc()) return@OnPrimaryClipChangedListener
        if (!tryReadClipboardDirect(this)) {
            requestClipboardRead(this)
        }
    }

    private var bluetoothReceiver: android.content.BroadcastReceiver? = null
    private val btReconnectRunnable = object : Runnable {
        override fun run() {
            if (!isRunning || !AppPowerState.isEnabled(this@KeepAliveService)) return
            // STRICT Call-Time BT Lock: never probe/reconnect BT profiles during an active call!
            if (!PhoneCallMonitor.isInCall()) {
                if (!PhoneCompanionController.isBluetoothHfpConnected(this@KeepAliveService)) {
                    PhoneCompanionController.reconnectPcBluetoothProfiles(this@KeepAliveService, force = false)
                }
                NativeBridge.notifyBluetoothStateChanged(this@KeepAliveService)
            }
            mainHandler.postDelayed(this, 45_000L)
        }
    }

    private fun registerBluetoothWatcher() {
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (!AppPowerState.isEnabled(this@KeepAliveService)) return
                val act = intent?.action ?: return
                if (act == android.bluetooth.BluetoothAdapter.ACTION_STATE_CHANGED) {
                    val state = intent.getIntExtra(
                        android.bluetooth.BluetoothAdapter.EXTRA_STATE,
                        android.bluetooth.BluetoothAdapter.ERROR
                    )
                    if (state == android.bluetooth.BluetoothAdapter.STATE_ON) {
                        startRfcommHotspotServer()
                        mainHandler.postDelayed({
                            PhoneCompanionController.reconnectPcBluetoothProfiles(this@KeepAliveService, force = true)
                            NativeBridge.notifyBluetoothStateChanged(this@KeepAliveService)
                        }, 1500L)
                    } else if (state == android.bluetooth.BluetoothAdapter.STATE_OFF) {
                        stopRfcommHotspotServer()
                        NativeBridge.notifyBluetoothStateChanged(this@KeepAliveService)
                    }
                } else if (act == android.bluetooth.BluetoothDevice.ACTION_ACL_CONNECTED) {
                    mainHandler.postDelayed({
                        NativeBridge.notifyBluetoothStateChanged(this@KeepAliveService)
                    }, 800L)
                } else if (act == android.bluetooth.BluetoothDevice.ACTION_ACL_DISCONNECTED ||
                    act == android.bluetooth.BluetoothDevice.ACTION_BOND_STATE_CHANGED
                ) {
                    mainHandler.postDelayed({
                        if (!PhoneCallMonitor.isInCall()) {
                            PhoneCompanionController.reconnectPcBluetoothProfiles(this@KeepAliveService, force = true)
                            NativeBridge.notifyBluetoothStateChanged(this@KeepAliveService)
                        }
                    }, 2500L)
                }
            }
        }
        try {
            val filter = android.content.IntentFilter().apply {
                addAction(android.bluetooth.BluetoothAdapter.ACTION_STATE_CHANGED)
                addAction(android.bluetooth.BluetoothDevice.ACTION_ACL_CONNECTED)
                addAction(android.bluetooth.BluetoothDevice.ACTION_ACL_DISCONNECTED)
                addAction(android.bluetooth.BluetoothDevice.ACTION_BOND_STATE_CHANGED)
            }
            ContextCompat.registerReceiver(this, receiver, filter, ContextCompat.RECEIVER_EXPORTED)
            bluetoothReceiver = receiver
        } catch (_: Exception) {
        }
    }

    private var volumeReceiver: android.content.BroadcastReceiver? = null

    private fun registerVolumeWatcher() {
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (!AppPowerState.isEnabled(this@KeepAliveService)) return
                PhoneMediaController.notifyStateChanged(this@KeepAliveService, immediate = false)
            }
        }
        try {
            val filter = android.content.IntentFilter().apply {
                addAction("android.media.VOLUME_CHANGED_ACTION")
                addAction(android.media.AudioManager.RINGER_MODE_CHANGED_ACTION)
            }
            ContextCompat.registerReceiver(this, receiver, filter, ContextCompat.RECEIVER_EXPORTED)
            volumeReceiver = receiver
        } catch (_: Exception) {
        }
    }

    private var audioSessionReceiver: BroadcastReceiver? = null

    private fun registerAudioSessionWatcher() {
        if (audioSessionReceiver != null) return
        val filter = IntentFilter().apply {
            addAction(android.media.audiofx.AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION)
            addAction(android.media.audiofx.AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION)
        }
        val rec = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val act = intent?.action ?: return
                val sessionId = intent.getIntExtra(
                    android.media.audiofx.AudioEffect.EXTRA_AUDIO_SESSION,
                    -1
                )
                if (sessionId <= 0) return
                when (act) {
                    android.media.audiofx.AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION ->
                        VolumeBoosterEngine.attachControlSession(this@KeepAliveService, sessionId)
                    android.media.audiofx.AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION ->
                        VolumeBoosterEngine.detachControlSession(sessionId)
                }
            }
        }
        try {
            androidx.core.content.ContextCompat.registerReceiver(
                this,
                rec,
                filter,
                androidx.core.content.ContextCompat.RECEIVER_EXPORTED
            )
            audioSessionReceiver = rec
        } catch (_: Exception) {
        }
    }

    override fun onCreate() {
        super.onCreate()
        runningInstance = this
        if (!AppPowerState.isEnabled(this)) {
            isRunning = false
            return
        }
        // Guarantee headless Flutter engine boots even on direct OS START_STICKY restarts.
        NativeBridge.getOrCreateEngine(applicationContext)
        isRunning = true
        createNotificationChannels()
        acquireWifiLock()
        registerNetworkWatcher()
        registerWifiWatcher()
        registerSignalWatcher()
        registerBluetoothWatcher()
        startRfcommHotspotServer()
        registerVolumeWatcher()
        registerAudioSessionWatcher()
        registerScreenshotWatcher()
        VolumeBoosterEngine.reapplyIfActive(this)
        PhoneMediaController.attachSessionListener(this)
        clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboardManager?.addPrimaryClipChangedListener(clipListener)
        PhoneCallMonitor.start(this)
        PhoneAdaptiveAiEngine.start(this)
        mainHandler.postDelayed(directPollRunnable, 1200L)
        mainHandler.postDelayed(reconnectTickRunnable, 8_000L)
        mainHandler.postDelayed(btReconnectRunnable, 5_000L)
        startLogcatClipboardWatcher()
    }

    private var wifiReceiver: android.content.BroadcastReceiver? = null
    private var signalCallback: Any? = null
    private var lastSignalNotifyMs: Long = 0L

    @Volatile
    private var rfcommServerThread: Thread? = null
    @Volatile
    private var rfcommServerSocket: android.bluetooth.BluetoothServerSocket? = null
    @Volatile
    private var rfcommStopping: Boolean = false

    private fun registerWifiWatcher() {
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (!AppPowerState.isEnabled(this@KeepAliveService)) return
                if (intent?.action == android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION) {
                    mainHandler.post {
                        NativeBridge.methodChannel?.invokeMethod("onNetworkChanged", null)
                    }
                }
            }
        }
        try {
            ContextCompat.registerReceiver(
                this,
                receiver,
                android.content.IntentFilter(android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION),
                ContextCompat.RECEIVER_EXPORTED
            )
            wifiReceiver = receiver
        } catch (_: Exception) {
        }
    }

    private fun registerSignalWatcher() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        try {
            val tm = getSystemService(Context.TELEPHONY_SERVICE) as? android.telephony.TelephonyManager ?: return
            val cb = object : android.telephony.TelephonyCallback(),
                android.telephony.TelephonyCallback.SignalStrengthsListener {
                override fun onSignalStrengthsChanged(signalStrength: android.telephony.SignalStrength) {
                    if (!AppPowerState.isEnabled(this@KeepAliveService)) return
                    val now = System.currentTimeMillis()
                    if (now - lastSignalNotifyMs < 4000L) return
                    lastSignalNotifyMs = now
                    mainHandler.post {
                        NativeBridge.methodChannel?.invokeMethod("onNetworkChanged", null)
                    }
                }
            }
            tm.registerTelephonyCallback(mainExecutor, cb)
            signalCallback = cb
        } catch (_: Exception) {
        }
    }

    private fun startRfcommHotspotServer() {
        if (rfcommServerThread?.isAlive == true) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            ContextCompat.checkSelfPermission(this, android.Manifest.permission.BLUETOOTH_CONNECT) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val bm = getSystemService(Context.BLUETOOTH_SERVICE) as? android.bluetooth.BluetoothManager ?: return
        val adapter = bm.adapter ?: return
        if (!adapter.isEnabled) return
        rfcommStopping = false
        val t = Thread({
            val uuid = java.util.UUID.fromString("8f3e6c1d-4b2a-4d7e-9a15-7c8b9e0f1a2c")
            try {
                @Suppress("MissingPermission")
                val srv = adapter.listenUsingRfcommWithServiceRecord("AllConnectHotspot", uuid)
                rfcommServerSocket = srv
                while (!rfcommStopping && isRunning) {
                    val sock = try {
                        srv.accept()
                    } catch (_: Exception) {
                        break
                    } ?: break
                    try {
                        sock.use { s ->
                            val br = s.inputStream.bufferedReader(Charsets.UTF_8)
                            val line = br.readLine() ?: return@use
                            val reply = handleRfcommHotspotCommand(line)
                            s.outputStream.write((reply + "\n").toByteArray(Charsets.UTF_8))
                            s.outputStream.flush()
                        }
                    } catch (_: Exception) {
                    }
                }
            } catch (_: Exception) {
            }
        }, "AllConnectRfcommHotspot").apply { isDaemon = true }
        rfcommServerThread = t
        t.start()
    }

    private fun stopRfcommHotspotServer() {
        rfcommStopping = true
        try {
            rfcommServerSocket?.close()
        } catch (_: Exception) {
        }
        rfcommServerSocket = null
        rfcommServerThread = null
    }

    private fun handleRfcommHotspotCommand(rawLine: String): String {
        return try {
            val req = org.json.JSONObject(rawLine)
            if (req.optString("cmd") != "enable_hotspot") {
                return org.json.JSONObject(mapOf("ok" to false, "message" to "Unknown command")).toString()
            }
            val ts = req.optLong("ts", 0L)
            val sig = req.optString("sig", "").trim().lowercase()
            val nowSec = System.currentTimeMillis() / 1000L
            if (kotlin.math.abs(nowSec - ts) > 180L) {
                return org.json.JSONObject(mapOf("ok" to false, "message" to "Expired timestamp")).toString()
            }
            val cfg = TurboTransferEngine.loadConfig(this)
                ?: return org.json.JSONObject(mapOf("ok" to false, "message" to "Not paired")).toString()
            val keyBytes = android.util.Base64.decode(cfg.sharedKeyB64, android.util.Base64.DEFAULT)
            val mac = javax.crypto.Mac.getInstance("HmacSHA256").apply {
                init(javax.crypto.spec.SecretKeySpec(keyBytes, "HmacSHA256"))
            }
            val expected = mac.doFinal("enable_hotspot\n$ts".toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it) }
            if (!java.security.MessageDigest.isEqual(
                    expected.toByteArray(Charsets.UTF_8),
                    sig.toByteArray(Charsets.UTF_8)
                )
            ) {
                return org.json.JSONObject(mapOf("ok" to false, "message" to "Invalid signature")).toString()
            }

            val km = getSystemService(Context.KEYGUARD_SERVICE) as? android.app.KeyguardManager
            if (km?.isKeyguardLocked == true) {
                val pi = PendingIntent.getActivity(
                    this,
                    4412,
                    Intent(android.provider.Settings.ACTION_WIRELESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                val notif = NotificationCompat.Builder(this, CHANNEL_ID)
                    .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
                    .setContentTitle("PC requested Mobile Hotspot")
                    .setContentText("Tap to turn ON Mobile Hotspot")
                    .setPriority(NotificationCompat.PRIORITY_HIGH)
                    .setAutoCancel(true)
                    .setContentIntent(pi)
                    .build()
                (getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.notify(4412, notif)
                return org.json.JSONObject(
                    mapOf("ok" to false, "locked" to true, "message" to "Unlock phone & tap notification to enable Hotspot")
                ).toString()
            }

            if (!PhoneCompanionController.isHotspotEnabled(this)) {
                PhoneCompanionController.toggleQuickSetting(this, "hotspot")
            }
            val ssid = PhoneCompanionController.getHotspotSsid(this)
            org.json.JSONObject(mapOf("ok" to true, "ssid" to ssid)).toString()
        } catch (e: Exception) {
            org.json.JSONObject(mapOf("ok" to false, "message" to (e.message ?: "Error"))).toString()
        }
    }

    private fun scheduleNetworkNotify() {
        mainHandler.removeCallbacks(networkNotifyRunnable)
        mainHandler.postDelayed(networkNotifyRunnable, 200L)
    }

    private fun handleConnectivityUpdate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val cm = connectivityManager
                ?: (getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)
                ?: return
            val net = cm.activeNetwork
            val handle = if (net != null) net.networkHandle else -1L
            val transport = detectActiveTransport(this)
            if (handle != lastActiveNetworkHandle || transport != lastTransportCategory) {
                lastActiveNetworkHandle = handle
                lastTransportCategory = transport
                lastTransportType = when (transport) {
                    "wifi" -> 1
                    "cellular" -> 2
                    else -> 0
                }
                scheduleNetworkNotify()
            }
        } catch (_: Exception) {
        }
    }

    private var screenshotObserver: ContentObserver? = null
    @Volatile
    private var lastScreenshotUri: String = ""

    private fun hasMediaImagesAccess(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && Environment.isExternalStorageManager()) {
                return true
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.READ_MEDIA_IMAGES
                ) == PackageManager.PERMISSION_GRANTED
            } else {
                ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.READ_EXTERNAL_STORAGE
                ) == PackageManager.PERMISSION_GRANTED
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun registerScreenshotWatcher() {
        if (screenshotObserver != null) return
        try {
            val obs = object : ContentObserver(mainHandler) {
                override fun onChange(selfChange: Boolean, uri: Uri?) {
                    if (!isRunning ||
                        !AppPowerState.isEnabled(this@KeepAliveService) ||
                        PhoneAdaptiveAiEngine.shouldSuspendHeavyTasks(this@KeepAliveService) ||
                        !AppPowerState.isBgPrefEnabled(this@KeepAliveService, "bg_auto_copy")
                    ) {
                        return
                    }
                    if (!hasMediaImagesAccess()) return
                    // Wait 350ms for Android MediaStore to finish flushing the screenshot file
                    mainHandler.postDelayed({
                        try {
                            screenshotExecutor.execute {
                                inspectAndEmitLatestScreenshot(attempt = 1)
                            }
                        } catch (_: Exception) {
                        }
                    }, 350L)
                }
            }
            contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                obs
            )
            screenshotObserver = obs
        } catch (_: Exception) {
        }
    }

    private fun inspectAndEmitLatestScreenshot(attempt: Int) {
        if (!isRunning || !AppPowerState.isEnabled(this) || !hasMediaImagesAccess()) return
        try {
            val nowSec = System.currentTimeMillis() / 1000L
            val cols = mutableListOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.DATE_ADDED,
                MediaStore.Images.Media.SIZE,
                MediaStore.Images.Media.DATA
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cols.add(MediaStore.Images.Media.RELATIVE_PATH)
                cols.add(MediaStore.Images.Media.IS_PENDING)
            }
            val sortOrder = "${MediaStore.Images.Media.DATE_ADDED} DESC"
            contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                cols.toTypedArray(),
                "${MediaStore.Images.Media.DATE_ADDED} >= ?",
                arrayOf((nowSec - 10L).toString()),
                sortOrder
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return
                val idIdx = cursor.getColumnIndex(MediaStore.Images.Media._ID)
                val nameIdx = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
                val dataIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATA)
                val relIdx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
                } else -1
                val pendIdx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.Images.Media.IS_PENDING)
                } else -1

                val id = if (idIdx >= 0) cursor.getLong(idIdx) else return
                val name = if (nameIdx >= 0) (cursor.getString(nameIdx) ?: "") else ""
                val dataPath = if (dataIdx >= 0) (cursor.getString(dataIdx) ?: "") else ""
                val relPath = if (relIdx >= 0) (cursor.getString(relIdx) ?: "") else ""
                val size = if (sizeIdx >= 0) cursor.getLong(sizeIdx) else 0L
                val isPending = if (pendIdx >= 0) cursor.getInt(pendIdx) == 1 else false

                val combinedLower = "$relPath $dataPath $name".lowercase(Locale.US)
                if (!combinedLower.contains("screenshot")) return

                if (isPending || size <= 0L) {
                    if (attempt < 2) {
                        mainHandler.postDelayed({
                            try {
                                screenshotExecutor.execute { inspectAndEmitLatestScreenshot(attempt = 2) }
                            } catch (_: Exception) {
                            }
                        }, 400L)
                    }
                    return
                }

                val itemUri = Uri.withAppendedPath(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    id.toString()
                )
                val uriStr = itemUri.toString()
                if (uriStr == lastScreenshotUri) return

                val rawBytes = contentResolver.openInputStream(itemUri)?.use { it.readBytes() }
                    ?: return
                if (rawBytes.isEmpty() || rawBytes.size > 24 * 1024 * 1024) return
                val rawHash = sha256Hex(rawBytes)
                if (rawHash == lastCapturedImageHash) {
                    lastScreenshotUri = uriStr
                    return
                }

                val rawBmp = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size) ?: return
                val maxDim = 1920f
                val scale = minOf(
                    maxDim / rawBmp.width.coerceAtLeast(1),
                    maxDim / rawBmp.height.coerceAtLeast(1),
                    1.0f
                )
                val scaled = if (scale < 0.99f) {
                    Bitmap.createScaledBitmap(
                        rawBmp,
                        (rawBmp.width * scale).toInt().coerceAtLeast(1),
                        (rawBmp.height * scale).toInt().coerceAtLeast(1),
                        true
                    )
                } else {
                    rawBmp
                }
                val baos = ByteArrayOutputStream()
                var quality = 90
                scaled.compress(Bitmap.CompressFormat.JPEG, quality, baos)
                var compressed = baos.toByteArray()
                while (compressed.size > 2_500_000 && quality > 65) {
                    quality -= 10
                    baos.reset()
                    scaled.compress(Bitmap.CompressFormat.JPEG, quality, baos)
                    compressed = baos.toByteArray()
                }
                if (scaled !== rawBmp) {
                    scaled.recycle()
                }
                rawBmp.recycle()

                val compHash = sha256Hex(compressed)
                if (compHash == lastCapturedImageHash) {
                    lastScreenshotUri = uriStr
                    return
                }
                lastScreenshotUri = uriStr
                lastCapturedImageHash = compHash
                val b64 = Base64.encodeToString(compressed, Base64.NO_WRAP)
                mainHandler.post {
                    NativeBridge.methodChannel?.invokeMethod(
                        "onNativeClipboardImage",
                        mapOf("image_b64" to b64, "source" to "screenshot")
                    )
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun registerNetworkWatcher() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            connectivityManager = cm
            val initNet = cm.activeNetwork
            lastActiveNetworkHandle = if (initNet != null) initNet.networkHandle else -1L
            lastTransportCategory = detectActiveTransport(this)
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    handleConnectivityUpdate()
                }

                override fun onLost(network: Network) {
                    handleConnectivityUpdate()
                }

                override fun onCapabilitiesChanged(
                    network: Network,
                    caps: NetworkCapabilities
                ) {
                    handleConnectivityUpdate()
                }

                override fun onLinkPropertiesChanged(
                    network: Network,
                    linkProperties: LinkProperties
                ) {
                    handleConnectivityUpdate()
                }
            }
            cm.registerDefaultNetworkCallback(callback)
            networkCallback = callback
        } catch (_: Exception) {
        }
    }

    private fun stopForegroundAndClean() {
        cancelRestartAlarm(applicationContext)
        TurboTransferEngine.cancelCurrentTransfer()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
        }
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(NOTIF_ID)
            nm.cancel(TRANSFER_PROGRESS_NOTIF_ID)
        } catch (_: Exception) {
        }
        isForegroundStarted = false
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!AppPowerState.isEnabled(this) || intent?.action == ACTION_STOP) {
            stopForegroundAndClean()
            return START_NOT_STICKY
        }

        when (intent?.action) {
            ACTION_SYNC_CLIPBOARD -> {
                if (!isForegroundStarted) startAsForeground(currentStatus)
                requestClipboardRead(this, forceActivity = true)
                return START_STICKY
            }
            ACTION_CANCEL_TRANSFER -> {
                TurboTransferEngine.cancelCurrentTransfer()
                return START_STICKY
            }
            ACTION_HANDOFF_LINK -> {
                if (!isForegroundStarted) startAsForeground(currentStatus)
                val sharedUrl = intent.getStringExtra(EXTRA_HANDOFF_URL)?.trim() ?: ""
                if (sharedUrl.isNotEmpty()) {
                    val cb = onLinkShared
                    if (cb != null) {
                        mainHandler.post { cb.invoke(sharedUrl) }
                    } else {
                        pendingSharedLink = sharedUrl
                        try {
                            val launch = Intent(this, MainActivity::class.java).apply {
                                addFlags(
                                    Intent.FLAG_ACTIVITY_NEW_TASK or
                                        Intent.FLAG_ACTIVITY_SINGLE_TOP
                                )
                            }
                            startActivity(launch)
                        } catch (_: Exception) {
                        }
                    }
                }
                return START_STICKY
            }
            ACTION_SEND_FILES -> {
                if (!isForegroundStarted) startAsForeground(currentStatus)
                val uris = extractUriList(intent)
                if (uris.isNotEmpty()) {
                    enqueueFileSend(uris)
                }
                return START_STICKY
            }
            ACTION_RECEIVE_FILES -> {
                if (!isForegroundStarted) startAsForeground(currentStatus)
                val batchId = intent.getStringExtra(EXTRA_BATCH_ID) ?: ""
                if (batchId.isNotBlank()) {
                    enqueueFileReceive(batchId)
                }
                return START_STICKY
            }
            ACTION_DOWNLOAD_FILES_HTTP -> {
                if (!isForegroundStarted) startAsForeground(currentStatus)
                val paths = intent.getStringArrayListExtra(EXTRA_PATHS) ?: arrayListOf()
                val baseUrl = intent.getStringExtra(EXTRA_BASE_URL) ?: ""
                val devId = intent.getStringExtra(EXTRA_DEVICE_ID) ?: ""
                val sharedKey = intent.getStringExtra(EXTRA_SHARED_KEY) ?: ""
                val pcName = intent.getStringExtra(EXTRA_PC_NAME) ?: "PC"
                if (paths.isNotEmpty() && baseUrl.isNotBlank() && sharedKey.isNotBlank()) {
                    enqueueFileDownloadHttp(baseUrl, devId, sharedKey, pcName, paths)
                }
                return START_STICKY
            }
            ACTION_UPDATE -> {
                currentStatus = intent.getStringExtra(EXTRA_STATUS) ?: currentStatus
                if (isForegroundStarted) {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    nm.notify(NOTIF_ID, buildNotification(currentStatus))
                } else {
                    startAsForeground(currentStatus)
                }
                return START_STICKY
            }
            ACTION_START, null -> {
                val incoming = intent?.getStringExtra(EXTRA_STATUS)?.trim()
                val keepLiveStatus = isForegroundStarted &&
                    currentStatus.startsWith("Connected to", ignoreCase = true) &&
                    (incoming.isNullOrEmpty() || incoming.equals("Background sync active", ignoreCase = true))
                if (!keepLiveStatus && !incoming.isNullOrEmpty()) {
                    currentStatus = incoming
                }
                startAsForeground(currentStatus)
                return START_STICKY
            }
            else -> {
                val incoming = intent?.getStringExtra(EXTRA_STATUS)?.trim()
                val keepLiveStatus = isForegroundStarted &&
                    currentStatus.startsWith("Connected to", ignoreCase = true) &&
                    (incoming.isNullOrEmpty() || incoming.equals("Background sync active", ignoreCase = true))
                if (!keepLiveStatus && !incoming.isNullOrEmpty()) {
                    currentStatus = incoming
                }
                startAsForeground(currentStatus)
                return START_STICKY
            }
        }
    }

    private fun extractUriList(intent: Intent): List<Uri> {
        val list = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(EXTRA_FILE_URIS, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableArrayListExtra(EXTRA_FILE_URIS)
        }
        if (list != null && list.isNotEmpty()) return list

        val fromClip = mutableListOf<Uri>()
        intent.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { fromClip.add(it) }
            }
        }
        return fromClip
    }

    private fun enqueueFileSend(uris: List<Uri>) {
        transferExecutor.execute {
            val wakeLock = acquireTransferWakeLock()
            try {
                TurboTransferEngine.sendFiles(applicationContext, uris) { event ->
                    handleTransferEvent(event)
                }
            } finally {
                releaseWakeLock(wakeLock)
            }
        }
    }

    private fun enqueueFileReceive(batchId: String) {
        transferExecutor.execute {
            val wakeLock = acquireTransferWakeLock()
            try {
                TurboTransferEngine.receiveFiles(applicationContext, batchId) { event ->
                    handleTransferEvent(event)
                }
            } finally {
                releaseWakeLock(wakeLock)
            }
        }
    }

    private fun enqueueFileDownloadHttp(
        baseUrl: String,
        deviceId: String,
        sharedKeyB64: String,
        pcName: String,
        paths: List<String>
    ) {
        transferExecutor.execute {
            val wakeLock = acquireTransferWakeLock()
            try {
                GlobalWsTransfer.downloadFilesHttp(
                    context = applicationContext,
                    baseUrl = baseUrl,
                    deviceId = deviceId,
                    sharedKeyB64 = sharedKeyB64,
                    pcName = pcName,
                    paths = paths
                ) { event ->
                    handleTransferEvent(event)
                }
            } finally {
                releaseWakeLock(wakeLock)
            }
        }
    }

    private fun acquireTransferWakeLock(): PowerManager.WakeLock? {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AllConnect:TurboTransfer").apply {
                setReferenceCounted(false)
                acquire(60 * 60 * 1000L)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun releaseWakeLock(wl: PowerManager.WakeLock?) {
        try {
            if (wl?.isHeld == true) wl.release()
        } catch (_: Exception) {
        }
    }

    private fun formatDuration(totalSec: Int): String {
        val safe = maxOf(0, totalSec)
        val hrs = safe / 3600
        val mins = (safe % 3600) / 60
        val secs = safe % 60
        return if (hrs > 0) {
            String.format(Locale.US, "%d:%02d:%02d", hrs, mins, secs)
        } else {
            String.format(Locale.US, "%02d:%02d", mins, secs)
        }
    }

    private fun formatSpeed(speedMbps: Double, speedMBps: Double): String {
        return String.format(Locale.US, "%.0f Mbps (%.1f MB/s)", speedMbps, speedMBps)
    }

    private fun handleTransferEvent(event: TransferProgressEvent) {
        if (event.batchId != peakBatchId) {
            peakBatchId = event.batchId
            peakSpeedMBps = 0.0
        }
        if (event.speedMBps > peakSpeedMBps) {
            peakSpeedMBps = event.speedMBps
        }

        val map = event.toMap().toMutableMap()
        map["peakSpeedMBps"] = peakSpeedMBps
        map["peakSpeedMbps"] = peakSpeedMBps * 8.0

        lastTransferEvent = map
        mainHandler.post {
            onTransferProgress?.invoke(map)
        }
        updateTransferNotifications(event)
    }

    private fun updateTransferNotifications(event: TransferProgressEvent) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            10,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val timeText = formatDuration(event.elapsedSec)
        val speedText = formatSpeed(event.speedMbps, event.speedMBps)

        if (event.active) {
            val cancelIntent = Intent(this, KeepAliveService::class.java).apply {
                action = ACTION_CANCEL_TRANSFER
            }
            val cancelPending = PendingIntent.getService(
                this,
                11,
                cancelIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val verb = if (event.direction == "receive") "Receiving" else "Sending"
            val title = "$verb ${event.currentIndex}/${event.totalFiles} • ${event.percent}% • $timeText"
            val shortLine = if (event.status == "connecting") {
                "${event.message} • ${event.mode}"
            } else {
                "$speedText • ${event.mode}"
            }
            val expandedText = if (event.status == "connecting") {
                "${event.message}\n${event.mode} • Time: $timeText"
            } else {
                "${event.fileName}\n$speedText • Time: $timeText\n${event.mode}"
            }

            val notif = NotificationCompat.Builder(this, TRANSFER_PROGRESS_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(shortLine)
                .setStyle(NotificationCompat.BigTextStyle().bigText(expandedText))
                .setSmallIcon(R.mipmap.ic_launcher)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setProgress(100, event.percent, event.status == "connecting")
                .setContentIntent(openPending)
                .addAction(0, "Cancel", cancelPending)
                .build()

            nm.notify(TRANSFER_PROGRESS_NOTIF_ID, notif)
            return
        }

        nm.cancel(TRANSFER_PROGRESS_NOTIF_ID)

        if (event.status == "completed") {
            val title = if (event.direction == "receive") {
                "All Connect • Files Received ($timeText)"
            } else {
                "All Connect • Transfer Complete ($timeText)"
            }
            val body = "${event.message} • Avg $speedText • ${event.mode}"
            val doneNotif = NotificationCompat.Builder(this, TRANSFER_DONE_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setSmallIcon(R.mipmap.ic_launcher)
                .setAutoCancel(true)
                .setContentIntent(openPending)
                .build()
            nm.notify(TRANSFER_DONE_NOTIF_ID, doneNotif)
        } else if (event.status == "error" || event.status == "cancelled") {
            val title = if (event.status == "cancelled") {
                "All Connect • Transfer Cancelled"
            } else {
                "All Connect • Transfer Failed"
            }
            val errNotif = NotificationCompat.Builder(this, TRANSFER_DONE_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(event.message)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setAutoCancel(true)
                .setContentIntent(openPending)
                .build()
            nm.notify(TRANSFER_DONE_NOTIF_ID, errNotif)
        }
    }

    private fun startAsForeground(statusText: String) {
        val notification = buildNotification(statusText)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIF_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                )
            } else {
                startForeground(NOTIF_ID, notification)
            }
            isForegroundStarted = true
        } catch (_: Exception) {
            try {
                startForeground(NOTIF_ID, notification)
                isForegroundStarted = true
            } catch (_: Exception) {
            }
        }
    }

    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

            val mainChannel = NotificationChannel(
                CHANNEL_ID,
                "All Connect Background Sync",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps your laptop connected and syncs clipboard in background"
                setShowBadge(false)
            }

            val progressChannel = NotificationChannel(
                TRANSFER_PROGRESS_CHANNEL_ID,
                "File Transfer Progress",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Live progress bar for file transfers"
                setShowBadge(false)
            }

            val doneChannel = NotificationChannel(
                TRANSFER_DONE_CHANNEL_ID,
                "File Transfer Alerts",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "Notifies when files finish sending or receiving"
            }

            val batteryChannel = NotificationChannel(
                BATTERY_ALERTS_CHANNEL_ID,
                "Smart Battery Alerts",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "Alerts when laptop battery is full or low"
            }

            nm.createNotificationChannel(mainChannel)
            nm.createNotificationChannel(progressChannel)
            nm.createNotificationChannel(doneChannel)
            nm.createNotificationChannel(batteryChannel)
        }
    }

    private fun buildNotification(statusText: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            0,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val syncIntent = Intent(this, KeepAliveService::class.java).apply {
            action = ACTION_SYNC_CLIPBOARD
        }
        val syncPending = PendingIntent.getService(
            this,
            1,
            syncIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("All Connect")
            .setContentText(statusText)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(openPending)
            .addAction(0, "Send Clipboard", syncPending)
            .build()
    }

    private fun acquireWifiLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wm.createWifiLock(mode, "AllConnect:WifiLock").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {
        }
    }

    private fun startLogcatClipboardWatcher() {
        val hasReadLogs = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_LOGS
        ) == PackageManager.PERMISSION_GRANTED

        if (!hasReadLogs) return

        logThread = Thread {
            try {
                logProcess = Runtime.getRuntime().exec(
                    arrayOf("logcat", "-T", "1", "-s", "ClipboardService")
                )
                val reader = BufferedReader(InputStreamReader(logProcess!!.inputStream))
                while (isRunning && AppPowerState.isEnabled(this)) {
                    val line = reader.readLine() ?: break
                    val lower = line.lowercase()
                    if (lower.contains(packageName.lowercase()) && lower.contains("clipboard")) {
                        val now = System.currentTimeMillis()
                        if (isRecentlyWrittenFromPc()) continue
                        if (now - lastTriggerMs < 600L) continue
                        lastTriggerMs = now
                        mainHandler.post { requestClipboardRead(this@KeepAliveService) }
                    }
                }
            } catch (_: Exception) {
            }
        }.apply {
            isDaemon = true
            start()
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Keep background link alive unconditionally when user swipes All Connect out of Recents.
        // Service only stops on explicit Master OFF or Phone AI 15% battery auto Master-OFF.
        if (AppPowerState.isEnabled(applicationContext)) {
            acquireBgReconnectWakeLock()
            NativeBridge.getOrCreateEngine(applicationContext)
            NativeBridge.triggerBackgroundReconnect(applicationContext)
            startAsForeground(currentStatus)
            val restartIntent = Intent(applicationContext, KeepAliveService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_STATUS, currentStatus)
            }
            try {
                ContextCompat.startForegroundService(applicationContext, restartIntent)
            } catch (_: Exception) {
            }
            scheduleRestartAlarm(applicationContext, 1500L)
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        PhoneAdaptiveAiEngine.onTrimMemory(applicationContext, level)
    }

    override fun onDestroy() {
        if (runningInstance === this) {
            runningInstance = null
        }
        isRunning = false
        isForegroundStarted = false
        PhoneAdaptiveAiEngine.stop(this)
        PhoneCallMonitor.stop(this)
        TurboTransferEngine.cancelCurrentTransfer()
        mainHandler.removeCallbacks(directPollRunnable)
        mainHandler.removeCallbacks(networkNotifyRunnable)
        mainHandler.removeCallbacks(reconnectTickRunnable)
        mainHandler.removeCallbacks(btReconnectRunnable)
        audioSessionReceiver?.let { r ->
            try {
                unregisterReceiver(r)
            } catch (_: Exception) {
            }
        }
        audioSessionReceiver = null
        screenshotObserver?.let { obs ->
            try {
                contentResolver.unregisterContentObserver(obs)
            } catch (_: Exception) {
            }
        }
        screenshotObserver = null
        VolumeBoosterEngine.releaseHandlesOnly(this)
        stopRfcommHotspotServer()
        wifiReceiver?.let { wr ->
            try {
                unregisterReceiver(wr)
            } catch (_: Exception) {
            }
        }
        wifiReceiver = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            signalCallback?.let { cb ->
                try {
                    val tm = getSystemService(Context.TELEPHONY_SERVICE) as? android.telephony.TelephonyManager
                    tm?.unregisterTelephonyCallback(cb as android.telephony.TelephonyCallback)
                } catch (_: Exception) {
                }
            }
        }
        signalCallback = null
        bluetoothReceiver?.let { br ->
            try {
                unregisterReceiver(br)
            } catch (_: Exception) {
            }
        }
        bluetoothReceiver = null
        volumeReceiver?.let { vr ->
            try {
                unregisterReceiver(vr)
            } catch (_: Exception) {
            }
        }
        volumeReceiver = null
        PhoneMediaController.detachSessionListener()
        networkCallback?.let { cb ->
            try {
                connectivityManager?.unregisterNetworkCallback(cb)
            } catch (_: Exception) {
            }
        }
        networkCallback = null
        transferExecutor.shutdownNow()
        screenshotExecutor.shutdownNow()
        try {
            clipboardManager?.removePrimaryClipChangedListener(clipListener)
        } catch (_: Exception) {
        }
        try {
            logProcess?.destroy()
        } catch (_: Exception) {
        }
        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
