package com.twoway.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.text.format.Formatter
import android.util.Base64
import android.util.Log
import android.util.Size
import android.webkit.MimeTypeMap
import androidx.core.content.ContextCompat
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

object ConnectionHub {
    @Volatile
    var activeClient: DualLaneClient? = null
}

class DualLaneClient(
    private val context: Context?,
    @Volatile private var params: PairingParams,
    private val onLog: (String) -> Unit
) {
    private val okHttp: OkHttpClient = PinnedTlsClientFactory.createClient(params.certSha256)
    private val outboundSeq = AtomicLong(0)
    @Volatile private var controlSocket: WebSocket? = null
    @Volatile private var isReady = false
    @Volatile private var isClosedByUser = false
    @Volatile private var authRejected = false

    val isConnected: Boolean get() = isReady
    private val isConnecting = AtomicBoolean(false)
    private val reconnectAttempt = AtomicInteger(0)
    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor()
    private val bulkExecutor = Executors.newFixedThreadPool(2)

    private val offlineQueue = OfflineQueue(maxItems = 50)
    private val pendingOutgoing = ConcurrentHashMap<String, Pair<FileOfferPayload, File>>()
    private val pendingIncoming = ConcurrentHashMap<String, FileOfferPayload>()
    private val activeBulkSockets = ConcurrentHashMap<String, WebSocket>()
    private val cancelledTransfers = ConcurrentHashMap.newKeySet<String>()
    @Volatile private var activeAlarmPlayer: MediaPlayer? = null

    private fun resolvedDeviceId(): String {
        val ctx = context ?: return "android-test"
        return PairedMacStore.getOrCreateDeviceId(ctx)
    }

    private fun resolvedAppVersion(): String {
        val ctx = context ?: return "1.0.0"
        return runCatching {
            ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "1.0.0"
        }.getOrDefault("1.0.0")
    }

    fun connect() {
        if (isClosedByUser || authRejected) return
        if (!isConnecting.compareAndSet(false, true)) return

        isReady = false
        val request = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/control")
            .build()

        controlSocket = okHttp.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                if (controlSocket !== webSocket) return
                isConnecting.set(false)
                reconnectAttempt.set(0)
                Log.d("TwoWay", "Control Lane connected (${response.handshake?.tlsVersion})")
                val storedToken = context?.let { PairedMacStore.loadAuthToken(it) }.orEmpty()
                val useNonce = params.nonce
                val hello = WireCodec.deviceHello(
                    sequenceId = outboundSeq.incrementAndGet(),
                    deviceId = resolvedDeviceId(),
                    deviceName = "${Build.MANUFACTURER} ${Build.MODEL}",
                    osVersion = Build.VERSION.RELEASE ?: "14",
                    appVersion = resolvedAppVersion(),
                    pairingNonce = useNonce,
                    authToken = if (useNonce.isEmpty()) storedToken else ""
                )
                webSocket.send(hello)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (controlSocket !== webSocket) return
                handleControlText(webSocket, text)
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                if (controlSocket !== webSocket) return
                val wasReady = isReady
                isConnecting.set(false)
                isReady = false
                controlSocket = null
                SpikeState.onServiceStatus?.invoke("DISCONNECTED")
                Log.d("TwoWay", "Control Lane failure: ${t.message}")
                if (wasReady) {
                    onLog("Disconnected from MacBook")
                }
                scheduleReconnect()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (controlSocket !== webSocket) return
                val wasReady = isReady
                isConnecting.set(false)
                isReady = false
                controlSocket = null
                SpikeState.onServiceStatus?.invoke("DISCONNECTED")
                Log.d("TwoWay", "Control Lane closed: $code $reason")
                if (wasReady && code != 1000) {
                    onLog("Disconnected from MacBook")
                }
                if (code != 1000) {
                    scheduleReconnect()
                }
            }
        })
    }

    fun reconnectIfNeeded() {
        if (isClosedByUser || authRejected) return
        if (controlSocket == null && !isConnecting.get()) {
            connect()
        }
    }

    fun updateEndpoint(ip: String, port: Int) {
        if (isClosedByUser || authRejected) return
        // Do not interrupt an in-flight QR or 6-digit PIN pairing handshake.
        if (params.nonce.isNotEmpty() && !isReady) return
        if (params.ip == ip && params.port == port) {
            if (!isReady) reconnectIfNeeded()
            return
        }
        params = params.copy(ip = ip, port = port, nonce = "")
        if (!isReady) {
            Log.d("TwoWay", "Discovered paired Mac at $ip:$port via Wi-Fi")
            val oldSocket = controlSocket
            controlSocket = null
            oldSocket?.cancel()
            isConnecting.set(false)
            reconnectIfNeeded()
        }
    }

    private fun scheduleReconnect() {
        if (isClosedByUser || authRejected) return
        val attempt = reconnectAttempt.getAndIncrement()
        val delaySec = minOf(30L, 2L shl minOf(attempt, 4))
        scheduler.schedule({
            if (!isClosedByUser && !authRejected && controlSocket == null) {
                connect()
            }
        }, delaySec, TimeUnit.SECONDS)
    }

    private fun sendOrQueue(
        priority: QueuePriority = QueuePriority.HIGH,
        queueKey: String = UUID.randomUUID().toString(),
        buildEnvelope: (Long) -> String
    ): Boolean {
        val ws = controlSocket
        if (ws != null && isReady) {
            return ws.send(buildEnvelope(outboundSeq.incrementAndGet()))
        }
        offlineQueue.enqueue(queueKey, buildEnvelope(0L), priority)
        reconnectIfNeeded()
        return false
    }

    private fun flushPendingEnvelopes(ws: WebSocket) {
        for (item in offlineQueue.drainValid()) {
            val refreshed = runCatching {
                JSONObject(item.payloadJson).put("sequenceId", outboundSeq.incrementAndGet()).toString()
            }.getOrDefault(item.payloadJson)
            ws.send(refreshed)
        }
    }

    fun sendNotification(event: NotificationEventPayload) {
        val sent = sendOrQueue(
            priority = QueuePriority.LOW,
            queueKey = "notif:${event.notificationKey}"
        ) { seq -> WireCodec.notificationEvent(seq, event) }
        onLog(if (sent) "Sent notification: ${event.appName} - ${event.title}" else "Queued notification: ${event.appName} - ${event.title}")
    }

    fun sendNotificationRemoved(notificationKey: String) {
        sendOrQueue(
            priority = QueuePriority.HIGH,
            queueKey = "notif_rm:$notificationKey"
        ) { seq -> WireCodec.notificationRemoved(seq, notificationKey) }
    }

    fun sendClipboardText(text: String, hash: Long = ClipboardEchoSuppressor.fnv1a64(text)) {
        if (context != null && !NotificationFilterStore.isClipboardEnabled(context)) return
        SpikeState.onClipRecorded?.invoke(text)
        val sent = sendOrQueue(priority = QueuePriority.HIGH, queueKey = "clipboard") { seq ->
            WireCodec.clipboard(seq, text = text, contentHash = hash)
        }
        if (sent) onLog("Sent clipboard to Mac (${text.length} chars)")
    }

    fun sendClipboardImageUri(uri: Uri) {
        val ctx = context ?: return
        if (!NotificationFilterStore.isClipboardEnabled(ctx)) return
        scheduler.execute {
            runCatching {
                val bmp = ctx.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it) } ?: return@execute
                val out = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.PNG, 95, out)
                bmp.recycle()
                val pngBytes = out.toByteArray()
                val hash = ClipboardEchoSuppressor.fnv1a64(pngBytes)
                if (SpikeState.clipboardEchoSuppressor.shouldSuppressOutbound(hash)) return@execute

                if (pngBytes.size <= 256 * 1024) {
                    val b64 = Base64.encodeToString(pngBytes, Base64.NO_WRAP)
                    val sent = sendOrQueue(priority = QueuePriority.HIGH, queueKey = "clipboard_img") { seq ->
                        WireCodec.clipboard(seq, text = "", imagePngBase64 = b64, contentHash = hash)
                    }
                    if (sent) onLog("Sent clipboard image to Mac")
                } else {
                    val tempFile = File.createTempFile("twoway_clip_", ".png", ctx.cacheDir)
                    FileOutputStream(tempFile).use { it.write(pngBytes) }
                    val sha = sha256Hex(pngBytes)
                    val offer = FileOfferPayload(
                        fileName = "clipboard.png",
                        mimeType = "image/png",
                        fileSize = pngBytes.size.toLong(),
                        sha256Hash = sha,
                        isClipboardImage = true
                    )
                    pendingOutgoing[offer.transferId] = offer to tempFile
                    sendOrQueue(priority = QueuePriority.HIGH, queueKey = "file:${offer.transferId}") { seq ->
                        WireCodec.fileOffer(seq, offer)
                    }
                    onLog("Sent clipboard image to Mac")
                }
            }.onFailure { err ->
                Log.e("TwoWay", "Failed to send clipboard image", err)
            }
        }
    }

    fun sendMediaState(
        title: String,
        artist: String,
        isPlaying: Boolean,
        positionMs: Long = 0L,
        durationMs: Long? = null,
        artworkBase64: String? = null
    ) {
        if (context != null && !NotificationFilterStore.isMediaBatteryEnabled(context)) return
        sendOrQueue(priority = QueuePriority.LOW, queueKey = "media") { seq ->
            WireCodec.mediaState(seq, title, artist, isPlaying, positionMs, durationMs, artworkBase64)
        }
    }

    fun sendRemoteInput(action: String, dx: Double = 0.0, dy: Double = 0.0) {
        controlSocket?.send(WireCodec.remoteInput(outboundSeq.incrementAndGet(), action, dx, dy))
    }

    fun sendScreenMirrorState(isActive: Boolean, width: Int = 0, height: Int = 0, message: String = "") {
        controlSocket?.send(WireCodec.screenMirrorState(outboundSeq.incrementAndGet(), isActive, width, height, message))
    }

    fun openBulkWebSocket(listener: WebSocketListener): WebSocket {
        val req = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/bulk")
            .build()
        return okHttp.newWebSocket(req, listener)
    }

    fun sendBatteryStatus(levelPercent: Int, isCharging: Boolean, networkType: String) {
        if (context != null && !NotificationFilterStore.isMediaBatteryEnabled(context)) return
        sendOrQueue(priority = QueuePriority.LOW, queueKey = "battery") { seq ->
            WireCodec.batteryStatus(seq, levelPercent, isCharging, networkType)
        }
    }

    fun sendCallEvent(callId: String, state: String, callerName: String, callerNumber: String = "") {
        sendOrQueue { seq -> WireCodec.callEvent(seq, callId, state, callerName, callerNumber) }
    }

    fun sendOpenUrl(url: String) {
        val sent = sendOrQueue { seq -> WireCodec.openUrl(seq, url) }
        if (sent) onLog("Sent link to Mac: $url")
    }

    fun sendFileUri(uri: Uri, fileName: String? = null, mimeType: String? = null) {
        sendFileUris(listOf(uri), overrideName = fileName, overrideMime = mimeType)
    }

    fun sendFileUris(
        uris: List<Uri>,
        overrideName: String? = null,
        overrideMime: String? = null,
        onAllStaged: (() -> Unit)? = null
    ) {
        val ctx = context ?: run {
            onAllStaged?.invoke()
            return
        }
        val cleanUris = uris.distinct()
        if (cleanUris.isEmpty()) {
            onAllStaged?.invoke()
            return
        }
        scheduler.execute {
            try {
                for (uri in cleanUris) {
                    val (resolvedName, resolvedMime) = resolveUriMetadata(ctx, uri)
                    val finalName = overrideName?.takeIf { cleanUris.size == 1 && it.isNotBlank() } ?: resolvedName
                    val finalMime = overrideMime?.takeIf { cleanUris.size == 1 && it.isNotBlank() } ?: resolvedMime
                    stageAndOfferUri(ctx, uri, finalName, finalMime)
                }
            } finally {
                onAllStaged?.invoke()
            }
        }
    }

    private fun stageAndOfferUri(ctx: Context, uri: Uri, fileName: String, mimeType: String) {
        val tempFile = File.createTempFile("twoway_ul_", ".part", ctx.cacheDir)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var totalBytes = 0L
            ctx.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(tempFile).use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        out.write(buf, 0, read)
                        digest.update(buf, 0, read)
                        totalBytes += read
                    }
                }
            } ?: run {
                tempFile.delete()
                onLog("Cannot read selected file: $fileName")
                return
            }
            val sha = digest.digest().joinToString("") { "%02x".format(it) }
            offerStagedFile(fileName, mimeType, totalBytes, sha, tempFile)
        } catch (t: Throwable) {
            tempFile.delete()
            onLog("Failed to prepare $fileName: ${t.message}")
        }
    }

    fun sendFile(fileName: String, mimeType: String, bytes: ByteArray) {
        val tempFile = File.createTempFile("twoway_ul_", ".part", context?.cacheDir)
        runCatching {
            FileOutputStream(tempFile).use { it.write(bytes) }
        }.onFailure {
            tempFile.delete()
            onLog("Failed to stage $fileName: ${it.message}")
            return
        }
        val sha = sha256Hex(bytes)
        offerStagedFile(fileName, mimeType, bytes.size.toLong(), sha, tempFile)
    }

    private fun offerStagedFile(
        fileName: String,
        mimeType: String,
        fileSize: Long,
        sha256: String,
        tempFile: File
    ) {
        val offer = FileOfferPayload(
            fileName = fileName,
            mimeType = mimeType,
            fileSize = fileSize,
            sha256Hash = sha256
        )
        pendingOutgoing[offer.transferId] = offer to tempFile
        emitTransferProgress(
            FileTransferStatus(
                transferId = offer.transferId,
                fileName = fileName,
                direction = "Sending",
                bytesTransferred = 0L,
                totalBytes = fileSize,
                statusText = "Waiting for Mac..."
            )
        )
        sendOrQueue { seq -> WireCodec.fileOffer(seq, offer) }
        Log.d("TwoWay", "Offered $fileName ($fileSize bytes) id=${offer.transferId}")
    }

    fun cancelTransfer(transferId: String) {
        cancelledTransfers.add(transferId)
        val pending = pendingOutgoing.remove(transferId)
        pending?.second?.delete()
        pendingIncoming.remove(transferId)
        activeBulkSockets.remove(transferId)?.close(1000, "Cancelled")
        val notifId = 3000 + ((transferId.hashCode() and 0x7FFFFFFF) % 100_000)
        context?.getSystemService(NotificationManager::class.java)?.cancel(notifId)
        emitTransferProgress(
            FileTransferStatus(
                transferId = transferId,
                fileName = pending?.first?.fileName ?: "Transfer",
                direction = if (pending != null) "Sending" else "Receiving",
                bytesTransferred = 0L,
                totalBytes = pending?.first?.fileSize ?: 0L,
                statusText = "Cancelled",
                isDone = true,
                isError = true
            )
        )
    }

    fun close() {
        isClosedByUser = true
        isReady = false
        runCatching {
            if (activeAlarmPlayer?.isPlaying == true) activeAlarmPlayer?.stop()
            activeAlarmPlayer?.release()
        }
        activeAlarmPlayer = null
        pendingOutgoing.values.forEach { (_, file) -> file.delete() }
        pendingOutgoing.clear()
        controlSocket?.close(1000, "Closing")
        controlSocket = null
        scheduler.shutdownNow()
        bulkExecutor.shutdownNow()
    }

    internal fun handleControlText(ws: WebSocket, text: String) {
        val (type, obj) = WireCodec.parsePayloadType(text) ?: run {
            onLog("Control: $text")
            return
        }

        when (type) {
            "capabilities" -> {
                isReady = true
                params = params.copy(nonce = "")
                context?.let { PairedMacStore.save(it, params) }
                val issuedToken = obj.optString("authToken")
                if (issuedToken.isNotEmpty()) {
                    context?.let { PairedMacStore.saveAuthToken(it, issuedToken) }
                }
                val hostName = obj.optString("hostName")
                if (hostName.isNotEmpty()) {
                    context?.let { PairedMacStore.saveMacName(it, hostName) }
                    SpikeState.onServiceStatus?.invoke("PAIRED_HOST:$hostName")
                }
                SpikeState.onServiceStatus?.invoke("ENDPOINT:${params.ip}:${params.port}")
                onLog("Connected to ${hostName.ifEmpty { "MacBook" }}")
                SpikeState.onServiceStatus?.invoke("PAIRED")
                flushPendingEnvelopes(ws)
                SpikeState.getActiveNotificationKeys?.invoke()?.let { activeKeys ->
                    ws.send(WireCodec.syncDigest(outboundSeq.incrementAndGet(), activeKeys))
                }
            }
            "clipboard" -> {
                val clipText = obj.optString("text")
                val imageB64 = obj.optString("imagePngBase64")
                val hash = obj.optLong("contentHash", ClipboardEchoSuppressor.fnv1a64(clipText))
                if (clipText.isNotEmpty()) {
                    SpikeState.clipboardEchoSuppressor.recordInbound(hash)
                    SpikeState.onClipRecorded?.invoke(clipText)
                    val cm = context?.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    cm?.setPrimaryClip(ClipData.newPlainText("TwoWay", clipText))
                    onLog("Clipboard from Mac (${clipText.length} chars)")
                } else if (imageB64.isNotEmpty()) {
                    runCatching { Base64.decode(imageB64, Base64.DEFAULT) }.getOrNull()?.let { png ->
                        applyInboundClipboardImage(png, hash)
                    }
                }
            }
            "media" -> {
                val cmd = obj.optString("command")
                if (cmd.isNotEmpty() && cmd != "STATE") {
                    SpikeState.onMediaCommand?.invoke(cmd)
                    onLog("Media control: $cmd")
                }
            }
            "callAction" -> {
                val callId = obj.optString("callId")
                val action = obj.optString("action")
                SpikeState.onCallAction?.invoke(callId, action)
                onLog("Call action from Mac: $action")
            }
            "iconRequest" -> {
                val pkg = obj.optString("packageName")
                val hash = obj.optString("iconHash")
                val b64 = SpikeState.getCachedIconBase64?.invoke(pkg, hash)
                if (b64 != null) {
                    ws.send(WireCodec.iconResponse(outboundSeq.incrementAndGet(), pkg, hash, b64))
                }
            }
            "notificationDismissed" -> {
                val notifKey = obj.optString("notificationKey")
                if (notifKey.isNotEmpty()) {
                    SpikeState.onDismissNotification?.invoke(notifKey)
                }
            }
            "notificationAction", "action" -> {
                val notifKey = obj.optString("notificationKey")
                val actionKey = obj.optString("actionKey")
                val replyText = obj.optString("replyText")
                if (notifKey.isEmpty() || actionKey.isEmpty()) return
                val handler = SpikeState.onExecuteNotificationAction
                if (handler == null) {
                    Log.w("TwoWay", "Notification listener not connected; dropped $actionKey for $notifKey")
                    return
                }
                val executed = handler.invoke(notifKey, actionKey, replyText)
                if (executed && replyText.isNotEmpty()) {
                    onLog("Sent reply from Mac: \"$replyText\"")
                } else if (!executed) {
                    if (replyText.isNotEmpty()) {
                        onLog("Reply failed: notification expired or dismissed on phone")
                    }
                    Log.w("TwoWay", "Failed or expired notification action $actionKey for $notifKey")
                }
            }
            "fileAck" -> {
                val id = obj.optString("transferId")
                val accepted = obj.optBoolean("accepted")
                val pair = pendingOutgoing.remove(id) ?: return
                if (!accepted) {
                    pair.second.delete()
                    val reason = obj.optString("rejectReason")
                    emitTransferProgress(
                        FileTransferStatus(
                            transferId = id,
                            fileName = pair.first.fileName,
                            direction = "Sending",
                            bytesTransferred = 0L,
                            totalBytes = pair.first.fileSize,
                            statusText = reason.ifEmpty { "Rejected" },
                            isDone = true,
                            isError = true
                        )
                    )
                    onLog("File rejected by Mac: $reason")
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
                    sha256Hash = obj.optString("sha256Hash"),
                    isClipboardImage = obj.optBoolean("isClipboardImage", false)
                )
                pendingIncoming[offer.transferId] = offer
                if (!offer.isClipboardImage) {
                    emitTransferProgress(
                        FileTransferStatus(
                            transferId = offer.transferId,
                            fileName = offer.fileName,
                            direction = "Receiving",
                            bytesTransferred = 0L,
                            totalBytes = offer.fileSize,
                            statusText = "Receiving..."
                        )
                    )
                }
                ws.send(WireCodec.fileAck(outboundSeq.incrementAndGet(), offer.transferId, accepted = true))
                downloadOverBulkLane(offer)
            }
            "error" -> {
                val code = obj.optInt("code")
                if (code == 401) {
                    authRejected = true
                    SpikeState.onPinPrompt?.invoke("", "")
                    SpikeState.onServiceStatus?.invoke("AUTH_EXPIRED")
                    onLog("Pairing expired — scan QR or tap nearby Mac to reconnect")
                } else {
                    Log.d("TwoWay", "Mac Error $code: ${obj.optString("message")}")
                }
            }
            "openUrl" -> {
                val url = obj.optString("url")
                if (url.startsWith("http://", ignoreCase = true) || url.startsWith("https://", ignoreCase = true)) {
                    val ctx = context ?: return
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    runCatching { ctx.startActivity(intent) }
                    onLog("Opened link from Mac: $url")
                }
            }
            "findPhone" -> {
                val sec = obj.optInt("durationSeconds", 8).coerceIn(1, 20)
                playFindPhoneAlarm(sec)
                onLog("Ringing phone for ${sec}s (Find My Phone)")
            }
            "pinPrompt" -> {
                val pinCode = obj.optString("pinCode")
                val hostName = obj.optString("hostName", "TwoWay Mac")
                if (pinCode.isNotEmpty()) {
                    SpikeState.onPinPrompt?.invoke(pinCode, hostName)
                    onLog("Confirm pairing PIN $pinCode on $hostName")
                }
            }
            "recentPhotosRequest" -> {
                val limit = obj.optInt("limit", 12).coerceIn(1, 20)
                sendRecentPhotos(limit)
            }
            "pullPhotoRequest" -> {
                val photoId = obj.optString("photoId").toLongOrNull()
                if (photoId != null) {
                    val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, photoId)
                    sendFileUri(uri)
                    onLog("Sending requested photo #$photoId to Mac")
                }
            }
            "deviceControl" -> {
                handleDeviceControl(obj.optString("command"))
            }
            "composeSms" -> {
                handleComposeSms(obj.optString("phoneNumber"), obj.optString("message"))
            }
            "screenMirrorRequest" -> {
                val action = obj.optString("action")
                val ctx = context ?: return
                if (action == "START") {
                    val maxWidth = obj.optInt("maxWidth", 540)
                    val fps = obj.optInt("fps", 15)
                    if (ScreenMirrorService.isRunning) {
                        val updateIntent = Intent(ctx, ScreenMirrorService::class.java).apply {
                            this.action = ScreenMirrorService.ACTION_UPDATE_QUALITY
                            putExtra(ScreenMirrorService.EXTRA_MAX_WIDTH, maxWidth)
                            putExtra(ScreenMirrorService.EXTRA_FPS, fps)
                        }
                        runCatching { ctx.startService(updateIntent) }
                    } else {
                        val intent = Intent(ctx, ScreenMirrorActivity::class.java).apply {
                            putExtra(ScreenMirrorService.EXTRA_MAX_WIDTH, maxWidth)
                            putExtra(ScreenMirrorService.EXTRA_FPS, fps)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        postActionNotification(
                            ctx,
                            id = 2003,
                            title = "Start Screen Mirror",
                            body = "Tap to mirror your phone screen to MacBook",
                            intent = intent
                        )
                        runCatching { ctx.startActivity(intent) }
                    }
                } else if (action == "STOP") {
                    val stopIntent = Intent(ctx, ScreenMirrorService::class.java).apply {
                        this.action = ScreenMirrorService.ACTION_STOP
                    }
                    runCatching { ctx.startService(stopIntent) }
                }
            }
            "mirrorInput" -> {
                val svc = MirrorControlAccessibilityService.instance
                if (svc == null) {
                    onLog("Remote touch ignored: enable TwoWay Remote Touch in Android Accessibility Settings")
                    return
                }
                val action = obj.optString("action")
                when (action) {
                    "TAP" -> svc.performTap(obj.optDouble("x", 0.5), obj.optDouble("y", 0.5))
                    "SWIPE" -> svc.performSwipe(
                        obj.optDouble("x", 0.5),
                        obj.optDouble("y", 0.5),
                        obj.optDouble("x2", 0.5),
                        obj.optDouble("y2", 0.5),
                        obj.optLong("durationMs", 240L)
                    )
                    "BACK", "HOME", "RECENTS" -> svc.performNav(action)
                    "TEXT" -> {
                        val txt = obj.optString("text")
                        if (txt.isNotEmpty()) svc.inputText(txt)
                    }
                }
            }
        }
    }

    private fun postActionNotification(ctx: Context, id: Int, title: String, body: String, intent: Intent) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channelId = "twoway_actions"
        nm.createNotificationChannel(
            NotificationChannel(channelId, "TwoWay Actions", NotificationManager.IMPORTANCE_HIGH)
        )
        val pi = PendingIntent.getActivity(
            ctx,
            id,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val notif = Notification.Builder(ctx, channelId)
            .setContentTitle(title)
            .setContentText(body)
            .setSmallIcon(android.R.drawable.ic_menu_send)
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        nm.notify(id, notif)
    }

    private fun handleDeviceControl(command: String) {
        val ctx = context ?: return
        val audio = ctx.getSystemService(Context.AUDIO_SERVICE) as? android.media.AudioManager
        when (command) {
            "RING_NORMAL" -> {
                runCatching { audio?.ringerMode = android.media.AudioManager.RINGER_MODE_NORMAL }
                onLog("Phone ringer set to Normal")
            }
            "RING_VIBRATE" -> {
                runCatching { audio?.ringerMode = android.media.AudioManager.RINGER_MODE_VIBRATE }
                onLog("Phone ringer set to Vibrate")
            }
            "RING_SILENT" -> {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                if (nm?.isNotificationPolicyAccessGranted == true) {
                    runCatching { audio?.ringerMode = android.media.AudioManager.RINGER_MODE_SILENT }
                    onLog("Phone ringer set to Silent")
                } else {
                    runCatching { audio?.adjustStreamVolume(android.media.AudioManager.STREAM_MUSIC, android.media.AudioManager.ADJUST_MUTE, 0) }
                    onLog("Muted media — grant Do Not Disturb access in Modules for full Silent mode")
                }
            }
            "VOL_UP" -> {
                audio?.adjustStreamVolume(android.media.AudioManager.STREAM_MUSIC, android.media.AudioManager.ADJUST_RAISE, android.media.AudioManager.FLAG_SHOW_UI)
            }
            "VOL_DOWN" -> {
                audio?.adjustStreamVolume(android.media.AudioManager.STREAM_MUSIC, android.media.AudioManager.ADJUST_LOWER, android.media.AudioManager.FLAG_SHOW_UI)
            }
            "CAMERA_SNAP" -> {
                val intent = Intent(ctx, QuickCameraActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                postActionNotification(
                    ctx,
                    id = 2001,
                    title = "Camera Snap Requested",
                    body = "Tap to snap a photo and send it to MacBook",
                    intent = intent
                )
                runCatching { ctx.startActivity(intent) }
                onLog("Opened Camera Snap for Mac")
            }
            "TAKE_SCREENSHOT" -> {
                pullLatestScreenshot(ctx)
            }
        }
    }

    private fun pullLatestScreenshot(ctx: Context) {
        scheduler.execute {
            val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Manifest.permission.READ_MEDIA_IMAGES
            } else {
                Manifest.permission.READ_EXTERNAL_STORAGE
            }
            if (ContextCompat.checkSelfPermission(ctx, permission) != PackageManager.PERMISSION_GRANTED) {
                SpikeState.onPhotoPermissionRequired?.invoke(true)
                onLog("Allow Photo Access to pull screenshots to Mac")
                return@execute
            }
            val projection = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DISPLAY_NAME)
            val selection = "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR ${MediaStore.Images.Media.DISPLAY_NAME} LIKE ?"
            val args = arrayOf("%Screenshot%", "%Screenshot%")
            val sortOrder = "${MediaStore.Images.Media.DATE_TAKEN} DESC"
            val foundUri: Uri? = runCatching {
                ctx.contentResolver.query(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    projection,
                    selection,
                    args,
                    sortOrder
                )?.use { c ->
                    if (c.moveToFirst()) {
                        val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.Images.Media._ID))
                        ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                    } else null
                }
            }.getOrNull()
            if (foundUri != null) {
                sendFileUri(foundUri)
                onLog("Sent latest screenshot to Mac")
            } else {
                sendRecentPhotos(12)
                onLog("No screenshot found — refreshed recent photos")
            }
        }
    }

    private fun handleComposeSms(phoneNumber: String, message: String) {
        val ctx = context ?: return
        if (phoneNumber.isBlank() || message.isBlank()) return
        val hasSmsPerm = ContextCompat.checkSelfPermission(ctx, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
        if (hasSmsPerm) {
            val sent = runCatching {
                val smsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    ctx.getSystemService(android.telephony.SmsManager::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    android.telephony.SmsManager.getDefault()
                }
                val parts = smsManager?.divideMessage(message)
                if (parts != null && parts.size > 1) {
                    smsManager.sendMultipartTextMessage(phoneNumber, null, parts, null, null)
                } else {
                    smsManager?.sendTextMessage(phoneNumber, null, message, null, null)
                }
                true
            }.getOrDefault(false)
            if (sent) {
                onLog("Sent SMS to $phoneNumber from Mac")
                return
            }
        }
        val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:${Uri.encode(phoneNumber)}")).apply {
            putExtra("sms_body", message)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        postActionNotification(
            ctx,
            id = 2002,
            title = "Send SMS to $phoneNumber",
            body = "Tap to open Messages (or grant SMS permission in Modules)",
            intent = intent
        )
        runCatching { ctx.startActivity(intent) }
        onLog("Opened SMS composer for $phoneNumber")
    }

    fun sendRecentPhotos(limit: Int = 12) {
        val ctx = context ?: return
        if (!isReady || controlSocket == null) return
        scheduler.execute {
            val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Manifest.permission.READ_MEDIA_IMAGES
            } else {
                Manifest.permission.READ_EXTERNAL_STORAGE
            }
            val granted = ContextCompat.checkSelfPermission(ctx, permission) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                SpikeState.onPhotoPermissionRequired?.invoke(true)
                controlSocket?.send(WireCodec.recentPhotosResponse(outboundSeq.incrementAndGet(), JSONArray(), permissionRequired = true))
                return@execute
            }
            SpikeState.onPhotoPermissionRequired?.invoke(false)

            val photosArray = JSONArray()
            val projection = arrayOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.MIME_TYPE,
                MediaStore.Images.Media.SIZE,
                MediaStore.Images.Media.DATE_TAKEN
            )
            val sortOrder = "${MediaStore.Images.Media.DATE_TAKEN} DESC"
            runCatching {
                ctx.contentResolver.query(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    projection,
                    null,
                    null,
                    sortOrder
                )?.use { cursor ->
                    val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                    val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                    val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
                    val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
                    val dateCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)

                    var count = 0
                    while (cursor.moveToNext() && count < limit) {
                        val id = cursor.getLong(idCol)
                        val fileName = cursor.getString(nameCol) ?: "photo_$id.jpg"
                        val mime = cursor.getString(mimeCol) ?: "image/jpeg"
                        val size = cursor.getLong(sizeCol).coerceAtLeast(0L)
                        val dateTaken = cursor.getLong(dateCol)
                        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)

                        val thumbBase64 = runCatching {
                            val bmp: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                ctx.contentResolver.loadThumbnail(uri, Size(160, 160), null)
                            } else {
                                @Suppress("DEPRECATION")
                                MediaStore.Images.Thumbnails.getThumbnail(
                                    ctx.contentResolver,
                                    id,
                                    MediaStore.Images.Thumbnails.MINI_KIND,
                                    null
                                )
                            }
                            if (bmp != null) {
                                val baos = ByteArrayOutputStream()
                                bmp.compress(Bitmap.CompressFormat.JPEG, 72, baos)
                                bmp.recycle()
                                Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
                            } else {
                                ""
                            }
                        }.getOrDefault("")

                        photosArray.put(
                            JSONObject().apply {
                                put("id", id.toString())
                                put("fileName", fileName)
                                put("mimeType", mime)
                                put("fileSize", size)
                                put("dateTakenMs", dateTaken)
                                put("thumbnailBase64", thumbBase64)
                            }
                        )
                        count++
                    }
                }
            }
            controlSocket?.send(WireCodec.recentPhotosResponse(outboundSeq.incrementAndGet(), photosArray, permissionRequired = false))
        }
    }

    private fun playFindPhoneAlarm(durationSeconds: Int) {
        val ctx = context ?: return
        runCatching {
            activeAlarmPlayer?.let { prev ->
                runCatching {
                    if (prev.isPlaying) prev.stop()
                    prev.release()
                }
            }
            activeAlarmPlayer = null

            val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: return
            val player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                setDataSource(ctx, ringtoneUri)
                isLooping = true
                prepare()
                start()
            }
            activeAlarmPlayer = player
            runCatching {
                scheduler.schedule({
                    runCatching {
                        if (activeAlarmPlayer === player) activeAlarmPlayer = null
                        if (player.isPlaying) player.stop()
                        player.release()
                    }
                }, durationSeconds.toLong(), TimeUnit.SECONDS)
            }
        }
    }

    private fun uploadOverBulkLane(offer: FileOfferPayload, stagedFile: File) {
        val req = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/bulk?transfer_id=${offer.transferId}")
            .build()

        emitTransferProgress(
            FileTransferStatus(
                transferId = offer.transferId,
                fileName = offer.fileName,
                direction = "Sending",
                bytesTransferred = 0L,
                totalBytes = offer.fileSize,
                statusText = "Sending..."
            )
        )

        okHttp.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                activeBulkSockets[offer.transferId] = webSocket
                if (cancelledTransfers.contains(offer.transferId)) {
                    webSocket.close(1000, "Cancelled")
                    return
                }
                webSocket.send("BULK_INIT:${offer.transferId}")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text == "BULK_READY:${offer.transferId}" || text.startsWith("BULK_READY:${offer.transferId}:")) {
                    val resumeOffset = text.substringAfter("BULK_READY:${offer.transferId}:", "0").toLongOrNull()?.coerceAtLeast(0L) ?: 0L
                    bulkExecutor.execute {
                        runCatching {
                            val buf = ByteArray(64 * 1024)
                            var sentBytes = resumeOffset
                            var lastUiAt = 0L
                            stagedFile.inputStream().use { input ->
                                var remaining = resumeOffset
                                while (remaining > 0L) {
                                    val skipped = input.skip(remaining)
                                    if (skipped <= 0L) break
                                    remaining -= skipped
                                }
                                while (!isClosedByUser && !cancelledTransfers.contains(offer.transferId)) {
                                    while (webSocket.queueSize() > 2 * 1024 * 1024 && !isClosedByUser && !cancelledTransfers.contains(offer.transferId)) {
                                        Thread.sleep(15)
                                    }
                                    if (cancelledTransfers.contains(offer.transferId)) break
                                    val read = input.read(buf)
                                    if (read <= 0) break
                                    if (!webSocket.send(buf.toByteString(0, read))) break
                                    sentBytes += read
                                    val now = System.currentTimeMillis()
                                    if (now - lastUiAt >= 120L || sentBytes >= offer.fileSize) {
                                        lastUiAt = now
                                        emitTransferProgress(
                                            FileTransferStatus(
                                                transferId = offer.transferId,
                                                fileName = offer.fileName,
                                                direction = "Sending",
                                                bytesTransferred = sentBytes,
                                                totalBytes = offer.fileSize,
                                                statusText = "Sending..."
                                            )
                                        )
                                    }
                                }
                            }
                            if (cancelledTransfers.contains(offer.transferId)) {
                                stagedFile.delete()
                                webSocket.close(1000, "Cancelled")
                                return@execute
                            }
                            emitTransferProgress(
                                FileTransferStatus(
                                    transferId = offer.transferId,
                                    fileName = offer.fileName,
                                    direction = "Sending",
                                    bytesTransferred = offer.fileSize,
                                    totalBytes = offer.fileSize,
                                    statusText = "Verifying..."
                                )
                            )
                            webSocket.send("BULK_DONE:${offer.transferId}")
                        }.onFailure { err ->
                            stagedFile.delete()
                            emitTransferProgress(
                                FileTransferStatus(
                                    transferId = offer.transferId,
                                    fileName = offer.fileName,
                                    direction = "Sending",
                                    bytesTransferred = 0L,
                                    totalBytes = offer.fileSize,
                                    statusText = "Failed",
                                    isDone = true,
                                    isError = true
                                )
                            )
                            onLog("Upload failed for ${offer.fileName}: ${err.message}")
                            webSocket.close(1011, "Read error")
                        }
                    }
                } else if (text == "BULK_VERIFIED:${offer.transferId}") {
                    stagedFile.delete()
                    emitTransferProgress(
                        FileTransferStatus(
                            transferId = offer.transferId,
                            fileName = offer.fileName,
                            direction = "Sending",
                            bytesTransferred = offer.fileSize,
                            totalBytes = offer.fileSize,
                            statusText = "Sent",
                            isDone = true
                        )
                    )
                    onLog("Sent to Mac: ${offer.fileName}")
                    webSocket.close(1000, "Verified")
                } else if (text.startsWith("BULK_ERROR:")) {
                    stagedFile.delete()
                    emitTransferProgress(
                        FileTransferStatus(
                            transferId = offer.transferId,
                            fileName = offer.fileName,
                            direction = "Sending",
                            bytesTransferred = 0L,
                            totalBytes = offer.fileSize,
                            statusText = "Failed",
                            isDone = true,
                            isError = true
                        )
                    )
                    onLog("Transfer error for ${offer.fileName}: $text")
                    webSocket.close(1011, "Error")
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                stagedFile.delete()
                emitTransferProgress(
                    FileTransferStatus(
                        transferId = offer.transferId,
                        fileName = offer.fileName,
                        direction = "Sending",
                        bytesTransferred = 0L,
                        totalBytes = offer.fileSize,
                        statusText = "Failed",
                        isDone = true,
                        isError = true
                    )
                )
                onLog("Upload failed for ${offer.fileName}: ${t.message}")
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                activeBulkSockets.remove(offer.transferId)
                stagedFile.delete()
            }
        })
    }

    private fun downloadOverBulkLane(offer: FileOfferPayload) {
        val req = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/bulk?transfer_id=${offer.transferId}")
            .build()

        val tempFile = File.createTempFile("twoway_dl_", ".part", context?.cacheDir)
        val tempOut = FileOutputStream(tempFile)
        val digest = MessageDigest.getInstance("SHA-256")
        var finished = false
        var receivedBytes = 0L
        var lastUiAt = 0L

        okHttp.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                activeBulkSockets[offer.transferId] = webSocket
                webSocket.send("BULK_PULL:${offer.transferId}")
            }

            override fun onMessage(webSocket: WebSocket, bytes: okio.ByteString) {
                val arr = bytes.toByteArray()
                tempOut.write(arr)
                digest.update(arr)
                receivedBytes += arr.size
                if (!offer.isClipboardImage) {
                    val now = System.currentTimeMillis()
                    if (now - lastUiAt >= 120L || receivedBytes >= offer.fileSize) {
                        lastUiAt = now
                        emitTransferProgress(
                            FileTransferStatus(
                                transferId = offer.transferId,
                                fileName = offer.fileName,
                                direction = "Receiving",
                                bytesTransferred = receivedBytes,
                                totalBytes = offer.fileSize,
                                statusText = "Receiving..."
                            )
                        )
                    }
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text == "BULK_DONE:${offer.transferId}") {
                    finished = true
                    activeBulkSockets.remove(offer.transferId)
                    runCatching { tempOut.close() }
                    val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
                    if (actualSha.equals(offer.sha256Hash, ignoreCase = true)) {
                        if (offer.isClipboardImage) {
                            applyInboundClipboardImage(tempFile.readBytes(), null)
                        } else {
                            val effectiveMime = resolveEffectiveMime(offer.fileName, offer.mimeType)
                            val savedUri = saveFileToDownloads(offer, tempFile, effectiveMime)
                            showReceivedFileNotification(offer, savedUri, effectiveMime)
                            emitTransferProgress(
                                FileTransferStatus(
                                    transferId = offer.transferId,
                                    fileName = offer.fileName,
                                    direction = "Receiving",
                                    bytesTransferred = offer.fileSize,
                                    totalBytes = offer.fileSize,
                                    statusText = "Saved",
                                    isDone = true
                                )
                            )
                            onLog("Received from Mac: ${offer.fileName}")
                        }
                    } else {
                        emitTransferProgress(
                            FileTransferStatus(
                                transferId = offer.transferId,
                                fileName = offer.fileName,
                                direction = "Receiving",
                                bytesTransferred = receivedBytes,
                                totalBytes = offer.fileSize,
                                statusText = "Verification failed",
                                isDone = true,
                                isError = true
                            )
                        )
                        onLog("Download SHA-256 mismatch for ${offer.fileName}")
                    }
                    tempFile.delete()
                    webSocket.close(1000, "Done")
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                activeBulkSockets.remove(offer.transferId)
                if (!finished) {
                    finished = true
                    runCatching { tempOut.close() }
                    tempFile.delete()
                }
                emitTransferProgress(
                    FileTransferStatus(
                        transferId = offer.transferId,
                        fileName = offer.fileName,
                        direction = "Receiving",
                        bytesTransferred = receivedBytes,
                        totalBytes = offer.fileSize,
                        statusText = "Failed",
                        isDone = true,
                        isError = true
                    )
                )
                onLog("Download failed for ${offer.fileName}: ${t.message}")
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                activeBulkSockets.remove(offer.transferId)
                if (!finished) {
                    finished = true
                    runCatching { tempOut.close() }
                    tempFile.delete()
                }
            }
        })
    }

    private fun applyInboundClipboardImage(pngBytes: ByteArray, hash: Long?) {
        val ctx = context ?: return
        runCatching {
            if (hash != null) {
                SpikeState.clipboardEchoSuppressor.recordInbound(hash)
            }
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, "twoway_clip_${System.currentTimeMillis()}.png")
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/TwoWay")
            }
            val uri = ctx.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return
            ctx.contentResolver.openOutputStream(uri)?.use { it.write(pngBytes) }
            val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            cm?.setPrimaryClip(ClipData.newUri(ctx.contentResolver, "TwoWay Image", uri))
            onLog("Clipboard image from Mac")
        }.onFailure { err ->
            Log.e("TwoWay", "Failed to apply clipboard image", err)
        }
    }

    private fun resolveEffectiveMime(fileName: String, declaredMime: String): String {
        if (declaredMime.isNotBlank() && declaredMime != "application/octet-stream") {
            return declaredMime
        }
        val ext = fileName.substringAfterLast('.', "").lowercase()
        return if (ext.isNotEmpty()) {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
        } else {
            "application/octet-stream"
        }
    }

    private fun saveFileToDownloads(offer: FileOfferPayload, sourceFile: File, mimeType: String): Uri? {
        val ctx = context ?: return null
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, offer.fileName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/TwoWay")
        }
        val uri = ctx.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return null
        ctx.contentResolver.openOutputStream(uri)?.use { out ->
            sourceFile.inputStream().use { input ->
                input.copyTo(out, bufferSize = 64 * 1024)
            }
        }
        return uri
    }

    private fun emitTransferProgress(status: FileTransferStatus) {
        SpikeState.onTransferProgress?.invoke(status)
        updateTransferNotification(status)
    }

    private fun notificationManagerIfPermitted(): NotificationManager? {
        val ctx = context ?: return null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return null
        }
        val manager = ctx.getSystemService(NotificationManager::class.java) ?: return null
        if (manager.getNotificationChannel("twoway_files") == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    "twoway_files",
                    "File Transfers",
                    NotificationManager.IMPORTANCE_DEFAULT
                )
            )
        }
        return manager
    }

    private fun updateTransferNotification(status: FileTransferStatus) {
        if (status.direction != "Sending") return
        val ctx = context ?: return
        val manager = notificationManagerIfPermitted() ?: return
        val notifId = 3000 + ((status.transferId.hashCode() and 0x7FFFFFFF) % 100_000)
        val pct = if (status.totalBytes > 0) {
            ((status.bytesTransferred * 100L) / status.totalBytes).toInt().coerceIn(0, 100)
        } else {
            if (status.isDone) 100 else 0
        }
        val totalStr = Formatter.formatShortFileSize(ctx, status.totalBytes)
        val builder = Notification.Builder(ctx, "twoway_files")
            .setSmallIcon(
                if (status.isDone && !status.isError) android.R.drawable.stat_sys_upload_done
                else android.R.drawable.stat_sys_upload
            )
            .setContentTitle(
                when {
                    status.isError -> "Send failed"
                    status.isDone -> "Sent to Mac"
                    else -> "Sending to Mac ($pct%)"
                }
            )
            .setContentText("${status.fileName} ($totalStr)")
            .setOnlyAlertOnce(true)
        if (!status.isDone) {
            builder.setProgress(100, pct, status.totalBytes <= 0L).setOngoing(true)
        } else {
            builder.setProgress(0, 0, false).setOngoing(false).setAutoCancel(true)
        }
        manager.notify(notifId, builder.build())
    }

    private fun showReceivedFileNotification(offer: FileOfferPayload, savedUri: Uri?, mimeType: String) {
        val ctx = context ?: return
        val manager = notificationManagerIfPermitted() ?: return

        val viewIntent = if (savedUri != null) {
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(savedUri, mimeType)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        } else {
            null
        }
        val tapIntent = if (viewIntent != null && viewIntent.resolveActivity(ctx.packageManager) != null) {
            viewIntent
        } else {
            ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
        }
        val notifId = 2000 + ((offer.transferId.hashCode() and 0x7FFFFFFF) % 100_000)
        val pendingIntent = tapIntent?.let {
            PendingIntent.getActivity(
                ctx,
                notifId,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        val sizeText = Formatter.formatShortFileSize(ctx, offer.fileSize)
        val notification = Notification.Builder(ctx, "twoway_files")
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("Received from Mac")
            .setContentText("${offer.fileName} ($sizeText) • Downloads/TwoWay")
            .setAutoCancel(true)
            .apply {
                if (pendingIntent != null) setContentIntent(pendingIntent)
            }
            .build()
        manager.notify(notifId, notification)
    }

    companion object {
        fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        fun resolveUriMetadata(context: Context, uri: Uri, fallbackName: String = "file"): Pair<String, String> {
            var name = uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: fallbackName
            runCatching {
                context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0 && cursor.moveToFirst()) {
                        cursor.getString(idx)?.takeIf { it.isNotBlank() }?.let { name = it }
                    }
                }
            }
            val mime = runCatching { context.contentResolver.getType(uri) }.getOrNull() ?: "application/octet-stream"
            return name to mime
        }
    }
}
