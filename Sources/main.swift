import Cocoa
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var mainWindow: NSWindow?
    private var isMenuOpen = false

    private weak var liveStatusMenuItem: NSMenuItem?
    private weak var liveRuleMenuItem: NSMenuItem?

    private let engine = KeepAwakeEngine.shared
    private let ipcNotificationName = Notification.Name("com.orca.keepawake.RemoteCommand")

    private let durationMenuPresets: [(label: String, minutes: Int?)] = [
        ("15 分钟", 15),
        ("30 分钟", 30),
        ("45 分钟", 45),
        ("1 小时", 60),
        ("1 小时 30 分", 90),
        ("2 小时", 120),
        ("3 小时", 180),
        ("4 小时", 240),
        ("6 小时", 360),
        ("8 小时", 480),
        ("12 小时", 720),
        ("24 小时", 1440),
        ("不限时长", nil)
    ]

    private let batteryMenuPresets: [Int] = [10, 15, 20, 25, 30, 40, 50, 60, 70, 80]

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusMenu()
        setupStatusItem()
        setupRemoteCommandListener()

        engine.onMenuBarNeedsUpdate = { [weak self] in
            self?.updateStatusButtonAppearance()
            self?.updateLiveMenuStatusIfOpen()
        }
        updateStatusButtonAppearance()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControlWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.handleAppTermination()
    }

    // MARK: - Native Status Bar & NSMenu Setup

    private func setupStatusMenu() {
        statusMenu.autoenablesItems = false
        statusMenu.delegate = self
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = statusMenu
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
        }
    }

    private func updateStatusButtonAppearance() {
        guard let button = statusItem?.button else { return }

        let symbolName = engine.isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
        let config = NSImage.SymbolConfiguration(
            pointSize: 14,
            weight: engine.isActive ? .semibold : .regular
        )
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "不眠守护")?
            .withSymbolConfiguration(config) {
            img.isTemplate = true
            button.image = img
        }

        if let badge = engine.menuBarBadgeText {
            button.title = " " + badge
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        } else {
            button.title = ""
        }

        button.toolTip = engine.isActive
            ? "不眠守护：运行中（\(engine.lidProtectionActive ? "熄屏 + 合盖" : "仅熄屏")）"
            : "不眠守护：未开启"
    }

    // MARK: - NSMenuDelegate & Dynamic Native Menu Construction

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        isMenuOpen = true
        engine.refreshLaunchAtLoginState()
        rebuildStatusMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        isMenuOpen = false
    }

    private func updateLiveMenuStatusIfOpen() {
        guard isMenuOpen else { return }
        liveStatusMenuItem?.title = currentLiveStatusLine()
        liveRuleMenuItem?.title = currentLiveRuleLine()
    }

    private func rebuildStatusMenu() {
        statusMenu.removeAllItems()

        // 1. Primary Toggle + Live Gray Status Subtitle (matching native macOS menu bar style)
        if engine.pendingActivateAfterApproval && engine.daemonState != .ready {
            statusMenu.addItem(
                makeActionItem(
                    title: "在系统设置中完成指纹授权...",
                    action: #selector(openSystemSettingsAction)
                )
            )
            statusMenu.addItem(
                makeActionItem(
                    title: "取消等待授权",
                    action: #selector(stopGuardAction)
                )
            )
        } else {
            let toggleTitle = engine.isActive ? "停止防休眠守护" : "开启防休眠守护"
            statusMenu.addItem(
                makeActionItem(
                    title: toggleTitle,
                    action: #selector(toggleGuardAction),
                    keyEquivalent: "k"
                )
            )
        }

        let statusLine = makeDisabledInfoItem(title: currentLiveStatusLine())
        statusMenu.addItem(statusLine)
        self.liveStatusMenuItem = statusLine

        let ruleLine = makeDisabledInfoItem(title: currentLiveRuleLine())
        statusMenu.addItem(ruleLine)
        self.liveRuleMenuItem = ruleLine

        if let warn = engine.warningMessage, !warn.isEmpty {
            statusMenu.addItem(makeDisabledInfoItem(title: "提示: \(singleLineSummary(warn))"))
        }

        statusMenu.addItem(.separator())

        // 2. Guard Policy Controls (Submenus & Checkmark Toggle)
        let quickStartRoot = NSMenuItem(title: "快捷定时开启", action: nil, keyEquivalent: "")
        quickStartRoot.isEnabled = true
        quickStartRoot.submenu = buildQuickStartSubmenu()
        statusMenu.addItem(quickStartRoot)

        let durationRoot = NSMenuItem(
            title: "持续时长: \(durationShortText())",
            action: nil,
            keyEquivalent: ""
        )
        durationRoot.isEnabled = true
        durationRoot.submenu = buildDurationSubmenu()
        statusMenu.addItem(durationRoot)

        let batteryRoot = NSMenuItem(
            title: "电量下限保护: \(batteryMenuLabelText())",
            action: nil,
            keyEquivalent: ""
        )
        batteryRoot.isEnabled = true
        batteryRoot.submenu = buildBatterySubmenu()
        statusMenu.addItem(batteryRoot)

        let lidItem = makeActionItem(
            title: "合盖时继续运行 (熄屏 + 合盖)",
            action: #selector(toggleAllowLidAction)
        )
        lidItem.state = engine.allowLidClosed ? .on : .off
        statusMenu.addItem(lidItem)

        if engine.allowLidClosed && engine.daemonState != .ready {
            let daemonHint: String
            switch engine.daemonState {
            case .notRegistered:
                daemonHint = "合盖后台服务: 未授权 (首次开启需指纹确认)"
            case .requiresApproval:
                daemonHint = "合盖后台服务: 待在系统设置中开启开关"
            case .startingDaemon:
                daemonHint = "合盖后台服务: 正在启动..."
            case .ready:
                daemonHint = ""
            }
            if !daemonHint.isEmpty {
                statusMenu.addItem(makeDisabledInfoItem(title: daemonHint))
            }
            if engine.daemonState == .notRegistered || engine.daemonState == .requiresApproval {
                statusMenu.addItem(
                    makeActionItem(
                        title: "前往系统设置开启合盖后台权限...",
                        action: #selector(authorizeDaemonAction)
                    )
                )
            }
        }

        statusMenu.addItem(.separator())

        // 4. Preferences (Native Checkmarks)
        let showTimerItem = makeActionItem(
            title: "菜单栏显示倒计时",
            action: #selector(toggleMenuBarCountdownAction)
        )
        showTimerItem.state = engine.showStatusInMenuBar ? .on : .off
        statusMenu.addItem(showTimerItem)

        let followOrcaItem = makeActionItem(
            title: "跟随 Orca 退出自动停止",
            action: #selector(toggleFollowOrcaAction)
        )
        followOrcaItem.state = engine.followOrcaProcess ? .on : .off
        statusMenu.addItem(followOrcaItem)

        let launchLoginItem = makeActionItem(
            title: "开机自动启动",
            action: #selector(toggleLaunchAtLoginAction)
        )
        launchLoginItem.state = engine.launchAtLogin ? .on : .off
        statusMenu.addItem(launchLoginItem)

        statusMenu.addItem(.separator())

        // 5. Control Window, Permissions & Quit
        statusMenu.addItem(
            makeActionItem(
                title: "打开主窗口...",
                action: #selector(openControlWindowAction),
                keyEquivalent: ","
            )
        )

        let daemonAdminRoot = NSMenuItem(title: "后台权限管理", action: nil, keyEquivalent: "")
        daemonAdminRoot.isEnabled = true
        daemonAdminRoot.submenu = buildDaemonAdminSubmenu()
        statusMenu.addItem(daemonAdminRoot)

        statusMenu.addItem(.separator())

        statusMenu.addItem(
            makeActionItem(
                title: "退出不眠守护",
                action: #selector(quitAppAction),
                keyEquivalent: "q"
            )
        )
    }

    // MARK: - Submenus

    private func buildQuickStartSubmenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let quickItems: [(String, Int)] = [
            ("开启 30 分钟", 30),
            ("开启 1 小时", 60),
            ("开启 2 小时", 120),
            ("开启 4 小时", 240),
            ("开启 8 小时", 480),
            ("开启不限时长", 0)
        ]

        for (index, entry) in quickItems.enumerated() {
            if entry.1 == 0 && index > 0 {
                sub.addItem(.separator())
            }
            let item = makeActionItem(title: entry.0, action: #selector(quickStartPresetAction(_:)))
            item.tag = entry.1
            sub.addItem(item)
        }
        return sub
    }

    private func buildDurationSubmenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let matchesStandard = durationMenuPresets.contains { preset in
            if let mins = preset.minutes {
                return engine.useDurationLimit && engine.durationMinutes == mins
            } else {
                return !engine.useDurationLimit
            }
        }

        if engine.useDurationLimit && !matchesStandard {
            let customCurrent = makeDisabledInfoItem(title: "当前自定义: \(formatDurationText(engine.durationMinutes))")
            customCurrent.state = .on
            sub.addItem(customCurrent)
            sub.addItem(.separator())
        }

        for preset in durationMenuPresets {
            if preset.minutes == nil {
                sub.addItem(.separator())
            }
            let item = makeActionItem(title: preset.label, action: #selector(selectDurationPresetAction(_:)))
            item.tag = preset.minutes ?? 0
            if let mins = preset.minutes {
                item.state = (engine.useDurationLimit && engine.durationMinutes == mins) ? .on : .off
            } else {
                item.state = !engine.useDurationLimit ? .on : .off
            }
            sub.addItem(item)
        }

        sub.addItem(.separator())
        sub.addItem(
            makeActionItem(
                title: "自定义时长...",
                action: #selector(promptCustomDurationAction)
            )
        )
        return sub
    }

    private func buildBatterySubmenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let disableItem = makeActionItem(
            title: "关闭 (不限电量)",
            action: #selector(selectBatteryPresetAction(_:))
        )
        disableItem.tag = 0
        disableItem.state = !engine.useBatteryLimit ? .on : .off
        sub.addItem(disableItem)
        sub.addItem(.separator())

        if engine.useBatteryLimit && !batteryMenuPresets.contains(engine.minBatteryPercent) {
            let customCurrent = makeDisabledInfoItem(title: "当前自定义: ≤ \(engine.minBatteryPercent)% 停止")
            customCurrent.state = .on
            sub.addItem(customCurrent)
            sub.addItem(.separator())
        }

        for pct in batteryMenuPresets {
            let item = makeActionItem(
                title: "≤ \(pct)% 停止",
                action: #selector(selectBatteryPresetAction(_:))
            )
            item.tag = pct
            item.state = (engine.useBatteryLimit && engine.minBatteryPercent == pct) ? .on : .off
            sub.addItem(item)
        }

        sub.addItem(.separator())
        sub.addItem(
            makeActionItem(
                title: "自定义电量百分比...",
                action: #selector(promptCustomBatteryAction)
            )
        )
        return sub
    }

    private func buildDaemonAdminSubmenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let stateDesc: String
        switch engine.daemonState {
        case .ready:
            stateDesc = "后台服务: 已就绪 (免密秒开)"
        case .startingDaemon:
            stateDesc = "后台服务: 正在启动..."
        case .requiresApproval:
            stateDesc = "后台服务: 待系统设置指纹授权"
        case .notRegistered:
            stateDesc = "后台服务: 未注册"
        }
        sub.addItem(makeDisabledInfoItem(title: stateDesc))
        sub.addItem(.separator())

        sub.addItem(
            makeActionItem(
                title: "打开系统设置 (登录项与扩展)...",
                action: #selector(openSystemSettingsAction)
            )
        )

        if engine.daemonState != .notRegistered {
            sub.addItem(
                makeActionItem(
                    title: "取消合盖后台服务授权",
                    action: #selector(uninstallDaemonAction)
                )
            )
        }
        return sub
    }

    // MARK: - Menu Text Builders

    private func makeActionItem(title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.isEnabled = true
        if !keyEquivalent.isEmpty {
            item.keyEquivalentModifierMask = [.command]
        }
        return item
    }

    private func makeDisabledInfoItem(title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func currentLiveStatusLine() -> String {
        let pwr = powerShortText()
        if engine.isActive {
            if let rem = engine.remainingSeconds {
                let countdown = KeepAwakeEngine.formatDetailedCountdown(rem)
                if let end = engine.endDate {
                    let endStr = Self.shortTimeFormatter.string(from: end)
                    return "防休眠: 运行中 · 剩余 \(countdown) (至 \(endStr))"
                }
                return "防休眠: 运行中 · 剩余 \(countdown)"
            }
            return "防休眠: 运行中 (不限时长) · \(pwr)"
        }
        if engine.pendingActivateAfterApproval {
            return "防休眠: 等待系统设置开启后台权限"
        }
        return "防休眠: 未开启 · \(pwr)"
    }

    private func currentLiveRuleLine() -> String {
        if engine.isActive {
            let scope = engine.lidProtectionActive ? "熄屏 + 合盖" : "仅熄屏"
            return "生效范围: \(scope) · \(powerShortText()) · \(batteryRuleInlineText())"
        }
        let scope = engine.allowLidClosed ? "熄屏 + 合盖" : "仅熄屏"
        return "当前预设: \(scope) · \(durationShortText()) · \(batteryRuleInlineText())"
    }

    private func powerShortText() -> String {
        guard engine.power.hasBattery else { return "电源供电" }
        let pct = engine.power.batteryPercentage
        if engine.power.isOnACPower {
            return engine.power.isCharging ? "电源充电 \(pct)%" : "电源供电 \(pct)%"
        }
        return "电池供电 \(pct)%"
    }

    private func durationShortText() -> String {
        guard engine.useDurationLimit else { return "不限时长" }
        return formatDurationText(engine.durationMinutes)
    }

    private func batteryMenuLabelText() -> String {
        guard engine.useBatteryLimit else { return "已关闭" }
        return "≤ \(engine.minBatteryPercent)% 停止"
    }

    private func batteryRuleInlineText() -> String {
        guard engine.useBatteryLimit else { return "不限电量" }
        return "电量 ≤ \(engine.minBatteryPercent)% 停止"
    }

    private func formatDurationText(_ mins: Int) -> String {
        let h = mins / 60
        let m = mins % 60
        if h > 0 && m > 0 { return "\(h) 小时 \(m) 分" }
        if h > 0 { return "\(h) 小时" }
        return "\(m) 分钟"
    }

    private func singleLineSummary(_ text: String) -> String {
        let cleaned = text.replacingOccurrences(of: "\n", with: " ")
        if cleaned.count <= 40 { return cleaned }
        return String(cleaned.prefix(39)) + "…"
    }

    private static let shortTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    // MARK: - Menu Actions

    @objc private func toggleGuardAction() {
        let wasActive = engine.isActive
        engine.toggle()
        if !wasActive && !engine.isActive, let warn = engine.warningMessage {
            presentWarningAlert(message: warn)
        }
    }

    @objc private func stopGuardAction() {
        engine.stop(reason: .manual)
    }

    @objc private func quickStartPresetAction(_ sender: NSMenuItem) {
        let mins: Int? = sender.tag > 0 ? sender.tag : nil
        let wasActive = engine.isActive
        engine.startWithPreset(minutes: mins)
        if !wasActive && !engine.isActive, let warn = engine.warningMessage {
            presentWarningAlert(message: warn)
        }
    }

    @objc private func toggleAllowLidAction() {
        engine.allowLidClosed.toggle()
    }

    @objc private func authorizeDaemonAction() {
        engine.authorizeHelperOnly()
    }

    @objc private func openSystemSettingsAction() {
        engine.openLoginItemsSettings()
    }

    @objc private func uninstallDaemonAction() {
        engine.uninstallHelper()
    }

    @objc private func selectDurationPresetAction(_ sender: NSMenuItem) {
        if sender.tag > 0 {
            engine.useDurationLimit = true
            engine.durationMinutes = sender.tag
        } else {
            engine.useDurationLimit = false
        }
    }

    @objc private func selectBatteryPresetAction(_ sender: NSMenuItem) {
        if sender.tag > 0 {
            engine.useBatteryLimit = true
            engine.minBatteryPercent = sender.tag
        } else {
            engine.useBatteryLimit = false
        }
    }

    @objc private func toggleMenuBarCountdownAction() {
        engine.showStatusInMenuBar.toggle()
    }

    @objc private func toggleFollowOrcaAction() {
        engine.followOrcaProcess.toggle()
    }

    @objc private func toggleLaunchAtLoginAction() {
        engine.setLaunchAtLogin(!engine.launchAtLogin)
    }

    @objc private func openControlWindowAction() {
        showControlWindow()
    }

    @objc private func quitAppAction() {
        engine.handleAppTermination()
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Native Input Alerts & Standalone Control Window

    @objc private func promptCustomDurationAction() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "自定义持续时长"
        alert.informativeText = "请输入防休眠持续分钟数（1 ~ 4320 分钟，例如 90 表示 1 小时 30 分）："
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.stringValue = "\(engine.durationMinutes)"
        input.placeholderString = "分钟数 (1 ~ 4320)"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let val = Int(trimmed), val >= 1 {
                engine.useDurationLimit = true
                engine.durationMinutes = min(72 * 60, max(1, val))
            }
        }
    }

    @objc private func promptCustomBatteryAction() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "自定义电量保护下限"
        alert.informativeText = "请输入自动停止守护并恢复休眠的电池百分比（5 ~ 95）："
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.stringValue = "\(engine.minBatteryPercent)"
        input.placeholderString = "电量百分比 (5 ~ 95)"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = input.stringValue
                .replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let val = Int(trimmed) {
                engine.useBatteryLimit = true
                engine.minBatteryPercent = min(95, max(5, val))
            }
        }
    }

    private func presentWarningAlert(message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "无法开启防休眠守护"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    private func showControlWindow() {
        engine.refreshLaunchAtLoginState()
        if mainWindow == nil {
            let hostingController = NSHostingController(rootView: PopoverView(engine: engine))
            hostingController.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: hostingController)
            window.title = "不眠守护"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            mainWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Distributed Notification IPC (CLI Remote Control)

    private func setupRemoteCommandListener() {
        DistributedNotificationCenter.default().addObserver(
            forName: ipcNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self, let info = note.userInfo else { return }
            guard let action = info["action"] as? String else { return }

            switch action {
            case "start":
                if let minsStr = info["minutes"] as? String, let mins = Int(minsStr) {
                    if mins <= 0 {
                        self.engine.useDurationLimit = false
                    } else {
                        self.engine.useDurationLimit = true
                        self.engine.durationMinutes = mins
                    }
                }
                if let battStr = info["battery"] as? String, let batt = Int(battStr) {
                    if batt <= 0 {
                        self.engine.useBatteryLimit = false
                    } else {
                        self.engine.useBatteryLimit = true
                        self.engine.minBatteryPercent = batt
                    }
                }
                if let lidStr = info["lid"] as? String {
                    self.engine.allowLidClosed = (lidStr == "1" || lidStr == "true")
                }
                if !self.engine.isActive {
                    self.engine.start()
                }
            case "stop":
                self.engine.stop(reason: .manual)
            case "show":
                self.showControlWindow()
            default:
                break
            }
        }
    }
}

// MARK: - CLI Dispatcher & App Entry

private func handleCLIIfRequested() -> Bool {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let first = args.first else { return false }

    let cliCommands: Set<String> = ["start", "stop", "status", "panel", "--help", "-h"]
    guard cliCommands.contains(first) else { return false }

    let ipcName = Notification.Name("com.orca.keepawake.RemoteCommand")

    switch first {
    case "--help", "-h":
        print("""
        KeepAwake (不眠守护) CLI 控制工具

        用法:
          keepawake start [--minutes <分钟|0不限时>] [--battery <电量%|0关闭>] [--lid <1|0>]
          keepawake stop
          keepawake status
          keepawake panel
        """)
        return true

    case "status":
        let snap = PowerMonitor.shared.readSnapshot()
        let daemonState = HelperManager.shared.currentAuthState()
        let authDesc: String
        switch daemonState {
        case .ready: authDesc = "已就绪 (SMAppService 已开启且守护在线)"
        case .startingDaemon: authDesc = "已授权 (后台服务启动中)"
        case .requiresApproval: authDesc = "待在「系统设置 -> 允许在后台运行」用指纹开启"
        case .notRegistered: authDesc = "未注册 (首次开启将跳转系统设置指纹授权)"
        }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.orca.keepawake").isEmpty
        print("应用运行中: \(running ? "是" : "否")")
        print("供电模式:   \(snap.isOnACPower ? "电源供电" : "电池供电") (\(snap.batteryPercentage)%)")
        print("合盖传感器: \(snap.isLidClosed ? "已合盖" : "未合盖")")
        print("合盖防休眠: \(snap.isKernelSleepDisabled ? "已激活 (SleepDisabled=Yes)" : "未激活 (正常休眠)")")
        print("后台服务:   \(authDesc)")
        return true

    case "stop":
        DistributedNotificationCenter.default().postNotificationName(
            ipcName,
            object: nil,
            userInfo: ["action": "stop"],
            deliverImmediately: true
        )
        print("已发送停止防休眠指令。")
        return true

    case "panel":
        ensureAppRunningThen {
            DistributedNotificationCenter.default().postNotificationName(
                ipcName,
                object: nil,
                userInfo: ["action": "show"],
                deliverImmediately: true
            )
        }
        return true

    case "start":
        var payload: [String: String] = ["action": "start"]
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--minutes", "-m":
                if i + 1 < args.count { payload["minutes"] = args[i + 1]; i += 1 }
            case "--battery", "-b":
                if i + 1 < args.count { payload["battery"] = args[i + 1]; i += 1 }
            case "--lid", "-l":
                if i + 1 < args.count { payload["lid"] = args[i + 1]; i += 1 }
            default:
                break
            }
            i += 1
        }
        ensureAppRunningThen {
            DistributedNotificationCenter.default().postNotificationName(
                ipcName,
                object: nil,
                userInfo: payload,
                deliverImmediately: true
            )
        }
        print("已启动并发送防休眠守护配置。")
        return true

    default:
        return false
    }
}

private func ensureAppRunningThen(_ block: () -> Void) {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.orca.keepawake")
    if running.isEmpty {
        let appPath = "/Applications/KeepAwake.app"
        if FileManager.default.fileExists(atPath: appPath) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", appPath, "--args", "--silent"]
            try? proc.run()
            proc.waitUntilExit()
            Thread.sleep(forTimeInterval: 0.6)
        }
    }
    block()
}

if handleCLIIfRequested() {
    exit(0)
}

// Ensure single GUI instance
let existingInstances = NSRunningApplication.runningApplications(withBundleIdentifier: "com.orca.keepawake")
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }

if !existingInstances.isEmpty {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.orca.keepawake.RemoteCommand"),
        object: nil,
        userInfo: ["action": "show"],
        deliverImmediately: true
    )
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
