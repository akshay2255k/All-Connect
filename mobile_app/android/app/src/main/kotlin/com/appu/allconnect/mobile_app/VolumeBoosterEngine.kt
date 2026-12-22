package com.appu.allconnect.mobile_app

import android.content.Context
import android.media.AudioManager
import android.media.AudioPlaybackConfiguration
import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.LoudnessEnhancer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.log10
import kotlin.math.roundToInt

/**
 * Self-boosting Android global background audio DSP engine (100%..300%)
 * combining LoudnessEnhancer + DynamicsProcessing (API 28+ multi-band limiter & clarity EQ).
 */
object VolumeBoosterEngine {
    private const val TAG = "VolumeBoosterEngine"
    private const val PREFS = "allconnect_volume_booster"
    private const val KEY_BOOST = "boost_percent"
    private const val KEY_CLARITY = "ai_clarity"

    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var currentBoostPercent: Int = 100

    @Volatile
    private var currentAiClarity: Boolean = true

    private val enhancers = ConcurrentHashMap<Int, LoudnessEnhancer>()
    private val dynamics = ConcurrentHashMap<Int, DynamicsProcessing>()

    private var playbackCallback: AudioManager.AudioPlaybackCallback? = null
    private var registeredAudioManager: AudioManager? = null

    fun percentToMillibels(percent: Int): Int {
        val clamped = percent.coerceIn(100, 300)
        if (clamped <= 100) return 0
        // 20 * log10(ratio) dB -> * 100 for mB (300% = +9.54 dB = 954 mB)
        return (20.0 * log10(clamped / 100.0) * 100.0).roundToInt().coerceIn(0, 954)
    }

    fun getState(context: Context): Map<String, Any> {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val pct = prefs.getInt(KEY_BOOST, 100).coerceIn(100, 300)
        val clarity = prefs.getBoolean(KEY_CLARITY, true)
        currentBoostPercent = pct
        currentAiClarity = clarity
        return mapOf(
            "boost_percent" to pct,
            "ai_clarity" to clarity,
            "gain_db" to (percentToMillibels(pct) / 100.0),
            "active" to (pct > 100),
            "attached_sessions" to enhancers.size
        )
    }

    fun reapplyIfActive(context: Context) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val pct = prefs.getInt(KEY_BOOST, 100).coerceIn(100, 300)
        val clarity = prefs.getBoolean(KEY_CLARITY, true)
        if (pct > 100) {
            setBoost(context, pct, clarity)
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
                "message" to "Self Boost reset to 100%"
            )
        }

        synchronized(lock) {
            attachToSession(0, clamped, aiClarity)
            registerPlaybackCallback(appCtx)
            boostActivePlaybackSessions(appCtx, clamped, aiClarity)
        }

        val gainDb = percentToMillibels(clamped) / 100.0
        return mapOf(
            "ok" to true,
            "boost_percent" to clamped,
            "ai_clarity" to aiClarity,
            "gain_db" to gainDb,
            "active" to true,
            "attached_sessions" to enhancers.size,
            "message" to "Boosting $clamped% (+${"%.1f".format(gainDb)} dB)"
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
        releaseAll(appCtx)
    }

    fun releaseHandlesOnly(context: Context) {
        releaseAll(context.applicationContext)
    }

    private fun attachToSession(sessionId: Int, percent: Int, aiClarity: Boolean) {
        val targetMb = percentToMillibels(percent)
        try {
            val le = enhancers[sessionId] ?: LoudnessEnhancer(sessionId).also {
                enhancers[sessionId] = it
            }
            le.setTargetGain(targetMb)
            le.enabled = true
        } catch (e: Exception) {
            Log.w(TAG, "LoudnessEnhancer failed on session=$sessionId: ${e.message}")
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
                    return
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
    }

    private fun createDynamicsProcessor(sessionId: Int): DynamicsProcessing? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return null
        val config = DynamicsProcessing.Config.Builder(
            DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
            1,
            true,
            4,
            true,
            2,
            false,
            0,
            true
        ).build()
        return DynamicsProcessing(0, sessionId, config)
    }

    private fun applyClarityProfile(dp: DynamicsProcessing, percent: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        val gainDb = (percentToMillibels(percent) / 100.0).toFloat()
        dp.setInputGainAllChannelsTo((gainDb * 0.2f).coerceIn(0f, 3f))

        // Speaker-protection EQ: trim sub-bass rattle, clean low-mid mud, lift vocals, tame hiss.
        val preEq = DynamicsProcessing.Eq(true, true, 4)
        preEq.getBand(0).apply {
            isEnabled = true
            cutoffFrequency = 110f
            gain = -2.2f
        }
        preEq.getBand(1).apply {
            isEnabled = true
            cutoffFrequency = 320f
            gain = -1.2f
        }
        preEq.getBand(2).apply {
            isEnabled = true
            cutoffFrequency = 2200f
            gain = 2.0f
        }
        preEq.getBand(3).apply {
            isEnabled = true
            cutoffFrequency = 9000f
            gain = -1.5f
        }
        dp.setPreEqAllChannelsTo(preEq)

        // Multi-band compressor keeps loud passages balanced & reduces speaker crackling.
        val mbc = DynamicsProcessing.Mbc(true, true, 2)
        mbc.getBand(0).apply {
            isEnabled = true
            cutoffFrequency = 450f
            attackTime = 4f
            releaseTime = 90f
            ratio = 3.5f
            threshold = -14f
            kneeWidth = 6f
            noiseGateThreshold = -70f
            expanderRatio = 1f
            preGain = 0f
            postGain = 1.0f
        }
        mbc.getBand(1).apply {
            isEnabled = true
            cutoffFrequency = 20000f
            attackTime = 2f
            releaseTime = 70f
            ratio = 4.0f
            threshold = -12f
            kneeWidth = 6f
            noiseGateThreshold = -70f
            expanderRatio = 1f
            preGain = 0.5f
            postGain = 1.2f
        }
        dp.setMbcAllChannelsTo(mbc)

        // Brickwall soft limiter protects tiny phone speakers from harsh clipping.
        val limiter = DynamicsProcessing.Limiter(true, true, 0, 2f, 80f, 12f, -1.0f, 0f)
        dp.setLimiterAllChannelsTo(limiter)
    }

    private fun registerPlaybackCallback(appCtx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || playbackCallback != null) return
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        val cb = object : AudioManager.AudioPlaybackCallback() {
            override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>?) {
                if (currentBoostPercent <= 100) return
                synchronized(lock) {
                    configs?.forEach { cfg ->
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
        am.registerAudioPlaybackCallback(cb, mainHandler)
        playbackCallback = cb
        registeredAudioManager = am
    }

    private fun boostActivePlaybackSessions(appCtx: Context, percent: Int, aiClarity: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        try {
            am.activePlaybackConfigurations.forEach { cfg ->
                try {
                    val sessionId = cfg.javaClass.getMethod("getAudioSessionId").invoke(cfg) as? Int
                    if (sessionId != null && sessionId > 0) {
                        attachToSession(sessionId, percent, aiClarity)
                    }
                } catch (_: Exception) {
                }
            }
        } catch (_: Exception) {
        }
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
