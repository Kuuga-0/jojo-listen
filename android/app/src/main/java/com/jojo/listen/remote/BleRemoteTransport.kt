package com.jojo.listen.remote

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.util.Log
import androidx.core.content.ContextCompat
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState.Connected
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState.Disconnected
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState.Scanning
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * The seam between the Remote feature and Android's BLE stack — the exact
 * role `PlaybackEngine` plays for Media3. Everything behind it (the Central:
 * `BluetoothLeScanner` + `BluetoothGatt`) is fake-swappable, so
 * `RemoteController` and the whole UI stay JVM-testable and Compose previews
 * run with [NoopBleRemoteTransport].
 *
 * Wire bytes are **not** produced here — the transport moves raw
 * `ByteArray`s and [RemoteProtocol] owns the frozen spec.
 */
interface BleRemoteTransport {

    /** The GATT link's lifecycle, for the Settings status line + the pill. */
    val connectionState: StateFlow<RemoteConnectionState>

    /** Raw CMD notify payloads (deduplicated upstream by seq). */
    val incomingCommands: SharedFlow<ByteArray>

    /**
     * The negotiated ATT payload (`MTU − 3`, default 20) — STATE title
     * truncation respects it.
     */
    val maxPayloadBytes: Int

    /** Begin looking for the advertised `JoJo Remote` service. */
    fun startScan()

    /** Stop looking; state falls back to [Disconnected]. */
    fun stopScan()

    /** Drop the GATT link; a new one opens with [startScan]. */
    fun disconnect()

    /** Queue a STATE write (unchanged STATE is coalesced upstream). */
    fun writeState(bytes: ByteArray)

    /** Queue a FEEDBACK write (never dropped — every pocket pulse matters). */
    fun writeFeedback(bytes: ByteArray)

    /** Final teardown: drop the link and release what the transport owns. */
    fun close()
}

/** The do-nothing stand-in for Compose previews and pure JVM tests. */
class NoopBleRemoteTransport : BleRemoteTransport {

    private val _connectionState = MutableStateFlow<RemoteConnectionState>(Disconnected)
    override val connectionState: StateFlow<RemoteConnectionState> =
        _connectionState.asStateFlow()

    override val incomingCommands: SharedFlow<ByteArray> = MutableSharedFlow()

    override val maxPayloadBytes: Int = RemoteProtocol.DEFAULT_MAX_PAYLOAD_BYTES

    override fun startScan() = Unit
    override fun stopScan() = Unit
    override fun disconnect() = Unit
    override fun writeState(bytes: ByteArray) = Unit
    override fun writeFeedback(bytes: ByteArray) = Unit
    override fun close() = Unit
}

/**
 * The real Central over `BluetoothManager` / `BluetoothAdapter` /
 * `BluetoothLeScanner` / `BluetoothGatt`.
 *
 * The parts Android BLE actually breaks on, handled:
 *  - **Permissions** — BLUETOOTH_SCAN + BLUETOOTH_CONNECT on API 31+,
 *    ACCESS_FINE_LOCATION on 26–30; every entry point re-checks and folds to
 *    a quiet [Disconnected] instead of a SecurityException crash.
 *  - **One GATT operation in flight** — Android allows exactly one; a
 *    lightweight FIFO queue serializes CCCD / STATE / FEEDBACK writes (and
 *    the battery read) so concurrent pushes never collide, coalescing
 *    queued-but-unstarted STATE writes to the freshest snapshot.
 *  - **API 33 write overloads** — `writeCharacteristic(char, bytes, type)` /
 *    `writeDescriptor(descriptor, bytes)` on 33+, the deprecated `setValue`
 *    path below it, and both `onCharacteristicRead` / `onCharacteristicChanged`
 *    signatures handled (an OEM stack may deliver the old one, the new one,
 *    or both — duplicates are absorbed by seq dedup + idempotent battery).
 */
