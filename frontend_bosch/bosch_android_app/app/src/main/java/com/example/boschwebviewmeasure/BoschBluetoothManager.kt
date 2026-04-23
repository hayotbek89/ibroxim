package com.example.boschwebviewmeasure

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothSocket
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.InputStream
import java.util.UUID
import kotlin.math.min

/**
 * REAL Bluetooth Classic RFCOMM manager (SPP UUID).
 *
 * NOTE: Some Bosch laser meters use BLE + proprietary protocol (no RFCOMM/SPP).
 * This implementation is correct for Classic SPP devices that stream measurement data.
 */
class BoschBluetoothManager(
    private val appContext: Context,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _devicesFound = MutableSharedFlow<BluetoothDevice>(extraBufferCapacity = 64)
    val devicesFound: SharedFlow<BluetoothDevice> = _devicesFound

    private val _status = MutableSharedFlow<String>(extraBufferCapacity = 64)
    val status: SharedFlow<String> = _status

    private val _raw = MutableSharedFlow<ByteArray>(extraBufferCapacity = 64)
    val raw: SharedFlow<ByteArray> = _raw

    private val _measurementsMm = MutableSharedFlow<Int>(extraBufferCapacity = 64)
    val measurementsMm: SharedFlow<Int> = _measurementsMm

    private val adapter: BluetoothAdapter? = BluetoothAdapter.getDefaultAdapter()

    private var receiverRegistered = false
    private var socket: BluetoothSocket? = null
    private var input: InputStream? = null

    private var readerJobActive = false
    private var connectedDevice: BluetoothDevice? = null

    // Standard SerialPortService ID
    private val sppUuid: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")

    fun isBluetoothSupported(): Boolean = adapter != null

    fun isBluetoothEnabled(): Boolean = adapter?.isEnabled == true

    @SuppressLint("MissingPermission")
    fun getBondedDevices(): List<BluetoothDevice> {
        val a = adapter ?: return emptyList()
        return a.bondedDevices?.toList().orEmpty()
    }

    @SuppressLint("MissingPermission")
    fun startDiscovery() {
        val a = adapter ?: return
        if (!hasScanPermission()) return

        ensureReceiver()
        a.cancelDiscovery()
        val ok = a.startDiscovery()
        scope.launch { _status.emit(if (ok) "Scanning..." else "Scan failed") }
    }

    @SuppressLint("MissingPermission")
    fun stopDiscovery() {
        val a = adapter ?: return
        if (!hasScanPermission()) return
        a.cancelDiscovery()
    }

    @SuppressLint("MissingPermission")
    fun connect(device: BluetoothDevice) {
        if (!hasConnectPermission()) return

        scope.launch { _status.emit("Connecting to ${device.name ?: device.address}...") }

        scope.launch(Dispatchers.IO) {
            try {
                adapter?.cancelDiscovery()
                closeInternal()
                val s = device.createRfcommSocketToServiceRecord(sppUuid)
                socket = s
                s.connect()
                input = s.inputStream
                connectedDevice = device

                withContext(Dispatchers.Main.immediate) {
                    _status.emit("Connected: ${device.name ?: device.address}")
                }
            } catch (e: Exception) {
                withContext(Dispatchers.Main.immediate) {
                    _status.emit("Connect error: ${e.message ?: e.javaClass.simpleName}")
                }
                scheduleReconnect(device)
            }
        }
    }

    fun startMeasurement() {
        if (socket == null || input == null) {
            scope.launch { _status.emit("Not connected") }
            return
        }
        startReaderLoop()
    }

    fun disconnect() {
        scope.launch { _status.emit("Disconnected") }
        scope.launch(Dispatchers.IO) { closeInternal() }
    }

    fun shutdown() {
        try {
            if (receiverRegistered) {
                appContext.unregisterReceiver(discoveryReceiver)
                receiverRegistered = false
            }
        } catch (_: Exception) {
        }
        scope.cancel()
        closeInternal()
    }

    private fun ensureReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(BluetoothDevice.ACTION_FOUND)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
        }
        appContext.registerReceiver(discoveryReceiver, filter)
        receiverRegistered = true
    }

    private val discoveryReceiver = object : BroadcastReceiver() {
        @SuppressLint("MissingPermission")
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                BluetoothDevice.ACTION_FOUND -> {
                    val device: BluetoothDevice? =
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
                    if (device != null) {
                        _devicesFound.tryEmit(device)
                    }
                }
                BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
                    _status.tryEmit("Scan finished")
                }
            }
        }
    }

    private fun startReaderLoop() {
        if (readerJobActive) return
        readerJobActive = true

        scope.launch(Dispatchers.IO) {
            val buf = ByteArray(1024)
            val deviceForReconnect = connectedDevice
            try {
                while (isActive) {
                    val i = input ?: break
                    val n = i.read(buf)
                    if (n <= 0) break

                    val chunk = buf.copyOf(n)
                    _raw.emit(chunk)

                    // Attempt ASCII extraction: find a number and treat it as mm.
                    // If your Bosch model uses a binary protocol, replace this parser accordingly.
                    val mm = MeasurementParser.tryParseMm(chunk)
                    if (mm != null) _measurementsMm.emit(mm)
                }
            } catch (e: Exception) {
                _status.emit("Read error: ${e.message ?: e.javaClass.simpleName}")
            } finally {
                readerJobActive = false
                closeInternal()
                _status.emit("Disconnected")
                if (deviceForReconnect != null) {
                    scheduleReconnect(deviceForReconnect)
                }
            }
        }
    }

    private fun scheduleReconnect(device: BluetoothDevice) {
        scope.launch(Dispatchers.IO) {
            var attempt = 0
            while (isActive) {
                attempt++
                val backoffMs = min(30_000, 1000 * attempt * attempt)
                _status.emit("Reconnecting in ${backoffMs / 1000}s (attempt $attempt)")
                delay(backoffMs.toLong())
                if (!isBluetoothEnabled()) continue
                try {
                    connect(device)
                    return@launch
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun closeInternal() {
        try { input?.close() } catch (_: Exception) {}
        input = null
        try { socket?.close() } catch (_: Exception) {}
        socket = null
        connectedDevice = null
    }

    private fun hasConnectPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= 31) {
            appContext.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun hasScanPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= 31) {
            appContext.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
        } else {
            appContext.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        }
    }
}

private object MeasurementParser {
    private val withUnit = Regex("""(\d+(?:\.\d+)?)\s*(mm|cm|m)\b""", RegexOption.IGNORE_CASE)
    private val digitsOnly = Regex("""(\d{2,6})""")

    fun tryParseMm(bytes: ByteArray): Int? {
        val text = bytes.toString(Charsets.US_ASCII)
        val m1 = withUnit.find(text)
        val v = if (m1 != null) {
            val num = m1.groupValues[1].toDoubleOrNull() ?: return null
            when (m1.groupValues[2].lowercase()) {
                "mm" -> num
                "cm" -> num * 10.0
                "m" -> num * 1000.0
                else -> return null
            }
        } else {
            val m2 = digitsOnly.find(text) ?: return null
            (m2.groupValues[1].toIntOrNull() ?: return null).toDouble()
        }

        val mm = v.toInt()
        // Guardrail: plausible mm range
        if (mm < 10 || mm > 200_000) return null
        return mm
    }
}
