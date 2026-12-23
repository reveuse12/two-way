package com.twoway.app

import android.app.ActivityOptions
import android.app.Notification
import android.app.RemoteInput
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import android.util.Log
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

class NotificationBridgeService : NotificationListenerService() {
    private val activeActions = ConcurrentHashMap<String, List<Notification.Action>>()
    private val cachedIcons = ConcurrentHashMap<String, String>() // iconHash -> base64 PNG
    private val activeCallKeys = ConcurrentHashMap.newKeySet<String>()

    override fun onListenerConnected() {
        super.onListenerConnected()
        bindHooks()
        runCatching {
            activeNotifications?.forEach { sbn ->
                activeActions[sbn.key] = sbn.notification?.actions?.toList().orEmpty()
            }
        }
        SpikeState.onServiceStatus?.invoke("NotificationListener connected")
    }

    private fun bindHooks() {
        SpikeState.getCachedIconBase64 = { _, hash -> cachedIcons[hash] }
        SpikeState.onExecuteNotificationAction = { notifKey, actionKey, replyText ->
            executeAction(notifKey, actionKey, replyText)
        }
        SpikeState.onDismissNotification = { notifKey ->
            runCatching { cancelNotification(notifKey) }
        }
        SpikeState.getActiveNotificationKeys = {
            runCatching { activeNotifications?.map { it.key }.orEmpty() }.getOrDefault(emptyList())
        }
        SpikeState.onCallAction = { callId, action ->
            val targetAction = if (action == "ANSWER") "answer" else "decline"
            val actions = activeActions[callId].orEmpty()
            val match = actions.firstOrNull {
                it.title?.toString()?.lowercase()?.contains(targetAction) == true
            }
            if (match != null) {
                sendActionIntent(match, null)
            }
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (SpikeState.onExecuteNotificationAction == null) {
            bindHooks()
        }
        val item = sbn ?: return
        if (item.packageName == packageName) return
        val notif = item.notification ?: return
        if ((notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if ((notif.flags and Notification.FLAG_ONGOING_EVENT) != 0 &&
            notif.category != Notification.CATEGORY_CALL
        ) return
        if (notif.category == Notification.CATEGORY_TRANSPORT || notif.category == Notification.CATEGORY_PROGRESS) return
        if (!NotificationFilterStore.isNotificationsEnabled(applicationContext)) return
        val extras = notif.extras ?: Bundle()
        if (extras.getInt(Notification.EXTRA_PROGRESS_MAX, 0) > 0 && notif.category != Notification.CATEGORY_CALL) return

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
            activeCallKeys.add(item.key)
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

        if (!event.isSensitive && NotificationFilterStore.isOtpAutoCopyEnabled(applicationContext)) {
            extractOtpCode(title, body)?.let { otp ->
                ConnectionHub.activeClient?.sendClipboardText(otp)
                SpikeState.onServiceStatus?.invoke("Copied OTP $otp to Mac clipboard")
            }
        }
    }

    companion object {
        private val OTP_KEYWORD_REGEX = Regex(
            "(?i)\\b(otp|code|verification|verify|passcode|pin|2fa|one[- ]time|login|security)\\b"
        )
        private val OTP_DIGITS_REGEX = Regex("\\b(\\d{4,8})\\b")

        internal fun extractOtpCode(title: String, body: String): String? {
            val combined = "$title $body"
            if (!OTP_KEYWORD_REGEX.containsMatchIn(combined)) return null
            return OTP_DIGITS_REGEX.find(combined)?.groupValues?.getOrNull(1)
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        activeActions.remove(key)
        if (activeCallKeys.remove(key)) {
            ConnectionHub.activeClient?.sendCallEvent(
                callId = key,
                state = "ENDED",
                callerName = "",
                callerNumber = ""
            )
        }
        ConnectionHub.activeClient?.sendNotificationRemoved(key)
    }

    private fun executeAction(notificationKey: String, actionKey: String, replyText: String): Boolean {
        val idx = actionKey.removePrefix("act_").toIntOrNull() ?: return false
        val actions = activeActions[notificationKey]
            ?: runCatching {
                activeNotifications?.firstOrNull { it.key == notificationKey }?.notification?.actions?.toList()
            }.getOrNull()
            ?: return false
        val action = actions.getOrNull(idx) ?: return false
        val remoteInputs = action.remoteInputs
        if (remoteInputs != null && remoteInputs.isNotEmpty() && replyText.isNotEmpty()) {
            val intent = Intent().apply {
                addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
            }
            val results = Bundle()
            for (ri in remoteInputs) {
                results.putCharSequence(ri.resultKey, replyText)
            }
            RemoteInput.addResultsToIntent(remoteInputs, intent, results)
            RemoteInput.setResultsSource(intent, RemoteInput.SOURCE_FREE_FORM_INPUT)
            return sendActionIntent(action, intent)
        }
        return sendActionIntent(action, null)
    }

    private fun sendActionIntent(action: Notification.Action, fillInIntent: Intent?): Boolean {
        val pi = action.actionIntent ?: return false
        val options = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && pi.isActivity) {
            ActivityOptions.makeBasic()
                .setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
                .toBundle()
        } else {
            null
        }
        return runCatching {
            if (options != null) {
                pi.send(this, 0, fillInIntent, null, null, null, options)
            } else {
                pi.send(this, 0, fillInIntent)
            }
        }.onFailure { err ->
            Log.e("TwoWay", "PendingIntent send failed for notification action", err)
        }.isSuccess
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
