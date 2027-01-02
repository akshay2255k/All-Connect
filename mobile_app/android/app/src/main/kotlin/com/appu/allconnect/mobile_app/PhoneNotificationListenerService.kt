package com.appu.allconnect.mobile_app

import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.util.regex.Pattern

class PhoneNotificationListenerService : NotificationListenerService() {

    private data class ParsedNotification(
        val pkg: String,
        val title: String,
        val body: String,
        val msgTime: Long
    )

    private data class ReplyActionHolder(
        val actionIntent: PendingIntent,
        val remoteInputs: Array<RemoteInput>,
        val updatedAt: Long
    )

    companion object {
        @Volatile
        var onNotificationPosted: ((Map<String, Any>) -> Unit)? = null

        @Volatile
        var onNotificationRemovedCallback: ((String) -> Unit)? = null

        @Volatile
        var isListenerBound: Boolean = false

        @Volatile
        private var activeInstance: PhoneNotificationListenerService? = null

        fun currentInstance(): PhoneNotificationListenerService? = activeInstance

        private const val MAX_SEEN_HISTORY = 300
        private const val MAX_REPLY_CACHE = 60
        private const val STALE_THRESHOLD_MS = 2 * 60 * 1000L

        private val mainHandler = Handler(Looper.getMainLooper())
        private val dedupLock = Any()

        private val seenExactFingerprints = LinkedHashMap<String, Long>()
        private val seenContentWithoutTime = LinkedHashMap<String, Long>()
        private val activeKeyLastTime = HashMap<String, Long>()
        private val activeKeyLastContent = HashMap<String, String>()
        private val activeKeyLastSentAt = HashMap<String, Long>()
        private val replyActionsCache = LinkedHashMap<String, ReplyActionHolder>()
        private val sentIconPackages = HashSet<String>()

        fun clearSentIconCache() {
            synchronized(dedupLock) {
                sentIconPackages.clear()
            }
        }

        fun cancelNotificationByKey(context: Context, notifKey: String): Boolean {
            if (!AppPowerState.isEnabled(context)) return false
            val cleanKey = notifKey.trim()
            if (cleanKey.isEmpty()) return false
            val inst = activeInstance ?: return false
            return try {
                inst.cancelNotification(cleanKey)
                synchronized(dedupLock) {
                    activeKeyLastTime.remove(cleanKey)
                    activeKeyLastContent.remove(cleanKey)
                    activeKeyLastSentAt.remove(cleanKey)
                    replyActionsCache.remove(cleanKey)
                }
                true
            } catch (_: Exception) {
                false
            }
        }

        private val IGNORED_PACKAGES = setOf(
            "android",
            "com.android.systemui",
            "com.android.providers.downloads"
        )

        private fun handleCallNotificationIfMatch(context: Context, sbn: StatusBarNotification): Boolean {
            val pkg = sbn.packageName?.lowercase() ?: return false
            val notif = sbn.notification ?: return false
            val isCallCat = notif.category == Notification.CATEGORY_CALL
            val isDialerPkg = DIALER_PACKAGES.contains(pkg) || pkg.contains("incallui") || pkg.contains(".dialer")
            if (!isCallCat && !isDialerPkg) return false

            val extras = notif.extras ?: return false
            var callerName = ""
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                try {
                    val person = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        extras.getParcelable(Notification.EXTRA_CALL_PERSON, android.app.Person::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        extras.getParcelable<android.app.Person>(Notification.EXTRA_CALL_PERSON)
                    }
                    callerName = person?.name?.toString()?.trim() ?: ""
                } catch (_: Exception) {
                }
            }
            if (callerName.isEmpty()) {
                callerName = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim() ?: ""
            }
            val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim() ?: ""
            val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim() ?: ""
            val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim() ?: ""
            val combined = "$callerName $text $subText $bigText".trim()
            val combinedLow = combined.lowercase()

            var extractedNumber = ""
            val m = PHONE_NUMBER_REGEX.matcher(combined)
            if (m.find()) {
                extractedNumber = m.group(1)?.trim() ?: ""
            }

            // Ignore generic non-call placeholders
            if (callerName.equals("incoming call", true) || callerName.equals("ongoing call", true)) {
                callerName = ""
            }

            val hasAnswerAction = notif.actions?.any {
                val t = it.title?.toString()?.lowercase() ?: ""
                t.contains("answer") || t.contains("accept")
            } == true
            val dirHint = when {
                combinedLow.contains("dialing") || combinedLow.contains("calling") || combinedLow.contains("outgoing") -> "outgoing"
                combinedLow.contains("incoming") || hasAnswerAction -> "incoming"
                else -> ""
            }
            if (callerName.isNotEmpty() || extractedNumber.isNotEmpty() || dirHint.isNotEmpty()) {
                PhoneCallMonitor.updateCallerIdentityFromNotification(
                    context = context.applicationContext,
                    name = callerName,
                    number = extractedNumber,
                    directionHint = dirHint
                )
            }
            return true
        }

