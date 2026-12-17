package io.github.lei1024.proximitybeacon

import android.content.pm.PackageManager
import rikka.shizuku.Shizuku

/**
 * Shizuku 状态封装。
 *
 * Shizuku 用 adb（shell, uid 2000）或 root 身份运行一个常驻服务，
 * 其他 App 通过它拿到 shell 权限：可以执行 shell 命令、也能起一个
 * 以 shell 身份运行的守护进程（见 KeeperService）。
 */
object ShizukuShell {
    const val REQUEST_CODE = 4242
    const val SHIZUKU_PKG = "moe.shizuku.privileged.api"

    @Volatile
    private var registered = false

    @Volatile
    var binderAlive: Boolean = false
        private set

    @Volatile
    var permissionGranted: Boolean = false
        private set

    /** 状态真正发生变化时才回调 */
    var onChanged: (() -> Unit)? = null

    fun init() {
        if (!registered) {
            registered = true
            try {
                Shizuku.addBinderReceivedListenerSticky { refresh() }
                Shizuku.addBinderDeadListener { refresh() }
                Shizuku.addRequestPermissionResultListener { _, _ -> refresh() }
            } catch (_: Throwable) {
                registered = false
            }
        }
        refresh()
    }

    /**
     * 重新读取 Shizuku 状态。**只有状态真的变了才会调 onChanged**，
     * 这样在 UI 刷新里调 isReady()/isBinderAlive() 不会形成回调循环。
     */
    fun refresh() {
        val wasAlive = binderAlive
        val wasGranted = permissionGranted
        try {
            binderAlive = Shizuku.pingBinder()
            permissionGranted =
                binderAlive && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        } catch (_: Throwable) {
            binderAlive = false
            permissionGranted = false
        }
        if (wasAlive != binderAlive || wasGranted != permissionGranted) {
            try { onChanged?.invoke() } catch (_: Throwable) {}
        }
    }

    /** 纯读，不触发任何回调（UI 刷新用） */
    fun isBinderAlive(): Boolean = binderAlive

    /** 纯读，不触发任何回调（UI 刷新用） */
    fun isReady(): Boolean = binderAlive && permissionGranted

    /** 请 Shizuku 弹授权框（用户点「允许」后 permissionGranted 变 true） */
    fun requestPermission() {
        try {
            if (!binderAlive) return
            if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
                refresh()
                return
            }
            Shizuku.requestPermission(REQUEST_CODE)
        } catch (_: Throwable) {
        }
    }
}
