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
    @Published private(set) var isHelperAuthorized: Bool = false
    @Published private(set) var isBusyAuthorizing: Bool = false
    @Published var statusNotice: String? = nil
    @Published var warningMessage: String? = nil
    @Published var showCustomDuration: Bool = false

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
        self.isHelperAuthorized = HelperManager.shared.checkAuthorized()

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
        checkExternalAutoStopRecord()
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

        // Guard against immediate battery-floor trigger when unplugged
        if useBatteryLimit && power.hasBattery && !power.isOnACPower && power.batteryPercentage <= minBatteryPercent {
            warningMessage = "当前正在使用电池（\(power.batteryPercentage)%），已低于或等于设定的停止电量（\(minBatteryPercent)%）。请调低电量阈值、关闭电量限制，或接上电源后再开启。"
            return
        }

        isHelperAuthorized = HelperManager.shared.checkAuthorized()

        if allowLidClosed && !isHelperAuthorized {
            // Prompt one-time authorization, then automatically start
            authorizeHelperAndThen { [weak self] success in
                guard let self = self, success else { return }
                self.activateSession()
            }
            return
        }

        activateSession()
    }

    func authorizeHelperOnly() {
        warningMessage = nil
        authorizeHelperAndThen { [weak self] success in
            if success {
                self?.statusNotice = "合盖防休眠组件授权完成，之后开启无需再次输入密码。"
            }
        }
    }

    func uninstallHelper() {
        if isActive {
            stop(reason: .manual)
        }
        isBusyAuthorizing = true
        warningMessage = nil
        HelperManager.shared.uninstallHelper { [weak self] result in
            guard let self = self else { return }
            self.isBusyAuthorizing = false
            self.isHelperAuthorized = HelperManager.shared.checkAuthorized()
            self.power = PowerMonitor.shared.readSnapshot()
            switch result {
            case .success:
                self.statusNotice = "已卸载合盖防休眠特权组件，并恢复系统默认睡眠设置。"
            case .failure(let err):
                self.warningMessage = err.localizedDescription
            }
            self.onMenuBarNeedsUpdate?()
        }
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

        if lidProtectionActive || isHelperAuthorized {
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
        } else if isHelperAuthorized && power.isKernelSleepDisabled {
            HelperManager.shared.stopSession(allowAutoSleepIfLidClosed: false)
        }
    }

    // MARK: - Menu Bar Formatting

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
            return lidProtectionActive ? "合盖" : "常亮"
        }
        return parts.joined(separator: "·")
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

    private func activateSession() {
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

        if allowLidClosed && isHelperAuthorized {
            let deadlineEpoch = endDate.map { Int($0.timeIntervalSince1970) } ?? 0
            let minBatt = useBatteryLimit ? minBatteryPercent : 0
            let ok = HelperManager.shared.startOrUpdateSession(
                isUpdate: false,
                deadlineEpoch: deadlineEpoch,
                minBattery: minBatt
            )
            lidProtectionActive = ok
            if !ok {
                warningMessage = "合盖防休眠启动失败，当前仅生效「熄屏不休眠」。请重新授权合盖组件。"
            }
        } else {
            lidProtectionActive = false
        }

        isActive = true
        power = PowerMonitor.shared.readSnapshot()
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
            isHelperAuthorized = HelperManager.shared.checkAuthorized()
            if isHelperAuthorized {
                syncHelperWatchdog(isStart: true)
            } else {
                authorizeHelperAndThen { [weak self] success in
                    guard let self = self else { return }
                    if success && self.isActive {
                        self.syncHelperWatchdog(isStart: true)
                    } else {
                        self.isInternalSync = true
                        self.allowLidClosed = false
                        self.isInternalSync = false
                    }
                }
            }
        } else {
            HelperManager.shared.stopSession(allowAutoSleepIfLidClosed: false)
            lidProtectionActive = false
            power = PowerMonitor.shared.readSnapshot()
            onMenuBarNeedsUpdate?()
        }
    }

    private func syncHelperWatchdog(isStart: Bool = false) {
        guard isActive, allowLidClosed, isHelperAuthorized else { return }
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

    private func authorizeHelperAndThen(completion: @escaping (Bool) -> Void) {
        guard !isBusyAuthorizing else { return }
        isBusyAuthorizing = true
        HelperManager.shared.installHelper { [weak self] result in
            guard let self = self else { return }
            self.isBusyAuthorizing = false
            self.isHelperAuthorized = HelperManager.shared.checkAuthorized()
            switch result {
            case .success:
                if self.isHelperAuthorized {
                    completion(true)
                } else {
                    self.warningMessage = "授权完成但未能验证特权组件状态，请确认当前账户属于管理员（admin）组。"
                    completion(false)
                }
            case .failure(let err):
                self.warningMessage = err.localizedDescription
                completion(false)
            }
            self.onMenuBarNeedsUpdate?()
        }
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
        checkExternalAutoStopRecord()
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

        // 1. Check external root watchdog stop record first
        if lidProtectionActive && !power.isKernelSleepDisabled {
            checkExternalAutoStopRecord()
            if !isActive { return }
        }

        // 2. Check duration deadline
        if useDurationLimit, let end = endDate, Date() >= end {
            stop(reason: .durationReached)
            return
        }

        // 3. Check battery threshold when running on Battery Power
        if useBatteryLimit && power.hasBattery && !power.isOnACPower && power.batteryPercentage <= minBatteryPercent {
            stop(reason: .batteryReached(power.batteryPercentage))
            return
        }

        // 4. Optional: follow Orca lifecycle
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
