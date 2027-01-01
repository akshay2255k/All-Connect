package com.appu.allconnect.mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.provider.Telephony
import android.telephony.SmsManager
import android.util.Base64
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import java.io.ByteArrayOutputStream
import java.io.File

object PhoneSmsHelper {

    private const val MAX_THREADS = 60
    private const val MAX_RECENT_MESSAGES = 300
    private const val MAX_SNIPPET_CHARS = 180
    private const val MAX_BODY_CHARS = 2000

    private fun hasReadSms(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

    private fun hasSendSms(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED

    private fun hasContacts(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun optString(c: Cursor, idx: Int): String {
        if (idx < 0 || c.isNull(idx)) return ""
        return try {
            c.getString(idx) ?: ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun optLong(c: Cursor, idx: Int): Long {
        if (idx < 0 || c.isNull(idx)) return 0L
        return try {
            c.getLong(idx)
        } catch (_: Exception) {
            try {
                c.getString(idx)?.toLongOrNull() ?: 0L
            } catch (_: Exception) {
                0L
            }
        }
    }

    private fun optInt(c: Cursor, idx: Int, defaultVal: Int = 0): Int {
        if (idx < 0 || c.isNull(idx)) return defaultVal
        return try {
            c.getInt(idx)
        } catch (_: Exception) {
            try {
                c.getString(idx)?.toIntOrNull() ?: defaultVal
            } catch (_: Exception) {
                defaultVal
            }
        }
    }

    private fun normalizePhoneKey(raw: String): String {
        val digits = raw.filter { it.isDigit() }
        return if (digits.length >= 9) digits.takeLast(9) else digits.ifEmpty { raw.trim().lowercase() }
    }

    private fun buildContactsMap(context: Context): HashMap<String, String> {
        val map = HashMap<String, String>()
        if (!hasContacts(context)) return map
        try {
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
                ),
                null,
                null,
                null
            )?.use { c ->
                val nameIdx = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                val numIdx = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                while (c.moveToNext()) {
                    val name = optString(c, nameIdx).trim()
                    val num = optString(c, numIdx).trim()
                    if (name.isEmpty() || num.isEmpty()) continue
                    map.putIfAbsent(num, name)
                    val norm = normalizePhoneKey(num)
                    if (norm.isNotEmpty()) {
                        map.putIfAbsent(norm, name)
                    }
                }
            }
        } catch (_: Exception) {
        }
        return map
    }

    private fun resolveContactName(
        context: Context,
        address: String,
        cache: MutableMap<String, String>
    ): String {
        val clean = address.trim()
        if (clean.isEmpty()) return clean
        cache[clean]?.let { return it }
        val norm = normalizePhoneKey(clean)
        if (norm.isNotEmpty()) {
            cache[norm]?.let {
                cache[clean] = it
                return it
            }
        }
        if (!hasContacts(context)) {
            cache[clean] = clean
            return clean
        }
        var resolved = clean
        try {
            val lookupUri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(clean)
            )
            context.contentResolver.query(
                lookupUri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val name = optString(cursor, 0).trim()
                    if (name.isNotEmpty()) {
                        resolved = name
                    }
                }
            }
        } catch (_: Exception) {
        }
        cache[clean] = resolved
        return resolved
    }

    private fun querySmsCursorSafe(
        context: Context,
        projection: Array<String>,
        selection: String?,
        selectionArgs: Array<String>?,
        sortOrder: String
    ): Cursor? {
        return try {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                sortOrder
            )
        } catch (_: IllegalArgumentException) {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                null,
                selection,
                selectionArgs,
                sortOrder
            )
        }
    }

    @SuppressLint("MissingPermission")
    fun getSmsThreads(context: Context, query: String = ""): Map<String, Any> {
        if (!hasReadSms(context)) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "can_send" to hasSendSms(context),
                "message" to "Grant SMS permission on phone to view messages",
                "threads" to emptyList<Any>()
            )
        }

        val nameCache = buildContactsMap(context)
        val threads = LinkedHashMap<String, MutableMap<String, Any>>()
        val qLower = query.trim().lowercase()

        try {
            val projection = arrayOf(
                Telephony.Sms.THREAD_ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.READ,
                Telephony.Sms.TYPE
            )
            val cursor = querySmsCursorSafe(
                context,
                projection,
                null,
                null,
                "${Telephony.Sms.DATE} DESC"
            )
            if (cursor == null) {
                return mapOf(
                    "ok" to false,
                    "permission_missing" to true,
                    "oem_blocked" to true,
                    "can_send" to hasSendSms(context),
                    "message" to "SMS inbox blocked by phone privacy settings. Allow Read SMS for All Connect on your phone.",
                    "threads" to emptyList<Any>()
                )
            }
            cursor.use { c ->
                val threadIdx = c.getColumnIndex(Telephony.Sms.THREAD_ID)
                val addrIdx = c.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIdx = c.getColumnIndex(Telephony.Sms.BODY)
                val dateIdx = c.getColumnIndex(Telephony.Sms.DATE)
                val readIdx = c.getColumnIndex(Telephony.Sms.READ)

                var scanned = 0
                while (c.moveToNext() && scanned < MAX_RECENT_MESSAGES && threads.size < MAX_THREADS) {
                    scanned++
                    val tidRaw = optLong(c, threadIdx)
                    val tid = if (tidRaw > 0L) tidRaw.toString() else ""
                    val addr = optString(c, addrIdx).trim()
                    if (addr.isEmpty() && tid.isEmpty()) continue
                    val key = if (tid.isNotEmpty()) tid else addr

                    val rawBody = optString(c, bodyIdx).trim()
                    val snippet = if (rawBody.length > MAX_SNIPPET_CHARS) {
                        rawBody.substring(0, MAX_SNIPPET_CHARS) + "..."
                    } else {
                        rawBody
                    }
                    val ts = optLong(c, dateIdx)
                    val isRead = optInt(c, readIdx, 1) == 1

                    val existing = threads[key]
                    if (existing == null) {
                        val displayName = if (addr.isNotEmpty()) {
                            resolveContactName(context, addr, nameCache)
                        } else {
                            "Thread #$key"
                        }
                        threads[key] = mutableMapOf(
                            "thread_id" to key,
                            "address" to addr.ifEmpty { displayName },
                            "name" to displayName,
                            "snippet" to snippet,
                            "ts" to ts,
                            "unread" to if (isRead) 0 else 1,
                            "count" to 1
                        )
                    } else {
                        if ((existing["address"] as? String).isNullOrEmpty() && addr.isNotEmpty()) {
                            val displayName = resolveContactName(context, addr, nameCache)
                            existing["address"] = addr
                            existing["name"] = displayName
                        }
                        existing["count"] = (existing["count"] as Int) + 1
                        if (!isRead) {
                            existing["unread"] = (existing["unread"] as Int) + 1
                        }
                    }
                }
            }
        } catch (se: SecurityException) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "oem_blocked" to true,
                "can_send" to hasSendSms(context),
                "message" to "SMS permission blocked by phone privacy settings (${se.message ?: "SecurityException"})",
                "threads" to emptyList<Any>()
            )
        } catch (e: Exception) {
            return mapOf(
                "ok" to false,
                "can_send" to hasSendSms(context),
                "message" to "SMS read error: ${e.message ?: "unknown"}",
                "threads" to emptyList<Any>()
            )
        }

        // Merge recent MMS / Group MMS threads
        try {
            context.contentResolver.query(
                Uri.parse("content://mms"),
                arrayOf("_id", "thread_id", "date", "read", "msg_box"),
                null,
                null,
                "date DESC"
            )?.use { mc ->
                val idIdx = mc.getColumnIndex("_id")
                val tidIdx = mc.getColumnIndex("thread_id")
                val dateIdx = mc.getColumnIndex("date")
                val readIdx = mc.getColumnIndex("read")
                var mmsScanned = 0
                while (mc.moveToNext() && mmsScanned < 40) {
                    mmsScanned++
                    val mmsId = optLong(mc, idIdx)
                    val tidRaw = optLong(mc, tidIdx)
                    if (mmsId <= 0L || tidRaw <= 0L) continue
                    val key = tidRaw.toString()
                    val tsMs = optLong(mc, dateIdx).let { if (it in 1L..9_999_999_999L) it * 1000L else it }
                    val isRead = optInt(mc, readIdx, 1) == 1
                    val parts = readMmsParts(context, mmsId, includeMediaBytes = false)
                    val participants = readMmsParticipants(context, mmsId, nameCache)
                    val isGroup = participants.size > 1
                    val titleName = when {
                        participants.isEmpty() -> "MMS Thread #$key"
                        participants.size == 1 -> participants[0].second
                        else -> participants.take(3).joinToString(", ") { it.second } +
                            if (participants.size > 3) " +${participants.size - 3}" else ""
                    }
                    val addrJoined = participants.joinToString(",") { it.first }
                    val snippetText = parts.text.ifEmpty {
                        if (parts.hasImage) "Photo" else "MMS message"
                    }.let { if (it.length > MAX_SNIPPET_CHARS) it.substring(0, MAX_SNIPPET_CHARS) + "..." else it }

                    val existing = threads[key]
                    if (existing == null) {
                        threads[key] = mutableMapOf(
                            "thread_id" to key,
                            "address" to addrJoined.ifEmpty { titleName },
                            "name" to titleName,
                            "snippet" to snippetText,
                            "ts" to tsMs,
                            "unread" to if (isRead) 0 else 1,
                            "count" to 1,
                            "is_mms" to true,
                            "is_group" to isGroup
                        )
                    } else {
                        existing["is_mms"] = true
                        if (isGroup) {
                            existing["is_group"] = true
                            existing["name"] = titleName
                            if (addrJoined.isNotEmpty()) existing["address"] = addrJoined
                        }
                        val prevTs = (existing["ts"] as? Number)?.toLong() ?: 0L
                        if (tsMs > prevTs) {
                            existing["ts"] = tsMs
                            existing["snippet"] = snippetText
                        }
                        existing["count"] = (existing["count"] as Int) + 1
                        if (!isRead) existing["unread"] = (existing["unread"] as Int) + 1
                    }
                }
            }
        } catch (_: Exception) {
        }

        val list = threads.values.sortedByDescending {
            (it["ts"] as? Number)?.toLong() ?: 0L
        }.filter { item ->
            if (qLower.isEmpty()) {
                true
            } else {
                val n = (item["name"] as String).lowercase()
                val a = (item["address"] as String).lowercase()
                val s = (item["snippet"] as String).lowercase()
                n.contains(qLower) || a.contains(qLower) || s.contains(qLower)
            }
        }.take(MAX_THREADS)

        return mapOf(
            "ok" to true,
            "can_send" to hasSendSms(context),
            "threads" to list
        )
    }

    @SuppressLint("MissingPermission")
    fun getSmsMessages(
        context: Context,
        threadId: String = "",
        address: String = ""
    ): Map<String, Any> {
        if (!hasReadSms(context)) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "message" to "Grant SMS permission on phone",
                "messages" to emptyList<Any>()
            )
        }

        val msgs = mutableListOf<Map<String, Any>>()
        try {
            val projection = arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.THREAD_ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.TYPE
            )
            val tidClean = threadId.trim()
            val addrClean = address.trim()
            val (sel, selArgs) = when {
                tidClean.isNotEmpty() && tidClean.all { it.isDigit() } ->
                    Pair("${Telephony.Sms.THREAD_ID} = ?", arrayOf(tidClean))
                addrClean.isNotEmpty() ->
                    Pair("${Telephony.Sms.ADDRESS} = ?", arrayOf(addrClean))
                else -> Pair(null, null)
            }

            val cursor = querySmsCursorSafe(
                context,
                projection,
                sel,
                selArgs,
                "${Telephony.Sms.DATE} DESC"
            )
            if (cursor == null) {
                return mapOf(
                    "ok" to false,
                    "permission_missing" to true,
                    "oem_blocked" to true,
                    "message" to "SMS messages blocked by phone privacy settings",
                    "messages" to emptyList<Any>()
                )
            }
            cursor.use { c ->
                val idIdx = c.getColumnIndex(Telephony.Sms._ID)
                val tidIdx = c.getColumnIndex(Telephony.Sms.THREAD_ID)
                val addrIdx = c.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIdx = c.getColumnIndex(Telephony.Sms.BODY)
                val dateIdx = c.getColumnIndex(Telephony.Sms.DATE)
                val typeIdx = c.getColumnIndex(Telephony.Sms.TYPE)

                while (c.moveToNext() && msgs.size < MAX_RECENT_MESSAGES) {
                    val id = optLong(c, idIdx).let { if (it > 0L) it.toString() else "" }
                    val tid = optLong(c, tidIdx).let { if (it > 0L) it.toString() else tidClean }
                    val addr = optString(c, addrIdx).ifEmpty { addrClean }
                    val rawBody = optString(c, bodyIdx)
                    val body = if (rawBody.length > MAX_BODY_CHARS) {
                        rawBody.substring(0, MAX_BODY_CHARS) + "..."
                    } else {
                        rawBody
                    }
                    val ts = optLong(c, dateIdx)
                    val tInt = optInt(c, typeIdx, Telephony.Sms.MESSAGE_TYPE_INBOX)
                    val dir = if (tInt == Telephony.Sms.MESSAGE_TYPE_INBOX) "inbox" else "sent"
                    msgs.add(
                        mapOf(
                            "id" to id,
                            "thread_id" to tid,
                            "address" to addr,
                            "body" to body,
                            "ts" to ts,
                            "dir" to dir
                        )
                    )
                }
            }
        } catch (se: SecurityException) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "oem_blocked" to true,
                "message" to "SMS permission blocked by phone privacy settings (${se.message ?: "SecurityException"})",
                "messages" to emptyList<Any>()
            )
        } catch (e: Exception) {
            return mapOf(
                "ok" to false,
                "message" to "SMS messages error: ${e.message ?: "unknown"}",
                "messages" to emptyList<Any>()
            )
        }

        // Merge MMS messages for this thread
        try {
            val tidClean = threadId.trim()
            if (tidClean.isNotEmpty() && tidClean.all { it.isDigit() }) {
                context.contentResolver.query(
                    Uri.parse("content://mms"),
                    arrayOf("_id", "thread_id", "date", "msg_box"),
                    "thread_id = ?",
                    arrayOf(tidClean),
                    "date DESC"
                )?.use { mc ->
                    val idIdx = mc.getColumnIndex("_id")
                    val dateIdx = mc.getColumnIndex("date")
                    val boxIdx = mc.getColumnIndex("msg_box")
                    val nameCache = buildContactsMap(context)
                    var count = 0
                    while (mc.moveToNext() && count < 30) {
                        count++
                        val mmsId = optLong(mc, idIdx)
                        if (mmsId <= 0L) continue
                        val tsMs = optLong(mc, dateIdx).let { if (it in 1L..9_999_999_999L) it * 1000L else it }
                        val msgBox = optInt(mc, boxIdx, 1)
                        val dir = if (msgBox == 1) "inbox" else "sent"
                        val parts = readMmsParts(context, mmsId, includeMediaBytes = true)
                        val sender = if (dir == "inbox") {
                            readMmsSenderName(context, mmsId, nameCache)
                        } else {
                            ""
                        }
                        if (parts.text.isEmpty() && parts.mediaB64.isEmpty()) continue
                        val msgMap = mutableMapOf<String, Any>(
                            "id" to "mms-$mmsId",
                            "thread_id" to tidClean,
                            "address" to address,
                            "body" to parts.text,
                            "ts" to tsMs,
                            "dir" to dir,
                            "is_mms" to true
                        )
                        if (sender.isNotEmpty()) msgMap["sender_name"] = sender
                        if (parts.mediaB64.isNotEmpty()) {
                            msgMap["media_b64"] = parts.mediaB64
                            msgMap["media_mime"] = parts.mediaMime
                        }
                        msgs.add(msgMap)
                    }
                }
            }
        } catch (_: Exception) {
        }

        msgs.sortBy { (it["ts"] as? Number)?.toLong() ?: 0L }
        return mapOf(
            "ok" to true,
            "thread_id" to threadId,
            "address" to address,
            "messages" to msgs
        )
    }

    private data class MmsPartsData(
        val text: String,
        val hasImage: Boolean,
        val mediaB64: String,
        val mediaMime: String
    )

    private fun readMmsParticipants(
        context: Context,
        mmsId: Long,
        nameCache: MutableMap<String, String>
    ): List<Pair<String, String>> {
        val out = ArrayList<Pair<String, String>>()
        val seen = HashSet<String>()
        try {
            context.contentResolver.query(
                Uri.parse("content://mms/$mmsId/addr"),
                arrayOf("address", "type"),
                null,
                null,
                null
            )?.use { c ->
                val addrIdx = c.getColumnIndex("address")
                val typeIdx = c.getColumnIndex("type")
                while (c.moveToNext()) {
                    // Exclude self-address duplicates (type 137 = FROM) when collecting remote participants
                    val addrType = if (typeIdx >= 0) c.getInt(typeIdx) else 0
                    if (addrType == 137) continue
                    val raw = optString(c, addrIdx).trim()
                    if (raw.isEmpty() || raw.equals("insert-address-token", ignoreCase = true)) continue
                    val norm = normalizePhoneKey(raw)
                    if (!seen.add(norm)) continue
                    val disp = resolveContactName(context, raw, nameCache)
                    out.add(Pair(raw, disp))
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun readMmsSenderName(
        context: Context,
        mmsId: Long,
        nameCache: MutableMap<String, String>
    ): String {
        try {
            context.contentResolver.query(
                Uri.parse("content://mms/$mmsId/addr"),
                arrayOf("address", "type"),
                "type = 137",
                null,
                null
            )?.use { c ->
                val addrIdx = c.getColumnIndex("address")
                if (c.moveToFirst()) {
                    val raw = optString(c, addrIdx).trim()
                    if (raw.isNotEmpty() && !raw.equals("insert-address-token", ignoreCase = true)) {
                        return resolveContactName(context, raw, nameCache)
                    }
                }
            }
        } catch (_: Exception) {
        }
        return ""
    }

    private fun readMmsParts(
        context: Context,
        mmsId: Long,
        includeMediaBytes: Boolean
    ): MmsPartsData {
        var text = ""
        var hasImage = false
        var mediaB64 = ""
        var mediaMime = ""
        try {
            context.contentResolver.query(
                Uri.parse("content://mms/$mmsId/part"),
                arrayOf("_id", "ct", "text", "_data"),
                null,
                null,
                null
            )?.use { c ->
                val idIdx = c.getColumnIndex("_id")
                val ctIdx = c.getColumnIndex("ct")
                val textIdx = c.getColumnIndex("text")
                while (c.moveToNext()) {
                    val partId = optLong(c, idIdx)
                    val ct = optString(c, ctIdx).trim().lowercase()
                    if (ct == "text/plain") {
                        val t = optString(c, textIdx).trim()
                        if (t.isNotEmpty()) {
                            text = if (text.isEmpty()) t else "$text\n$t"
                        }
                    } else if (ct.startsWith("image/")) {
                        hasImage = true
                        if (includeMediaBytes && mediaB64.isEmpty() && partId > 0L) {
                            try {
                                context.contentResolver.openInputStream(
                                    Uri.parse("content://mms/part/$partId")
                                )?.use { stream ->
                                    val maxRawBytes = 4 * 1024 * 1024
                                    val rawOut = ByteArrayOutputStream()
                                    val buf = ByteArray(16 * 1024)
                                    var totalRead = 0
                                    var overflow = false
                                    while (true) {
                                        val n = stream.read(buf)
                                        if (n <= 0) break
                                        totalRead += n
                                        if (totalRead > maxRawBytes) {
                                            overflow = true
                                            break
                                        }
                                        rawOut.write(buf, 0, n)
                                    }
                                    if (!overflow && totalRead > 0) {
                                        val raw = rawOut.toByteArray()
                                        if (ct == "image/gif" && raw.size <= 256 * 1024) {
                                            mediaB64 = Base64.encodeToString(raw, Base64.NO_WRAP)
                                            mediaMime = "image/gif"
                                        } else {
                                            val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size)
                                            if (bmp != null) {
                                                val maxDim = 480
                                                val scale = (maxDim.toFloat() / maxOf(bmp.width, bmp.height).coerceAtLeast(1)).coerceAtMost(1.0f)
                                                val tw = (bmp.width * scale).toInt().coerceAtLeast(1)
                                                val th = (bmp.height * scale).toInt().coerceAtLeast(1)
                                                val scaled = if (scale < 0.99f) Bitmap.createScaledBitmap(bmp, tw, th, true) else bmp
                                                val out = ByteArrayOutputStream()
                                                scaled.compress(Bitmap.CompressFormat.JPEG, 78, out)
                                                if (scaled !== bmp) scaled.recycle()
                                                bmp.recycle()
                                                val jpg = out.toByteArray()
                                                if (jpg.size <= 160 * 1024) {
                                                    mediaB64 = Base64.encodeToString(jpg, Base64.NO_WRAP)
                                                    mediaMime = "image/jpeg"
                                                }
                                            }
                                        }
                                    }
                                }
                            } catch (_: Exception) {
                            }
                        }
                    }
                }
            }
        } catch (_: Exception) {
        }
        return MmsPartsData(text = text, hasImage = hasImage, mediaB64 = mediaB64, mediaMime = mediaMime)
    }

    @SuppressLint("MissingPermission")
    fun sendMms(
        context: Context,
        address: String,
        body: String,
        imageB64: String = "",
        imageMime: String = "image/jpeg"
    ): Map<String, Any> {
        val recipients = address.split(",", ";")
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        val cleanBody = body.trim()
        val cleanImg = imageB64.trim()
        if (recipients.isEmpty() || (cleanBody.isEmpty() && cleanImg.isEmpty())) {
            return mapOf("ok" to false, "message" to "Recipient and message or image required")
        }
        if (!hasSendSms(context)) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "message" to "Grant Send SMS permission on phone"
            )
        }
        if (cleanImg.isEmpty() && recipients.size == 1) {
            return sendSms(context, recipients[0], cleanBody)
        }

        return try {
            val smsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            } ?: return mapOf("ok" to false, "message" to "SMS/MMS service unavailable")

            val pduBytes = buildMinimalMmsPdu(
                recipients = recipients,
                textBody = cleanBody,
                imageBytes = if (cleanImg.isNotEmpty()) Base64.decode(cleanImg, Base64.DEFAULT) else null,
                imageMime = imageMime.ifBlank { "image/jpeg" }
            )
            val mmsDir = File(context.cacheDir, "mms_pdu").apply { mkdirs() }
            val cutoff = System.currentTimeMillis() - 3600_000L
            mmsDir.listFiles()?.forEach { f ->
                if (f.isFile && f.name.startsWith("out_mms_") && f.lastModified() < cutoff) {
                    try { f.delete() } catch (_: Exception) {}
                }
            }
            val pduFile = File(mmsDir, "out_mms_${System.currentTimeMillis()}.pdu")
            pduFile.writeBytes(pduBytes)
            val contentUri = FileProvider.getUriForFile(
                context,
                "${context.packageName}.fileprovider",
                pduFile
            )
            try {
                context.grantUriPermission(
                    "com.android.mms.service",
                    contentUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: Exception) {}
            smsManager.sendMultimediaMessage(context, contentUri, null, null, null)
            mapOf(
                "ok" to true,
                "message" to "MMS queued to ${recipients.joinToString(", ")}",
                "address" to recipients.joinToString(","),
                "body" to cleanBody,
                "ts" to System.currentTimeMillis()
            )
        } catch (e: Exception) {
            if (cleanImg.isEmpty() && recipients.isNotEmpty()) {
                var allOk = true
                for (r in recipients) {
                    val res = sendSms(context, r, cleanBody)
                    if (res["ok"] != true) allOk = false
                }
                if (allOk) {
                    return mapOf(
                        "ok" to true,
                        "message" to "Group SMS sent to ${recipients.size} recipients",
                        "ts" to System.currentTimeMillis()
                    )
                }
            }
            mapOf("ok" to false, "message" to "Failed to send MMS: ${e.message}")
        }
    }

    private fun writeUintvar(out: ByteArrayOutputStream, value: Int) {
        var v = value
        val buf = IntArray(5)
        var i = 0
        buf[i++] = v and 0x7F
        v = v ushr 7
        while (v > 0) {
            buf[i++] = (v and 0x7F) or 0x80
            v = v ushr 7
        }
        for (j in i - 1 downTo 0) {
            out.write(buf[j])
        }
    }

    private fun buildMinimalMmsPdu(
        recipients: List<String>,
        textBody: String,
        imageBytes: ByteArray?,
        imageMime: String
    ): ByteArray {
        val out = ByteArrayOutputStream()
        // X-Mms-Message-Type: m-send-req (128)
        out.write(0x8C); out.write(0x80)
        // X-Mms-Transaction-ID
        out.write(0x98)
        out.write("ac${System.currentTimeMillis()}".toByteArray(Charsets.US_ASCII))
        out.write(0x00)
        // X-Mms-MMS-Version: 1.2 (0x92)
        out.write(0x8D); out.write(0x92)
        // From: insert-address-token (0x81 = 1 byte length, 0x81 = insert-address-token)
        out.write(0x89); out.write(0x01); out.write(0x81)
        // To recipients
        for (r in recipients) {
            out.write(0x97)
            val sanitized = if (r.contains("@")) {
                r.trim()
            } else {
                val trimmed = r.trim()
                val hasPlus = trimmed.startsWith("+")
                val digitsOnly = trimmed.filter { it.isDigit() }
                if (hasPlus) "+$digitsOnly" else digitsOnly
            }
            val formatted = if (sanitized.contains("@")) sanitized else "$sanitized/TYPE=PLMN"
            out.write(formatted.toByteArray(Charsets.UTF_8))
            out.write(0x00)
        }
        // Content-Type: application/vnd.wap.multipart.mixed (0xA3 = 0x23 | 0x80)
        out.write(0x84); out.write(0xA3)

        val parts = ArrayList<Pair<ByteArray, ByteArray>>()
        if (textBody.isNotEmpty()) {
            val hdr = ByteArrayOutputStream()
            // Content-Type: text/plain with charset utf-8
            hdr.write(0x03); hdr.write(0x83); hdr.write(0x81); hdr.write(0xEA)
            parts.add(Pair(hdr.toByteArray(), textBody.toByteArray(Charsets.UTF_8)))
        }
        if (imageBytes != null && imageBytes.isNotEmpty()) {
            val hdr = ByteArrayOutputStream()
            val mimeBytes = imageMime.toByteArray(Charsets.US_ASCII)
            hdr.write(mimeBytes)
            hdr.write(0x00)
            parts.add(Pair(hdr.toByteArray(), imageBytes))
        }

        writeUintvar(out, parts.size)
        for ((hdr, data) in parts) {
            writeUintvar(out, hdr.size)
            writeUintvar(out, data.size)
            out.write(hdr)
            out.write(data)
        }
        return out.toByteArray()
    }

    @SuppressLint("MissingPermission")
    fun sendSms(context: Context, address: String, body: String): Map<String, Any> {
        val cleanAddr = address.trim()
        val cleanBody = body.trim()
        if (cleanAddr.isEmpty() || cleanBody.isEmpty()) {
            return mapOf("ok" to false, "message" to "Phone number and message cannot be empty")
        }
        if (!hasSendSms(context)) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "message" to "Grant Send SMS permission on phone"
            )
        }

        return try {
            val smsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            }
            if (smsManager == null) {
                return mapOf("ok" to false, "message" to "SMS service unavailable")
            }

            val parts = smsManager.divideMessage(cleanBody)
            if (parts.size > 1) {
                smsManager.sendMultipartTextMessage(cleanAddr, null, parts, null, null)
            } else {
                smsManager.sendTextMessage(cleanAddr, null, cleanBody, null, null)
            }
            mapOf(
                "ok" to true,
                "message" to "SMS sent to $cleanAddr",
                "address" to cleanAddr,
                "body" to cleanBody,
                "ts" to System.currentTimeMillis()
            )
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Failed to send SMS: ${e.message}")
        }
    }
}
