package com.appu.allconnect.mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.util.Base64
import android.util.DisplayMetrics
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean

class ScreenCastService : Service() {

    companion object {
        const val ACTION_START = "com.appu.allconnect.SCREEN_CAST_START"
        const val ACTION_STOP = "com.appu.allconnect.SCREEN_CAST_STOP"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"

        private const val CHANNEL_ID = "all_connect_screen_cast"
        private const val NOTIF_ID = 4401
        private const val TARGET_MAX_WIDTH = 480
        private const val MIN_FRAME_INTERVAL_MS = 75L // ~13 FPS

        @Volatile
        var adaptiveMaxWidth: Int = TARGET_MAX_WIDTH

        @Volatile
        var adaptiveJpegQuality: Int = 55

        fun applyPerformanceTier(tier: String) {
            when (tier.lowercase()) {
                "low" -> {
                    adaptiveMaxWidth = 400
                    adaptiveJpegQuality = 45
                }
                "high" -> {
                    adaptiveMaxWidth = 540
                    adaptiveJpegQuality = 62
                }
                else -> {
                    adaptiveMaxWidth = TARGET_MAX_WIDTH
                    adaptiveJpegQuality = 55
                }
            }
        }

        @Volatile
        var adaptiveSlowMode: Boolean = false

        @Volatile
        var isCasting: Boolean = false

        @Volatile
        var onFrameBytes: ((ByteArray, Int, Int) -> Unit)? = null

        @Volatile
        var onAudioBytes: ((ByteArray) -> Unit)? = null

        @Volatile
        var onFrameCaptured: ((String, Int, Int) -> Unit)? = null

        @Volatile
        var onStatusChanged: ((Boolean, Int, Int, String) -> Unit)? = null
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var captureThread: HandlerThread? = null
    private var captureHandler: Handler? = null
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var audioRecord: AudioRecord? = null
    private var audioThread: Thread? = null
    private val audioRunning = AtomicBoolean(false)

    private val processingFrame = AtomicBoolean(false)
    private var lastFrameMs: Long = 0L
    private var capWidth: Int = 480
    private var capHeight: Int = 960

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            stopCasting("Screen casting stopped by system")
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                @Suppress("DEPRECATION")
                val resultData = intent.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                if (resultCode == Activity.RESULT_OK && resultData != null) {
                    startForegroundForProjection()
                    startCasting(resultCode, resultData)
                } else {
                    notifyStatus(false, 0, 0, "Screen capture permission denied")
                    stopSelf()
                }
            }
            ACTION_STOP -> {
                stopCasting("Screen casting stopped")
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun startForegroundForProjection() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val ch = NotificationChannel(
                CHANNEL_ID,
                "All Connect Screen Mirror",
                NotificationManager.IMPORTANCE_LOW
            )
            nm.createNotificationChannel(ch)
        }

