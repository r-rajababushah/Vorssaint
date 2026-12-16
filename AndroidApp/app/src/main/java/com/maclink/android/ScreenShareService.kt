package com.maclink.android

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.DisplayMetrics
import android.view.WindowManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean

class ScreenShareService : Service() {

    companion object {
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_HOST = "host"
        const val EXTRA_PORT = "port"
        const val EXTRA_QUALITY = "quality"
        private const val CHANNEL_ID = "maclink_screen_share"
        private const val NOTIF_ID = 1001

        @Volatile
        var activeInstance: ScreenShareService? = null
    }

    fun updateQuality(quality: Int) {
        jpegQuality = quality.coerceIn(20, 95)
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var handlerThread: HandlerThread? = null
    private var screenSocket: Socket? = null
    @Volatile private var screenOut: OutputStream? = null
    @Volatile private var jpegQuality: Int = 70
    @Volatile private var lastFrameTime: Long = 0
    private val isSendingFrame = AtomicBoolean(false)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        activeInstance = this
        createNotificationChannel()
        val notification = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Vorssaint Link — Screen Mirror")
            .setContentText("Sharing screen to your Mac")
            .setSmallIcon(R.drawable.ic_stat_maclink)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIF_ID, notification)
        }

        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED) ?: return START_NOT_STICKY
        val resultData = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(EXTRA_RESULT_DATA)
        } ?: return START_NOT_STICKY

        val host = intent.getStringExtra(EXTRA_HOST) ?: MacLinkClient.currentConnectedHost()
        val port = intent.getIntExtra(EXTRA_PORT, MacLinkClient.DEFAULT_SCREEN_PORT)
        jpegQuality = intent.getIntExtra(EXTRA_QUALITY, 70).coerceIn(30, 95)

        startStreaming(resultCode, resultData, host, port)
        return START_NOT_STICKY
    }

    private fun startStreaming(resultCode: Int, resultData: Intent, host: String, port: Int) {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(metrics)

        val scale = if (metrics.widthPixels > 720) 720.0 / metrics.widthPixels else 1.0
        val width = ((metrics.widthPixels * scale).toInt().coerceAtLeast(360) / 2) * 2
        val height = ((metrics.heightPixels * scale).toInt().coerceAtLeast(640) / 2) * 2

        val projMgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = projMgr.getMediaProjection(resultCode, resultData)
        mediaProjection = projection

        val thread = HandlerThread("ScreenCapture").apply { start() }
        handlerThread = thread
        val handler = Handler(thread.looper)

        // Required on Android 14+ (Samsung F56) BEFORE createVirtualDisplay
        projection.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                stopSelf()
            }
        }, handler)

        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        imageReader = reader

        scope.launch {
            try {
                val sock = Socket()
                sock.connect(InetSocketAddress(host, port), 5000)
                sock.tcpNoDelay = true
                screenSocket = sock
                screenOut = sock.getOutputStream()
            } catch (_: Exception) {
                stopSelf()
            }
        }

        reader.setOnImageAvailableListener({ r ->
            val image = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            val out = screenOut
            val now = System.currentTimeMillis()
            if (out == null || now - lastFrameTime < 35 || !isSendingFrame.compareAndSet(false, true)) {
                image.close()
                return@setOnImageAvailableListener
            }
            lastFrameTime = now

            try {
                val planes = image.planes
                val buffer = planes[0].buffer
                val pixelStride = planes[0].pixelStride
                val rowStride = planes[0].rowStride
                val rowPadding = rowStride - pixelStride * width

                val bitmap = Bitmap.createBitmap(
                    width + rowPadding / pixelStride,
                    height,
                    Bitmap.Config.ARGB_8888
                )
                bitmap.copyPixelsFromBuffer(buffer)
                image.close()

                val cropped = if (rowPadding > 0) {
                    Bitmap.createBitmap(bitmap, 0, 0, width, height).also { bitmap.recycle() }
                } else {
                    bitmap
                }

                scope.launch {
                    try {
                        val baos = ByteArrayOutputStream()
                        cropped.compress(Bitmap.CompressFormat.JPEG, jpegQuality, baos)
                        cropped.recycle()
                        val jpeg = baos.toByteArray()
                        PacketCodec.writeScreenFrame(out, width, height, jpeg)
                    } catch (_: Exception) {
                        stopSelf()
                    } finally {
                        isSendingFrame.set(false)
                    }
                }
            } catch (_: Exception) {
                try { image.close() } catch (_: Exception) {}
                isSendingFrame.set(false)
            }
        }, handler)

        virtualDisplay = projection.createVirtualDisplay(
            "MacLinkDisplay",
            width,
            height,
            metrics.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader.surface,
            null,
            handler
        )
    }

    private fun createNotificationChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Vorssaint Link Screen Mirroring",
            NotificationManager.IMPORTANCE_LOW
        )
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    override fun onDestroy() {
        super.onDestroy()
        if (activeInstance === this) activeInstance = null
        scope.cancel()
        try { virtualDisplay?.release() } catch (_: Exception) {}
        try { imageReader?.close() } catch (_: Exception) {}
        try { mediaProjection?.stop() } catch (_: Exception) {}
        try { handlerThread?.quitSafely() } catch (_: Exception) {}
        try { screenSocket?.close() } catch (_: Exception) {}
    }
}
