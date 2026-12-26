package com.appu.allconnect.mobile_app

import android.content.Context
import android.util.Base64
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.SecureRandom
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

internal class SimpleWebSocketClient(
    private val socket: Socket,
    private val input: DataInputStream,
    private val output: BufferedOutputStream
) {
    private val writeLock = Any()
    private val random = SecureRandom()

    companion object {
        private const val SOCKET_BUF = 1024 * 1024

        fun connect(wsUrl: String, connectTimeoutMs: Int = 8000): SimpleWebSocketClient {
            val uri = URI(wsUrl)
            val scheme = (uri.scheme ?: "wss").lowercase()
            val isSecure = scheme == "wss" || scheme == "https"
            val host = uri.host ?: throw IOException("Invalid Global URL: $wsUrl")
            val port = if (uri.port > 0) uri.port else if (isSecure) 443 else 80
            val rawPath = uri.rawPath?.takeIf { it.isNotEmpty() } ?: "/"
            val pathWithQuery = if (!uri.rawQuery.isNullOrEmpty()) "$rawPath?${uri.rawQuery}" else rawPath
            val hostHeader = if ((isSecure && port == 443) || (!isSecure && port == 80)) {
                host
            } else {
                "$host:$port"
            }

            val plainSock = Socket()
            plainSock.tcpNoDelay = true
            plainSock.sendBufferSize = SOCKET_BUF
            plainSock.receiveBufferSize = SOCKET_BUF
            plainSock.connect(InetSocketAddress(host, port), connectTimeoutMs)

            val finalSock: Socket = if (isSecure) {
                val factory = SSLSocketFactory.getDefault() as SSLSocketFactory
                val ssl = factory.createSocket(plainSock, host, port, true) as SSLSocket
                ssl.soTimeout = 45_000
                ssl.startHandshake()
                val hv = javax.net.ssl.HttpsURLConnection.getDefaultHostnameVerifier()
                if (!hv.verify(host, ssl.session)) {
                    try { ssl.close() } catch (_: Exception) {}
                    throw javax.net.ssl.SSLPeerUnverifiedException("Hostname verification failed for $host")
                }
                ssl
            } else {
                plainSock.soTimeout = 45_000
                plainSock
            }

            val bis = BufferedInputStream(finalSock.getInputStream(), SOCKET_BUF)
            val dis = DataInputStream(bis)
            val bos = BufferedOutputStream(finalSock.getOutputStream(), SOCKET_BUF)

            val nonceKeyBytes = ByteArray(16).also { SecureRandom().nextBytes(it) }
            val wsKey = Base64.encodeToString(nonceKeyBytes, Base64.NO_WRAP)

            val request = buildString {
                append("GET ").append(pathWithQuery).append(" HTTP/1.1\r\n")
                append("Host: ").append(hostHeader).append("\r\n")
                append("Upgrade: websocket\r\n")
                append("Connection: Upgrade\r\n")
                append("Sec-WebSocket-Key: ").append(wsKey).append("\r\n")
                append("Sec-WebSocket-Version: 13\r\n")
                append("User-Agent: AllConnect-Android/1.0\r\n")
                append("\r\n")
            }
            bos.write(request.toByteArray(Charsets.US_ASCII))
            bos.flush()

            val statusLine = readAsciiLine(dis)
            if (!statusLine.contains(" 101 ")) {
                try {
                    finalSock.close()
                } catch (_: Exception) {
                }
                throw IOException("Global Tunnel handshake failed: $statusLine")
            }

            while (true) {
                val headerLine = readAsciiLine(dis)
                if (headerLine.isEmpty()) break
            }

            return SimpleWebSocketClient(finalSock, dis, bos)
        }

        private fun readAsciiLine(dis: DataInputStream): String {
            val out = ByteArrayOutputStream(128)
            while (true) {
                val b = dis.readUnsignedByte()
                if (b == '\n'.code) break
                if (b != '\r'.code) out.write(b)
                if (out.size() > 8192) throw IOException("HTTP header too long")
            }
            return out.toString("US-ASCII")
        }
    }

    fun sendText(text: String) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        sendFrame(0x01, bytes, bytes.size)
    }

    fun sendBinary(data: ByteArray, length: Int = data.size) {
        sendFrame(0x02, data, length)
    }

    private fun sendFrame(opcode: Int, data: ByteArray, length: Int) {
        synchronized(writeLock) {
            val mask = ByteArray(4)
            random.nextBytes(mask)

            val headerSize = when {
                length <= 125 -> 2
                length <= 65535 -> 4
                else -> 10
            }
            val packet = ByteArray(headerSize + 4 + length)
            var idx = 0
            packet[idx++] = (0x80 or (opcode and 0x0F)).toByte()

            when {
                length <= 125 -> {
                    packet[idx++] = (0x80 or length).toByte()
                }
                length <= 65535 -> {
                    packet[idx++] = (0x80 or 126).toByte()
                    packet[idx++] = ((length ushr 8) and 0xFF).toByte()
                    packet[idx++] = (length and 0xFF).toByte()
                }
                else -> {
                    packet[idx++] = (0x80 or 127).toByte()
                    val lenLong = length.toLong()
                    for (shift in 56 downTo 0 step 8) {
                        packet[idx++] = ((lenLong ushr shift) and 0xFFL).toByte()
                    }
                }
            }

            System.arraycopy(mask, 0, packet, idx, 4)
            idx += 4

            for (i in 0 until length) {
                packet[idx + i] = (data[i].toInt() xor mask[i and 3].toInt()).toByte()
            }

            output.write(packet)
            output.flush()
        }
    }

    fun readMessage(): ByteArray {
        val assembled = ByteArrayOutputStream()
        var started = false

        while (true) {
            val b0 = input.readUnsignedByte()
            val b1 = input.readUnsignedByte()

            val fin = (b0 and 0x80) != 0
            val opcode = b0 and 0x0F
            val masked = (b1 and 0x80) != 0
            var payloadLen = (b1 and 0x7F).toLong()

            if (payloadLen == 126L) {
                payloadLen = input.readUnsignedShort().toLong()
            } else if (payloadLen == 127L) {
                payloadLen = input.readLong()
            }

            if (payloadLen < 0L || payloadLen > 8L * 1024L * 1024L) {
                throw IOException("Invalid WebSocket frame length: $payloadLen")
            }

            val maskKey = if (masked) {
                ByteArray(4).also { input.readFully(it) }
            } else {
                null
            }

            val payload = ByteArray(payloadLen.toInt())
            if (payload.isNotEmpty()) {
                input.readFully(payload)
                if (maskKey != null) {
                    for (i in payload.indices) {
                        payload[i] = (payload[i].toInt() xor maskKey[i and 3].toInt()).toByte()
                    }
                }
            }

            when (opcode) {
                0x08 -> throw IOException("Global Tunnel closed by server")
                0x09 -> {
 // Ping Pong 
                    sendFrame(0x0A, payload, payload.size)
                    continue
                }
                0x0A -> continue // Pong
                0x01, 0x02 -> {
                    if (fin && !started) {
                        return payload
                    }
                    started = true
                    assembled.write(payload)
                    if (fin) return assembled.toByteArray()
                }
                0x00 -> {
                    assembled.write(payload)
                    if (fin) return assembled.toByteArray()
                }
            }
        }
    }

    fun close() {
        try {
            socket.close()
        } catch (_: Exception) {
        }
    }
}

