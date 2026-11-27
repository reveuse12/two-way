package com.twoway.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString.Companion.toByteString
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

object ConnectionHub {
    var activeClient: DualLaneClient? = null
}

class DualLaneClient(
    private val context: Context?,
    private val params: PairingParams,
    private val onLog: (String) -> Unit
) {
    private val okHttp: OkHttpClient = PinnedTlsClientFactory.createClient(params.certSha256)
    private val outboundSeq = AtomicLong(0)
    private var controlSocket: WebSocket? = null

    private val pendingOutgoing = ConcurrentHashMap<String, Pair<FileOfferPayload, ByteArray>>()
    private val pendingIncoming = ConcurrentHashMap<String, FileOfferPayload>()

    fun connect() {
        val request = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/control")
            .build()

        controlSocket = okHttp.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                onLog("Control Lane connected (${response.handshake?.tlsVersion})")
                val hello = WireCodec.deviceHello(
                    sequenceId = outboundSeq.incrementAndGet(),
                    deviceId = Build.MODEL ?: "android",
                    deviceName = "${Build.MANUFACTURER} ${Build.MODEL}",
                    osVersion = Build.VERSION.RELEASE ?: "14",
                    appVersion = "0.2.0-phase1",
                    pairingNonce = params.nonce
                )
                webSocket.send(hello)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                handleControlText(webSocket, text)
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                onLog("Control Lane failure: ${t.message}")
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                onLog("Control Lane closed: $code $reason")
            }
        })
    }

    fun sendNotification(event: NotificationEventPayload) {
        val ws = controlSocket ?: return
        ws.send(WireCodec.notificationEvent(outboundSeq.incrementAndGet(), event))
        onLog("Sent notification: ${event.appName} - ${event.title}")
    }

    fun sendNotificationRemoved(notificationKey: String) {
        val ws = controlSocket ?: return
        ws.send(WireCodec.notificationRemoved(outboundSeq.incrementAndGet(), notificationKey))
    }

    fun sendClipboardText(text: String, hash: Long = ClipboardEchoSuppressor.fnv1a64(text)) {
        val ws = controlSocket ?: return
        ws.send(WireCodec.clipboard(outboundSeq.incrementAndGet(), text = text, contentHash = hash))
        onLog("Sent clipboard to Mac (${text.length} chars)")
    }

    fun sendMediaState(title: String, artist: String, isPlaying: Boolean, positionMs: Long = 0L) {
        val ws = controlSocket ?: return
        ws.send(WireCodec.mediaState(outboundSeq.incrementAndGet(), title, artist, isPlaying, positionMs))
    }

    fun sendBatteryStatus(levelPercent: Int, isCharging: Boolean, networkType: String) {
        val ws = controlSocket ?: return
        ws.send(WireCodec.batteryStatus(outboundSeq.incrementAndGet(), levelPercent, isCharging, networkType))
    }

    fun sendCallEvent(callId: String, state: String, callerName: String, callerNumber: String = "") {
        val ws = controlSocket ?: return
        ws.send(WireCodec.callEvent(outboundSeq.incrementAndGet(), callId, state, callerName, callerNumber))
    }

    fun sendFile(fileName: String, mimeType: String, bytes: ByteArray) {
        val ws = controlSocket ?: run {
            onLog("Cannot send file: Control Lane not connected")
            return
        }
        val sha = sha256Hex(bytes)
        val offer = FileOfferPayload(
            fileName = fileName,
            mimeType = mimeType,
            fileSize = bytes.size.toLong(),
            sha256Hash = sha
        )
        pendingOutgoing[offer.transferId] = offer to bytes
        ws.send(WireCodec.fileOffer(outboundSeq.incrementAndGet(), offer))
        onLog("Offered $fileName (${bytes.size} bytes) id=${offer.transferId}")
    }

    fun close() {
        controlSocket?.close(1000, "Closing")
        controlSocket = null
    }

    private fun handleControlText(ws: WebSocket, text: String) {
        val (type, obj) = WireCodec.parsePayloadType(text) ?: run {
            onLog("Control: $text")
            return
        }

        when (type) {
            "capabilities" -> {
                onLog("Paired! Capabilities: ${obj.optJSONArray("supportedFeatures")}")
                SpikeState.onServiceStatus?.invoke("PAIRED")
            }
            "clipboard" -> {
                val clipText = obj.optString("text")
                val hash = obj.optLong("contentHash", ClipboardEchoSuppressor.fnv1a64(clipText))
                if (clipText.isNotEmpty()) {
                    SpikeState.clipboardEchoSuppressor.recordInbound(hash)
                    val cm = context?.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    cm?.setPrimaryClip(ClipData.newPlainText("TwoWay", clipText))
                    onLog("Mac clipboard synced (${clipText.length} chars)")
                }
            }
            "media" -> {
                val cmd = obj.optString("command")
                if (cmd.isNotEmpty() && cmd != "STATE") {
                    SpikeState.onMediaCommand?.invoke(cmd)
                    onLog("Executed media command: $cmd")
                }
            }
            "callAction" -> {
                val callId = obj.optString("callId")
                val action = obj.optString("action")
                SpikeState.onCallAction?.invoke(callId, action)
                onLog("Executed CallAction $action for $callId")
            }
            "iconRequest" -> {
                val pkg = obj.optString("packageName")
                val hash = obj.optString("iconHash")
                val b64 = SpikeState.getCachedIconBase64?.invoke(pkg, hash)
                if (b64 != null) {
                    ws.send(WireCodec.iconResponse(outboundSeq.incrementAndGet(), pkg, hash, b64))
                }
            }
            "action" -> {
                val notifKey = obj.optString("notificationKey")
                val actionKey = obj.optString("actionKey")
                val replyText = obj.optString("replyText")
                onLog("Inline reply received for $notifKey: \"$replyText\"")
                SpikeState.onExecuteNotificationAction?.invoke(notifKey, actionKey, replyText)
            }
            "fileAck" -> {
                val id = obj.optString("transferId")
                val accepted = obj.optBoolean("accepted")
                val pair = pendingOutgoing.remove(id) ?: return
                if (!accepted) {
                    onLog("File rejected by Mac: ${obj.optString("rejectReason")}")
                    return
                }
                uploadOverBulkLane(pair.first, pair.second)
            }
            "fileOffer" -> {
                val offer = FileOfferPayload(
                    transferId = obj.optString("transferId"),
                    fileName = obj.optString("fileName"),
                    mimeType = obj.optString("mimeType", "application/octet-stream"),
                    fileSize = obj.optLong("fileSize"),
                    sha256Hash = obj.optString("sha256Hash")
                )
                pendingIncoming[offer.transferId] = offer
                ws.send(WireCodec.fileAck(outboundSeq.incrementAndGet(), offer.transferId, accepted = true))
                downloadOverBulkLane(offer)
            }
            "error" -> {
                onLog("Mac Error ${obj.optInt("code")}: ${obj.optString("message")}")
            }
        }
    }

    private fun uploadOverBulkLane(offer: FileOfferPayload, bytes: ByteArray) {
        val req = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/bulk?transfer_id=${offer.transferId}")
            .build()

        okHttp.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("BULK_INIT:${offer.transferId}")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text == "BULK_READY:${offer.transferId}") {
                    val chunkSize = 64 * 1024
                    var offset = 0
                    while (offset < bytes.size) {
                        val end = minOf(offset + chunkSize, bytes.size)
                        webSocket.send(bytes.toByteString(offset, end - offset))
                        offset = end
                    }
                    webSocket.send("BULK_DONE:${offer.transferId}")
                } else if (text == "BULK_VERIFIED:${offer.transferId}") {
                    onLog("Upload verified on Mac: ${offer.fileName}")
                    webSocket.close(1000, "Verified")
                } else if (text.startsWith("BULK_ERROR:")) {
                    onLog("Bulk upload error: $text")
                    webSocket.close(1011, "Error")
                }
            }
        })
    }

    private fun downloadOverBulkLane(offer: FileOfferPayload) {
        val req = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/bulk?transfer_id=${offer.transferId}")
            .build()

        val buffer = ByteArrayOutputStream()
        okHttp.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("BULK_PULL:${offer.transferId}")
            }

            override fun onMessage(webSocket: WebSocket, bytes: okio.ByteString) {
                buffer.write(bytes.toByteArray())
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text == "BULK_DONE:${offer.transferId}") {
                    val data = buffer.toByteArray()
                    val actualSha = sha256Hex(data)
                    if (actualSha.equals(offer.sha256Hash, ignoreCase = true)) {
                        saveToDownloads(offer, data)
                        onLog("Downloaded & verified: ${offer.fileName}")
                    } else {
                        onLog("Download SHA-256 mismatch for ${offer.fileName}")
                    }
                    webSocket.close(1000, "Done")
                }
            }
        })
    }

    private fun saveToDownloads(offer: FileOfferPayload, data: ByteArray) {
        val ctx = context ?: return
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, offer.fileName)
            put(MediaStore.Downloads.MIME_TYPE, offer.mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/TwoWay")
        }
        val uri = ctx.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return
        ctx.contentResolver.openOutputStream(uri)?.use { it.write(data) }
    }

    companion object {
        fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    }
}
