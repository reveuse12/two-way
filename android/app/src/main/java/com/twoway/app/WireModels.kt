package com.twoway.app

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

data class NotificationActionSpec(
    val actionKey: String,
    val title: String,
    val isQuickReply: Boolean
)

data class NotificationEventPayload(
    val notificationKey: String,
    val packageName: String,
    val appName: String,
    val iconHash: String,
    val title: String,
    val body: String,
    val isSensitive: Boolean = false,
    val actions: List<NotificationActionSpec> = emptyList(),
    val postTime: Long = System.currentTimeMillis()
)

data class FileOfferPayload(
    val transferId: String = UUID.randomUUID().toString(),
    val fileName: String,
    val mimeType: String = "application/octet-stream",
    val fileSize: Long,
    val sha256Hash: String,
    val isClipboardImage: Boolean = false
)

object WireCodec {
    fun encodeEnvelope(sequenceId: Long, payloadKey: String, payloadObj: JSONObject): String {
        val root = JSONObject()
        root.put("messageId", UUID.randomUUID().toString())
        root.put("sequenceId", sequenceId)
        root.put("timestamp", System.currentTimeMillis())

        val payload = JSONObject()
        val inner = JSONObject()
        inner.put("_0", payloadObj)
        payload.put(payloadKey, inner)
        root.put("payload", payload)
        return root.toString()
    }

    fun deviceHello(
        sequenceId: Long,
        deviceId: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        pairingNonce: String,
        authToken: String = ""
    ): String {
        val obj = JSONObject().apply {
            put("deviceId", deviceId)
            put("deviceName", deviceName)
            put("osVersion", osVersion)
            put("appVersion", appVersion)
            put("pairingNonce", pairingNonce)
            if (authToken.isNotEmpty()) {
                put("authToken", authToken)
            }
        }
        return encodeEnvelope(sequenceId, "hello", obj)
    }

    fun notificationEvent(sequenceId: Long, event: NotificationEventPayload): String {
        val actionsArr = JSONArray()
        for (a in event.actions) {
            actionsArr.put(JSONObject().apply {
                put("actionKey", a.actionKey)
                put("title", a.title)
                put("isQuickReply", a.isQuickReply)
            })
        }
        val obj = JSONObject().apply {
            put("notificationKey", event.notificationKey)
            put("packageName", event.packageName)
            put("appName", event.appName)
            put("iconHash", event.iconHash)
            put("title", event.title)
            put("body", event.body)
            put("isSensitive", event.isSensitive)
            put("actions", actionsArr)
            put("postTime", event.postTime)
        }
        return encodeEnvelope(sequenceId, "notification", obj)
    }

    fun notificationRemoved(sequenceId: Long, notificationKey: String): String {
        val obj = JSONObject().apply { put("notificationKey", notificationKey) }
        return encodeEnvelope(sequenceId, "notificationRemoved", obj)
    }

    fun iconResponse(sequenceId: Long, packageName: String, iconHash: String, base64Png: String): String {
        val obj = JSONObject().apply {
            put("packageName", packageName)
            put("iconHash", iconHash)
            put("iconPngBase64", base64Png)
        }
        return encodeEnvelope(sequenceId, "iconResponse", obj)
    }

    fun fileOffer(sequenceId: Long, offer: FileOfferPayload): String {
        val obj = JSONObject().apply {
            put("transferId", offer.transferId)
            put("fileName", offer.fileName)
            put("mimeType", offer.mimeType)
            put("fileSize", offer.fileSize)
            put("sha256Hash", offer.sha256Hash)
            put("isClipboardImage", offer.isClipboardImage)
        }
        return encodeEnvelope(sequenceId, "fileOffer", obj)
    }

    fun fileAck(sequenceId: Long, transferId: String, accepted: Boolean, rejectReason: String = ""): String {
        val obj = JSONObject().apply {
            put("transferId", transferId)
            put("accepted", accepted)
            put("rejectReason", rejectReason)
        }
        return encodeEnvelope(sequenceId, "fileAck", obj)
    }

