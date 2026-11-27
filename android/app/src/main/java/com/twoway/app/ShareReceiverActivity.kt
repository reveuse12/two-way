package com.twoway.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns

class ShareReceiverActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent?.action == Intent.ACTION_SEND) {
            @Suppress("DEPRECATION")
            val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (uri != null) {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                val name = resolveFileName(uri)
                val mime = contentResolver.getType(uri) ?: "application/octet-stream"
                if (bytes != null) {
                    ConnectionHub.activeClient?.sendFile(name, mime, bytes)
                }
            } else {
                val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim().orEmpty()
                if (sharedText.startsWith("http://", ignoreCase = true) ||
                    sharedText.startsWith("https://", ignoreCase = true)
                ) {
                    ConnectionHub.activeClient?.sendOpenUrl(sharedText)
                }
            }
        }
        finish()
    }

    private fun resolveFileName(uri: Uri): String {
        contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0 && cursor.moveToFirst()) {
                return cursor.getString(idx) ?: "shared_file"
            }
        }
        return uri.lastPathSegment ?: "shared_file"
    }
}
