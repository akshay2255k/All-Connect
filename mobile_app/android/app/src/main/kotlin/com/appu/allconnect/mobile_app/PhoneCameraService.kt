package com.appu.allconnect.mobile_app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Base64
import android.util.Range
import android.util.Size
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Background Camera2 Foreground Service powering Windows 11 "All Connect Phone Camera".
 * Streams 1280x720 JPEG frames cleanly even when the phone screen is locked or app minimized.
 */
class PhoneCameraService : Service() {

    companion object {
        const val ACTION_START = "com.appu.allconnect.PHONE_CAM_START"
        const val ACTION_STOP = "com.appu.allconnect.PHONE_CAM_STOP"
        const val ACTION_UPDATE = "com.appu.allconnect.PHONE_CAM_UPDATE"

        const val EXTRA_LENS = "lens"
        const val EXTRA_TORCH = "torch"
        const val EXTRA_FROM_APPROVAL = "from_approval"

        private const val CHANNEL_ID = "all_connect_phone_camera"
        private const val NOTIF_ID = 4402
        private const val TARGET_W = 1280
        private const val TARGET_H = 720
        private const val MIN_FRAME_INTERVAL_MS = 32L // ~30 fps cap
        private const val JPEG_QUALITY = 58

        @Volatile
        var adaptiveJpegQuality: Int = JPEG_QUALITY

        @Volatile
        var adaptiveSlowMode: Boolean = false

        fun applyOptimizationTier(tier: String) {
            when (tier.lowercase()) {
                "eco", "low" -> {
                    adaptiveJpegQuality = 45
                    adaptiveSlowMode = true
                }
                "ultra", "high" -> {
                    adaptiveJpegQuality = 62
                    adaptiveSlowMode = false
                }
                else -> {
                    adaptiveJpegQuality = JPEG_QUALITY
                    adaptiveSlowMode = false
                }
            }
        }

        @Volatile
        var isStreaming: Boolean = false

        @Volatile
        var currentLens: String = "back"

        @Volatile
        var currentTorch: Boolean = false

        @Volatile
        var onFrameCaptured: ((String, Int, Int, Int) -> Unit)? = null

        @Volatile
        var onFrameBytes: ((ByteArray, Int, Int, Int) -> Unit)? = null

        @Volatile
        var onStatusChanged: ((Boolean, String, Boolean, String) -> Unit)? = null
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null

    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var previewBuilder: CaptureRequest.Builder? = null
    private var activeCameraId: String? = null
    private var sensorOrientation: Int = 90
    private var hasFlash: Boolean = false

    private var wakeLock: PowerManager.WakeLock? = null
    private val processingFrame = AtomicBoolean(false)
    private val sessionGen = AtomicInteger(0)
    private var lastFrameMs: Long = 0L
    private var nv21Scratch: ByteArray = ByteArray(0)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                CameraRequestNotifier.cancelWebcamApproval(this)
                if (!intent.getBooleanExtra(EXTRA_FROM_APPROVAL, false)) {
                    notifyStatus(false, currentLens, false, "Camera approval required")
                    stopSelf()
                    return START_NOT_STICKY
                }
                val reqLens = intent.getStringExtra(EXTRA_LENS)
                if (reqLens == "front" || reqLens == "back") {
                    currentLens = reqLens
                }
                if (intent.hasExtra(EXTRA_TORCH)) {
                    currentTorch = intent.getBooleanExtra(EXTRA_TORCH, false)
                }

                if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                    != PackageManager.PERMISSION_GRANTED
                ) {
                    notifyStatus(false, currentLens, false, "Camera permission required on phone")
                    stopSelf()
                    return START_NOT_STICKY
                }