    fun clipboard(sequenceId: Long, text: String, imagePngBase64: String? = null, contentHash: Long): String {
        val obj = JSONObject().apply {
            put("text", text)
            if (imagePngBase64 != null) put("imagePngBase64", imagePngBase64)
            put("contentHash", contentHash)
        }
        return encodeEnvelope(sequenceId, "clipboard", obj)
    }

    fun mediaState(
        sequenceId: Long,
        title: String,
        artist: String,
        isPlaying: Boolean,
        positionMs: Long = 0,
        durationMs: Long? = null,
        artworkBase64: String? = null
    ): String {
        val obj = JSONObject().apply {
            put("command", "STATE")
            put("title", title)
            put("artist", artist)
            put("isPlaying", isPlaying)
            put("positionMs", positionMs)
            if (durationMs != null && durationMs > 0) put("durationMs", durationMs)
            if (!artworkBase64.isNullOrEmpty()) put("artworkBase64", artworkBase64)
        }
        return encodeEnvelope(sequenceId, "media", obj)
    }

    fun remoteInput(sequenceId: Long, action: String, dx: Double = 0.0, dy: Double = 0.0): String {
        val obj = JSONObject().apply {
            put("action", action)
            if (dx != 0.0) put("dx", dx)
            if (dy != 0.0) put("dy", dy)
        }
        return encodeEnvelope(sequenceId, "remoteInput", obj)
    }

    fun screenMirrorState(
        sequenceId: Long,
        isActive: Boolean,
        width: Int = 0,
        height: Int = 0,
        message: String = ""
    ): String {
        val obj = JSONObject().apply {
            put("isActive", isActive)
            put("width", width)
            put("height", height)
            put("message", message)
        }
        return encodeEnvelope(sequenceId, "screenMirrorState", obj)
    }

    fun batteryStatus(sequenceId: Long, levelPercent: Int, isCharging: Boolean, networkType: String): String {
        val obj = JSONObject().apply {
            put("levelPercent", levelPercent)
            put("isCharging", isCharging)
            put("networkType", networkType)
        }
        return encodeEnvelope(sequenceId, "battery", obj)
    }

    fun callEvent(
        sequenceId: Long,
        callId: String,
        state: String,
        callerName: String,
        callerNumber: String = "",
        canAnswer: Boolean = true,
        canDecline: Boolean = true
    ): String {
        val obj = JSONObject().apply {
            put("callId", callId)
            put("state", state)
            put("callerName", callerName)
            put("callerNumber", callerNumber)
            put("canAnswer", canAnswer)
            put("canDecline", canDecline)
        }
        return encodeEnvelope(sequenceId, "callEvent", obj)
    }

    fun syncDigest(sequenceId: Long, activeKeys: List<String>): String {
        val obj = JSONObject().apply {
            put("activeNotificationKeys", JSONArray(activeKeys))
        }
        return encodeEnvelope(sequenceId, "syncDigest", obj)
    }

    fun openUrl(sequenceId: Long, url: String): String {
        val obj = JSONObject().apply {
            put("url", url)
        }
        return encodeEnvelope(sequenceId, "openUrl", obj)
    }

    fun findPhone(sequenceId: Long, durationSeconds: Int = 8): String {
        val obj = JSONObject().apply {
            put("durationSeconds", durationSeconds)
        }
        return encodeEnvelope(sequenceId, "findPhone", obj)
    }

    fun recentPhotosResponse(
        sequenceId: Long,
        photos: JSONArray,
        permissionRequired: Boolean = false
    ): String {
        val obj = JSONObject().apply {
            put("photos", photos)
            put("permissionRequired", permissionRequired)
        }
        return encodeEnvelope(sequenceId, "recentPhotosResponse", obj)
    }

    fun parsePayloadType(json: String): Pair<String, JSONObject>? {
        val root = runCatching { JSONObject(json) }.getOrNull() ?: return null
        val payload = root.optJSONObject("payload") ?: return null
        val key = payload.keys().asSequence().firstOrNull() ?: return null
        val inner = payload.optJSONObject(key)?.optJSONObject("_0") ?: return null
        return key to inner
    }
}
