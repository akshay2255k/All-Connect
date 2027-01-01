package com.appu.allconnect.mobile_app

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Base64
import android.webkit.MimeTypeMap
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URLConnection
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

data class TransferTargetConfig(
    val localIp: String,
    val localPort: Int,
    val globalWsUrl: String,
    val globalHost: String,
    val globalPort: Int,
    val deviceId: String,
    val transferKeyB64: String,
    val sharedKeyB64: String = "",
    val activeHttpBase: String = "",
    val connectionMode: String = "local",
    val pcName: String
)

data class TransferProgressEvent(
    val active: Boolean,
    val direction: String,
    val batchId: String,
    val status: String,
    val fileName: String,
    val currentIndex: Int,
    val totalFiles: Int,
    val fileBytesSent: Long,
    val fileTotalBytes: Long,
    val batchBytesSent: Long,
    val batchTotalBytes: Long,
    val speedMBps: Double,
    val speedMbps: Double,
    val elapsedSec: Int,
    val percent: Int,
    val mode: String,
    val message: String
) {
    fun toMap(): Map<String, Any> = mapOf(
        "active" to active,
        "direction" to direction,
        "batchId" to batchId,
        "status" to status,
        "fileName" to fileName,
        "currentIndex" to currentIndex,
        "totalFiles" to totalFiles,
        "fileBytesSent" to fileBytesSent,
        "fileTotalBytes" to fileTotalBytes,
        "batchBytesSent" to batchBytesSent,
        "batchTotalBytes" to batchTotalBytes,
        "speedMBps" to speedMBps,
        "speedMbps" to speedMbps,
        "elapsedSec" to elapsedSec,
        "percent" to percent,
        "mode" to mode,
        "message" to message
    )
}

object TurboTransferEngine {
    private const val PREFS_NAME = "all_connect_transfer_prefs"
 private const val CHUNK_SIZE = 1024 * 1024 // 1 MB 
 private const val DUAL_THRESHOLD_BYTES = 4L * 1024L * 1024L // 4 MB+ Dual-Channel
 private const val SOCKET_BUF_SIZE = 4 * 1024 * 1024 // 4 MB TCP 
    private const val USB_TUNNEL_PORT = 8769

    private const val TAG_CHUNK: Byte = 1
    private const val TAG_FILE_EOF: Byte = 2
    private const val TAG_BATCH_CLOSE: Byte = 3

    private const val DUAL_MODE_LABEL = "Dual Channel (Wi-Fi + USB)"

    private val MAGIC_BYTES = byteArrayOf(
        'A'.code.toByte(),
        'C'.code.toByte(),
        'F'.code.toByte(),
        'T'.code.toByte()
    )

    @Volatile
    private var activeSocket: Socket? = null

    @Volatile
    private var secondarySocket: Socket? = null

    @Volatile
    private var isCancelled: Boolean = false

    private val transferActive = java.util.concurrent.atomic.AtomicBoolean(false)

    @Volatile
    var isTransferRunning: Boolean = false
        private set

    private val batchTargetDirs = ConcurrentHashMap<String, String>()

    fun setBatchTargetDir(batchId: String, targetDir: String) {
        val cleanId = batchId.trim()
        val cleanDir = targetDir.trim()
        if (cleanId.isNotEmpty() && cleanDir.isNotEmpty()) {
            batchTargetDirs[cleanId] = cleanDir
        }
    }

