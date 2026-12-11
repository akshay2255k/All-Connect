package com.appu.allconnect.mobile_app

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import androidx.core.content.ContextCompat

class ShareReceiverActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        if (!AppPowerState.isEnabled(this)) {
            Toast.makeText(
                this,
                "All Connect is turned OFF. Turn it ON in the app to send files.",
                Toast.LENGTH_SHORT
            ).show()
            finish()
            return
        }

        val sharedUrl = extractSharedUrl(intent)
        if (sharedUrl != null) {
            val linkIntent = Intent(this, KeepAliveService::class.java).apply {
                action = KeepAliveService.ACTION_HANDOFF_LINK
                putExtra(KeepAliveService.EXTRA_HANDOFF_URL, sharedUrl)
            }
            try {
                ContextCompat.startForegroundService(this, linkIntent)
                Toast.makeText(
                    this,
                    "All Connect: Opening link on laptop...",
                    Toast.LENGTH_SHORT
                ).show()
            } catch (_: Exception) {
                Toast.makeText(
                    this,
                    "All Connect: Could not hand off link",
                    Toast.LENGTH_SHORT
                ).show()
            }
            finish()
            return
        }

        val uris = extractSharedUris(intent)
        if (uris.isEmpty()) {
            Toast.makeText(this, "No files or links found to share", Toast.LENGTH_SHORT).show()
            finish()
            return
        }

        val serviceIntent = Intent(this, KeepAliveService::class.java).apply {
            action = KeepAliveService.ACTION_SEND_FILES
            putParcelableArrayListExtra(KeepAliveService.EXTRA_FILE_URIS, ArrayList(uris))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

            val clip = ClipData.newUri(contentResolver, "AllConnectFiles", uris.first())
            for (i in 1 until uris.size) {
                clip.addItem(ClipData.Item(uris[i]))
            }
            clipData = clip
        }

        try {
            ContextCompat.startForegroundService(this, serviceIntent)
            val msg = if (uris.size == 1) {
                "All Connect: Sending 1 file in background..."
            } else {
                "All Connect: Sending ${uris.size} files in background..."
            }
            Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
        } catch (_: Exception) {
            Toast.makeText(this, "All Connect: Failed to start transfer", Toast.LENGTH_SHORT).show()
        }

        finish()
    }

    private fun extractSharedUris(incoming: Intent?): List<Uri> {
        if (incoming == null) return emptyList()
        val result = mutableListOf<Uri>()

        when (incoming.action) {
            Intent.ACTION_SEND -> {
                val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    incoming.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    incoming.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                if (uri != null) {
                    result.add(uri)
                }
            }

            Intent.ACTION_SEND_MULTIPLE -> {
                val list = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    incoming.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    incoming.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                }
                if (list != null) {
                    result.addAll(list)
                }
            }
        }

        if (result.isEmpty() && incoming.clipData != null) {
            val clip = incoming.clipData!!
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { result.add(it) }
            }
        }

        return result
    }

    private fun extractSharedUrl(incoming: Intent?): String? {
        if (incoming == null) return null
        val urlRegex = Regex("https?://[^\\s<>\"']+", RegexOption.IGNORE_CASE)

        if (incoming.action == Intent.ACTION_SEND) {
            val extraText = incoming.getStringExtra(Intent.EXTRA_TEXT)
            if (!extraText.isNullOrBlank()) {
                val match = urlRegex.find(extraText)
                if (match != null) {
                    return match.value.trimEnd('.', ',', ')', ';', ']', '>', '"', '\'')
                }
            }
        }

        incoming.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                val txt = clip.getItemAt(i).text?.toString()
                if (!txt.isNullOrBlank()) {
                    val match = urlRegex.find(txt)
                    if (match != null) {
                        return match.value.trimEnd('.', ',', ')', ';', ']', '>', '"', '\'')
                    }
                }
            }
        }
        return null
    }
}
