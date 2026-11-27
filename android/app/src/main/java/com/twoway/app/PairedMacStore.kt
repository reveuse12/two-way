package com.twoway.app

import android.content.Context

object PairedMacStore {
    private const val PREFS = "twoway_paired_mac"
    private const val KEY_IP = "ip"
    private const val KEY_PORT = "port"
    private const val KEY_SHA = "cert_sha256"

    fun save(context: Context, params: PairingParams) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_IP, params.ip)
            .putInt(KEY_PORT, params.port)
            .putString(KEY_SHA, params.certSha256)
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
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}