    fun saveConfig(context: Context, config: TransferTargetConfig) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putString("local_ip", config.localIp)
            .putInt("local_port", config.localPort)
            .putString("global_ws_url", config.globalWsUrl)
            .putString("global_host", config.globalHost)
            .putInt("global_port", config.globalPort)
            .putString("device_id", config.deviceId)
            .putString("transfer_key", config.transferKeyB64)
            .putString("shared_key", config.sharedKeyB64)
            .putString("active_http_base", config.activeHttpBase)
            .putString("connection_mode", config.connectionMode)
            .putString("pc_name", config.pcName)
            .apply()
    }

    fun clearConfig(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().clear().apply()
    }

    fun loadConfig(context: Context): TransferTargetConfig? {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val localIp = prefs.getString("local_ip", "") ?: ""
        val localPort = prefs.getInt("local_port", 8766)
        val globalWsUrl = prefs.getString("global_ws_url", "") ?: ""
        val globalHost = prefs.getString("global_host", "") ?: ""
        val globalPort = prefs.getInt("global_port", 8766)
        val deviceId = prefs.getString("device_id", "") ?: ""
        val keyB64 = prefs.getString("transfer_key", "") ?: ""
        val sharedKeyB64 = prefs.getString("shared_key", "") ?: ""
        val activeHttpBase = prefs.getString("active_http_base", "") ?: ""
        val connectionMode = prefs.getString("connection_mode", "local") ?: "local"
        val pcName = prefs.getString("pc_name", "Laptop") ?: "Laptop"

        if (deviceId.isEmpty() || keyB64.isEmpty() ||
            (localIp.isEmpty() && globalWsUrl.isEmpty() && globalHost.isEmpty())
        ) {
            return null
        }
        return TransferTargetConfig(
            localIp = localIp,
            localPort = localPort,
            globalWsUrl = globalWsUrl,
            globalHost = globalHost,
            globalPort = globalPort,
            deviceId = deviceId,
            transferKeyB64 = keyB64,
            sharedKeyB64 = sharedKeyB64,
            activeHttpBase = activeHttpBase,
            connectionMode = connectionMode,
            pcName = pcName
        )
    }

    fun cancelCurrentTransfer() {
        isCancelled = true
        GlobalWsTransfer.cancel()
        try {
            activeSocket?.close()
        } catch (_: Exception) {
        }
        try {
            secondarySocket?.close()
        } catch (_: Exception) {
        }
    }

    private fun isCablePluggedIn(context: Context): Boolean {
        return try {
            val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val plugged = intent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
            plugged == BatteryManager.BATTERY_PLUGGED_USB
        } catch (_: Exception) {
            false
        }
    }

    private fun tryOpenUsbTunnelSocket(context: Context): Socket? {
        if (!isCablePluggedIn(context)) {
            return null
        }
        return try {
            val sock = Socket()
            sock.tcpNoDelay = true
            sock.sendBufferSize = SOCKET_BUF_SIZE
            sock.receiveBufferSize = SOCKET_BUF_SIZE
            sock.connect(InetSocketAddress("127.0.0.1", USB_TUNNEL_PORT), 450)
            sock.soTimeout = 30_000
            sock
        } catch (_: Exception) {
            null
        }
    }

    internal data class UriMeta(
        val uri: Uri,
        val name: String,
        val size: Long
    )

    private data class ChunkTask(
        val offset: Long,
        val data: ByteArray,
        val length: Int
    )

    internal data class IncomingFileTarget(
        val outputStream: OutputStream?,
        val pfd: ParcelFileDescriptor?,
        val fileChannel: FileChannel?,
        val mediaUri: Uri?,
        val legacyFile: File?
    )

    internal fun resolveUriMeta(context: Context, uri: Uri, index: Int): UriMeta {
        var name = "file_$index"
        var size = -1L

        if ("file".equals(uri.scheme, ignoreCase = true)) {
            val filePath = uri.path
            if (!filePath.isNullOrBlank()) {
                val f = File(filePath)
                if (f.name.isNotBlank()) {
                    name = f.name
                }
                if (f.exists() && f.isFile) {
                    size = f.length()
                }
            }
            if (name == "file_$index") {
                val seg = uri.lastPathSegment
                if (!seg.isNullOrBlank()) {
                    name = seg.substringAfterLast('/')
                }
            }
            return UriMeta(uri = uri, name = name, size = maxOf(0L, size))
        }

        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        val foundName = cursor.getString(nameIdx)
                        if (!foundName.isNullOrBlank()) {
                            name = foundName
                        }
                    }
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        size = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {
        }

        if (name == "file_$index") {
            val seg = uri.lastPathSegment
            if (!seg.isNullOrBlank()) {
                val clean = seg.substringAfterLast('/')
                if (clean.contains('.')) {
                    name = clean
                }
            }
        }

        if (!name.contains('.')) {
            val mime = try {
                context.contentResolver.getType(uri)
            } catch (_: Exception) {
                null
            }
            val ext = if (!mime.isNullOrBlank()) {
                MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
            } else {
                null
            }
            if (!ext.isNullOrBlank()) {
                name = "$name.$ext"
            }
        }

        if (size < 0L) {
            try {
                context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                    if (afd.length >= 0L) {
                        size = afd.length
                    }
                }
            } catch (_: Exception) {
            }
        }

        return UriMeta(uri = uri, name = name, size = maxOf(0L, size))
    }

    internal fun openIncomingFileTarget(
        context: Context,
        fileName: String,
        preferRandomAccess: Boolean,
        batchId: String = ""
    ): IncomingFileTarget {
        val safeName = fileName.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "received_file" }
        val mime = URLConnection.guessContentTypeFromName(safeName) ?: "application/octet-stream"

        val customDirPath = if (batchId.isNotBlank()) batchTargetDirs[batchId] else null
        if (!customDirPath.isNullOrBlank()) {
            val customDir = File(customDirPath)
            if (customDir.exists() && customDir.isDirectory && customDir.canWrite()) {
                var dest = File(customDir, safeName)
                var counter = 1
                while (dest.exists()) {
                    val dot = safeName.lastIndexOf('.')
                    val altName = if (dot > 0) {
                        "${safeName.substring(0, dot)} ($counter)${safeName.substring(dot)}"
                    } else {
                        "$safeName ($counter)"
                    }
                    dest = File(customDir, altName)
                    counter++
                }
                val fos = FileOutputStream(dest)
                return if (preferRandomAccess) {
                    IncomingFileTarget(
                        outputStream = fos,
                        pfd = null,
                        fileChannel = fos.channel,
                        mediaUri = null,
                        legacyFile = dest
                    )
                } else {
                    IncomingFileTarget(
                        outputStream = BufferedOutputStream(fos, CHUNK_SIZE),
                        pfd = null,
                        fileChannel = null,
                        mediaUri = null,
                        legacyFile = dest
                    )
                }
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/All Connect"
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("Failed to create file in Downloads/All Connect")

            if (preferRandomAccess) {
                try {
                    val pfd = resolver.openFileDescriptor(uri, "rw")
                    if (pfd != null) {
                        val fos = FileOutputStream(pfd.fileDescriptor)
                        return IncomingFileTarget(
                            outputStream = fos,
                            pfd = pfd,
                            fileChannel = fos.channel,
                            mediaUri = uri,
                            legacyFile = null
                        )
                    }
                } catch (_: Exception) {
                }
            }

            val rawOut = resolver.openOutputStream(uri)
                ?: throw IOException("Failed to open output stream for $safeName")
            return IncomingFileTarget(
                outputStream = BufferedOutputStream(rawOut, CHUNK_SIZE),
                pfd = null,
                fileChannel = null,
                mediaUri = uri,
                legacyFile = null
            )
        } else {
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                "All Connect"
            )
            if (!dir.exists()) {
                dir.mkdirs()
            }
            var dest = File(dir, safeName)
            var counter = 1
            while (dest.exists()) {
                val dot = safeName.lastIndexOf('.')
                val altName = if (dot > 0) {
                    "${safeName.substring(0, dot)} ($counter)${safeName.substring(dot)}"
                } else {
                    "$safeName ($counter)"
                }
                dest = File(dir, altName)
                counter++
            }
            val fos = FileOutputStream(dest)
            return if (preferRandomAccess) {
                IncomingFileTarget(
                    outputStream = fos,
                    pfd = null,
                    fileChannel = fos.channel,
                    mediaUri = null,
                    legacyFile = dest
                )
            } else {
                IncomingFileTarget(
                    outputStream = BufferedOutputStream(fos, CHUNK_SIZE),
                    pfd = null,
                    fileChannel = null,
                    mediaUri = null,
                    legacyFile = dest
                )
            }
        }
    }

    private fun writeFullyAt(
        channel: FileChannel,
        data: ByteArray,
        dataOffset: Int,
        length: Int,
        fileOffset: Long
    ) {
        val buf = ByteBuffer.wrap(data, dataOffset, length)
        var pos = fileOffset
        while (buf.hasRemaining()) {
            val written = channel.write(buf, pos)
            if (written <= 0) throw IOException("Short write to FileChannel")
            pos += written
        }
    }

    internal fun finalizeIncomingFile(context: Context, target: IncomingFileTarget) {
        try {
            target.fileChannel?.force(false)
        } catch (_: Exception) {
        }
        try {
            target.outputStream?.flush()
            target.outputStream?.close()
        } catch (_: Exception) {
        }
        try {
            target.pfd?.close()
        } catch (_: Exception) {
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && target.mediaUri != null) {
            val doneValues = ContentValues().apply {
                put(MediaStore.Downloads.IS_PENDING, 0)
            }
            try {
                context.contentResolver.update(target.mediaUri, doneValues, null, null)
            } catch (_: Exception) {
            }
        }
    }

    internal fun abortIncomingFile(context: Context, target: IncomingFileTarget?) {
        if (target == null) return
        try {
            target.outputStream?.close()
        } catch (_: Exception) {
        }
        try {
            target.pfd?.close()
        } catch (_: Exception) {
        }
        if (target.mediaUri != null) {
            try {
                context.contentResolver.delete(target.mediaUri, null, null)
            } catch (_: Exception) {
            }
        }
        if (target.legacyFile != null && target.legacyFile.exists()) {
            try {
                target.legacyFile.delete()
            } catch (_: Exception) {
            }
        }
    }

    internal class NonceGenerator {
        private val salt = ByteArray(4).also { SecureRandom().nextBytes(it) }
        private var counter: Long = 1L

        fun next(): ByteArray {
            val buf = ByteBuffer.allocate(12)
            buf.put(salt)
            buf.putLong(counter++)
            return buf.array()
        }
    }

    private fun sendEncryptedFrame(
        out: DataOutputStream,
        cipher: Cipher,
        keySpec: SecretKeySpec,
        nonces: NonceGenerator,
        plain: ByteArray,
        length: Int
    ) {
        val nonce = nonces.next()
        cipher.init(Cipher.ENCRYPT_MODE, keySpec, GCMParameterSpec(128, nonce))
        val encrypted = if (length == 0) {
            cipher.doFinal()
        } else {
            cipher.doFinal(plain, 0, length)
        }
        out.writeInt(12 + encrypted.size)
        out.write(nonce)
        out.write(encrypted)
    }

    private fun sendTaggedChunk(
        out: DataOutputStream,
        cipher: Cipher,
        keySpec: SecretKeySpec,
        nonces: NonceGenerator,
        fileIndex: Int,
        offset: Long,
        data: ByteArray,
        length: Int
    ) {
        val payload = ByteArray(13 + length)
        val bb = ByteBuffer.wrap(payload, 0, 13)
        bb.put(TAG_CHUNK)
        bb.putInt(fileIndex)
        bb.putLong(offset)
        System.arraycopy(data, 0, payload, 13, length)
        sendEncryptedFrame(out, cipher, keySpec, nonces, payload, payload.size)
    }

    private fun sendFileEofTag(
        out: DataOutputStream,
        cipher: Cipher,
        keySpec: SecretKeySpec,
        nonces: NonceGenerator,
        fileIndex: Int
    ) {
        val payload = ByteBuffer.allocate(5).put(TAG_FILE_EOF).putInt(fileIndex).array()
        sendEncryptedFrame(out, cipher, keySpec, nonces, payload, payload.size)
        out.flush()
    }

    private fun readEncryptedFrame(
        input: DataInputStream,
        decCipher: Cipher,
        keySpec: SecretKeySpec
    ): ByteArray {
        val frameLen = input.readInt()
        if (frameLen < 28 || frameLen > 4 * 1024 * 1024 + 1024) {
            throw IOException("Invalid frame size: $frameLen")
        }
        val frame = ByteArray(frameLen)
        input.readFully(frame)
        val nonce = frame.copyOfRange(0, 12)
        val ctAndTag = frame.copyOfRange(12, frameLen)
        decCipher.init(Cipher.DECRYPT_MODE, keySpec, GCMParameterSpec(128, nonce))
        return decCipher.doFinal(ctAndTag)
    }

    private fun readEncryptedJson(
        input: DataInputStream,
        decCipher: Cipher,
        keySpec: SecretKeySpec
    ): JSONObject {
        val plain = readEncryptedFrame(input, decCipher, keySpec)
        return JSONObject(String(plain, Charsets.UTF_8))
    }

    internal fun readFullChunk(stream: InputStream, buffer: ByteArray): Int {
        var total = 0
        while (total < buffer.size && !isCancelled) {
            val read = stream.read(buffer, total, buffer.size - total)
            if (read == -1) break
            total += read
        }
        return total
    }

    private fun tryOpenDirectTcpSocket(config: TransferTargetConfig): Pair<Socket, String>? {
        if (config.localIp.isNotBlank()) {
            try {
                val sock = Socket()
                sock.tcpNoDelay = true
                sock.sendBufferSize = SOCKET_BUF_SIZE
                sock.receiveBufferSize = SOCKET_BUF_SIZE
                sock.connect(InetSocketAddress(config.localIp, config.localPort), 1800)
                sock.soTimeout = 30_000
                return Pair(sock, "Local Wi-Fi")
            } catch (_: Exception) {
            }
        }

        if (config.globalHost.isNotBlank()) {
            try {
                val sock = Socket()
                sock.tcpNoDelay = true
                sock.sendBufferSize = SOCKET_BUF_SIZE
                sock.receiveBufferSize = SOCKET_BUF_SIZE
                sock.connect(InetSocketAddress(config.globalHost, config.globalPort), 4000)
                sock.soTimeout = 45_000
                return Pair(sock, "Global Wi-Fi")
            } catch (_: Exception) {
            }
        }

        return null
    }

    // =====================================================
    // 1. PHONE -> LAPTOP (Local -> Dual USB -> Global WSS)
    // =====================================================
    fun sendFiles(
        context: Context,
        uris: List<Uri>,
        onProgress: (TransferProgressEvent) -> Unit
    ) {
        val batchId = System.currentTimeMillis().toString()
        if (uris.isEmpty()) return

        val config = loadConfig(context)
        if (config == null) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = "error",
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = uris.size,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = "",
                    message = "Connect to your laptop once in All Connect before sharing"
                )
            )
            return
        }

        val keyBytes = try {
            Base64.decode(config.transferKeyB64, Base64.DEFAULT)
        } catch (_: Exception) {
            ByteArray(0)
        }
        if (keyBytes.size != 32) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = "error",
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = uris.size,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = "",
                    message = "Transfer key missing. Reconnect in All Connect app."
                )
            )
            return
        }

        if (!transferActive.compareAndSet(false, true)) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = "error",
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = uris.size,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = "",
                    message = "Another transfer is already in progress"
                )
            )
            return
        }
        isCancelled = false
        isTransferRunning = true

        val files = uris.mapIndexed { idx, uri -> resolveUriMeta(context, uri, idx + 1) }
        val totalBatchBytes = files.sumOf { it.size }
        val totalFiles = files.size
        val hasLargeFile = files.any { it.size >= DUAL_THRESHOLD_BYTES }

        var primarySock: Socket? = null
        var usbSock: Socket? = null
        var singleModeLabel = "Single Channel (Local Wi-Fi)"
        var finalModeLabel = singleModeLabel
        var startNano = System.nanoTime()

        try {
            onProgress(
                TransferProgressEvent(
                    active = true,
                    direction = "send",
                    batchId = batchId,
                    status = "connecting",
                    fileName = files.first().name,
                    currentIndex = 1,
                    totalFiles = totalFiles,
                    fileBytesSent = 0L,
                    fileTotalBytes = files.first().size,
                    batchBytesSent = 0L,
                    batchTotalBytes = totalBatchBytes,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = singleModeLabel,
                    message = "Connecting to ${config.pcName}..."
                )
            )

            // 1. Local Wi-Fi (Direct TCP) unless global mode is active
            val direct = if (config.connectionMode.equals("global", ignoreCase = true)) {
                null
            } else {
                tryOpenDirectTcpSocket(config)
            }
            if (direct == null) {
                // 2. Global Cloud streaming HTTP upload -> WSS /transfer fallback
                if (config.sharedKeyB64.isNotBlank() &&
                    (config.activeHttpBase.isNotBlank() || config.globalWsUrl.isNotBlank())
                ) {
                    val okHttp = GlobalWsTransfer.sendFilesHttp(
                        context = context,
                        config = config,
                        files = files,
                        totalBatchBytes = totalBatchBytes,
                        batchId = batchId,
                        onProgress = onProgress
                    )
                    if (okHttp) return
                }
                if (config.globalWsUrl.isNotBlank()) {
                    GlobalWsTransfer.sendFiles(
                        context = context,
                        config = config,
                        keyBytes = keyBytes,
                        files = files,
                        totalBatchBytes = totalBatchBytes,
                        batchId = batchId,
                        onProgress = onProgress
                    )
                    return
                }
                throw IOException("Laptop unreachable on Local Wi-Fi and Global Tunnel is not set.")
            }

            val (openedSock, netName) = direct
            primarySock = openedSock
            activeSocket = openedSock
            singleModeLabel = "Single Channel ($netName)"
            finalModeLabel = singleModeLabel

            if (netName == "Local Wi-Fi" && hasLargeFile) {
                usbSock = tryOpenUsbTunnelSocket(context)
                secondarySocket = usbSock
            }

            val keySpec = SecretKeySpec(keyBytes, "AES")
            val devBytes = config.deviceId.toByteArray(Charsets.UTF_8)

            val out = DataOutputStream(
                BufferedOutputStream(openedSock.getOutputStream(), SOCKET_BUF_SIZE)
            )
            val input = DataInputStream(
                BufferedInputStream(openedSock.getInputStream(), 64 * 1024)
            )
            val encCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val decCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonces = NonceGenerator()

            out.write(MAGIC_BYTES)
            out.writeShort(devBytes.size)
            out.write(devBytes)

            val wantDual = usbSock != null
            val batchStartJson = JSONObject().apply {
                put("type", "batch_start")
                put("batch_id", batchId)
                put("total_files", totalFiles)
                put("total_bytes", totalBatchBytes)
                put("dual_channel", wantDual)
            }.toString().toByteArray(Charsets.UTF_8)
            sendEncryptedFrame(out, encCipher, keySpec, nonces, batchStartJson, batchStartJson.size)
            out.flush()

            val startReply = readEncryptedJson(input, decCipher, keySpec)
            if (!startReply.optBoolean("ok", false)) {
                throw IOException(startReply.optString("message", "Laptop rejected file transfer"))
            }

            val dualProtocol = wantDual && startReply.optBoolean("dual_ready", false)

            var secOut: DataOutputStream? = null
            var secEncCipher: Cipher? = null
            var secNonces: NonceGenerator? = null
            val usbAlive = AtomicBoolean(false)
            var usedDual = false

            if (dualProtocol && usbSock != null) {
                try {
                    val sOut = DataOutputStream(
                        BufferedOutputStream(usbSock.getOutputStream(), SOCKET_BUF_SIZE)
                    )
                    val sIn = DataInputStream(
                        BufferedInputStream(usbSock.getInputStream(), 64 * 1024)
                    )
                    val sEnc = Cipher.getInstance("AES/GCM/NoPadding")
                    val sDec = Cipher.getInstance("AES/GCM/NoPadding")
                    val sNonces = NonceGenerator()

                    sOut.write(MAGIC_BYTES)
                    sOut.writeShort(devBytes.size)
                    sOut.write(devBytes)

                    val joinJson = JSONObject().apply {
                        put("type", "dual_send_join")
                        put("batch_id", batchId)
                    }.toString().toByteArray(Charsets.UTF_8)
                    sendEncryptedFrame(sOut, sEnc, keySpec, sNonces, joinJson, joinJson.size)
                    sOut.flush()

                    val joinReply = readEncryptedJson(sIn, sDec, keySpec)
                    if (joinReply.optBoolean("ok", false)) {
                        secOut = sOut
                        secEncCipher = sEnc
                        secNonces = sNonces
                        usbAlive.set(true)
                        usedDual = true
                        finalModeLabel = DUAL_MODE_LABEL
                    }
                } catch (_: Exception) {
                    usbAlive.set(false)
                }
            }

            startNano = System.nanoTime()
            val batchSentCounter = AtomicLong(0L)
            val lastEmitMs = AtomicLong(0L)

            fun emitProgress(fileIdx: Int, meta: UriMeta, fileSent: Long) {
                val nowMs = System.currentTimeMillis()
                val prev = lastEmitMs.get()
                if (nowMs - prev < 150L || !lastEmitMs.compareAndSet(prev, nowMs)) return

                val sentTotal = batchSentCounter.get()
                val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
                val speedMBs = (sentTotal / (1024.0 * 1024.0)) / elapsedDouble
                val speedMbps = speedMBs * 8.0
                val denom = maxOf(totalBatchBytes, sentTotal)
                val pct = if (denom > 0L) ((sentTotal * 100L) / denom).toInt().coerceIn(0, 99) else 0
                val activeMode = if (usbAlive.get()) DUAL_MODE_LABEL else singleModeLabel

                onProgress(
                    TransferProgressEvent(
                        active = true,
                        direction = "send",
                        batchId = batchId,
                        status = "sending",
                        fileName = meta.name,
                        currentIndex = fileIdx,
                        totalFiles = totalFiles,
                        fileBytesSent = fileSent,
                        fileTotalBytes = maxOf(meta.size, fileSent),
                        batchBytesSent = sentTotal,
                        batchTotalBytes = denom,
                        speedMBps = speedMBs,
                        speedMbps = speedMbps,
                        elapsedSec = elapsedDouble.toInt(),
                        percent = pct,
                        mode = activeMode,
                        message = "Sending ${meta.name}"
                    )
                )
            }

            if (!dualProtocol) {
                val buffer = ByteArray(CHUNK_SIZE)
                val emptyBytes = ByteArray(0)

                for ((idx, meta) in files.withIndex()) {
                    if (isCancelled) throw IOException("Cancelled")
                    val fileIndex = idx + 1

                    val fileStartJson = JSONObject().apply {
                        put("type", "file_start")
                        put("index", fileIndex)
                        put("name", meta.name)
                        put("size", meta.size)
                    }.toString().toByteArray(Charsets.UTF_8)
                    sendEncryptedFrame(out, encCipher, keySpec, nonces, fileStartJson, fileStartJson.size)

                    var fileBytesSent = 0L
                    val rawStream = context.contentResolver.openInputStream(meta.uri)
                        ?: throw IOException("Cannot read ${meta.name}")

                    BufferedInputStream(rawStream, CHUNK_SIZE).use { bis ->
                        while (true) {
                            if (isCancelled) throw IOException("Cancelled")
                            val read = readFullChunk(bis, buffer)
                            if (read <= 0) break

                            sendEncryptedFrame(out, encCipher, keySpec, nonces, buffer, read)
                            fileBytesSent += read
                            batchSentCounter.addAndGet(read.toLong())
                            emitProgress(fileIndex, meta, fileBytesSent)
                        }
                    }

                    sendEncryptedFrame(out, encCipher, keySpec, nonces, emptyBytes, 0)
                    out.flush()

                    val fileAck = readEncryptedJson(input, decCipher, keySpec)
                    if (!fileAck.optBoolean("ok", false)) {
                        throw IOException("Laptop failed saving ${meta.name}")
                    }
                }
            } else {
                for ((idx, meta) in files.withIndex()) {
                    if (isCancelled) throw IOException("Cancelled")
                    val fileIndex = idx + 1
                    val useDual = usbAlive.get() && meta.size >= DUAL_THRESHOLD_BYTES

                    val fileStartJson = JSONObject().apply {
                        put("type", "file_start")
                        put("index", fileIndex)
                        put("name", meta.name)
                        put("size", meta.size)
                        put("dual", useDual)
                    }.toString().toByteArray(Charsets.UTF_8)
                    sendEncryptedFrame(out, encCipher, keySpec, nonces, fileStartJson, fileStartJson.size)
                    out.flush()

                    val readyAck = readEncryptedJson(input, decCipher, keySpec)
                    if (!readyAck.optBoolean("ok", false)) {
                        throw IOException("Laptop could not prepare ${meta.name}")
                    }
                    val serverDual = useDual && readyAck.optBoolean("dual", false)

                    val rawStream = context.contentResolver.openInputStream(meta.uri)
                        ?: throw IOException("Cannot read ${meta.name}")

                    val fileSentCounter = AtomicLong(0L)

                    BufferedInputStream(rawStream, CHUNK_SIZE).use { bis ->
                        val readLock = Any()
                        var nextOffset = 0L
                        val retryQueue = ConcurrentLinkedQueue<ChunkTask>()

                        fun nextChunk(): ChunkTask? {
                            retryQueue.poll()?.let { return it }
                            synchronized(readLock) {
                                retryQueue.poll()?.let { return it }
                                val buf = ByteArray(CHUNK_SIZE)
                                val read = readFullChunk(bis, buf)
                                if (read <= 0) return null
                                val off = nextOffset
                                nextOffset += read
                                return ChunkTask(off, buf, read)
                            }
                        }

                        var usbThread: Thread? = null
                        if (serverDual && secOut != null && secEncCipher != null && secNonces != null) {
                            val sOut = secOut
                            val sCipher = secEncCipher
                            val sNonces = secNonces
                            usbThread = Thread {
                                try {
                                    while (!isCancelled && usbAlive.get()) {
                                        val task = nextChunk() ?: break
                                        try {
                                            sendTaggedChunk(
                                                sOut,
                                                sCipher,
                                                keySpec,
                                                sNonces,
                                                fileIndex,
                                                task.offset,
                                                task.data,
                                                task.length
                                            )
                                            val fSent = fileSentCounter.addAndGet(task.length.toLong())
                                            batchSentCounter.addAndGet(task.length.toLong())
                                            emitProgress(fileIndex, meta, fSent)
                                        } catch (_: Exception) {
                                            retryQueue.add(task)
                                            usbAlive.set(false)
                                            break
                                        }
                                    }
                                    if (!isCancelled && usbAlive.get()) {
                                        sendFileEofTag(sOut, sCipher, keySpec, sNonces, fileIndex)
                                    }
                                } catch (_: Exception) {
                                    usbAlive.set(false)
                                }
                            }.apply { start() }
                        }

                        while (!isCancelled) {
                            val task = nextChunk() ?: break
                            sendTaggedChunk(
                                out,
                                encCipher,
                                keySpec,
                                nonces,
                                fileIndex,
                                task.offset,
                                task.data,
                                task.length
                            )
                            val fSent = fileSentCounter.addAndGet(task.length.toLong())
                            batchSentCounter.addAndGet(task.length.toLong())
                            emitProgress(fileIndex, meta, fSent)
                        }

                        usbThread?.join()

                        while (!isCancelled) {
                            val retryTask = retryQueue.poll() ?: break
                            sendTaggedChunk(
                                out,
                                encCipher,
                                keySpec,
                                nonces,
                                fileIndex,
                                retryTask.offset,
                                retryTask.data,
                                retryTask.length
                            )
                            val fSent = fileSentCounter.addAndGet(retryTask.length.toLong())
                            batchSentCounter.addAndGet(retryTask.length.toLong())
                            emitProgress(fileIndex, meta, fSent)
                        }

                        if (isCancelled) throw IOException("Cancelled")
                        sendFileEofTag(out, encCipher, keySpec, nonces, fileIndex)
                    }

                    val fileAck = readEncryptedJson(input, decCipher, keySpec)
                    if (!fileAck.optBoolean("ok", false)) {
                        throw IOException("Laptop failed saving ${meta.name}")
                    }
                }

                if (usbAlive.get() && secOut != null && secEncCipher != null && secNonces != null) {
                    try {
                        val closeArr = byteArrayOf(TAG_BATCH_CLOSE)
                        sendEncryptedFrame(secOut, secEncCipher, keySpec, secNonces, closeArr, 1)
                        secOut.flush()
                    } catch (_: Exception) {
                    }
                }
            }

            val batchEndJson = JSONObject().apply {
                put("type", "batch_end")
            }.toString().toByteArray(Charsets.UTF_8)
            sendEncryptedFrame(out, encCipher, keySpec, nonces, batchEndJson, batchEndJson.size)
            out.flush()

            val endReply = readEncryptedJson(input, decCipher, keySpec)
            val totalSent = batchSentCounter.get()
            val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
            val avgMBs = (totalSent / (1024.0 * 1024.0)) / elapsedDouble
            val avgMbps = avgMBs * 8.0
            val count = endReply.optInt("files_received", totalFiles)
            val countLabel = if (count == 1) {
                "1 file sent successfully"
            } else {
                "$count files sent successfully"
            }
            val doneMode = if (usedDual) DUAL_MODE_LABEL else singleModeLabel

            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = "completed",
                    fileName = files.last().name,
                    currentIndex = count,
                    totalFiles = count,
                    fileBytesSent = files.last().size,
                    fileTotalBytes = files.last().size,
                    batchBytesSent = totalSent,
                    batchTotalBytes = maxOf(totalBatchBytes, totalSent),
                    speedMBps = avgMBs,
                    speedMbps = avgMbps,
                    elapsedSec = elapsedDouble.toInt(),
                    percent = 100,
                    mode = doneMode,
                    message = countLabel
                )
            )
        } catch (e: Exception) {
            val status = if (isCancelled) "cancelled" else "error"
            val msg = if (isCancelled) {
                "File transfer cancelled"
            } else {
                e.message ?: "Failed to send files. Check PC server & network."
            }
            val elapsedInt = maxOf(0, ((System.nanoTime() - startNano) / 1_000_000_000L).toInt())
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = status,
                    fileName = files.firstOrNull()?.name ?: "",
                    currentIndex = 0,
                    totalFiles = totalFiles,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = totalBatchBytes,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = elapsedInt,
                    percent = 0,
                    mode = finalModeLabel,
                    message = msg
                )
            )
        } finally {
            if (batchId.isNotBlank()) batchTargetDirs.remove(batchId)
            isTransferRunning = false
            transferActive.set(false)
            if (activeSocket === primarySock) activeSocket = null
            if (secondarySocket === usbSock) secondarySocket = null
            try {
                usbSock?.close()
            } catch (_: Exception) {
            }
            try {
                primarySock?.close()
            } catch (_: Exception) {
            }
        }
    }

    // =====================================================
    // 2. LAPTOP -> PHONE (Local -> Dual USB -> Global WSS)
    // =====================================================
    fun receiveFiles(
        context: Context,
        batchId: String,
        onProgress: (TransferProgressEvent) -> Unit
    ) {
        if (batchId.isBlank()) return

        val config = loadConfig(context)
        if (config == null) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = "error",
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = 1,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = "Single Channel",
                    message = "Transfer configuration missing; reconnect to PC"
                )
            )
            return
        }
        val keyBytes = try {
            Base64.decode(config.transferKeyB64, Base64.DEFAULT)
        } catch (_: Exception) {
            ByteArray(0)
        }
        if (keyBytes.size != 32) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = "error",
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = 1,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = "Single Channel",
                    message = "Invalid transfer encryption key; reconnect to PC"
                )
            )
            return
        }

        if (!transferActive.compareAndSet(false, true)) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = "error",
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = 1,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = "Single Channel",
                    message = "Another transfer is already in progress"
                )
            )
            return
        }
        isCancelled = false
        isTransferRunning = true

        var primarySock: Socket? = null
        var usbSock: Socket? = null
        var currentTarget: IncomingFileTarget? = null
        var singleModeLabel = "Single Channel (Local Wi-Fi)"
        var finalModeLabel = singleModeLabel
        var totalFiles = 1
        var totalBatchBytes = 0L
        var startNano = System.nanoTime()

        try {
            onProgress(
                TransferProgressEvent(
                    active = true,
                    direction = "receive",
                    batchId = batchId,
                    status = "connecting",
                    fileName = "Preparing...",
                    currentIndex = 1,
                    totalFiles = 1,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = singleModeLabel,
                    message = "Receiving from ${config.pcName}..."
                )
            )

            val direct = if (config.connectionMode == "global") null else tryOpenDirectTcpSocket(config)
            if (direct == null) {
                if (config.globalWsUrl.isNotBlank()) {
                    GlobalWsTransfer.receiveFiles(
                        context = context,
                        config = config,
                        keyBytes = keyBytes,
                        batchId = batchId,
                        onProgress = onProgress
                    )
                    return
                }
                throw IOException("Laptop unreachable on Local Wi-Fi and Global Tunnel is not set.")
            }

            val (openedSock, netName) = direct
            primarySock = openedSock
            activeSocket = openedSock
            singleModeLabel = "Single Channel ($netName)"
            finalModeLabel = singleModeLabel

            if (netName == "Local Wi-Fi") {
                usbSock = tryOpenUsbTunnelSocket(context)
                secondarySocket = usbSock
            }

            val keySpec = SecretKeySpec(keyBytes, "AES")
            val devBytes = config.deviceId.toByteArray(Charsets.UTF_8)

            val out = DataOutputStream(
                BufferedOutputStream(openedSock.getOutputStream(), 64 * 1024)
            )
            val input = DataInputStream(
                BufferedInputStream(openedSock.getInputStream(), SOCKET_BUF_SIZE)
            )
            val encCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val decCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonces = NonceGenerator()

            out.write(MAGIC_BYTES)
            out.writeShort(devBytes.size)
            out.write(devBytes)

            val wantDual = usbSock != null
            val pullReq = JSONObject().apply {
                put("type", "batch_pull")
                put("batch_id", batchId)
                put("dual_channel", wantDual)
            }.toString().toByteArray(Charsets.UTF_8)
            sendEncryptedFrame(out, encCipher, keySpec, nonces, pullReq, pullReq.size)
            out.flush()

            val pullMeta = readEncryptedJson(input, decCipher, keySpec)
            if (!pullMeta.optBoolean("ok", false)) {
                throw IOException(pullMeta.optString("message", "Laptop transfer not available"))
            }

            totalFiles = maxOf(1, pullMeta.optInt("total_files", 1))
            totalBatchBytes = maxOf(0L, pullMeta.optLong("total_bytes", 0L))
            val dualProtocol = wantDual && pullMeta.optBoolean("dual_ready", false)

            var secIn: DataInputStream? = null
            var secDecCipher: Cipher? = null
            val usbAlive = AtomicBoolean(false)
            var usedDual = false

            if (dualProtocol && usbSock != null) {
                try {
                    val sOut = DataOutputStream(
                        BufferedOutputStream(usbSock.getOutputStream(), 64 * 1024)
                    )
                    val sIn = DataInputStream(
                        BufferedInputStream(usbSock.getInputStream(), SOCKET_BUF_SIZE)
                    )
                    val sEnc = Cipher.getInstance("AES/GCM/NoPadding")
                    val sDec = Cipher.getInstance("AES/GCM/NoPadding")
                    val sNonces = NonceGenerator()

                    sOut.write(MAGIC_BYTES)
                    sOut.writeShort(devBytes.size)
                    sOut.write(devBytes)

                    val joinReq = JSONObject().apply {
                        put("type", "dual_pull_join")
                        put("batch_id", batchId)
                    }.toString().toByteArray(Charsets.UTF_8)
                    sendEncryptedFrame(sOut, sEnc, keySpec, sNonces, joinReq, joinReq.size)
                    sOut.flush()

                    val joinReply = readEncryptedJson(sIn, sDec, keySpec)
                    if (joinReply.optBoolean("ok", false)) {
                        secIn = sIn
                        secDecCipher = sDec
                        usbAlive.set(true)
                        usedDual = true
                        finalModeLabel = DUAL_MODE_LABEL
                    }
                } catch (_: Exception) {
                    usbAlive.set(false)
                }
            }

            startNano = System.nanoTime()
            val batchRecvCounter = AtomicLong(0L)
            val lastEmitMs = AtomicLong(0L)
            var filesReceived = 0
            var lastFileName = ""
            var lastFileSize = 0L

            fun emitReceiveProgress(fileIndex: Int, fileName: String, fileSize: Long, fileRecv: Long) {
                val nowMs = System.currentTimeMillis()
                val prev = lastEmitMs.get()
                if (nowMs - prev < 150L || !lastEmitMs.compareAndSet(prev, nowMs)) return

                val recTotal = batchRecvCounter.get()
                val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
                val speedMBs = (recTotal / (1024.0 * 1024.0)) / elapsedDouble
                val speedMbps = speedMBs * 8.0
                val denom = maxOf(totalBatchBytes, recTotal)
                val pct = if (denom > 0L) ((recTotal * 100L) / denom).toInt().coerceIn(0, 99) else 0
                val activeMode = if (usbAlive.get()) DUAL_MODE_LABEL else singleModeLabel

                onProgress(
                    TransferProgressEvent(
                        active = true,
                        direction = "receive",
                        batchId = batchId,
                        status = "receiving",
                        fileName = fileName,
                        currentIndex = fileIndex,
                        totalFiles = totalFiles,
                        fileBytesSent = fileRecv,
                        fileTotalBytes = maxOf(fileSize, fileRecv),
                        batchBytesSent = recTotal,
                        batchTotalBytes = denom,
                        speedMBps = speedMBs,
                        speedMbps = speedMbps,
                        elapsedSec = elapsedDouble.toInt(),
                        percent = pct,
                        mode = activeMode,
                        message = "Receiving $fileName"
                    )
                )
            }

            for (fileIndex in 1..totalFiles) {
                if (isCancelled) throw IOException("Cancelled")

                val fileMeta = readEncryptedJson(input, decCipher, keySpec)
                if (fileMeta.optString("type") != "file_start") {
                    throw IOException("Expected file_start from laptop")
                }

                val fileName = fileMeta.optString("name", "file_$fileIndex")
                val fileSize = maxOf(0L, fileMeta.optLong("size", 0L))
                val serverWantsDual = dualProtocol && fileMeta.optBoolean("dual", false) && usbAlive.get()
                lastFileName = fileName
                lastFileSize = fileSize

                val target = openIncomingFileTarget(
                    context,
                    fileName,
                    preferRandomAccess = serverWantsDual,
                    batchId = batchId
                )
                currentTarget = target

                val fileRecvCounter = AtomicLong(0L)

                if (!dualProtocol) {
                    val outStream = target.outputStream
                        ?: throw IOException("Output stream unavailable")
                    while (true) {
                        if (isCancelled) throw IOException("Cancelled")
                        val plain = readEncryptedFrame(input, decCipher, keySpec)
                        if (plain.isEmpty()) break

                        outStream.write(plain)
                        val fRecv = fileRecvCounter.addAndGet(plain.size.toLong())
                        batchRecvCounter.addAndGet(plain.size.toLong())
                        emitReceiveProgress(fileIndex, fileName, fileSize, fRecv)
                    }
                } else {
                    val canDual = serverWantsDual && target.fileChannel != null
                    val readyJson = JSONObject().apply {
                        put("ok", true)
                        put("dual", canDual)
                    }.toString().toByteArray(Charsets.UTF_8)
                    sendEncryptedFrame(out, encCipher, keySpec, nonces, readyJson, readyJson.size)
                    out.flush()

                    val ch = target.fileChannel
                    val fallbackOut = target.outputStream

                    var usbThread: Thread? = null
                    if (canDual && ch != null && secIn != null && secDecCipher != null) {
                        val sIn = secIn
                        val sDec = secDecCipher
                        usbThread = Thread {
                            try {
                                while (!isCancelled && usbAlive.get()) {
                                    val plain = readEncryptedFrame(sIn, sDec, keySpec)
                                    if (plain.isEmpty()) continue
                                    val tag = plain[0]
                                    if (tag == TAG_CHUNK && plain.size >= 13) {
                                        val bb = ByteBuffer.wrap(plain, 1, 12)
                                        bb.int
                                        val offset = bb.long
                                        val dataLen = plain.size - 13
                                        writeFullyAt(ch, plain, 13, dataLen, offset)
                                        val fRecv = fileRecvCounter.addAndGet(dataLen.toLong())
                                        batchRecvCounter.addAndGet(dataLen.toLong())
                                        emitReceiveProgress(fileIndex, fileName, fileSize, fRecv)
                                    } else if (tag == TAG_FILE_EOF) {
                                        break
                                    } else if (tag == TAG_BATCH_CLOSE) {
                                        usbAlive.set(false)
                                        break
                                    }
                                }
                            } catch (_: Exception) {
                                usbAlive.set(false)
                            }
                        }.apply { start() }
                    }

                    while (!isCancelled) {
                        val plain = readEncryptedFrame(input, decCipher, keySpec)
                        if (plain.isEmpty()) continue
                        val tag = plain[0]
                        if (tag == TAG_CHUNK && plain.size >= 13) {
                            val bb = ByteBuffer.wrap(plain, 1, 12)
                            bb.int
                            val offset = bb.long
                            val dataLen = plain.size - 13
                            if (ch != null) {
                                writeFullyAt(ch, plain, 13, dataLen, offset)
                            } else if (fallbackOut != null) {
                                fallbackOut.write(plain, 13, dataLen)
                            }
                            val fRecv = fileRecvCounter.addAndGet(dataLen.toLong())
                            batchRecvCounter.addAndGet(dataLen.toLong())
                            emitReceiveProgress(fileIndex, fileName, fileSize, fRecv)
                        } else if (tag == TAG_FILE_EOF) {
                            break
                        }
                    }

                    usbThread?.join()
                }

                if (isCancelled) throw IOException("Cancelled")

                finalizeIncomingFile(context, target)
                currentTarget = null
                filesReceived++

                val fileAck = JSONObject().apply {
                    put("ok", true)
                    put("index", fileIndex)
                    put("bytes", fileRecvCounter.get())
                }.toString().toByteArray(Charsets.UTF_8)
                sendEncryptedFrame(out, encCipher, keySpec, nonces, fileAck, fileAck.size)
                out.flush()
            }

            val endMsg = readEncryptedJson(input, decCipher, keySpec)
            if (endMsg.optString("type") == "batch_end") {
                val ackEnd = JSONObject().apply {
                    put("ok", true)
                    put("files_received", filesReceived)
                }.toString().toByteArray(Charsets.UTF_8)
                sendEncryptedFrame(out, encCipher, keySpec, nonces, ackEnd, ackEnd.size)
                out.flush()
            }

            val totalReceived = batchRecvCounter.get()
            val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
            val avgMBs = (totalReceived / (1024.0 * 1024.0)) / elapsedDouble
            val avgMbps = avgMBs * 8.0
            val label = if (filesReceived == 1) {
                "1 file received in Downloads/All Connect"
            } else {
                "$filesReceived files received in Downloads/All Connect"
            }
            val doneMode = if (usedDual) DUAL_MODE_LABEL else singleModeLabel

            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = "completed",
                    fileName = lastFileName,
                    currentIndex = filesReceived,
                    totalFiles = filesReceived,
                    fileBytesSent = lastFileSize,
                    fileTotalBytes = lastFileSize,
                    batchBytesSent = totalReceived,
                    batchTotalBytes = maxOf(totalBatchBytes, totalReceived),
                    speedMBps = avgMBs,
                    speedMbps = avgMbps,
                    elapsedSec = elapsedDouble.toInt(),
                    percent = 100,
                    mode = doneMode,
                    message = label
                )
            )
        } catch (e: Exception) {
            abortIncomingFile(context, currentTarget)
            currentTarget = null
            val status = if (isCancelled) "cancelled" else "error"
            val msg = if (isCancelled) {
                "File receive cancelled"
            } else {
                e.message ?: "Failed to receive files from laptop"
            }
            val elapsedInt = maxOf(0, ((System.nanoTime() - startNano) / 1_000_000_000L).toInt())
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = status,
                    fileName = "",
                    currentIndex = 0,
                    totalFiles = totalFiles,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = totalBatchBytes,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = elapsedInt,
                    percent = 0,
                    mode = finalModeLabel,
                    message = msg
                )
            )
        } finally {
            if (batchId.isNotBlank()) batchTargetDirs.remove(batchId)
            isTransferRunning = false
            transferActive.set(false)
            if (activeSocket === primarySock) activeSocket = null
            if (secondarySocket === usbSock) secondarySocket = null
            try {
                usbSock?.close()
            } catch (_: Exception) {
            }
            try {
                primarySock?.close()
            } catch (_: Exception) {
            }
        }
    }
}
