package com.twoway.app

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.widget.Toast

object ProcessTextHelper {
    fun prepareForSync(rawText: CharSequence?): Pair<String, Long>? {
        val text = rawText?.toString()?.takeIf { it.isNotEmpty() } ?: return null
        if (SensitiveClipboardFilter.isSensitive(null, text)) return null
        return text to ClipboardEchoSuppressor.fnv1a64(text)
    }
}

class ProcessTextClipboardActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val selected = intent?.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)
        val prepared = ProcessTextHelper.prepareForSync(selected)

        if (prepared == null) {
            Toast.makeText(this, "Skipped empty or sensitive text", Toast.LENGTH_SHORT).show()
        } else {
            val (text, hash) = prepared
            SpikeState.clipboardEchoSuppressor.recordInbound(hash)
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("TwoWay", text))

            val client = ConnectionHub.activeClient
            if (client != null) {
                client.sendClipboardText(text, hash)
                SpikeState.onClipboardCaptured?.invoke(text, 0L)
                Toast.makeText(this, "Copied to Mac", Toast.LENGTH_SHORT).show()
            } else {
                Toast.makeText(this, "Copied locally (Mac not connected)", Toast.LENGTH_SHORT).show()
            }
        }

        finish()
        overridePendingTransition(0, 0)
    }
}