        private val ALLOWED_SMS_PACKAGES = setOf(
            "com.google.android.apps.messaging",
            "com.android.mms",
            "com.android.messaging",
            "com.samsung.android.messaging",
            "com.oplus.mms",
            "com.coloros.mms",
            "com.oneplus.mms",
            "com.realme.mms",
            "com.miui.mms",
            "com.xiaomi.mms",
            "com.sonyericsson.conversations"
        )

        private val DIALER_PACKAGES = setOf(
            "com.google.android.dialer",
            "com.android.incallui",
            "com.android.dialer",
            "com.oplus.dialer",
            "com.coloros.dialer",
            "com.oneplus.dialer",
            "com.realme.dialer",
            "com.samsung.android.incallui",
            "com.samsung.android.dialer",
            "com.miui.dialer",
            "com.android.server.telecom"
        )

        private val PHONE_NUMBER_REGEX = Pattern.compile("(\\+?\\d[\\d\\s\\-()]{5,18}\\d)")

        private val OTP_KEYWORD_PATTERN = Pattern.compile(
            "\\b(otp|one[\\s-]?time[\\s-]?pass(?:word|code)?|verification[\\s-]?code|" +
                "verify|passcode|security[\\s-]?code|login[\\s-]?code|auth[\\s-]?code|" +
                "confirmation[\\s-]?code|secret[\\s-]?code|code|pin)\\b",
            Pattern.CASE_INSENSITIVE
        )

        private val IGNORE_PREFIX_PATTERN = Pattern.compile(
            "(?:rs\\.?|inr|₹|\\$|usd|a/c|acct|account|card\\s*(?:no\\.?|ending)?|xx+)\\s*$",
            Pattern.CASE_INSENSITIVE
        )

        private val STRONG_OTP_PREFIX_PATTERN = Pattern.compile(
            "(?:otp|code|pin|passcode|is|use|enter|:)\\s*$",
            Pattern.CASE_INSENSITIVE
        )

        private val CODE_CANDIDATE_PATTERN = Pattern.compile(
            "(?<![A-Za-z0-9])(?:G-)?(\\d{3}[\\s-]\\d{3}|\\d{4,8})(?![A-Za-z0-9])"
        )

        private fun putCapped(map: LinkedHashMap<String, Long>, key: String, value: Long) {
            map[key] = value
            while (map.size > MAX_SEEN_HISTORY) {
                val oldestKey = map.entries.firstOrNull()?.key ?: break
                map.remove(oldestKey)
            }
        }

        private fun putReplyActionCapped(key: String, holder: ReplyActionHolder) {
            replyActionsCache.remove(key)
            replyActionsCache[key] = holder
            while (replyActionsCache.size > MAX_REPLY_CACHE) {
                val oldestKey = replyActionsCache.entries.firstOrNull()?.key ?: break
                replyActionsCache.remove(oldestKey)
            }
        }

