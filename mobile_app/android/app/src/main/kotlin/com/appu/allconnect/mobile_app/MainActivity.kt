package com.appu.allconnect.mobile_app

import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterFragmentActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())

    private var presentationActive: Boolean = false
    private var presentationLaserActive: Boolean = false
    private var sensorManager: SensorManager? = null
    private var activeLaserSensor: Sensor? = null
    private var gravitySensor: Sensor? = null
    private var activeLaserMode: String = "none" // gyro | rotvec | accel
    private var pointerX: Float = 0.5f
    private var pointerY: Float = 0.5f
    private var smoothVx: Float = 0f
    private var smoothVy: Float = 0f
    private var gravX: Float = 0f
    private var gravY: Float = 0.45f
    private var gravZ: Float = 0.89f
    private var hasRotBase: Boolean = false
    private var baseFwdX: Float = 0f
    private var baseFwdY: Float = 0f
    private var baseFwdZ: Float = 0f
    private var lastGyroNs: Long = 0L
    private var lastLaserEmitMs: Long = 0L
    private var gyroSampleCount: Int = 0

    private val gyroWatchdogRunnable = Runnable {
        if (presentationLaserActive && activeLaserMode == "gyro" && gyroSampleCount < 2) {
            sensorManager?.unregisterListener(gyroListener)
            val accel = sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            if (accel != null) {
                activeLaserSensor = accel
                activeLaserMode = "accel"
                hasRotBase = false
                sensorManager?.registerListener(gyroListener, accel, SensorManager.SENSOR_DELAY_GAME)
            }
        }
    }

    private fun emitPointerNow() {
        val nx = pointerX.toDouble()
        val ny = pointerY.toDouble()
        mainHandler.post {
            NativeBridge.methodChannel?.invokeMethod(
                "onPresentationLaser",
                mapOf("nx" to nx, "ny" to ny)
            )
        }
    }

    private val gravityListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            val gx = event.values[0]
            val gy = event.values[1]
            val gz = event.values[2]
            val norm = kotlin.math.sqrt(gx * gx + gy * gy + gz * gz)
            if (norm > 1.0f) {
                val inv = 1.0f / norm
                gravX = gravX * 0.65f + (gx * inv) * 0.35f
                gravY = gravY * 0.65f + (gy * inv) * 0.35f
                gravZ = gravZ * 0.65f + (gz * inv) * 0.35f
            }
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    private val gyroListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            if (!presentationLaserActive) return

            when (activeLaserMode) {
                "gyro" -> {
                    gyroSampleCount++
                    val ts = event.timestamp
                    if (lastGyroNs == 0L) {
                        lastGyroNs = ts
                        return
                    }
                    val dt = ((ts - lastGyroNs) / 1_000_000_000f).coerceIn(0f, 0.12f)
                    lastGyroNs = ts
                    val wx = event.values[0]
                    val wy = event.values[1]
                    val wz = event.values[2]

                    val gNorm = kotlin.math.sqrt(gravX * gravX + gravY * gravY + gravZ * gravZ).coerceAtLeast(0.001f)
                    val gx = gravX / gNorm
                    val gy = gravY / gNorm
                    val gz = gravZ / gNorm

                    val rxRaw = 1f - gx * gx
                    val ryRaw = -gx * gy
                    val rzRaw = -gx * gz
                    val rNorm = kotlin.math.sqrt(rxRaw * rxRaw + ryRaw * ryRaw + rzRaw * rzRaw)
                    val (rx, ry, rz) = if (rNorm > 0.15f) {
                        Triple(rxRaw / rNorm, ryRaw / rNorm, rzRaw / rNorm)
                    } else {
                        Triple(1f, 0f, 0f)
                    }

                    val worldYawVel = -(wx * gx + wy * gy + wz * gz)
                    val worldPitchVel = -(wx * rx + wy * ry + wz * rz)

                    val deadband = 0.002f
                    val rawVx = if (kotlin.math.abs(worldYawVel) > deadband) worldYawVel else 0f
                    val rawVy = if (kotlin.math.abs(worldPitchVel) > deadband) worldPitchVel else 0f

                    smoothVx = smoothVx * 0.20f + rawVx * 0.80f
                    smoothVy = smoothVy * 0.20f + rawVy * 0.80f
                    if (kotlin.math.abs(smoothVx) < 0.001f && kotlin.math.abs(smoothVy) < 0.001f) {
                        return
                    }

                    val sensX = 1.65f
                    val sensY = 1.75f
                    pointerX = (pointerX + smoothVx * dt * sensX).coerceIn(0.01f, 0.99f)
                    pointerY = (pointerY + smoothVy * dt * sensY).coerceIn(0.01f, 0.99f)
                }
                "rotvec" -> {
                    val rotMat = FloatArray(9)
                    SensorManager.getRotationMatrixFromVector(rotMat, event.values)
                    val fx = rotMat[1] - rotMat[2] * 0.6f
                    val fy = rotMat[4] - rotMat[5] * 0.6f
                    val fz = rotMat[7] - rotMat[8] * 0.6f
                    val fNorm = kotlin.math.sqrt(fx * fx + fy * fy + fz * fz).coerceAtLeast(0.001f)
                    val ux = fx / fNorm
                    val uy = fy / fNorm
                    val uz = fz / fNorm
                    if (!hasRotBase) {
                        hasRotBase = true
                        baseFwdX = ux
                        baseFwdY = uy
                        baseFwdZ = uz
                        return
                    }
                    val hrLen = kotlin.math.hypot(baseFwdX, baseFwdY).coerceAtLeast(0.001f)
                    val rWorldX = baseFwdY / hrLen
                    val rWorldY = -baseFwdX / hrLen
                    val dx = ux * rWorldX + uy * rWorldY
                    val dy = uz - baseFwdZ
                    pointerX = (0.5f + dx / 0.42f).coerceIn(0.01f, 0.99f)
                    pointerY = (0.5f - dy / 0.34f).coerceIn(0.01f, 0.99f)
                }
                "accel" -> {
                    val gx = event.values[0]
                    val gy = event.values[1]
                    val gz = event.values[2]
                    val tiltX = kotlin.math.atan2(-gx, kotlin.math.hypot(gy, gz))
                    val tiltY = kotlin.math.atan2(gy, kotlin.math.hypot(gx, gz))
                    if (!hasRotBase) {
                        hasRotBase = true
                        baseFwdX = tiltX
                        baseFwdY = tiltY
                        return
                    }
                    val dxTilt = tiltX - baseFwdX
                    val dyTilt = tiltY - baseFwdY
                    val targetX = (0.5f + dxTilt / 0.38f).coerceIn(0.01f, 0.99f)
                    val targetY = (0.5f - dyTilt / 0.32f).coerceIn(0.01f, 0.99f)
                    pointerX = pointerX * 0.30f + targetX * 0.70f
                    pointerY = pointerY * 0.30f + targetY * 0.70f
                }
                else -> return
            }

            val nowMs = System.currentTimeMillis()
            if (nowMs - lastLaserEmitMs >= 8L) {
                lastLaserEmitMs = nowMs
                emitPointerNow()
            }
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    override fun getCachedEngineId(): String = NativeBridge.ENGINE_ID

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        return NativeBridge.getOrCreateEngine(context)
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Ensure the live cached engine exists BEFORE FlutterFragmentActivity creates its fragment.
        NativeBridge.getOrCreateEngine(applicationContext)
        super.onCreate(savedInstanceState)
        NativeBridge.attachActivity(this)
        if (intent?.getBooleanExtra("request_screen_cast", false) == true) {
            intent.removeExtra("request_screen_cast")
            NativeBridge.requestScreenCastConsentFromIntent(this)
        }
        if (intent?.getBooleanExtra("request_sms_permission", false) == true) {
            intent.removeExtra("request_sms_permission")
            NativeBridge.requestSmsPermissionsFromIntent(this)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra("request_screen_cast", false)) {
            intent.removeExtra("request_screen_cast")
            NativeBridge.requestScreenCastConsentFromIntent(this)
        }
        if (intent.getBooleanExtra("request_sms_permission", false)) {
            intent.removeExtra("request_sms_permission")
            NativeBridge.requestSmsPermissionsFromIntent(this)
        }
    }

    override fun onResume() {
        super.onResume()
        NativeBridge.setActivityForeground(this, true)
        PhoneCallMonitor.start(this)
        if (AppPowerState.isEnabled(this)) {
            val svcIntent = Intent(this, KeepAliveService::class.java).apply {
                action = KeepAliveService.ACTION_START
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(svcIntent)
                } else {
                    startService(svcIntent)
                }
            } catch (_: Exception) {
            }
        }
    }

    override fun onPause() {
        updateLaserSensor(false, recenter = false, useSensor = false)
        NativeBridge.setActivityForeground(this, false)
        super.onPause()
    }

    fun handlePresentationMode(
        active: Boolean,
        laser: Boolean,
        recenter: Boolean,
        useSensor: Boolean
    ): String {
        presentationActive = active
        updateLaserSensor(active && laser, recenter, useSensor)
        return if (useSensor) activeLaserMode else "touch"
    }

    fun nudgeLaserPointer(dx: Float, dy: Float) {
        if (presentationLaserActive) {
            pointerX = (pointerX + dx).coerceIn(0.01f, 0.99f)
            pointerY = (pointerY + dy).coerceIn(0.01f, 0.99f)
            emitPointerNow()
        }
    }

    private fun resolveBestLaserSensor() {
        val sm = sensorManager ?: return
        gravitySensor = sm.getDefaultSensor(Sensor.TYPE_GRAVITY)
            ?: sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        val gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            ?: sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE_UNCALIBRATED)
        if (gyro != null) {
            activeLaserSensor = gyro
            activeLaserMode = "gyro"
            return
        }
        val rotVec = sm.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        if (rotVec != null) {
            activeLaserSensor = rotVec
            activeLaserMode = "rotvec"
            return
        }
        val accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        if (accel != null) {
            activeLaserSensor = accel
            activeLaserMode = "accel"
            return
        }
        activeLaserSensor = null
        activeLaserMode = "none"
    }

    private fun updateLaserSensor(
        enable: Boolean,
        recenter: Boolean,
        useSensor: Boolean = true
    ) {
        if (sensorManager == null) {
            sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        }
        if (useSensor && activeLaserSensor == null) {
            resolveBestLaserSensor()
        }
        if (recenter || (!presentationLaserActive && enable)) {
            pointerX = 0.5f
            pointerY = 0.5f
            smoothVx = 0f
            smoothVy = 0f
            hasRotBase = false
        }
        if (enable) {
            presentationLaserActive = true
            mainHandler.removeCallbacks(gyroWatchdogRunnable)
            sensorManager?.unregisterListener(gyroListener)
            sensorManager?.unregisterListener(gravityListener)
            if (useSensor) {
                lastGyroNs = 0L
                lastLaserEmitMs = 0L
                gyroSampleCount = 0
                if (activeLaserMode == "gyro") {
                    gravitySensor?.let { gs ->
                        sensorManager?.registerListener(gravityListener, gs, SensorManager.SENSOR_DELAY_GAME)
                    }
                }
                activeLaserSensor?.let { s ->
                    sensorManager?.registerListener(gyroListener, s, SensorManager.SENSOR_DELAY_GAME)
                }
                mainHandler.postDelayed(gyroWatchdogRunnable, 350L)
            }
            emitPointerNow()
        } else if (presentationLaserActive) {
            presentationLaserActive = false
            hasRotBase = false
            mainHandler.removeCallbacks(gyroWatchdogRunnable)
            sensorManager?.unregisterListener(gyroListener)
            sensorManager?.unregisterListener(gravityListener)
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (presentationActive &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
                event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                val dir = if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) "next" else "prev"
                NativeBridge.methodChannel?.invokeMethod("onPresentationVolumeKey", mapOf("dir" to dir))
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (NativeBridge.handleActivityResult(this, requestCode, resultCode, data)) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        NativeBridge.handleRequestPermissionsResult(this, requestCode, grantResults)
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        PhoneAdaptiveAiEngine.onTrimMemory(applicationContext, level)
    }

    override fun onDestroy() {
        updateLaserSensor(false, recenter = false, useSensor = false)
        NativeBridge.detachActivity(this)
        super.onDestroy()
    }
}
