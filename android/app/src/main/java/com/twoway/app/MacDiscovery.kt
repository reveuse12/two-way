package com.twoway.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.net.Inet4Address

/**
 * Discovers TwoWay Mac instances advertising `_twoway._tcp.` on the local Wi-Fi via Android NSD (Bonjour).
 * Discovered endpoints are still verified against the pinned `cert_sha256` and `authToken` before pairing.
 */
class MacDiscovery(
    context: Context,
    private val onDiscovered: (ip: String, port: Int) -> Unit
) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    fun start() {
        val mgr = nsdManager ?: return
        if (discoveryListener != null) return

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                runCatching { mgr.stopServiceDiscovery(this) }
                discoveryListener = null
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                discoveryListener = null
            }
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.contains("_twoway._tcp")) return
                @Suppress("DEPRECATION")
                mgr.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(resolved: NsdServiceInfo) {
                        @Suppress("DEPRECATION")
                        val host = resolved.host ?: return
                        val ip = if (host is Inet4Address) host.hostAddress else host.hostAddress
                        val port = resolved.port
                        if (!ip.isNullOrBlank() && port in 1..65535) {
                            onDiscovered(ip, port)
                        }
                    }
                })
            }
        }
        discoveryListener = listener
        runCatching {
            mgr.discoverServices("_twoway._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
        }
    }

    fun stop() {
        val mgr = nsdManager ?: return
        val listener = discoveryListener ?: return
        discoveryListener = null
        runCatching { mgr.stopServiceDiscovery(listener) }
    }
}