        private fun extractReplyAction(notification: Notification): ReplyActionHolder? {
            val allActions = mutableListOf<Notification.Action>()
            notification.actions?.let { allActions.addAll(it) }
            try {
                val wearableActions = Notification.WearableExtender(notification).actions
                if (!wearableActions.isNullOrEmpty()) {
                    allActions.addAll(wearableActions)
                }
            } catch (_: Exception) {
            }

            var fallbackAction: ReplyActionHolder? = null
            val nowMs = System.currentTimeMillis()

            for (action in allActions) {
                val intent = action.actionIntent ?: continue
                val inputs = action.remoteInputs
                if (inputs == null || inputs.isEmpty()) continue

                val hasFreeForm = inputs.any { it.allowFreeFormInput }
                val titleLower = action.title?.toString()?.lowercase() ?: ""
                val holder = ReplyActionHolder(
                    actionIntent = intent,
                    remoteInputs = inputs,
                    updatedAt = nowMs
                )

                if (hasFreeForm && (titleLower.contains("reply"))) {
                    return holder
                }
                if (hasFreeForm && fallbackAction == null) {
                    fallbackAction = holder
                } else if (fallbackAction == null) {
                    fallbackAction = holder
                }
            }
            return fallbackAction
        }

        fun sendDirectReply(
            context: Context,
            notifKey: String,
            replyText: String
        ): Pair<Boolean, String> {
            if (!AppPowerState.isEnabled(context)) {
                return Pair(false, "All Connect is turned OFF")
            }
            val cleanKey = notifKey.trim()
            val cleanText = replyText.trim()
            if (cleanKey.isEmpty() || cleanText.isEmpty()) {
                return Pair(false, "Empty reply")
            }

            val holder = synchronized(dedupLock) {
                replyActionsCache[cleanKey]
            } ?: return Pair(false, "Notification expired or dismissed on phone")

            return try {
                val localIntent = Intent()
                val bundle = Bundle()
                for (remoteInput in holder.remoteInputs) {
                    bundle.putCharSequence(remoteInput.resultKey, cleanText)
                }
                RemoteInput.addResultsToIntent(holder.remoteInputs, localIntent, bundle)
                holder.actionIntent.send(context, 0, localIntent)
                Pair(true, "Reply sent!")
            } catch (e: PendingIntent.CanceledException) {
                synchronized(dedupLock) {
                    replyActionsCache.remove(cleanKey)
                }
                Pair(false, "Message notification was already closed")
            } catch (e: Exception) {
                Pair(false, "Reply failed: ${e.message ?: "unknown error"}")
            }
        }

