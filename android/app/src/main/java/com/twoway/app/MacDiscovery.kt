package com.twoway.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import java.net.Inet4Address
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Discovers TwoWay Mac instances advertising `_twoway._tcp.` on the local Wi-Fi via Android NSD (Bonjour).
 * Holds a Wi-Fi MulticastLock during discovery so mDNS responses are not filtered by Android,
 * and prefers IPv4 addresses so `wss://<ip>:<port>` URLs stay valid across all Android versions.
 */
class MacDiscovery(
    context: Context,
    private val onDiscovered: (ip: String, port: Int) -> Unit
) {
    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val callbackExecutor = Executors.newSingleThreadExecutor()
    private val activeCallbacks = ConcurrentHashMap<String, Any>()
    private var multicastLock: WifiManager.MulticastLock? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    fun start() {
        val mgr = nsdManager ?: return
        if (discoveryListener != null) return

        runCatching {
            val lock = wifiManager?.createMulticastLock("TwoWayNsdLock")?.apply {
                setReferenceCounted(false)
                acquire()
            }
            multicastLock = lock
        }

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
                resolveEndpoint(mgr, serviceInfo)
            }
        }
        discoveryListener = listener
        runCatching {
            mgr.discoverServices("_twoway._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
        }
    }

    fun restart() {
        stop()
        start()
    }

    private fun resolveEndpoint(mgr: NsdManager, serviceInfo: NsdServiceInfo) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val key = serviceInfo.serviceName
            if (activeCallbacks.containsKey(key)) return
            val cb = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                    activeCallbacks.remove(key)
                }

                override fun onServiceUpdated(updatedInfo: NsdServiceInfo) {
                    val ipv4 = updatedInfo.hostAddresses
                        .firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
                        ?.hostAddress
                    val port = updatedInfo.port
                    if (!ipv4.isNullOrBlank() && port in 1..65535) {
                        onDiscovered(ipv4, port)
                    }
                }

                override fun onServiceLost() {}

                override fun onServiceInfoCallbackUnregistered() {
                    activeCallbacks.remove(key)
                }
            }
            activeCallbacks[key] = cb
            runCatching {
                mgr.registerServiceInfoCallback(serviceInfo, callbackExecutor, cb)
            }.onFailure {
                activeCallbacks.remove(key)
            }
        } else {
            @Suppress("DEPRECATION")
            mgr.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    @Suppress("DEPRECATION")
                    val host = resolved.host ?: return
                    val ip = (host as? Inet4Address)?.hostAddress ?: return
                    val port = resolved.port
                    if (!ip.isBlank() && port in 1..65535) {
                        onDiscovered(ip, port)
                    }
                }
            })
        }
    }

    fun stop() {
        val mgr = nsdManager
        val listener = discoveryListener
        discoveryListener = null
        if (mgr != null && listener != null) {
            runCatching { mgr.stopServiceDiscovery(listener) }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && mgr != null) {
            activeCallbacks.values.forEach { cb ->
                @Suppress("UNCHECKED_CAST")
                runCatching { mgr.unregisterServiceInfoCallback(cb as NsdManager.ServiceInfoCallback) }
            }
        }
        activeCallbacks.clear()
        runCatching {
            if (multicastLock?.isHeld == true) multicastLock?.release()
        }
        multicastLock = null
    }
}
