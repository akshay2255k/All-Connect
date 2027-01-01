package com.appu.allconnect.mobile_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.ThumbnailUtils
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.File

object PhoneStorageHelper {

    private val IMAGE_EXTS = setOf("jpg", "jpeg", "png", "webp", "gif", "bmp", "heic")
    private val VIDEO_EXTS = setOf("mp4", "mkv", "mov", "avi", "webm", "3gp")

    private fun hasAllFilesAccess(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            true
        }
    }

    private fun storageRoot(): File {
        return Environment.getExternalStorageDirectory() ?: File("/storage/emulated/0")
    }

    private fun isWithinStorageRoot(file: File, root: File): Boolean {
        return try {
            val rootCanon = root.canonicalPath
            val canon = file.canonicalPath
            canon == rootCanon || canon.startsWith(rootCanon + File.separator)
        } catch (_: Exception) {
            false
        }
    }

    private fun buildShortcuts(root: File): List<Map<String, String>> {
        val list = mutableListOf<Map<String, String>>()
        list.add(mapOf("name" to "Internal Storage", "path" to root.absolutePath))

        val candidates = listOf(
            "DCIM" to File(root, "DCIM"),
            "Camera" to File(root, "DCIM/Camera"),
            "Pictures" to File(root, "Pictures"),
            "Downloads" to File(root, "Download"),
            "Documents" to File(root, "Documents"),
            "WhatsApp Media" to File(root, "Android/media/com.whatsapp/WhatsApp/Media"),
            "WhatsApp (Legacy)" to File(root, "WhatsApp/Media")
        )
        for ((label, dir) in candidates) {
            if (dir.exists() && dir.isDirectory) {
                list.add(mapOf("name" to label, "path" to dir.absolutePath))
            }
        }
        return list
    }

    fun listDirectory(rawPath: String): Map<String, Any> {
        if (!hasAllFilesAccess()) {
            return mapOf(
                "ok" to false,
                "has_all_files" to false,
                "message" to "Enable 'Live Wallpaper (All Files Access)' in All Connect Phone Settings first."
            )
        }

        val root = storageRoot()
        val shortcuts = buildShortcuts(root)
        val target = if (rawPath.isBlank()) root else File(rawPath)

        if (!isWithinStorageRoot(target, root)) {
            return mapOf(
                "ok" to false,
                "has_all_files" to true,
                "shortcuts" to shortcuts,
                "message" to "Access outside storage root denied"
            )
        }

        if (!target.exists() || !target.isDirectory) {
            return mapOf(
                "ok" to false,
                "has_all_files" to true,
                "shortcuts" to shortcuts,
                "message" to "Folder not found: ${target.absolutePath}"
            )
        }

        val children = try {
            target.listFiles()?.toList() ?: emptyList()
        } catch (_: Exception) {
            return mapOf(
                "ok" to false,
                "has_all_files" to true,
                "shortcuts" to shortcuts,
                "message" to "Cannot access folder: ${target.absolutePath}"
            )
        }

        val dirs = mutableListOf<Map<String, Any>>()
        val files = mutableListOf<Map<String, Any>>()

        for (f in children) {
            val name = f.name
            if (name.startsWith(".")) continue
            val isDir = f.isDirectory
            val ext = name.substringAfterLast('.', "").lowercase()
            val entry = mapOf(
                "name" to name,
                "path" to f.absolutePath,
                "is_dir" to isDir,
                "size" to if (isDir) 0L else f.length(),
                "modified_ts" to (f.lastModified() / 1000L),
                "is_image" to (!isDir && IMAGE_EXTS.contains(ext)),
                "is_video" to (!isDir && VIDEO_EXTS.contains(ext))
            )
            if (isDir) dirs.add(entry) else files.add(entry)
        }

        dirs.sortBy { (it["name"] as String).lowercase() }
        files.sortBy { (it["name"] as String).lowercase() }
        val combined = (dirs + files).take(400)

        val rootPath = root.absolutePath
        val curPath = target.absolutePath
        val parentPath = if (curPath == rootPath) {
            ""
        } else {
            target.parentFile?.absolutePath ?: ""
        }

        return mapOf(
            "ok" to true,
            "has_all_files" to true,
            "current_path" to curPath,
            "parent_path" to parentPath,
            "shortcuts" to shortcuts,
            "entries" to combined
        )
    }

    fun getThumbnailB64(path: String): Map<String, Any> {
        if (!hasAllFilesAccess() || path.isBlank()) {
            return mapOf("ok" to false, "message" to "Access unavailable")
        }
        val file = File(path)
        if (!isWithinStorageRoot(file, storageRoot())) {
            return mapOf("ok" to false, "message" to "Access outside storage root denied")
        }
        if (!file.exists() || !file.isFile) {
            return mapOf("ok" to false, "message" to "File not found")
        }
        var decodedToRecycle: Bitmap? = null
        var bmpToRecycle: Bitmap? = null
        return try {
            val ext = file.name.substringAfterLast('.', "").lowercase()
            val bmp: Bitmap? = when {
                IMAGE_EXTS.contains(ext) -> {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.absolutePath, bounds)
                    var sample = 1
                    val maxSrc = maxOf(bounds.outWidth, bounds.outHeight)
                    while (maxSrc / sample > 240) {
                        sample *= 2
                    }
                    val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                    val decoded = BitmapFactory.decodeFile(file.absolutePath, opts)
                    decodedToRecycle = decoded
                    if (decoded != null) {
                        val scale = minOf(160f / decoded.width.coerceAtLeast(1), 160f / decoded.height.coerceAtLeast(1), 1f)
                        if (scale < 0.99f) {
                            Bitmap.createScaledBitmap(
                                decoded,
                                (decoded.width * scale).toInt().coerceAtLeast(1),
                                (decoded.height * scale).toInt().coerceAtLeast(1),
                                true
                            )
                        } else {
                            decoded
                        }
                    } else null
                }
                VIDEO_EXTS.contains(ext) -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        ThumbnailUtils.createVideoThumbnail(file, Size(160, 160), null)
                    } else {
                        @Suppress("DEPRECATION")
                        ThumbnailUtils.createVideoThumbnail(
                            file.absolutePath,
                            MediaStore.Images.Thumbnails.MINI_KIND
                        )
                    }
                }
                else -> null
            }
            bmpToRecycle = bmp

            if (bmp == null) {
                return mapOf("ok" to false, "message" to "No thumbnail available")
            }
            val baos = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 76, baos)
            val b64 = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
            mapOf("ok" to true, "path" to path, "image_b64" to b64)
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to (e.message ?: "Thumbnail error"))
        } finally {
            try {
                if (bmpToRecycle != null && bmpToRecycle !== decodedToRecycle && !bmpToRecycle!!.isRecycled) {
                    bmpToRecycle!!.recycle()
                }
            } catch (_: Exception) {
            }
            try {
                if (decodedToRecycle != null && !decodedToRecycle!!.isRecycled) {
                    decodedToRecycle!!.recycle()
                }
            } catch (_: Exception) {
            }
        }
    }

    fun deletePaths(paths: List<String>): Map<String, Any> {
        if (!hasAllFilesAccess()) {
            return mapOf("ok" to false, "message" to "All Files Access is required to delete files")
        }
        val root = storageRoot()
        val rootCanon = root.canonicalPath
        var deleted = 0
        for (raw in paths) {
            try {
                val f = File(raw)
                if (!f.exists()) continue
                if (!isWithinStorageRoot(f, root) || f.canonicalPath == rootCanon) continue
                if (f.isFile && f.delete()) {
                    deleted++
                }
            } catch (_: Exception) {
            }
        }
        return mapOf(
            "ok" to (deleted > 0),
            "deleted_count" to deleted,
            "message" to if (deleted > 0) "Deleted $deleted file(s)" else "Could not delete selected file(s)"
        )
    }
}
