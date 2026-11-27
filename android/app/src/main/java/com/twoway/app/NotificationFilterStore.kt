package com.twoway.app

import android.content.Context
import org.json.JSONObject

object NotificationFilterStore {
    private const val PREFS = "twoway_notif_filter"
    private const val KEY_MUTED = "muted_packages"
    private const val KEY_SEEN = "seen_apps_json"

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
