import AppKit
import CoreBluetooth
import CoreGraphics
import IOKit.pwr_mgt
import ApplicationServices
import Security
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, CBCentralManagerDelegate, NSMenuDelegate {

    // MARK: - 配置
    private let serviceUUID = CBUUID(string: "B7A1E000-5C2D-4E9A-9A1B-3F2D7E5B1001")
    private let keychainService = "io.github.lei1024.proximityunlock"
    private let unlockRSSIOptions = [-50, -55, -60, -65, -70]
    private let prefs = UserDefaults.standard

    // MARK: - UI
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    // MARK: - 蓝牙 / 距离
    private var central: CBCentralManager?
    private var samples: [(rssi: Int, time: TimeInterval)] = []
    private var lastSeenAt: TimeInterval = 0
    private var medianRSSI: Int?
    private var near = false
    private var scanRestartTimer: Timer?
    private var phoneBattery: Int = -1   // -1 = 未知
    private var rssiHistory: [(rssi: Int, time: TimeInterval)] = []   // 近 60 秒，给菜单里的曲线用

    // MARK: - 状态
    private var locked: Bool = false
    private var lockedSince: TimeInterval = 0
    private var unlockedAt: TimeInterval = 0
    private var displayAsleep = false
    private var inScreensaver = false
    private var pauseAutoUnlock = false
    private var consecutiveFailures = 0

    private enum Phase { case idle, waking, waitingForTarget, fetchingPassword, submitted }
    private var phase: Phase = .idle
    private var phaseStart: TimeInterval = 0
    private var submittedAt: TimeInterval = 0
    private var cooldownUntil: TimeInterval = 0

    // 钥匙串读取放在后台线程：万一钥匙串在等授权弹窗，SecItemCopyMatching 会卡住，
    // 不能让它卡死主线程的 tick 定时器。
    private var passwordRequestSeq = 0
    private var passwordResult: (seq: Int, password: String?)? = nil

    private var tickTimer: Timer?
    private var lastStatusLog = ""

    private var unlockRSSI: Int {
        if prefs.object(forKey: "unlockRSSI") == nil { return -60 }
        return prefs.integer(forKey: "unlockRSSI")
    }
    private var autoLockOnAway: Bool { prefs.bool(forKey: "autoLockOnAway") }

    /// 手机离开多久后自动锁屏（秒）；0 = 关闭
    private var autoLockDelay: Int {
        if prefs.object(forKey: "autoLockDelay") == nil { return 25 }
        return prefs.integer(forKey: "autoLockDelay")
    }
    private let autoLockDelayOptions = [10, 15, 25, 45, 60]

    /// 解锁成功后要运行的 Shortcut 名字（空 = 不运行）
    private var onUnlockShortcut: String { prefs.string(forKey: "onUnlockShortcut") ?? "" }

    // MARK: - 启动
    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.write("=== ProximityUnlock 启动 (v1.0) ===")
        prefs.register(defaults: ["unlockRSSI": -60, "autoLockOnAway": false, "autoLockDelay": 25])

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateStatusIcon()

        central = CBCentralManager(delegate: self, queue: nil)

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(onScreensSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(onScreensWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(onSystemSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(onSystemWake), name: NSWorkspace.didWakeNotification, object: nil)

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(onScreenLockedNote), name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(onScreenUnlockedNote), name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
        dnc.addObserver(self, selector: #selector(onScreensaverStart), name: NSNotification.Name("com.apple.screensaver.didstart"), object: nil)
        dnc.addObserver(self, selector: #selector(onScreensaverStop), name: NSNotification.Name("com.apple.screensaver.didstop"), object: nil)

        locked = (ScreenLockState.current() ?? false)
        displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0

        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        if let t = tickTimer { RunLoop.main.add(t, forMode: .common) }

        // 隐藏 Dock 图标（必须在创建 CBCentralManager 之后调用，否则蓝牙扫描在部分系统上不工作）
        NSApp.setActivationPolicy(.accessory)

        // 首次启动请求辅助功能权限（会弹出系统引导）
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeRetainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        // macOS 10.15+ 还单独需要「发送事件」许可，同样弹引导
        if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
    }

    // MARK: - CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Log.write("蓝牙状态: \(central.state.rawValue) (5=poweredOn)")
        if central.state == .poweredOn {
            startScanning()
        } else {
            updateStatusIcon()
        }
    }

    private func startScanning() {
        guard let central = central, central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: [serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        Log.write("开始扫描手机广播 (\(serviceUUID.uuidString))")
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let rssi = RSSI.intValue
        guard rssi < 0 else { return }   // 127 = 不可用
        let now = Date().timeIntervalSince1970
        lastSeenAt = now
        samples.append((rssi, now))
        if samples.count > 40 { samples.removeFirst(samples.count - 40) }
        rssiHistory.append((rssi, now))
        if rssiHistory.count > 400 { rssiHistory.removeFirst(rssiHistory.count - 400) }

        // 手机在 manufacturer data 里塞了 1 字节电量（见 Android BeaconService）
        if let mf = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           mf.count >= 3 {
            // 前 2 字节是 manufacturer id（小端 0xFFFF），第 3 字节是电量百分比
            let pct = Int(mf[mf.startIndex + 2])
            if pct <= 100 {
                if phoneBattery != pct { phoneBattery = pct }
            } else if phoneBattery != -1 {
                phoneBattery = -1
            }
        }
    }

    // MARK: - 系统通知
    @objc private func onScreensSleep() {
        displayAsleep = true
        Log.write("显示器休眠")
    }
    @objc private func onScreensWake() {
        displayAsleep = false
        Log.write("显示器唤醒")
    }
    @objc private func onSystemSleep() {
        displayAsleep = true
        Log.write("系统休眠")
    }
    @objc private func onSystemWake() {
        Log.write("系统唤醒")
    }
    @objc private func onScreenLockedNote() {
        Log.write("收到 screenIsLocked 通知")
        checkLockState()
    }
    @objc private func onScreenUnlockedNote() {
        Log.write("收到 screenIsUnlocked 通知")
        checkLockState()
    }
    @objc private func onScreensaverStart() { inScreensaver = true }
    @objc private func onScreensaverStop() { inScreensaver = false }

    // MARK: - 主循环（0.25s）
    private var lastPermLog = ""
    private func tick() {
        let now = Date().timeIntervalSince1970

        // 权限状态变化时打日志（辅助功能 / 发送事件）
        let permState = "ax=\(AXIsProcessTrusted()) post=\(CGPreflightPostEventAccess())"
        if permState != lastPermLog {
            lastPermLog = permState
            Log.write("权限状态: \(permState)")
        }

        checkLockState()

        // 计算信号中位数。macOS 会把 BLE 广播攒成一批再报（批间隔 4~6 秒很常见），
        // 所以用 12 秒窗口 + 滞回（低 8 dB 才算离开），避免在 靠近/远离 之间来回抖。
        samples.removeAll { now - $0.time > 12.0 }
        if !samples.isEmpty {
            let recent = samples.map { $0.rssi }.sorted()
            medianRSSI = recent[recent.count / 2]
        } else {
            medianRSSI = nil
        }
        let signalFresh = now - lastSeenAt <= 12.0
        let wasNear = near
        if let m = medianRSSI, signalFresh {
            near = near ? (m >= unlockRSSI - 8) : (m >= unlockRSSI)
        } else {
            near = false
        }
        if near != wasNear {
            let s = medianRSSI.map(String.init) ?? "--"
            Log.write(near ? "手机靠近 (中位 RSSI \(s) ≥ 阈值 \(unlockRSSI))" : "手机远离/信号消失 (中位 \(s))")
            if near && pauseAutoUnlock { /* 靠近时保持暂停，需手动继续 */ }
            if !near && pauseAutoUnlock && now - lastSeenAt > 15 {
                pauseAutoUnlock = false
                Log.write("手机已离开，解除「暂停自动解锁」")
            }
        }
        updateStatusIcon()
        logStatusIfChanged()

        // 画面解锁后复位
        if !locked {
            if phase != .idle {
                phase = .idle
                Log.write("屏幕不再是锁定状态，回合结束")
            }
            if lockedSince == 0 { lockedSince = now }
            // 可选：离开自动锁屏
            let lockDelay = Double(autoLockDelay)
            if autoLockOnAway && lockDelay > 0 && !near && lastSeenAt > 0
                && now - lastSeenAt > lockDelay && now - unlockedAt > 30 {
                performLock()
            }
            return
        }

        // 以下为屏幕锁定中
        if phase == .idle {
            guard near, !pauseAutoUnlock else { return }
            guard now - lockedSince >= 3.0 else { return }         // 锁定后至少 3 秒才尝试
            guard now >= cooldownUntil else { return }
            guard hasPassword() else {
                logOnce("锁定中但还没设置密码，跳过解锁")
                return
            }
            if displayAsleep || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
                phase = .waking
                phaseStart = now
                Log.write("屏幕锁定中 + 手机在附近 → 开始唤醒屏幕")
            } else {
                phase = .waitingForTarget
                phaseStart = now
                Log.write("屏幕锁定中 + 手机在附近 → 等待登录窗口")
            }
        } else if phase == .waking {
            wakeDisplay()
            if !displayAsleep && CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
                phase = .waitingForTarget
                phaseStart = now
                Log.write("屏幕已唤醒，等待登录窗口")
            } else if now - phaseStart > 5.0 {
                Log.write("唤醒屏幕超时")
                phase = .idle
                cooldownUntil = now + 3
            }
        } else if phase == .waitingForTarget {
            if now - phaseStart > 6.0 {
                Log.write("等待登录窗口超时: \(SystemUnlockTarget.diagnostic())")
                phase = .idle
                cooldownUntil = now + 3
                return
            }
            // 每秒打一次诊断，方便排查
            if Int(now * 2) % 4 == 0 { _ = SystemUnlockTarget.diagnostic() }
            guard let target = SystemUnlockTarget.frontmost(allowPlatformSSO: true),
                  ScreenLockState.current() == true else { return }

            guard CGPreflightPostEventAccess() else {
                Log.write("缺少「发送事件」权限（辅助功能），无法自动输入密码")
                phase = .idle
                cooldownUntil = now + 15
                return
            }
            // 钥匙串读取放后台线程：万一钥匙串在等授权弹窗，SecItemCopyMatching 会阻塞
            // 很久，不能让它卡死主线程的 tick 定时器。
            beginPasswordRead()
            phase = .fetchingPassword
            phaseStart = now
        } else if phase == .fetchingPassword {
            // 等后台读钥匙串；最多等 20 秒（比如系统正在弹钥匙串授权框）
            if now - phaseStart > 20.0 {
                Log.write("读取钥匙串超时（可能在等待钥匙串授权弹窗）")
                phase = .idle
                cooldownUntil = now + 5
                return
            }
            guard let res = passwordResult, res.seq == passwordRequestSeq else { return }
            passwordResult = nil
            guard ScreenLockState.current() == true else { phase = .idle; return }
            guard let target = SystemUnlockTarget.frontmost(allowPlatformSSO: true) else {
                Log.write("登录窗口已不在前台，取消本次输入")
                phase = .idle
                return
            }
            guard let password = res.password else {
                Log.write("读取钥匙串中的密码失败（未设置或访问被拒）")
                phase = .idle
                cooldownUntil = now + 15
                return
            }
            do {
                let events = try UnlockKeyboard.events(for: password)
                let ok = UnlockKeyboard.deliver(events, canContinue: {
                    ScreenLockState.current() == true && target.isCurrent()
                }, willSubmit: {
                    self.submittedAt = Date().timeIntervalSince1970
                }, post: { event in
                    event.postToPid(target.processIdentifier)
                })
                if ok {
                    Log.write("已向 \(target.processIdentifier) 输入密码并回车，等待解锁确认")
                    phase = .submitted
                    submittedAt = now
                } else {
                    Log.write("发送过程中目标/锁屏状态变化，取消本次输入")
                    phase = .idle
                    cooldownUntil = now + 2
                }
            } catch {
                Log.write("构造键盘事件失败: \(error)")
                phase = .idle
                cooldownUntil = now + 15
            }
        } else if phase == .submitted {
            if now - submittedAt > 10.0 {
                consecutiveFailures += 1
                Log.write("输入密码后 10 秒内没有检测到解锁（第 \(consecutiveFailures) 次失败）")
                phase = .idle
                if consecutiveFailures >= 3 {
                    pauseAutoUnlock = true
                    Log.write("连续失败 3 次，已暂停自动解锁。请检查密码后从菜单恢复。")
                    cooldownUntil = now + 600
                } else {
                    cooldownUntil = now + 30
                }
            }
        }
    }

    private func checkLockState() {
        guard let state = ScreenLockState.current() else { return }
        let now = Date().timeIntervalSince1970
        if state != locked {
            locked = state
            if state {
                lockedSince = now
                phase = .idle
                Log.write("屏幕已锁定")
            } else {
                unlockedAt = now
                let autoUnlocked = (phase == .submitted)
                if autoUnlocked { consecutiveFailures = 0 }
                Log.write("屏幕已解锁")
                if autoUnlocked { runUnlockShortcut() }
            }
        }
    }

    /// 解锁成功后运行用户配置的 Shortcut（`shortcuts run <名字>`）
    private func runUnlockShortcut() {
        let name = onUnlockShortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["run", name]
        do {
            try p.run()
            Log.write("已运行解锁后 Shortcut: \(name)")
        } catch {
            Log.write("运行 Shortcut 失败: \(error.localizedDescription)")
        }
    }

    /// 列出本机所有 Shortcut 名字（给菜单用，带 10 秒缓存）
    private static var shortcutCache: (names: [String], at: TimeInterval)? = nil
    private func availableShortcuts() -> [String] {
        let now = Date().timeIntervalSince1970
        if let c = AppDelegate.shortcutCache, now - c.at < 10 { return c.names }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["list"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        var names: [String] = []
        do {
            try p.run()
            p.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let out = String(data: data, encoding: .utf8) {
                names = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
        } catch {
            names = []
        }
        AppDelegate.shortcutCache = (names, now)
        return names
    }

    @objc private func setAutoLockDelay(_ sender: NSMenuItem) {
        let v = sender.tag
        if v <= 0 {
            prefs.set(false, forKey: "autoLockOnAway")
        } else {
            prefs.set(v, forKey: "autoLockDelay")
            prefs.set(true, forKey: "autoLockOnAway")
        }
        Log.write("离开自动锁屏: \(v <= 0 ? "关闭" : "\(v) 秒")")
    }

    /// 一键标定：把当前中位 RSSI 设为解锁阈值
    @objc private func calibrateThreshold() {
        guard let m = medianRSSI else {
            let a = NSAlert()
            a.messageText = "当前没有手机信号"
            a.informativeText = "请确认手机在广播信号，然后再点一次「以当前信号为准」。"
            a.runModal()
            return
        }
        prefs.set(m, forKey: "unlockRSSI")
        Log.write("标定阈值: \(m) dBm（来自当前中位 RSSI）")
    }

    @objc private func setUnlockShortcut(_ sender: NSMenuItem) {
        let name = sender.representedObject as? String ?? ""
        prefs.set(name, forKey: "onUnlockShortcut")
        Log.write(name.isEmpty ? "已关闭解锁后 Shortcut" : "解锁后运行 Shortcut: \(name)")
    }

    private func wakeDisplay() {
        var assertionID: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("ProximityUnlock" as CFString, kIOPMUserActiveLocal, &assertionID)
    }

    private func performLock() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/A/login", RTLD_NOW),
              let sym = dlsym(handle, "SACLockScreenImmediate") else {
            Log.write("无法加载锁屏 API")
            return
        }
        typealias LockFn = @convention(c) () -> Int32
        let fn = unsafeBitCast(sym, to: LockFn.self)
        let rc = fn()
        Log.write("手机离开，自动锁屏 (rc=\(rc))")
        lockedSince = Date().timeIntervalSince1970
    }

    private func logOnce(_ msg: String) {
        if lastStatusLog != msg {
            lastStatusLog = msg
            Log.write(msg)
        }
    }

    private func logStatusIfChanged() {
        var parts: [String] = []
        parts.append(locked ? "锁定" : "解锁")
        if let m = medianRSSI { parts.append("RSSI 中位 \(m)") } else { parts.append("无信号") }
        parts.append(near ? "近" : "远")
        let s = parts.joined(separator: " | ")
        if s != lastStatusLog { lastStatusLog = s; }
    }

    // MARK: - 密码
    private func keychainQuery() -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: NSUserName(),
        ]
    }

    private func hasPassword() -> Bool {
        var q = keychainQuery()
        q[kSecReturnData as String] = false
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    private func storePassword(_ password: String) -> Bool {
        guard let data = password.data(using: .utf8) else { return false }
        SecItemDelete(keychainQuery() as CFDictionary)
        var q = keychainQuery()
        q[kSecAttrLabel as String] = "ProximityUnlock 登录密码"
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String] = data
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess {
            Log.write("写入钥匙串失败: \(status)")
            return false
        }
        Log.write("密码已存入钥匙串")
        return true
    }

    private func fetchPassword() -> String? {
        var q = keychainQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let pw = String(data: data, encoding: .utf8) else {
            Log.write("钥匙串读取状态: \(status)")
            return nil
        }
        return pw
    }

    /// 后台线程读钥匙串，结果放进 passwordResult 由 tick() 的 .fetchingPassword 阶段取走。
    /// SecItemCopyMatching 在钥匙串等授权时可能一卡就是几十秒，绝不能放在主线程。
    private func beginPasswordRead() {
        passwordRequestSeq += 1
        let seq = passwordRequestSeq
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let pw = self.fetchPassword()
            DispatchQueue.main.async {
                self.passwordResult = (seq, pw)
            }
        }
    }

    @objc private func askPassword() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "设置 Mac 登录密码"
        alert.informativeText = "密码只保存在本机钥匙串里，用于手机靠近时自动输入锁屏。\n如果之前设置过，输入新密码会覆盖旧的。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Mac 登录密码"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let pw = field.stringValue
            if pw.isEmpty { return }
            if storePassword(pw) {
                let ok = NSAlert()
                ok.messageText = "已保存"
                ok.informativeText = "密码已存入钥匙串。\n提示：首次读取时如果系统弹出钥匙串授权框，请点「始终允许」。"
                ok.runModal()
            }
        }
    }

    // MARK: - 菜单
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // 状态行
        let st = NSMenuItem(title: "状态", action: nil, keyEquivalent: "")
        if central?.state == .poweredOn {
            if let m = medianRSSI {
                st.title = "手机信号: \(m) dBm（\(near ? "在附近" : "较远")）"
            } else {
                st.title = "手机信号: 未检测到"
            }
        } else {
            st.title = "蓝牙未就绪（等待授权或已关闭）"
        }
        st.isEnabled = false
        menu.addItem(st)

        // 手机电量（来自 BLE manufacturer data）
        if phoneBattery >= 0 {
            let batItem = NSMenuItem(title: "手机电量: \(phoneBattery)%", action: nil, keyEquivalent: "")
            batItem.isEnabled = false
            menu.addItem(batItem)
        }

        let lockItem = NSMenuItem(title: locked ? "屏幕: 已锁定" : "屏幕: 未锁定", action: nil, keyEquivalent: "")
        lockItem.isEnabled = false
        menu.addItem(lockItem)

        // 近 60 秒 RSSI 曲线
        let chartItem = NSMenuItem()
        let chart = RSSISparklineView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        chart.points = rssiHistory
        chart.nowTime = Date().timeIntervalSince1970
        chart.threshold = unlockRSSI
        chartItem.view = chart
        menu.addItem(chartItem)
        menu.addItem(.separator())

        let permAX = AXIsProcessTrusted()
        let permPost = CGPreflightPostEventAccess()
        let permItem = NSMenuItem(title: "权限: 辅助功能 \(permAX ? "✓" : "✗") · 发送事件 \(permPost ? "✓" : "✗")",
                                  action: #selector(openAccessibilitySettings), keyEquivalent: "")
        permItem.target = self
        menu.addItem(permItem)

        let pwItem = NSMenuItem(title: hasPassword() ? "已设置登录密码 ✓" : "未设置登录密码 ✗",
                                action: #selector(askPassword), keyEquivalent: "")
        pwItem.target = self
        menu.addItem(pwItem)

        menu.addItem(.separator())

        // 解锁阈值
        let threshItem = NSMenuItem(title: "靠近解锁距离阈值", action: nil, keyEquivalent: "")
        let threshMenu = NSMenu()
        for v in unlockRSSIOptions {
            let it = NSMenuItem(title: "\(v) dBm\(v == -60 ? "（默认）" : "")", action: #selector(setRSSI(_:)), keyEquivalent: "")
            it.target = self
            it.tag = v
            it.state = (v == unlockRSSI) ? .on : .off
            threshMenu.addItem(it)
        }
        threshMenu.addItem(.separator())
        let calib = NSMenuItem(
            title: medianRSSI.map { "以当前信号为准（\($0) dBm）" } ?? "以当前信号为准（无信号）",
            action: #selector(calibrateThreshold), keyEquivalent: "")
        calib.target = self
        threshMenu.addItem(calib)
        threshMenu.addItem(.separator())
        let off = NSMenuItem(title: "关闭自动解锁", action: #selector(disableUnlock), keyEquivalent: "")
        off.target = self
        off.state = (unlockRSSI <= -100) ? .on : .off
        threshMenu.addItem(off)
        threshItem.submenu = threshMenu
        menu.addItem(threshItem)

        let pauseItem = NSMenuItem(title: pauseAutoUnlock ? "已暂停（手机离开后自动恢复）" : "暂停自动解锁（直到手机离开）",
                                   action: #selector(togglePause), keyEquivalent: "")
        pauseItem.target = self
        pauseItem.state = pauseAutoUnlock ? .on : .off
        menu.addItem(pauseItem)

        // 离开自动锁屏——可调延迟
        let autoLockItem = NSMenuItem(
            title: autoLockOnAway ? "手机离开 \(autoLockDelay) 秒后自动锁屏" : "手机离开后自动锁屏",
            action: nil, keyEquivalent: "")
        let autoLockMenu = NSMenu()
        for v in autoLockDelayOptions {
            let it = NSMenuItem(title: "\(v) 秒", action: #selector(setAutoLockDelay(_:)), keyEquivalent: "")
            it.target = self
            it.tag = v
            it.state = (autoLockOnAway && v == autoLockDelay) ? .on : .off
            autoLockMenu.addItem(it)
        }
        autoLockMenu.addItem(.separator())
        let autoLockOff = NSMenuItem(title: "关闭", action: #selector(setAutoLockDelay(_:)), keyEquivalent: "")
        autoLockOff.target = self
        autoLockOff.tag = 0
        autoLockOff.state = autoLockOnAway ? .off : .on
        autoLockMenu.addItem(autoLockOff)
        autoLockItem.submenu = autoLockMenu
        menu.addItem(autoLockItem)

        // 解锁后运行 Shortcut
        let scItem = NSMenuItem(title: "解锁后运行 Shortcut", action: nil, keyEquivalent: "")
        let scMenu = NSMenu()
        let scNone = NSMenuItem(title: "不运行", action: #selector(setUnlockShortcut(_:)), keyEquivalent: "")
        scNone.target = self
        scNone.representedObject = ""
        scNone.state = onUnlockShortcut.isEmpty ? .on : .off
        scMenu.addItem(scNone)
        let names = availableShortcuts()
        if !names.isEmpty { scMenu.addItem(.separator()) }
        for name in names {
            let it = NSMenuItem(title: name, action: #selector(setUnlockShortcut(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = name
            it.state = (name == onUnlockShortcut) ? .on : .off
            scMenu.addItem(it)
        }
        scItem.submenu = scMenu
        menu.addItem(scItem)

        if consecutiveFailures > 0 {
            let failItem = NSMenuItem(title: "连续解锁失败: \(consecutiveFailures) 次", action: nil, keyEquivalent: "")
            failItem.isEnabled = false
            menu.addItem(failItem)
        }

        if consecutiveFailures > 0 {
            let failItem = NSMenuItem(title: "连续解锁失败: \(consecutiveFailures) 次", action: nil, keyEquivalent: "")
            failItem.isEnabled = false
            menu.addItem(failItem)
        }

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "登录时自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        let rescan = NSMenuItem(title: "重新扫描蓝牙", action: #selector(rescanBluetooth), keyEquivalent: "")
        rescan.target = self
        menu.addItem(rescan)

        let openLog = NSMenuItem(title: "打开运行日志", action: #selector(openLog), keyEquivalent: "")
        openLog.target = self
        menu.addItem(openLog)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 ProximityUnlock", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func setRSSI(_ sender: NSMenuItem) {
        prefs.set(sender.tag, forKey: "unlockRSSI")
        Log.write("解锁阈值改为 \(sender.tag) dBm")
    }

    @objc private func disableUnlock() {
        prefs.set(-127, forKey: "unlockRSSI")
        Log.write("已关闭自动解锁")
    }

    @objc private func togglePause() {
        pauseAutoUnlock.toggle()
        Log.write(pauseAutoUnlock ? "已暂停自动解锁" : "已恢复自动解锁")
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.write("设置开机自启动失败: \(error.localizedDescription)")
        }
    }

    @objc private func rescanBluetooth() {
        guard let central = central else { return }
        central.stopScan()
        if central.state == .poweredOn { startScanning() }
        Log.write("重新开始扫描")
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: Log.filePath))
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let name: String
        if near { name = "iphone.radiowaves.left.and.right" } else { name = "lock.open" }
        if let img = NSImage(systemSymbolName: name, accessibilityDescription: "ProximityUnlock") {
            img.isTemplate = true
            img.size = NSSize(width: 18, height: 18)
            button.image = img
        } else {
            button.title = near ? "◉" : "◌"
        }
    }
}
