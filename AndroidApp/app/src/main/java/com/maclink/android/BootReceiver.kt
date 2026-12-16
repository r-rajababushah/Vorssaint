package com.maclink.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_BOOT_COMPLETED) {
            // On Android 15+, starting dataSync FGS from BOOT_COMPLETED is restricted;
            // guard cleanly so it never crashes at boot.
            try {
                MacLinkBackgroundService.start(context)
            } catch (_: Exception) {}
        }
    }
}
