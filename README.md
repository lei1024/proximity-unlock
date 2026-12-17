# ProximityUnlock

Phone-proximity auto-unlock for macOS.

**[⬇️ 下载最新版本 (Releases)](https://github.com/lei1024/proximity-unlock/releases/latest)** — 不需要编译，直接下载就能用：
`ProximityUnlock.app.zip`（Mac 端）和 `ProximityBeacon.apk`（Android 端）。

你的手机靠近 Mac 时，Mac 自动唤醒锁屏并输入密码解锁；手机离开后可以（可选）自动锁屏。

解决的实际问题：**MacBook 合盖外接显示器 + 外接键盘**时用不了 Touch ID，每次解锁都要手动输密码。
本项目用一台 Android 手机当作 BLE 信标，靠近即解锁。

> 为什么不用 BLEUnlock：原版及其 fork 在 macOS 26/27 上自动输密码解锁存在兼容问题
> （上游停更）。本项目参考了它们的思路（锁屏检测、向 loginwindow 定向发送键盘事件、
> 钥匙串存密码），重写了一个 macOS 27 可用的版本，并附带了自己的 Android 广播端。

## 组成

| 目录 | 说明 |
|---|---|
| `mac-app/` | macOS 菜单栏 App（Swift，`swiftc` 直接编译，无 Xcode 工程） |
| `android-app/` | Android 端，用 Gradle 构建（Kotlin，Material 3） |

### 工作原理

```
Android 手机                                    Mac
────────────                                  ─────
ProximityBeacon 前台服务                        ProximityUnlock（菜单栏）
  持续广播固定 Service UUID 的 BLE 信号  ──►    扫描该 UUID，按 RSSI 中位数判断远近
                                              └─ 锁屏 + 手机靠近 → 唤醒屏幕
                                                 → 向 loginwindow 进程定向输入密码 → 解锁
```

- 两端约定的 BLE Service UUID（写死在代码里）：
  `B7A1E000-5C2D-4E9A-9A1B-3F2D7E5B1001`
- Mac 端用「12 秒窗口的中位 RSSI + 8 dB 滞回」判断靠近，避免 macOS 批量上报 BLE 广播时的抖动
- 锁定状态同时用 `CGSessionCopyCurrentDictionary` 的 `CGSSessionScreenIsLocked` 和
  IORegistry 的 `IOConsoleLocked` 交叉校验，冲突/缺失时保守拒绝输入
- 密码只存在本机钥匙串（service: `io.github.lei1024.proximityunlock`），
  读取时禁止弹 UI；键盘事件只发给通过 bundle id + 可执行路径 + Apple 签名校验的
  `loginwindow`（或 Platform SSO UI）进程
- 全程本地运行，不联网

## 构建

> 不需要本地构建：每次 push 到 `main` 或打 `v*` tag，GitHub Actions 会自动构建并把产物挂到
> [Releases](https://github.com/lei1024/proximity-unlock/releases)（`.github/workflows/build.yml`）。


### Mac 端

需要 macOS 13+、Command Line Tools（`swiftc`）。

```bash
cd mac-app
./build.sh          # 生成 build/ProximityUnlock.app
```

`build.sh` 做的事：`swiftc` 编译 → 组装 `.app` → 拷 `Info.plist` / 图标 → ad-hoc codesign。

> 签名说明：ad-hoc 签名每次重编 CDHash 都会变，macOS 的 TCC 授权（辅助功能/发送事件）
> 会失效。用 `codesign -r='designated => identifier "io.github.lei1024.proximityunlock"'`
> 绑到 bundle id 可以避免（`build.sh` 已这么做）。
> 如果旧的授权记录还绑着老的 CDHash：`tccutil reset Accessibility io.github.lei1024.proximityunlock`

### Android 端

需要 JDK 17+ 与 Android SDK（compileSdk 36）。

```bash
cd android-app
echo "sdk.dir=$HOME/Library/Android/sdk" > local.properties
./gradlew assembleDebug     # 产物：app/build/outputs/apk/debug/app-debug.apk
```

## 安装与使用

### Mac 端

1. 把 `ProximityUnlock.app` 放到 `/Applications`，打开它（菜单栏出现图标）
2. 按提示授权：**蓝牙**、**辅助功能**、**发送事件**（macOS 27 需要）、**钥匙串**
   - 菜单栏图标里「权限: 辅助功能 ✓ · 发送事件 ✓」两项都打勾才算齐
3. 菜单栏图标 → 「未设置登录密码」→ 输入你的 Mac 登录密码（存钥匙串）

### Android 端

1. 安装 `app-debug.apk`（或自行 release 构建）
2. 打开「靠近解锁」，同意**蓝牙**（Android 12+ 为 BLUETOOTH_ADVERTISE/CONNECT）与**通知**权限
3. 点「电池优化白名单」，允许忽略电池优化
4. 点「开始发送信号」→ 状态变「正在发送信号」
5. 部分国产 ROM 需要额外在系统设置里允许「自启动 / 后台运行」

### 可选：防误退保活（Shizuku）

从最近任务划掉 App 会杀进程 → 广播停止。项目内置两层「起死回生」：

1. **心跳闹钟**（默认就有，无需额外安装）：`setExactAndAllowWhileIdle` 每 5 分钟一次。
   Android 12+ 精确闹钟触发时系统会给临时白名单，允许拉起前台服务。
2. **Shizuku 看守**（需要装 [Shizuku](https://shizuku.rikka.app/)）：通过 Shizuku 的
   shell（uid 2000）身份运行一个独立看守进程，每 10 秒用 `am start-foreground-service`
   检查并拉起 `BeaconService`（shell 身份不受「后台不能起前台服务」限制）。

   - Android 17 上官方 Shizuku 13.6.0 无法启动 server，可用
     [Shizuku-Next](https://github.com/rushiranpise/Shizuku-Next) 14.0.46+
   - 安装并启动 Shizuku → 回到 App 点「启用 Shizuku 极限保活」→ 允许授权
   - 注意：`ShizukuProvider` 的自动 Sui 初始化在 Android 16+ 会因反射失败 NPE 崩溃，
     本项目用 `BeaconShizukuProvider` 子类在 `onCreate` 里先
     `ShizukuProvider.disableAutomaticSuiInitialization()` 再走原逻辑

## 菜单栏选项

- 手机信号实时 RSSI / **手机电量**（BLE 广播里带 1 字节电量） / 屏幕锁定状态 / 权限状态 / 是否已设置密码
- **近 60 秒 RSSI 曲线**：一条 sparkline + 阈值虚线，调阈值时一眼看出该选哪档
- **靠近解锁阈值**：-50 ~ -70 dBm（默认 -60），或**「以当前信号为准」一键标定**，或关闭自动解锁
- **暂停自动解锁（直到手机离开）**
- **手机离开后自动锁屏**：延迟可选 10 / 15 / 25 / 45 / 60 秒或关闭（默认关）
- **解锁后运行 Shortcut**：从本机已安装的 Shortcut 里选一个，解锁成功后自动执行（`shortcuts run <名字>`）
- **登录时自动启动**（SMAppService）
- 重新扫描蓝牙 / 打开运行日志
- 日志位置：`~/Library/Logs/ProximityUnlock.log`

Android 端：下拉控制中心里有 **「靠近解锁」快捷设置磁贴**，不用开 App 就能开关广播。

## 安全与限制

- 基于 RSSI 的近场判断不是加密认证：理论上附近的人可用 BLE 设备伪造 MAC/UUID 信号。
  介意的话把阈值调近（-50）或关闭自动解锁。
- 密码只存在本机钥匙串，不落盘、不联网。
- 只向校验过的系统登录窗口进程发送键盘事件，不会把密码发给前台其他窗口。
- 连续 3 次解锁失败（如密码改过没更新）会自动暂停 10 分钟，防止不停试错。

## 致谢 / Attribution

- [ts1/BLEUnlock](https://github.com/ts1/BLEUnlock)（MIT，© Takeshi Sone）——
  本项目的锁屏状态检测、`loginwindow` 定向键盘事件、钥匙串密码存取等思路源于该项目
- [BLEUnlock PR #195](https://github.com/ts1/BLEUnlock/pull/195)（finemax）与
  [#198](https://github.com/ts1/BLEUnlock/pull/198)（sanbu3）——
  `ScreenLockState.swift` / `SystemUnlockTarget.swift` / `UnlockKeyboard.swift`
  改编自这两个 PR 的 macOS 27 适配实现
- [Shizuku](https://github.com/RikkaApps/Shizuku-API)（MIT）—— Android 端可选的 shell 保活
- [Shizuku-Next](https://github.com/rushiranpise/Shizuku-Next)（MIT）—— Android 17 上能正常启动 server 的 Shizuku 分支（官方 13.6.0 在 Android 17 起不来）
- Google Flow（图标）、Material Design 3（Android 界面）
- 感谢 [LINUX DO](https://linux.do) 社区提供开放、友善的技术交流平台

## License

MIT — 见 [LICENSE](LICENSE)

[![Powered by Alma](https://alma.now/badge.svg)](https://alma.now)
