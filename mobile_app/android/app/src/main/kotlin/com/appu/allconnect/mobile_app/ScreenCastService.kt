package com.appu.allconnect.mobile_app

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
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
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max

/**
 * Crisp high-resolution screen mirroring service supporting Auto AI, 4K Ultra (2160p),
 * 2K QHD (1440p), 1080p Crisp, and 720p Eco with content-aware dynamic FPS throttling,
 * dynamic live resize on quality/rotation change, and graceful OOM fallback.
 */
class ScreenCastService : Service() {

    companion object {
        const val ACTION_START = "com.appu.allconnect.SCREEN_CAST_START"
        const val ACTION_STOP = "com.appu.allconnect.SCREEN_CAST_STOP"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"

        private const val CHANNEL_ID = "all_connect_screen_cast"
        private const val NOTIF_ID = 4401

        // Crisp default: up to 1440p long edge with high JPEG quality (no 480px blur!)
        private const val DEFAULT_MAX_DIM = 1440
        private const val DEFAULT_JPEG_QUALITY = 86

        @Volatile
        var currentTier: String = "auto"

        @Volatile
        var adaptiveMaxDim: Int = DEFAULT_MAX_DIM

        @Volatile
        var adaptiveJpegQuality: Int = DEFAULT_JPEG_QUALITY

        @Volatile
        var adaptiveTargetFps: Int = 35

        @Volatile
        var adaptiveSlowMode: Boolean = false

        @Volatile
        var isCasting: Boolean = false

        @Volatile
        var lastFps: Double = 0.0

        @Volatile
        var lastBitrateMbps: Double = 0.0

        @Volatile
        var activeInstance: ScreenCastService? = null

        @Volatile
        var onFrameBytes: ((ByteArray, Int, Int) -> Unit)? = null

        @Volatile
        var onFrameCaptured: ((String, Int, Int) -> Unit)? = null

        @Volatile
        var onStatusChanged: ((Boolean, Int, Int, String) -> Unit)? = null

        fun setQualityTier(tierRaw: String) {
            val tier = tierRaw.trim().lowercase()
            currentTier = when (tier) {
                "4k", "2160p", "ultra" -> "4k"
                "2k", "1440p", "qhd" -> "2k"
                "1080p", "fhd", "crisp" -> "1080p"
                "720p", "eco", "low" -> "720p"
                else -> "auto"
            }
            when (currentTier) {
                "4k" -> {
                    adaptiveMaxDim = 2160
                    adaptiveJpegQuality = 92
                    adaptiveTargetFps = 40
                }
                "2k" -> {
                    adaptiveMaxDim = 1440
                    adaptiveJpegQuality = 88
                    adaptiveTargetFps = 38
                }
                "1080p" -> {
                    adaptiveMaxDim = 1080
                    adaptiveJpegQuality = 84
                    adaptiveTargetFps = 35
                }
                "720p" -> {
                    adaptiveMaxDim = 720
                    adaptiveJpegQuality = 72
                    adaptiveTargetFps = 28
                }
                else -> {
                    adaptiveMaxDim = DEFAULT_MAX_DIM
                    adaptiveJpegQuality = DEFAULT_JPEG_QUALITY
                    adaptiveTargetFps = 35
                }
            }
            activeInstance?.requestLiveResize()
        }

        fun applyCustomProfile(maxDim: Int, quality: Int, fpsCap: Int) {
            adaptiveMaxDim = maxDim.coerceIn(640, 2560)
            adaptiveJpegQuality = quality.coerceIn(55, 95)
            adaptiveTargetFps = fpsCap.coerceIn(15, 60)
            activeInstance?.requestLiveResize()
        }

        fun applyPerformanceTier(tier: String) {
            if (currentTier != "auto") return
            when (tier.lowercase()) {
                "quiet", "low", "eco" -> {
                    adaptiveMaxDim = 960
                    adaptiveJpegQuality = 74
                    adaptiveTargetFps = 24
                }
                "performance", "high", "ultra" -> {
                    adaptiveMaxDim = 1440
                    adaptiveJpegQuality = 86
                    adaptiveTargetFps = 35
                }
                else -> {
                    adaptiveMaxDim = DEFAULT_MAX_DIM
                    adaptiveJpegQuality = DEFAULT_JPEG_QUALITY
                    adaptiveTargetFps = 35
                }
            }
            activeInstance?.requestLiveResize()
        }

        fun applyOptimizationTier(tier: String) {
            applyPerformanceTier(tier)
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var captureThread: HandlerThread? = null
    private var captureHandler: Handler? = null
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null

    private val processingFrame = AtomicBoolean(false)
    private var lastFrameMs: Long = 0L
    private var lastMotionMs: Long = 0L
    private var lastSignature: Long = 0L
    private var fpsWindowStartMs: Long = 0L
    private var fpsFrameCount: Int = 0
    private var fpsBytesSum: Long = 0L
    private var capWidth: Int = 1080
    private var capHeight: Int = 1920

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            stopCasting("Screen casting stopped by system")
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        activeInstance = this
        when (intent?.action) {
            ACTION_START -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                @Suppress("DEPRECATION")
                val resultData = intent.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                if (resultCode == Activity.RESULT_OK && resultData != null) {
                    if (startForegroundForProjection()) {
                        startCasting(resultCode, resultData)
                    } else {
                        stopSelf()
                    }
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

    private fun computeCaptureDims(realW: Int, realH: Int, maxLongEdge: Int): Pair<Int, Int> {
        val safeW = realW.coerceAtLeast(1)
        val safeH = realH.coerceAtLeast(1)
        val longEdge = max(safeW, safeH)
        // Preserve crisp native resolution up to maxLongEdge (or allow slight upscale only when 4k explicitly requested)
        val targetLong = if (currentTier == "4k") {
            maxLongEdge.coerceAtMost(2160)
        } else {
            longEdge.coerceAtMost(maxLongEdge)
        }
        val scale = if (currentTier == "4k" && longEdge < targetLong) {
            (targetLong.toFloat() / longEdge.toFloat()).coerceAtMost(1.35f)
        } else {
            (targetLong.toFloat() / longEdge.toFloat()).coerceAtMost(1.0f)
        }
        val outW = (((safeW * scale).toInt().coerceAtLeast(360)) / 2) * 2
        val outH = (((safeH * scale).toInt().coerceAtLeast(360)) / 2) * 2
        return outW to outH
    }

    private fun readDisplayMetrics(): Triple<Int, Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.maximumWindowMetrics.bounds
            Triple(bounds.width(), bounds.height(), resources.configuration.densityDpi)
        } else {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            Triple(dm.widthPixels, dm.heightPixels, dm.densityDpi)
        }
    }

    fun requestLiveResize() {
        if (!isCasting || mediaProjection == null || virtualDisplay == null) return
        val handler = captureHandler ?: return
        handler.post {
            try {
                val (realW, realH, densityDpi) = readDisplayMetrics()
                val (newW, newH) = computeCaptureDims(realW, realH, adaptiveMaxDim)
                if (newW != capWidth || newH != capHeight) {
                    applyReaderResize(newW, newH, densityDpi, handler)
                    notifyStatus(true, capWidth, capHeight, "Mirror quality: ${currentTier.uppercase()}")
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun applyReaderResize(newW: Int, newH: Int, densityDpi: Int, handler: Handler) {
        capWidth = newW
        capHeight = newH
        val oldReader = imageReader
        val newReader = ImageReader.newInstance(capWidth, capHeight, PixelFormat.RGBA_8888, 3)
        imageReader = newReader
        newReader.setOnImageAvailableListener({ r -> captureLatestFrame(r) }, handler)
        virtualDisplay?.resize(capWidth, capHeight, densityDpi)
        virtualDisplay?.surface = newReader.surface
        try {
            oldReader?.setOnImageAvailableListener(null, null)
            oldReader?.close()
        } catch (_: Exception) {
        }
    }

    private fun startForegroundForProjection(): Boolean {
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
            .setContentText("Casting crisp phone display live to your Windows PC")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
                return true
            } catch (e: SecurityException) {
                notifyStatus(false, 0, 0, "Screen mirror foreground start failed: ${e.message}")
                return false
            } catch (e: Exception) {
                notifyStatus(false, 0, 0, "Screen mirror foreground start failed: ${e.message}")
                return false
            }
        } else {
            return try {
                startForeground(NOTIF_ID, notif)
                true
            } catch (e: Exception) {
                notifyStatus(false, 0, 0, "Screen mirror foreground start failed: ${e.message}")
                false
            }
        }
    }

    private fun startCasting(resultCode: Int, resultData: Intent) {
        cleanupProjection()

        val thread = HandlerThread("AllConnectScreenCast").apply { start() }
        captureThread = thread
        val handler = Handler(thread.looper)
        captureHandler = handler

        try {
            val (realW, realH, densityDpi) = readDisplayMetrics()
            val (cw, ch) = computeCaptureDims(realW, realH, adaptiveMaxDim)
            capWidth = cw
            capHeight = ch

            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val proj = mpm.getMediaProjection(resultCode, resultData)
            if (proj == null) {
                notifyStatus(false, 0, 0, "Could not start MediaProjection")
                stopSelf()
                return
            }

            mediaProjection = proj
            proj.registerCallback(projectionCallback, handler)

            val reader = ImageReader.newInstance(capWidth, capHeight, PixelFormat.RGBA_8888, 3)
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

            fpsWindowStartMs = System.currentTimeMillis()
            fpsFrameCount = 0
            fpsBytesSum = 0L
            lastMotionMs = fpsWindowStartMs
            isCasting = true
            notifyStatus(true, capWidth, capHeight, "Live ${currentTier.uppercase()} screen mirror started")
        } catch (e: OutOfMemoryError) {
            // Step down cleanly on low-RAM devices
            adaptiveMaxDim = 1080
            adaptiveJpegQuality = 80
            cleanupProjection()
            notifyStatus(false, 0, 0, "Memory limited — retry mirror (switched to 1080p)")
            stopSelf()
        } catch (e: Exception) {
            cleanupProjection()
            notifyStatus(false, 0, 0, "Screen cast failed: ${e.message}")
            stopSelf()
        }
    }

    private fun computeQuickFrameSignature(bmp: Bitmap): Long {
        var hash = 1125899906842597L
        val stepX = (bmp.width / 8).coerceAtLeast(1)
        val stepY = (bmp.height / 8).coerceAtLeast(1)
        var y = stepY / 2
        while (y < bmp.height) {
            var x = stepX / 2
            while (x < bmp.width) {
                val px = bmp.getPixel(x, y)
                hash = 31L * hash + (px and 0xF0F0F0)
                x += stepX
            }
            y += stepY
        }
        return hash
    }

    private fun captureLatestFrame(reader: ImageReader) {
        val image = try {
            reader.acquireLatestImage()
        } catch (_: Exception) {
            null
        } ?: return

        val now = System.currentTimeMillis()
        val isStatic = (now - lastMotionMs) > 1500L
        val targetFps = when {
            adaptiveSlowMode -> 10
            isStatic -> 5
            else -> adaptiveTargetFps
        }
        val minInterval = (1000L / targetFps.coerceAtLeast(1)).coerceAtLeast(16L)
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

            val sig = computeQuickFrameSignature(finalBmp)
            if (sig != lastSignature) {
                lastSignature = sig
                lastMotionMs = now
            } else if (isStatic && (now - lastFrameMs) < 220L) {
                finalBmp.recycle()
                return
            }

            val qual = if (adaptiveSlowMode) 68 else adaptiveJpegQuality
            val baos = ByteArrayOutputStream(131072)
            finalBmp.compress(Bitmap.CompressFormat.JPEG, qual, baos)
            finalBmp.recycle()

            val jpgBytes = baos.toByteArray()
            val sendTs = System.currentTimeMillis()
            lastFrameMs = sendTs
            fpsFrameCount++
            fpsBytesSum += jpgBytes.size
            val elapsed = sendTs - fpsWindowStartMs
            if (elapsed >= 1000L) {
                lastFps = (fpsFrameCount * 1000.0) / elapsed.coerceAtLeast(1L)
                lastBitrateMbps = (fpsBytesSum * 8.0) / (elapsed.coerceAtLeast(1L) * 1000.0)
                fpsWindowStartMs = sendTs
                fpsFrameCount = 0
                fpsBytesSum = 0L
            }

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
        } catch (_: OutOfMemoryError) {
            try {
                image.close()
            } catch (_: Exception) {
            }
            if (adaptiveMaxDim > 1080) {
                adaptiveMaxDim = 1080
                adaptiveJpegQuality = 80
                requestLiveResize()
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

    private fun stopCasting(reason: String) {
        val wasActive = isCasting
        cleanupProjection()
        if (wasActive) {
            notifyStatus(false, 0, 0, reason)
        }
    }

    private fun cleanupProjection() {
        isCasting = false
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

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        requestLiveResize()
    }

    override fun onDestroy() {
        if (activeInstance === this) activeInstance = null
        stopCasting("Screen casting ended")
        super.onDestroy()
    }
}
