import Cocoa
import SwiftUI

struct PopoverView: View {
    @ObservedObject var engine: KeepAwakeEngine

    private let durationPresets: [(label: String, minutes: Int?)] = [
        ("30 分钟", 30),
        ("1 小时", 60),
        ("2 小时", 120),
        ("4 小时", 240),
        ("8 小时", 480),
        ("不限时", nil)
    ]

    private let batteryPresets: [Int?] = [nil, 15, 20, 30, 50]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            primaryStatusSection
            feedbackBanners
            modeSection
            durationSection
            batterySection
            footerSection
        }
        .padding(14)
        .frame(width: 356)
    }

    // MARK: - Header Bar (页眉)

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("不眠守护")
                .font(.system(size: 15, weight: .bold))

            Spacer()

            Text(powerSummaryText)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Primary Status & Main Action Button

    private var primaryStatusSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if engine.isActive {
                HStack(alignment: .firstTextBaseline) {
                    Text(engine.lidProtectionActive ? "运行中 · 熄屏 + 合盖" : "运行中 · 仅熄屏")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.green)

                    Spacer()

                    if let end = engine.endDate {
                        Text("预计 \(Self.shortTimeFormatter.string(from: end)) 结束")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                }

                if let rem = engine.remainingSeconds {
                    Text(KeepAwakeEngine.formatDetailedCountdown(rem))
                        .font(.system(size: 26, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(.primary)
                } else {
                    Text("不限时长 · 持续守护")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.primary)
                }

                Text(activeSummarySubtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(engine.pendingActivateAfterApproval ? "等待系统设置开启后台运行权限" : "当前未开启防休眠")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(engine.pendingActivateAfterApproval ? .orange : .primary)

                Text(inactiveSummarySubtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if engine.pendingActivateAfterApproval && engine.daemonState != .ready {
                HStack(spacing: 8) {
                    Button("打开系统设置完成授权") {
                        engine.openLoginItemsSettings()
                    }
                    .buttonStyle(PrimaryActionButtonStyle(isDestructive: false))

                    Button("取消") {
                        engine.stop(reason: .manual)
                    }
                    .buttonStyle(CompactActionButtonStyle(verticalPadding: 8, horizontalPadding: 14, fontSize: 12.5))
                }
            } else {
                Button(primaryActionTitle) {
                    engine.toggle()
                }
                .buttonStyle(PrimaryActionButtonStyle(isDestructive: engine.isActive))
                .disabled(engine.daemonState == .startingDaemon && engine.pendingActivateAfterApproval)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(engine.isActive ? Color.green.opacity(0.07) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(engine.isActive ? Color.green.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Text Notices & Warnings

    @ViewBuilder
    private var feedbackBanners: some View {
        if let warn = engine.warningMessage {
            HStack(alignment: .center, spacing: 8) {
                Text(warn)
                    .font(.system(size: 11))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("关闭") {
                    engine.warningMessage = nil
                }
                .buttonStyle(CompactActionButtonStyle())
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.orange.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.orange.opacity(0.28), lineWidth: 1)
            )
        } else if let notice = engine.statusNotice {
            HStack(alignment: .center, spacing: 8) {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("关闭") {
                    engine.statusNotice = nil
                }
                .buttonStyle(CompactActionButtonStyle())
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    // MARK: - Mode Selection (纯文字 + 按钮)

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("守护范围")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("电源与电池均生效")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 6) {
                Button("仅熄屏") {
                    engine.allowLidClosed = false
                }
                .buttonStyle(SelectableButtonStyle(isSelected: !engine.allowLidClosed))

                Button("熄屏 + 合盖") {
                    engine.allowLidClosed = true
                }
                .buttonStyle(SelectableButtonStyle(isSelected: engine.allowLidClosed))
            }

            if engine.allowLidClosed {
                switch engine.daemonState {
                case .ready:
                    Text("后台服务已授权，支持合盖运行与低电量自动休眠")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                case .startingDaemon:
                    Text("后台守护服务正在启动...")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                case .requiresApproval:
                    HStack(spacing: 8) {
                        Text("需在系统设置中开启「不眠守护」后台权限")
                            .font(.system(size: 10.5))
                            .foregroundColor(.orange)
                        Spacer(minLength: 4)
                        Button("打开设置") {
                            engine.openLoginItemsSettings()
                        }
                        .buttonStyle(CompactActionButtonStyle())
                    }
                case .notRegistered:
                    HStack(spacing: 8) {
                        Text("首次使用合盖模式需在系统设置中指纹授权")
                            .font(.system(size: 10.5))
                            .foregroundColor(.orange)
                        Spacer(minLength: 4)
                        Button("指纹授权") {
                            engine.authorizeHelperOnly()
                        }
                        .buttonStyle(CompactActionButtonStyle())
                    }
                }
            } else {
                Text("熄屏或锁屏时保持进程与网络不断连，合盖仍正常休眠")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }
        }
        .padding(10)
        .background(sectionBackground)
    }

    // MARK: - Duration Limit Section (纯文字 + 按钮)

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("持续时长")
                    .font(.system(size: 12, weight: .semibold))

                Spacer()

                Text(engine.useDurationLimit ? formatDurationChinese(engine.durationMinutes) : "不限时")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.secondary)

                Button(isShowingCustomDurationBar ? "收起" : "自定义") {
                    if isShowingCustomDurationBar {
                        engine.showCustomDuration = false
                    } else {
                        engine.useDurationLimit = true
                        engine.showCustomDuration = true
                    }
                }
                .buttonStyle(CompactActionButtonStyle())
            }

            let columns = [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6)
            ]

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(durationPresets, id: \.label) { preset in
                    Button(preset.label) {
                        selectDurationPreset(preset.minutes)
                    }
                    .buttonStyle(SelectableButtonStyle(isSelected: isPresetSelected(preset.minutes)))
                }
            }

            if isShowingCustomDurationBar {
                HStack(spacing: 6) {
                    Button("-1h") {
                        adjustCustomDuration(by: -60)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(engine.durationMinutes <= 5)

                    Button("-5m") {
                        adjustCustomDuration(by: -5)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(engine.durationMinutes <= 5)

                    Text(formattedCustomHoursMinutes)
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)

                    Button("+5m") {
                        adjustCustomDuration(by: 5)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(engine.durationMinutes >= 72 * 60)

                    Button("+1h") {
                        adjustCustomDuration(by: 60)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(engine.durationMinutes >= 72 * 60)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(sectionBackground)
    }

    // MARK: - Battery Floor Section (纯文字 + 按钮，无滑块图表)

    private var batterySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("电量下限")
                    .font(.system(size: 12, weight: .semibold))

                Spacer()

                if engine.useBatteryLimit {
                    Button("-5%") {
                        engine.minBatteryPercent = max(5, engine.minBatteryPercent - 5)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(engine.minBatteryPercent <= 5)

                    Text("≤ \(engine.minBatteryPercent)% 停止")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.primary)

                    Button("+5%") {
                        engine.minBatteryPercent = min(90, engine.minBatteryPercent + 5)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(engine.minBatteryPercent >= 90)
                } else {
                    Text("不限电量")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 6) {
                ForEach(batteryPresets, id: \.self) { preset in
                    let label = preset.map { "\($0)%" } ?? "不限"
                    let selected = isBatteryPresetSelected(preset)
                    Button(label) {
                        if let pct = preset {
                            engine.useBatteryLimit = true
                            engine.minBatteryPercent = pct
                        } else {
                            engine.useBatteryLimit = false
                        }
                    }
                    .buttonStyle(SelectableButtonStyle(isSelected: selected))
                }
            }

            if engine.useBatteryLimit {
                if engine.power.hasBattery && !engine.power.isOnACPower && engine.power.batteryPercentage <= engine.minBatteryPercent {
                    Text("当前电池电量 \(engine.power.batteryPercentage)% 已不高于设定下限 \(engine.minBatteryPercent)%")
                        .font(.system(size: 10.5))
                        .foregroundColor(.orange)
                } else {
                    Text("电池放电至 \(engine.minBatteryPercent)% 时自动结束，合盖状态下将立即休眠")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(10)
        .background(sectionBackground)
    }

    // MARK: - Footer Preferences & System Buttons (纯按钮)

    private var footerSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button("顶栏计时: \(engine.showStatusInMenuBar ? "开" : "关")") {
                    engine.showStatusInMenuBar.toggle()
                }
                .buttonStyle(SelectableButtonStyle(isSelected: engine.showStatusInMenuBar, prominentSelection: false, fontSize: 10.5))

                Button("随 Orca 退出: \(engine.followOrcaProcess ? "开" : "关")") {
                    engine.followOrcaProcess.toggle()
                }
                .buttonStyle(SelectableButtonStyle(isSelected: engine.followOrcaProcess, prominentSelection: false, fontSize: 10.5))

                Button("开机自启: \(engine.launchAtLogin ? "开" : "关")") {
                    engine.setLaunchAtLogin(!engine.launchAtLogin)
                }
                .buttonStyle(SelectableButtonStyle(isSelected: engine.launchAtLogin, prominentSelection: false, fontSize: 10.5))
            }

            HStack(spacing: 6) {
                Button("后台权限设置") {
                    engine.openLoginItemsSettings()
                }
                .buttonStyle(CompactActionButtonStyle())

                if engine.daemonState != .notRegistered {
                    Button("撤销授权") {
                        engine.uninstallHelper()
                    }
                    .buttonStyle(CompactActionButtonStyle())
                }

                Spacer()

                Button("退出程序") {
                    engine.handleAppTermination()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(CompactActionButtonStyle())
            }
        }
    }

    // MARK: - Shared Styling & Computed Helpers

    private var sectionBackground: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(Color.primary.opacity(0.03))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
    }

    private var primaryActionTitle: String {
        if engine.daemonState == .startingDaemon && engine.pendingActivateAfterApproval {
            return "后台服务启动中..."
        }
        return engine.isActive ? "停止防休眠" : "开启防休眠"
    }

    private var powerSummaryText: String {
        guard engine.power.hasBattery else {
            return "电源供电"
        }
        let pct = engine.power.batteryPercentage
        if engine.power.isOnACPower {
            return engine.power.isCharging ? "电源充电 \(pct)%" : "电源供电 \(pct)%"
        }
        return "电池供电 \(pct)%"
    }

    private var activeSummarySubtitle: String {
        var conditions: [String] = []
        if engine.useDurationLimit {
            conditions.append("倒计时归零")
        }
        if engine.useBatteryLimit {
            conditions.append("电池 ≤ \(engine.minBatteryPercent)%")
        }
        if engine.followOrcaProcess {
            conditions.append("Orca 退出")
        }
        if conditions.isEmpty {
            return "手动停止前将持续保持进程与 Wi-Fi 活跃"
        }
        return "自动恢复休眠条件：" + conditions.joined(separator: " / ")
    }

    private var inactiveSummarySubtitle: String {
        let lidText = engine.allowLidClosed ? "熄屏 + 合盖" : "仅熄屏"
        let durText = engine.useDurationLimit ? formatDurationChinese(engine.durationMinutes) : "不限时长"
        let battText = engine.useBatteryLimit ? "电量 ≤ \(engine.minBatteryPercent)% 停止" : "不限电量"
        return "预设：\(lidText) · \(durText) · \(battText)"
    }

    private var isShowingCustomDurationBar: Bool {
        engine.showCustomDuration || (engine.useDurationLimit && !isMatchingAnyStandardPreset)
    }

    private var formattedCustomHoursMinutes: String {
        let h = engine.durationMinutes / 60
        let m = engine.durationMinutes % 60
        return String(format: "%d 小时 %02d 分", h, m)
    }

    private func adjustCustomDuration(by deltaMinutes: Int) {
        engine.useDurationLimit = true
        let updated = max(5, min(72 * 60, engine.durationMinutes + deltaMinutes))
        engine.durationMinutes = updated
    }

    private func isPresetSelected(_ presetMinutes: Int?) -> Bool {
        if let mins = presetMinutes {
            return engine.useDurationLimit && engine.durationMinutes == mins
        } else {
            return !engine.useDurationLimit
        }
    }

    private var isMatchingAnyStandardPreset: Bool {
        for p in durationPresets {
            if let m = p.minutes, m == engine.durationMinutes {
                return true
            }
        }
        return false
    }

    private func selectDurationPreset(_ presetMinutes: Int?) {
        if let mins = presetMinutes {
            engine.useDurationLimit = true
            engine.durationMinutes = mins
        } else {
            engine.useDurationLimit = false
            engine.showCustomDuration = false
        }
    }

    private func isBatteryPresetSelected(_ preset: Int?) -> Bool {
        if let pct = preset {
            return engine.useBatteryLimit && engine.minBatteryPercent == pct
        } else {
            return !engine.useBatteryLimit
        }
    }

    private func formatDurationChinese(_ mins: Int) -> String {
        let h = mins / 60
        let m = mins % 60
        if h > 0 && m > 0 { return "\(h) 小时 \(m) 分" }
        if h > 0 { return "\(h) 小时" }
        return "\(m) 分钟"
    }

    private static let shortTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()
}

// MARK: - Pure Text Button Styles

private final class HoverState: ObservableObject {
    @Published var isHovered: Bool = false
}

private struct HoverContainer<Content: View>: View {
    @StateObject private var state = HoverState()
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(state.isHovered)
            .onHover { hovering in
                if state.isHovered != hovering {
                    state.isHovered = hovering
                }
            }
    }
}

private struct PrimaryActionButtonStyle: ButtonStyle {
    let isDestructive: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HoverContainer { isHovered in
            let baseColor = isDestructive ? Color.red : Color.accentColor
            let opacity: Double = {
                if !isEnabled { return 0.5 }
                if configuration.isPressed { return 0.76 }
                if isHovered { return 0.92 }
                return isDestructive ? 0.86 : 1.0
            }()

            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(baseColor.opacity(opacity))
                )
                .contentShape(Rectangle())
        }
    }
}

private struct SelectableButtonStyle: ButtonStyle {
    let isSelected: Bool
    var prominentSelection: Bool = true
    var fontSize: CGFloat = 11

    func makeBody(configuration: Configuration) -> some View {
        HoverContainer { isHovered in
            let fill: Color = {
                if isSelected {
                    if prominentSelection {
                        return Color.accentColor.opacity(configuration.isPressed ? 0.82 : (isHovered ? 0.94 : 1.0))
                    } else {
                        return Color.accentColor.opacity(configuration.isPressed ? 0.24 : (isHovered ? 0.20 : 0.14))
                    }
                } else {
                    if configuration.isPressed { return Color.primary.opacity(0.13) }
                    if isHovered { return Color.primary.opacity(0.09) }
                    return Color.primary.opacity(0.05)
                }
            }()

            let strokeColor: Color = {
                if isSelected {
                    return prominentSelection ? Color.clear : Color.accentColor.opacity(0.4)
                }
                return Color.primary.opacity(0.08)
            }()

            let textColor: Color = {
                if isSelected {
                    return prominentSelection ? .white : .primary
                }
                return .primary
            }()

            configuration.label
                .font(.system(
                    size: fontSize,
                    weight: isSelected ? .semibold : .regular
                ))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundColor(textColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(strokeColor, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
    }
}

private struct CompactActionButtonStyle: ButtonStyle {
    var verticalPadding: CGFloat = 4
    var horizontalPadding: CGFloat = 8
    var fontSize: CGFloat = 11

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HoverContainer { isHovered in
            let fillOpacity: Double = {
                if !isEnabled { return 0.03 }
                if configuration.isPressed { return 0.15 }
                if isHovered { return 0.10 }
                return 0.055
            }()

            configuration.label
                .font(.system(size: fontSize, weight: .medium))
                .lineLimit(1)
                .foregroundColor(isEnabled ? .primary : .secondary.opacity(0.5))
                .padding(.vertical, verticalPadding)
                .padding(.horizontal, horizontalPadding)
                .background(
                    RoundedRectangle(cornerRadius: 5.5)
                        .fill(Color.primary.opacity(fillOpacity))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5)
                        .stroke(Color.primary.opacity(isEnabled ? 0.10 : 0.04), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
    }
}
