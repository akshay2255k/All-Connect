package com.appu.allconnect.mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationManager
import android.app.WallpaperManager
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.CallLog
import android.provider.ContactsContract
import android.provider.Settings
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import android.util.Base64
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream

object PhoneCompanionController {

    private val ringLock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var ringPlayer: MediaPlayer? = null

    @Volatile
    private var toneGenerator: ToneGenerator? = null

    @Volatile
    private var isRingingNow: Boolean = false

    private var savedAlarmVolume: Int = -1
    private var savedMusicVolume: Int = -1
    private var savedRingVolume: Int = -1
    private var lastContext: Context? = null

    private val autoStopRingRunnable = Runnable {
        stopRingInternal(lastContext)
    }

    private val toneLoopRunnable = object : Runnable {
        override fun run() {
            if (!isRingingNow) return
            try {
                toneGenerator?.startTone(ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD, 700)
            } catch (_: Exception) {
            }
            if (isRingingNow) {
                mainHandler.postDelayed(this, 1000L)
            }
        }
    }

    fun getTelemetry(context: Context): Map<String, Any> {
        val phoneName = getDeviceName(context)
        val (batteryPercent, isCharging) = getBatteryInfo(context)
        val batteryTempC = try {
            val battIntent = context.applicationContext.registerReceiver(
                null,
                android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED)
            )
            val rawTemp = battIntent?.getIntExtra(android.os.BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0
            if (rawTemp > 0) rawTemp / 10.0 else 0.0
        } catch (_: Exception) {
            0.0
        }
        val wifiEnabled = isWifiEnabled(context)
        val wifiConnected = isWifiConnected(context)
        val bluetoothConnected = isBluetoothReady(context)
        val hfpCallAudioReady = isBluetoothHfpConnected(context)
        val btPcInRange = isPairedPcBluetoothNearby(context)
        val callAudioOnPc = isCallAudioOnBluetooth(context)
        val (networkBars, networkType) = getCellularInfo(context)
        val dndEnabled = isDndEnabled(context)
        val isMuted = isPhoneMuted(context)
        val hotspotEnabled = isHotspotEnabled(context)
        val (phoneBtMac, phoneBtName) = getPhoneBluetoothInfo(context)

        return mapOf(
            "phone_name" to phoneName,
            "battery_percent" to batteryPercent,
            "battery_temp_c" to batteryTempC,
            "is_charging" to isCharging,
            "wifi_connected" to wifiConnected,
            "wifi_enabled" to wifiEnabled,
            "bluetooth_connected" to bluetoothConnected,
            "hotspot_enabled" to hotspotEnabled,
            "bt_call_audio_ready" to hfpCallAudioReady,
            "bt_pc_in_range" to btPcInRange,
            "call_audio_on_pc" to callAudioOnPc,
            "phone_bt_mac" to phoneBtMac,
            "phone_bt_name" to phoneBtName,
            "network_bars" to networkBars,
            "network_type" to networkType,
            "dnd_enabled" to dndEnabled,
            "is_muted" to isMuted,
            "is_ringing" to isRingingNow,
            "phone_ai" to PhoneAdaptiveAiEngine.getStateMap(context)
        )
    }

    fun isHotspotEnabled(context: Context): Boolean {
        val wmEnabled = try {
            val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wm != null) {
                val m = (wm as Any).javaClass.getDeclaredMethod("isWifiApEnabled")
                m.isAccessible = true
                (m.invoke(wm) as? Boolean) == true
            } else false
        } catch (_: Exception) {
            false
        }
        if (wmEnabled) return true
        return try {
            val ifaces = java.net.NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val nif = ifaces.nextElement()
                val n = (nif.name ?: "").lowercase()
                if (nif.isUp && !nif.isLoopback && (n.startsWith("ap") || n.startsWith("swlan") || n == "wlan1" || n.startsWith("rndis"))) {
                    return true
                }
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    fun getHotspotSsid(context: Context): String {
        return try {
            val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                ?: return ""
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val m = (wm as Any).javaClass.getDeclaredMethod("getSoftApConfiguration")
                m.isAccessible = true
                val cfg = m.invoke(wm) ?: return ""
                val ssidMethod = cfg.javaClass.getMethod("getSsid")
                (ssidMethod.invoke(cfg) as? String) ?: ""
            } else {
                @Suppress("DEPRECATION")
                val m = (wm as Any).javaClass.getDeclaredMethod("getWifiApConfiguration")
                m.isAccessible = true
                val cfg = m.invoke(wm) as? android.net.wifi.WifiConfiguration
                cfg?.SSID ?: ""
            }
        } catch (_: Exception) {
            ""
        }
    }

