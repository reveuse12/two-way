package com.twoway.app

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.os.Bundle
import android.os.SystemClock

data class FileTransferStatus(
    val transferId: String,
    val fileName: String,
    val direction: String,
    val bytesTransferred: Long,
    val totalBytes: Long,
    val statusText: String = "",
    val isDone: Boolean = false,
    val isError: Boolean = false
)

object SpikeState {
    var onClipboardCaptured: ((text: String, latencyMs: Long) -> Unit)? = null
    var onServiceStatus: ((String) -> Unit)? = null
    var getCachedIconBase64: ((packageName: String, iconHash: String) -> String?)? = null
    var onExecuteNotificationAction: ((notificationKey: String, actionKey: String, replyText: String) -> Boolean)? = null
    var onDismissNotification: ((notificationKey: String) -> Unit)? = null
    var getActiveNotificationKeys: (() -> List<String>)? = null
    var onMediaCommand: ((command: String) -> Unit)? = null
    var onCallAction: ((callId: String, action: String) -> Unit)? = null
    var onTransferProgress: ((FileTransferStatus) -> Unit)? = null
    var onPinPrompt: ((pinCode: String, hostName: String) -> Unit)? = null
    var onPhotoPermissionRequired: ((Boolean) -> Unit)? = null
    var onClipRecorded: ((String) -> Unit)? = null
    val clipboardEchoSuppressor = ClipboardEchoSuppressor()
}

class ClipboardTrampolineActivity : Activity() {
    private var startTimeMs: Long = 0L
    private var captured = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startTimeMs = SystemClock.elapsedRealtime()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || captured) return
        captured = true

        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = clipboard.primaryClip
        val firstItem = if (clip != null && clip.itemCount > 0) clip.getItemAt(0) else null
        val text = firstItem?.coerceToText(this)?.toString().orEmpty()
        val itemUri = firstItem?.uri
        val isImageUri = itemUri != null && (
            clip?.description?.hasMimeType("image/*") == true ||
                contentResolver.getType(itemUri)?.startsWith("image/") == true
            )
        val latency = SystemClock.elapsedRealtime() - startTimeMs

        if (SensitiveClipboardFilter.isSensitive(clip?.description, text)) {
            SpikeState.onServiceStatus?.invoke("Skipped sensitive clipboard content")
        } else if (isImageUri && itemUri != null) {
            ConnectionHub.activeClient?.sendClipboardImageUri(itemUri)
        } else if (text.isNotEmpty()) {
            val hash = ClipboardEchoSuppressor.fnv1a64(text)
            if (!SpikeState.clipboardEchoSuppressor.shouldSuppressOutbound(hash)) {
                SpikeState.onClipboardCaptured?.invoke(text, latency)
                ConnectionHub.activeClient?.sendClipboardText(text, hash)
            }
        }

        finish()
        overridePendingTransition(0, 0)
    }
}
