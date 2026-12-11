package com.twoway.app

import android.content.Context
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.time.Instant
import java.util.concurrent.TimeUnit

data class AppUpdateInfo(
    val versionTag: String,
    val releaseName: String,
    val downloadUrl: String,
    val releaseNotesUrl: String,
    val publishedAt: String
) {
    val updateKey: String get() = "${versionTag}_$publishedAt"
}

object AppUpdateChecker {
    private const val LATEST_RELEASE_API = "https://api.github.com/repos/reveuse12/two-way/releases?per_page=5"
    private const val PREFS_NAME = "twoway_updates"
    private const val KEY_DISMISSED = "dismissed_update_key"
    private const val SAME_TAG_GRACE_MS = 5 * 60 * 1000L

    private val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(6, TimeUnit.SECONDS)
            .readTimeout(6, TimeUnit.SECONDS)
            .build()
    }

    fun checkLatest(context: Context, onResult: (AppUpdateInfo?) -> Unit) {
        val appCtx = context.applicationContext
        val currentVersion = runCatching {
            appCtx.packageManager.getPackageInfo(appCtx.packageName, 0).versionName.orEmpty()
        }.getOrDefault("")
        val buildEpochMs = runCatching {
            appCtx.getString(R.string.twoway_build_epoch_ms).toLong()
        }.getOrDefault(0L)

        Thread {
            val info = runCatching {
                val req = Request.Builder()
                    .url(LATEST_RELEASE_API)
                    .header("Accept", "application/vnd.github+json")
                    .header("User-Agent", "TwoWay-Android")
                    .build()
                client.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) return@runCatching null
                    val body = resp.body?.string() ?: return@runCatching null
                    parseLatestRelease(body, currentVersion, buildEpochMs)
                }
            }.getOrNull()
            onResult(info)
        }.start()
    }

    fun isDismissed(context: Context, info: AppUpdateInfo): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getString(KEY_DISMISSED, null) == info.updateKey
    }

    fun dismiss(context: Context, info: AppUpdateInfo) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_DISMISSED, info.updateKey)
            .apply()
    }

    internal fun parseLatestRelease(
        json: String,
        currentVersionName: String,
        buildEpochMs: Long
    ): AppUpdateInfo? {
        val trimmed = json.trim()
        val root: JSONObject = if (trimmed.startsWith("[")) {
            val arr = runCatching { org.json.JSONArray(trimmed) }.getOrNull() ?: return null
            var chosen: JSONObject? = null
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                if (!item.optBoolean("draft", false)) {
                    chosen = item
                    break
                }
            }
            chosen ?: return null
        } else {
            runCatching { JSONObject(trimmed) }.getOrNull() ?: return null
        }
        if (root.optBoolean("draft", false)) return null
        val tag = root.optString("tag_name").trim()
        val htmlUrl = root.optString("html_url").trim()
        if (tag.isEmpty() || htmlUrl.isEmpty()) return null

        val assets = root.optJSONArray("assets")
        var apkUrl = ""
        var apkUpdatedAt = ""
        if (assets != null) {
            for (i in 0 until assets.length()) {
                val asset = assets.optJSONObject(i) ?: continue
                val name = asset.optString("name")
                if (name.endsWith(".apk", ignoreCase = true)) {
                    apkUrl = asset.optString("browser_download_url")
                    apkUpdatedAt = asset.optString("updated_at")
                    break
                }
            }
        }
        val effectiveUrl = apkUrl.ifEmpty { htmlUrl }
        val effectiveStamp = apkUpdatedAt.ifEmpty { root.optString("published_at") }

        val newerBySemver = isNewerVersion(tag, currentVersionName)
        val assetEpochMs = runCatching { Instant.parse(effectiveStamp).toEpochMilli() }.getOrDefault(0L)
        val newerByAssetUpload = buildEpochMs > 0L && assetEpochMs > (buildEpochMs + SAME_TAG_GRACE_MS)

        if (!newerBySemver && !newerByAssetUpload) return null

        return AppUpdateInfo(
            versionTag = tag,
            releaseName = root.optString("name").ifBlank { "TwoWay $tag" },
            downloadUrl = effectiveUrl,
            releaseNotesUrl = htmlUrl,
            publishedAt = effectiveStamp
        )
    }

    internal fun isNewerVersion(remoteTag: String, localVersion: String): Boolean {
        val remoteParts = parseNumericParts(remoteTag)
        val localParts = parseNumericParts(localVersion)
        if (remoteParts.isEmpty() || localParts.isEmpty()) return false
        val maxLen = maxOf(remoteParts.size, localParts.size)
        for (i in 0 until maxLen) {
            val r = remoteParts.getOrElse(i) { 0 }
            val l = localParts.getOrElse(i) { 0 }
            if (r > l) return true
            if (r < l) return false
        }
        return false
    }

    private fun parseNumericParts(version: String): List<Int> {
        val core = version.trim().removePrefix("v").removePrefix("V").substringBefore("-")
        if (core.isBlank()) return emptyList()
        return core.split(".").mapNotNull { it.toIntOrNull() }
    }
}
