package com.appu.allconnect.mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract
import android.telephony.PhoneStateListener
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat

object PhoneCallMonitor {

    @Volatile
    var onCallStateChanged: ((Map<String, Any>) -> Unit)? = null

    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val contactExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    @Volatile
    private var started = false

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var currentState: String = "idle" // idle, ringing, active

    @Volatile
    private var currentDirection: String = "incoming" // incoming | outgoing

    @Volatile
    private var currentPhase: String = "idle" // idle | ringing | dialing | active

    @Volatile
    private var lastDialedNumber: String = ""

    @Volatile
    private var currentNumber: String = ""

    @Volatile
    private var currentName: String = ""

    fun isInCall(): Boolean = currentState != "idle"

    @Volatile
    private var audioOnPc: Boolean = false

    @Volatile
    private var laptopAnswerRequested: Boolean = false

    @Volatile
    private var muted: Boolean = false

    @Volatile
    private var speakerOn: Boolean = false

    @Volatile
    private var muteSupported: Boolean = true

    @Volatile
    private var speakerSupported: Boolean = true

    @Volatile
    private var stateTs: Long = 0L

    @Volatile
    private var telephonyCallbackAny: Any? = null

    @Suppress("DEPRECATION")
    @Volatile
    private var legacyPhoneListener: PhoneStateListener? = null

    @Volatile
    private var stateReceiver: BroadcastReceiver? = null

