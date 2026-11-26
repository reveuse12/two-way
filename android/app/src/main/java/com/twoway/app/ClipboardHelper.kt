package com.twoway.app

import android.content.ClipDescription
import android.os.Build
import java.util.concurrent.ConcurrentHashMap

class ClipboardEchoSuppressor(private val cooldownMs: Long = 2000L) {
    private val recentHashes = ConcurrentHashMap<Long, Long>()

    fun recordInbound(hash: Long, nowMs: Long = System.currentTimeMillis()) {
        recentHashes[hash] = nowMs
    }

    fun shouldSuppressOutbound(hash: Long, nowMs: Long = System.currentTimeMillis()): Boolean {
        recentHashes.entries.removeIf { nowMs - it.value > cooldownMs }
        val recorded = recentHashes[hash] ?: return false
        return (nowMs - recorded) <= cooldownMs
    }

    companion object {
        fun fnv1a64(bytes: ByteArray): Long {
            var hash = -3750763034362895579L // 14695981039346656037UL.toLong()
            for (b in bytes) {
                hash = hash xor (b.toLong() and 0xffL)
                hash *= 1099511628211L
            }
            return hash
        }

        fun fnv1a64(text: String): Long = fnv1a64(text.toByteArray(Charsets.UTF_8))
    }
}

object SensitiveClipboardFilter {
    const val INLINE_IMAGE_LIMIT_BYTES = 256 * 1024

    fun isSensitive(description: ClipDescription?, text: String?): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && description != null) {
            if (description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true) {
                return true
            }
        }
        // Android 12 (API 31-32) heuristic fallback for password-like strings
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU && !text.isNullOrEmpty()) {
            val trimmed = text.trim()
            if (trimmed.length in 8..64 && !trimmed.contains(' ') &&
                trimmed.any { it.isDigit() } && trimmed.any { !it.isLetterOrDigit() } &&
                trimmed.any { it.isUpperCase() }
            ) {
                return true
            }
        }
        return false
    }
}