internal object GlobalWsTransfer {
    private const val WS_CHUNK_SIZE = 512 * 1024 // 512 KB Global chunk
    private const val GLOBAL_MODE_LABEL = "Global Cloud (WSS Tunnel)"
    private const val GLOBAL_HTTP_UP_LABEL = "Global Cloud (HTTP Stream)"
    private const val GLOBAL_HTTP_DL_LABEL = "Global Cloud (HTTP 206)"

    @Volatile
    private var activeWs: SimpleWebSocketClient? = null

    @Volatile
    private var activeHttpConn: HttpURLConnection? = null

    @Volatile
    private var isCancelled: Boolean = false

    fun cancel() {
        isCancelled = true
        try {
            activeWs?.close()
        } catch (_: Exception) {
        }
        try {
            activeHttpConn?.disconnect()
        } catch (_: Exception) {
        }
    }

    private fun toHttpBaseUrl(rawUrl: String): String {
        var clean = rawUrl.trim().trimEnd('/')
        if (clean.isEmpty()) return ""
        if (clean.startsWith("wss://", ignoreCase = true)) {
            clean = "https://" + clean.substring(6)
        } else if (clean.startsWith("ws://", ignoreCase = true)) {
            clean = "http://" + clean.substring(5)
        } else if (!clean.startsWith("https://", ignoreCase = true) &&
            !clean.startsWith("http://", ignoreCase = true)
        ) {
            clean = "https://$clean"
        }
        return clean
    }

