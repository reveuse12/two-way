package com.twoway.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast

class ShareReceiverActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val sharedUris = extractSharedUris(intent)
        if (sharedUris.isNotEmpty()) {
            val client = ensureClient()
            if (client == null) {
                Toast.makeText(this, "Pair TwoWay with your MacBook first", Toast.LENGTH_SHORT).show()
                finish()
                return
            }
            val label = if (sharedUris.size == 1) {
                "Sending ${DualLaneClient.resolveUriMetadata(this, sharedUris.first(), "file").first} to Mac..."
            } else {
                "Sending ${sharedUris.size} files to Mac..."
            }
            Toast.makeText(this, label, Toast.LENGTH_SHORT).show()
            client.sendFileUris(sharedUris) {
                runOnUiThread { finish() }
            }
            return
        }

        if (intent?.action == Intent.ACTION_SEND) {
            val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim().orEmpty()
            if (sharedText.startsWith("http://", ignoreCase = true) ||
                sharedText.startsWith("https://", ignoreCase = true)
            ) {
                ensureClient()?.sendOpenUrl(sharedText)
            }
        }
        finish()
    }

    private fun ensureClient(): DualLaneClient? {
        ConnectionHub.activeClient?.let { return it }
        val saved = PairedMacStore.load(applicationContext) ?: return null
        val client = DualLaneClient(applicationContext, saved) { }
        ConnectionHub.activeClient = client
        client.connect()
        runCatching { startForegroundService(Intent(applicationContext, SyncForegroundService::class.java)) }
        return client
    }

    private fun extractSharedUris(intent: Intent?): List<Uri> {
        if (intent == null) return emptyList()
        val uris = LinkedHashSet<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                singleStreamUri(intent)?.let { uris.add(it) }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                multipleStreamUris(intent).forEach { uris.add(it) }
            }
        }
        val clip = intent.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        }
        return uris.toList()
    }

    private fun singleStreamUri(intent: Intent): Uri? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }
    }

    private fun multipleStreamUris(intent: Intent): List<Uri> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }
    }
}
