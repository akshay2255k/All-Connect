package com.appu.allconnect.mobile_app

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.media.ExifInterface
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.util.Base64
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

class DocCaptureActivity : Activity() {

    companion object {
        const val EXTRA_MODE = "mode" // scan_image | scan_pdf | snap_photo | ocr_camera | ocr_gallery
        const val EXTRA_FROM_REMOTE = "from_remote"
        const val EXTRA_CANCEL_NOTIF_ID = "cancel_notif_id"
        private const val REQ_CAMERA = 3101
        private const val REQ_GALLERY = 3102
        private const val REQ_CAM_PERM = 3103

        @Volatile
        var onResult: ((Map<String, Any?>) -> Unit)? = null
    }

    private val worker = Executors.newSingleThreadExecutor()
    private var captureMode: String = "scan_image"
    private var fromRemote: Boolean = false
    private var outputFile: File? = null
    private var outputUri: Uri? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureMode = intent.getStringExtra(EXTRA_MODE) ?: "scan_image"
        fromRemote = intent.getBooleanExtra(EXTRA_FROM_REMOTE, false)
        val cancelId = intent.getIntExtra(EXTRA_CANCEL_NOTIF_ID, 0)
        if (cancelId != 0) {
            try {
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(cancelId)
            } catch (_: Exception) {
            }
        }