    internal fun buildHmacHeaders(
        method: String,
        pathOnly: String,
        deviceId: String,
        sharedKeyBytes: ByteArray
    ): Map<String, String> {
        val ts = (System.currentTimeMillis() / 1000L).toString()
        val randBytes = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val nonce = buildString(24) {
            for (b in randBytes) {
                append(String.format(Locale.US, "%02x", b.toInt() and 0xFF))
            }
        }
        val cleanPath = pathOnly.substringBefore('?')
        val canonical = "${method.uppercase(Locale.US)}\n$cleanPath\n$deviceId\n$ts\n$nonce"
        val mac = Mac.getInstance("HmacSHA256").apply {
            init(SecretKeySpec(sharedKeyBytes, "HmacSHA256"))
        }
        val sig = Base64.encodeToString(mac.doFinal(canonical.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
        return mapOf(
            "X-AC-Device" to deviceId,
            "X-AC-Ts" to ts,
            "X-AC-Nonce" to nonce,
            "X-AC-Sig" to sig
        )
    }

    fun sendFilesHttp(
        context: Context,
        config: TransferTargetConfig,
        files: List<TurboTransferEngine.UriMeta>,
        totalBatchBytes: Long,
        batchId: String,
        onProgress: (TransferProgressEvent) -> Unit
    ): Boolean {
        val preferredRaw =
            if (config.globalWsUrl.isNotBlank()) config.globalWsUrl else config.activeHttpBase
        val base = toHttpBaseUrl(preferredRaw)
        val sharedKey = try {
            Base64.decode(config.sharedKeyB64, Base64.DEFAULT)
        } catch (_: Exception) {
            ByteArray(0)
        }
        if (base.isBlank() || sharedKey.size != 32 || config.deviceId.isBlank()) {
            return false
        }

        isCancelled = false
        val totalFiles = files.size
        var startNano = System.nanoTime()
        var batchBytesSent = 0L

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
                    mode = GLOBAL_HTTP_UP_LABEL,
                    message = "Streaming upload via Global Cloud..."
                )
            )
            startNano = System.nanoTime()
            val buffer = ByteArray(WS_CHUNK_SIZE)
            var lastEmitMs = 0L

            for ((idx, meta) in files.withIndex()) {
                if (isCancelled) throw IOException("Cancelled")
                val fileIndex = idx + 1
                val encName = URLEncoder.encode(meta.name, "UTF-8")
                val url = URL("$base/files/upload?name=$encName")
                val conn = (url.openConnection() as HttpURLConnection).apply {
                    connectTimeout = 10_000
                    readTimeout = 45_000
                    requestMethod = "POST"
                    doOutput = true
                    useCaches = false
                    setRequestProperty("X-File-Name", encName)
                    setRequestProperty("Content-Type", "application/octet-stream")
                    buildHmacHeaders("POST", "/files/upload", config.deviceId, sharedKey).forEach { (k, v) ->
                        setRequestProperty(k, v)
                    }
                    if (meta.size > 0L) {
                        setFixedLengthStreamingMode(meta.size)
                    } else {
                        setChunkedStreamingMode(256 * 1024)
                    }
                }
                activeHttpConn = conn
                try {
                    var fileBytesSent = 0L
                    val rawStream = context.contentResolver.openInputStream(meta.uri)
                        ?: throw IOException("Cannot read ${meta.name}")
                    BufferedInputStream(rawStream, WS_CHUNK_SIZE).use { bis ->
                        BufferedOutputStream(conn.outputStream, WS_CHUNK_SIZE).use { bos ->
                            while (true) {
                                if (isCancelled) throw IOException("Cancelled")
                                val read = TurboTransferEngine.readFullChunk(bis, buffer)
                                if (read <= 0) break
                                bos.write(buffer, 0, read)
                                fileBytesSent += read
                                batchBytesSent += read

                                val nowMs = System.currentTimeMillis()
                                if (nowMs - lastEmitMs >= 150L) {
                                    lastEmitMs = nowMs
                                    val elapsedSec = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
                                    val speedMBs = (batchBytesSent / (1024.0 * 1024.0)) / elapsedSec
                                    val denom = maxOf(totalBatchBytes, batchBytesSent)
                                    val pct = if (denom > 0L) ((batchBytesSent * 100L) / denom).toInt().coerceIn(0, 99) else 0
                                    onProgress(
                                        TransferProgressEvent(
                                            active = true,
                                            direction = "send",
                                            batchId = batchId,
                                            status = "sending",
                                            fileName = meta.name,
                                            currentIndex = fileIndex,
                                            totalFiles = totalFiles,
                                            fileBytesSent = fileBytesSent,
                                            fileTotalBytes = maxOf(meta.size, fileBytesSent),
                                            batchBytesSent = batchBytesSent,
                                            batchTotalBytes = denom,
                                            speedMBps = speedMBs,
                                            speedMbps = speedMBs * 8.0,
                                            elapsedSec = elapsedSec.toInt(),
                                            percent = pct,
                                            mode = GLOBAL_HTTP_UP_LABEL,
                                            message = "Uploading ${meta.name}"
                                        )
                                    )
                                }
                            }
                            bos.flush()
                        }
                    }

                    val code = conn.responseCode
                    if (code !in 200..299) {
                        val errBody = try {
                            conn.errorStream?.bufferedReader()?.use { it.readText() } ?: ""
                        } catch (_: Exception) {
                            ""
                        }
                        if (code == 401 || code == 403 || code == 429 || (code >= 500 && batchBytesSent > 0L)) {
                            throw IOException("HTTP $code $errBody".trim())
                        }
                        return false
                    }
                } finally {
                    activeHttpConn = null
                    try {
                        conn.disconnect()
                    } catch (_: Exception) {
                    }
                }
            }

            val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
            val avgMBs = (batchBytesSent / (1024.0 * 1024.0)) / elapsedDouble
            val label = if (totalFiles == 1) "1 file sent successfully" else "$totalFiles files sent successfully"
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = "completed",
                    fileName = files.last().name,
                    currentIndex = totalFiles,
                    totalFiles = totalFiles,
                    fileBytesSent = files.last().size,
                    fileTotalBytes = files.last().size,
                    batchBytesSent = batchBytesSent,
                    batchTotalBytes = maxOf(totalBatchBytes, batchBytesSent),
                    speedMBps = avgMBs,
                    speedMbps = avgMBs * 8.0,
                    elapsedSec = elapsedDouble.toInt(),
                    percent = 100,
                    mode = GLOBAL_HTTP_UP_LABEL,
                    message = label
                )
            )
            return true
        } catch (e: Exception) {
            if (isCancelled) {
                val elapsedInt = maxOf(0, ((System.nanoTime() - startNano) / 1_000_000_000L).toInt())
                onProgress(
                    TransferProgressEvent(
                        active = false,
                        direction = "send",
                        batchId = batchId,
                        status = "cancelled",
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
                        mode = GLOBAL_HTTP_UP_LABEL,
                        message = "File transfer cancelled"
                    )
                )
                return true
            }
            if (batchBytesSent == 0L) {
                return false
            }
            val elapsedInt = maxOf(0, ((System.nanoTime() - startNano) / 1_000_000_000L).toInt())
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "send",
                    batchId = batchId,
                    status = "error",
                    fileName = files.firstOrNull()?.name ?: "",
                    currentIndex = 0,
                    totalFiles = totalFiles,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = batchBytesSent,
                    batchTotalBytes = totalBatchBytes,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = elapsedInt,
                    percent = 0,
                    mode = GLOBAL_HTTP_UP_LABEL,
                    message = e.message ?: "Global Cloud HTTP upload failed"
                )
            )
            return true
        } finally {
            activeHttpConn = null
        }
    }

    fun downloadFilesHttp(
        context: Context,
        baseUrl: String,
        deviceId: String,
        sharedKeyB64: String,
        pcName: String,
        paths: List<String>,
        onProgress: (TransferProgressEvent) -> Unit
    ) {
        val base = toHttpBaseUrl(baseUrl)
        val sharedKey = try {
            Base64.decode(sharedKeyB64, Base64.DEFAULT)
        } catch (_: Exception) {
            ByteArray(0)
        }
        val batchId = "httpdl_${System.currentTimeMillis()}"
        if (base.isBlank() || sharedKey.size != 32 || deviceId.isBlank() || paths.isEmpty()) {
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = "error",
                    fileName = paths.firstOrNull()?.replace('\\', '/')?.substringAfterLast('/') ?: "",
                    currentIndex = 0,
                    totalFiles = paths.size,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = GLOBAL_HTTP_DL_LABEL,
                    message = "Cannot start global download: missing endpoint or credentials"
                )
            )
            return
        }

        isCancelled = false
        val totalFiles = paths.size
        var currentTarget: TurboTransferEngine.IncomingFileTarget? = null
        val startNano = System.nanoTime()
        var batchBytesReceived = 0L
        var lastName = ""
        var lastFileSize = 0L

        try {
            onProgress(
                TransferProgressEvent(
                    active = true,
                    direction = "receive",
                    batchId = batchId,
                    status = "connecting",
                    fileName = File(paths.first()).name,
                    currentIndex = 1,
                    totalFiles = totalFiles,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = 0L,
                    batchTotalBytes = 0L,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = 0,
                    percent = 0,
                    mode = GLOBAL_HTTP_DL_LABEL,
                    message = "Downloading from $pcName..."
                )
            )

            val buf = ByteArray(WS_CHUNK_SIZE)
            var lastEmitMs = 0L

            for ((idx, pcPath) in paths.withIndex()) {
                if (isCancelled) throw IOException("Cancelled")
                val fileIndex = idx + 1
                val winName = pcPath.replace('\\', '/').substringAfterLast('/').ifBlank { "file_$fileIndex" }
                lastName = winName
                val target = TurboTransferEngine.openIncomingFileTarget(
                    context = context,
                    fileName = winName,
                    preferRandomAccess = false
                )
                currentTarget = target
                val out = target.outputStream ?: throw IOException("Cannot write $winName")

                var fileReceived = 0L
                var expectedTotal = -1L
                var attempts = 0
                val encPath = URLEncoder.encode(pcPath, "UTF-8")

                while (!isCancelled) {
                    attempts++
                    val conn = (URL("$base/files/download?path=$encPath").openConnection() as HttpURLConnection).apply {
                        connectTimeout = 10_000
                        readTimeout = 45_000
                        requestMethod = "GET"
                        useCaches = false
                        buildHmacHeaders("GET", "/files/download", deviceId, sharedKey).forEach { (k, v) ->
                            setRequestProperty(k, v)
                        }
                        if (fileReceived > 0L) {
                            setRequestProperty("Range", "bytes=$fileReceived-")
                        }
                    }
                    activeHttpConn = conn
                    try {
                        val code = conn.responseCode
                        if (fileReceived > 0L && code == 200) {
                            throw IOException(
                                "Server returned HTTP 200 on resume attempt (expected 206); aborting to prevent file corruption"
                            )
                        }
                        if (code != 200 && code != 206) {
                            throw IOException("Download rejected (HTTP $code)")
                        }
                        val cr = conn.getHeaderField("Content-Range") ?: ""
                        if (code == 206 && cr.contains("/")) {
                            expectedTotal = cr.substringAfterLast("/").trim().toLongOrNull() ?: expectedTotal
                        } else if (expectedTotal < 0L) {
                            val cl = conn.getHeaderFieldLong("Content-Length", -1L)
                            if (cl >= 0L) expectedTotal = cl
                        }

                        var streamCompletedCleanly = true
                        try {
                            BufferedInputStream(conn.inputStream, WS_CHUNK_SIZE).use { bis ->
                                while (true) {
                                    if (isCancelled) throw IOException("Cancelled")
                                    val n = bis.read(buf)
                                    if (n < 0) break
                                    if (n == 0) continue
                                    out.write(buf, 0, n)
                                    fileReceived += n
                                    batchBytesReceived += n
                                    val nowMs = System.currentTimeMillis()
                                    if (nowMs - lastEmitMs >= 150L) {
                                        lastEmitMs = nowMs
                                        val elapsedSec = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
                                        val speedMBs = (batchBytesReceived / (1024.0 * 1024.0)) / elapsedSec
                                        val fTotal = maxOf(expectedTotal, fileReceived)
                                        val pct = if (fTotal > 0L) {
                                            (((idx.toDouble() + (fileReceived.toDouble() / fTotal)) / totalFiles) * 100.0)
                                                .toInt().coerceIn(0, 99)
                                        } else {
                                            (((idx.toDouble()) / totalFiles) * 100.0).toInt().coerceIn(0, 99)
                                        }
                                        onProgress(
                                            TransferProgressEvent(
                                                active = true,
                                                direction = "receive",
                                                batchId = batchId,
                                                status = "receiving",
                                                fileName = winName,
                                                currentIndex = fileIndex,
                                                totalFiles = totalFiles,
                                                fileBytesSent = fileReceived,
                                                fileTotalBytes = fTotal,
                                                batchBytesSent = batchBytesReceived,
                                                batchTotalBytes = maxOf(fTotal, batchBytesReceived),
                                                speedMBps = speedMBs,
                                                speedMbps = speedMBs * 8.0,
                                                elapsedSec = elapsedSec.toInt(),
                                                percent = pct,
                                                mode = GLOBAL_HTTP_DL_LABEL,
                                                message = "Downloading $winName"
                                            )
                                        )
                                    }
                                }
                            }
                        } catch (io: IOException) {
                            streamCompletedCleanly = false
                            if (isCancelled || attempts >= 4 || (expectedTotal > 0L && fileReceived == 0L && attempts >= 2)) {
                                throw io
                            }
                        } finally {
                            activeHttpConn = null
                            try {
                                conn.disconnect()
                            } catch (_: Exception) {
                            }
                        }

                        if (streamCompletedCleanly && (expectedTotal < 0L || fileReceived >= expectedTotal)) {
                            break
                        }
                        if (attempts >= 4) {
                            throw IOException("Incomplete HTTP 206 stream for $winName")
                        }
                        Thread.sleep(600L)
                    } finally {
                        activeHttpConn = null
                        try {
                            conn.disconnect()
                        } catch (_: Exception) {
                        }
                    }
                }

                lastFileSize = fileReceived
                TurboTransferEngine.finalizeIncomingFile(context, target)
                currentTarget = null
            }

            val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
            val avgMBs = (batchBytesReceived / (1024.0 * 1024.0)) / elapsedDouble
            val label = if (totalFiles == 1) {
                "1 file received in Downloads/All Connect"
            } else {
                "$totalFiles files received in Downloads/All Connect"
            }
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = "completed",
                    fileName = lastName,
                    currentIndex = totalFiles,
                    totalFiles = totalFiles,
                    fileBytesSent = lastFileSize,
                    fileTotalBytes = lastFileSize,
                    batchBytesSent = batchBytesReceived,
                    batchTotalBytes = batchBytesReceived,
                    speedMBps = avgMBs,
                    speedMbps = avgMBs * 8.0,
                    elapsedSec = elapsedDouble.toInt(),
                    percent = 100,
                    mode = GLOBAL_HTTP_DL_LABEL,
                    message = label
                )
            )
        } catch (e: Exception) {
            TurboTransferEngine.abortIncomingFile(context, currentTarget)
            val elapsedInt = maxOf(0, ((System.nanoTime() - startNano) / 1_000_000_000L).toInt())
            onProgress(
                TransferProgressEvent(
                    active = false,
                    direction = "receive",
                    batchId = batchId,
                    status = if (isCancelled) "cancelled" else "error",
                    fileName = lastName,
                    currentIndex = 0,
                    totalFiles = totalFiles,
                    fileBytesSent = 0L,
                    fileTotalBytes = 0L,
                    batchBytesSent = batchBytesReceived,
                    batchTotalBytes = batchBytesReceived,
                    speedMBps = 0.0,
                    speedMbps = 0.0,
                    elapsedSec = elapsedInt,
                    percent = 0,
                    mode = GLOBAL_HTTP_DL_LABEL,
                    message = if (isCancelled) "Download cancelled" else (e.message ?: "Global download failed")
                )
            )
        }
    }

    private fun buildTransferUrl(baseWsUrl: String): String {
        var clean = baseWsUrl.trim().trimEnd('/')
        if (clean.startsWith("https://", ignoreCase = true)) {
            clean = "wss://" + clean.substring(8)
        } else if (clean.startsWith("http://", ignoreCase = true)) {
            clean = "ws://" + clean.substring(7)
        } else if (!clean.startsWith("wss://", ignoreCase = true) &&
            !clean.startsWith("ws://", ignoreCase = true)
        ) {
            clean = "wss://$clean"
        }
        return if (clean.endsWith("/transfer")) clean else "$clean/transfer"
    }

    private fun encryptWsFrame(
        cipher: Cipher,
        keySpec: SecretKeySpec,
        nonces: TurboTransferEngine.NonceGenerator,
        plain: ByteArray,
        length: Int
    ): ByteArray {
        val nonce = nonces.next()
        cipher.init(Cipher.ENCRYPT_MODE, keySpec, GCMParameterSpec(128, nonce))
        val encrypted = if (length == 0) {
            cipher.doFinal()
        } else {
            cipher.doFinal(plain, 0, length)
        }
        val frame = ByteArray(12 + encrypted.size)
        System.arraycopy(nonce, 0, frame, 0, 12)
        System.arraycopy(encrypted, 0, frame, 12, encrypted.size)
        return frame
    }

    private fun decryptWsFrame(
        cipher: Cipher,
        keySpec: SecretKeySpec,
        frame: ByteArray
    ): ByteArray {
        if (frame.size < 28) throw IOException("Invalid encrypted Global frame")
        val nonce = frame.copyOfRange(0, 12)
        val ctAndTag = frame.copyOfRange(12, frame.size)
        cipher.init(Cipher.DECRYPT_MODE, keySpec, GCMParameterSpec(128, nonce))
        return cipher.doFinal(ctAndTag)
    }

    private fun sendEncryptedJson(
        ws: SimpleWebSocketClient,
        cipher: Cipher,
        keySpec: SecretKeySpec,
        nonces: TurboTransferEngine.NonceGenerator,
        json: JSONObject
    ) {
        val bytes = json.toString().toByteArray(Charsets.UTF_8)
        val frame = encryptWsFrame(cipher, keySpec, nonces, bytes, bytes.size)
        ws.sendBinary(frame)
    }

    private fun readEncryptedJson(
        ws: SimpleWebSocketClient,
        decCipher: Cipher,
        keySpec: SecretKeySpec
    ): JSONObject {
        val frame = ws.readMessage()
        val plain = decryptWsFrame(decCipher, keySpec, frame)
        return JSONObject(String(plain, Charsets.UTF_8))
    }

    // =====================================================
    // 1. PHONE -> LAPTOP (Global Cloud WSS)
    // =====================================================
    fun sendFiles(
        context: Context,
        config: TransferTargetConfig,
        keyBytes: ByteArray,
        files: List<TurboTransferEngine.UriMeta>,
        totalBatchBytes: Long,
        batchId: String,
        onProgress: (TransferProgressEvent) -> Unit
    ) {
        isCancelled = false
        var ws: SimpleWebSocketClient? = null
        val totalFiles = files.size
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
                    mode = GLOBAL_MODE_LABEL,
                    message = "Connecting via Global Cloud..."
                )
            )

            val transferUrl = buildTransferUrl(config.globalWsUrl)
            ws = SimpleWebSocketClient.connect(transferUrl)
            activeWs = ws

            val keySpec = SecretKeySpec(keyBytes, "AES")
            val encCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val decCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonces = TurboTransferEngine.NonceGenerator()

            // 1. Global WS Hello
            val hello = JSONObject().apply {
                put("type", "ws_hello")
                put("device_id", config.deviceId)
            }.toString()
            ws.sendText(hello)

            // 2. Batch Start
            sendEncryptedJson(
                ws,
                encCipher,
                keySpec,
                nonces,
                JSONObject().apply {
                    put("type", "batch_start")
                    put("batch_id", batchId)
                    put("total_files", totalFiles)
                    put("total_bytes", totalBatchBytes)
                }
            )

            val startReply = readEncryptedJson(ws, decCipher, keySpec)
            if (!startReply.optBoolean("ok", false)) {
                throw IOException(startReply.optString("message", "Laptop rejected transfer"))
            }

            startNano = System.nanoTime()
            val buffer = ByteArray(WS_CHUNK_SIZE)
            val emptyBytes = ByteArray(0)
            var batchBytesSent = 0L
            var lastEmitMs = 0L

            for ((idx, meta) in files.withIndex()) {
                if (isCancelled) throw IOException("Cancelled")
                val fileIndex = idx + 1

                sendEncryptedJson(
                    ws,
                    encCipher,
                    keySpec,
                    nonces,
                    JSONObject().apply {
                        put("type", "file_start")
                        put("index", fileIndex)
                        put("name", meta.name)
                        put("size", meta.size)
                    }
                )

                var fileBytesSent = 0L
                val rawStream = context.contentResolver.openInputStream(meta.uri)
                    ?: throw IOException("Cannot read ${meta.name}")

                BufferedInputStream(rawStream, WS_CHUNK_SIZE).use { bis ->
                    while (true) {
                        if (isCancelled) throw IOException("Cancelled")
                        val read = TurboTransferEngine.readFullChunk(bis, buffer)
                        if (read <= 0) break

                        val chunkFrame = encryptWsFrame(encCipher, keySpec, nonces, buffer, read)
                        ws.sendBinary(chunkFrame)
                        fileBytesSent += read
                        batchBytesSent += read

                        val nowMs = System.currentTimeMillis()
                        if (nowMs - lastEmitMs >= 150L) {
                            lastEmitMs = nowMs
                            val elapsedSec = maxOf(
                                0.001,
                                (System.nanoTime() - startNano) / 1_000_000_000.0
                            )
                            val speedMBs = (batchBytesSent / (1024.0 * 1024.0)) / elapsedSec
                            val denom = maxOf(totalBatchBytes, batchBytesSent)
                            val pct = if (denom > 0L) {
                                ((batchBytesSent * 100L) / denom).toInt().coerceIn(0, 99)
                            } else {
                                0
                            }
                            onProgress(
                                TransferProgressEvent(
                                    active = true,
                                    direction = "send",
                                    batchId = batchId,
                                    status = "sending",
                                    fileName = meta.name,
                                    currentIndex = fileIndex,
                                    totalFiles = totalFiles,
                                    fileBytesSent = fileBytesSent,
                                    fileTotalBytes = maxOf(meta.size, fileBytesSent),
                                    batchBytesSent = batchBytesSent,
                                    batchTotalBytes = denom,
                                    speedMBps = speedMBs,
                                    speedMbps = speedMBs * 8.0,
                                    elapsedSec = elapsedSec.toInt(),
                                    percent = pct,
                                    mode = GLOBAL_MODE_LABEL,
                                    message = "Sending ${meta.name}"
                                )
                            )
                        }
                    }
                }

                // 0-byte EOF frame
                val eofFrame = encryptWsFrame(encCipher, keySpec, nonces, emptyBytes, 0)
                ws.sendBinary(eofFrame)

                val fileAck = readEncryptedJson(ws, decCipher, keySpec)
                if (!fileAck.optBoolean("ok", false)) {
                    throw IOException("Laptop failed saving ${meta.name}")
                }
            }

            sendEncryptedJson(
                ws,
                encCipher,
                keySpec,
                nonces,
                JSONObject().apply { put("type", "batch_end") }
            )
            val endReply = readEncryptedJson(ws, decCipher, keySpec)
            val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
            val avgMBs = (batchBytesSent / (1024.0 * 1024.0)) / elapsedDouble
            val count = endReply.optInt("files_received", totalFiles)
            val label = if (count == 1) {
                "1 file sent successfully"
            } else {
                "$count files sent successfully"
            }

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
                    batchBytesSent = batchBytesSent,
                    batchTotalBytes = maxOf(totalBatchBytes, batchBytesSent),
                    speedMBps = avgMBs,
                    speedMbps = avgMBs * 8.0,
                    elapsedSec = elapsedDouble.toInt(),
                    percent = 100,
                    mode = GLOBAL_MODE_LABEL,
                    message = label
                )
            )
        } catch (e: Exception) {
            val status = if (isCancelled) "cancelled" else "error"
            val msg = if (isCancelled) {
                "File transfer cancelled"
            } else {
                e.message ?: "Global Cloud transfer failed"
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
                    mode = GLOBAL_MODE_LABEL,
                    message = msg
                )
            )
        } finally {
            activeWs = null
            try {
                ws?.close()
            } catch (_: Exception) {
            }
        }
    }

    // =====================================================
    // 2. LAPTOP -> PHONE (Global Cloud WSS)
    // =====================================================
    fun receiveFiles(
        context: Context,
        config: TransferTargetConfig,
        keyBytes: ByteArray,
        batchId: String,
        onProgress: (TransferProgressEvent) -> Unit
    ) {
        isCancelled = false
        var ws: SimpleWebSocketClient? = null
        var currentTarget: TurboTransferEngine.IncomingFileTarget? = null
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
                    mode = GLOBAL_MODE_LABEL,
                    message = "Receiving via Global Cloud..."
                )
            )

            val transferUrl = buildTransferUrl(config.globalWsUrl)
            ws = SimpleWebSocketClient.connect(transferUrl)
            activeWs = ws

            val keySpec = SecretKeySpec(keyBytes, "AES")
            val encCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val decCipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonces = TurboTransferEngine.NonceGenerator()

            val hello = JSONObject().apply {
                put("type", "ws_hello")
                put("device_id", config.deviceId)
            }.toString()
            ws.sendText(hello)

            sendEncryptedJson(
                ws,
                encCipher,
                keySpec,
                nonces,
                JSONObject().apply {
                    put("type", "batch_pull")
                    put("batch_id", batchId)
                }
            )

            val pullMeta = readEncryptedJson(ws, decCipher, keySpec)
            if (!pullMeta.optBoolean("ok", false)) {
                throw IOException(pullMeta.optString("message", "Laptop transfer not available"))
            }

            totalFiles = maxOf(1, pullMeta.optInt("total_files", 1))
            totalBatchBytes = maxOf(0L, pullMeta.optLong("total_bytes", 0L))

            startNano = System.nanoTime()
            var batchBytesReceived = 0L
            var filesReceived = 0
            var lastEmitMs = 0L
            var lastFileName = ""
            var lastFileSize = 0L

            for (fileIndex in 1..totalFiles) {
                if (isCancelled) throw IOException("Cancelled")

                val fileMeta = readEncryptedJson(ws, decCipher, keySpec)
                if (fileMeta.optString("type") != "file_start") {
                    throw IOException("Expected file_start from laptop")
                }

                val fileName = fileMeta.optString("name", "file_$fileIndex")
                val fileSize = maxOf(0L, fileMeta.optLong("size", 0L))
                lastFileName = fileName
                lastFileSize = fileSize

                val target = TurboTransferEngine.openIncomingFileTarget(
                    context,
                    fileName,
                    preferRandomAccess = false,
                    batchId = batchId
                )
                currentTarget = target
                val outStream = target.outputStream
                    ?: throw IOException("Output stream unavailable")

                var fileBytesReceived = 0L
                while (true) {
                    if (isCancelled) throw IOException("Cancelled")
                    val frame = ws.readMessage()
                    val plain = decryptWsFrame(decCipher, keySpec, frame)
                    if (plain.isEmpty()) break

                    outStream.write(plain)
                    fileBytesReceived += plain.size
                    batchBytesReceived += plain.size

                    val nowMs = System.currentTimeMillis()
                    if (nowMs - lastEmitMs >= 150L) {
                        lastEmitMs = nowMs
                        val elapsedSec = maxOf(
                            0.001,
                            (System.nanoTime() - startNano) / 1_000_000_000.0
                        )
                        val speedMBs = (batchBytesReceived / (1024.0 * 1024.0)) / elapsedSec
                        val denom = maxOf(totalBatchBytes, batchBytesReceived)
                        val pct = if (denom > 0L) {
                            ((batchBytesReceived * 100L) / denom).toInt().coerceIn(0, 99)
                        } else {
                            0
                        }
                        onProgress(
                            TransferProgressEvent(
                                active = true,
                                direction = "receive",
                                batchId = batchId,
                                status = "receiving",
                                fileName = fileName,
                                currentIndex = fileIndex,
                                totalFiles = totalFiles,
                                fileBytesSent = fileBytesReceived,
                                fileTotalBytes = maxOf(fileSize, fileBytesReceived),
                                batchBytesSent = batchBytesReceived,
                                batchTotalBytes = denom,
                                speedMBps = speedMBs,
                                speedMbps = speedMBs * 8.0,
                                elapsedSec = elapsedSec.toInt(),
                                percent = pct,
                                mode = GLOBAL_MODE_LABEL,
                                message = "Receiving $fileName"
                            )
                        )
                    }
                }

                TurboTransferEngine.finalizeIncomingFile(context, target)
                currentTarget = null
                filesReceived++

                sendEncryptedJson(
                    ws,
                    encCipher,
                    keySpec,
                    nonces,
                    JSONObject().apply {
                        put("ok", true)
                        put("index", fileIndex)
                        put("bytes", fileBytesReceived)
                    }
                )
            }

            val endMsg = readEncryptedJson(ws, decCipher, keySpec)
            if (endMsg.optString("type") == "batch_end") {
                sendEncryptedJson(
                    ws,
                    encCipher,
                    keySpec,
                    nonces,
                    JSONObject().apply {
                        put("ok", true)
                        put("files_received", filesReceived)
                    }
                )
            }

            val elapsedDouble = maxOf(0.001, (System.nanoTime() - startNano) / 1_000_000_000.0)
            val avgMBs = (batchBytesReceived / (1024.0 * 1024.0)) / elapsedDouble
            val label = if (filesReceived == 1) {
                "1 file received in Downloads/All Connect"
            } else {
                "$filesReceived files received in Downloads/All Connect"
            }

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
                    batchBytesSent = batchBytesReceived,
                    batchTotalBytes = maxOf(totalBatchBytes, batchBytesReceived),
                    speedMBps = avgMBs,
                    speedMbps = avgMBs * 8.0,
                    elapsedSec = elapsedDouble.toInt(),
                    percent = 100,
                    mode = GLOBAL_MODE_LABEL,
                    message = label
                )
            )
        } catch (e: Exception) {
            TurboTransferEngine.abortIncomingFile(context, currentTarget)
            currentTarget = null
            val status = if (isCancelled) "cancelled" else "error"
            val msg = if (isCancelled) {
                "File receive cancelled"
            } else {
                e.message ?: "Global Cloud receive failed"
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
                    mode = GLOBAL_MODE_LABEL,
                    message = msg
                )
            )
        } finally {
            activeWs = null
            try {
                ws?.close()
            } catch (_: Exception) {
            }
        }
    }
}
