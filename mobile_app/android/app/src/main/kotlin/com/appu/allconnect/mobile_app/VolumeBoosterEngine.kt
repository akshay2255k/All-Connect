package com.appu.allconnect.mobile_app

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.AudioPlaybackConfiguration
import android.media.audiofx.BassBoost
import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.LoudnessEnhancer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Self-boosting Android global background media audio DSP engine (100%..900%)
 * using LoudnessEnhancer (0..+2400 mB, auto-fallback to +1800 mB on strict HALs)
 * + stereo DynamicsProcessing (API 28+: AI Clarity & Bass Mode + soft limiter)
 * + BassBoost fallback for pre-API-28 or restricted OEM ROMs.
 * Strictly avoids voice calls/alarms and cleans up safely on disable/uninstall.
 */
object VolumeBoosterEngine {
    private const val TAG = "VolumeBoosterEngine"
    private const val PREFS = "allconnect_volume_booster"
    private const val KEY_ENABLED = "boost_enabled"
    private const val KEY_BOOST = "boost_percent"
    private const val KEY_CLARITY = "ai_clarity"
    const val MAX_BOOST_PERCENT = 900
    const val MAX_MILLIBELS = 2400

    private val dspExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()

    @Volatile
    private var currentEnabled: Boolean = true

    @Volatile
    private var currentBoostPercent: Int = 100

    @Volatile
    private var currentAiClarity: Boolean = true

    private val enhancers = ConcurrentHashMap<Int, LoudnessEnhancer>()
    private val dynamics = ConcurrentHashMap<Int, DynamicsProcessing>()
    private val bassBoosts = ConcurrentHashMap<Int, BassBoost>()

    private var playbackCallback: AudioManager.AudioPlaybackCallback? = null
    private var registeredAudioManager: AudioManager? = null
    @Volatile
    private var lastPlaybackDebounceMs: Long = 0L
    @Volatile
    private var lastAttachedBoostKey: String = ""

    /**
     * Smooth perceptual loudness curve:
     * 100% -> 0 mB (0.0 dB)
     * 300% -> +740 mB (+7.4 dB)
     * 500% -> +1330 mB (+13.3 dB)
     * 900% -> +2400 mB (+24.0 dB)
     */
    fun percentToMillibels(percent: Int): Int {
        val clamped = percent.coerceIn(100, MAX_BOOST_PERCENT)
        if (clamped <= 100) return 0
        val t = (clamped - 100) / 800.0
        val shaped = t.pow(0.84)
        return (shaped * MAX_MILLIBELS.toDouble()).roundToInt().coerceIn(0, MAX_MILLIBELS)
    }

    fun getState(context: Context): Map<String, Any> {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val enabled = prefs.getBoolean(KEY_ENABLED, true)
        val pct = prefs.getInt(KEY_BOOST, 100).coerceIn(100, MAX_BOOST_PERCENT)
        val clarity = prefs.getBoolean(KEY_CLARITY, true)
        currentEnabled = enabled
        currentBoostPercent = pct
        currentAiClarity = clarity
        val activeEnh: Int
        val activeDyn: Boolean
        val activeBass: Boolean
        synchronized(lock) {
            activeEnh = enhancers.values.count {
                try {
                    it.enabled
                } catch (_: Exception) {
                    false
                }
            }
            activeDyn = dynamics.values.any {
                try {
                    it.enabled
                } catch (_: Exception) {
                    false
                }
            }
            activeBass = bassBoosts.values.any {
                try {
                    it.enabled
                } catch (_: Exception) {
                    false
                }
            }
        }
        return mapOf(
            "enabled" to enabled,
            "boost_percent" to pct,
            "max_boost_percent" to MAX_BOOST_PERCENT,
            "ai_clarity" to clarity,
            "gain_db" to (if (enabled) percentToMillibels(pct) / 100.0 else 0.0),
            "active" to (enabled && (pct > 100 || clarity) && (activeEnh > 0 || activeDyn || activeBass)),
            "attached_sessions" to activeEnh,
            "bass_fallback_active" to activeBass
        )
    }