class AndroidBleRemoteTransport(
    private val context: Context,
    scope: CoroutineScope? = null,
    /** Re-scan automatically when an established link drops unexpectedly. */
    private val autoReconnect: Boolean = true,
) : BleRemoteTransport {

    private val adapter: BluetoothAdapter? =
        (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    private val ownScope: CoroutineScope? = scope
    private val transportScope: CoroutineScope =
        scope ?: CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _connectionState = MutableStateFlow<RemoteConnectionState>(Disconnected)
    override val connectionState: StateFlow<RemoteConnectionState> =
        _connectionState.asStateFlow()

    private val _incomingCommands = MutableSharedFlow<ByteArray>(extraBufferCapacity = INCOMING_BUFFER)
    override val incomingCommands: SharedFlow<ByteArray> = _incomingCommands.asSharedFlow()

    /** `MTU − 3` once negotiated; the 20-byte default until then. */
    @Volatile
    private var negotiatedMaxPayloadBytes: Int = RemoteProtocol.DEFAULT_MAX_PAYLOAD_BYTES
    override val maxPayloadBytes: Int
        get() = negotiatedMaxPayloadBytes

    // -- link state (binder threads) ---------------------------------------

    @Volatile
    private var gatt: BluetoothGatt? = null

    @Volatile
    private var scanning = false

    /** True from a user-initiated [disconnect] until the next [startScan]. */
    @Volatile
    private var manualDisconnect = false

    @Volatile
    private var stateCharacteristic: BluetoothGattCharacteristic? = null

    @Volatile
    private var feedbackCharacteristic: BluetoothGattCharacteristic? = null

    // -- the one-in-flight GATT queue ----------------------------------------

    private val queue = ConcurrentLinkedQueue<GattOp>()
    private val opInFlight = AtomicBoolean(false)

    private sealed interface GattOp {
        data class DescriptorWrite(
            val descriptor: BluetoothGattDescriptor,
            val value: ByteArray,
        ) : GattOp

        data class CharacteristicWrite(
            val characteristic: BluetoothGattCharacteristic,
            val bytes: ByteArray,
            val writeType: Int,
        ) : GattOp

        data class CharacteristicRead(
            val characteristic: BluetoothGattCharacteristic,
        ) : GattOp
    }

    // -- Lifecycle -------------------------------------------------------------

    override fun startScan() {
        if (!hasBlePrerequisites()) {
            // Missing permissions / radio: quiet, never a crash. The UI asks
            // for permissions before calling; this is the edge guard.
            _connectionState.value = Disconnected
            return
        }
        manualDisconnect = false
        synchronized(this) {
            if (scanning) return
            scanning = true
        }
        _connectionState.value = Scanning
        val scanner = adapter?.bluetoothLeScanner
        if (scanner == null) {
            scanning = false
            _connectionState.value = Disconnected
            return
        }
        val filters = listOf(
            ScanFilter.Builder()
                .setServiceUuid(ParcelUuid(RemoteProtocol.REMOTE_SERVICE_UUID))
                .build(),
        )
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        try {
            scanner.startScan(filters, settings, scanCallback)
        } catch (error: Exception) {
            // SecurityException on OEM quirks, IllegalStateException when the
            // radio died between the check and the call — both fold quietly.
            Log.w(TAG, "startScan failed", error)
            scanning = false
            _connectionState.value = Disconnected
        }
    }

    override fun stopScan() {
        // "Stop looking" — never disturbs an already-live GATT link.
        val wasScanning = synchronized(this) {
            if (scanning) {
                scanning = false
                true
            } else {
                false
            }
        }
        if (!wasScanning) return
        val scanner = adapter?.bluetoothLeScanner
        if (scanner != null) {
            try {
                scanner.stopScan(scanCallback)
            } catch (error: Exception) {
                Log.w(TAG, "stopScan failed", error)
            }
        }
        _connectionState.value = Disconnected
    }

    override fun disconnect() {
        manualDisconnect = true
        stopScanQuietly()
        closeGattQuietly()
        _connectionState.value = Disconnected
    }

    override fun close() {
        disconnect()
        ownScope?.cancel()
    }

    private fun stopScanQuietly() {
        synchronized(this) {
            if (!scanning) return
            scanning = false
        }
        val scanner = adapter?.bluetoothLeScanner ?: return
        try {
            scanner.stopScan(scanCallback)
        } catch (error: Exception) {
            Log.w(TAG, "stopScan failed", error)
        }
    }

    private fun closeGattQuietly() {
        val current = gatt ?: return
        gatt = null
        stateCharacteristic = null
        feedbackCharacteristic = null
        queue.clear()
        opInFlight.set(false)
        negotiatedMaxPayloadBytes = RemoteProtocol.DEFAULT_MAX_PAYLOAD_BYTES
        try {
            current.disconnect()
            current.close()
        } catch (error: Exception) {
            Log.w(TAG, "gatt close failed", error)
        }
    }

    // -- Writes (queue → single in-flight op) ---------------------------------

    override fun writeState(bytes: ByteArray) {
        val characteristic = stateCharacteristic ?: return // link not ready
        enqueueWrite(characteristic, bytes)
    }

    override fun writeFeedback(bytes: ByteArray) {
        val characteristic = feedbackCharacteristic ?: return
        enqueueWrite(characteristic, bytes)
    }

    private fun enqueueWrite(characteristic: BluetoothGattCharacteristic, bytes: ByteArray) {
        // Coalesce: drop queued-but-unstarted writes on the same lane so a
        // burst of STATE snapshots collapses to the freshest one; FEEDBACK
        // rides its own lane and is never dropped.
        queue.removeAll { op ->
            op is GattOp.CharacteristicWrite && op.characteristic == characteristic
        }
        queue.add(
            GattOp.CharacteristicWrite(
                characteristic = characteristic,
                bytes = bytes,
                writeType = resolveWriteType(characteristic),
            ),
        )
        drainQueue()
    }

    /** Prefer WriteWithoutResponse when the remote declares it (pocket latency). */
    private fun resolveWriteType(characteristic: BluetoothGattCharacteristic): Int {
        val properties = characteristic.properties
        return if (properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE != 0) {
            BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        } else {
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        }
    }

    /** Pumps the queue; the completion callbacks re-enter via [opCompleted]. */
    private fun drainQueue() {
        if (!opInFlight.compareAndSet(false, true)) return
        val currentGatt = gatt ?: run {
            // Link gone: flush the queue and go quiet.
            queue.clear()
            opInFlight.set(false)
            return
        }
        while (true) {
            val op = queue.poll() ?: break
            if (!executeOp(currentGatt, op)) continue // never started → drop it
            return // in flight; the callback re-enters drainQueue()
        }
        opInFlight.set(false)
        // A writer may have raced between the empty poll and the reset; one
        // settled retry closes the gap without ever double-submitting.
        if (queue.isNotEmpty()) drainQueue()
    }

    private fun opCompleted() {
        opInFlight.set(false)
        drainQueue()
    }

    /** @return true when the op was actually submitted to the stack. */
    private fun executeOp(currentGatt: BluetoothGatt, op: GattOp): Boolean = try {
        when (op) {
            is GattOp.DescriptorWrite -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    currentGatt.writeDescriptor(op.descriptor, op.value) == BluetoothStatusCodes.SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    op.descriptor.value = op.value
                    @Suppress("DEPRECATION")
                    currentGatt.writeDescriptor(op.descriptor)
                }
            }
            is GattOp.CharacteristicWrite -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    currentGatt.writeCharacteristic(op.characteristic, op.bytes, op.writeType) ==
                        BluetoothStatusCodes.SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    op.characteristic.writeType = op.writeType
                    @Suppress("DEPRECATION")
                    op.characteristic.value = op.bytes
                    @Suppress("DEPRECATION")
                    currentGatt.writeCharacteristic(op.characteristic)
                }
            }
            is GattOp.CharacteristicRead -> currentGatt.readCharacteristic(op.characteristic)
        }
    } catch (error: Exception) {
        // SecurityException / IllegalStateException on OEM stacks: drop the
        // op rather than wedge the queue.
        Log.w(TAG, "GATT op failed", error)
        false
    }

    // -- Scanning ----------------------------------------------------------------

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            synchronized(this@AndroidBleRemoteTransport) {
                if (!scanning) return
                scanning = false
            }
            try {
                adapter?.bluetoothLeScanner?.stopScan(this)
            } catch (_: Exception) {
            }
            connect(result.device)
        }

        override fun onScanFailed(errorCode: Int) {
            synchronized(this@AndroidBleRemoteTransport) { scanning = false }
            Log.w(TAG, "scan failed: $errorCode")
            _connectionState.value = Disconnected
        }
    }

    private fun connect(device: BluetoothDevice) {
        _connectionState.value = RemoteConnectionState.Connecting
        try {
            closeGattQuietly()
            gatt = device.connectGatt(
                context,
                /* autoConnect = */ false,
                gattCallback,
                BluetoothDevice.TRANSPORT_LE,
            )
        } catch (error: Exception) {
            Log.w(TAG, "connectGatt failed", error)
            _connectionState.value = Disconnected
        }
    }

    // -- The GATT link -------------------------------------------------------------

    private val gattCallback = object : BluetoothGattCallback() {

        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            when (newState) {
                BluetoothProfile.STATE_CONNECTED -> {
                    // Fresh link: negotiate breathing room for the STATE
                    // title (185 → 182 usable bytes), then discover.
                    val requested = try {
                        g.requestMtu(RemoteProtocol.REQUESTED_MTU)
                    } catch (error: Exception) {
                        Log.w(TAG, "requestMtu failed", error)
                        false
                    }
                    if (!requested) discoverServices(g)
                }
                BluetoothProfile.STATE_DISCONNECTED -> handleDisconnected()
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS && mtu > 3) {
                negotiatedMaxPayloadBytes = (mtu - 3).coerceAtLeast(RemoteProtocol.DEFAULT_MAX_PAYLOAD_BYTES)
            }
            discoverServices(g)
        }

        private fun discoverServices(g: BluetoothGatt) {
            try {
                if (!g.discoverServices()) handleDisconnected()
            } catch (error: Exception) {
                Log.w(TAG, "discoverServices failed", error)
                handleDisconnected()
            }
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                handleDisconnected()
                return
            }
            val service = g.getService(RemoteProtocol.REMOTE_SERVICE_UUID)
            val cmd = service?.getCharacteristic(RemoteProtocol.CMD_CHARACTERISTIC_UUID)
            val state = service?.getCharacteristic(RemoteProtocol.STATE_CHARACTERISTIC_UUID)
            val feedback = service?.getCharacteristic(RemoteProtocol.FEEDBACK_CHARACTERISTIC_UUID)
            if (service == null || cmd == null || state == null || feedback == null) {
                // Wrong profile despite the scan filter — fold quietly.
                Log.w(TAG, "JoJo Remote service incomplete; dropping link")
                handleDisconnected()
                return
            }
            stateCharacteristic = state
            feedbackCharacteristic = feedback

            // Arm CMD notifications — the whole point of the link.
            try {
                g.setCharacteristicNotification(cmd, true)
            } catch (error: Exception) {
                Log.w(TAG, "setCharacteristicNotification failed", error)
            }
            enqueueCccdWrite(g, cmd)
            // Optional nicety: live battery % (never fatal if absent).
            val battery = g.getService(RemoteProtocol.BATTERY_SERVICE_UUID)
                ?.getCharacteristic(RemoteProtocol.BATTERY_LEVEL_CHARACTERISTIC_UUID)
            enqueueCccdWrite(g, battery)

            val deviceName = try {
                g.device.name
            } catch (error: SecurityException) {
                null
            } ?: RemoteProtocol.ADVERTISED_NAME
            // Live now: commands flow in; the controller pushes the freshest
            // STATE on this transition once the CCCD settles through the queue.
            _connectionState.value = Connected(deviceName, batteryPercent = null)
        }

        private fun enqueueCccdWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic?) {
            if (characteristic == null) return
            val cccd = characteristic.getDescriptor(RemoteProtocol.CCCD_UUID) ?: return
            try {
                g.setCharacteristicNotification(characteristic, true)
            } catch (_: Exception) {
            }
            queue.add(GattOp.DescriptorWrite(cccd, CCCD_ENABLE_NOTIFICATIONS))
            // One battery read so the pill has a number before the first
            // change-driven notify.
            if (characteristic.uuid == RemoteProtocol.BATTERY_LEVEL_CHARACTERISTIC_UUID) {
                queue.add(GattOp.CharacteristicRead(characteristic))
            }
            drainQueue()
        }

        override fun onDescriptorWrite(
            g: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) {
            opCompleted()
        }

        override fun onCharacteristicWrite(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            opCompleted()
        }

        // -- reads: API 33+ delivers the value; older stacks need getValue() --

        override fun onCharacteristicRead(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int,
        ) {
            if (status == BluetoothGatt.GATT_SUCCESS) onValueReceived(characteristic, value)
            opCompleted()
        }

        @Deprecated("pre-API 33 callback; still delivered on many OEM stacks")
        @Suppress("DEPRECATION")
        override fun onCharacteristicRead(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                characteristic.value?.let { onValueReceived(characteristic, it) }
            }
            opCompleted()
        }

        // -- notifications: same dual-signature story ------------------------

        override fun onCharacteristicChanged(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            onValueReceived(characteristic, value)
        }

        @Deprecated("pre-API 33 callback; still delivered on many OEM stacks")
        @Suppress("DEPRECATION")
        override fun onCharacteristicChanged(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
            characteristic.value?.let { onValueReceived(characteristic, it) }
        }

        private fun onValueReceived(characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            when (characteristic.uuid) {
                RemoteProtocol.CMD_CHARACTERISTIC_UUID ->
                    _incomingCommands.tryEmit(value.copyOf())
                RemoteProtocol.BATTERY_LEVEL_CHARACTERISTIC_UUID ->
                    if (value.isNotEmpty()) {
                        val percent = value[0].toInt() and 0xFF
                        _connectionState.update { state ->
                            if (state is Connected) state.copy(batteryPercent = percent) else state
                        }
                    }
            }
        }

        private fun handleDisconnected() {
            val wasLive = connectionState.value is Connected ||
                connectionState.value is RemoteConnectionState.Connecting
            closeGattQuietly()
            _connectionState.value = Disconnected
            if (wasLive && autoReconnect && !manualDisconnect) {
                // The pocket Remote went out of range (sleep, walk away) —
                // quietly look for it again instead of a re-tap.
                transportScope.launch {
                    delay(RECONNECT_DELAY_MS)
                    if (_connectionState.value == Disconnected && !manualDisconnect) {
                        startScan()
                    }
                }
            }
        }
    }

    // -- Permissions -------------------------------------------------------------

    /**
     * The runtime permissions this transport needs on the current device:
     * SCAN + CONNECT on API 31+, ACCESS_FINE_LOCATION on 26–30 (the legacy
     * scan stack needs location). Empty = all granted.
     */
    fun missingPermissions(): List<String> {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (!granted(Manifest.permission.BLUETOOTH_SCAN)) {
                needed += Manifest.permission.BLUETOOTH_SCAN
            }
            if (!granted(Manifest.permission.BLUETOOTH_CONNECT)) {
                needed += Manifest.permission.BLUETOOTH_CONNECT
            }
        } else {
            if (!granted(Manifest.permission.ACCESS_FINE_LOCATION)) {
                needed += Manifest.permission.ACCESS_FINE_LOCATION
            }
        }
        return needed
    }

    private fun hasBlePrerequisites(): Boolean {
        if (missingPermissions().isNotEmpty()) return false
        return adapter != null && adapter.isEnabled
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    private companion object {
        const val TAG = "JoJoBleRemote"

        /** Room for a burst of notifies while a collector is busy. */
        const val INCOMING_BUFFER = 64

        /** The quiet pause before an auto-rescan. */
        const val RECONNECT_DELAY_MS = 2_000L

        /** CCCD "enable notifications" (the spec's 0x2902, value 01 00). */
        val CCCD_ENABLE_NOTIFICATIONS = byteArrayOf(0x01, 0x00)
    }
}
