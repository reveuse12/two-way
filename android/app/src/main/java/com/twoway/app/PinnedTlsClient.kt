package com.twoway.app

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

class PinnedLeafTrustManager(private val expectedSha256Hex: String) : X509TrustManager {
    private val normalizedExpected = expectedSha256Hex.lowercase()

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        verifyLeaf(chain)
    }

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        verifyLeaf(chain)
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

    private fun verifyLeaf(chain: Array<out X509Certificate>?) {
        val leaf = chain?.firstOrNull()
            ?: throw CertificateException("Empty certificate chain")
        val actual = sha256Hex(leaf.encoded)
        if (actual != normalizedExpected) {
            throw CertificateException("Pinned cert mismatch: expected=$normalizedExpected actual=$actual")
        }
    }

    companion object {
        fun sha256Hex(bytes: ByteArray): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
            return digest.joinToString("") { "%02x".format(it) }
        }
    }
}

object PinnedTlsClientFactory {
    fun createClient(
        expectedServerSha256: String,
        keyManagers: Array<KeyManager>? = null
    ): OkHttpClient {
        val trustManager = PinnedLeafTrustManager(expectedServerSha256)
        val sslContext = SSLContext.getInstance("TLSv1.3")
        sslContext.init(keyManagers, arrayOf(trustManager), null)

        return OkHttpClient.Builder()
            .sslSocketFactory(sslContext.socketFactory, trustManager)
            // Identity is verified by pinned ECDSA leaf SHA-256 fingerprint rather than DNS hostname
            .hostnameVerifier(HostnameVerifier { _, _ -> true })
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(20, TimeUnit.SECONDS)
            .build()
    }

    fun connectControlWebSocket(
        params: PairingParams,
        onEvent: (String) -> Unit
    ): WebSocket {
        val client = createClient(params.certSha256)
        val request = Request.Builder()
            .url("wss://${params.ip}:${params.port}/ws/control")
            .build()

        return client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                onEvent("Connected via TLS 1.3 (${response.handshake?.tlsVersion})")
                webSocket.send("PING")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                onEvent("Received: $text")
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                onEvent("WebSocket failure: ${t.message}")
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                onEvent("WebSocket closed: $code $reason")
            }
        })
    }
}
