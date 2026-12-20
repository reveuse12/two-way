package com.twoway.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket

data class NearbyMac(
    val ip: String,
    val port: Int,
    val name: String,
    val fingerprint: String
)

/**
 * Discovers TwoWay Mac instances advertising `_twoway._tcp.` on the local Wi-Fi via Android NSD (Bonjour).
 * Holds a Wi-Fi MulticastLock during discovery so mDNS responses are not filtered by Android,
 * and prefers IPv4 addresses so `wss://<ip>:<port>` URLs stay valid across all Android versions.
 */
class MacDiscovery(
    context: Context,
    private val onMacFound: ((NearbyMac) -> Unit)? = null,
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
                    val v4s = updatedInfo.hostAddresses
                        .filterIsInstance<Inet4Address>()
                        .filter { !it.isLoopbackAddress && !it.isLinkLocalAddress }
                    val ipv4 = (v4s.firstOrNull { it.isSiteLocalAddress } ?: v4s.firstOrNull())?.hostAddress
                    val port = updatedInfo.port
                    if (!ipv4.isNullOrBlank() && port in 1..65535) {
                        onDiscovered(ipv4, port)
                        emitNearbyMac(updatedInfo, ipv4, port)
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
                        emitNearbyMac(resolved, ip, port)
                    }
                }
            })
        }
    }

    private fun emitNearbyMac(info: NsdServiceInfo, ip: String, port: Int) {
        val cb = onMacFound ?: return
        val attrs = runCatching { info.attributes }.getOrNull().orEmpty()
        val fp = attrs["fp"]?.let { String(it, Charsets.UTF_8).trim() }.orEmpty()
        val name = attrs["name"]?.let { String(it, Charsets.UTF_8).trim() }
            ?.takeIf { it.isNotEmpty() }
            ?: info.serviceName.ifBlank { "TwoWay Mac" }
        cb(NearbyMac(ip = ip, port = port, name = name, fingerprint = fp))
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

/**
 * Process-wide singleton coordinator so MainActivity and SyncForegroundService
 * share one NSD browser and MulticastLock instead of running duplicate scans.
 */
object MacDiscoveryHub {
    private var discovery: MacDiscovery? = null
    private var probeScheduler: ScheduledExecutorService? = null
    private val isProbing = AtomicBoolean(false)
    @Volatile var latestNearbyMac: NearbyMac? = null
        private set
    @Volatile var onNearbyMacChanged: ((NearbyMac?) -> Unit)? = null

    @Synchronized
    fun ensureStarted(context: Context) {
        val appCtx = context.applicationContext
        if (discovery == null) {
            val instance = MacDiscovery(
                context = appCtx,
                onMacFound = { mac ->
                    latestNearbyMac = mac
                    onNearbyMacChanged?.invoke(mac)
                },
                onDiscovered = { ip, port ->
                    if (PairedMacStore.load(appCtx) != null) {
                        ConnectionHub.activeClient?.updateEndpoint(ip, port)
                    }
                }
            )
            instance.start()
            discovery = instance
        }
        if (probeScheduler == null) {
            val sched = Executors.newSingleThreadScheduledExecutor()
            sched.scheduleWithFixedDelay({
                probeHotspotAndLanIfDisconnected(appCtx)
            }, 1L, 10L, TimeUnit.SECONDS)
            probeScheduler = sched
        }
    }

    @Synchronized
    fun restart() {
        discovery?.restart()
    }

    @Synchronized
    fun stop() {
        discovery?.stop()
        discovery = null
        probeScheduler?.shutdownNow()
        probeScheduler = null
        latestNearbyMac = null
        onNearbyMacChanged?.invoke(null)
    }

    private fun probeHotspotAndLanIfDisconnected(context: Context) {
        val client = ConnectionHub.activeClient
        if (client != null && client.isConnected) return
        val saved = PairedMacStore.load(context) ?: return
        if (!isProbing.compareAndSet(false, true)) return

        try {
            val localAddresses = collectLocalLanAndHotspotIPv4s()
            if (localAddresses.isEmpty()) return

            val candidates = LinkedHashSet<String>()
            for ((_, selfIp) in localAddresses) {
                val prefix = subnetPrefix24(selfIp) ?: continue
                for (host in 1..254) {
                    val candidate = "$prefix.$host"
                    if (candidate != selfIp) candidates.add(candidate)
                }
            }
            if (candidates.isEmpty()) return

            val pool = Executors.newFixedThreadPool(32)
            val matchedIp = AtomicReference<String?>(null)
            try {
                val futures = candidates.map { ip ->
                    pool.submit {
                        if (matchedIp.get() != null) return@submit
                        if (verifyPinnedEndpoint(ip, saved.port, saved.certSha256)) {
                            matchedIp.compareAndSet(null, ip)
                        }
                    }
                }
                for (f in futures) {
                    if (matchedIp.get() != null) break
                    runCatching { f.get(3, TimeUnit.SECONDS) }
                }
            } finally {
                pool.shutdownNow()
            }

            matchedIp.get()?.let { foundIp ->
                ConnectionHub.activeClient?.updateEndpoint(foundIp, saved.port)
            }
        } finally {
            isProbing.set(false)
        }
    }

    internal fun subnetPrefix24(ip: String): String? {
        val parts = ip.split(".")
        if (parts.size != 4) return null
        return "${parts[0]}.${parts[1]}.${parts[2]}"
    }

    internal fun collectLocalLanAndHotspotIPv4s(): List<Pair<String, String>> {
        val result = mutableListOf<Pair<String, String>>()
        val ifaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return result
        while (ifaces.hasMoreElements()) {
            val iface = ifaces.nextElement()
            val name = iface.name.lowercase()
            if (!iface.isUp || iface.isLoopback) continue
            // Skip cellular data interfaces (rmnet*, ccmni*, pdp*, etc.)
            if (name.startsWith("rmnet") || name.startsWith("ccmni") || name.startsWith("pdp")) continue
            val addrs = iface.inetAddresses
            while (addrs.hasMoreElements()) {
                val addr = addrs.nextElement()
                if (addr is Inet4Address && !addr.isLoopbackAddress && !addr.isLinkLocalAddress && addr.isSiteLocalAddress) {
                    addr.hostAddress?.let { result.add(name to it) }
                }
            }
        }
        return result
    }

    private fun verifyPinnedEndpoint(ip: String, port: Int, expectedSha256: String): Boolean {
        return runCatching {
            Socket().use { raw ->
                raw.connect(InetSocketAddress(ip, port), 180)
                val trustManager = PinnedLeafTrustManager(expectedSha256)
                val sslCtx = SSLContext.getInstance("TLSv1.3")
                sslCtx.init(null, arrayOf(trustManager), null)
                val ssl = sslCtx.socketFactory.createSocket(raw, ip, port, true) as SSLSocket
                ssl.soTimeout = 450
                ssl.startHandshake()
                ssl.close()
                true
            }
        }.getOrDefault(false)
    }
}
