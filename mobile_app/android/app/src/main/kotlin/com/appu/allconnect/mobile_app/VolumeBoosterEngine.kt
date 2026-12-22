package com.appu.allconnect.mobile_app

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.AudioPlaybackConfiguration
import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.LoudnessEnhancer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.roundToInt

/**
 * Self-boosting Android global background media audio DSP engine (100%..300%)
 * using LoudnessEnhancer (0..+1500 mB) + stereo DynamicsProcessing (API 28+).
 * Strictly filters to USAGE_MEDIA / USAGE_GAME and never boosts voice calls/alarms.
 */
object VolumeBoosterEngine {
    private const val TAG = "VolumeBoosterEngine"
    private const val PREFS = "allconnect_volume_booster"
    private const val KEY_BOOST = "boost_percent"
    private const val KEY_CLARITY = "ai_clarity"

    private val dspExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()

    @Volatile
    private var currentBoostPercent: Int = 100

    @Volatile
    private var currentAiClarity: Boolean = true

    private val enhancers = ConcurrentHashMap<Int, LoudnessEnhancer>()
    private val dynamics = ConcurrentHashMap<Int, DynamicsProcessing>()

    private var playbackCallback: AudioManager.AudioPlaybackCallback? = null
    private var registeredAudioManager: AudioManager? = null

    /**
     * Effective perceptual loudness curve:
     * 100% -> 0 mB (0.0 dB)
     * 200% -> +800 mB (+8.0 dB)
     * 300% -> +1500 mB (+15.0 dB)
     */
    fun percentToMillibels(percent: Int): Int {
        val clamped = percent.coerceIn(100, 300)
        if (clamped <= 100) return 0
        val t = (clamped - 100) / 200.0
        return (t * 1500.0).roundToInt().coerceIn(0, 1500)
    }

    fun getState(context: Context): Map<String, Any> {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val pct = prefs.getInt(KEY_BOOST, 100).coerceIn(100, 300)
        val clarity = prefs.getBoolean(KEY_CLARITY, true)
        currentBoostPercent = pct
        currentAiClarity = clarity
        val activeSessions = enhancers.values.count {
            try {
                it.enabled
            } catch (_: Exception) {
                false
            }
        }
        return mapOf(
            "boost_percent" to pct,
            "ai_clarity" to clarity,
            "gain_db" to (percentToMillibels(pct) / 100.0),
            "active" to (pct > 100 && activeSessions > 0),
            "attached_sessions" to activeSessions
        )
    }

