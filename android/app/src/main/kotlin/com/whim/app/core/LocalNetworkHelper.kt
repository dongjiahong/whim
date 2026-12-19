package com.whim.app.core

import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import java.net.Inet4Address
import java.net.InetAddress

/**
 * Android 17 (API 37+) gates local-network traffic behind ACCESS_LOCAL_NETWORK.
 * Referenced by string literal so older compileSdk versions build cleanly.
 */
object LocalNetworkPermission {
    const val PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"
    const val MIN_API = 37

    fun isRequired(): Boolean = Build.VERSION.SDK_INT >= MIN_API

    fun isGranted(context: Context): Boolean =
        !isRequired() || context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED
}

/**
 * Computes active Wi-Fi/Ethernet IPv4 directed broadcast addresses and local IP via
 * Android ConnectivityManager.getLinkProperties (which remains accessible even when
 * Go's net.Interfaces() is blocked by SELinux on modern Android / HyperOS), and
 * manages WifiManager.MulticastLock so inbound UDP discovery probes are not dropped.
 */
object LocalNetworkHelper {
    private val lockGuard = Any()
    private var multicastLock: WifiManager.MulticastLock? = null

    private fun lanNetworks(cm: ConnectivityManager): List<Network> {
        val ordered = LinkedHashSet<Network>()
        cm.activeNetwork?.let { ordered.add(it) }
        @Suppress("DEPRECATION")
        cm.allNetworks.forEach { ordered.add(it) }
        return ordered.filter { net ->
            val caps = cm.getNetworkCapabilities(net) ?: return@filter false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        }
    }

    fun getWifiBroadcastAddrs(context: Context): List<String> {
        val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return emptyList()
        val result = LinkedHashSet<String>()
        for (net in lanNetworks(cm)) {
            val lp = cm.getLinkProperties(net) ?: continue
            for (linkAddr in lp.linkAddresses) {
                val addr = linkAddr.address as? Inet4Address ?: continue
                if (addr.isLoopbackAddress || addr.isLinkLocalAddress || addr.isAnyLocalAddress) continue
                val prefix = linkAddr.prefixLength
                if (prefix !in 1..30) continue
                val raw = addr.address
                val ipInt = ((raw[0].toInt() and 0xFF) shl 24) or
                    ((raw[1].toInt() and 0xFF) shl 16) or
                    ((raw[2].toInt() and 0xFF) shl 8) or
                    (raw[3].toInt() and 0xFF)
                val mask = (-1 shl (32 - prefix))
                val bcastInt = ipInt or mask.inv()
                val bcastBytes = byteArrayOf(
                    ((bcastInt ushr 24) and 0xFF).toByte(),
                    ((bcastInt ushr 16) and 0xFF).toByte(),
                    ((bcastInt ushr 8) and 0xFF).toByte(),
                    (bcastInt and 0xFF).toByte()
                )
                runCatching { InetAddress.getByAddress(bcastBytes).hostAddress }
                    .getOrNull()
                    ?.takeIf { it.isNotBlank() }
                    ?.let { result.add(it) }
            }
        }
        return result.toList()
    }

    fun getWifiLocalIp(context: Context): String {
        val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return ""
        for (net in lanNetworks(cm)) {
            val lp = cm.getLinkProperties(net) ?: continue
            for (linkAddr in lp.linkAddresses) {
                val addr = linkAddr.address as? Inet4Address ?: continue
                if (addr.isLoopbackAddress || addr.isLinkLocalAddress || addr.isAnyLocalAddress) continue
                val host = addr.hostAddress
                if (!host.isNullOrBlank()) return host
            }
        }
        return ""
    }

    fun acquireMulticastLock(context: Context) {
        synchronized(lockGuard) {
            runCatching {
                val existing = multicastLock
                if (existing != null) {
                    if (!existing.isHeld) existing.acquire()
                    return
                }
                val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    ?: return
                val lock = wm.createMulticastLock("whim_lan_discovery").apply {
                    setReferenceCounted(false)
                    acquire()
                }
                multicastLock = lock
            }
        }
    }

    fun releaseMulticastLock() {
        synchronized(lockGuard) {
            runCatching {
                multicastLock?.let { lock ->
                    if (lock.isHeld) lock.release()
                }
            }
        }
    }
}
