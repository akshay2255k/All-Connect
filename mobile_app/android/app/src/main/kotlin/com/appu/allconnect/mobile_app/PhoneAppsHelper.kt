package com.appu.allconnect.mobile_app

import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

object PhoneAppsHelper {

    @Volatile
    private var cachedApps: List<Map<String, Any>>? = null

    private fun drawableToBase64(drawable: Drawable): String {
        return try {
            val size = 56
            val bmp = if (drawable is BitmapDrawable && drawable.bitmap != null) {
                Bitmap.createScaledBitmap(drawable.bitmap, size, size, true)
            } else {
                val canvasBmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(canvasBmp)
                drawable.setBounds(0, 0, size, size)
                drawable.draw(canvas)
                canvasBmp
            }
            val out = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.PNG, 85, out)
            Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        } catch (_: Exception) {
            ""
        }
    }

    fun getInstalledApps(context: Context, forceRefresh: Boolean = false): Map<String, Any> {
        if (!forceRefresh) {
            cachedApps?.let { list ->
                if (list.isNotEmpty()) {
                    return mapOf("ok" to true, "apps" to list)
                }
            }
        }

        return try {
            val pm = context.packageManager
            val intent = Intent(Intent.ACTION_MAIN).apply {
                addCategory(Intent.CATEGORY_LAUNCHER)
            }
            val resolveList = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentActivities(intent, 0)
            }

            val seen = HashSet<String>()
            val apps = mutableListOf<Map<String, Any>>()
            for (ri in resolveList) {
                val pkg = ri.activityInfo?.packageName ?: continue
                if (pkg == context.packageName || !seen.add(pkg)) continue
                val label = ri.loadLabel(pm)?.toString()?.trim()?.ifEmpty { pkg } ?: pkg
                val iconB64 = try {
                    drawableToBase64(ri.loadIcon(pm))
                } catch (_: Exception) {
                    ""
                }
                apps.add(
                    mapOf(
                        "name" to label,
                        "package" to pkg,
                        "icon_b64" to iconB64
                    )
                )
            }

            apps.sortBy { (it["name"] as String).lowercase() }
            cachedApps = apps
            mapOf("ok" to true, "apps" to apps)
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Apps query failed: ${e.message}", "apps" to emptyList<Any>())
        }
    }

    private fun resolveLaunchIntent(context: Context, pkg: String): Intent? {
        val pm = context.packageManager
        pm.getLaunchIntentForPackage(pkg)?.let { return it }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            pm.getLeanbackLaunchIntentForPackage(pkg)?.let { return it }
        }
        val query = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
            setPackage(pkg)
        }
        val matches = try {
            pm.queryIntentActivities(query, 0)
        } catch (_: Exception) {
            emptyList()
        }
        val actInfo = matches.firstOrNull()?.activityInfo ?: return null
        return Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
            setClassName(actInfo.packageName, actInfo.name)
        }
    }

    fun launchApp(context: Context, packageName: String): Map<String, Any> {
        val pkg = packageName.trim()
        if (pkg.isEmpty()) {
            return mapOf("ok" to false, "message" to "Empty package name")
        }
        val intent = resolveLaunchIntent(context, pkg)
            ?: return mapOf("ok" to false, "message" to "App cannot be launched: $pkg")

        intent.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
        )

        var launched = false
        var lastError: String? = null
        val latch = CountDownLatch(1)

        val launchBlock = Runnable {
            try {
                // Use highest BAL-privileged context first (Foreground Activity -> AccessibilityService -> Listener -> App)
                val hostContexts = listOfNotNull<Context>(
                    NativeBridge.activeActivity(),
                    ScreenControlAccessibilityService.instance,
                    ClipboardAccessibilityService.instance,
                    PhoneNotificationListenerService.currentInstance(),
                    context.applicationContext
                )

                for (ctx in hostContexts) {
                    try {
                        ctx.startActivity(intent)
                        launched = true
                        break
                    } catch (e: Exception) {
                        lastError = e.message
                    }
                }

                if (!launched) {
                    val piCtx = ScreenControlAccessibilityService.instance
                        ?: ClipboardAccessibilityService.instance
                        ?: PhoneNotificationListenerService.currentInstance()
                        ?: context.applicationContext
                    val pi = PendingIntent.getActivity(
                        piCtx,
                        pkg.hashCode() and 0x7FFFFFFF,
                        intent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                    )
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                        val opts = ActivityOptions.makeBasic()
                            .setPendingIntentBackgroundActivityStartMode(
                                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                            )
                        pi.send(piCtx, 0, null, null, null, null, opts.toBundle())
                    } else {
                        pi.send()
                    }
                    launched = true
                }
            } catch (e: Exception) {
                lastError = e.message
            } finally {
                latch.countDown()
            }
        }

        if (Looper.myLooper() == Looper.getMainLooper()) {
            launchBlock.run()
        } else {
            Handler(Looper.getMainLooper()).post(launchBlock)
            latch.await(2500, TimeUnit.MILLISECONDS)
        }

        return if (launched) {
            mapOf("ok" to true, "message" to "Launched $pkg")
        } else {
            mapOf("ok" to false, "message" to "Launch failed: ${lastError ?: "Blocked by Android"}")
        }
    }
}
