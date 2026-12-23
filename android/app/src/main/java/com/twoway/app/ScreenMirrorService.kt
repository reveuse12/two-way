package com.twoway.app

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString.Companion.toByteString
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean

class ScreenMirrorService : Service() {
    companion object {
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_MAX_WIDTH = "max_width"
        const val EXTRA_FPS = "fps"
        const val ACTION_STOP = "com.twoway.app.ACTION_STOP_MIRROR"
        @Volatile var isRunning = false
    }

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var mirrorSocket: WebSocket? = null
    private var handlerThread: HandlerThread? = null
    private var handler: Handler? = null
    private val streamReady = AtomicBoolean(false)
    private var lastFrameAtMs = 0L

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }

        val channelId = "twoway_mirror"
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(channelId, "Screen Mirroring", NotificationManager.IMPORTANCE_LOW)
        )
        val notif = Notification.Builder(this, channelId)
            .setContentTitle("TwoWay Screen Mirror")
            .setContentText("Mirroring screen to MacBook")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(1002, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(1002, notif)
        }

        val code = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED) ?: Activity.RESULT_CANCELED
        val data: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent?.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_RESULT_DATA)
        }
        val maxWidth = (intent?.getIntExtra(EXTRA_MAX_WIDTH, 540) ?: 540).coerceIn(320, 1080)
        val fps = (intent?.getIntExtra(EXTRA_FPS, 15) ?: 15).coerceIn(5, 30)

        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        val proj = if (code == Activity.RESULT_OK && data != null) mgr?.getMediaProjection(code, data) else null
        if (proj == null) {
            ConnectionHub.activeClient?.sendScreenMirrorState(false, message = "Capture permission denied")
            stopSelf()
            return START_NOT_STICKY
        }
        projection = proj
        isRunning = true

        val metrics = resources.displayMetrics
        val srcW = metrics.widthPixels.coerceAtLeast(1)
        val srcH = metrics.heightPixels.coerceAtLeast(1)
        val targetW = minOf(maxWidth, srcW)
        val targetH = ((srcH.toFloat() / srcW.toFloat()) * targetW).toInt().coerceAtLeast(1)
        val dpi = metrics.densityDpi

        val ht = HandlerThread("TwoWayMirror").apply { start() }
        handlerThread = ht
        val h = Handler(ht.looper)
        handler = h

        val client = ConnectionHub.activeClient
        if (client == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        val deviceId = PairedMacStore.getOrCreateDeviceId(applicationContext)
        mirrorSocket = client.openBulkWebSocket(object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("MIRROR_INIT:$deviceId")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text == "MIRROR_READY") {
                    streamReady.set(true)
                    client.sendScreenMirrorState(true, targetW, targetH, "Live (${targetW}x$targetH)")
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                stopSelf()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                stopSelf()
            }
        })

        val minIntervalMs = (1000L / fps).coerceAtLeast(33L)
        val reader = ImageReader.newInstance(targetW, targetH, PixelFormat.RGBA_8888, 2)
        imageReader = reader
        reader.setOnImageAvailableListener({ r ->
            val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                val now = System.currentTimeMillis()
                val ws = mirrorSocket
                if (!streamReady.get() || ws == null || now - lastFrameAtMs < minIntervalMs || ws.queueSize() > 512 * 1024) {
                    return@setOnImageAvailableListener
                }
                lastFrameAtMs = now
                val plane = img.planes[0]
                val rowPadding = plane.rowStride - plane.pixelStride * targetW
                val bmp = Bitmap.createBitmap(
                    targetW + rowPadding / plane.pixelStride,
                    targetH,
                    Bitmap.Config.ARGB_8888
                )
                bmp.copyPixelsFromBuffer(plane.buffer)
                val cropped = if (rowPadding > 0) Bitmap.createBitmap(bmp, 0, 0, targetW, targetH) else bmp
                val baos = ByteArrayOutputStream()
                cropped.compress(Bitmap.CompressFormat.JPEG, 60, baos)
                if (cropped !== bmp) cropped.recycle()
                bmp.recycle()
                ws.send(baos.toByteArray().toByteString())
            } finally {
                img.close()
            }
        }, h)

        proj.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                stopSelf()
            }
        }, h)

        virtualDisplay = proj.createVirtualDisplay(
            "TwoWayMirror",
            targetW,
            targetH,
            dpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader.surface,
            null,
            h
        )
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        streamReady.set(false)
        ConnectionHub.activeClient?.sendScreenMirrorState(false, message = "Stopped")
        runCatching { virtualDisplay?.release() }
        runCatching { imageReader?.close() }
        runCatching { projection?.stop() }
        runCatching { mirrorSocket?.close(1000, "Stopped") }
        runCatching { handlerThread?.quitSafely() }
        virtualDisplay = null
        imageReader = null
        projection = null
        mirrorSocket = null
        handlerThread = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
