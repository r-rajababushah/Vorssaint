package com.maclink.android

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.DataInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

data class DiscoveredMac(
    val name: String,
    val host: String,
    val port: Int
)

object MacLinkClient {
    const val DEFAULT_CONTROL_PORT = 8765
    const val DEFAULT_SCREEN_PORT = 8766

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _isConnected = MutableStateFlow(false)
    val isConnected: StateFlow<Boolean> = _isConnected

    private val _isConnecting = MutableStateFlow(false)
    val isConnecting: StateFlow<Boolean> = _isConnecting

    @Volatile
    private var lastClipboardSentOrReceived: String = ""

    private val _statusText = MutableStateFlow("Not connected")
    val statusText: StateFlow<String> = _statusText

    private val _connectedMacName = MutableStateFlow("")
    val connectedMacName: StateFlow<String> = _connectedMacName

    private val _discoveredMacs = MutableStateFlow<List<DiscoveredMac>>(emptyList())
    val discoveredMacs: StateFlow<List<DiscoveredMac>> = _discoveredMacs

    private val _lastTransferStatus = MutableStateFlow("")
    val lastTransferStatus: StateFlow<String> = _lastTransferStatus

    private var controlSocket: Socket? = null
    private var controlOut: OutputStream? = null
    private var currentHost: String = "127.0.0.1"
    private var currentScreenPort: Int = DEFAULT_SCREEN_PORT

    fun currentConnectedHost(): String = currentHost
    fun currentScreenPort(): Int = currentScreenPort

    private var nsdManager: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    var onScreenStartRequested: ((quality: Int, host: String, screenPort: Int) -> Unit)? = null
    var onScreenStopRequested: (() -> Unit)? = null
    var onScreenQualityChanged: ((quality: Int) -> Unit)? = null

    private data class IncomingFile(
        val fileName: String,
        val totalSize: Long,
        var received: Long,
        val outStream: OutputStream,
        val uri: Uri?
    )

    private val incomingFiles = ConcurrentHashMap<String, IncomingFile>()

