package com.maclink.android

import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

class MacLinkTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        updateTileState()
    }

    override fun onClick() {
        super.onClick()
        val currentlyActive = MacLinkBackgroundService.isRunning.value || MacLinkClient.isConnected.value
        if (currentlyActive) {
            MacLinkBackgroundService.stop(this)
        } else {
            MacLinkBackgroundService.start(this)
        }
        updateTileState(!currentlyActive)
    }

    private fun updateTileState(forceActive: Boolean? = null) {
        val tile = qsTile ?: return
        val isActive = forceActive ?: (MacLinkBackgroundService.isRunning.value || MacLinkClient.isConnected.value)
        val isConnected = MacLinkClient.isConnected.value

        tile.state = if (isActive) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "Vorssaint Link"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                isConnected -> MacLinkClient.connectedMacName.value.ifEmpty { "Connected" }
                isActive -> "Searching..."
                else -> "Off"
            }
        }
        tile.icon = Icon.createWithResource(this, R.drawable.ic_stat_maclink)
        tile.updateTile()
    }
}