        val notif: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("All Connect Screen Mirror")
            .setContentText("Casting phone screen live to your Windows PC")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIF_ID, notif)
        }
    }

    private fun startCasting(resultCode: Int, resultData: Intent) {
        cleanupProjection()

        val thread = HandlerThread("AllConnectScreenCast").apply { start() }
        captureThread = thread
        val handler = Handler(thread.looper)
        captureHandler = handler

        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val realW: Int
            val realH: Int
            val densityDpi: Int

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bounds = wm.maximumWindowMetrics.bounds
                realW = bounds.width()
                realH = bounds.height()
                densityDpi = resources.configuration.densityDpi
            } else {
                val dm = DisplayMetrics()
                @Suppress("DEPRECATION")
                wm.defaultDisplay.getRealMetrics(dm)
                realW = dm.widthPixels
                realH = dm.heightPixels
                densityDpi = dm.densityDpi
            }

            val scale = (adaptiveMaxWidth.toFloat() / realW.coerceAtLeast(1)).coerceAtMost(1.0f)
            capWidth = ((realW * scale).toInt().coerceAtLeast(240) / 2) * 2
            capHeight = ((realH * scale).toInt().coerceAtLeast(320) / 2) * 2

            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val proj = mpm.getMediaProjection(resultCode, resultData)
            if (proj == null) {
                notifyStatus(false, 0, 0, "Could not start MediaProjection")
                stopSelf()
                return
            }

            mediaProjection = proj
 // Android 14/15- createVirtualDisplay Callback 
            proj.registerCallback(projectionCallback, handler)

            val reader = ImageReader.newInstance(capWidth, capHeight, PixelFormat.RGBA_8888, 2)
            imageReader = reader
            reader.setOnImageAvailableListener({ r ->
                captureLatestFrame(r)
            }, handler)

            virtualDisplay = proj.createVirtualDisplay(
                "AllConnectMirror",
                capWidth,
                capHeight,
                densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                handler
            )

            isCasting = true
            startAppAudioCapture(proj)
            notifyStatus(true, capWidth, capHeight, "Live screen mirroring started")
        } catch (e: Exception) {
            cleanupProjection()
            notifyStatus(false, 0, 0, "Screen cast failed: ${e.message}")
            stopSelf()
        }
    }

    private fun captureLatestFrame(reader: ImageReader) {
        val image = try {
            reader.acquireLatestImage()
        } catch (_: Exception) {
            null
        } ?: return

        val minInterval = if (adaptiveSlowMode) 145L else MIN_FRAME_INTERVAL_MS
        val now = System.currentTimeMillis()
        if (now - lastFrameMs < minInterval || !processingFrame.compareAndSet(false, true)) {
            image.close()
            return
        }

        try {
            val plane = image.planes[0]
            val buffer = plane.buffer
            val pixelStride = plane.pixelStride
            val rowStride = plane.rowStride
            val rowPadding = rowStride - pixelStride * capWidth
            val paddedWidth = capWidth + rowPadding / pixelStride

            val fullBmp = Bitmap.createBitmap(paddedWidth, capHeight, Bitmap.Config.ARGB_8888)
            fullBmp.copyPixelsFromBuffer(buffer)
            image.close()

            val finalBmp = if (paddedWidth != capWidth) {
                val cropped = Bitmap.createBitmap(fullBmp, 0, 0, capWidth, capHeight)
                fullBmp.recycle()
                cropped
            } else {
                fullBmp
            }

            if (capWidth < 16 || capHeight < 16 || finalBmp.width < 16 || finalBmp.height < 16) {
                finalBmp.recycle()
                return
            }

            val baos = ByteArrayOutputStream(32768)
            val qual = if (adaptiveSlowMode) 40 else adaptiveJpegQuality
            finalBmp.compress(Bitmap.CompressFormat.JPEG, qual, baos)
            finalBmp.recycle()

            val jpgBytes = baos.toByteArray()
            lastFrameMs = System.currentTimeMillis()
            val w = capWidth
            val h = capHeight

            val bytesCb = onFrameBytes
            if (bytesCb != null) {
                mainHandler.post {
                    if (isCasting) {
                        bytesCb.invoke(jpgBytes, w, h)
                    }
                }
            } else {
                val jpgB64 = Base64.encodeToString(jpgBytes, Base64.NO_WRAP)
                mainHandler.post {
                    if (isCasting) {
                        onFrameCaptured?.invoke(jpgB64, w, h)
                    }
                }
            }
        } catch (_: Exception) {
            try {
                image.close()
            } catch (_: Exception) {
            }
        } finally {
            processingFrame.set(false)
        }
    }

    @SuppressLint("MissingPermission")
    private fun startAppAudioCapture(proj: MediaProjection) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val hasMicPerm = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasMicPerm) return

        try {
            val config = AudioPlaybackCaptureConfiguration.Builder(proj)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()

            val sampleRate = 48000
            val channelConfig = AudioFormat.CHANNEL_IN_STEREO
            val encoding = AudioFormat.ENCODING_PCM_16BIT
            val minBuf = AudioRecord.getMinBufferSize(sampleRate, channelConfig, encoding)
                .coerceAtLeast(3840)

            val rec = AudioRecord.Builder()
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(encoding)
                        .setSampleRate(sampleRate)
                        .setChannelMask(channelConfig)
                        .build()
                )
                .setBufferSizeInBytes(minBuf * 2)
                .setAudioPlaybackCaptureConfig(config)
                .build()

            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                return
            }

            audioRecord = rec
            audioRunning.set(true)
            rec.startRecording()

            val t = Thread({
                val buf = ByteArray(3840) // 20ms at 48kHz stereo 16-bit
                while (audioRunning.get() && isCasting) {
                    val read = try {
                        rec.read(buf, 0, buf.size)
                    } catch (_: Exception) {
                        -1
                    }
                    if (read > 0) {
                        val copy = buf.copyOf(read)
                        onAudioBytes?.invoke(copy)
                    } else if (read < 0) {
                        break
                    }
                }
            }, "AllConnectScreenAudio")
            t.isDaemon = true
            audioThread = t
            t.start()
        } catch (_: Exception) {
            stopAppAudioCapture()
        }
    }

    private fun stopAppAudioCapture() {
        audioRunning.set(false)
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
        }
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
        try {
            audioThread?.join(250)
        } catch (_: Exception) {
        }
        audioThread = null
    }

    private fun stopCasting(reason: String) {
        val wasActive = isCasting
        cleanupProjection()
        if (wasActive) {
            notifyStatus(false, 0, 0, reason)
        }
    }

    private fun cleanupProjection() {
        isCasting = false
        stopAppAudioCapture()
        try {
            imageReader?.setOnImageAvailableListener(null, null)
            imageReader?.close()
        } catch (_: Exception) {
        }
        imageReader = null

        try {
            virtualDisplay?.release()
        } catch (_: Exception) {
        }
        virtualDisplay = null

        try {
            mediaProjection?.unregisterCallback(projectionCallback)
            mediaProjection?.stop()
        } catch (_: Exception) {
        }
        mediaProjection = null

        try {
            captureThread?.quitSafely()
        } catch (_: Exception) {
        }
        captureThread = null
        captureHandler = null
    }

    private fun notifyStatus(active: Boolean, w: Int, h: Int, message: String) {
        mainHandler.post {
            onStatusChanged?.invoke(active, w, h, message)
        }
    }

    override fun onDestroy() {
        stopCasting("Screen casting ended")
        super.onDestroy()
    }
}