    fun startDiscovery(context: Context) {
        stopDiscovery()
        val mgr = context.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager
        nsdManager = mgr
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                if (service.serviceType.contains("_maclink")) {
                    mgr.resolveService(service, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                            val host = serviceInfo.host?.hostAddress ?: return
                            val mac = DiscoveredMac(serviceInfo.serviceName, host, serviceInfo.port)
                            val list = _discoveredMacs.value.toMutableList()
                            if (list.none { it.host == mac.host && it.port == mac.port }) {
                                list.add(mac)
                                _discoveredMacs.value = list
                            }
                        }
                    })
                }
            }
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = listener
        try {
            mgr.discoverServices("_maclink._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {}
    }

    fun stopDiscovery() {
        val mgr = nsdManager ?: return
        val listener = discoveryListener ?: return
        try {
            mgr.stopServiceDiscovery(listener)
        } catch (_: Exception) {}
        discoveryListener = null
    }

    fun connect(
        context: Context,
        host: String,
        controlPort: Int = DEFAULT_CONTROL_PORT,
        screenPort: Int = DEFAULT_SCREEN_PORT,
        pairingPin: String? = null
    ) {
        val appCtx = context.applicationContext
        if (_isConnecting.value) return
        val prefs = appCtx.getSharedPreferences("maclink_prefs", Context.MODE_PRIVATE)
        val effectivePin = pairingPin ?: prefs.getString("last_pin", "")?.trim()
        scope.launch {
            connectBlocking(appCtx, host, controlPort, screenPort, pairingPin = effectivePin)
        }
    }

    suspend fun autoConnectAttempt(context: Context) {
        if (_isConnected.value || _isConnecting.value) return
        val prefs = context.getSharedPreferences("maclink_prefs", Context.MODE_PRIVATE)
        val savedIp = prefs.getString("last_ip", "")?.trim().orEmpty().substringBefore(":")
        val savedPin = prefs.getString("last_pin", "")?.trim()

        val candidates = linkedSetOf<Pair<String, Int>>()
        candidates.add("127.0.0.1" to DEFAULT_CONTROL_PORT)
        if (savedIp.isNotEmpty()) {
            candidates.add(savedIp to DEFAULT_CONTROL_PORT)
        }
        for (mac in _discoveredMacs.value) {
            candidates.add(mac.host to mac.port)
        }

        for ((host, port) in candidates) {
            if (_isConnected.value) return
            val ok = connectBlocking(context.applicationContext, host, port, DEFAULT_SCREEN_PORT, pairingPin = savedPin, silent = true)
            if (ok) return
        }
    }

    fun connectFromQR(context: Context, qrText: String): Boolean {
        val uri = try { Uri.parse(qrText) } catch (_: Exception) { return false }
        if (uri.scheme != "maclink") return false
        val ipsParam = uri.getQueryParameter("ips") ?: return false
        val port = uri.getQueryParameter("port")?.toIntOrNull() ?: DEFAULT_CONTROL_PORT
        val sport = uri.getQueryParameter("sport")?.toIntOrNull() ?: DEFAULT_SCREEN_PORT
        val pin = uri.getQueryParameter("pin")?.trim()
        val ips = ipsParam.split(",").map { it.trim() }.filter { it.isNotEmpty() }
        if (ips.isEmpty()) return false

        val prefs = context.getSharedPreferences("maclink_prefs", Context.MODE_PRIVATE)
        prefs.edit().apply {
            putString("last_ip", ips.first())
            if (!pin.isNullOrEmpty()) putString("last_pin", pin)
        }.apply()

        val appCtx = context.applicationContext
        scope.launch {
            for (ip in ips) {
                val ok = connectBlocking(appCtx, ip, port, sport, pairingPin = pin, silent = false)
                if (ok) {
                    prefs.edit().putString("last_ip", ip).apply()
                    break
                }
            }
        }
        return true
    }

    private fun connectBlocking(
        appCtx: Context,
        host: String,
        controlPort: Int,
        screenPort: Int,
        pairingPin: String? = null,
        silent: Boolean = false
    ): Boolean {
        if (_isConnecting.value) return false
        _isConnecting.value = true
        disconnect()
        if (!silent) {
            _statusText.value = "Connecting to $host:$controlPort..."
        }
        var succeeded = false
        try {
            val socket = Socket()
            socket.connect(InetSocketAddress(host, controlPort), 2500)
            socket.tcpNoDelay = true
            controlSocket = socket
            controlOut = socket.getOutputStream()
            currentHost = host
            currentScreenPort = screenPort
            succeeded = true
            _isConnecting.value = false

            val bm = appCtx.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
            val batLevel = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            val isCharging = bm.isCharging

            val hello = JSONObject().apply {
                put("deviceName", "${Build.MANUFACTURER} ${Build.MODEL}")
                put("platform", "Android ${Build.VERSION.RELEASE}")
                put("appVersion", "1.1")
                put("batteryLevel", batLevel)
                put("isCharging", isCharging)
                if (!pairingPin.isNullOrEmpty()) {
                    put("pairingPin", pairingPin)
                }
            }
            sendJson(PacketType.HELLO, hello)

            val input = DataInputStream(socket.getInputStream())
            while (!socket.isClosed) {
                val packet = PacketCodec.readPacket(input)
                handlePacket(appCtx, packet)
            }
        } catch (e: Exception) {
            if (!silent) {
                _statusText.value = "Disconnected: ${e.message ?: "Connection closed"}"
            }
        } finally {
            _isConnecting.value = false
            _isConnected.value = false
            _connectedMacName.value = ""
        }
        return succeeded
    }

    fun disconnect() {
        try {
            controlSocket?.close()
        } catch (_: Exception) {}
        controlSocket = null
        controlOut = null
        _isConnected.value = false
        onScreenStopRequested?.invoke()
    }

    private fun handlePacket(context: Context, packet: Packet) {
        when (packet.type) {
            PacketType.HELLO_ACK -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                if (json.optBoolean("accepted", false)) {
                    _isConnected.value = true
                    val name = json.optString("deviceName", "Mac")
                    _connectedMacName.value = name
                    _statusText.value = "Connected to $name"
                    MacLinkNotificationService.instance?.syncActiveNotifications()
                } else {
                    val reason = json.optString("reason", "Connection rejected (check PIN)")
                    _statusText.value = reason
                    disconnect()
                }
            }
            PacketType.PONG -> {}
            PacketType.NOTIFICATION_REPLY -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                val key = json.optString("key")
                val replyText = json.optString("replyText")
                MacLinkNotificationService.instance?.replyToNotification(key, replyText)
            }
            PacketType.NOTIFICATION_DISMISS -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                val key = json.optString("key")
                MacLinkNotificationService.instance?.dismissNotification(key)
            }
            PacketType.NOTIFICATION_ACTION -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                val key = json.optString("key")
                val actionIndex = json.optInt("actionIndex", -1)
                if (actionIndex >= 0) {
                    MacLinkNotificationService.instance?.triggerAction(key, actionIndex)
                }
            }
            PacketType.CLIPBOARD_SYNC -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                val text = json.optString("text")
                if (text.isNotEmpty() && text != lastClipboardSentOrReceived) {
                    lastClipboardSentOrReceived = text
                    CoroutineScope(Dispatchers.Main).launch {
                        val cb = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        cb.setPrimaryClip(ClipData.newPlainText("Vorssaint Link", text))
                        _lastTransferStatus.value = "Clipboard synced from Mac"
                    }
                }
            }
            PacketType.FILE_OFFER -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                startReceivingFile(
                    context = context,
                    transferId = json.getString("transferId"),
                    fileName = json.getString("fileName"),
                    fileSize = json.getLong("fileSize"),
                    mimeType = json.optString("mimeType", "application/octet-stream")
                )
            }
            PacketType.FILE_CHUNK -> {
                val buf = ByteBuffer.wrap(packet.payload).order(ByteOrder.BIG_ENDIAN)
                val idLen = buf.int
                val idBytes = ByteArray(idLen)
                buf.get(idBytes)
                val transferId = String(idBytes, Charsets.UTF_8)
                val chunk = ByteArray(buf.remaining())
                buf.get(chunk)
                incomingFiles[transferId]?.let { file ->
                    file.outStream.write(chunk)
                    file.received += chunk.size
                    _lastTransferStatus.value = "Receiving ${file.fileName} (${(file.received * 100 / maxOf(1L, file.totalSize))}%)"
                }
            }
            PacketType.FILE_COMPLETE -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                val transferId = json.getString("transferId")
                incomingFiles.remove(transferId)?.let { file ->
                    try {
                        file.outStream.flush()
                        file.outStream.close()
                    } catch (_: Exception) {}
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && file.uri != null) {
                        val values = ContentValues().apply {
                            put(MediaStore.Downloads.IS_PENDING, 0)
                        }
                        context.contentResolver.update(file.uri, values, null, null)
                    }
                    _lastTransferStatus.value = "Saved ${file.fileName} to Downloads/Vorssaint Link"
                }
            }
            PacketType.SCREEN_CONTROL_CMD -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                when (json.optString("command")) {
                    "START" -> {
                        val quality = json.optInt("quality", 70)
                        onScreenStartRequested?.invoke(quality, currentHost, currentScreenPort)
                    }
                    "QUALITY" -> {
                        val quality = json.optInt("quality", 70)
                        onScreenQualityChanged?.invoke(quality)
                    }
                    "STOP" -> {
                        onScreenStopRequested?.invoke()
                    }
                }
            }
            PacketType.INPUT_TOUCH -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                val action = json.optString("action")
                val x = json.optDouble("x", 0.5)
                val y = json.optDouble("y", 0.5)
                MacLinkAccessibilityService.instance?.handleRemoteTouch(action, x, y)
            }
            PacketType.INPUT_NAV -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                MacLinkAccessibilityService.instance?.handleNavAction(json.optString("action"))
            }
            PacketType.INPUT_TEXT -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                MacLinkAccessibilityService.instance?.handleInputText(json.optString("text"))
            }
            PacketType.TETHER_CONTROL -> {
                val json = JSONObject(String(packet.payload, Charsets.UTF_8))
                when (json.optString("action")) {
                    "open_tether_settings" -> openAndroidTetheringSettings(context)
                    "start_adb_proxy" -> UsbTetherProxyService.start(context)
                    "stop_adb_proxy" -> UsbTetherProxyService.stop(context)
                }
            }
        }
    }

    fun openAndroidTetheringSettings(context: Context) {
        val attempts = listOf(
            Intent().apply {
                setClassName("com.android.settings", "com.android.settings.TetherSettings")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
            Intent("android.settings.TETHER_SETTINGS").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
            Intent(android.provider.Settings.ACTION_WIRELESS_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        )
        for (intent in attempts) {
            try {
                context.startActivity(intent)
                return
            } catch (_: Exception) {}
        }
    }

    private fun startReceivingFile(
        context: Context,
        transferId: String,
        fileName: String,
        fileSize: Long,
        mimeType: String
    ) {
        val safeName = File(fileName).name
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Vorssaint Link")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return
            val stream = context.contentResolver.openOutputStream(uri) ?: return
            incomingFiles[transferId] = IncomingFile(safeName, fileSize, 0L, stream, uri)
        } else {
            val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Vorssaint Link")
            dir.mkdirs()
            val dest = File(dir, safeName)
            incomingFiles[transferId] = IncomingFile(safeName, fileSize, 0L, FileOutputStream(dest), null)
        }
    }

    fun sendFiles(context: Context, uris: List<Uri>) {
        if (!_isConnected.value) {
            _lastTransferStatus.value = "Connect to Mac first"
            return
        }
        val appCtx = context.applicationContext
        scope.launch {
            for (uri in uris) {
                sendSingleUri(appCtx, uri)
            }
        }
    }

    private fun sendSingleUri(context: Context, uri: Uri) {
        val resolver = context.contentResolver
        var fileName = "file_${System.currentTimeMillis()}"
        var fileSize = 0L

        resolver.query(uri, null, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameIdx >= 0) fileName = cursor.getString(nameIdx) ?: fileName
                if (sizeIdx >= 0) fileSize = cursor.getLong(sizeIdx)
            }
        }

        val transferId = UUID.randomUUID().toString()
        val offer = JSONObject().apply {
            put("transferId", transferId)
            put("fileName", fileName)
            put("fileSize", fileSize)
            put("mimeType", resolver.getType(uri) ?: "application/octet-stream")
        }
        sendJson(PacketType.FILE_OFFER, offer)

        val out = controlOut ?: return
        resolver.openInputStream(uri)?.use { input ->
            val buf = ByteArray(65536)
            var sent = 0L
            while (true) {
                val read = input.read(buf)
                if (read <= 0) break
                PacketCodec.writeFileChunk(out, transferId, buf, read)
                sent += read
                if (fileSize > 0) {
                    _lastTransferStatus.value = "Sending $fileName (${sent * 100 / fileSize}%)"
                }
            }
        }

        val complete = JSONObject().apply {
            put("transferId", transferId)
            put("fileName", fileName)
            put("fileSize", fileSize)
        }
        sendJson(PacketType.FILE_COMPLETE, complete)
        _lastTransferStatus.value = "Sent $fileName to Mac"
    }

    fun sendClipboardToMac(context: Context) {
        val cb = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val text = cb.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString() ?: return
        if (text.isEmpty()) return
        lastClipboardSentOrReceived = text
        scope.launch {
            val json = JSONObject().apply {
                put("text", text)
                put("timestamp", System.currentTimeMillis())
            }
            sendJson(PacketType.CLIPBOARD_SYNC, json)
            _lastTransferStatus.value = "Sent clipboard to Mac"
        }
    }

    fun sendClipboardIfChanged(context: Context) {
        if (!_isConnected.value) return
        val cb = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val text = cb.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString() ?: return
        if (text.isEmpty() || text == lastClipboardSentOrReceived) return
        lastClipboardSentOrReceived = text
        scope.launch {
            val json = JSONObject().apply {
                put("text", text)
                put("timestamp", System.currentTimeMillis())
            }
            sendJson(PacketType.CLIPBOARD_SYNC, json)
            _lastTransferStatus.value = "Auto-synced clipboard to Mac"
        }
    }

    fun lockMac() {
        if (!_isConnected.value) {
            _lastTransferStatus.value = "Connect to Mac first"
            return
        }
        sendJson(PacketType.LOCK_MAC, JSONObject())
        _lastTransferStatus.value = "Sent Lock command to MacBook"
    }

    fun sendJson(type: Byte, json: JSONObject) {
        val out = controlOut ?: return
        scope.launch {
            try {
                PacketCodec.writeJson(out, type, json)
            } catch (_: Exception) {}
        }
    }
}
