package com.twoway.app

import android.content.Context
import java.util.UUID

data class PairedMacRecord(
    val ip: String,
    val port: Int,
    val certSha256: String,
    val macName: String,
    val lastSeenAt: Long
)

object PairedMacStore {
    private const val PREFS = "twoway_paired_mac"
    private const val KEY_IP = "ip"
    private const val KEY_PORT = "port"
    private const val KEY_SHA = "cert_sha256"
    private const val KEY_DEVICE_ID = "device_id"
    private const val KEY_AUTH_TOKEN = "auth_token"
    private const val KEY_MAC_NAME = "mac_name"
    private const val KEY_LAST_SEEN = "last_seen_at"

    fun getOrCreateDeviceId(context: Context): String {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val existing = prefs.getString(KEY_DEVICE_ID, null)
        if (!existing.isNullOrBlank()) return existing
        val generated = UUID.randomUUID().toString()
        prefs.edit().putString(KEY_DEVICE_ID, generated).apply()
        return generated
    }

    fun saveAuthToken(context: Context, token: String) {
        if (token.isBlank()) return
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_AUTH_TOKEN, token)
            .apply()
    }

    fun loadAuthToken(context: Context): String? =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_AUTH_TOKEN, null)
            ?.takeIf { it.isNotBlank() }

    fun saveMacName(context: Context, name: String) {
        if (name.isBlank()) return
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_MAC_NAME, name)
            .putLong(KEY_LAST_SEEN, System.currentTimeMillis())
            .apply()
    }

    fun loadRecord(context: Context): PairedMacRecord? {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val base = load(context) ?: return null
        val name = prefs.getString(KEY_MAC_NAME, null)?.takeIf { it.isNotBlank() } ?: "MacBook"
        val lastSeen = prefs.getLong(KEY_LAST_SEEN, 0L)
        return PairedMacRecord(
            ip = base.ip,
            port = base.port,
            certSha256 = base.certSha256,
            macName = name,
            lastSeenAt = lastSeen
        )
    }

    fun save(context: Context, params: PairingParams) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_IP, params.ip)
            .putInt(KEY_PORT, params.port)
            .putString(KEY_SHA, params.certSha256)
            .putLong(KEY_LAST_SEEN, System.currentTimeMillis())
            .apply()
    }

    fun load(context: Context): PairingParams? {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ip = prefs.getString(KEY_IP, null) ?: return null
        val port = prefs.getInt(KEY_PORT, 0)
        val sha = prefs.getString(KEY_SHA, null) ?: return null
        if (port !in 1..65535 || sha.length != 64) return null
        return PairingParams(ip = ip, port = port, certSha256 = sha, nonce = "")
    }

    fun clear(context: Context) {
        val deviceId = getOrCreateDeviceId(context)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .clear()
            .putString(KEY_DEVICE_ID, deviceId)
            .apply()
    }
}
