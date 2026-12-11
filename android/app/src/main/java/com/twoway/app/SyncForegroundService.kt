package com.twoway.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.MediaStore

class SyncForegroundService : Service() {
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var photoObserver: ContentObserver? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val refreshPhotosRunnable = Runnable {
        ConnectionHub.activeClient?.sendRecentPhotos(12)
    }

    override fun onCreate() {
        super.onCreate()
        val cm = getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                MacDiscoveryHub.restart()
                ConnectionHub.activeClient?.reconnectIfNeeded()
            }
        }
        runCatching {
            cm?.registerDefaultNetworkCallback(callback)
            networkCallback = callback
        }

        val observer = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean) {
                mainHandler.removeCallbacks(refreshPhotosRunnable)
                mainHandler.postDelayed(refreshPhotosRunnable, 1500L)
            }
        }
        runCatching {
            contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                observer
            )
            photoObserver = observer
        }

        ensureDiscoveryStarted()
    }

    private fun ensureDiscoveryStarted() {
        if (PairedMacStore.load(applicationContext) != null) {
            MacDiscoveryHub.ensureStarted(applicationContext)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val channelId = "twoway_sync"
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            channelId,
            "TwoWay Connection",
            NotificationManager.IMPORTANCE_LOW
        )
        manager.createNotificationChannel(channel)

        val notification = Notification.Builder(this, channelId)
            .setContentTitle("TwoWay")
            .setContentText("Connected & syncing with MacBook")
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                1001,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING
            )
        } else {
            startForeground(1001, notification)
        }

        ensureDiscoveryStarted()

        if (ConnectionHub.activeClient == null) {
            PairedMacStore.load(applicationContext)?.let { saved ->
                val client = DualLaneClient(applicationContext, saved) { msg ->
                    SpikeState.onServiceStatus?.invoke(msg)
                }
                ConnectionHub.activeClient = client
                client.connect()
            }
        } else {
            ConnectionHub.activeClient?.reconnectIfNeeded()
        }

        return START_STICKY
    }

    override fun onDestroy() {
        MacDiscoveryHub.stop()
        mainHandler.removeCallbacks(refreshPhotosRunnable)
        photoObserver?.let { obs ->
            runCatching { contentResolver.unregisterContentObserver(obs) }
        }
        photoObserver = null
        networkCallback?.let { cb ->
            runCatching { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb) }
        }
        networkCallback = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
