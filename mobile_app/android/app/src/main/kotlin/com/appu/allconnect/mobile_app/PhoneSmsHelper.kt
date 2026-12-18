package com.appu.allconnect.mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.provider.Telephony
import android.telephony.SmsManager
import androidx.core.content.ContextCompat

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

        val list = threads.values.filter { item ->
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

        msgs.reverse()
        return mapOf(
            "ok" to true,
            "thread_id" to threadId,
            "address" to address,
            "messages" to msgs
        )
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
