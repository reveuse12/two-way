package com.twoway.app

import android.app.Notification
import android.app.RemoteInput
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

class NotificationBridgeService : NotificationListenerService() {
    private val activeActions = ConcurrentHashMap<String, List<Notification.Action>>()
    private val cachedIcons = ConcurrentHashMap<String, String>() // iconHash -> base64 PNG

    override fun onListenerConnected() {
        super.onListenerConnected()
        SpikeState.getCachedIconBase64 = { _, hash -> cachedIcons[hash] }
        SpikeState.onExecuteNotificationAction = { notifKey, actionKey, replyText ->
            executeAction(notifKey, actionKey, replyText)
        }
        SpikeState.onCallAction = { callId, action ->
            val targetAction = if (action == "ANSWER") "answer" else "decline"
            val actions = activeActions[callId].orEmpty()
            val match = actions.firstOrNull {
                it.title?.toString()?.lowercase()?.contains(targetAction) == true
            }
            runCatching { match?.actionIntent?.send() }
        }
        SpikeState.onServiceStatus?.invoke("NotificationListener connected")
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val item = sbn ?: return
        if (item.packageName == packageName) return
        val notif = item.notification ?: return
        if ((notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if ((notif.flags and Notification.FLAG_ONGOING_EVENT) != 0 &&
            notif.category != Notification.CATEGORY_CALL
        ) return
        if (!NotificationFilterStore.isNotificationsEnabled(applicationContext)) return
        val extras = notif.extras ?: Bundle()

        val title = (extras.getCharSequence(Notification.EXTRA_TITLE)
            ?: extras.getCharSequence(Notification.EXTRA_TITLE_BIG))?.toString().orEmpty()
        val body = (extras.getCharSequence(Notification.EXTRA_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_SUMMARY_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_SUB_TEXT))?.toString().orEmpty()
        if (title.isEmpty() && body.isEmpty()) return

        if (ConnectionHub.activeClient == null) {
            PairedMacStore.load(applicationContext)?.let { saved ->
                val client = DualLaneClient(applicationContext, saved) { }
                ConnectionHub.activeClient = client
                client.connect()
            }
        }

        val appName = runCatching {
            val ai = packageManager.getApplicationInfo(item.packageName, 0)
            packageManager.getApplicationLabel(ai).toString()
        }.getOrDefault(item.packageName)

        NotificationFilterStore.recordSeenApp(applicationContext, item.packageName, appName)
        if (NotificationFilterStore.isMuted(applicationContext, item.packageName)) return

        val iconHash = loadAndCacheAppIcon(item.packageName)

        val actionsList = notif.actions?.toList().orEmpty()
        activeActions[item.key] = actionsList
        if (notif.category == Notification.CATEGORY_CALL) {
            ConnectionHub.activeClient?.sendCallEvent(
                callId = item.key,
                state = "RINGING",
                callerName = title.ifEmpty { "Incoming Call" },
                callerNumber = body
            )
            return
        }
        val specs = actionsList.mapIndexed { idx, act ->
            val hasRemoteInput = act.remoteInputs?.isNotEmpty() == true
            NotificationActionSpec(
                actionKey = "act_$idx",
                title = act.title?.toString() ?: "Action",
                isQuickReply = hasRemoteInput
            )
        }

        val event = NotificationEventPayload(
            notificationKey = item.key,
            packageName = item.packageName,
            appName = appName,
            iconHash = iconHash,
            title = title,
            body = body,
            isSensitive = notif.visibility == Notification.VISIBILITY_SECRET,
            actions = specs,
            postTime = item.postTime
        )
        ConnectionHub.activeClient?.sendNotification(event)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        activeActions.remove(key)
        ConnectionHub.activeClient?.sendNotificationRemoved(key)
    }

    private fun executeAction(notificationKey: String, actionKey: String, replyText: String) {
        val idx = actionKey.removePrefix("act_").toIntOrNull() ?: return
        val action = activeActions[notificationKey]?.getOrNull(idx) ?: return
        val remoteInputs = action.remoteInputs
        if (remoteInputs != null && remoteInputs.isNotEmpty() && replyText.isNotEmpty()) {
            val intent = Intent()
            val results = Bundle()
            for (ri in remoteInputs) {
                results.putCharSequence(ri.resultKey, replyText)
            }
            RemoteInput.addResultsToIntent(remoteInputs, intent, results)
            runCatching { action.actionIntent.send(this, 0, intent) }
        } else {
            runCatching { action.actionIntent.send() }
        }
    }

    private fun loadAndCacheAppIcon(pkg: String): String {
        return runCatching {
            val drawable = packageManager.getApplicationIcon(pkg)
            val bitmap = if (drawable is BitmapDrawable) {
                drawable.bitmap
            } else {
                val bmp = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bmp)
                drawable.setBounds(0, 0, canvas.width, canvas.height)
                drawable.draw(canvas)
                bmp
            }
            val scaled = Bitmap.createScaledBitmap(bitmap, 64, 64, true)
            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.PNG, 90, out)
            val pngBytes = out.toByteArray()
            val hash = DualLaneClient.sha256Hex(pngBytes)
            cachedIcons[hash] = Base64.encodeToString(pngBytes, Base64.NO_WRAP)
            hash
        }.getOrDefault("")
    }
}
