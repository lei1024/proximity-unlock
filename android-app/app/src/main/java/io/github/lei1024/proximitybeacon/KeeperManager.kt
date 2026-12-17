package io.github.lei1024.proximitybeacon

import android.content.ComponentName
import android.content.ServiceConnection
import android.content.Context
import android.os.IBinder
import android.util.Log
import rikka.shizuku.Shizuku

/**
 * 管理跑在 Shizuku UserService 进程里的"看守"（KeeperService）。
 *
 * 这是「极限保活」：进程是 shell(uid 2000) 身份，由 Shizuku 服务端拉起，
 * 不跟本 App 同生共死。App 被划掉/被杀后，它会用 shell 权限
 * `am start-foreground-service` 把 BeaconService 拉回来。
 */
object KeeperManager {
    private const val TAG = "KeeperManager"

    @Volatile
    var binder: IKeeper? = null
        private set

    @Volatile
    var connected: Boolean = false
        private set

    var onChanged: (() -> Unit)? = null

    private var bound = false
    @Volatile
    private var appContext: Context? = null

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            Log.i(TAG, "Keeper connected")
            binder = if (service != null) IKeeper.Stub.asInterface(service) else null
            connected = binder != null
            // 连接后立刻把开关状态同步过去
            try {
                val ctx = appContext
                binder?.setEnabled(ctx != null && BeaconService.enabledInPrefs(ctx))
            } catch (t: Throwable) {
                Log.w(TAG, "setEnabled: $t")
            }
            onChanged?.invoke()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            Log.i(TAG, "Keeper disconnected")
            binder = null
            connected = false
            // 关键：连接断了要把 bound 清掉，否则再点按钮会被 `if (bound) return` 挡住
            bound = false
            onChanged?.invoke()
        }
    }

    private fun args(context: Context): Shizuku.UserServiceArgs {
        return Shizuku.UserServiceArgs(
            ComponentName(context.packageName, KeeperService::class.java.name)
        )
            .daemon(true)
            .processNameSuffix("keeper")
            .debuggable(false)
            .version(1)
    }

    /** 绑定 Shizuku UserService（需要 Shizuku 已授权） */
    fun start(context: Context) {
        appContext = context.applicationContext
        if (!ShizukuShell.isReady()) {
            Log.i(TAG, "start: Shizuku not ready")
            return
        }
        if (bound && connected) return
        try {
            Log.i(TAG, "bindUserService requested")
            Shizuku.bindUserService(args(context), connection)
            bound = true
        } catch (t: Throwable) {
            Log.w(TAG, "bindUserService failed: $t")
            bound = false
        }
    }

    fun stop(context: Context) {
        if (!bound) return
        try {
            Shizuku.unbindUserService(args(context), connection, false)
        } catch (_: Throwable) {
        }
        bound = false
        connected = false
        binder = null
    }

    fun setEnabled(enabled: Boolean) {
        try {
            binder?.setEnabled(enabled)
        } catch (t: Throwable) {
            Log.w(TAG, "setEnabled: $t")
        }
    }

    fun isAdvertising(): Boolean = try {
        binder?.isAdvertising() ?: false
    } catch (_: Throwable) {
        false
    }
}
