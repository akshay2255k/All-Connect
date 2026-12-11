package com.appu.allconnect.mobile_app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.provider.Telephony
import android.telephony.SmsManager
import androidx.core.content.ContextCompat

object PhoneSmsHelper {

    private fun hasReadSms(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

    private fun hasSendSms(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED

    private fun hasContacts(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun resolveContactName(
        context: Context,
        address: String,
        cache: MutableMap<String, String>
    ): String {
        val clean = address.trim()
        if (clean.isEmpty()) return clean
        cache[clean]?.let { return it }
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
                    val name = cursor.getString(0)?.trim()
                    if (!name.isNullOrEmpty()) {
                        resolved = name
                    }
                }
            }
        } catch (_: Exception) {
        }
        cache[clean] = resolved
        return resolved
    }

    @SuppressLint("MissingPermission")
    fun getSmsThreads(context: Context, query: String = ""): Map<String, Any> {
        if (!hasReadSms(context)) {
            return mapOf(
                "ok" to false,
                "permission_missing" to true,
                "message" to "Grant SMS permission on phone to view messages",
                "threads" to emptyList<Any>()
            )
        }

        val nameCache = HashMap<String, String>()
        val threads = LinkedHashMap<String, MutableMap<String, Any>>()
        val qLower = query.trim().lowercase()

        try {
            val projection = arrayOf(
                Telephony.Sms.THREAD_ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.READ
            )
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                projection,
                null,
                null,
                "${Telephony.Sms.DATE} DESC"
            )?.use { c ->
                val threadIdx = c.getColumnIndex(Telephony.Sms.THREAD_ID)
                val addrIdx = c.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIdx = c.getColumnIndex(Telephony.Sms.BODY)
                val dateIdx = c.getColumnIndex(Telephony.Sms.DATE)
                val readIdx = c.getColumnIndex(Telephony.Sms.READ)

                var scanned = 0
                while (c.moveToNext() && scanned < 700 && threads.size < 100) {
                    scanned++
                    val tid = if (threadIdx >= 0) c.getLong(threadIdx).toString() else ""
                    val addr = if (addrIdx >= 0) (c.getString(addrIdx) ?: "").trim() else ""
                    if (addr.isEmpty() && tid.isEmpty()) continue
                    val key = if (tid.isNotEmpty() && tid != "0") tid else addr

                    val body = if (bodyIdx >= 0) (c.getString(bodyIdx) ?: "").trim() else ""
                    val ts = if (dateIdx >= 0) c.getLong(dateIdx) else 0L
                    val isRead = if (readIdx >= 0) c.getInt(readIdx) == 1 else true

                    val existing = threads[key]
                    if (existing == null) {
                        val displayName = resolveContactName(context, addr.ifEmpty { key }, nameCache)
                        threads[key] = mutableMapOf(
                            "thread_id" to key,
                            "address" to addr.ifEmpty { displayName },
                            "name" to displayName,
                            "snippet" to body,
                            "ts" to ts,
                            "unread" to if (isRead) 0 else 1,
                            "count" to 1
                        )
                    } else {
                        existing["count"] = (existing["count"] as Int) + 1
                        if (!isRead) {
                            existing["unread"] = (existing["unread"] as Int) + 1
                        }
                    }
                }
            }
        } catch (e: Exception) {
            return mapOf(
                "ok" to false,
                "message" to "SMS read error: ${e.message}",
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
        }.take(80)

        return mapOf(
            "ok" to true,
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

            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                projection,
                sel,
                selArgs,
                "${Telephony.Sms.DATE} DESC"
            )?.use { c ->
                val idIdx = c.getColumnIndex(Telephony.Sms._ID)
                val tidIdx = c.getColumnIndex(Telephony.Sms.THREAD_ID)
                val addrIdx = c.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIdx = c.getColumnIndex(Telephony.Sms.BODY)
                val dateIdx = c.getColumnIndex(Telephony.Sms.DATE)
                val typeIdx = c.getColumnIndex(Telephony.Sms.TYPE)

                while (c.moveToNext() && msgs.size < 80) {
                    val id = if (idIdx >= 0) c.getLong(idIdx).toString() else ""
                    val tid = if (tidIdx >= 0) c.getLong(tidIdx).toString() else tidClean
                    val addr = if (addrIdx >= 0) (c.getString(addrIdx) ?: "") else addrClean
                    val body = if (bodyIdx >= 0) (c.getString(bodyIdx) ?: "") else ""
                    val ts = if (dateIdx >= 0) c.getLong(dateIdx) else 0L
                    val tInt = if (typeIdx >= 0) c.getInt(typeIdx) else Telephony.Sms.MESSAGE_TYPE_INBOX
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
        } catch (e: Exception) {
            return mapOf(
                "ok" to false,
                "message" to "SMS messages error: ${e.message}",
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
            return mapOf("ok" to false, "message" to "Grant Send SMS permission on phone")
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