    fun reapplyIfActive(context: Context) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val pct = prefs.getInt(KEY_BOOST, 100).coerceIn(100, 300)
        val clarity = prefs.getBoolean(KEY_CLARITY, true)
        if (pct > 100) {
            dspExecutor.execute {
                setBoost(context, pct, clarity)
            }
        }
    }

    fun attachControlSession(context: Context, sessionId: Int) {
        if (sessionId <= 0 || currentBoostPercent <= 100) return
        dspExecutor.execute {
            synchronized(lock) {
                if (currentBoostPercent > 100) {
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
            }
        }
    }

    fun setBoost(context: Context, percent: Int, aiClarity: Boolean): Map<String, Any> {
        val appCtx = context.applicationContext
        val clamped = percent.coerceIn(100, 300)
        currentBoostPercent = clamped
        currentAiClarity = aiClarity

        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putInt(KEY_BOOST, clamped)
            .putBoolean(KEY_CLARITY, aiClarity)
            .apply()

        if (clamped <= 100) {
            releaseAll(appCtx)
            return mapOf(
                "ok" to true,
                "boost_percent" to 100,
                "ai_clarity" to aiClarity,
                "gain_db" to 0.0,
                "active" to false,
                "attached_sessions" to 0,
                "message" to "Self Boost reset to 100%"
            )
        }

        var attachedOk = 0
        synchronized(lock) {
            if (attachToSession(0, clamped, aiClarity)) attachedOk++
            registerPlaybackCallback(appCtx)
            attachedOk += boostActivePlaybackSessions(appCtx, clamped, aiClarity)
        }

        val gainDb = percentToMillibels(clamped) / 100.0
        val ok = attachedOk > 0 || enhancers.isNotEmpty()
        val msg = if (ok) {
            "Boosting $clamped% (+${"%.1f".format(gainDb)} dB)" +
                if (aiClarity) " • AI Clarity" else ""
        } else {
            "Audio effect unavailable on this device output. Start media playback and retry."
        }
        return mapOf(
            "ok" to ok,
            "boost_percent" to clamped,
            "ai_clarity" to aiClarity,
            "gain_db" to gainDb,
            "active" to ok,
            "attached_sessions" to enhancers.size,
            "message" to msg
        )
    }

    fun resetAndRelease(context: Context) {
        val appCtx = context.applicationContext
        currentBoostPercent = 100
        currentAiClarity = true
        appCtx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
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
        val targetMb = percentToMillibels(percent)
        var enhancerReady = false
        try {
            val le = enhancers[sessionId] ?: LoudnessEnhancer(sessionId).also {
                enhancers[sessionId] = it
            }
            le.setTargetGain(targetMb)
            le.enabled = true
            enhancerReady = le.enabled && le.hasControl()
            if (!enhancerReady) {
                Log.w(TAG, "LoudnessEnhancer lacks control on session=$sessionId (enabled=${le.enabled})")
            }
        } catch (e: Exception) {
            Log.w(TAG, "LoudnessEnhancer failed on session=$sessionId: ${e.message}")
            enhancers.remove(sessionId)?.let { old ->
                try { old.release() } catch (_: Exception) {}
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                if (!aiClarity) {
                    dynamics.remove(sessionId)?.let { dp ->
                        try {
                            dp.enabled = false
                            dp.release()
                        } catch (_: Exception) {
                        }
                    }
                    return enhancerReady
                }
                val dp = dynamics[sessionId] ?: createDynamicsProcessor(sessionId)?.also {
                    dynamics[sessionId] = it
                }
                if (dp != null) {
                    applyClarityProfile(dp, percent)
                    dp.enabled = true
                }
            } catch (e: Exception) {
                Log.w(TAG, "DynamicsProcessing failed on session=$sessionId: ${e.message}")
            }
        }
        return enhancerReady
    }

    private fun createDynamicsProcessor(sessionId: Int): DynamicsProcessing? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        val config = DynamicsProcessing.Config.Builder(
            DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
            2, // Stereo
            true,
            4,
            true,
            2,
            false,
            0,
            true
        ).build()
        return try {
            DynamicsProcessing(1000, sessionId, config)
        } catch (_: Exception) {
            DynamicsProcessing(0, sessionId, config)
        }
    }

    private fun applyClarityProfile(dp: DynamicsProcessing, percent: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        val extraDb = ((percent - 100) / 200.0f * 2.5f).coerceIn(0f, 2.5f)
        dp.setInputGainAllChannelsTo(extraDb)

        // Stereo speaker-protection EQ: trim sub-bass rattle (~90 Hz), clean mud, lift vocals (2.2 kHz), smooth hiss.
        val preEq = DynamicsProcessing.Eq(true, true, 4)
        preEq.getBand(0).apply {
            isEnabled = true
            cutoffFrequency = 90f
            gain = -2.0f
        }
        preEq.getBand(1).apply {
            isEnabled = true
            cutoffFrequency = 280f
            gain = -1.0f
        }
        preEq.getBand(2).apply {
            isEnabled = true
            cutoffFrequency = 2200f
            gain = 2.0f
        }
        preEq.getBand(3).apply {
            isEnabled = true
            cutoffFrequency = 9000f
            gain = -1.2f
        }
        dp.setPreEqAllChannelsTo(preEq)

        // Peak-only MBC preserves LoudnessEnhancer jump while taming distortion/crackling.
        val mbc = DynamicsProcessing.Mbc(true, true, 2)
        mbc.getBand(0).apply {
            isEnabled = true
            cutoffFrequency = 450f
            attackTime = 4f
            releaseTime = 90f
            ratio = 1.8f
            threshold = -6.0f
            kneeWidth = 5f
            noiseGateThreshold = -70f
            expanderRatio = 1f
            preGain = 0f
            postGain = 2.0f
        }
        mbc.getBand(1).apply {
            isEnabled = true
            cutoffFrequency = 20000f
            attackTime = 2f
            releaseTime = 75f
            ratio = 1.8f
            threshold = -6.0f
            kneeWidth = 5f
            noiseGateThreshold = -70f
            expanderRatio = 1f
            preGain = 0f
            postGain = 2.0f
        }
        dp.setMbcAllChannelsTo(mbc)

        // Soft brickwall limiter at -0.5 dB prevents clipping while keeping audio loud and punchy.
        val limiter = DynamicsProcessing.Limiter(true, true, 0, 2f, 80f, 10f, -0.5f, 0f)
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
                if (currentBoostPercent <= 100) return
                dspExecutor.execute {
                    synchronized(lock) {
                        configs?.forEach { cfg ->
                            if (!isBoostableUsage(cfg)) return@forEach
                            try {
                                val sessionId = cfg.javaClass.getMethod("getAudioSessionId").invoke(cfg) as? Int
                                if (sessionId != null && sessionId > 0) {
                                    attachToSession(sessionId, currentBoostPercent, currentAiClarity)
                                }
                            } catch (_: Exception) {
                            }
                        }
                    }
                }
            }
        }
        am.registerAudioPlaybackCallback(cb, mainHandler)
        playbackCallback = cb
        registeredAudioManager = am
    }

    private fun boostActivePlaybackSessions(appCtx: Context, percent: Int, aiClarity: Boolean): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return 0
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return 0
        var count = 0
        try {
            am.activePlaybackConfigurations.forEach { cfg ->
                if (!isBoostableUsage(cfg)) return@forEach
                try {
                    val sessionId = cfg.javaClass.getMethod("getAudioSessionId").invoke(cfg) as? Int
                    if (sessionId != null && sessionId > 0 && attachToSession(sessionId, percent, aiClarity)) {
                        count++
                    }
                } catch (_: Exception) {
                }
            }
        } catch (_: Exception) {
        }
        return count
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
        }
    }
}