                if (!startForegroundSafe()) {
                    notifyStatus(false, currentLens, false, "Foreground camera start blocked by system")
                    stopSelf()
                    return START_NOT_STICKY
                }
                startCameraPipeline()
            }

            ACTION_UPDATE -> {
                val newLens = intent.getStringExtra(EXTRA_LENS)
                val newTorch = if (intent.hasExtra(EXTRA_TORCH)) {
                    intent.getBooleanExtra(EXTRA_TORCH, currentTorch)
                } else {
                    currentTorch
                }
                val lensChanged = (newLens == "front" || newLens == "back") && newLens != currentLens
                if (newLens == "front" || newLens == "back") {
                    currentLens = newLens
                }
                val torchChanged = newTorch != currentTorch
                currentTorch = newTorch

                if (isStreaming) {
                    if (lensChanged) {
                        startForegroundSafe()
                        openSelectedCamera()
                    } else if (torchChanged) {
                        applyTorchOnly()
                    }
                    notifyStatus(true, currentLens, currentTorch && hasFlash && currentLens == "back", "Updated")
                }
            }

            ACTION_STOP -> {
                stopCameraPipeline("Phone camera stopped")
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun ensureCameraThread(): Handler? {
        if (cameraThread == null || cameraThread?.isAlive != true) {
            cameraThread = HandlerThread("AllConnectVCam").apply { start() }
            cameraHandler = Handler(cameraThread!!.looper)
        }
        return cameraHandler
    }

    private fun startForegroundSafe(): Boolean {
        return try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val ch = NotificationChannel(
                    CHANNEL_ID,
                    "All Connect Phone Camera",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Streams live phone camera video to Windows PC"
                    setShowBadge(false)
                }
                nm.createNotificationChannel(ch)
            }
            val notif: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("All Connect Phone Camera")
                .setContentText("Live webcam stream active on PC (${currentLens.uppercase()})")
                .setOngoing(true)
                .setSilent(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build()

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA)
            } else {
                startForeground(NOTIF_ID, notif)
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun acquireWakeLock() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AllConnect::PhoneCameraWake")
                wakeLock?.setReferenceCounted(false)
            }
            if (wakeLock?.isHeld != true) {
                wakeLock?.acquire(60 * 60 * 1000L)
            }
        } catch (_: Throwable) {}
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Throwable) {}
    }

    private fun startCameraPipeline() {
        ensureCameraThread()
        acquireWakeLock()
        openSelectedCamera()
    }

    private fun closeCameraHandles() {
        sessionGen.incrementAndGet()
        try {
            captureSession?.stopRepeating()
        } catch (_: Throwable) {}
        try {
            captureSession?.close()
        } catch (_: Throwable) {}
        captureSession = null

        try {
            cameraDevice?.close()
        } catch (_: Throwable) {}
        cameraDevice = null

        try {
            imageReader?.close()
        } catch (_: Throwable) {}
        imageReader = null
        previewBuilder = null
    }

    private fun openSelectedCamera() {
        val handler = ensureCameraThread() ?: return
        handler.post {
            closeCameraHandles()
            val gen = sessionGen.get()
            val mgr = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val targetFacing = if (currentLens == "front") {
                CameraCharacteristics.LENS_FACING_FRONT
            } else {
                CameraCharacteristics.LENS_FACING_BACK
            }

            try {
                var chosenId: String? = null
                var chosenSize = Size(TARGET_W, TARGET_H)
                var chosenOrient = 90
                var chosenFlash = false

                for (id in mgr.cameraIdList) {
                    val chars = mgr.getCameraCharacteristics(id)
                    val facing = chars.get(CameraCharacteristics.LENS_FACING)
                    if (facing == targetFacing || chosenId == null) {
                        val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                        val sizes = map?.getOutputSizes(ImageFormat.YUV_420_888) ?: emptyArray()
                        chosenId = id
                        chosenSize = pickBestSize(sizes)
                        chosenOrient = chars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
                        chosenFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                        if (facing == targetFacing) break
                    }
                }

                if (chosenId == null) {
                    notifyStatus(false, currentLens, false, "No camera available on phone")
                    return@post
                }

                activeCameraId = chosenId
                sensorOrientation = chosenOrient
                hasFlash = chosenFlash

                val reader = ImageReader.newInstance(
                    chosenSize.width,
                    chosenSize.height,
                    ImageFormat.YUV_420_888,
                    3
                )
                reader.setOnImageAvailableListener({ ir ->
                    val image = try {
                        ir.acquireLatestImage()
                    } catch (_: Throwable) {
                        null
                    } ?: return@setOnImageAvailableListener

                    if (gen != sessionGen.get()) {
                        image.close()
                        return@setOnImageAvailableListener
                    }

                    val minInterval = if (adaptiveSlowMode) 95L else MIN_FRAME_INTERVAL_MS
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (now - lastFrameMs < minInterval || !processingFrame.compareAndSet(false, true)) {
                        image.close()
                        return@setOnImageAvailableListener
                    }

                    lastFrameMs = now
                    try {
                        processYuvFrame(image)
                    } catch (_: Throwable) {
                    } finally {
                        try {
                            image.close()
                        } catch (_: Throwable) {}
                        processingFrame.set(false)
                    }
                }, handler)
                imageReader = reader

                if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                    != PackageManager.PERMISSION_GRANTED
                ) {
                    notifyStatus(false, currentLens, false, "Camera permission missing")
                    return@post
                }

                mgr.openCamera(chosenId, object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        if (gen != sessionGen.get()) {
                            camera.close()
                            return
                        }
                        cameraDevice = camera
                        createSessionLocked(camera, reader, mgr, chosenId, gen)
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        camera.close()
                        if (cameraDevice == camera) {
                            cameraDevice = null
                            isStreaming = false
                            stopCameraPipeline("Phone camera disconnected")
                            stopSelf()
                        }
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        camera.close()
                        if (cameraDevice == camera) {
                            cameraDevice = null
                            isStreaming = false
                            stopCameraPipeline("Camera error ($error)")
                            stopSelf()
                        }
                    }
                }, handler)
            } catch (e: CameraAccessException) {
                isStreaming = false
                notifyStatus(false, currentLens, false, "Camera unavailable: ${e.message}")
            } catch (e: SecurityException) {
                isStreaming = false
                notifyStatus(false, currentLens, false, "Camera permission denied: ${e.message}")
            }
        }
    }

    private fun pickBestSize(sizes: Array<Size>): Size {
        if (sizes.isEmpty()) return Size(TARGET_W, TARGET_H)
        sizes.firstOrNull { it.width == TARGET_W && it.height == TARGET_H }?.let { return it }
        // Prefer 16:9 size <= 1280x720 with highest resolution
        val candidates = sizes.filter { it.width <= 1280 && it.height <= 720 }
        if (candidates.isNotEmpty()) {
            return candidates.maxByOrNull { it.width * it.height } ?: Size(TARGET_W, TARGET_H)
        }
        return sizes.minByOrNull { kotlin.math.abs(it.width * it.height - TARGET_W * TARGET_H) }
            ?: Size(TARGET_W, TARGET_H)
    }

    private fun createSessionLocked(
        camera: CameraDevice,
        reader: ImageReader,
        mgr: CameraManager,
        camId: String,
        gen: Int
    ) {
        try {
            val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(reader.surface)
                set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)

                val chars = mgr.getCameraCharacteristics(camId)
                val ranges = chars.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
                val fps30 = ranges?.firstOrNull { it.upper == 30 && it.lower >= 15 }
                    ?: ranges?.maxByOrNull { it.upper }
                if (fps30 != null) {
                    set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(fps30.lower, fps30.upper))
                }
                set(
                    CaptureRequest.FLASH_MODE,
                    if (currentTorch && hasFlash && currentLens == "back") {
                        CaptureRequest.FLASH_MODE_TORCH
                    } else {
                        CaptureRequest.FLASH_MODE_OFF
                    }
                )
            }
            previewBuilder = builder

            @Suppress("DEPRECATION")
            camera.createCaptureSession(
                listOf(reader.surface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (gen != sessionGen.get()) {
                            session.close()
                            return
                        }
                        captureSession = session
                        try {
                            session.setRepeatingRequest(builder.build(), null, cameraHandler)
                            isStreaming = true
                            notifyStatus(
                                true,
                                currentLens,
                                currentTorch && hasFlash && currentLens == "back",
                                "Streaming"
                            )
                        } catch (e: Throwable) {
                            isStreaming = false
                            notifyStatus(false, currentLens, false, "Capture failed: ${e.message}")
                        }
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        isStreaming = false
                        notifyStatus(false, currentLens, false, "Camera session config failed")
                    }
                },
                cameraHandler
            )
        } catch (e: Throwable) {
            isStreaming = false
            notifyStatus(false, currentLens, false, "Camera session error: ${e.message}")
        }
    }

    private fun applyTorchOnly() {
        val session = captureSession ?: return
        val builder = previewBuilder ?: return
        cameraHandler?.post {
            try {
                builder.set(
                    CaptureRequest.FLASH_MODE,
                    if (currentTorch && hasFlash && currentLens == "back") {
                        CaptureRequest.FLASH_MODE_TORCH
                    } else {
                        CaptureRequest.FLASH_MODE_OFF
                    }
                )
                session.setRepeatingRequest(builder.build(), null, cameraHandler)
            } catch (_: Throwable) {}
        }
    }

    private fun processYuvFrame(image: Image) {
        val w = image.width
        val h = image.height
        if (w < 16 || h < 16) {
            return
        }
        val nv21Size = w * h * 3 / 2
        if (nv21Scratch.size != nv21Size) {
            nv21Scratch = ByteArray(nv21Size)
        }

        val planes = image.planes
        val yBuf = planes[0].buffer
        val uBuf = planes[1].buffer
        val vBuf = planes[2].buffer

        val yRowStride = planes[0].rowStride
        val yPixelStride = planes[0].pixelStride
        val uRowStride = planes[1].rowStride
        val uPixelStride = planes[1].pixelStride
        val vRowStride = planes[2].rowStride
        val vPixelStride = planes[2].pixelStride

        // Copy Y plane
        var dstIdx = 0
        if (yRowStride == w && yPixelStride == 1) {
            yBuf.get(nv21Scratch, 0, w * h)
            dstIdx = w * h
        } else {
            val yStart = yBuf.position()
            for (row in 0 until h) {
                val rowBase = yStart + row * yRowStride
                if (yPixelStride == 1) {
                    yBuf.position(rowBase)
                    yBuf.get(nv21Scratch, dstIdx, w)
                    dstIdx += w
                } else {
                    for (col in 0 until w) {
                        nv21Scratch[dstIdx++] = yBuf.get(rowBase + col * yPixelStride)
                    }
                }
            }
        }

        // Copy interleaved V/U planes into NV21 (VU order)
        val halfH = h / 2
        val halfW = w / 2
        val uStart = uBuf.position()
        val vStart = vBuf.position()

        val vLimit = vBuf.limit()
        val uLimit = uBuf.limit()
        // Fast-path: most modern devices expose semi-planar VU when vPixelStride == 2
        if (vPixelStride == 2 && uPixelStride == 2 && vRowStride == uRowStride) {
            for (row in 0 until halfH) {
                val vBase = vStart + row * vRowStride
                val uBase = uStart + row * uRowStride
                for (col in 0 until halfW) {
                    val vIdx = vBase + col * 2
                    val uIdx = uBase + col * 2
                    nv21Scratch[dstIdx++] = if (vIdx < vLimit) vBuf.get(vIdx) else 128.toByte()
                    nv21Scratch[dstIdx++] = if (uIdx < uLimit) uBuf.get(uIdx) else 128.toByte()
                }
            }
        } else {
            for (row in 0 until halfH) {
                val vBase = vStart + row * vRowStride
                val uBase = uStart + row * uRowStride
                for (col in 0 until halfW) {
                    val vIdx = vBase + col * vPixelStride
                    val uIdx = uBase + col * uPixelStride
                    nv21Scratch[dstIdx++] = if (vIdx < vLimit) vBuf.get(vIdx) else 128.toByte()
                    nv21Scratch[dstIdx++] = if (uIdx < uLimit) uBuf.get(uIdx) else 128.toByte()
                }
            }
        }

        val yuvImage = YuvImage(nv21Scratch, ImageFormat.NV21, w, h, null)
        val baos = ByteArrayOutputStream(48 * 1024)
        val qual = if (adaptiveSlowMode) 42 else adaptiveJpegQuality
        if (!yuvImage.compressToJpeg(Rect(0, 0, w, h), qual, baos)) {
            return
        }
        val jpgBytes = baos.toByteArray()
        val orient = sensorOrientation
        val rawCb = onFrameBytes
        if (rawCb != null) {
            mainHandler.post {
                rawCb.invoke(jpgBytes, w, h, orient)
            }
        } else {
            val b64 = Base64.encodeToString(jpgBytes, Base64.NO_WRAP)
            mainHandler.post {
                onFrameCaptured?.invoke(b64, w, h, orient)
            }
        }
    }

    private fun stopCameraPipeline(reason: String) {
        isStreaming = false
        currentTorch = false
        cameraHandler?.post { closeCameraHandles() }
        releaseWakeLock()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {}
        notifyStatus(false, currentLens, false, reason)
    }

    private fun notifyStatus(active: Boolean, lens: String, torch: Boolean, message: String) {
        mainHandler.post {
            onStatusChanged?.invoke(active, lens, torch, message)
        }
    }

    override fun onDestroy() {
        isStreaming = false
        closeCameraHandles()
        releaseWakeLock()
        try {
            cameraThread?.quitSafely()
        } catch (_: Throwable) {}
        cameraThread = null
        cameraHandler = null
        super.onDestroy()
    }
}
