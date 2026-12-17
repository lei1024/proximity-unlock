package io.github.lei1024.proximitybeacon

import android.app.Application
import com.google.android.material.color.DynamicColors

class BeaconApp : Application() {
    override fun onCreate() {
        super.onCreate()
        // Android 12+ 用壁纸取色的 Material You 动态配色
        DynamicColors.applyToActivitiesIfAvailable(this)
        // 进程一启动就把 Shizuku 监听注册上（可能在 Activity 之外被拉起）
        try { ShizukuShell.init() } catch (_: Throwable) {}
        // 只要「发送信号」开着，就顺手续上心跳闹钟（进程被闹钟拉起时也走这里）
        if (BeaconService.enabledInPrefs(this)) {
            try { ReviveAlarm.schedule(this) } catch (_: Throwable) {}
        }
    }
}
