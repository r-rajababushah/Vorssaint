package com.maclink.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

class MacLinkBackgroundService : Service() {

    companion object {
        private const val CHANNEL_ID = "maclink_background"
        private const val NOTIF_ID = 2001

        private val _isRunning = MutableStateFlow(false)
        val isRunning: StateFlow<Boolean> = _isRunning

        fun start(context: Context) {
            try {
                val intent = Intent(context, MacLinkBackgroundService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Exception) {}
        }

        fun stop(context: Context) {
            try {
                MacLinkClient.disconnect()
                context.stopService(Intent(context, MacLinkBackgroundService::class.java))
            } catch (_: Exception) {}
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var reconnectJob: Job? = null
    private var statusJob: Job? = null
    private var clipboardManager: ClipboardManager? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    private val clipListener = ClipboardManager.OnPrimaryClipChangedListener {
        MacLinkClient.sendClipboardIfChanged(this)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        _isRunning.value = true
        createChannel()
        val notif = buildNotification("Searching for Vorssaint on Mac (USB / Wi-Fi / Hotspot)...")
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIF_ID, notif)
            }
        } catch (_: Exception) {
            try {
                startForeground(NOTIF_ID, notif)
            } catch (_: Exception) {}
        }

        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MacLink::BgWakeLock").apply {
                acquire(24 * 60 * 60 * 1000L)
            }
        } catch (_: Exception) {}

        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "MacLink::WifiLock").apply {
                acquire()
            }
        } catch (_: Exception) {}

        MacLinkClient.startDiscovery(this)

        if (MacLinkClient.onScreenStartRequested == null) {
            MacLinkClient.onScreenStartRequested = { quality, host, screenPort ->
                try {
                    val launchIntent = Intent(this, MainActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        putExtra("extra_start_mirror", true)
                        putExtra("extra_quality", quality)
                        putExtra("extra_host", host)
                        putExtra("extra_port", screenPort)
                    }
                    startActivity(launchIntent)
                } catch (_: Exception) {}
            }
        }

        try {
            clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboardManager?.addPrimaryClipChangedListener(clipListener)
        } catch (_: Exception) {}

        statusJob = scope.launch {
            MacLinkClient.statusText.collectLatest { status ->
                try {
                    val mgr = getSystemService(NotificationManager::class.java)
                    mgr.notify(NOTIF_ID, buildNotification(status))
                } catch (_: Exception) {}
            }
        }

        reconnectJob = scope.launch {
            var tick = 0
            while (isActive) {
                if (!MacLinkClient.isConnected.value && !MacLinkClient.isConnecting.value) {
                    MacLinkClient.autoConnectAttempt(this@MacLinkBackgroundService)
                } else if (MacLinkClient.isConnected.value && tick % 2 == 0) {
                    MacLinkClient.sendJson(PacketType.PING, JSONObject())
                }
                tick++
                delay(5000)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        _isRunning.value = false
        try { clipboardManager?.removePrimaryClipChangedListener(clipListener) } catch (_: Exception) {}
        reconnectJob?.cancel()
        statusJob?.cancel()
        try { if (wakeLock?.isHeld == true) wakeLock?.release() } catch (_: Exception) {}
        try { if (wifiLock?.isHeld == true) wifiLock?.release() } catch (_: Exception) {}
    }

    private fun createChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Vorssaint Link Background Sync",
            NotificationManager.IMPORTANCE_LOW
        )
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    private fun buildNotification(text: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java)
        val pi = PendingIntent.getActivity(
            this, 0, openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Vorssaint Link")
            .setContentText(text)
            .setSmallIcon(R.drawable.ic_stat_maclink)
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
    }
}
