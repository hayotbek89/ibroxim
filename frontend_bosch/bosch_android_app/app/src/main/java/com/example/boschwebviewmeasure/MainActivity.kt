package com.example.boschwebviewmeasure

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.content.pm.PackageManager
import android.provider.Settings
import android.util.Base64
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.widget.ArrayAdapter
import android.widget.Toast
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.FileProvider
import com.example.boschwebviewmeasure.databinding.ActivityMainBinding
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import java.io.File

class MainActivity : AppCompatActivity() {
    private lateinit var binding: ActivityMainBinding
    private val uiScope = MainScope()

    private lateinit var bluetooth: BoschBluetoothManager

    private lateinit var permissionLauncher: ActivityResultLauncher<Array<String>>
    private lateinit var takePictureLauncher: ActivityResultLauncher<Uri>

    private var pendingPhotoUri: Uri? = null
    private var lastSelectedDevice: BluetoothDevice? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)

        bluetooth = BoschBluetoothManager(applicationContext)

        permissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { results ->
            val denied = results.filterValues { !it }.keys
            if (denied.isNotEmpty()) {
                Toast.makeText(this, "Permissions denied: ${denied.joinToString()}", Toast.LENGTH_LONG).show()
                AlertDialog.Builder(this)
                    .setTitle("Permissions required")
                    .setMessage("This app needs Bluetooth/Camera permissions to work. Open App Settings and grant them.")
                    .setPositiveButton("Open Settings") { _, _ -> openAppSettings() }
                    .setNegativeButton("Cancel", null)
                    .show()
            }
        }

        takePictureLauncher = registerForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
            val uri = pendingPhotoUri
            if (!ok || uri == null) {
                Toast.makeText(this, "Capture cancelled", Toast.LENGTH_SHORT).show()
                return@registerForActivityResult
            }
            sendImageToWeb(uri)
        }

        setupWebView(binding.webView)

        binding.btnConnect.setOnClickListener {
            if (!bluetooth.isBluetoothSupported()) {
                toast("Bluetooth not supported")
                return@setOnClickListener
            }
            if (!bluetooth.isBluetoothEnabled()) {
                toast("Bluetooth is OFF. Please enable it.")
                openBluetoothSettings()
                return@setOnClickListener
            }
            if (!ensureBluetoothPermissions()) return@setOnClickListener
            showDevicePicker()
        }

        binding.btnCapture.setOnClickListener {
            if (!ensureCameraPermission()) return@setOnClickListener
            captureRoomPhoto()
        }

        binding.btnStart.setOnClickListener {
            if (lastSelectedDevice == null) {
                toast("Select and connect a Bosch device first")
                return@setOnClickListener
            }
            if (!ensureBluetoothPermissions()) return@setOnClickListener
            bluetooth.startMeasurement()
        }

        observeBluetooth()
    }

    override fun onDestroy() {
        super.onDestroy()
        bluetooth.shutdown()
        uiScope.cancel()
    }

    private fun observeBluetooth() {
        uiScope.launch {
            bluetooth.status.collectLatest { toast(it) }
        }
        uiScope.launch {
            bluetooth.measurementsMm.collectLatest { mm ->
                sendMeasurementToWeb(mm)
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun setupWebView(webView: WebView) {
        webView.settings.javaScriptEnabled = true
        webView.settings.domStorageEnabled = true
        webView.settings.allowFileAccess = true
        webView.settings.allowContentAccess = true
        webView.webChromeClient = WebChromeClient()

        webView.addJavascriptInterface(AndroidBridge(), "AndroidBridge")
        webView.loadUrl("file:///android_asset/index.html")
    }

    private inner class AndroidBridge {
        @JavascriptInterface
        fun requestConnect() {
            runOnUiThread { binding.btnConnect.performClick() }
        }
    }

    private fun sendMeasurementToWeb(valueMm: Int) {
        val js = "window.updateMeasure && window.updateMeasure(${valueMm});"
        binding.webView.evaluateJavascript(js, null)
    }

    private fun sendImageToWeb(uri: Uri) {
        try {
            val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            if (bytes == null) {
                toast("Failed to read image")
                return
            }
            val b64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
            val js = "window.setRoomImage && window.setRoomImage('data:image/jpeg;base64,$b64');"
            binding.webView.evaluateJavascript(js, null)
        } catch (e: Exception) {
            toast("Image error: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    private fun requestBluetoothPermissions() {
        val perms = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= 31) {
            perms += Manifest.permission.BLUETOOTH_SCAN
            perms += Manifest.permission.BLUETOOTH_CONNECT
        } else {
            perms += Manifest.permission.ACCESS_FINE_LOCATION
        }
        permissionLauncher.launch(perms.toTypedArray())
    }

    private fun ensureBluetoothPermissions(): Boolean {
        val ok = if (Build.VERSION.SDK_INT >= 31) {
            hasPerm(Manifest.permission.BLUETOOTH_SCAN) && hasPerm(Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            hasPerm(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (!ok) {
            requestBluetoothPermissions()
            toast("Grant Bluetooth permissions and tap again")
        }
        return ok
    }

    private fun ensureCameraPermission(): Boolean {
        val ok = hasPerm(Manifest.permission.CAMERA)
        if (!ok) {
            permissionLauncher.launch(arrayOf(Manifest.permission.CAMERA))
            toast("Grant camera permission and tap again")
        }
        return ok
    }

    private fun hasPerm(perm: String): Boolean {
        return checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED
    }

    @SuppressLint("MissingPermission")
    private fun showDevicePicker() {
        val bonded = bluetooth.getBondedDevices()
        val discovered = LinkedHashMap<String, BluetoothDevice>()

        val items = mutableListOf<String>()
        bonded.forEach { d ->
            val key = "${d.name ?: "Unknown"} (${d.address}) [paired]"
            discovered[key] = d
            items += key
        }

        val adapter = ArrayAdapter(this, android.R.layout.simple_list_item_1, items)

        val dialog = AlertDialog.Builder(this)
            .setTitle("Select Bosch device (Classic)")
            .setAdapter(adapter) { _, which ->
                val key = adapter.getItem(which) ?: return@setAdapter
                val device = discovered[key] ?: return@setAdapter
                lastSelectedDevice = device
                bluetooth.connect(device)
            }
            .setNegativeButton("Cancel", null)
            .setNeutralButton("Scan") { _, _ -> }
            .create()

        var scanCollectorStarted = false
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener {
                items.clear()
                discovered.clear()

                bonded.forEach { d ->
                    val key = "${d.name ?: "Unknown"} (${d.address}) [paired]"
                    discovered[key] = d
                    items += key
                }

                bluetooth.startDiscovery()
                if (!scanCollectorStarted) {
                    scanCollectorStarted = true
                    val job = uiScope.launch {
                        bluetooth.devicesFound.collectLatest { dev ->
                            val key = "${dev.name ?: "Unknown"} (${dev.address})"
                            if (!discovered.containsKey(key)) {
                                discovered[key] = dev
                                items += key
                                adapter.notifyDataSetChanged()
                            }
                        }
                    }
                    dialog.setOnDismissListener {
                        job.cancel()
                        bluetooth.stopDiscovery()
                    }
                }
            }
        }

        if (bonded.isEmpty()) {
            toast("No paired devices. Pair your Bosch device in Android Bluetooth settings first.")
        }

        dialog.show()
    }

    private fun captureRoomPhoto() {
        val photoFile = File(getExternalFilesDir(null), "Pictures/room_${System.currentTimeMillis()}.jpg")
        photoFile.parentFile?.mkdirs()

        val uri = FileProvider.getUriForFile(
            this,
            "${applicationContext.packageName}.fileprovider",
            photoFile
        )
        pendingPhotoUri = uri
        takePictureLauncher.launch(uri)
    }

    private fun openBluetoothSettings() {
        try {
            startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
        } catch (_: Exception) {
        }
    }

    private fun openAppSettings() {
        try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
            startActivity(intent)
        } catch (_: Exception) {
        }
    }

    private fun toast(msg: String) {
        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
    }
}
