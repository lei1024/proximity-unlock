package io.github.lei1024.proximitybeacon

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.ParcelUuid
import android.util.Log
import java.util.UUID

class BeaconService : Service() {

    companion object {
        const val SERVICE_UUID = "B7A1E000-5C2D-4E9A-9A1B-3F2D7E5B1001"
        const val TAG = "ProximityBeacon"
        const val CHANNEL_ID = "beacon"
        const val NOTIFY_ID = 1
        const val ACTION_STOP = "io.github.lei1024.proximitybeacon.STOP"

        /**
         * Manufacturer data：厂商 ID 用 0xFFFF（Bluetooth SIG 预留的测试用值），
         * 后跟 1 字节电量百分比（0~100；读不到时 0xFF）。
         * Mac 端从 CBAdvertisementDataManufacturerDataKey 里取后两字节。
         */
        const val MANUFACTURER_ID = 0xFFFF

        @Volatile
        var active: Boolean = false
            private set

        /** 用户是否开着「发送信号」（跨进程/重启都记在 SharedPreferences） */
        fun enabledInPrefs(context: Context): Boolean =
            context.getSharedPreferences("beacon", Context.MODE_PRIVATE).getBoolean("enabled", false)

        /** 当前电量百分比（0~100），读不到返回 0xFF */
        fun batteryPercent(context: Context): Int {
            return try {
                val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                    ?: return 0xFF
                val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                if (level < 0 || scale <= 0) 0xFF else (level * 100 / scale).coerceIn(0, 100)
            } catch (_: Throwable) {
                0xFF
            }
        }
    }

    private var advertiser: BluetoothLeAdvertiser? = null
    private var running = false
    private var callback: AdvertiseCallback? = null
    private var watchdog: Handler? = null
    private var advertisedBattery: Int = -1

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            getSharedPreferences("beacon", MODE_PRIVATE).edit().putBoolean("enabled", false).apply()
            ReviveAlarm.cancel(this)
            try { KeeperManager.setEnabled(false) } catch (_: Throwable) {}
            stopBroadcast()
            stopSelf()
            return START_NOT_STICKY
        }
        getSharedPreferences("beacon", MODE_PRIVATE).edit().putBoolean("enabled", true).apply()
        startForeground(NOTIFY_ID, buildNotification("正在发送靠近信号"))
        attemptStart()
        startWatchdog()
        // 心跳闹钟 + 通知 Shizuku 看守同步开关
        ReviveAlarm.schedule(this)
        try { KeeperManager.setEnabled(true) } catch (_: Throwable) {}
        // 被系统杀掉后自动重启
        return START_STICKY
    }

    override fun onDestroy() {
        watchdog?.removeCallbacksAndMessages(null)
        watchdog = null
        stopBroadcast()
        super.onDestroy()
    }

    /** 每 30 秒检查一次：广播掉线就重新拉起来；电量变了就重启广播让新电量生效 */
    private fun startWatchdog() {
        if (watchdog != null) return
        val h = Handler(Looper.getMainLooper())
        watchdog = h
        h.postDelayed(object : Runnable {
            override fun run() {
                if (!running) {
                    Log.i(TAG, "广播未在运行，尝试重启")
                    attemptStart()
                } else {
                    val pct = batteryPercent(this@BeaconService)
                    if (pct != advertisedBattery) {
                        Log.i(TAG, "电量变化: $advertisedBattery -> $pct，重启广播")
                        stopBroadcast()
                        attemptStart()
                    }
                }
                h.postDelayed(this, 30_000)
            }
        }, 30_000)
    }

    private fun createChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        val ch = NotificationChannel(CHANNEL_ID, "靠近信号", NotificationManager.IMPORTANCE_LOW)
        ch.description = "手机持续发送蓝牙靠近信号，供 Mac 自动解锁"
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(text: String): Notification {
        val i = Intent(this, MainActivity::class.java)
        val pi = PendingIntent.getActivity(this, 0, i,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("靠近解锁")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
    }

    private fun hasAdvertisePermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            checkSelfPermission(android.Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun attemptStart() {
        if (running) return
        val manager = getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
        val adapter: BluetoothAdapter? = manager.adapter
        if (adapter == null || !adapter.isEnabled) {
            Log.w(TAG, "蓝牙未开启")
            updateNotification("蓝牙未开启，无法发送信号")
            return
        }
        if (!hasAdvertisePermission()) {
            Log.w(TAG, "缺少蓝牙广播权限")
            updateNotification("请回到 App 授予蓝牙权限")
            return
        }
        advertiser = adapter.bluetoothLeAdvertiser
        if (advertiser == null) {
            Log.w(TAG, "此设备不支持 BLE 广播")
            updateNotification("此设备不支持 BLE 广播")
            return
        }

        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(false)
            .setTimeout(0)
            .build()

        val battery = batteryPercent(this)
        advertisedBattery = battery
        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(UUID.fromString(SERVICE_UUID)))
            .addManufacturerData(
                MANUFACTURER_ID,
                byteArrayOf(battery.toByte())
            )
            .setIncludeDeviceName(false)
            .build()

        val cb = object : AdvertiseCallback() {
            override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
                running = true
                active = true
                Log.i(TAG, "BLE 广播已开始")
                updateNotification("正在发送靠近信号")
            }

            override fun onStartFailure(errorCode: Int) {
                running = false
                active = false
                Log.e(TAG, "BLE 广播失败: $errorCode")
                updateNotification("广播失败（错误码 $errorCode），稍后自动重试")
            }
        }
        callback = cb
        try {
            advertiser?.startAdvertising(settings, data, cb)
        } catch (e: Exception) {
            Log.e(TAG, "startAdvertising 异常: $e")
            callback = null
        }
    }

    private fun stopBroadcast() {
        try {
            callback?.let { advertiser?.stopAdvertising(it) }
        } catch (e: Exception) {
            Log.w(TAG, "停止广播异常: $e")
        }
        callback = null
        running = false
        active = false
    }

    private fun updateNotification(text: String) {
        try {
            val nm = getSystemService(NotificationManager::class.java)
            nm.notify(NOTIFY_ID, buildNotification(text))
        } catch (_: Exception) {}
    }

    fun isRunning(): Boolean = running
}
