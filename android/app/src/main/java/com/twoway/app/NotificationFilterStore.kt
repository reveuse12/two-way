package com.twoway.app

import android.content.Context
import org.json.JSONObject

object NotificationFilterStore {
    private const val PREFS = "twoway_notif_filter"
    private const val KEY_MUTED = "muted_packages"
    private const val KEY_SEEN = "seen_apps_json"
    private const val KEY_MOD_NOTIF = "mod_notifications"
    private const val KEY_MOD_CLIP = "mod_clipboard"
    private const val KEY_MOD_MEDIA = "mod_media_battery"
    private const val KEY_MOD_OTP = "mod_otp_autocopy"

    fun isNotificationsEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_MOD_NOTIF, true)

    fun setNotificationsEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_MOD_NOTIF, enabled).apply()
    }

    fun isClipboardEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_MOD_CLIP, true)

    fun setClipboardEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_MOD_CLIP, enabled).apply()
    }

    fun isMediaBatteryEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_MOD_MEDIA, true)

    fun setMediaBatteryEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_MOD_MEDIA, enabled).apply()
    }

    fun isOtpAutoCopyEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_MOD_OTP, true)

    fun setOtpAutoCopyEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_MOD_OTP, enabled).apply()
    }

    fun isMuted(context: Context, packageName: String): Boolean {
        val muted = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getStringSet(KEY_MUTED, emptySet()) ?: emptySet()
        return muted.contains(packageName)
    }

    fun setMuted(context: Context, packageName: String, muted: Boolean) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val current = prefs.getStringSet(KEY_MUTED, emptySet())?.toMutableSet() ?: mutableSetOf()
        if (muted) current.add(packageName) else current.remove(packageName)
        prefs.edit().putStringSet(KEY_MUTED, current).apply()
    }

    fun recordSeenApp(context: Context, packageName: String, appName: String) {
        if (packageName.isBlank()) return
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_SEEN, "{}") ?: "{}"
        val json = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
        if (json.optString(packageName) != appName) {
            json.put(packageName, appName)
            prefs.edit().putString(KEY_SEEN, json.toString()).apply()
        }
    }

    fun getSeenApps(context: Context): List<Pair<String, String>> {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_SEEN, "{}") ?: "{}"
        val json = runCatching { JSONObject(raw) }.getOrDefault(JSONObject())
        val list = mutableListOf<Pair<String, String>>()
        val keys = json.keys()
        while (keys.hasNext()) {
            val pkg = keys.next()
            list.add(pkg to json.optString(pkg, pkg))
        }
        return list.sortedBy { it.second.lowercase() }
    }
}
