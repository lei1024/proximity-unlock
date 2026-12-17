package io.github.lei1024.proximitybeacon

import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * 快捷设置磁贴：下拉控制中心一键开/关「发送靠近信号」。
 *
 * 点磁贴时系统会把 App 当作「用户操作」临时放行，所以可以直接
 * startForegroundService 拉起 BeaconService（Android 12+ 后台启动限制不适用）。
 */
class BeaconTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        val on = BeaconService.enabledInPrefs(this) || BeaconService.active
        if (on) {
            startService(Intent(this, BeaconService::class.java).setAction(BeaconService.ACTION_STOP))
            KeeperManager.setEnabled(false)
        } else {
            startForegroundService(Intent(this, BeaconService::class.java))
            KeeperManager.setEnabled(true)
        }
        // 状态变化是异步的，稍等一下再刷新磁贴
        Thread.sleep(400)
        refreshTile()
    }

    private fun refreshTile() {
        val tile: Tile = qsTile ?: return
        val on = BeaconService.enabledInPrefs(this) || BeaconService.active
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "靠近解锁"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (on) "正在发送信号" else "已关闭"
        }
        tile.updateTile()
    }
}
