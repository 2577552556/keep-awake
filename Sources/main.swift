import Cocoa
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let engine = KeepAwakeEngine.shared
    private let ipcNotificationName = Notification.Name("com.orca.keepawake.RemoteCommand")

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupPopover()
        setupStatusItem()
        setupRemoteCommandListener()

        engine.onMenuBarNeedsUpdate = { [weak self] in
            self?.updateStatusButtonAppearance()
        }
        updateStatusButtonAppearance()

        // Show popover briefly after manual launch unless --silent was passed
        if !CommandLine.arguments.contains("--silent") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.showPopover()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.handleAppTermination()
    }

    // MARK: - Setup

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 368, height: 520)
        popover.contentViewController = NSHostingController(rootView: PopoverView(engine: engine))
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            presentContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        engine.refreshLaunchAtLoginState()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func updateStatusButtonAppearance() {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        if engine.isActive {
            symbolName = engine.lidProtectionActive ? "bolt.shield.fill" : "cup.and.saucer.fill"
        } else {
            symbolName = "cup.and.saucer"
        }

        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: engine.isActive ? .semibold : .regular)
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "不眠守护")?.withSymbolConfiguration(config) {
            img.isTemplate = true
            button.image = img
        }

        if let badge = engine.menuBarBadgeText {
            button.title = " " + badge
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        } else {
            button.title = ""
        }

        button.toolTip = engine.isActive
            ? "不眠守护：运行中（\(engine.lidProtectionActive ? "支持熄屏与合盖" : "支持熄屏")）"
            : "不眠守护：未开启（左键打开面板，右键快捷操作）"
    }

    // MARK: - Right-click Quick Menu

    private func presentContextMenu() {
        let menu = NSMenu()

        let statusTitle = engine.isActive
            ? "● 守护运行中（\(engine.lidProtectionActive ? "熄屏 + 合盖" : "仅熄屏")）"
            : "○ 当前未开启防休眠"
        let statusHeader = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        let battHeader = NSMenuItem(
            title: "电源状态：\(engine.power.isOnACPower ? "电源供电" : "电池供电") (\(engine.power.batteryPercentage)%)",
            action: nil,
            keyEquivalent: ""
        )
        battHeader.isEnabled = false
        menu.addItem(battHeader)
        menu.addItem(.separator())

        if engine.isActive {
            let stopItem = NSMenuItem(title: "停止防休眠守护", action: #selector(quickStop), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        } else {
            let startItem = NSMenuItem(title: "按当前预设开启", action: #selector(quickStartDefault), keyEquivalent: "")
            startItem.target = self
            menu.addItem(startItem)
        }

        menu.addItem(.separator())

        let presets: [(String, Int)] = [
            ("快捷开启：30 分钟", 30),
            ("快捷开启：1 小时", 60),
            ("快捷开启：2 小时", 120),
            ("快捷开启：4 小时", 240),
            ("快捷开启：不限时长", 0)
        ]
        for (title, mins) in presets {
            let item = NSMenuItem(title: title, action: #selector(quickStartPreset(_:)), keyEquivalent: "")
            item.target = self
            item.tag = mins
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let openPanelItem = NSMenuItem(title: "打开控制面板...", action: #selector(openPanelFromMenu), keyEquivalent: "")
        openPanelItem.target = self
        menu.addItem(openPanelItem)

        let quitItem = NSMenuItem(title: "退出不眠守护", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func quickStop() {
        engine.stop(reason: .manual)
    }

    @objc private func quickStartDefault() {
        engine.start()
    }

    @objc private func quickStartPreset(_ sender: NSMenuItem) {
        let mins: Int? = sender.tag > 0 ? sender.tag : nil
        engine.startWithPreset(minutes: mins)
    }

    @objc private func openPanelFromMenu() {
        DispatchQueue.main.async { [weak self] in
            self?.showPopover()
        }
    }

    @objc private func quitApp() {
        engine.handleAppTermination()
        NSApplication.shared.terminate(nil)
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
                self.showPopover()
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