        if (savedInstanceState != null) {
            val savedPath = savedInstanceState.getString("output_file")
            if (!savedPath.isNullOrEmpty()) outputFile = File(savedPath)
            @Suppress("DEPRECATION")
            outputUri = savedInstanceState.getParcelable("output_uri")
        } else {
            if (captureMode == "ocr_gallery") {
                launchGallery()
            } else {
                ensureCamPermAndLaunch()
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outputFile?.let { outState.putString("output_file", it.absolutePath) }
        outputUri?.let { outState.putParcelable("output_uri", it) }
    }

    private fun ensureCamPermAndLaunch() {
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            launchCamera()
        } else {
            ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.CAMERA), REQ_CAM_PERM)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_CAM_PERM) {
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                launchCamera()
            } else {
                deliverError("Camera permission denied")
            }
        }
    }

    private fun launchGallery() {
        try {
            val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
            }
            @Suppress("DEPRECATION")
            startActivityForResult(pick, REQ_GALLERY)
        } catch (e: Exception) {
            deliverError("Could not open gallery: ${e.message}")
        }
    }

    private fun launchCamera() {
        try {
            val dir = File(cacheDir, "doc_capture").apply { mkdirs() }
            val file = File(dir, "cap_${System.currentTimeMillis()}.jpg")
            outputFile = file
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file
            )
            outputUri = uri
            val camIntent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(camIntent, REQ_CAMERA)
        } catch (e: Exception) {
            deliverError("Could not start camera: ${e.message}")
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)

        if (resultCode != RESULT_OK) {
            deliverError("Cancelled")
            return
        }

        val uri: Uri? = when (requestCode) {
            REQ_CAMERA -> outputUri
            REQ_GALLERY -> data?.data
            else -> null
        }

        if (uri == null) {
            deliverError("No image captured")
            return
        }

        worker.execute {
            try {
                val bmp = decodeScaledBitmap(uri, 1800)
                if (bmp == null) {
                    deliverError("Failed to read captured image")
                    return@execute
                }
                if (captureMode == "ocr_camera" || captureMode == "ocr_gallery") {
                    runOcr(bmp)
                } else {
                    processDocumentOrSnap(bmp)
                }
            } catch (e: Exception) {
                deliverError("Processing error: ${e.message}")
            } finally {
                try {
                    outputFile?.delete()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun decodeScaledBitmap(uri: Uri, maxDim: Int): Bitmap? {
        val optsBounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, optsBounds) }
        if (optsBounds.outWidth <= 0 || optsBounds.outHeight <= 0) return null

        var sample = 1
        val largest = maxOf(optsBounds.outWidth, optsBounds.outHeight)
        while (largest / sample > maxDim) {
            sample *= 2
        }

        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        var bmp = contentResolver.openInputStream(uri)?.use {
            BitmapFactory.decodeStream(it, null, opts)
        } ?: return null

        val orientation = try {
            contentResolver.openInputStream(uri)?.use {
                ExifInterface(it).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            } ?: ExifInterface.ORIENTATION_NORMAL
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }

        val deg = when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90f
            ExifInterface.ORIENTATION_ROTATE_180 -> 180f
            ExifInterface.ORIENTATION_ROTATE_270 -> 270f
            else -> 0f
        }
        if (deg != 0f) {
            val mat = Matrix().apply { postRotate(deg) }
            val rotated = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, mat, true)
            if (rotated !== bmp) bmp.recycle()
            bmp = rotated
        }
        return bmp
    }

    private fun runOcr(bmp: Bitmap) {
        val image = InputImage.fromBitmap(bmp, 0)
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        recognizer.process(image)
            .addOnSuccessListener { visionText ->
                val extracted = visionText.text.trim()
                dispatchResultMap(
                    mapOf(
                        "ok" to true,
                        "mode" to captureMode,
                        "from_remote" to fromRemote,
                        "text" to extracted,
                        "empty" to extracted.isEmpty()
                    )
                )
                finishSafely()
            }
            .addOnFailureListener { exc ->
                deliverError("OCR failed: ${exc.message}")
            }
    }

    private fun autoTrimDocumentMargins(src: Bitmap): Bitmap {
 // — 
        val w = src.width
        val h = src.height
        if (w < 200 || h < 200) return src
        val step = maxOf(2, minOf(w, h) / 140)
        var minX = w
        var maxX = 0
        var minY = h
        var maxY = 0
        var brightCount = 0
        val pixels = IntArray(w)
        for (y in 0 until h step step) {
            src.getPixels(pixels, 0, w, 0, y, w, 1)
            for (x in 0 until w step step) {
                val c = pixels[x]
                val lum = (((c shr 16) and 0xff) * 30 + ((c shr 8) and 0xff) * 59 + (c and 0xff) * 11) / 100
                if (lum >= 115) {
                    brightCount++
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                }
            }
        }
        val cropW = maxX - minX
        val cropH = maxY - minY
        if (brightCount < 40 || cropW < w * 0.45f || cropH < h * 0.45f) {
            return src
        }
        val padX = (w * 0.02f).toInt()
        val padY = (h * 0.02f).toInt()
        val sx = (minX - padX).coerceAtLeast(0)
        val sy = (minY - padY).coerceAtLeast(0)
        val ex = (maxX + padX).coerceAtMost(w)
        val ey = (maxY + padY).coerceAtMost(h)
        if (ex - sx < 100 || ey - sy < 100) return src
        return Bitmap.createBitmap(src, sx, sy, ex - sx, ey - sy)
    }

    private fun enhanceDocumentContrast(src: Bitmap): Bitmap {
        val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val contrast = 1.32f
        val translate = (-0.5f * contrast + 0.5f) * 255f + 12f
        val cm = ColorMatrix(
            floatArrayOf(
                contrast, 0f, 0f, 0f, translate,
                0f, contrast, 0f, 0f, translate,
                0f, 0f, contrast, 0f, translate,
                0f, 0f, 0f, 1f, 0f
            )
        )
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            colorFilter = ColorMatrixColorFilter(cm)
        }
        canvas.drawBitmap(src, 0f, 0f, paint)
        return out
    }

    private fun processDocumentOrSnap(rawBmp: Bitmap) {
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val isScan = captureMode == "scan_image" || captureMode == "scan_pdf"
        val processed = if (isScan) {
            val trimmed = autoTrimDocumentMargins(rawBmp)
            val enhanced = enhanceDocumentContrast(trimmed)
            if (trimmed !== rawBmp) trimmed.recycle()
            enhanced
        } else {
            rawBmp
        }

        val previewOut = ByteArrayOutputStream()
        processed.compress(Bitmap.CompressFormat.JPEG, 86, previewOut)
        val previewBytes = previewOut.toByteArray()
        val previewB64 = Base64.encodeToString(previewBytes, Base64.NO_WRAP)

        if (captureMode == "scan_pdf") {
            val doc = PdfDocument()
            val pageInfo = PdfDocument.PageInfo.Builder(processed.width, processed.height, 1).create()
            val page = doc.startPage(pageInfo)
            page.canvas.drawBitmap(processed, 0f, 0f, null)
            doc.finishPage(page)
            val pdfOut = ByteArrayOutputStream()
            doc.writeTo(pdfOut)
            doc.close()
            val pdfB64 = Base64.encodeToString(pdfOut.toByteArray(), Base64.NO_WRAP)
            dispatchResultMap(
                mapOf(
                    "ok" to true,
                    "mode" to captureMode,
                    "from_remote" to fromRemote,
                    "filename" to "AllConnect_Scan_$stamp.pdf",
                    "data_b64" to pdfB64,
                    "preview_b64" to previewB64
                )
            )
        } else {
            val prefix = if (captureMode == "snap_photo") "AllConnect_Snap" else "AllConnect_Scan"
            dispatchResultMap(
                mapOf(
                    "ok" to true,
                    "mode" to captureMode,
                    "from_remote" to fromRemote,
                    "filename" to "${prefix}_$stamp.jpg",
                    "data_b64" to previewB64,
                    "preview_b64" to previewB64
                )
            )
        }
        finishSafely()
    }

    private fun deliverError(msg: String) {
        dispatchResultMap(
            mapOf(
                "ok" to false,
                "mode" to captureMode,
                "from_remote" to fromRemote,
                "message" to msg
            )
        )
        finishSafely()
    }

    private fun dispatchResultMap(payload: Map<String, Any?>) {
        val cb = onResult
        if (cb != null) {
            cb.invoke(payload)
        } else {
            NativeBridge.dispatchDocCaptureResult(payload)
        }
    }

    private fun finishSafely() {
        runOnUiThread {
            if (!isFinishing) finish()
        }
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }
}