        fun unbindNow() {
            synchronized(dedupLock) {
                activeKeyLastTime.clear()
                activeKeyLastContent.clear()
                activeKeyLastSentAt.clear()
                replyActionsCache.clear()
                sentIconPackages.clear()
            }
            isListenerBound = false
            val inst = activeInstance
            activeInstance = null
            if (inst != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    inst.requestUnbind()
                } catch (_: Exception) {
                }
            }
        }

        fun requestRebindNow(context: Context) {
            if (!AppPowerState.isEnabled(context)) return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isAccessGranted(context)) {
                try {
                    val component = ComponentName(
                        context.applicationContext,
                        PhoneNotificationListenerService::class.java
                    )
                    requestRebind(component)
                } catch (_: Exception) {
                }
            }
        }

        fun isAccessGranted(context: Context): Boolean {
            return try {
                val enabled = Settings.Secure.getString(
                    context.contentResolver,
                    "enabled_notification_listeners"
                ) ?: return false
                val shortName = "${context.packageName}/.PhoneNotificationListenerService"
                val fullName =
                    "${context.packageName}/${PhoneNotificationListenerService::class.java.name}"
                enabled.split(':').any {
                    it.equals(shortName, ignoreCase = true) ||
                        it.equals(fullName, ignoreCase = true) ||
                        it.contains(context.packageName, ignoreCase = true)
                }
            } catch (_: Exception) {
                false
            }
        }

        fun extractOtpCode(title: String, text: String): String {
            val combined = "$title $text".trim()
            if (combined.isEmpty()) return ""

            val kwPositions = mutableListOf<Int>()
            val kwMatcher = OTP_KEYWORD_PATTERN.matcher(combined)
            while (kwMatcher.find()) {
                kwPositions.add(kwMatcher.start())
            }
            if (kwPositions.isEmpty()) return ""

            var bestCode = ""
            var bestScore = Int.MAX_VALUE

            val codeMatcher = CODE_CANDIDATE_PATTERN.matcher(combined)
            while (codeMatcher.find()) {
                val rawDigits = codeMatcher.group(1) ?: continue
                val cleanDigits = rawDigits.replace(Regex("[\\s-]+"), "")
                val startIdx = codeMatcher.start()
                val prefix = combined.substring(maxOf(0, startIdx - 20), startIdx)

                if (IGNORE_PREFIX_PATTERN.matcher(prefix).find()) {
                    continue
                }

                if (cleanDigits.length == 4) {
                    val asInt = cleanDigits.toIntOrNull() ?: 0
                    if (asInt in 1990..2035) {
                        val nearPrefix = combined.substring(maxOf(0, startIdx - 12), startIdx)
                        if (!STRONG_OTP_PREFIX_PATTERN.matcher(nearPrefix).find()) {
                            continue
                        }
                    }
                }

                var minDist = Int.MAX_VALUE
                for (kp in kwPositions) {
                    val dist = kotlin.math.abs(startIdx - kp)
                    if (dist < minDist) minDist = dist
                }

                val lengthBonus = if (cleanDigits.length == 4 || cleanDigits.length == 6) -15 else 0
                val score = minDist + lengthBonus
                if (score < bestScore) {
                    bestScore = score
                    bestCode = cleanDigits
                }
            }

            return bestCode
        }
    }

    override fun onListenerConnected() {
        try {
            super.onListenerConnected()
            if (!AppPowerState.isEnabled(applicationContext)) {
                isListenerBound = false
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    try {
                        requestUnbind()
                    } catch (_: Exception) {
                    }
                }
                return
            }
            activeInstance = this
            isListenerBound = true
            seedExistingNotifications()
            PhoneMediaController.attachSessionListener(applicationContext)
        } catch (_: Exception) {
        }
    }

    override fun onListenerDisconnected() {
        try {
            super.onListenerDisconnected()
            PhoneMediaController.detachSessionListener()
            if (activeInstance === this) {
                activeInstance = null
            }
            isListenerBound = false
            if (AppPowerState.isEnabled(applicationContext)) {
                requestRebindNow(applicationContext)
            }
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        try {
            PhoneMediaController.detachSessionListener()
            if (activeInstance === this) {
                activeInstance = null
            }
            isListenerBound = false
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        try {
            val key = sbn?.key ?: return
            val wasSynced: Boolean
            synchronized(dedupLock) {
                wasSynced = activeKeyLastContent.containsKey(key)
                activeKeyLastTime.remove(key)
                activeKeyLastContent.remove(key)
                activeKeyLastSentAt.remove(key)
                replyActionsCache.remove(key)
            }
            if (wasSynced && AppPowerState.isEnabled(applicationContext)) {
                mainHandler.post {
                    onNotificationRemovedCallback?.invoke(key)
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun seedExistingNotifications() {
        try {
            val activeList = activeNotifications ?: return
            val nowMs = System.currentTimeMillis()
            synchronized(dedupLock) {
                for (sbn in activeList) {
                    val parsed = parseNotification(sbn) ?: continue
                    val key = sbn.key ?: continue
                    val replyAction = sbn.notification?.let { extractReplyAction(it) }
                    if (replyAction != null) {
                        putReplyActionCapped(key, replyAction)
                    }
                    val contentKey = "${parsed.title}|${parsed.body}"
                    activeKeyLastContent[key] = contentKey
                    activeKeyLastSentAt[key] = nowMs
                    if (parsed.msgTime > 0L) {
                        activeKeyLastTime[key] = parsed.msgTime
                        putCapped(
                            seenExactFingerprints,
                            "${parsed.pkg}|$contentKey|${parsed.msgTime}",
                            nowMs
                        )
                    } else {
                        putCapped(seenContentWithoutTime, "${parsed.pkg}|$contentKey", nowMs)
                    }
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun parseNotification(sbn: StatusBarNotification): ParsedNotification? {
        val pkg = sbn.packageName ?: return null
        if (pkg == packageName || IGNORED_PACKAGES.contains(pkg)) return null

        val notification = sbn.notification ?: return null
        val flags = notification.flags
        if ((flags and Notification.FLAG_ONGOING_EVENT) != 0) return null
        if ((flags and Notification.FLAG_FOREGROUND_SERVICE) != 0) return null
        if (sbn.isOngoing) return null

        val extras = notification.extras ?: return null
        var title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim() ?: ""
        if (title.isEmpty()) {
            title = extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString()?.trim() ?: ""
        }

        var body = ""
        var latestMsgTime = 0L

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                @Suppress("DEPRECATION")
                val msgBundles = extras.getParcelableArray(Notification.EXTRA_MESSAGES)
                if (msgBundles != null && msgBundles.isNotEmpty()) {
                    val lastBundle = msgBundles.last() as? Bundle
                    val msgText = lastBundle?.getCharSequence("text")?.toString()?.trim() ?: ""
                    val msgTs = lastBundle?.getLong("time", 0L) ?: 0L
                    if (msgText.isNotEmpty()) {
                        body = msgText
                    }
                    if (msgTs > 0L) {
                        latestMsgTime = msgTs
                    }
                }
            } catch (_: Exception) {
            }
        }

        if (body.isEmpty()) {
            body = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim() ?: ""
        }
        if (body.isEmpty()) {
            body = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim() ?: ""
        }
        if (body.isEmpty()) {
            val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            if (lines != null && lines.isNotEmpty()) {
                body = lines.last()?.toString()?.trim() ?: ""
            }
        }
        if (body.isEmpty()) {
            body = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim() ?: ""
        }

        if (title.isEmpty() && body.isEmpty()) return null

        val notifWhen = notification.`when`
        val msgTime = when {
            latestMsgTime > 0L -> latestMsgTime
            notifWhen > 0L -> notifWhen
            else -> 0L
        }

        return ParsedNotification(
            pkg = pkg,
            title = title,
            body = body,
            msgTime = msgTime
        )
    }

    private fun isAllowedApp(pkg: String): Boolean {
        val lower = pkg.lowercase()
        if (lower.contains("whatsapp") ||
            lower.contains("instagram") ||
            lower.contains("telegram")
        ) {
            return true
        }
        if (ALLOWED_SMS_PACKAGES.contains(pkg)) return true
        return try {
            val defaultSms = Telephony.Sms.getDefaultSmsPackage(this)
            !defaultSms.isNullOrBlank() && defaultSms == pkg
        } catch (_: Exception) {
            false
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        if (!AppPowerState.isEnabled(applicationContext)) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    requestUnbind()
                } catch (_: Exception) {
                }
            }
            return
        }
        // True Full-Stop while gaming: zero forwarding, zero alerts, zero work
        if (AppPowerState.isGameModeSuspended(applicationContext)) {
            return
        }
        // Always inspect CATEGORY_CALL & dialer ongoing notifications BEFORE bg_notif_otp exit
        // so caller-ID extraction still works when notification mirroring is toggled OFF!
        handleCallNotificationIfMatch(applicationContext, sbn)
        if (!AppPowerState.isBgPrefEnabled(applicationContext, "bg_notif_otp")) {
            return
        }

        val parsed = parseNotification(sbn)
        if (parsed == null) return
        val notification = sbn.notification ?: return
        val flags = notification.flags

        val otp = extractOtpCode(parsed.title, parsed.body)

        if ((flags and Notification.FLAG_GROUP_SUMMARY) != 0 && otp.isEmpty()) return

        val allowedApp = isAllowedApp(parsed.pkg)
        if (!allowedApp && otp.isEmpty()) return

        val lowerBody = parsed.body.lowercase()
        if (otp.isEmpty() && (
                lowerBody.contains("checking for new messages") ||
                    lowerBody.contains("backup in progress") ||
                    lowerBody.contains("messages from") ||
                    lowerBody.matches(Regex("^\\d+\\s+new\\s+messages?$"))
                )
        ) {
            return
        }

        val sbnKey = sbn.key ?: "${parsed.pkg}|${sbn.id}"

        val replyAction = extractReplyAction(notification)
        val canReply = replyAction != null
        if (replyAction != null) {
            synchronized(dedupLock) {
                putReplyActionCapped(sbnKey, replyAction)
            }
        }

        val nowMs = System.currentTimeMillis()

        if (parsed.msgTime > 0L && (nowMs - parsed.msgTime) > STALE_THRESHOLD_MS) {
            return
        }

        val contentKey = "${parsed.title}|${parsed.body}"
        val exactKey = if (parsed.msgTime > 0L) {
            "${parsed.pkg}|$contentKey|${parsed.msgTime}"
        } else {
            ""
        }
        val noTimeKey = "${parsed.pkg}|$contentKey"

        synchronized(dedupLock) {
            if (exactKey.isNotEmpty() && seenExactFingerprints.containsKey(exactKey)) {
                return
            }

            val prevTime = activeKeyLastTime[sbnKey]
            val prevContent = activeKeyLastContent[sbnKey]
            val prevSentAt = activeKeyLastSentAt[sbnKey] ?: 0L

            if (parsed.msgTime > 0L) {
                if (prevTime != null && parsed.msgTime <= prevTime) {
                    return
                }
                if (prevContent == contentKey && (nowMs - prevSentAt) < 15_000L) {
                    return
                }
                activeKeyLastTime[sbnKey] = parsed.msgTime
                putCapped(seenExactFingerprints, exactKey, nowMs)
            } else {
                if (prevContent == contentKey) {
                    return
                }
                val lastNoTime = seenContentWithoutTime[noTimeKey]
                if (lastNoTime != null && (nowMs - lastNoTime) < STALE_THRESHOLD_MS) {
                    return
                }
                putCapped(seenContentWithoutTime, noTimeKey, nowMs)
            }

            activeKeyLastContent[sbnKey] = contentKey
            activeKeyLastSentAt[sbnKey] = nowMs
        }

        val appName = resolveAppLabel(parsed.pkg)
        val iconB64 = extractAppIconBase64(parsed.pkg)
        val tsSec = (if (parsed.msgTime > 0L) parsed.msgTime else nowMs) / 1000L

        val payload = mapOf<String, Any>(
            "appName" to appName,
            "packageName" to parsed.pkg,
            "notifKey" to sbnKey,
            "canReply" to canReply,
            "title" to parsed.title,
            "text" to parsed.body,
            "otp" to otp,
            "iconB64" to iconB64,
            "ts" to tsSec
        )

        mainHandler.post {
            onNotificationPosted?.invoke(payload)
        }
    }

    private fun extractAppIconBase64(pkg: String): String {
        val cleanPkg = pkg.trim()
        if (cleanPkg.isEmpty()) return ""
        synchronized(dedupLock) {
            if (sentIconPackages.contains(cleanPkg)) return ""
        }
        return try {
            val drawable = packageManager.getApplicationIcon(cleanPkg).mutate()
            val size = 96
            val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bmp)
            val srcBmp = if (drawable is BitmapDrawable) drawable.bitmap else null
            if (srcBmp != null && !srcBmp.isRecycled &&
                (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || srcBmp.config != Bitmap.Config.HARDWARE)
            ) {
                val scaled = Bitmap.createScaledBitmap(srcBmp, size, size, true)
                canvas.drawBitmap(scaled, 0f, 0f, null)
                if (scaled !== srcBmp) scaled.recycle()
            } else {
                drawable.setBounds(0, 0, size, size)
                drawable.draw(canvas)
            }
            val baos = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.PNG, 90, baos)
            bmp.recycle()
            val bytes = baos.toByteArray()
            if (bytes.isEmpty() || bytes.size > 128 * 1024) return ""
            if (onNotificationPosted != null) {
                synchronized(dedupLock) {
                    if (sentIconPackages.size > 200) sentIconPackages.clear()
                    sentIconPackages.add(cleanPkg)
                }
            }
            Base64.encodeToString(bytes, Base64.NO_WRAP)
        } catch (_: Exception) {
            ""
        }
    }

    private fun resolveAppLabel(pkg: String): String {
        return try {
            val appInfo = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(appInfo)?.toString()?.trim()
                ?.takeIf { it.isNotEmpty() } ?: pkg
        } catch (_: Exception) {
            pkg
        }
    }
}