    fun start(context: Context) {
        val appCtx = context.applicationContext
        appContext = appCtx

        if (!AppPowerState.isEnabled(appCtx)) {
            stop(appCtx)
            return
        }

        val hasPhoneState = ContextCompat.checkSelfPermission(
            appCtx,
            Manifest.permission.READ_PHONE_STATE
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasPhoneState) {
            return
        }

        synchronized(lock) {
            if (started) return
            started = true

            // Register BroadcastReceiver for ACTION_PHONE_STATE_CHANGED to capture incoming number
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, intent: Intent?) {
                    if (intent?.action != TelephonyManager.ACTION_PHONE_STATE_CHANGED) return
                    val stateStr = intent.getStringExtra(TelephonyManager.EXTRA_STATE) ?: ""
                    @Suppress("DEPRECATION")
                    val extraNum = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER) ?: ""
                    val mapped = when (stateStr) {
                        TelephonyManager.EXTRA_STATE_RINGING -> TelephonyManager.CALL_STATE_RINGING
                        TelephonyManager.EXTRA_STATE_OFFHOOK -> TelephonyManager.CALL_STATE_OFFHOOK
                        TelephonyManager.EXTRA_STATE_IDLE -> TelephonyManager.CALL_STATE_IDLE
                        else -> return
                    }
                    handleRawCallState(appCtx, mapped, extraNum)
                }
            }
            try {
                ContextCompat.registerReceiver(
                    appCtx,
                    receiver,
                    IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED),
                    ContextCompat.RECEIVER_EXPORTED
                )
                stateReceiver = receiver
            } catch (_: Exception) {
            }

            // Also register TelephonyCallback (API 31+) or PhoneStateListener for immediate transitions
            val tm = appCtx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            if (tm != null) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        registerApi31Callback(appCtx, tm)
                    } else {
                        registerLegacyListener(appCtx, tm)
                    }
                } catch (_: Exception) {
                }
            }
        }
    }

    fun stop(context: Context? = null) {
        val ctx = context?.applicationContext ?: appContext
        synchronized(lock) {
            if (!started) return
            started = false
            if (ctx != null) {
                stateReceiver?.let { r ->
                    try {
                        ctx.unregisterReceiver(r)
                    } catch (_: Exception) {
                    }
                }
                val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                if (tm != null) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        (telephonyCallbackAny as? TelephonyCallback)?.let { cb ->
                            try {
                                tm.unregisterTelephonyCallback(cb)
                            } catch (_: Exception) {
                            }
                        }
                    } else {
                        @Suppress("DEPRECATION")
                        legacyPhoneListener?.let { l ->
                            try {
                                tm.listen(l, PhoneStateListener.LISTEN_NONE)
                            } catch (_: Exception) {
                            }
                        }
                    }
                }
            }
            stateReceiver = null
            telephonyCallbackAny = null
            legacyPhoneListener = null
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    @SuppressLint("MissingPermission")
    private fun registerApi31Callback(appCtx: Context, tm: TelephonyManager) {
        val cb = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
            override fun onCallStateChanged(state: Int) {
                handleRawCallState(appCtx, state, "")
            }
        }
        tm.registerTelephonyCallback(ContextCompat.getMainExecutor(appCtx), cb)
        telephonyCallbackAny = cb
    }

    @Suppress("DEPRECATION")
    private fun registerLegacyListener(appCtx: Context, tm: TelephonyManager) {
        val listener = object : PhoneStateListener() {
            @Deprecated("Deprecated in Java")
            override fun onCallStateChanged(state: Int, phoneNumber: String?) {
                handleRawCallState(appCtx, state, phoneNumber ?: "")
            }
        }
        tm.listen(listener, PhoneStateListener.LISTEN_CALL_STATE)
        legacyPhoneListener = listener
    }

    private var laptopDialRequestedAtMs = 0L

    fun markLaptopDialRequested(number: String = "") {
        synchronized(lock) {
            laptopAnswerRequested = true
            laptopDialRequestedAtMs = System.currentTimeMillis()
            if (number.isNotBlank()) {
                lastDialedNumber = number.trim()
                currentDirection = "outgoing"
                currentPhase = "dialing"
                currentNumber = number.trim()
            }
        }
        val ctx = appContext
        if (ctx != null && number.isNotBlank()) {
            val numTrim = number.trim()
            contactExecutor.execute {
                val resolved = resolveContactName(ctx, numTrim)
                if (resolved.isNotEmpty()) {
                    synchronized(lock) {
                        if (currentNumber == numTrim && currentName != resolved) {
                            currentName = resolved
                        }
                    }
                    emitState()
                }
            }
        }
    }

    fun updateCallerIdentityFromNotification(
        context: Context,
        name: String,
        number: String,
        directionHint: String
    ) {
        val cleanName = name.trim()
        val cleanNum = number.trim()
        val cleanDir = directionHint.trim().lowercase()
        var shouldEmit = false
        var needsContactLookup = false
        synchronized(lock) {
            if (cleanDir == "outgoing" || cleanDir == "incoming") {
                if (currentDirection != cleanDir) {
                    currentDirection = cleanDir
                    shouldEmit = currentState != "idle"
                }
                if (cleanDir == "outgoing" && currentState == "active" && currentPhase == "idle") {
                    currentPhase = "dialing"
                    shouldEmit = true
                }
            }
            if (cleanNum.isNotEmpty() && (currentNumber.isEmpty() || currentNumber != cleanNum)) {
                currentNumber = cleanNum
                shouldEmit = currentState != "idle"
            }
            if (cleanName.isNotEmpty() &&
                cleanName != currentName &&
                !cleanName.equals("Incoming Call", true) &&
                !cleanName.equals("Active Call", true)
            ) {
                currentName = cleanName
                shouldEmit = currentState != "idle"
            } else if (cleanName.isEmpty() && cleanNum.isNotEmpty()) {
                needsContactLookup = true
            }
        }
        if (shouldEmit) {
            emitState()
        }
        if (needsContactLookup) {
            val appCtx = context.applicationContext
            contactExecutor.execute {
                val resolved = resolveContactName(appCtx, cleanNum)
                if (resolved.isNotEmpty()) {
                    var changed = false
                    synchronized(lock) {
                        if (currentNumber == cleanNum && currentName != resolved &&
                            !resolved.equals("Incoming Call", true) && !resolved.equals("Active Call", true)
                        ) {
                            currentName = resolved
                            changed = currentState != "idle"
                        }
                    }
                    if (changed) emitState()
                }
            }
        }
    }

    fun clearLaptopDialRequested() {
        synchronized(lock) {
            laptopAnswerRequested = false
            laptopDialRequestedAtMs = 0L
        }
    }

    fun getCurrentCallState(context: Context): Map<String, Any> {
        synchronized(lock) {
            return buildStateMapLocked()
        }
    }

    fun onAnswerOnPcTriggered(context: Context): Map<String, Any> {
        val appCtx = context.applicationContext
        synchronized(lock) {
            laptopAnswerRequested = true
            laptopDialRequestedAtMs = 0L
        }
        val accepted = PhoneCompanionController.acceptRingingCall(appCtx)
        if (!accepted["ok"].toString().toBoolean()) {
            synchronized(lock) {
                laptopAnswerRequested = false
            }
            return accepted
        }
        val alreadyActive = synchronized(lock) { currentState == "active" }
        if (alreadyActive) {
            synchronized(lock) {
                audioOnPc = true
                laptopAnswerRequested = false
            }
            PhoneCompanionController.setCallAudioRoute(appCtx, true)
            mainHandler.postDelayed({
                val shouldRoute = synchronized(lock) { audioOnPc && currentState == "active" }
                if (shouldRoute && !PhoneCompanionController.isCallAudioOnBluetooth(appCtx)) {
                    PhoneCompanionController.setCallAudioRoute(appCtx, true)
                    emitState()
                }
            }, 450L)
        }
        emitState()
        return mapOf("ok" to true, "message" to "Answered call & routing audio to laptop")
    }

    fun setAudioOnPc(context: Context, toPc: Boolean): Map<String, Any> {
        val appCtx = context.applicationContext
        val res = PhoneCompanionController.setCallAudioRoute(appCtx, toPc)
        val ok = res["ok"] == true
        if (ok) {
            synchronized(lock) {
                audioOnPc = toPc
                if (!toPc) {
                    laptopAnswerRequested = false
                    laptopDialRequestedAtMs = 0L
                }
            }
            emitState()
            if (toPc) {
                mainHandler.postDelayed({
                    val stillPc = synchronized(lock) { audioOnPc && currentState == "active" }
                    if (stillPc) {
                        PhoneCompanionController.setCallAudioRoute(appCtx, true)
                        emitState()
                    }
                }, 350L)
                mainHandler.postDelayed({
                    val stillPc = synchronized(lock) { audioOnPc && currentState == "active" }
                    if (stillPc) {
                        PhoneCompanionController.setCallAudioRoute(appCtx, true)
                        emitState()
                    }
                }, 900L)
            }
        }
        return res
    }

    fun setCallMute(context: Context, mute: Boolean): Map<String, Any> {
        val appCtx = context.applicationContext
        val res = PhoneCompanionController.setCallMute(appCtx, mute)
        val actualMuted = res["muted"] as? Boolean ?: PhoneCompanionController.isCallMuteOn(appCtx)
        val supported = res["mute_supported"] as? Boolean ?: (res["ok"] == true)
        synchronized(lock) {
            muted = actualMuted
            muteSupported = supported
        }
        emitState()
        return res
    }

    fun setCallSpeaker(context: Context, on: Boolean): Map<String, Any> {
        val appCtx = context.applicationContext
        val res = PhoneCompanionController.setCallSpeaker(appCtx, on)
        val actualSpeaker = res["speaker_on"] as? Boolean ?: PhoneCompanionController.isCallSpeakerOn(appCtx)
        val supported = res["speaker_supported"] as? Boolean ?: (res["ok"] == true)
        synchronized(lock) {
            speakerOn = actualSpeaker
            if (actualSpeaker) {
                audioOnPc = false
            }
            speakerSupported = supported
        }
        emitState()
        return res
    }

    private fun handleRawCallState(appCtx: Context, rawState: Int, incomingNumber: String) {
        if (!AppPowerState.isEnabled(appCtx)) return

        val cleanNum = incomingNumber.trim()
        var changed = false
        var routeToPcNow = false
        var clearRouteNow = false
        var shouldLookupContact = false

        synchronized(lock) {
            when (rawState) {
                TelephonyManager.CALL_STATE_RINGING -> {
                    val prev = currentState
                    currentState = "ringing"
                    currentDirection = "incoming"
                    currentPhase = "ringing"
                    if (prev != "ringing") {
                        stateTs = System.currentTimeMillis() / 1000L
                        audioOnPc = false
                        muted = false
                        changed = true
                    }
                    if (cleanNum.isNotEmpty() && cleanNum != currentNumber) {
                        currentNumber = cleanNum
                        changed = true
                        shouldLookupContact = true
                    }
                    val nextName = if (currentName.isNotBlank() && !currentName.equals("Active Call", true)) currentName
                        else currentNumber.ifEmpty { "Incoming Call" }
                    if (nextName != currentName) {
                        currentName = nextName
                        changed = true
                    }
                }

                TelephonyManager.CALL_STATE_OFFHOOK -> {
                    val prev = currentState
                    if (prev != "active") {
                        if (prev == "idle") {
                            // OFFHOOK with no preceding RINGING => Outgoing call!
                            currentDirection = "outgoing"
                            currentPhase = "dialing"
                            if (cleanNum.isEmpty() && lastDialedNumber.isNotEmpty()) {
                                currentNumber = lastDialedNumber
                            }
                        } else {
                            currentDirection = "incoming"
                            currentPhase = "active"
                        }
                        currentState = "active"
                        stateTs = System.currentTimeMillis() / 1000L
                        changed = true
                        val dialFresh = laptopDialRequestedAtMs == 0L ||
                            (System.currentTimeMillis() - laptopDialRequestedAtMs) <= 15000L
                        if (laptopAnswerRequested && dialFresh) {
                            laptopAnswerRequested = false
                            laptopDialRequestedAtMs = 0L
                            audioOnPc = true
                            routeToPcNow = true
                        } else {
                            laptopAnswerRequested = false
                            laptopDialRequestedAtMs = 0L
                            // CRITICAL: Call answered normally on phone (or dialed on phone) -> DO NOT hijack audio!
                            audioOnPc = false
                        }
                    }
                    if (cleanNum.isNotEmpty() && currentNumber.isEmpty()) {
                        currentNumber = cleanNum
                        currentName = cleanNum
                        changed = true
                        shouldLookupContact = true
                    } else if (currentName.isEmpty()) {
                        currentName = currentNumber.ifEmpty {
                            if (currentDirection == "outgoing") "Outgoing Call" else "Active Call"
                        }
                    }
                }

                TelephonyManager.CALL_STATE_IDLE -> {
                    if (currentState != "idle") {
                        clearRouteNow = audioOnPc || muted || speakerOn
                        currentState = "idle"
                        currentDirection = "incoming"
                        currentPhase = "idle"
                        lastDialedNumber = ""
                        currentNumber = ""
                        currentName = ""
                        audioOnPc = false
                        laptopAnswerRequested = false
                        muted = false
                        speakerOn = false
                        stateTs = System.currentTimeMillis() / 1000L
                        changed = true
                    }
                }
            }
        }

        if (routeToPcNow) {
            PhoneCompanionController.setCallAudioRoute(appCtx, true)
            mainHandler.postDelayed({
                val stillPc = synchronized(lock) { audioOnPc && currentState == "active" }
                if (stillPc && !PhoneCompanionController.isCallAudioOnBluetooth(appCtx)) {
                    PhoneCompanionController.setCallAudioRoute(appCtx, true)
                    emitState()
                }
            }, 450L)
        } else if (clearRouteNow) {
            PhoneCompanionController.setCallAudioRoute(appCtx, false)
            PhoneCompanionController.setCallMute(appCtx, false)
            PhoneCompanionController.setCallSpeaker(appCtx, false)
        }

        if (changed) {
            emitState()
        }
        if (shouldLookupContact && cleanNum.isNotEmpty()) {
            contactExecutor.execute {
                val resolved = resolveContactName(appCtx, cleanNum)
                if (resolved.isNotEmpty()) {
                    var updated = false
                    synchronized(lock) {
                        if (currentNumber == cleanNum && currentName != resolved && currentState != "idle") {
                            currentName = resolved
                            updated = true
                        }
                    }
                    if (updated) emitState()
                }
            }
        }
    }

    private fun resolveContactName(context: Context, phoneNumber: String): String {
        val hasContacts = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_CONTACTS
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasContacts || phoneNumber.isBlank()) return ""

        return try {
            val uri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(phoneNumber)
            )
            val projection = arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME)
            context.contentResolver.query(uri, projection, null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val idx = c.getColumnIndex(ContactsContract.PhoneLookup.DISPLAY_NAME)
                    if (idx >= 0) {
                        return c.getString(idx)?.trim() ?: ""
                    }
                }
            }
            ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun emitState() {
        val map = synchronized(lock) { buildStateMapLocked() }
        mainHandler.post {
            onCallStateChanged?.invoke(map)
        }
    }

    private fun buildStateMapLocked(): Map<String, Any> {
        return mapOf(
            "state" to currentState,
            "direction" to currentDirection,
            "phase" to currentPhase,
            "number" to currentNumber,
            "name" to currentName,
            "audio_on_pc" to audioOnPc,
            "muted" to muted,
            "speaker_on" to speakerOn,
            "mute_supported" to muteSupported,
            "speaker_supported" to speakerSupported,
            "ts" to stateTs
        )
    }
}
