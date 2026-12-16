package com.maclink.android

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.lifecycleScope
import com.google.android.material.card.MaterialCardView
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

class MainActivity : AppCompatActivity() {

    private lateinit var tvStatus: TextView
    private lateinit var tvTransferStatus: TextView
    private lateinit var tvAdbProxyState: TextView
    private lateinit var layoutDiscovered: LinearLayout
    private lateinit var etMacIp: EditText
    private lateinit var etPairingPin: EditText
    private lateinit var btnDisconnect: Button
    private lateinit var btnNotificationAccess: Button
    private lateinit var btnAccessibilityAccess: Button
    private lateinit var btnBatteryOpt: Button

    private var pendingScreenQuality = 70
    private var pendingScreenHost = "127.0.0.1"
    private var pendingScreenPort = MacLinkClient.DEFAULT_SCREEN_PORT

    private val filePickerLauncher = registerForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            MacLinkClient.sendFiles(this, uris)
        }
    }

    private val screenCaptureLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK && result.data != null) {
            val svcIntent = Intent(this, ScreenShareService::class.java).apply {
                putExtra(ScreenShareService.EXTRA_RESULT_CODE, result.resultCode)
                putExtra(ScreenShareService.EXTRA_RESULT_DATA, result.data)
                putExtra(ScreenShareService.EXTRA_HOST, pendingScreenHost)
                putExtra(ScreenShareService.EXTRA_PORT, pendingScreenPort)
                putExtra(ScreenShareService.EXTRA_QUALITY, pendingScreenQuality)
            }
            ContextCompat.startForegroundService(this, svcIntent)
        }
    }

    private val notificationPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { _ -> }

    private val cameraPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            qrScanLauncher.launch(Intent(this, QrScannerActivity::class.java))
        } else {
            Toast.makeText(this, "Camera permission is needed to scan QR code", Toast.LENGTH_SHORT).show()
        }
    }

    private val qrScanLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            val contents = result.data?.getStringExtra("qr_text")
            if (!contents.isNullOrEmpty()) {
                val ok = MacLinkClient.connectFromQR(this, contents)
                if (!ok) {
                    Toast.makeText(this, "Invalid Vorssaint Link QR code", Toast.LENGTH_SHORT).show()
                } else {
                    val scannedPin = getSharedPreferences("maclink_prefs", Context.MODE_PRIVATE)
                        .getString("last_pin", "") ?: ""
                    etPairingPin.setText(scannedPin)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        val rootContainer = findViewById<View>(R.id.rootContainer)
        ViewCompat.setOnApplyWindowInsetsListener(rootContainer) { v, insets ->
            val sysBars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            v.setPadding(sysBars.left, sysBars.top, sysBars.right, sysBars.bottom)
            insets
        }

        tvStatus = findViewById(R.id.tvStatus)
        tvTransferStatus = findViewById(R.id.tvTransferStatus)
        tvAdbProxyState = findViewById(R.id.tvAdbProxyState)
        layoutDiscovered = findViewById(R.id.layoutDiscovered)
        etMacIp = findViewById(R.id.etMacIp)
        etPairingPin = findViewById(R.id.etPairingPin)
        btnDisconnect = findViewById(R.id.btnDisconnect)
        btnNotificationAccess = findViewById(R.id.btnNotificationAccess)
        btnAccessibilityAccess = findViewById(R.id.btnAccessibilityAccess)
        btnBatteryOpt = findViewById(R.id.btnBatteryOpt)

        val prefs = getSharedPreferences("maclink_prefs", Context.MODE_PRIVATE)
        etMacIp.setText(prefs.getString("last_ip", "") ?: "")
        etPairingPin.setText(prefs.getString("last_pin", "") ?: "")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                notificationPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }

        findViewById<Button>(R.id.btnScanQr).setOnClickListener {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                qrScanLauncher.launch(Intent(this, QrScannerActivity::class.java))
            } else {
                cameraPermLauncher.launch(Manifest.permission.CAMERA)
            }
        }

        findViewById<MaterialCardView>(R.id.cardConnectUsb).setOnClickListener {
            MacLinkClient.connect(this, "127.0.0.1")
        }

        findViewById<Button>(R.id.btnConnectIp).setOnClickListener {
            val raw = etMacIp.text.toString().trim()
            val pin = etPairingPin.text.toString().trim()
            if (raw.isNotEmpty()) {
                val parts = raw.split(":")
                val host = parts[0]
                val port = parts.getOrNull(1)?.toIntOrNull() ?: MacLinkClient.DEFAULT_CONTROL_PORT
                prefs.edit().putString("last_ip", raw).putString("last_pin", pin).apply()
                MacLinkClient.connect(this, host, port, pairingPin = pin.ifEmpty { null })
            }
        }

        btnDisconnect.setOnClickListener {
            MacLinkClient.disconnect()
        }

        findViewById<MaterialCardView>(R.id.cardSendFiles).setOnClickListener {
            filePickerLauncher.launch(arrayOf("*/*"))
        }

        findViewById<MaterialCardView>(R.id.cardLockMac).setOnClickListener {
            if (!MacLinkClient.isConnected.value) {
                Toast.makeText(this, "Link to your MacBook first", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            MacLinkClient.lockMac()
        }

        findViewById<MaterialCardView>(R.id.cardSendClipboard).setOnClickListener {
            MacLinkClient.sendClipboardToMac(this)
        }

        findViewById<MaterialCardView>(R.id.cardTetherSettings).setOnClickListener {
            MacLinkClient.openAndroidTetheringSettings(this)
        }

        findViewById<MaterialCardView>(R.id.cardAdbProxy).setOnClickListener {
            if (UsbTetherProxyService.isRunning.value) {
                UsbTetherProxyService.stop(this)
            } else {
                UsbTetherProxyService.start(this)
            }
        }

        btnNotificationAccess.setOnClickListener {
            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        }

        btnAccessibilityAccess.setOnClickListener {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }

        btnBatteryOpt.setOnClickListener {
            try {
                @SuppressLint("BatteryLife")
                val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:$packageName")
                }
                startActivity(intent)
            } catch (_: Exception) {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            }
        }

        MacLinkClient.onScreenStartRequested = { quality, host, screenPort ->
            runOnUiThread {
                requestScreenCapture(quality, host, screenPort)
            }
        }

        MacLinkClient.onScreenStopRequested = {
            stopService(Intent(this, ScreenShareService::class.java))
        }

        MacLinkClient.onScreenQualityChanged = { quality ->
            ScreenShareService.activeInstance?.updateQuality(quality)
        }

        observeState()
        MacLinkBackgroundService.start(this)
        handleShareIntent(intent)
        handleMirrorIntent(intent)
        handleTetherIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShareIntent(intent)
        handleMirrorIntent(intent)
        handleTetherIntent(intent)
    }

    private fun handleTetherIntent(intent: Intent?) {
        val action = intent?.getStringExtra("extra_tether_action") ?: return
        intent.removeExtra("extra_tether_action")
        when (action) {
            "start_adb_proxy" -> UsbTetherProxyService.start(this)
            "stop_adb_proxy" -> UsbTetherProxyService.stop(this)
            "open_tether_settings" -> MacLinkClient.openAndroidTetheringSettings(this)
        }
    }

    private fun handleMirrorIntent(intent: Intent?) {
        if (intent?.getBooleanExtra("extra_start_mirror", false) == true) {
            intent.removeExtra("extra_start_mirror")
            val q = intent.getIntExtra("extra_quality", 70)
            val h = intent.getStringExtra("extra_host") ?: MacLinkClient.currentConnectedHost()
            val p = intent.getIntExtra("extra_port", MacLinkClient.currentScreenPort())
            requestScreenCapture(q, h, p)
        }
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionBadges()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            MacLinkClient.sendClipboardIfChanged(this)
        }
    }

    private fun refreshPermissionBadges() {
        val notifEnabled = NotificationManagerCompat.getEnabledListenerPackages(this).contains(packageName)
        btnNotificationAccess.text = if (notifEnabled) "Notification Sync  ✓ Enabled" else "Notification Sync  (Tap to Enable)"

        val accEnabled = MacLinkAccessibilityService.instance != null
        btnAccessibilityAccess.text = if (accEnabled) "Remote Touch Control  ✓ Enabled" else "Remote Touch Control  (Tap to Enable)"

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        val ignoringBat = pm.isIgnoringBatteryOptimizations(packageName)
        btnBatteryOpt.text = if (ignoringBat) "Background Running  ✓ Unrestricted" else "Allow Background Running (Battery)"
    }

    private fun handleShareIntent(intent: Intent?) {
        intent ?: return
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                if (uri != null) {
                    MacLinkClient.sendFiles(this, listOf(uri))
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                }
                if (!uris.isNullOrEmpty()) {
                    MacLinkClient.sendFiles(this, uris)
                }
            }
        }
    }

    private fun requestScreenCapture(quality: Int, host: String, screenPort: Int) {
        pendingScreenQuality = quality
        pendingScreenHost = host
        pendingScreenPort = screenPort
        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val captureIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            mgr.createScreenCaptureIntent(android.media.projection.MediaProjectionConfig.createConfigForDefaultDisplay())
        } else {
            mgr.createScreenCaptureIntent()
        }
        screenCaptureLauncher.launch(captureIntent)
    }

    private fun observeState() {
        lifecycleScope.launch {
            MacLinkClient.statusText.collectLatest { status ->
                tvStatus.text = status
            }
        }
        lifecycleScope.launch {
            MacLinkClient.isConnected.collectLatest { connected ->
                btnDisconnect.visibility = if (connected) View.VISIBLE else View.GONE
            }
        }
        lifecycleScope.launch {
            MacLinkClient.lastTransferStatus.collectLatest { msg ->
                tvTransferStatus.text = msg
            }
        }
        lifecycleScope.launch {
            UsbTetherProxyService.isRunning.collectLatest { running ->
                tvAdbProxyState.text = if (running) "Active on :8767 (Tap to stop)" else "No-hotspot tunnel"
            }
        }
        lifecycleScope.launch {
            MacLinkClient.discoveredMacs.collectLatest { macs ->
                layoutDiscovered.removeAllViews()
                for (mac in macs) {
                    val btn = Button(this@MainActivity).apply {
                        text = "Connect to ${mac.name} (${mac.host})"
                        setOnClickListener {
                            etMacIp.setText(mac.host)
                            val pin = etPairingPin.text.toString().trim()
                            getSharedPreferences("maclink_prefs", Context.MODE_PRIVATE)
                                .edit().putString("last_pin", pin).apply()
                            MacLinkClient.connect(this@MainActivity, mac.host, mac.port, pairingPin = pin.ifEmpty { null })
                        }
                    }
                    layoutDiscovered.addView(btn)
                }
            }
        }
    }
}
