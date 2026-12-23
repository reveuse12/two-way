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
import android.os.PowerManager
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString.Companion.toByteString
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.CRC32

class ScreenMirrorService : Service() {
    companion object {
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_MAX_WIDTH = "max_width"
        const val EXTRA_FPS = "fps"
        const val ACTION_STOP = "com.twoway.app.ACTION_STOP_MIRROR"
        const val ACTION_UPDATE_QUALITY = "com.twoway.app.ACTION_UPDATE_MIRROR_QUALITY"
        @Volatile var isRunning = false
    }

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var mirrorSocket: WebSocket? = null
    private var handlerThread: HandlerThread? = null
    private var handler: Handler? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var displayManager: DisplayManager? = null
    private var displayListener: DisplayManager.DisplayListener? = null

    private val streamReady = AtomicBoolean(false)
    private var lastFrameAtMs = 0L
    private var currentMaxWidth = 540
    private var currentFps = 15
    private var currentTargetW = 0
    private var currentTargetH = 0
    private var currentDpi = 320

    private var reusableBitmap: Bitmap? = null
    private var reusableCropped: Bitmap? = null
    private val baos = ByteArrayOutputStream(96 * 1024)
    private var lastFrameCrc = -1L
    private var lastFrameLength = -1

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }

        if (intent?.action == ACTION_UPDATE_QUALITY && isRunning) {
            val newMaxW = intent.getIntExtra(EXTRA_MAX_WIDTH, currentMaxWidth).coerceIn(320, 1080)
            val newFps = intent.getIntExtra(EXTRA_FPS, currentFps).coerceIn(5, 30)
            currentMaxWidth = newMaxW
            currentFps = newFps
            handler?.post { configureDisplayPipeline(forceResize = true) }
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
        currentMaxWidth = (intent?.getIntExtra(EXTRA_MAX_WIDTH, 540) ?: 540).coerceIn(320, 1080)
        currentFps = (intent?.getIntExtra(EXTRA_FPS, 15) ?: 15).coerceIn(5, 30)

        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        val proj = if (code == Activity.RESULT_OK && data != null) mgr?.getMediaProjection(code, data) else null
        if (proj == null) {
            ConnectionHub.activeClient?.sendScreenMirrorState(false, message = "Capture permission denied")
            stopSelf()
            return START_NOT_STICKY
        }
        projection = proj
        isRunning = true

        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        @Suppress("DEPRECATION")
        wakeLock = pm?.newWakeLock(
            PowerManager.SCREEN_DIM_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
            "TwoWay::ScreenMirrorWakeLock"
        )?.apply {
            setReferenceCounted(false)
            acquire(60 * 60 * 1000L)
        }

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
                    ConnectionHub.activeClient?.sendScreenMirrorState(
                        true,
                        currentTargetW,
                        currentTargetH,
                        "Live (${currentTargetW}x$currentTargetH • ${currentFps}fps)"
                    )
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                stopSelf()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                stopSelf()
            }
        })

        proj.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                stopSelf()
            }
        }, h)

        configureDisplayPipeline(forceResize = false)

        val dm = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        displayManager = dm
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                if (displayId == android.view.Display.DEFAULT_DISPLAY) {
                    handler?.post { configureDisplayPipeline(forceResize = false) }
                }
            }
        }
        displayListener = listener
        dm?.registerDisplayListener(listener, h)

        return START_NOT_STICKY
    }

    private fun configureDisplayPipeline(forceResize: Boolean) {
        val proj = projection ?: return
        val h = handler ?: return
        val metrics = resources.displayMetrics
        val srcW = metrics.widthPixels.coerceAtLeast(1)
        val srcH = metrics.heightPixels.coerceAtLeast(1)
        val targetW = minOf(currentMaxWidth, srcW)
        val targetH = ((srcH.toFloat() / srcW.toFloat()) * targetW).toInt().coerceAtLeast(1)
        val dpi = metrics.densityDpi

        if (!forceResize && targetW == currentTargetW && targetH == currentTargetH && imageReader != null) {
            return
        }
        currentTargetW = targetW
        currentTargetH = targetH
        currentDpi = dpi
        lastFrameCrc = -1L
        lastFrameLength = -1

        val oldReader = imageReader
        val reader = ImageReader.newInstance(targetW, targetH, PixelFormat.RGBA_8888, 2)
        imageReader = reader
        reader.setOnImageAvailableListener({ r ->
            val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                val now = System.currentTimeMillis()
                val ws = mirrorSocket
                val minIntervalMs = (1000L / currentFps).coerceAtLeast(33L)
                if (!streamReady.get() || ws == null || now - lastFrameAtMs < minIntervalMs || ws.queueSize() > 512 * 1024) {
                    return@setOnImageAvailableListener
                }
                val plane = img.planes[0]
                val rowPadding = plane.rowStride - plane.pixelStride * targetW
                val paddedW = targetW + rowPadding / plane.pixelStride
                val bmp = reusableBitmap?.takeIf { it.width == paddedW && it.height == targetH }
                    ?: Bitmap.createBitmap(paddedW, targetH, Bitmap.Config.ARGB_8888).also {
                        reusableBitmap?.recycle()
                        reusableBitmap = it
                    }
                bmp.copyPixelsFromBuffer(plane.buffer)

                val outBmp: Bitmap
                if (rowPadding > 0) {
                    val cropped = reusableCropped?.takeIf { it.width == targetW && it.height == targetH }
                        ?: Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888).also {
                            reusableCropped?.recycle()
                            reusableCropped = it
                        }
                    val canvas = android.graphics.Canvas(cropped)
                    canvas.drawBitmap(
                        bmp,
                        android.graphics.Rect(0, 0, targetW, targetH),
                        android.graphics.Rect(0, 0, targetW, targetH),
                        null
                    )
                    outBmp = cropped
                } else {
                    outBmp = bmp
                }

                baos.reset()
                val jpegQuality = when {
                    currentMaxWidth >= 720 -> 68
                    currentMaxWidth <= 480 -> 52
                    else -> 60
                }
                outBmp.compress(Bitmap.CompressFormat.JPEG, jpegQuality, baos)
                val bytes = baos.toByteArray()

                val crc = CRC32().apply { update(bytes) }.value
                if (bytes.size == lastFrameLength && crc == lastFrameCrc && now - lastFrameAtMs < 2000L) {
                    return@setOnImageAvailableListener
                }
                lastFrameAtMs = now
                lastFrameCrc = crc
                lastFrameLength = bytes.size
                ws.send(bytes.toByteString())
            } finally {
                img.close()
            }
        }, h)

        val vd = virtualDisplay
        if (vd == null) {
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
        } else {
            vd.resize(targetW, targetH, dpi)
            vd.surface = reader.surface
        }
        runCatching { oldReader?.close() }

        if (streamReady.get()) {
            ConnectionHub.activeClient?.sendScreenMirrorState(
                true,
                targetW,
                targetH,
                "Live (${targetW}x$targetH • ${currentFps}fps)"
            )
        }
    }

    override fun onDestroy() {
        isRunning = false
        streamReady.set(false)
        ConnectionHub.activeClient?.sendScreenMirrorState(false, message = "Stopped")
        displayListener?.let { listener -> runCatching { displayManager?.unregisterDisplayListener(listener) } }
        displayListener = null
        runCatching { virtualDisplay?.release() }
        runCatching { imageReader?.close() }
        runCatching { projection?.stop() }
        runCatching { mirrorSocket?.close(1000, "Stopped") }
        runCatching { reusableBitmap?.recycle() }
        runCatching { reusableCropped?.recycle() }
        reusableBitmap = null
        reusableCropped = null
        runCatching { wakeLock?.let { if (it.isHeld) it.release() } }
        wakeLock = null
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
