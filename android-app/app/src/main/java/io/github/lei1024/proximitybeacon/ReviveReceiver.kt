package io.github.lei1024.proximitybeacon

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import android.util.Log

/**
 * 心跳唤醒：每 5 分钟一次的 exact alarm（setExactAndAllowWhileIdle）。
 *
 * Android 12+ 禁止「后台 App 启动前台服务」，但**精确闹钟触发时**系统会给 App
 * 临时白名单（REASON_ALARM_MANAGER_ALARM_CLOCK），允许它启动前台服务。
 * 所以这是不需要 Shizuku 也能用的兜底：只要进程被拉起，BeaconService 就能回来。
 */
class ReviveReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!BeaconService.enabledInPrefs(context)) return
        if (!BeaconService.active) {
            Log.i(TAG, "心跳触发：BeaconService 不在运行，尝试拉起")
            try {
                val i = Intent(context, BeaconService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(i)
                } else {
                    context.startService(i)
                }
            } catch (t: Throwable) {
                Log.w(TAG, "心跳拉起失败: $t")
            }
        }
        ReviveAlarm.schedule(context)
    }

    companion object {
        const val TAG = "ReviveAlarm"
    }
}

object ReviveAlarm {
    private const val REQUEST_CODE = 0x51F0
    private const val INTERVAL_MS = 5 * 60 * 1000L

    private fun pendingIntent(context: Context): PendingIntent {
        val i = Intent(context, ReviveReceiver::class.java)
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) flags = flags or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getBroadcast(context, REQUEST_CODE, i, flags)
    }

    fun schedule(context: Context) {
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val triggerAt = SystemClock.elapsedRealtime() + INTERVAL_MS
        val pi = pendingIntent(context)
        try {
            am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
        } catch (t: Throwable) {
            // 没给精确闹钟权限就退化成不精确的（仍会触发，只是时间不准）
            try {
                am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
            } catch (_: Throwable) {
            }
        }
    }

    fun cancel(context: Context) {
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        try {
            am.cancel(pendingIntent(context))
        } catch (_: Throwable) {
        }
    }
}
