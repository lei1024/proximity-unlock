package io.github.lei1024.proximitybeacon

import android.os.Handler
import android.os.Looper
import android.util.Log

/**
 * 跑在 Shizuku 的 UserService 进程里的「看守」（shell 身份，uid 2000）。
 *
 * 这个进程由 Shizuku 服务端拉起，不随本 App 的进程死亡。
 * 每 10 秒检查一次：用户开着广播时，用 shell 身份执行
 * `am start-foreground-service -n <pkg>/.BeaconService`。
 * 若服务已经在跑，再次 start 是幂等的（不会多开广播，只会重走 onStartCommand）；
 * 若被划掉/被杀，就在 10 秒内把它拉回来——shell 身份不受
 * 「Android 12+ 后台不能起前台服务」的限制。
 */
class KeeperService : IKeeper.Stub() {

    private val handler = Handler(Looper.getMainLooper())
    @Volatile
    private var enabled = false

    private val loop = object : Runnable {
        override fun run() {
            try {
                if (enabled) {
                    val out = shell(
                        "/system/bin/am start-foreground-service -n $PKG/.BeaconService"
                    )
                    if (out.isNotBlank() && !out.contains("Starting service")) {
                        Log.i(TAG, "keeper: $out")
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "keeper loop: $t")
            }
            handler.postDelayed(this, 10_000)
        }
    }

    init {
        handler.postDelayed(loop, 3000)
    }

    override fun setEnabled(enabled: Boolean) {
        // 注意：不能在这里立刻 post(loop)。onStartCommand 里也会调 setEnabled(true)，
        // 立刻 loop 会 am -> onStartCommand -> setEnabled -> loop 死循环。
        this.enabled = enabled
    }

    override fun isAdvertising(): Boolean = try {
        val out = shell("/system/bin/dumpsys activity services $PKG")
        out.contains("BeaconService")
    } catch (_: Throwable) {
        false
    }

    override fun runShell(command: String): String = shell(command)

    override fun destroy() {
        handler.removeCallbacksAndMessages(null)
        System.exit(0)
    }

    override fun exit() {
        destroy()
    }

    private fun shell(cmd: String): String {
        return try {
            val p = ProcessBuilder("/system/bin/sh", "-c", cmd)
                .redirectErrorStream(true)
                .start()
            val text = p.inputStream.bufferedReader().use { it.readText() }
            p.waitFor()
            text
        } catch (t: Throwable) {
            Log.w(TAG, "shell: $t")
            ""
        }
    }

    companion object {
        const val TAG = "BeaconKeeper"
        const val PKG = "io.github.lei1024.proximitybeacon"
    }
}
