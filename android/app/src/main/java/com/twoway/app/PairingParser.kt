package com.twoway.app

import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

data class PairingParams(
    val ip: String,
    val port: Int,
    val certSha256: String,
    val nonce: String
)

object PairingParser {
    fun parse(rawUri: String): PairingParams? {
        val uri = runCatching { URI(rawUri.trim()) }.getOrNull() ?: return null
        if (uri.scheme != "twoway" || uri.host != "pair") return null

        val query = uri.rawQuery ?: return null
        val map = query.split("&")
            .mapNotNull { part ->
                val idx = part.indexOf('=')
                if (idx <= 0) null
                else {
                    val k = URLDecoder.decode(part.substring(0, idx), StandardCharsets.UTF_8.name())
                    val v = URLDecoder.decode(part.substring(idx + 1), StandardCharsets.UTF_8.name())
                    k to v
                }
            }.toMap()

        val ip = map["ip"]?.takeIf { it.isNotBlank() } ?: return null
        val port = map["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
        val certSha256 = map["cert_sha256"]?.lowercase()?.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } } ?: return null
        val nonce = map["nonce"]?.takeIf { it.isNotBlank() } ?: return null

        return PairingParams(ip = ip, port = port, certSha256 = certSha256, nonce = nonce)
    }
}