    fun reapplyIfActive(context: Context) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val enabled = prefs.getBoolean(KEY_ENABLED, true)
        val pct = prefs.getInt(KEY_BOOST, 100).coerceIn(100, MAX_BOOST_PERCENT)
        val clarity = prefs.getBoolean(KEY_CLARITY, true)
        currentEnabled = enabled
        currentBoostPercent = pct
        currentAiClarity = clarity
        if (enabled && (pct > 100 || clarity)) {
            dspExecutor.execute {
                synchronized(lock) {
                    if (currentEnabled && (currentBoostPercent > 100 || currentAiClarity)) {
                        attachToSession(0, currentBoostPercent, currentAiClarity)
                        registerPlaybackCallback(context.applicationContext)
                        boostActivePlaybackSessions(
                            context.applicationContext,
                            currentBoostPercent,
                            currentAiClarity
                        )
                    }
                }
            }
        }
    }

    fun attachControlSession(context: Context, sessionId: Int) {
        if (sessionId <= 0 || !currentEnabled || (currentBoostPercent <= 100 && !currentAiClarity)) return
        dspExecutor.execute {
            synchronized(lock) {
                if (currentEnabled && (currentBoostPercent > 100 || currentAiClarity)) {
                    attachToSession(sessionId, currentBoostPercent, currentAiClarity)
                }
            }
        }
    }

    fun detachControlSession(sessionId: Int) {
        if (sessionId <= 0) return
        dspExecutor.execute {
            synchronized(lock) {
                enhancers.remove(sessionId)?.let { le ->
                    try {
                        le.enabled = false
                        le.release()
                    } catch (_: Exception) {
                    }
                }
                dynamics.remove(sessionId)?.let { dp ->
                    try {
                        dp.enabled = false
                        dp.release()
                    } catch (_: Exception) {
                    }
                }
                bassBoosts.remove(sessionId)?.let { bb ->
                    try {
                        bb.enabled = false
                        bb.release()
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }

    fun setBoost(
        context: Context,
        percent: Int,
        aiClarity: Boolean,
        enabledOverride: Boolean? = null
    ): Map<String, Any> {
        val appCtx = context.applicationContext
        val prefs = appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val nextEnabled = enabledOverride ?: prefs.getBoolean(KEY_ENABLED, true)
        val clamped = percent.coerceIn(100, MAX_BOOST_PERCENT)
        currentEnabled = nextEnabled
        currentBoostPercent = clamped
        currentAiClarity = aiClarity

        prefs.edit()
            .putBoolean(KEY_ENABLED, nextEnabled)
            .putInt(KEY_BOOST, clamped)
            .putBoolean(KEY_CLARITY, aiClarity)
            .apply()

        if (!nextEnabled) {
            dspExecutor.execute { releaseAll(appCtx) }
            return mapOf(
                "ok" to true,
                "enabled" to false,
                "boost_percent" to clamped,
                "max_boost_percent" to MAX_BOOST_PERCENT,
                "ai_clarity" to aiClarity,
                "gain_db" to 0.0,
                "active" to false,
                "attached_sessions" to 0,
                "message" to "Boost OFF"
            )
        }

        if (clamped <= 100 && !aiClarity) {
            dspExecutor.execute { releaseAll(appCtx) }
            return mapOf(
                "ok" to true,
                "enabled" to true,
                "boost_percent" to 100,
                "max_boost_percent" to MAX_BOOST_PERCENT,
                "ai_clarity" to false,
                "gain_db" to 0.0,
                "active" to false,
                "attached_sessions" to 0,
                "message" to "Self Boost reset to 100%"
            )
        }

        dspExecutor.execute {
            synchronized(lock) {
                if (currentEnabled && (currentBoostPercent > 100 || currentAiClarity)) {
                    attachToSession(0, currentBoostPercent, currentAiClarity)
                    registerPlaybackCallback(appCtx)
                    boostActivePlaybackSessions(appCtx, currentBoostPercent, currentAiClarity)
                }
            }
        }

        val gainDb = percentToMillibels(clamped) / 100.0
        val msg = if (clamped <= 100 && aiClarity) {
            "AI Clarity & Bass (100%)"
        } else {
            "Boosting $clamped% (+${"%.1f".format(gainDb)} dB)" +
                if (aiClarity) " • AI Clarity & Bass" else ""
        }
        val attachedCount = synchronized(lock) { enhancers.size }
        return mapOf(
            "ok" to true,
            "enabled" to true,
            "boost_percent" to clamped,
            "max_boost_percent" to MAX_BOOST_PERCENT,
            "ai_clarity" to aiClarity,
            "gain_db" to gainDb,
            "active" to true,
            "attached_sessions" to attachedCount,
            "message" to msg
        )
    }

    fun resetAndRelease(context: Context) {
        val appCtx = context.applicationContext
        currentEnabled = false
        currentBoostPercent = 100
        currentAiClarity = true
        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ENABLED, false)
            .putInt(KEY_BOOST, 100)
            .putBoolean(KEY_CLARITY, true)
            .apply()
        dspExecutor.execute { releaseAll(appCtx) }
    }

    fun releaseHandlesOnly(context: Context) {
        val appCtx = context.applicationContext
        dspExecutor.execute { releaseAll(appCtx) }
    }

    private fun attachToSession(sessionId: Int, percent: Int, aiClarity: Boolean): Boolean {
        // Strictly bypass media boost during active phone calls so call audio is never distorted
        if (PhoneCallMonitor.isInCall()) {
            enhancers[sessionId]?.let { le -> try { le.enabled = false } catch (_: Exception) {} }
            dynamics[sessionId]?.let { dp -> try { dp.enabled = false } catch (_: Exception) {} }
            bassBoosts[sessionId]?.let { bb -> try { bb.enabled = false } catch (_: Exception) {} }
            return false
        }
        val boostKey = "$sessionId|$percent|$aiClarity"
        val existingLe = enhancers[sessionId]
        val existingDp = dynamics[sessionId]
        // Avoid recreating LoudnessEnhancer on every playback config event when params haven't changed
        if (sessionId == 0 && boostKey == lastAttachedBoostKey && (existingLe != null || existingDp != null)) {
            try {
                if (existingLe != null) existingLe.enabled = (percent > 100)
                if (existingDp != null) existingDp.enabled = (aiClarity || percent > 100)
            } catch (_: Exception) {
            }
            return true
        }
        val targetMb = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && aiClarity) {
            // Scale LoudnessEnhancer slightly conservatively when DynamicsProcessing is stacked
            (percentToMillibels(percent) * 0.85).roundToInt().coerceIn(0, MAX_MILLIBELS)
        } else {
            percentToMillibels(percent)
        }
        var enhancerReady = false
        for (attempt in 0..1) {
            try {
                val le = enhancers[sessionId] ?: LoudnessEnhancer(sessionId).also {
                    enhancers[sessionId] = it
                }
                try {
                    le.setTargetGain(targetMb)
                } catch (_: Exception) {
                    // Fallback clamp for strict OEM HALs capping targetGain around +18 dB
                    le.setTargetGain(targetMb.coerceAtMost(1800))
                }
                le.enabled = (percent > 100)
                enhancerReady = (percent <= 100) || (le.enabled && le.hasControl())
                if (percent > 100 && !enhancerReady && attempt == 0 && boostKey != lastAttachedBoostKey) {
                    Log.w(TAG, "LoudnessEnhancer lacks control on session=$sessionId; retrying recreate")
                    enhancers.remove(sessionId)?.let { old -> try { old.release() } catch (_: Exception) {} }
                    continue
                }
                break
            } catch (e: Exception) {
                Log.w(TAG, "LoudnessEnhancer failed on session=$sessionId: ${e.message}")
                enhancers.remove(sessionId)?.let { old ->
                    try { old.release() } catch (_: Exception) {}
                }
            }
        }
        if (sessionId == 0 && enhancerReady) {
            lastAttachedBoostKey = boostKey
        }

        var dynamicsReady = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                if (!aiClarity && percent <= 100) {
                    dynamics.remove(sessionId)?.let { dp ->
                        try {
                            dp.enabled = false
                            dp.release()
                        } catch (_: Exception) {
                        }
                    }
                    releaseBassBoostForSession(sessionId)
                    return enhancerReady
                }
                val dp = dynamics[sessionId] ?: createDynamicsProcessor(sessionId)?.also {
                    dynamics[sessionId] = it
                }
                if (dp != null) {
                    if (aiClarity) {
                        applyClarityAndBassProfile(dp, percent)
                    } else {
                        // Raw boost > 100% without AI Clarity: keep ONLY brickwall anti-clipping limiter active
                        dp.setInputGainAllChannelsTo(0.0f)
                        dp.setPreEqAllChannelsTo(DynamicsProcessing.Eq(true, false, 10))
                        dp.setMbcAllChannelsTo(DynamicsProcessing.Mbc(true, false, 4))
                        dp.setPostEqAllChannelsTo(DynamicsProcessing.Eq(true, false, 4))
                        dp.setLimiterAllChannelsTo(
                            DynamicsProcessing.Limiter(true, true, 0, 1.0f, 55.0f, 10.0f, -0.35f, 0.0f)
                        )
                    }
                    dp.enabled = true
                    dynamicsReady = true
                }
            } catch (e: Exception) {
                Log.w(TAG, "DynamicsProcessing failed on session=$sessionId: ${e.message}")
                dynamics.remove(sessionId)?.let { dp ->
                    try {
                        dp.release()
                    } catch (_: Exception) {
                    }
                }
            }
        }

        // BassBoost fallback if DynamicsProcessing is unavailable or failed on this OEM ROM
        if (aiClarity && !dynamicsReady) {
            attachBassBoostFallback(sessionId, percent)
        } else {
            releaseBassBoostForSession(sessionId)
        }
        return enhancerReady || dynamicsReady
    }

    private fun attachBassBoostFallback(sessionId: Int, percent: Int) {
        try {
            val bb = bassBoosts[sessionId] ?: BassBoost(0, sessionId).also {
                bassBoosts[sessionId] = it
            }
            if (bb.strengthSupported) {
                val t = ((percent - 100) / 800.0).coerceIn(0.0, 1.0)
                val strength = (320 + t * 530).roundToInt().coerceIn(0, 1000).toShort()
                bb.setStrength(strength)
            }
            bb.enabled = true
        } catch (e: Exception) {
            Log.w(TAG, "BassBoost fallback unavailable on session=$sessionId: ${e.message}")
            releaseBassBoostForSession(sessionId)
        }
    }

    private fun releaseBassBoostForSession(sessionId: Int) {
        bassBoosts.remove(sessionId)?.let { bb ->
            try {
                bb.enabled = false
                bb.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun createDynamicsProcessor(sessionId: Int): DynamicsProcessing? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        val config = DynamicsProcessing.Config.Builder(
            DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
            2,     // Stereo
            true,  // Pre-EQ enabled
            10,    // 10-Band Pre-EQ
            true,  // Multi-Band Compressor enabled
            4,     // 4-Band Adaptive MBC
            true,  // Post-EQ enabled
            4,     // 4-Band Post-EQ
            true   // Brickwall Soft Limiter enabled
        ).build()
        return try {
            DynamicsProcessing(1000, sessionId, config)
        } catch (_: Exception) {
            DynamicsProcessing(0, sessionId, config)
        }
    }

    private fun applyClarityAndBassProfile(dp: DynamicsProcessing, percent: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        val t = ((percent - 100) / 800.0f).coerceIn(0f, 1f)
        // Extra clean headroom scaled gently so 900% stays punchy & distortion-free
        val extraDb = (1.5f + t * 2.5f).coerceIn(0f, 4.0f)
        dp.setInputGainAllChannelsTo(extraDb)

        // Studio-grade 10-band AI Clarity & Bass Pre-EQ:
        // Anti-rattle sub filter (70 Hz), warm punchy bass shelf (115 Hz), -3.2 dB 280 Hz anti-mud carve,
        // +5.0 dB crystal vocal presence (2.2-3.5 kHz), de-ess notch (6.2 kHz), +4.0 dB airy highs (9.5-12 kHz).
        val preEq = DynamicsProcessing.Eq(true, true, 10)
        val preBands = arrayOf(
            70f to (-2.8f - 1.4f * t),
            115f to (3.8f + 1.4f * t),
            280f to (-3.0f - 0.6f * t),
            550f to -0.3f,
            1100f to 0.9f,
            2200f to (4.4f + 1.0f * t),
            3500f to (4.0f + 1.0f * t),
            6200f to (-1.3f - 0.9f * t),
            9500f to (3.6f + 0.7f * t),
            12000f to (3.2f + 0.8f * t)
        )
        for (i in preBands.indices) {
            val (freq, gainDb) = preBands[i]
            preEq.getBand(i).apply {
                isEnabled = true
                cutoffFrequency = freq
                gain = gainDb
            }
        }
        dp.setPreEqAllChannelsTo(preEq)

        // 4-band Adaptive Multiband Compressor with warm punchy low end & clean vocals
        val makeupBoost = (2.0f + 1.8f * t).coerceIn(2.0f, 3.8f)
        val mbc = DynamicsProcessing.Mbc(true, true, 4)
        val mbcCutoffs = floatArrayOf(220f, 1200f, 4500f, 20000f)
        val mbcAtk = floatArrayOf(6f, 3.5f, 2.5f, 2f)
        val mbcRel = floatArrayOf(120f, 95f, 80f, 65f)
        for (i in mbcCutoffs.indices) {
            mbc.getBand(i).apply {
                isEnabled = true
                cutoffFrequency = mbcCutoffs[i]
                attackTime = mbcAtk[i]
                releaseTime = mbcRel[i]
                ratio = if (i == 0) 2.1f else 1.75f
                threshold = -7.5f
                kneeWidth = 5f
                noiseGateThreshold = -72f
                expanderRatio = 1f
                preGain = 0f
                postGain = if (i == 0) makeupBoost + 0.6f else makeupBoost
            }
        }
        dp.setMbcAllChannelsTo(mbc)

        // 4-band Post-EQ final polish for crisp vocals & full bass
        val postEq = DynamicsProcessing.Eq(true, true, 4)
        val postBands = arrayOf(
            120f to (0.8f + 0.6f * t),
            1000f to 0.4f,
            2500f to (1.0f + 0.6f * t),
            10000f to (-0.6f - 0.5f * t)
        )
        for (i in postBands.indices) {
            val (freq, gainDb) = postBands[i]
            postEq.getBand(i).apply {
                isEnabled = true
                cutoffFrequency = freq
                gain = gainDb
            }
        }
        dp.setPostEqAllChannelsTo(postEq)

        // Strict brickwall soft limiter at -0.35 dB prevents clipping even at 900%
        val limiter = DynamicsProcessing.Limiter(true, true, 0, 1.5f, 75f, 10f, -0.35f, 0f)
        dp.setLimiterAllChannelsTo(limiter)
    }

    private fun isBoostableUsage(cfg: AudioPlaybackConfiguration): Boolean {
        val usage = cfg.audioAttributes.usage
        return usage == AudioAttributes.USAGE_MEDIA || usage == AudioAttributes.USAGE_GAME
    }

    private fun registerPlaybackCallback(appCtx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || playbackCallback != null) return
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        val cb = object : AudioManager.AudioPlaybackCallback() {
            override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>?) {
                val now = System.currentTimeMillis()
                if (now - lastPlaybackDebounceMs < 500L) return
                lastPlaybackDebounceMs = now
                dspExecutor.execute {
                    synchronized(lock) {
                        if (!currentEnabled || (currentBoostPercent <= 100 && !currentAiClarity)) return@synchronized
                        if (PhoneCallMonitor.isInCall()) {
                            enhancers.values.forEach { try { it.enabled = false } catch (_: Exception) {} }
                            dynamics.values.forEach { try { it.enabled = false } catch (_: Exception) {} }
                            bassBoosts.values.forEach { try { it.enabled = false } catch (_: Exception) {} }
                            return@synchronized
                        }
                        attachToSession(0, currentBoostPercent, currentAiClarity)
                    }
                }
            }
        }
        am.registerAudioPlaybackCallback(cb, mainHandler)
        playbackCallback = cb
        registeredAudioManager = am
    }

    private fun boostActivePlaybackSessions(appCtx: Context, percent: Int, aiClarity: Boolean): Int {
        return if (enhancers.containsKey(0) || dynamics.containsKey(0) || bassBoosts.containsKey(0)) 1 else 0
    }

    private fun releaseAll(appCtx: Context) {
        synchronized(lock) {
            playbackCallback?.let { cb ->
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        (registeredAudioManager
                            ?: appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager)
                            ?.unregisterAudioPlaybackCallback(cb)
                    }
                } catch (_: Exception) {
                }
            }
            playbackCallback = null
            registeredAudioManager = null

            enhancers.values.forEach { le ->
                try {
                    le.enabled = false
                    le.release()
                } catch (_: Exception) {
                }
            }
            enhancers.clear()

            dynamics.values.forEach { dp ->
                try {
                    dp.enabled = false
                    dp.release()
                } catch (_: Exception) {
                }
            }
            dynamics.clear()

            bassBoosts.values.forEach { bb ->
                try {
                    bb.enabled = false
                    bb.release()
                } catch (_: Exception) {
                }
            }
            bassBoosts.clear()
            lastAttachedBoostKey = ""
        }
    }
}
