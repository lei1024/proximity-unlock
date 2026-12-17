package io.github.lei1024.proximitybeacon

import android.util.Log
import rikka.shizuku.ShizukuProvider

/**
 * ShizukuProvider 的替代品。
 *
 * 原版 ShizukuProvider.onCreate() 会自动调 Sui.init()（不 root 的话 Sui 根本用不到），
 * Sui.init 里通过反射调 android.os.ServiceManager.getService —— 在 Android 16 上
 * 这个隐藏 API 可能拿不到，getService 方法引用为 null，之后 invoke 直接 NPE 且没有被 catch，
 * 结果就是 App 一启动（provider 比 Application.onCreate 还早）就闪退。
 *
 * 这里在 super.onCreate() 之前把自动 Sui 初始化关掉，只保留 Shizuku 本身的功能。
 */
class BeaconShizukuProvider : ShizukuProvider() {

    override fun onCreate(): Boolean {
        try {
            ShizukuProvider.disableAutomaticSuiInitialization()
        } catch (_: Throwable) {
        }
        return try {
            super.onCreate()
        } catch (t: Throwable) {
            Log.w("BeaconShizukuProvider", "ShizukuProvider.onCreate failed: $t")
            true
        }
    }
}
