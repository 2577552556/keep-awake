import Cocoa
import Combine
import IOKit.pwr_mgt
import ServiceManagement
import UserNotifications

enum StopReason {
    case manual
    case durationReached
    case batteryReached(Int)
    case orcaExited
    case appTerminating
}

final class KeepAwakeEngine: ObservableObject {
    static let shared = KeepAwakeEngine()

    // MARK: - User Settings (Persisted)
    @Published var allowLidClosed: Bool {
        didSet {
            UserDefaults.standard.set(allowLidClosed, forKey: Keys.allowLidClosed)
            if !allowLidClosed {
                pendingActivateAfterApproval = false
            }
            if isActive && !isInternalSync {
                handleAllowLidClosedChangedWhileActive()
            }
        }
    }

    @Published var useDurationLimit: Bool {
        didSet {
            UserDefaults.standard.set(useDurationLimit, forKey: Keys.useDurationLimit)
            if isActive && !isInternalSync {
                recalculateDeadlineWhileActive()
            }
        }
    }

    @Published var durationMinutes: Int {
        didSet {
            let clamped = max(1, min(72 * 60, durationMinutes))
            if durationMinutes != clamped {
                durationMinutes = clamped
                return
            }
            UserDefaults.standard.set(durationMinutes, forKey: Keys.durationMinutes)
            if isActive && useDurationLimit && !isInternalSync {
                recalculateDeadlineWhileActive()
            }
        }
    }

    @Published var useBatteryLimit: Bool {
        didSet {
            UserDefaults.standard.set(useBatteryLimit, forKey: Keys.useBatteryLimit)
            if isActive && !isInternalSync {
                syncHelperWatchdog()
                evaluateStopConditions()
            }
        }
    }

    @Published var minBatteryPercent: Int {
        didSet {
            let clamped = max(5, min(95, minBatteryPercent))
            if minBatteryPercent != clamped {
                minBatteryPercent = clamped
                return
            }
            UserDefaults.standard.set(minBatteryPercent, forKey: Keys.minBatteryPercent)
            if isActive && useBatteryLimit && !isInternalSync {
                syncHelperWatchdog()
                evaluateStopConditions()
            }
        }
    }

    @Published var followOrcaProcess: Bool {
        didSet {
            UserDefaults.standard.set(followOrcaProcess, forKey: Keys.followOrcaProcess)
        }
    }