    fun toggleQuickSetting(context: Context, kind: String): Map<String, Any> {
        val cleanKind = kind.trim().lowercase()
        if (cleanKind !in listOf("wifi", "bluetooth", "hotspot")) {
            return mapOf("ok" to false, "message" to "Unknown setting: $kind")
        }
        val km = context.getSystemService(Context.KEYGUARD_SERVICE) as? android.app.KeyguardManager
        if (km?.isKeyguardLocked == true) {
            return mapOf(
                "ok" to false,
                "locked" to true,
                "message" to "Unlock your phone screen first to toggle $cleanKind"
            )
        }
        if (ScreenControlAccessibilityService.instance != null) {
            val toggled = ScreenControlAccessibilityService.toggleQuickSettingsTile(cleanKind)
            if (toggled) {
                return mapOf("ok" to true, "message" to "Toggled $cleanKind on phone")
            }
        }
        return try {
            val intent = when (cleanKind) {
                "wifi" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    Intent(Settings.Panel.ACTION_WIFI)
                } else {
                    Intent(Settings.ACTION_WIFI_SETTINGS)
                }
                "bluetooth" -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                else -> Intent(Settings.ACTION_WIRELESS_SETTINGS)
            }.apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            mapOf("ok" to true, "fallback_settings" to true, "message" to "Opened $cleanKind settings on phone")
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Could not toggle $cleanKind: ${e.message}")
        }
    }

    private const val BT_PREFS = "all_connect_bt_prefs"
    private const val KEY_PC_BT_MAC = "pc_bt_mac"
    private const val KEY_PC_BT_NAME = "pc_bt_name"

    @Volatile
    private var lastBtReconnectAttemptMs: Long = 0L

    @Volatile
    private var btReconnectFailures: Int = 0

    fun savePcBluetoothInfo(context: Context, mac: String, name: String) {
        try {
            val prefs = context.applicationContext.getSharedPreferences(BT_PREFS, Context.MODE_PRIVATE)
            prefs.edit()
                .putString(KEY_PC_BT_MAC, mac.trim().uppercase())
                .putString(KEY_PC_BT_NAME, name.trim())
                .apply()
        } catch (_: Exception) {
        }
    }

    fun getSavedPcBluetoothInfo(context: Context): Pair<String, String> {
        return try {
            val prefs = context.applicationContext.getSharedPreferences(BT_PREFS, Context.MODE_PRIVATE)
            val mac = prefs.getString(KEY_PC_BT_MAC, "") ?: ""
            val name = prefs.getString(KEY_PC_BT_NAME, "") ?: ""
            Pair(mac, name)
        } catch (_: Exception) {
            Pair("", "")
        }
    }

    @SuppressLint("MissingPermission", "HardwareIds")
    fun getPhoneBluetoothInfo(context: Context): Pair<String, String> {
        return try {
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return Pair("", "")
            val hasPerm = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) return Pair("", "")
            val name = adapter.name ?: ""
            val addr = try {
                adapter.address ?: ""
            } catch (_: Exception) {
                ""
            }
            val cleanAddr = if (addr == "02:00:00:00:00:00") "" else addr
            Pair(cleanAddr, name)
        } catch (_: Exception) {
            Pair("", "")
        }
    }

    @SuppressLint("MissingPermission")
    fun isPcBluetoothBonded(context: Context, macOverride: String = "", nameOverride: String = ""): Boolean {
        return try {
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return false
            if (!adapter.isEnabled) return false
            val hasPerm = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) return false
            val (savedMac, savedName) = getSavedPcBluetoothInfo(context)
            val targetMac = macOverride.ifBlank { savedMac }.trim().uppercase()
            val targetName = nameOverride.ifBlank { savedName }.trim().lowercase()
            adapter.bondedDevices?.any { dev ->
                val dMac = (dev.address ?: "").uppercase()
                val dName = (dev.name ?: "").lowercase()
                (targetMac.isNotEmpty() && dMac == targetMac) ||
                    (targetName.isNotEmpty() && (dName == targetName || dName.contains(targetName) || targetName.contains(dName)))
            } == true
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    fun bondWithPcBluetooth(context: Context, macOverride: String = "", nameOverride: String = ""): Map<String, Any> {
        return try {
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return mapOf("ok" to false, "message" to "Bluetooth unavailable")
            if (!adapter.isEnabled) {
                return mapOf("ok" to false, "message" to "Turn ON Bluetooth on phone first")
            }
            val hasPerm = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) {
                return mapOf("ok" to false, "message" to "Grant Nearby Devices / Bluetooth permission first")
            }
            val (savedMac, savedName) = getSavedPcBluetoothInfo(context)
            val targetMac = macOverride.ifBlank { savedMac }.trim().uppercase()
            val targetName = nameOverride.ifBlank { savedName }.trim()
            if (targetMac.isNotEmpty()) {
                savePcBluetoothInfo(context, targetMac, targetName)
            }
            if (isPcBluetoothBonded(context, targetMac, targetName)) {
                reconnectPcBluetoothProfiles(context, force = true)
                return mapOf("ok" to true, "bonded" to true, "message" to "Already paired with PC Bluetooth")
            }
            if (targetMac.isEmpty()) {
                return mapOf("ok" to false, "bonded" to false, "message" to "PC Bluetooth address not received yet")
            }
            val dev = adapter.getRemoteDevice(targetMac)
            val initiated = dev.createBond()
            mapOf(
                "ok" to initiated,
                "bonded" to false,
                "message" to if (initiated) "Confirm Bluetooth pairing prompt on phone & PC" else "Could not start Bluetooth pairing"
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "bonded" to false, "message" to "Bluetooth pair failed: ${e.message}")
        }
    }

    @SuppressLint("MissingPermission")
    fun reconnectPcBluetoothProfiles(context: Context, force: Boolean = false) {
        if (!AppPowerState.isEnabled(context)) return
        val now = System.currentTimeMillis()
        if (force) {
            btReconnectFailures = 0
        } else {
            val backoffMs = when (btReconnectFailures) {
                0 -> 25_000L
                1 -> 45_000L
                2 -> 90_000L
                3 -> 180_000L
                else -> 300_000L
            }
            if (now - lastBtReconnectAttemptMs < backoffMs) return
        }
        lastBtReconnectAttemptMs = now

        try {
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return
            if (!adapter.isEnabled) return
            val hasPerm = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) return

            val (savedMac, savedName) = getSavedPcBluetoothInfo(context)
            val targetMac = savedMac.trim().uppercase()
            val targetName = savedName.trim().lowercase()
            val bondedPc = adapter.bondedDevices?.firstOrNull { dev ->
                val dMac = (dev.address ?: "").uppercase()
                val dName = (dev.name ?: "").lowercase()
                (targetMac.isNotEmpty() && dMac == targetMac) ||
                    (targetName.isNotEmpty() && (dName == targetName || dName.contains(targetName))) ||
                    dev.bluetoothClass?.majorDeviceClass == android.bluetooth.BluetoothClass.Device.Major.COMPUTER
            } ?: return

            // Check HEADSET (HFP) only in background reconnect — never hammer A2DP Sink
            // in background because repeated A2DP connection attempts destabilize HFP/ACL on Windows.
            adapter.getProfileProxy(
                context.applicationContext,
                object : BluetoothProfile.ServiceListener {
                    override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
                        try {
                            val state = proxy.getConnectionState(bondedPc)
                            if (state == BluetoothProfile.STATE_CONNECTED) {
                                btReconnectFailures = 0
                            } else if (state != BluetoothProfile.STATE_CONNECTING) {
                                val connectMethod = proxy.javaClass.getMethod(
                                    "connect",
                                    android.bluetooth.BluetoothDevice::class.java
                                )
                                connectMethod.invoke(proxy, bondedPc)
                                btReconnectFailures = (btReconnectFailures + 1).coerceAtMost(5)
                            }
                        } catch (_: Exception) {
                            btReconnectFailures = (btReconnectFailures + 1).coerceAtMost(5)
                        } finally {
                            try {
                                adapter.closeProfileProxy(profile, proxy)
                            } catch (_: Exception) {
                            }
                        }
                    }

                    override fun onServiceDisconnected(profile: Int) {}
                },
                BluetoothProfile.HEADSET
            )
        } catch (_: Exception) {
        }
    }

    @SuppressLint("MissingPermission")
    fun getContacts(context: Context): List<Any> {
        val hasPerm = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_CONTACTS
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasPerm) return emptyList()

        val result = mutableListOf<Any>()
        val seenNumbers = HashSet<String>()

        try {
            val projection = arrayOf(
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                ContactsContract.CommonDataKinds.Phone.NUMBER
            )
            val cursor = context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                projection,
                null,
                null,
                "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} COLLATE NOCASE ASC"
            )
            cursor?.use { c ->
                val nameIdx = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                val numIdx = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                while (c.moveToNext() && result.size < 450) {
                    val name = if (nameIdx >= 0) c.getString(nameIdx)?.trim() ?: "" else ""
                    val rawNum = if (numIdx >= 0) c.getString(numIdx)?.trim() ?: "" else ""
                    if (rawNum.isEmpty()) continue
                    val norm = rawNum.replace(Regex("[\\s\\-()]+"), "")
                    val key = "${name.lowercase()}|$norm"
                    if (seenNumbers.add(key)) {
                        result.add(
                            mapOf(
                                "name" to (name.ifEmpty { rawNum }),
                                "number" to rawNum
                            )
                        )
                    }
                }
            }
        } catch (_: Exception) {
        }
        return result
    }

    @SuppressLint("MissingPermission")
    fun getCallLog(context: Context): List<Any> {
        val hasPerm = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_CALL_LOG
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasPerm) return emptyList()

        val result = mutableListOf<Any>()
        try {
            val projection = arrayOf(
                CallLog.Calls.CACHED_NAME,
                CallLog.Calls.NUMBER,
                CallLog.Calls.TYPE,
                CallLog.Calls.DATE,
                CallLog.Calls.DURATION
            )
            val cursor = context.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                projection,
                null,
                null,
                "${CallLog.Calls.DATE} DESC"
            )
            cursor?.use { c ->
                val nameIdx = c.getColumnIndex(CallLog.Calls.CACHED_NAME)
                val numIdx = c.getColumnIndex(CallLog.Calls.NUMBER)
                val typeIdx = c.getColumnIndex(CallLog.Calls.TYPE)
                val dateIdx = c.getColumnIndex(CallLog.Calls.DATE)
                val durIdx = c.getColumnIndex(CallLog.Calls.DURATION)

                while (c.moveToNext() && result.size < 60) {
                    val number = if (numIdx >= 0) c.getString(numIdx)?.trim() ?: "" else ""
                    if (number.isEmpty()) continue
                    val name = if (nameIdx >= 0) c.getString(nameIdx)?.trim() ?: "" else ""
                    val typeInt = if (typeIdx >= 0) c.getInt(typeIdx) else 0
                    val dateMs = if (dateIdx >= 0) c.getLong(dateIdx) else 0L
                    val duration = if (durIdx >= 0) c.getLong(durIdx) else 0L

                    val typeStr = when (typeInt) {
                        CallLog.Calls.INCOMING_TYPE -> "incoming"
                        CallLog.Calls.OUTGOING_TYPE -> "outgoing"
                        CallLog.Calls.MISSED_TYPE -> "missed"
                        CallLog.Calls.REJECTED_TYPE -> "rejected"
                        else -> "other"
                    }

                    result.add(
                        mapOf(
                            "name" to name,
                            "number" to number,
                            "type" to typeStr,
                            "ts" to (dateMs / 1000L),
                            "duration" to duration
                        )
                    )
                }
            }
        } catch (_: Exception) {
        }
        return result
    }

    private fun getDeviceName(context: Context): String {
        return try {
            val custom = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
            if (!custom.isNullOrBlank()) custom else "${Build.MANUFACTURER} ${Build.MODEL}".trim()
        } catch (_: Exception) {
            Build.MODEL ?: "Android Phone"
        }
    }

    private fun getBatteryInfo(context: Context): Pair<Int, Boolean> {
        return try {
            val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
            val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val pct = if (level >= 0 && scale > 0) (level * 100) / scale else 0
            val charging =
                status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
            Pair(pct.coerceIn(0, 100), charging)
        } catch (_: Exception) {
            Pair(0, false)
        }
    }

    fun isWifiEnabled(context: Context): Boolean {
        return try {
            val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            wm?.isWifiEnabled == true
        } catch (_: Exception) {
            false
        }
    }

    private fun isWifiConnected(context: Context): Boolean {
        return try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val active = cm.activeNetwork
                val caps = cm.getNetworkCapabilities(active)
                if (caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true) {
                    return true
                }
                @Suppress("DEPRECATION")
                for (net in cm.allNetworks) {
                    val c = cm.getNetworkCapabilities(net)
                    if (c?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true &&
                        c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    ) {
                        return true
                    }
                }
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    fun isBluetoothHfpConnected(context: Context): Boolean {
        return try {
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return false
            if (!adapter.isEnabled) return false

            val canCheck = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) == PackageManager.PERMISSION_GRANTED
            if (!canCheck) return false

            adapter.getProfileConnectionState(BluetoothProfile.HEADSET) ==
                BluetoothProfile.STATE_CONNECTED
        } catch (_: Exception) {
            false
        }
    }

    fun isCallAudioOnBluetooth(context: Context): Boolean {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val dev = am.communicationDevice
                dev != null && (
                    dev.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        dev.type == AudioDeviceInfo.TYPE_BLE_HEADSET
                    )
            } else {
                @Suppress("DEPRECATION")
                am.isBluetoothScoOn
            }
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun isBluetoothReady(context: Context): Boolean {
        return try {
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return false
            adapter.isEnabled
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    fun isPairedPcBluetoothNearby(context: Context): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return false
            if (!adapter.isEnabled) return false
            val (savedMac, savedName) = getSavedPcBluetoothInfo(context)
            val targetMac = savedMac.trim().uppercase()
            val targetName = savedName.trim().lowercase()
            val bonded = adapter.bondedDevices ?: emptySet()
            val pairedMatches = bonded.filter { dev ->
                val addr = try { dev.address?.trim()?.uppercase() ?: "" } catch (_: Exception) { "" }
                val nm = try { dev.name?.trim()?.lowercase() ?: "" } catch (_: Exception) { "" }
                (targetMac.isNotEmpty() && addr == targetMac) ||
                    (targetName.isNotEmpty() && nm.isNotEmpty() && (nm.contains(targetName) || targetName.contains(nm)))
            }
            val computers = if (pairedMatches.isNotEmpty()) {
                pairedMatches
            } else {
                bonded.filter { dev ->
                    dev.bluetoothClass?.majorDeviceClass == BluetoothClass.Device.Major.COMPUTER
                }
            }
            if (computers.isEmpty()) return false
            val hfpConnected = adapter.getProfileConnectionState(BluetoothProfile.HEADSET) == BluetoothProfile.STATE_CONNECTED
            val a2dpConnected = adapter.getProfileConnectionState(BluetoothProfile.A2DP) == BluetoothProfile.STATE_CONNECTED
            val gattConnected = try {
                bm.getConnectedDevices(BluetoothProfile.GATT)?.any { gDev ->
                    val gAddr = try { gDev.address?.trim()?.uppercase() ?: "" } catch (_: Exception) { "" }
                    computers.any { c ->
                        val cAddr = try { c.address?.trim()?.uppercase() ?: "" } catch (_: Exception) { "" }
                        cAddr.isNotEmpty() && cAddr == gAddr
                    }
                } == true
            } catch (_: Exception) {
                false
            }
            if (gattConnected) return true
            computers.any { dev ->
                try {
                    val m = dev.javaClass.getMethod("isConnected")
                    (m.invoke(dev) as? Boolean) == true
                } catch (_: Exception) {
                    hfpConnected || a2dpConnected
                }
            }
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun getCellularInfo(context: Context): Pair<Int, String> {
        return try {
            var tm = context.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    val dataSubId = android.telephony.SubscriptionManager.getDefaultDataSubscriptionId()
                    if (dataSubId != android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                        tm = tm.createForSubscriptionId(dataSubId)
                    }
                } catch (_: Exception) {
                }
            }
            var bars = 0
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val level = tm.signalStrength?.level ?: 0
                bars = level.coerceIn(0, 4)
            }

            var netType = ""
            val hasPhoneState = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.READ_PHONE_STATE
            ) == PackageManager.PERMISSION_GRANTED

            if (hasPhoneState) {
                val dataType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    tm.dataNetworkType
                } else {
                    @Suppress("DEPRECATION")
                    tm.networkType
                }
                netType = when (dataType) {
                    TelephonyManager.NETWORK_TYPE_NR -> "5G"
                    TelephonyManager.NETWORK_TYPE_LTE -> "4G"
                    TelephonyManager.NETWORK_TYPE_UMTS,
                    TelephonyManager.NETWORK_TYPE_HSDPA,
                    TelephonyManager.NETWORK_TYPE_HSUPA,
                    TelephonyManager.NETWORK_TYPE_HSPA,
                    TelephonyManager.NETWORK_TYPE_HSPAP,
                    TelephonyManager.NETWORK_TYPE_EVDO_0,
                    TelephonyManager.NETWORK_TYPE_EVDO_A,
                    TelephonyManager.NETWORK_TYPE_EVDO_B -> "3G"
                    TelephonyManager.NETWORK_TYPE_GPRS,
                    TelephonyManager.NETWORK_TYPE_EDGE,
                    TelephonyManager.NETWORK_TYPE_CDMA -> "2G"
                    else -> if (bars > 0) "4G" else ""
                }
            } else if (bars > 0) {
                netType = "4G"
            }

            Pair(bars, netType)
        } catch (_: Exception) {
            Pair(0, "")
        }
    }

    private fun isDndEnabled(context: Context): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun isPhoneMuted(context: Context): Boolean {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val ringZero = am.getStreamVolume(AudioManager.STREAM_RING) == 0
            val musicZero = am.getStreamVolume(AudioManager.STREAM_MUSIC) == 0
            (ringZero && musicZero) || am.ringerMode != AudioManager.RINGER_MODE_NORMAL
        } catch (_: Exception) {
            false
        }
    }

    @Volatile
    private var savedNotifVolume: Int = -1

    @Volatile
    private var mutedByDnd: Boolean = false

    @SuppressLint("MissingPermission")
    fun getWallpaperBase64(context: Context): String? {
        return try {
            val wm = WallpaperManager.getInstance(context)
            var srcBitmap: Bitmap? = null

            var ownedSrcBitmap = false
            // 1. Android 13/14/15 (Realme UI ) getWallpaperFile 
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                for (flag in intArrayOf(WallpaperManager.FLAG_SYSTEM, WallpaperManager.FLAG_LOCK)) {
                    try {
                        wm.getWallpaperFile(flag)?.use { pfd ->
                            val opts = BitmapFactory.Options().apply {
                                inPreferredConfig = Bitmap.Config.ARGB_8888
                            }
                            val decoded = BitmapFactory.decodeFileDescriptor(pfd.fileDescriptor, null, opts)
                            if (decoded != null && decoded.width > 1 && decoded.height > 1) {
                                srcBitmap = decoded
                                ownedSrcBitmap = true
                            }
                        }
                    } catch (_: Exception) {
                    }
                    if (srcBitmap != null) break
                }
            }

            // 2. Drawable fallback
            if (srcBitmap == null) {
                val drawable = try {
                    wm.drawable
                } catch (_: Exception) {
                    try {
                        wm.fastDrawable
                    } catch (_: Exception) {
                        try {
                            wm.peekDrawable()
                        } catch (_: Exception) {
                            null
                        }
                    }
                }
                if (drawable != null) {
                    srcBitmap = if (drawable is BitmapDrawable && drawable.bitmap != null) {
                        drawable.bitmap
                    } else {
                        val w = drawable.intrinsicWidth.coerceAtLeast(1).coerceAtMost(720)
                        val h = drawable.intrinsicHeight.coerceAtLeast(1).coerceAtMost(1280)
                        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                        val canvas = Canvas(bmp)
                        drawable.setBounds(0, 0, canvas.width, canvas.height)
                        drawable.draw(canvas)
                        ownedSrcBitmap = true
                        bmp
                    }
                }
            }

            var finalSource = srcBitmap ?: return null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && finalSource.config == Bitmap.Config.HARDWARE) {
                val swCopy = finalSource.copy(Bitmap.Config.ARGB_8888, false)
                if (swCopy != null) {
                    if (ownedSrcBitmap) {
                        try { finalSource.recycle() } catch (_: Exception) {}
                    }
                    finalSource = swCopy
                    ownedSrcBitmap = true
                }
            }

            val maxW = 480f
            val maxH = 960f
            val scale = minOf(
                maxW / finalSource.width.coerceAtLeast(1),
                maxH / finalSource.height.coerceAtLeast(1),
                1.0f
            )
            val targetW = (finalSource.width * scale).toInt().coerceAtLeast(1)
            val targetH = (finalSource.height * scale).toInt().coerceAtLeast(1)
            val resized = if (scale < 0.99f) {
                Bitmap.createScaledBitmap(finalSource, targetW, targetH, true)
            } else {
                finalSource
            }

            val baos = ByteArrayOutputStream()
            resized.compress(Bitmap.CompressFormat.JPEG, 75, baos)
            if (resized !== finalSource) {
                try { resized.recycle() } catch (_: Exception) {}
            }
            if (ownedSrcBitmap) {
                try { finalSource.recycle() } catch (_: Exception) {}
            }
            Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
        } catch (_: Exception) {
            null
        }
    }

    fun executeControl(
        context: Context,
        command: String,
        args: Map<String, Any?>
    ): Map<String, Any> {
        return when (command) {
            "set_dnd" -> setDnd(context, args["enabled"] == true)
            "set_mute" -> setMute(context, args["muted"] == true)
            "ring_phone" -> ringPhone(context, args["ring"] == true)
            "place_call" -> {
                val dialNum = (args["number"] as? String) ?: ""
                PhoneCallMonitor.markLaptopDialRequested(dialNum)
                placeCall(context, dialNum)
            }
            "end_call" -> endCall(context)
            "answer_on_pc" -> PhoneCallMonitor.onAnswerOnPcTriggered(context)
            "decline_call" -> endCall(context)
            "transfer_audio" -> {
                val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                val inCall = try {
                    @Suppress("DEPRECATION")
                    tm != null && tm.callState != TelephonyManager.CALL_STATE_IDLE
                } catch (_: Exception) { false }
                if (inCall) {
                    PhoneCallMonitor.setAudioOnPc(context, args["to_pc"] == true)
                } else {
                    mapOf("ok" to true, "message" to "Media audio route updated")
                }
            }
            "set_call_audio_route" -> PhoneCallMonitor.setAudioOnPc(context, args["to_pc"] == true)
            "set_call_mute" -> PhoneCallMonitor.setCallMute(context, args["muted"] == true)
            "set_call_speaker" -> PhoneCallMonitor.setCallSpeaker(context, args["speaker_on"] == true)
            else -> mapOf("ok" to false, "message" to "Unknown control command: $command")
        }
    }

    @SuppressLint("MissingPermission")
    fun acceptRingingCall(context: Context): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return mapOf("ok" to false, "message" to "Accepting call remotely requires Android 8+")
        }
        return try {
            val hasPerm = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ANSWER_PHONE_CALLS
            ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) {
                return mapOf("ok" to false, "message" to "Grant Phone permission to answer calls")
            }
            val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            @Suppress("DEPRECATION")
            tm.acceptRingingCall()
            mapOf("ok" to true, "message" to "Call answered")
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Answer call failed: ${e.message}")
        }
    }

    fun setCallAudioRoute(context: Context, toPc: Boolean): Map<String, Any> {
        return transferCallAudio(context, toPc)
    }

    fun isCallMuteOn(context: Context): Boolean {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            am.isMicrophoneMute
        } catch (_: Exception) {
            false
        }
    }

    fun isCallSpeakerOn(context: Context): Boolean {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val dev = am.communicationDevice
                if (dev != null && dev.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
                    return true
                }
            }
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn
        } catch (_: Exception) {
            false
        }
    }

    fun setCallMute(context: Context, muted: Boolean): Map<String, Any> {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            am.isMicrophoneMute = muted
            val actual = am.isMicrophoneMute
            val supported = (actual == muted)
            mapOf(
                "ok" to supported,
                "muted" to actual,
                "mute_supported" to supported,
                "message" to when {
                    !supported -> "Microphone mute blocked by Android OS/OEM in background"
                    actual -> "Microphone muted"
                    else -> "Microphone unmuted"
                }
            )
        } catch (e: SecurityException) {
            mapOf(
                "ok" to false,
                "muted" to isCallMuteOn(context),
                "mute_supported" to false,
                "message" to "Microphone mute blocked by OS: ${e.message}"
            )
        } catch (e: Exception) {
            mapOf(
                "ok" to false,
                "muted" to isCallMuteOn(context),
                "mute_supported" to false,
                "message" to "Mute toggle failed: ${e.message}"
            )
        }
    }

    fun setCallSpeaker(context: Context, speakerOn: Boolean): Map<String, Any> {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (speakerOn) {
                    val speakerDev = am.availableCommunicationDevices.firstOrNull {
                        it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                    }
                    var applied = false
                    if (speakerDev != null) {
                        applied = am.setCommunicationDevice(speakerDev)
                    }
                    if (!applied) {
                        try {
                            @Suppress("DEPRECATION")
                            am.isSpeakerphoneOn = true
                        } catch (_: Exception) {
                        }
                    }
                } else {
                    try {
                        am.clearCommunicationDevice()
                    } catch (_: Exception) {
                    }
                    try {
                        @Suppress("DEPRECATION")
                        am.isSpeakerphoneOn = false
                    } catch (_: Exception) {
                    }
                }
            } else {
                @Suppress("DEPRECATION")
                am.isSpeakerphoneOn = speakerOn
            }
            val actual = isCallSpeakerOn(context)
            val supported = (actual == speakerOn)
            mapOf(
                "ok" to supported,
                "speaker_on" to actual,
                "speaker_supported" to supported,
                "message" to when {
                    !supported -> "Speakerphone toggle blocked by Android OS/OEM in background"
                    actual -> "Speakerphone ON"
                    else -> "Speakerphone OFF"
                }
            )
        } catch (e: SecurityException) {
            mapOf(
                "ok" to false,
                "speaker_on" to isCallSpeakerOn(context),
                "speaker_supported" to false,
                "message" to "Speakerphone blocked by OS: ${e.message}"
            )
        } catch (e: Exception) {
            mapOf(
                "ok" to false,
                "speaker_on" to isCallSpeakerOn(context),
                "speaker_supported" to false,
                "message" to "Speaker toggle failed: ${e.message}"
            )
        }
    }

    private fun transferCallAudio(context: Context, toPc: Boolean): Map<String, Any> {
        return if (toPc) {
            val routed = routeCallToBluetoothIfAvailable(context)
            if (routed) {
                mapOf("ok" to true, "message" to "Call audio & mic routed to PC Bluetooth")
            } else {
                mapOf(
                    "ok" to false,
                    "message" to "No PC Bluetooth Hands-Free found. Enable 'Phone calls' for PC in Bluetooth settings."
                )
            }
        } else {
            clearBluetoothCallRoute(context)
            mapOf("ok" to true, "message" to "Call audio & mic returned to phone")
        }
    }

    @SuppressLint("MissingPermission")
    private fun getBondedComputerNames(context: Context): List<String> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_CONNECT
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                return emptyList()
            }
            val bm = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            val adapter = bm?.adapter ?: return emptyList()
            if (!adapter.isEnabled) return emptyList()
            adapter.bondedDevices?.filter { dev ->
                dev.bluetoothClass?.majorDeviceClass == BluetoothClass.Device.Major.COMPUTER
            }?.mapNotNull { it.name?.trim()?.lowercase() }?.filter { it.isNotEmpty() } ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun routeCallToBluetoothIfAvailable(context: Context): Boolean {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = false

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val (savedMac, savedName) = getSavedPcBluetoothInfo(context)
                val targetMac = savedMac.trim().uppercase()
                val targetName = savedName.trim().lowercase()
                val pcNames = buildList {
                    if (targetName.isNotEmpty()) add(targetName)
                    addAll(getBondedComputerNames(context))
                }.distinct()

                val candidates = am.availableCommunicationDevices.filter {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        it.type == AudioDeviceInfo.TYPE_BLE_HEADSET
                }
                // Match PC by saved BT MAC first, then saved/bonded computer name
                val pcDev = candidates.firstOrNull { dev ->
                    val dAddr = try { dev.address.trim().uppercase() } catch (_: Exception) { "" }
                    val pName = (dev.productName?.toString() ?: "").lowercase()
                    (targetMac.isNotEmpty() && dAddr == targetMac) ||
                        pcNames.any { pc -> pc.isNotEmpty() && (pName.contains(pc) || pc.contains(pName)) }
                }
                if (pcDev != null) {
                    val cur = am.communicationDevice
                    if (cur != null && cur.id == pcDev.id) {
                        return true
                    }
                    val ok = am.setCommunicationDevice(pcDev)
                    if (ok) {
                        return true
                    }
                }
                false
            } else {
                @Suppress("DEPRECATION")
                if (am.isBluetoothScoAvailableOffCall || isBluetoothHfpConnected(context)) {
                    if (!am.isBluetoothScoOn) {
                        am.startBluetoothSco()
                        am.isBluetoothScoOn = true
                    }
                    return true
                }
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun clearBluetoothCallRoute(context: Context) {
        try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            @Suppress("DEPRECATION")
            am.isBluetoothScoOn = false
            @Suppress("DEPRECATION")
            am.stopBluetoothSco()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                am.clearCommunicationDevice()
                val wired = am.availableCommunicationDevices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                        it.type == AudioDeviceInfo.TYPE_USB_HEADSET
                }
                val earpiece = am.availableCommunicationDevices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                }
                val target = wired ?: earpiece
                if (target != null) {
                    am.setCommunicationDevice(target)
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun setDnd(context: Context, enabled: Boolean): Map<String, Any> {
        if (!AppPowerState.isBgPrefEnabled(context, "bg_dnd_control")) {
            return mapOf("ok" to false, "message" to "DND control is OFF in Phone Settings")
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return mapOf("ok" to false, "message" to "DND requires Android 6+")
        }
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (!nm.isNotificationPolicyAccessGranted) {
                try {
                    val intent = Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    context.startActivity(intent)
                } catch (_: Exception) {
                }
                return mapOf("ok" to false, "message" to "Enable Do Not Disturb access for All Connect in Phone Settings")
            }
            if (enabled) {
                val alreadyMuted = isPhoneMuted(context)
                nm.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_PRIORITY)
                // Mandatory contract: DND ON automatically enables Mute ON as well.
                setMute(context, true)
                mutedByDnd = !alreadyMuted
                mapOf(
                    "ok" to true,
                    "dnd_enabled" to true,
                    "is_muted" to true,
                    "message" to "DND ON (Mute enabled)"
                )
            } else {
                nm.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_ALL)
                if (mutedByDnd) {
                    mutedByDnd = false
                    setMute(context, false)
                }
                mapOf(
                    "ok" to true,
                    "dnd_enabled" to false,
                    "is_muted" to isPhoneMuted(context),
                    "message" to "DND OFF"
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "DND error: ${e.message}")
        }
    }

    private fun setMute(context: Context, muted: Boolean): Map<String, Any> {
        // STRICT CONTRACT: Mute MUST ONLY mute audio/ringer streams and MUST NEVER enable DND
        // (avoid RINGER_MODE_SILENT because Android promotes it into Do Not Disturb!).
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (muted) {
                val currentMusic = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                if (currentMusic > 0) savedMusicVolume = currentMusic
                val currentRing = am.getStreamVolume(AudioManager.STREAM_RING)
                if (currentRing > 0) savedRingVolume = currentRing
                val currentNotif = am.getStreamVolume(AudioManager.STREAM_NOTIFICATION)
                if (currentNotif > 0) savedNotifVolume = currentNotif

                am.setStreamVolume(AudioManager.STREAM_MUSIC, 0, 0)
                try {
                    am.setStreamVolume(AudioManager.STREAM_RING, 0, 0)
                } catch (_: SecurityException) {
                }
                try {
                    am.setStreamVolume(AudioManager.STREAM_NOTIFICATION, 0, 0)
                } catch (_: SecurityException) {
                }
                try {
                    if (am.ringerMode == AudioManager.RINGER_MODE_NORMAL) {
                        am.ringerMode = AudioManager.RINGER_MODE_VIBRATE
                    }
                } catch (_: SecurityException) {
                }
                mapOf("ok" to true, "is_muted" to true, "dnd_enabled" to isDndEnabled(context), "message" to "Phone muted")
            } else {
                mutedByDnd = false
                try {
                    if (am.ringerMode == AudioManager.RINGER_MODE_VIBRATE ||
                        (!isDndEnabled(context) && am.ringerMode == AudioManager.RINGER_MODE_SILENT)
                    ) {
                        am.ringerMode = AudioManager.RINGER_MODE_NORMAL
                    }
                } catch (_: SecurityException) {
                }
                val maxMusic = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                val restoreMusic = if (savedMusicVolume > 0) savedMusicVolume else (maxMusic / 2).coerceAtLeast(1)
                am.setStreamVolume(AudioManager.STREAM_MUSIC, restoreMusic.coerceAtMost(maxMusic), 0)

                val maxRing = am.getStreamMaxVolume(AudioManager.STREAM_RING)
                val restoreRing = if (savedRingVolume > 0) savedRingVolume else (maxRing * 2 / 3).coerceAtLeast(1)
                try {
                    am.setStreamVolume(AudioManager.STREAM_RING, restoreRing.coerceAtMost(maxRing), 0)
                } catch (_: SecurityException) {
                }
                val maxNotif = am.getStreamMaxVolume(AudioManager.STREAM_NOTIFICATION)
                val restoreNotif = if (savedNotifVolume > 0) savedNotifVolume else (maxNotif / 2).coerceAtLeast(1)
                try {
                    am.setStreamVolume(AudioManager.STREAM_NOTIFICATION, restoreNotif.coerceAtMost(maxNotif), 0)
                } catch (_: SecurityException) {
                }
                mapOf("ok" to true, "is_muted" to false, "dnd_enabled" to isDndEnabled(context), "message" to "Phone unmuted")
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Mute error: ${e.message}")
        }
    }

    private fun ringPhone(context: Context, ring: Boolean): Map<String, Any> {
        if (!ring) {
            stopRingInternal(context)
            return mapOf("ok" to true, "message" to "Stopped ringing")
        }

        synchronized(ringLock) {
            stopRingInternal(context)
            lastContext = context.applicationContext
            try {
                val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                savedAlarmVolume = am.getStreamVolume(AudioManager.STREAM_ALARM)
                val maxAlarm = am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                am.setStreamVolume(AudioManager.STREAM_ALARM, maxAlarm, 0)

                val candidateUris = listOfNotNull(
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                )

                var startedPlayer = false
                for (uri in candidateUris) {
                    var candidate: MediaPlayer? = null
                    try {
                        val player = MediaPlayer()
                        candidate = player
                        player.apply {
                            setAudioAttributes(
                                AudioAttributes.Builder()
                                    .setUsage(AudioAttributes.USAGE_ALARM)
                                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                    .build()
                            )
                            setDataSource(context, uri)
                            isLooping = true
                            prepare()
                            start()
                        }
                        ringPlayer = player
                        startedPlayer = true
                        break
                    } catch (_: Exception) {
                        try {
                            candidate?.release()
                        } catch (_: Exception) {
                        }
                    }
                }

                isRingingNow = true

                if (!startedPlayer) {
                    try {
                        toneGenerator = ToneGenerator(AudioManager.STREAM_ALARM, 100)
                        mainHandler.removeCallbacks(toneLoopRunnable)
                        mainHandler.post(toneLoopRunnable)
                    } catch (_: Exception) {
                    }
                }

                startVibration(context)

                mainHandler.removeCallbacks(autoStopRingRunnable)
                mainHandler.postDelayed(autoStopRingRunnable, 45_000L)

                return mapOf("ok" to true, "message" to "Phone is ringing at full volume")
            } catch (e: Exception) {
                isRingingNow = false
                return mapOf("ok" to false, "message" to "Ring failed: ${e.message}")
            }
        }
    }

    private fun stopRingInternal(context: Context?) {
        synchronized(ringLock) {
            isRingingNow = false
            mainHandler.removeCallbacks(autoStopRingRunnable)
            mainHandler.removeCallbacks(toneLoopRunnable)
            try {
                ringPlayer?.let { p ->
                    if (p.isPlaying) p.stop()
                    p.release()
                }
            } catch (_: Exception) {
            }
            ringPlayer = null

            try {
                toneGenerator?.stopTone()
                toneGenerator?.release()
            } catch (_: Exception) {
            }
            toneGenerator = null

            if (context != null) {
                stopVibration(context)
                if (savedAlarmVolume >= 0) {
                    try {
                        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        am.setStreamVolume(AudioManager.STREAM_ALARM, savedAlarmVolume, 0)
                    } catch (_: Exception) {
                    }
                    savedAlarmVolume = -1
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun startVibration(context: Context) {
        try {
            val pattern = longArrayOf(0, 600, 400, 600, 400)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                val v = context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    v.vibrate(VibrationEffect.createWaveform(pattern, 0))
                } else {
                    @Suppress("DEPRECATION")
                    v.vibrate(pattern, 0)
                }
            }
        } catch (_: Exception) {
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopVibration(context: Context) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator.cancel()
            } else {
                @Suppress("DEPRECATION")
                val v = context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
                v.cancel()
            }
        } catch (_: Exception) {
        }
    }

    @SuppressLint("MissingPermission")
    private fun placeCall(context: Context, number: String): Map<String, Any> {
        val clean = number.trim()
        if (clean.isEmpty()) {
            PhoneCallMonitor.clearLaptopDialRequested()
            return mapOf("ok" to false, "message" to "Empty phone number")
        }
        return try {
            val hasCallPerm = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.CALL_PHONE
            ) == PackageManager.PERMISSION_GRANTED

            val uri = Uri.fromParts("tel", clean, null)

            if (hasCallPerm && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                try {
                    val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
                    tm.placeCall(uri, Bundle())
                    return mapOf("ok" to true, "message" to "Calling $clean...")
                } catch (_: Exception) {
                }
            }

            if (!hasCallPerm) {
                PhoneCallMonitor.clearLaptopDialRequested()
            }
            val action = if (hasCallPerm) Intent.ACTION_CALL else Intent.ACTION_DIAL
            val intent = Intent(action, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            mapOf("ok" to true, "message" to "Calling $clean...")
        } catch (e: Exception) {
            PhoneCallMonitor.clearLaptopDialRequested()
            mapOf("ok" to false, "message" to "Call failed: ${e.message}")
        }
    }

    @SuppressLint("MissingPermission")
    fun endCall(context: Context): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return mapOf("ok" to false, "message" to "End call requires Android 9+")
        }
        return try {
            val hasPerm = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ANSWER_PHONE_CALLS
            ) == PackageManager.PERMISSION_GRANTED
            if (!hasPerm) {
                return mapOf("ok" to false, "message" to "Grant Phone permission to end calls")
            }
            val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            @Suppress("DEPRECATION")
            val ok = tm.endCall()
            mapOf("ok" to ok, "message" to if (ok) "Call ended" else "No active call")
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "End call failed: ${e.message}")
        }
    }
}
