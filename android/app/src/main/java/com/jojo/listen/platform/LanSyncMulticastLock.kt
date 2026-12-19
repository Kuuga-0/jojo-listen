package com.jojo.listen.platform

import android.content.Context
import android.net.wifi.WifiManager

/**
 * The `WifiManager.MulticastLock` held whenever JoJo's LAN sync talks mDNS
 * (ADR-0003). Android's Wi-Fi stack filters multicast packets by default, so
 * without this lock the Rust core's mDNS browser never receives
 * `_jojo-sync._tcp` announcements on a real device — peers simply never
 * appear, and sync reports "no peers found" even with the desktop running.
 *
 * Held non-reference-counted (`setReferenceCounted(false)`), acquired around
 * each one-shot `syncNow()` round and for the life of a background listener
 * session, always released on completion or failure. Idempotent: extra
 * acquires/releases are safe, so callers never need to track the state.
 *
 * An interface so the UniFFI bridge stays testable off-device (the host-JVM
 * smoke passes a no-op); [WifiLanSyncMulticastLock] is the real thing. The
 * manifest's `CHANGE_WIFI_MULTICAST_STATE` permission covers it.
 */
interface LanSyncMulticastLock {

    /** Whether this lock currently holds the platform multicast lock. */
    val isHeld: Boolean

    /** Acquire if not already held (idempotent). */
    fun acquire()

    /** Release if held (idempotent). */
    fun release()

    /** Run [block] with the lock held, releasing it on completion/error. */
    fun <T> withHeld(block: () -> T): T {
        acquire()
        return try {
            block()
        } finally {
            release()
        }
    }
}

/** The Android implementation: one shared, non-reference-counted lock. */
class WifiLanSyncMulticastLock(context: Context) : LanSyncMulticastLock {

    private val lock = context.applicationContext
        .getSystemService(WifiManager::class.java)
        ?.createMulticastLock(NAME)
        ?.apply { setReferenceCounted(false) }

    @Volatile
    private var held = false

    override val isHeld: Boolean get() = held

    override fun acquire() {
        if (!held) {
            lock?.acquire()
            held = true
        }
    }

    override fun release() {
        if (held) {
            lock?.release()
            held = false
        }
    }

    private companion object {
        const val NAME = "jojo-listen-mdns"
    }
}
