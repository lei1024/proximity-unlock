package io.github.lei1024.proximitybeacon

import android.Manifest
import android.app.ActivityManager
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.View
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.google.android.material.button.MaterialButton

class MainActivity : AppCompatActivity() {

    private lateinit var statusDot: View
    private lateinit var statusTitle: TextView
    private lateinit var statusSub: TextView
    private lateinit var btValue: TextView
    private lateinit var permValue: TextView
    private lateinit var svcValue: TextView
    private lateinit var keeperValue: TextView
    private lateinit var toggleButton: MaterialButton
    private lateinit var shizukuButton: MaterialButton

    private val requiredPerms: Array<String>
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                Manifest.permission.BLUETOOTH_ADVERTISE,
                Manifest.permission.BLUETOOTH_CONNECT,
                Manifest.permission.POST_NOTIFICATIONS
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(
                Manifest.permission.BLUETOOTH_ADVERTISE,
                Manifest.permission.BLUETOOTH_CONNECT
            )
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        // Android 15+ 强制 edge-to-edge：给状态栏、导航栏、挖孔留安全区，否则顶部文字会被挡住
        val scroll = findViewById<View>(R.id.scroll)
        val content = findViewById<View>(R.id.content)
        val baseTop = content.paddingTop
        val baseBottom = content.paddingBottom
        ViewCompat.setOnApplyWindowInsetsListener(scroll) { _, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or
                    WindowInsetsCompat.Type.displayCutout()
            )
            content.setPadding(
                content.paddingLeft,
                baseTop + bars.top,
                content.paddingRight,
                baseBottom + bars.bottom
            )
            insets
        }

        statusDot = findViewById(R.id.statusDot)
        statusTitle = findViewById(R.id.statusTitle)
        statusSub = findViewById(R.id.statusSub)
        btValue = findViewById(R.id.btValue)
        permValue = findViewById(R.id.permValue)
        svcValue = findViewById(R.id.svcValue)
        keeperValue = findViewById(R.id.keeperValue)
        toggleButton = findViewById(R.id.toggleButton)
        shizukuButton = findViewById(R.id.shizukuButton)

        toggleButton.setOnClickListener { toggleBeacon() }
        findViewById<MaterialButton>(R.id.batteryButton).setOnClickListener {
            requestIgnoreBatteryOptimization()
        }
        findViewById<MaterialButton>(R.id.permButton).setOnClickListener {
            requestPermissionsCompat()
        }
        shizukuButton.setOnClickListener { onShizukuButton() }

        // Shizuku 状态监听（回调可能来自 binder 线程，切回主线程刷新）
        ShizukuShell.onChanged = { runOnUiThread { refreshUi() } }
        ShizukuShell.init()
        KeeperManager.onChanged = { runOnUiThread { refreshUi() } }

        requestPermissionsCompat()
    }

    override fun onResume() {
        super.onResume()
        ShizukuShell.refresh()
        if (ShizukuShell.isReady() && !KeeperManager.connected) {
            KeeperManager.start(applicationContext)
        }
        refreshUi()
    }

    private fun requestPermissionsCompat() {
        val missing = requiredPerms.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
            requestPermissions(missing.toTypedArray(), 1001)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        refreshUi()
    }

    private fun isServiceRunning(): Boolean {
        if (BeaconService.active) return true
        val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        @Suppress("DEPRECATION")
        val services = am.getRunningServices(100)
        return services.any { it.service.className == BeaconService::class.java.name }
    }

    private fun tintDot(colorRes: Int) {
        val dot = ContextCompat.getDrawable(this, R.drawable.dot_status)!!.mutate()
        (dot as GradientDrawable).setColor(ContextCompat.getColor(this, colorRes))
        statusDot.background = dot
    }

    private fun refreshUi() {
        val btManager = getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
        val btOn = btManager.adapter?.isEnabled == true
        val granted = requiredPerms.all {
            ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED
        }
        val running = isServiceRunning()

        if (running) {
            tintDot(R.color.status_ok)
            statusTitle.text = "正在发送信号"
            statusSub.text = "手机正在广播蓝牙信号，靠近 Mac 时自动解锁"
            toggleButton.text = "停止发送信号"
        } else {
            tintDot(R.color.status_muted)
            statusTitle.text = "未发送信号"
            statusSub.text = "点下面按钮开始发送蓝牙信号"
            toggleButton.text = "开始发送信号"
        }

        btValue.text = if (btOn) "已开启" else "已关闭"
        btValue.setTextColor(ContextCompat.getColor(this, if (btOn) R.color.status_ok else R.color.status_bad))
        permValue.text = if (granted) "已授予" else "未授予"
        permValue.setTextColor(ContextCompat.getColor(this, if (granted) R.color.status_ok else R.color.status_bad))
        svcValue.text = if (running) "运行中" else "未运行"
        svcValue.setTextColor(
            ContextCompat.getColor(
                this,
                if (running) R.color.status_ok else R.color.status_muted
            )
        )

        // 防误退保活（Shizuku）
        if (KeeperManager.connected) {
            keeperValue.text = "已启用"
            keeperValue.setTextColor(ContextCompat.getColor(this, R.color.status_ok))
        } else if (ShizukuShell.isReady()) {
            keeperValue.text = "Shizuku 已授权，未连接"
            keeperValue.setTextColor(ContextCompat.getColor(this, R.color.status_bad))
        } else if (ShizukuShell.isBinderAlive()) {
            keeperValue.text = "待授权"
            keeperValue.setTextColor(ContextCompat.getColor(this, R.color.status_bad))
        } else if (isShizukuInstalled()) {
            keeperValue.text = "Shizuku 未运行"
            keeperValue.setTextColor(ContextCompat.getColor(this, R.color.status_muted))
        } else {
            keeperValue.text = "未安装 Shizuku"
            keeperValue.setTextColor(ContextCompat.getColor(this, R.color.status_muted))
        }

        shizukuButton.text = when {
            KeeperManager.connected -> "Shizuku 保活已开启 ✓"
            ShizukuShell.isReady() -> "连接 Shizuku 保活"
            ShizukuShell.isBinderAlive() -> "授权 Shizuku"
            isShizukuInstalled() -> "打开 Shizuku 启动服务"
            else -> "安装 Shizuku（可选，用于极限保活）"
        }
    }

    private fun isShizukuInstalled(): Boolean = try {
        packageManager.getPackageInfo(ShizukuShell.SHIZUKU_PKG, 0) != null
    } catch (_: Throwable) {
        false
    }

    private fun onShizukuButton() {
        when {
            KeeperManager.connected -> {
                KeeperManager.stop(applicationContext)
                refreshUi()
            }
            ShizukuShell.isReady() -> {
                KeeperManager.start(applicationContext)
                // 连接是异步的：给一点时间，连接上了 onChanged 会再刷 UI
                refreshUi()
            }
            ShizukuShell.isBinderAlive() -> ShizukuShell.requestPermission()
            isShizukuInstalled() -> {
                // 打开 Shizuku App，让用户点「启动」
                try {
                    startActivity(packageManager.getLaunchIntentForPackage(ShizukuShell.SHIZUKU_PKG))
                } catch (_: Throwable) {
                }
            }
            else -> {
                // 没装：打开官方下载页
                try {
                    startActivity(Intent(android.content.Intent.ACTION_VIEW,
                        Uri.parse("https://shizuku.rikka.app/zh-hans/download/")))
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun toggleBeacon() {
        if (isServiceRunning()) {
            startService(Intent(this, BeaconService::class.java).setAction(BeaconService.ACTION_STOP))
            KeeperManager.setEnabled(false)
            toggleButton.postDelayed({ refreshUi() }, 400)
        } else {
            val missing = requiredPerms.filter {
                ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
            }
            if (missing.isNotEmpty()) {
                requestPermissions(missing.toTypedArray(), 1001)
                return
            }
            startForegroundService(Intent(this, BeaconService::class.java))
            KeeperManager.setEnabled(true)
            toggleButton.postDelayed({ refreshUi() }, 600)
        }
    }

    private fun requestIgnoreBatteryOptimization() {
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (pm.isIgnoringBatteryOptimizations(packageName)) {
            statusSub.text = "已在电池优化白名单中 ✓"
            return
        }
        try {
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName")
                )
            )
        } catch (e: Exception) {
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }
}
