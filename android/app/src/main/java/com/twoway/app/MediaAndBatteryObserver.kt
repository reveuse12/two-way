package com.twoway.app

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager

class MediaAndBatteryObserver(private val context: Context) {
    private var batteryReceiver: BroadcastReceiver? = null
    private var lastReportedLevel = -1
    private var lastReportedCharging: Boolean? = null

    fun start() {
        registerBatteryReceiver()
        syncActiveMediaSession()
    }

    fun stop() {
        batteryReceiver?.let {
            runCatching { context.unregisterReceiver(it) }
        }
        batteryReceiver = null
    }

    fun syncActiveMediaSession() {
        val manager = context.getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager ?: return
        val listenerComponent = ComponentName(context, NotificationBridgeService::class.java)
        val controllers = runCatching { manager.getActiveSessions(listenerComponent) }.getOrNull().orEmpty()
        val active = controllers.firstOrNull() ?: return
        val meta = active.metadata
        val title = meta?.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty()
        val artist = meta?.getString(MediaMetadata.METADATA_KEY_ARTIST).orEmpty()
        val state = active.playbackState
        val isPlaying = state?.state == PlaybackState.STATE_PLAYING
        val pos = state?.position ?: 0L
        ConnectionHub.activeClient?.sendMediaState(title, artist, isPlaying, pos)
    }

    fun executeCommand(command: String) {
        val manager = context.getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager ?: return
        val listenerComponent = ComponentName(context, NotificationBridgeService::class.java)
        val controller: MediaController = runCatching { manager.getActiveSessions(listenerComponent) }
            .getOrNull()?.firstOrNull() ?: return

        when (command) {
            "PLAY" -> controller.transportControls.play()
            "PAUSE" -> controller.transportControls.pause()
            "NEXT" -> controller.transportControls.skipToNext()
            "PREVIOUS" -> controller.transportControls.skipToPrevious()
        }
        syncActiveMediaSession()
    }

    fun reportCurrentBatteryAndNetwork() {
        val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
        val pct = (level * 100) / scale
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        val net = activeNetworkType()

        if (pct != lastReportedLevel || isCharging != lastReportedCharging) {
            lastReportedLevel = pct
            lastReportedCharging = isCharging
            ConnectionHub.activeClient?.sendBatteryStatus(pct, isCharging, net)
        }
    }

    private fun registerBatteryReceiver() {
        if (batteryReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                reportCurrentBatteryAndNetwork()
            }
        }
        context.registerReceiver(receiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        batteryReceiver = receiver
        reportCurrentBatteryAndNetwork()
    }

    private fun activeNetworkType(): String {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return "unknown"
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "offline"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> "other"
        }
    }
}
