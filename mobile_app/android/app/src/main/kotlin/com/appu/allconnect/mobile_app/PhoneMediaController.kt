package com.appu.allconnect.mobile_app

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import kotlin.math.roundToInt

object PhoneMediaController {

    @Volatile
    var onMediaStateChanged: ((Map<String, Any>) -> Unit)? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()

    @Volatile
    private var attachedContext: Context? = null

    @Volatile
    private var activeManager: MediaSessionManager? = null

    @Volatile
    private var sessionsListener: MediaSessionManager.OnActiveSessionsChangedListener? = null

    private val trackedCallbacks = LinkedHashMap<MediaController, MediaController.Callback>()

    @Volatile
    private var lastEmitMs: Long = 0L

    @Volatile
    private var pendingEmitRunnable: Runnable? = null

    @Volatile
    private var savedMusicVolume: Int = -1

    @Volatile
    private var savedRingVolume: Int = -1

    fun attachSessionListener(context: Context) {
        val appCtx = context.applicationContext
        attachedContext = appCtx
        if (!PhoneNotificationListenerService.isAccessGranted(appCtx)) {
            return
        }
        try {
            val msm = appCtx.getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager ?: return
            val comp = ComponentName(appCtx, PhoneNotificationListenerService::class.java)
            synchronized(lock) {
                detachLocked()
                val listener = MediaSessionManager.OnActiveSessionsChangedListener { controllers ->
                    rebindControllerCallbacksLocked(controllers)
                    scheduleEmit(appCtx, immediate = true)
                }
                activeManager = msm
                sessionsListener = listener
                msm.addOnActiveSessionsChangedListener(listener, comp, mainHandler)
                val initial = msm.getActiveSessions(comp)
                rebindControllerCallbacksLocked(initial)
            }
            scheduleEmit(appCtx, immediate = true)
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    fun detachSessionListener() {
        synchronized(lock) {
            detachLocked()
        }
    }

    private fun detachLocked() {
        val msm = activeManager
        val l = sessionsListener
        if (msm != null && l != null) {
            try {
                msm.removeOnActiveSessionsChangedListener(l)
            } catch (_: Exception) {
            }
        }
        sessionsListener = null
        activeManager = null
        for ((ctrl, cb) in trackedCallbacks) {
            try {
                ctrl.unregisterCallback(cb)
            } catch (_: Exception) {
            }
        }
        trackedCallbacks.clear()
    }

    private fun rebindControllerCallbacksLocked(controllers: List<MediaController>?) {
        for ((ctrl, cb) in trackedCallbacks) {
            try {
                ctrl.unregisterCallback(cb)
            } catch (_: Exception) {
            }
        }
        trackedCallbacks.clear()
        val list = controllers ?: return
        val ctx = attachedContext ?: return
        for (ctrl in list) {
            if (ctrl.packageName == ctx.packageName) continue
            val cb = object : MediaController.Callback() {
                override fun onPlaybackStateChanged(state: PlaybackState?) {
                    scheduleEmit(ctx, immediate = false)
                }

                override fun onMetadataChanged(metadata: MediaMetadata?) {
                    scheduleEmit(ctx, immediate = false)
                }

                override fun onSessionDestroyed() {
                    scheduleEmit(ctx, immediate = false)
                }
            }
            try {
                ctrl.registerCallback(cb, mainHandler)
                trackedCallbacks[ctrl] = cb
            } catch (_: Exception) {
            }
        }
    }

    fun notifyStateChanged(context: Context, immediate: Boolean = false) {
        scheduleEmit(context.applicationContext, immediate = immediate)
    }

    private fun scheduleEmit(context: Context, immediate: Boolean) {
        val now = SystemClock.elapsedRealtime()
        val delay = if (immediate) 40L else 220L
        mainHandler.post {
            pendingEmitRunnable?.let { mainHandler.removeCallbacks(it) }
            if (immediate && (now - lastEmitMs) >= 120L) {
                lastEmitMs = SystemClock.elapsedRealtime()
                onMediaStateChanged?.invoke(getState(context))
                return@post
            }
            val r = Runnable {
                lastEmitMs = SystemClock.elapsedRealtime()
                onMediaStateChanged?.invoke(getState(context))
            }
            pendingEmitRunnable = r
            mainHandler.postDelayed(r, delay)
        }
    }

    private fun pickActiveController(context: Context): MediaController? {
        if (!PhoneNotificationListenerService.isAccessGranted(context)) return null
        return try {
            val msm = context.getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager
                ?: return null
            val comp = ComponentName(context, PhoneNotificationListenerService::class.java)
            val sessions = msm.getActiveSessions(comp).filter { it.packageName != context.packageName }
            if (sessions.isEmpty()) return null
            sessions.firstOrNull { ctrl ->
                val st = ctrl.playbackState?.state
                st == PlaybackState.STATE_PLAYING || st == PlaybackState.STATE_BUFFERING
            } ?: sessions.firstOrNull { ctrl ->
                val title = ctrl.metadata?.getString(MediaMetadata.METADATA_KEY_TITLE)
                !title.isNullOrBlank()
            } ?: sessions.firstOrNull()
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveAppName(context: Context, pkg: String): String {
        if (pkg.isBlank()) return ""
        return try {
            val info = context.packageManager.getApplicationInfo(pkg, 0)
            context.packageManager.getApplicationLabel(info)?.toString()?.trim()?.ifEmpty { pkg } ?: pkg
        } catch (_: Exception) {
            pkg
        }
    }

    private fun toPercent(current: Int, max: Int): Int {
        if (max <= 0) return 0
        return ((current.toDouble() / max.toDouble()) * 100.0).roundToInt().coerceIn(0, 100)
    }

    fun getState(context: Context): Map<String, Any> {
        val appCtx = context.applicationContext
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val ctrl = pickActiveController(appCtx)
        val meta = ctrl?.metadata
        val pb = ctrl?.playbackState

        val title = meta?.getString(MediaMetadata.METADATA_KEY_TITLE)?.trim() ?: ""
        val artist = (
            meta?.getString(MediaMetadata.METADATA_KEY_ARTIST)
                ?: meta?.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
                ?: ""
            ).trim()
        val pkg = ctrl?.packageName ?: ""
        val appName = resolveAppName(appCtx, pkg)
        val st = pb?.state ?: PlaybackState.STATE_NONE
        val isPlaying = st == PlaybackState.STATE_PLAYING || st == PlaybackState.STATE_BUFFERING

        val mediaPct = toPercent(
            am.getStreamVolume(AudioManager.STREAM_MUSIC),
            am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        )
        val ringPct = toPercent(
            am.getStreamVolume(AudioManager.STREAM_RING),
            am.getStreamMaxVolume(AudioManager.STREAM_RING)
        )
        val alarmPct = toPercent(
            am.getStreamVolume(AudioManager.STREAM_ALARM),
            am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
        )
        val ringerModeStr = when (am.ringerMode) {
            AudioManager.RINGER_MODE_SILENT -> "silent"
            AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
            else -> "normal"
        }
        val dndAccess = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.isNotificationPolicyAccessGranted
            } catch (_: Exception) {
                false
            }
        } else {
            true
        }

        return mapOf(
            "ok" to true,
            "has_session" to (ctrl != null),
            "is_playing" to isPlaying,
            "title" to title,
            "artist" to artist,
            "app_name" to appName,
            "package_name" to pkg,
            "media_volume" to mediaPct,
            "ring_volume" to ringPct,
            "alarm_volume" to alarmPct,
            "muted" to (mediaPct == 0),
            "ringer_mode" to ringerModeStr,
            "notification_access" to PhoneNotificationListenerService.isAccessGranted(appCtx),
            "dnd_access" to dndAccess,
            "ts" to (System.currentTimeMillis() / 1000L)
        )
    }

    fun sendMediaCommand(context: Context, command: String): Map<String, Any> {
        val appCtx = context.applicationContext
        val cmd = command.trim().lowercase()
        val ctrl = pickActiveController(appCtx)
        var usedController = false

        if (ctrl != null) {
            try {
                val tc = ctrl.transportControls
                when (cmd) {
                    "play_pause" -> {
                        val st = ctrl.playbackState?.state
                        if (st == PlaybackState.STATE_PLAYING || st == PlaybackState.STATE_BUFFERING) {
                            tc.pause()
                        } else {
                            tc.play()
                        }
                        usedController = true
                    }
                    "play" -> {
                        tc.play()
                        usedController = true
                    }
                    "pause" -> {
                        tc.pause()
                        usedController = true
                    }
                    "next" -> {
                        tc.skipToNext()
                        usedController = true
                    }
                    "previous", "prev" -> {
                        tc.skipToPrevious()
                        usedController = true
                    }
                }
            } catch (_: Exception) {
                usedController = false
            }
        }

        if (!usedController) {
            val keyCode = when (cmd) {
                "play_pause" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
                "play" -> KeyEvent.KEYCODE_MEDIA_PLAY
                "pause" -> KeyEvent.KEYCODE_MEDIA_PAUSE
                "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
                "previous", "prev" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
                else -> return mapOf("ok" to false, "message" to "Unknown media command: $command")
            }
            try {
                val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
                am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
            } catch (e: Exception) {
                return mapOf("ok" to false, "message" to "Media control failed: ${e.message}")
            }
        }

        mainHandler.postDelayed({ scheduleEmit(appCtx, immediate = true) }, 180L)
        return getState(appCtx) + mapOf("message" to "Media command '$cmd' executed")
    }

    fun setVolume(context: Context, stream: String, percent: Int): Map<String, Any> {
        val appCtx = context.applicationContext
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val pct = percent.coerceIn(0, 100)
        val streamType = when (stream.trim().lowercase()) {
            "media", "music" -> AudioManager.STREAM_MUSIC
            "ring" -> AudioManager.STREAM_RING
            "alarm" -> AudioManager.STREAM_ALARM
            else -> return mapOf("ok" to false, "message" to "Unknown volume stream: $stream")
        }
        return try {
            val maxVol = am.getStreamMaxVolume(streamType).coerceAtLeast(1)
            val target = ((pct / 100.0) * maxVol.toDouble()).roundToInt().coerceIn(0, maxVol)
            if (streamType == AudioManager.STREAM_RING && pct > 0 && am.ringerMode != AudioManager.RINGER_MODE_NORMAL) {
                try {
                    am.ringerMode = AudioManager.RINGER_MODE_NORMAL
                } catch (_: SecurityException) {
                }
            }
            am.setStreamVolume(streamType, target, 0)
            scheduleEmit(appCtx, immediate = true)
            getState(appCtx) + mapOf("message" to "Updated $stream volume to $pct%")
        } catch (se: SecurityException) {
            mapOf(
                "ok" to false,
                "message" to "Grant Do Not Disturb access on phone to change Ring mode/volume"
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Volume update failed: ${e.message}")
        }
    }

    fun toggleMute(context: Context): Map<String, Any> {
        val appCtx = context.applicationContext
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val curMusic = am.getStreamVolume(AudioManager.STREAM_MUSIC)
        return try {
            if (curMusic > 0) {
                savedMusicVolume = curMusic
                am.setStreamVolume(AudioManager.STREAM_MUSIC, 0, 0)
            } else {
                val maxMusic = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                val restoreMusic = if (savedMusicVolume > 0) savedMusicVolume else (maxMusic / 2).coerceAtLeast(1)
                am.setStreamVolume(AudioManager.STREAM_MUSIC, restoreMusic.coerceAtMost(maxMusic), 0)
            }
            scheduleEmit(appCtx, immediate = true)
            getState(appCtx)
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Mute toggle failed: ${e.message}")
        }
    }

    fun setRingerMode(context: Context, mode: String): Map<String, Any> {
        val appCtx = context.applicationContext
        val am = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val targetMode = when (mode.trim().lowercase()) {
            "normal" -> AudioManager.RINGER_MODE_NORMAL
            "vibrate" -> AudioManager.RINGER_MODE_VIBRATE
            "silent" -> AudioManager.RINGER_MODE_SILENT
            else -> return mapOf("ok" to false, "message" to "Unknown ringer mode: $mode")
        }
        return try {
            am.ringerMode = targetMode
            scheduleEmit(appCtx, immediate = true)
            getState(appCtx) + mapOf("message" to "Ringer set to $mode")
        } catch (se: SecurityException) {
            mapOf(
                "ok" to false,
                "message" to "Grant Do Not Disturb access on phone for Silent/Normal ringer mode"
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Ringer change failed: ${e.message}")
        }
    }
}