    @Published var showStatusInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showStatusInMenuBar, forKey: Keys.showStatusInMenuBar)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published var launchAtLogin: Bool = false

    // MARK: - Live Runtime State
    @Published private(set) var isActive: Bool = false
    @Published private(set) var lidProtectionActive: Bool = false
    @Published private(set) var startDate: Date? = nil
    @Published private(set) var endDate: Date? = nil
    @Published private(set) var remainingSeconds: Int? = nil
    @Published private(set) var power: PowerSnapshot = .initial
    @Published private(set) var daemonState: DaemonAuthState = .notRegistered
    @Published private(set) var pendingActivateAfterApproval: Bool = false
    @Published var statusNotice: String? = nil
    @Published var warningMessage: String? = nil
    @Published var showCustomDuration: Bool = false

    var isHelperAuthorized: Bool {
        daemonState == .ready
    }

    var onMenuBarNeedsUpdate: (() -> Void)?

    private var assertionID: IOPMAssertionID = IOPMAssertionID(0)
    private var hasAssertion: Bool = false
    private var activityToken: NSObjectProtocol? = nil
    private var tickTimer: Timer? = nil
    private var isInternalSync = false

    private enum Keys {
        static let allowLidClosed = "keepawake.allowLidClosed"
        static let useDurationLimit = "keepawake.useDurationLimit"
        static let durationMinutes = "keepawake.durationMinutes"
        static let useBatteryLimit = "keepawake.useBatteryLimit"
        static let minBatteryPercent = "keepawake.minBatteryPercent"
        static let followOrcaProcess = "keepawake.followOrcaProcess"
        static let showStatusInMenuBar = "keepawake.showStatusInMenuBar"
    }

    private init() {
        let ud = UserDefaults.standard
        ud.register(defaults: [
            Keys.allowLidClosed: true,
            Keys.useDurationLimit: true,
            Keys.durationMinutes: 120,
            Keys.useBatteryLimit: true,
            Keys.minBatteryPercent: 20,
            Keys.followOrcaProcess: false,
            Keys.showStatusInMenuBar: true
        ])

        self.allowLidClosed = ud.bool(forKey: Keys.allowLidClosed)
        self.useDurationLimit = ud.bool(forKey: Keys.useDurationLimit)
        self.durationMinutes = max(1, ud.integer(forKey: Keys.durationMinutes))
        self.useBatteryLimit = ud.bool(forKey: Keys.useBatteryLimit)
        self.minBatteryPercent = max(5, min(95, ud.integer(forKey: Keys.minBatteryPercent)))
        self.followOrcaProcess = ud.bool(forKey: Keys.followOrcaProcess)
        self.showStatusInMenuBar = ud.bool(forKey: Keys.showStatusInMenuBar)

        refreshLaunchAtLoginState()
        self.power = PowerMonitor.shared.readSnapshot()
        self.daemonState = HelperManager.shared.currentAuthState()

        PowerMonitor.shared.onPowerChanged = { [weak self] in
            self?.handleTick()
        }
        PowerMonitor.shared.startObserving()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleSystemDidWake()
        }

        requestNotificationsIfBundled()
        startMonitorTimer()
        if daemonState == .ready {
            checkExternalAutoStopRecord()
        }
    }

    // MARK: - Public Controls

    func toggle() {
        if isActive {
            stop(reason: .manual)
        } else {
            start()
        }
    }

    func startWithPreset(minutes: Int?) {
        isInternalSync = true
        if let mins = minutes {
            useDurationLimit = true
            durationMinutes = mins
        } else {
            useDurationLimit = false
        }
        isInternalSync = false

        if isActive {
            recalculateDeadlineWhileActive()
        } else {
            start()
        }
    }

    func start() {
        warningMessage = nil
        statusNotice = nil
        power = PowerMonitor.shared.readSnapshot()

        if useBatteryLimit && power.hasBattery && !power.isOnACPower && power.batteryPercentage <= minBatteryPercent {
            warningMessage = "当前正在使用电池（\(power.batteryPercentage)%），已低于或等于设定的停止电量（\(minBatteryPercent)%）。请调低电量阈值、关闭电量限制，或接上电源后再开启。"
            return
        }

        daemonState = HelperManager.shared.currentAuthState()

        if allowLidClosed && daemonState != .ready {
            pendingActivateAfterApproval = true
            requestDaemonApprovalFlow()
            return
        }

        pendingActivateAfterApproval = false
        activateSession()
    }

    func authorizeHelperOnly() {
        warningMessage = nil
        statusNotice = nil
        requestDaemonApprovalFlow()
    }

    func openLoginItemsSettings() {
        HelperManager.shared.openSystemSettingsLoginItems()
    }

    func uninstallHelper() {
        pendingActivateAfterApproval = false
        if isActive {
            stop(reason: .manual)
        }
        warningMessage = nil
        switch HelperManager.shared.unregisterDaemon() {
        case .success:
            daemonState = HelperManager.shared.currentAuthState()
            power = PowerMonitor.shared.readSnapshot()
            statusNotice = "已取消合盖后台服务注册，并恢复系统默认睡眠策略。"
        case .failure(let err):
            warningMessage = err.localizedDescription
        }
        onMenuBarNeedsUpdate?()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                warningMessage = "设置开机自启失败：\(error.localizedDescription)"
            }
            refreshLaunchAtLoginState()
        }
    }

    func refreshLaunchAtLoginState() {
        if #available(macOS 13.0, *) {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func stop(reason: StopReason) {
        pendingActivateAfterApproval = false
        let wasActive = isActive
        let shouldAutoSleepClosedLid: Bool
        switch reason {
        case .durationReached, .batteryReached, .orcaExited:
            shouldAutoSleepClosedLid = true
        case .manual, .appTerminating:
            shouldAutoSleepClosedLid = false
        }

        releaseIOPMAssertion()
        endProcessActivity()

        if lidProtectionActive || daemonState == .ready {
            HelperManager.shared.stopSession(allowAutoSleepIfLidClosed: shouldAutoSleepClosedLid)
        }

        isActive = false
        lidProtectionActive = false
        startDate = nil
        endDate = nil
        remainingSeconds = nil
        power = PowerMonitor.shared.readSnapshot()

        if wasActive {
            let timeStr = Self.timeFormatter.string(from: Date())
            switch reason {
            case .manual:
                statusNotice = "已于 \(timeStr) 手动停止守护，系统休眠策略已恢复。"
            case .durationReached:
                let msg = "已于 \(timeStr) 达到设定时长，自动恢复系统休眠。"
                statusNotice = msg
                sendNotification(title: "不眠守护已自动结束", body: msg)
            case .batteryReached(let pct):
                let msg = "已于 \(timeStr) 电池电量降至 \(pct)%（阈值 \(minBatteryPercent)%），已自动停止守护并恢复休眠。"
                statusNotice = msg
                sendNotification(title: "低电量保护已触发", body: msg)
            case .orcaExited:
                let msg = "检测到 Orca 已退出，已于 \(timeStr) 自动结束防休眠守护。"
                statusNotice = msg
                sendNotification(title: "不眠守护已跟随 Orca 结束", body: msg)
            case .appTerminating:
                break
            }
        }

        onMenuBarNeedsUpdate?()
    }

    func handleAppTermination() {
        if isActive || lidProtectionActive {
            stop(reason: .appTerminating)
        } else if daemonState == .ready && power.isKernelSleepDisabled {
            HelperManager.shared.stopSession(allowAutoSleepIfLidClosed: false)
        }
    }

    // MARK: - Menu Bar Formatting

    var menuBarTitleText: String {
        if !isActive {
            return pendingActivateAfterApproval ? "不眠 · 待授权" : "不眠"
        }
        guard showStatusInMenuBar, let badge = menuBarBadgeText else {
            return "不眠 · 运行中"
        }
        return "不眠 · \(badge)"
    }

    var menuBarBadgeText: String? {
        guard isActive, showStatusInMenuBar else { return nil }
        var parts: [String] = []
        if let rem = remainingSeconds {
            parts.append(Self.formatCompactCountdown(rem))
        }
        if useBatteryLimit && power.hasBattery && !power.isOnACPower {
            parts.append("≥\(minBatteryPercent)%")
        }
        if parts.isEmpty {
            return lidProtectionActive ? "合盖" : "熄屏"
        }
        return parts.joined(separator: " · ")
    }

    static func formatCompactCountdown(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 {
            return String(format: "%dh%02dm", h, m)
        } else if m > 0 {
            return String(format: "%dm%02ds", m, sec)
        } else {
            return String(format: "%ds", sec)
        }
    }

    static func formatDetailedCountdown(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        return String(format: "%02d:%02d:%02d", h, m, sec)
    }

    // MARK: - Internal Session Activation & Sync

    private func requestDaemonApprovalFlow() {
        switch HelperManager.shared.registerAndRequestApproval() {
        case .success(let newState):
            daemonState = newState
            switch newState {
            case .ready:
                if pendingActivateAfterApproval {
                    pendingActivateAfterApproval = false
                    activateSession()
                } else {
                    statusNotice = "合盖后台服务已就绪。"
                }
            case .startingDaemon:
                statusNotice = "后台服务正在启动中，完成后将自动生效..."
            case .requiresApproval:
                statusNotice = "已打开「系统设置 → 登录项与扩展」，请在「允许在后台运行」中开启「不眠守护」（支持当前账号指纹 Touch ID），开启后将自动生效。"
            case .notRegistered:
                break
            }
        case .failure(let err):
            pendingActivateAfterApproval = false
            warningMessage = err.localizedDescription
        }
        onMenuBarNeedsUpdate?()
    }

    private func activateSession(notifyAutoActivated: Bool = false) {
        let now = Date()
        startDate = now
        if useDurationLimit {
            let target = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
            endDate = target
            remainingSeconds = durationMinutes * 60
        } else {
            endDate = nil
            remainingSeconds = nil
        }

        acquireIOPMAssertion()
        beginProcessActivity()

        if allowLidClosed && daemonState == .ready {
            let deadlineEpoch = endDate.map { Int($0.timeIntervalSince1970) } ?? 0
            let minBatt = useBatteryLimit ? minBatteryPercent : 0
            let ok = HelperManager.shared.startOrUpdateSession(
                isUpdate: false,
                deadlineEpoch: deadlineEpoch,
                minBattery: minBatt
            )
            lidProtectionActive = ok
            if !ok {
                warningMessage = "合盖守护连接未响应，当前仅生效「熄屏不休眠」。请稍候重试。"
            }
        } else {
            lidProtectionActive = false
        }

        isActive = true
        power = PowerMonitor.shared.readSnapshot()

        if notifyAutoActivated && lidProtectionActive {
            let msg = "指纹授权已完成，已自动开启熄屏与合盖防休眠守护。"
            statusNotice = msg
            sendNotification(title: "不眠守护已开启", body: msg)
        }

        onMenuBarNeedsUpdate?()
    }

    private func recalculateDeadlineWhileActive() {
        guard isActive else { return }
        if useDurationLimit {
            let target = Date().addingTimeInterval(TimeInterval(durationMinutes * 60))
            endDate = target
            remainingSeconds = durationMinutes * 60
        } else {
            endDate = nil
            remainingSeconds = nil
        }
        syncHelperWatchdog()
        onMenuBarNeedsUpdate?()
    }

    private func handleAllowLidClosedChangedWhileActive() {
        guard isActive else { return }
        if allowLidClosed {
            daemonState = HelperManager.shared.currentAuthState()
            if daemonState == .ready {
                syncHelperWatchdog(isStart: true)
            } else {
                requestDaemonApprovalFlow()
            }
        } else {
            HelperManager.shared.stopSession(allowAutoSleepIfLidClosed: false)
            lidProtectionActive = false
            power = PowerMonitor.shared.readSnapshot()
            onMenuBarNeedsUpdate?()
        }
    }

    private func syncHelperWatchdog(isStart: Bool = false) {
        guard isActive, allowLidClosed, daemonState == .ready else { return }
        let deadlineEpoch = endDate.map { Int($0.timeIntervalSince1970) } ?? 0
        let minBatt = useBatteryLimit ? minBatteryPercent : 0
        let ok = HelperManager.shared.startOrUpdateSession(
            isUpdate: !isStart,
            deadlineEpoch: deadlineEpoch,
            minBattery: minBatt
        )
        lidProtectionActive = ok
        power = PowerMonitor.shared.readSnapshot()
    }

    // MARK: - Monitoring Loop

    private func startMonitorTimer() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.handleTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.tickTimer = timer
    }

    private func handleSystemDidWake() {
        daemonState = HelperManager.shared.currentAuthState()
        if daemonState == .ready {
            checkExternalAutoStopRecord()
        }
        handleTick()
    }

    private func checkExternalAutoStopRecord() {
        guard let record = HelperManager.shared.consumeAutoStopRecord() else { return }
        let timeStr = Self.timeFormatter.string(from: record.date)
        if isActive {
            releaseIOPMAssertion()
            endProcessActivity()
            isActive = false
            lidProtectionActive = false
            startDate = nil
            endDate = nil
            remainingSeconds = nil
        }

        switch record.reason {
        case "duration":
            statusNotice = "上次守护已于 \(timeStr) 达到设定时长自动结束并休眠。"
        case "battery":
            statusNotice = "上次守护已于 \(timeStr) 因电量降至 \(record.detail)% 自动结束并休眠。"
        default:
            break
        }
        power = PowerMonitor.shared.readSnapshot()
        onMenuBarNeedsUpdate?()
    }

    private func handleTick() {
        power = PowerMonitor.shared.readSnapshot()
        let prevState = daemonState
        let newState = HelperManager.shared.currentAuthState()
        if newState != prevState {
            daemonState = newState
        }

        // Automatically complete activation as soon as user approves with Touch ID in System Settings!
        if newState == .ready {
            if pendingActivateAfterApproval && !isActive {
                pendingActivateAfterApproval = false
                if !(useBatteryLimit && power.hasBattery && !power.isOnACPower && power.batteryPercentage <= minBatteryPercent) {
                    activateSession(notifyAutoActivated: true)
                    return
                }
            } else if isActive && allowLidClosed && !lidProtectionActive {
                syncHelperWatchdog(isStart: true)
                statusNotice = "指纹授权已完成，合盖防休眠保护已激活。"
                onMenuBarNeedsUpdate?()
            }
        }

        if !isActive {
            return
        }

        if let end = endDate {
            let rem = Int(ceil(end.timeIntervalSinceNow))
            remainingSeconds = max(0, rem)
        } else {
            remainingSeconds = nil
        }

        evaluateStopConditions()
        onMenuBarNeedsUpdate?()
    }

    private func evaluateStopConditions() {
        guard isActive else { return }

        if lidProtectionActive && !power.isKernelSleepDisabled {
            checkExternalAutoStopRecord()
            if !isActive { return }
        }

        if useDurationLimit, let end = endDate, Date() >= end {
            stop(reason: .durationReached)
            return
        }

        if useBatteryLimit && power.hasBattery && !power.isOnACPower && power.batteryPercentage <= minBatteryPercent {
            stop(reason: .batteryReached(power.batteryPercentage))
            return
        }

        if followOrcaProcess && !isOrcaRunning() {
            stop(reason: .orcaExited)
            return
        }
    }

    private func isOrcaRunning() -> Bool {
        for app in NSWorkspace.shared.runningApplications {
            if app.localizedName == "Orca" || app.bundleURL?.lastPathComponent == "Orca.app" {
                return true
            }
        }
        return false
    }

    // MARK: - Low-level Assertions

    private func acquireIOPMAssertion() {
        guard !hasAssertion else { return }
        var id = IOPMAssertionID(0)
        let reason = "KeepAwake: Keep processes and Wi-Fi running while display/lid is closed" as CFString
        let kr = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &id
        )
        if kr == kIOReturnSuccess {
            assertionID = id
            hasAssertion = true
        }
    }

    private func releaseIOPMAssertion() {
        guard hasAssertion else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = IOPMAssertionID(0)
        hasAssertion = false
    }

    private func beginProcessActivity() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "KeepAwake active countdown and battery floor monitor"
        )
    }

    private func endProcessActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    // MARK: - Notifications

    private func requestNotificationsIfBundled() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendNotification(title: String, body: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()
}
