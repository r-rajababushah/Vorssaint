package com.maclink.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.os.Build
import android.os.IBinder
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Localhost-only HTTP/HTTPS (CONNECT) + SOCKS5 TCP relay for carrier-free USB tethering
 * when paired with `adb forward tcp:8767 tcp:8767` from Vorssaint on Mac.
 */
class UsbTetherProxyService : Service() {

    companion object {
        const val PROXY_PORT = 8767
        private const val CHANNEL_ID = "maclink_usb_proxy"
        private const val NOTIF_ID = 2003
        private const val ACTION_STOP = "com.maclink.android.ACTION_STOP_USB_PROXY"

        private val _isRunning = MutableStateFlow(false)
        val isRunning: StateFlow<Boolean> = _isRunning

        fun start(context: Context) {
            try {
                val intent = Intent(context, UsbTetherProxyService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Exception) {}
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, UsbTetherProxyService::class.java))
            } catch (_: Exception) {}
        }
    }

    private val running = AtomicBoolean(false)
    private var serverSocket: ServerSocket? = null
    private var executor: ExecutorService? = null
    private var acceptThread: Thread? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        _isRunning.value = true
        createChannel()
        val notif = buildNotification()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIF_ID, notif)
            }
        } catch (_: Exception) {}

        startProxyServer()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    override fun onDestroy() {
        running.set(false)
        _isRunning.value = false
        try {
            serverSocket?.close()
        } catch (_: Exception) {}
        serverSocket = null
        executor?.shutdownNow()
        executor = null
        acceptThread?.interrupt()
        acceptThread = null
        super.onDestroy()
    }

    private fun startProxyServer() {
        if (!running.compareAndSet(false, true)) return
        val pool = Executors.newCachedThreadPool()
        executor = pool

        acceptThread = Thread {
            try {
                val server = ServerSocket(PROXY_PORT, 64, InetAddress.getByName("127.0.0.1"))
                serverSocket = server
                while (running.get() && !server.isClosed) {
                    val client = server.accept()
                    pool.execute { handleClient(client) }
                }
            } catch (_: Exception) {
            } finally {
                running.set(false)
                _isRunning.value = false
            }
        }.apply {
            name = "VorssaintUsbProxyAccept"
            isDaemon = true
            start()
        }
    }

    private fun handleClient(client: Socket) {
        client.use { sock ->
            try {
                sock.tcpNoDelay = true
                sock.soTimeout = 30000
                val rawIn = BufferedInputStream(sock.getInputStream(), 8192)
                val out = sock.getOutputStream()

                rawIn.mark(4)
                val first = rawIn.read()
                if (first < 0) return
                rawIn.reset()

                if (first == 0x05) {
                    handleSocks5(sock, rawIn, out)
                } else {
                    handleHttpProxy(sock, rawIn, out)
                }
            } catch (_: Exception) {}
        }
    }

    private fun handleSocks5(client: Socket, input: BufferedInputStream, out: OutputStream) {
        val dataIn = DataInputStream(input)
        val ver = dataIn.readUnsignedByte()
        if (ver != 0x05) return
        val nMethods = dataIn.readUnsignedByte()
        val methods = ByteArray(nMethods)
        dataIn.readFully(methods)
        if (!methods.contains(0x00.toByte())) {
            out.write(byteArrayOf(0x05, 0xFF.toByte()))
            out.flush()
            return
        }
        out.write(byteArrayOf(0x05, 0x00))
        out.flush()

        val reqVer = dataIn.readUnsignedByte()
        val cmd = dataIn.readUnsignedByte()
        dataIn.readUnsignedByte() // RSV
        val atyp = dataIn.readUnsignedByte()
        if (reqVer != 0x05 || cmd != 0x01) {
            out.write(byteArrayOf(0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0))
            out.flush()
            return
        }

        val host = when (atyp) {
            0x01 -> {
                val addr = ByteArray(4)
                dataIn.readFully(addr)
                InetAddress.getByAddress(addr).hostAddress ?: return
            }
            0x03 -> {
                val len = dataIn.readUnsignedByte()
                val domain = ByteArray(len)
                dataIn.readFully(domain)
                String(domain, Charsets.UTF_8)
            }
            0x04 -> {
                val addr = ByteArray(16)
                dataIn.readFully(addr)
                InetAddress.getByAddress(addr).hostAddress ?: return
            }
            else -> {
                out.write(byteArrayOf(0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0))
                out.flush()
                return
            }
        }
        val port = dataIn.readUnsignedShort()
        val upstream = try {
            openUpstreamSocket(host, port)
        } catch (_: Exception) {
            out.write(byteArrayOf(0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0))
            out.flush()
            return
        }

        upstream.use { remote ->
            out.write(byteArrayOf(0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0))
            out.flush()
            client.soTimeout = 0
            remote.soTimeout = 0
            relayBidirectional(input, out, remote.getInputStream(), remote.getOutputStream())
        }
    }

    private fun handleHttpProxy(client: Socket, input: BufferedInputStream, out: OutputStream) {
        val headerBytes = readHttpHeaderBlock(input) ?: return
        val headerText = String(headerBytes, Charsets.ISO_8859_1)
        val lines = headerText.split("\r\n")
        if (lines.isEmpty()) return

        val requestParts = lines[0].split(" ")
        if (requestParts.size < 3) return
        val method = requestParts[0].uppercase()
        val target = requestParts[1]
        val version = requestParts[2]

        if (method == "CONNECT") {
            val (host, port) = parseHostPort(target, 443) ?: return
            val upstream = try {
                openUpstreamSocket(host, port)
            } catch (_: Exception) {
                out.write("HTTP/1.1 502 Bad Gateway\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
                out.flush()
                return
            }
            upstream.use { remote ->
                out.write("HTTP/1.1 200 Connection Established\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
                out.flush()
                client.soTimeout = 0
                remote.soTimeout = 0
                relayBidirectional(input, out, remote.getInputStream(), remote.getOutputStream())
            }
            return
        }

        // Plain HTTP proxy request (e.g. GET http://example.com/path HTTP/1.1)
        val uri = try { URI(target) } catch (_: Exception) { null }
        val hostHeader = lines.drop(1)
            .firstOrNull { it.lowercase().startsWith("host:") }
            ?.substringAfter(":")?.trim()
        val rawHost = uri?.host ?: hostHeader ?: return
        val port = when {
            uri != null && uri.port > 0 -> uri.port
            uri == null && hostHeader != null -> parseHostPort(hostHeader, 80)?.second ?: 80
            else -> 80
        }
        val cleanHost = parseHostPort(rawHost, port)?.first ?: rawHost

        val pathPart = buildString {
            val p = uri?.rawPath
            append(if (p.isNullOrEmpty()) "/" else p)
            if (!uri?.rawQuery.isNullOrEmpty()) {
                append("?").append(uri!!.rawQuery)
            }
        }

        val rebuilt = StringBuilder()
        rebuilt.append("$method $pathPart $version\r\n")
        for (line in lines.drop(1)) {
            if (line.isEmpty()) break
            if (line.lowercase().startsWith("proxy-connection:")) continue
            rebuilt.append(line).append("\r\n")
        }
        rebuilt.append("\r\n")

        val upstream = try {
            openUpstreamSocket(cleanHost, port)
        } catch (_: Exception) {
            out.write("HTTP/1.1 502 Bad Gateway\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
            out.flush()
            return
        }

        upstream.use { remote ->
            val remoteOut = remote.getOutputStream()
            remoteOut.write(rebuilt.toString().toByteArray(Charsets.ISO_8859_1))
            remoteOut.flush()
            client.soTimeout = 0
            remote.soTimeout = 0
            relayBidirectional(input, out, remote.getInputStream(), remoteOut)
        }
    }

    private fun readHttpHeaderBlock(input: InputStream): ByteArray? {
        val baos = ByteArrayOutputStream(1024)
        var state = 0
        while (baos.size() < 32768) {
            val b = input.read()
            if (b < 0) return null
            baos.write(b)
            state = when (state) {
                0 -> if (b == '\r'.code) 1 else 0
                1 -> if (b == '\n'.code) 2 else if (b == '\r'.code) 1 else 0
                2 -> if (b == '\r'.code) 3 else 0
                3 -> if (b == '\n'.code) return baos.toByteArray() else if (b == '\r'.code) 1 else 0
                else -> 0
            }
        }
        return null
    }

    private fun parseHostPort(authority: String, defaultPort: Int): Pair<String, Int>? {
        val trimmed = authority.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.startsWith("[")) {
            val closeIdx = trimmed.indexOf(']')
            if (closeIdx <= 1) return null
            val host = trimmed.substring(1, closeIdx)
            val portPart = trimmed.substring(closeIdx + 1)
            val port = if (portPart.startsWith(":")) {
                portPart.substring(1).toIntOrNull() ?: defaultPort
            } else {
                defaultPort
            }
            return host to port
        }
        val colon = trimmed.lastIndexOf(':')
        return if (colon > 0) {
            val host = trimmed.substring(0, colon)
            val port = trimmed.substring(colon + 1).toIntOrNull() ?: defaultPort
            host to port
        } else {
            trimmed to defaultPort
        }
    }

    private fun openUpstreamSocket(host: String, port: Int): Socket {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val activeNetwork = cm?.activeNetwork
        val sock = try {
            activeNetwork?.socketFactory?.createSocket() ?: Socket()
        } catch (_: Exception) {
            Socket()
        }
        sock.tcpNoDelay = true
        sock.connect(InetSocketAddress(host, port), 8000)
        return sock
    }

    private fun relayBidirectional(
        clientIn: InputStream,
        clientOut: OutputStream,
        remoteIn: InputStream,
        remoteOut: OutputStream
    ) {
        val pool = executor ?: return
        val uplink = pool.submit {
            pump(clientIn, remoteOut)
        }
        try {
            pump(remoteIn, clientOut)
        } finally {
            uplink.cancel(true)
        }
    }

    private fun pump(src: InputStream, dst: OutputStream) {
        val buf = ByteArray(8192)
        try {
            while (running.get()) {
                val read = src.read(buf)
                if (read <= 0) break
                dst.write(buf, 0, read)
                dst.flush()
            }
        } catch (_: Exception) {
        } finally {
            try { dst.flush() } catch (_: Exception) {}
        }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "USB Tethering Proxy", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, UsbTetherProxyService::class.java).apply { action = ACTION_STOP },
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_maclink)
            .setContentTitle("Vorssaint USB Proxy")
            .setContentText("Forwarding Android internet over USB (127.0.0.1:$PROXY_PORT)")
            .setOngoing(true)
            .setContentIntent(openIntent)
            .addAction(
                Notification.Action.Builder(
                    null,
                    "Stop",
                    stopIntent
                ).build()
            )
            .build()
    }
}
