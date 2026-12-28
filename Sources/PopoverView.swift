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

    private let batteryPresets: [Int] = [15, 20, 30, 50]

    var body: some View {
        VStack(spacing: 12) {
            headerBar
            heroStatusCard
            feedbackBanners
            modeSection
            durationSection
            batterySection
            footerSection
        }
        .padding(14)
        .frame(width: 368)
    }

    // MARK: - Top Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: engine.isActive ? "bolt.shield.fill" : "cup.and.saucer.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(engine.isActive ? .green : .secondary)

            Text("不眠守护")
                .font(.system(size: 14, weight: .bold))

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: powerIconName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(powerIconColor)
                if engine.power.hasBattery {
                    Text("\(engine.power.isOnACPower ? "电源" : "电池") \(engine.power.batteryPercentage)%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                } else {
                    Text("电源供电")
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.06))
            .clipShape(Capsule())
        }
    }

    // MARK: - Hero Status Card

    private var heroStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Circle()
                    .fill(engine.isActive ? Color.green : (engine.pendingActivateAfterApproval ? Color.orange : Color.secondary.opacity(0.45)))
                    .frame(width: 9, height: 9)
                    .shadow(color: engine.isActive ? Color.green.opacity(0.7) : .clear, radius: 4)

                Text(activeTitleText)
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                if engine.isActive {
                    Text(engine.lidProtectionActive ? "熄屏 + 合盖" : "仅熄屏")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(engine.lidProtectionActive ? .green : .orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((engine.lidProtectionActive ? Color.green : Color.orange).opacity(0.14))
                        .clipShape(Capsule())
                }
            }

            if engine.isActive {
                HStack(alignment: .firstTextBaseline) {
                    if let rem = engine.remainingSeconds {
                        Text(KeepAwakeEngine.formatDetailedCountdown(rem))
                            .font(.system(size: 26, weight: .bold, design: .monospaced))
                            .foregroundColor(.primary)
                        if let end = engine.endDate {
                            Text("至 \(Self.shortTimeFormatter.string(from: end))")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    } else {
                        Text("持续守护（不限时长）")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.primary)
                    }
                    Spacer()
                }

                Text(activeSummarySubtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            } else {
                Text(inactiveSummarySubtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            if engine.pendingActivateAfterApproval && engine.daemonState != .ready {
                HStack(spacing: 8) {
                    Button(action: {
                        engine.openLoginItemsSettings()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "touchid")
                                .font(.system(size: 12, weight: .bold))
                            Text("在系统设置中用指纹开启「不眠守护」")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .foregroundColor(.white)
                        .background(Color.accentColor)
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        engine.stop(reason: .manual)
                    }) {
                        Text("取消")
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.08))
                            .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button(action: {
                    engine.toggle()
                }) {
                    HStack(spacing: 6) {
                        if engine.daemonState == .startingDaemon {
                            ProgressView()
                                .controlSize(.small)
                            Text("后台服务启动中...")
                                .font(.system(size: 13, weight: .semibold))
                        } else {
                            Image(systemName: engine.isActive ? "stop.fill" : "play.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text(engine.isActive ? "停止防休眠守护" : "立即开启防休眠守护")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .foregroundColor(.white)
                    .background(engine.isActive ? Color.red.opacity(0.88) : Color.accentColor)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(engine.isActive ? Color.green.opacity(0.08) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .stroke(engine.isActive ? Color.green.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Notices & Warnings

    @ViewBuilder
    private var feedbackBanners: some View {
        if let warn = engine.warningMessage {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .font(.system(size: 12))
                Text(warn)
                    .font(.system(size: 11))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                Button(action: { engine.warningMessage = nil }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(9)
            .background(Color.orange.opacity(0.13))
            .cornerRadius(8)
        } else if let notice = engine.statusNotice {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: engine.daemonState == .requiresApproval ? "touchid" : "checkmark.circle.fill")
                    .foregroundColor(engine.daemonState == .requiresApproval ? .accentColor : .green)
                    .font(.system(size: 12))
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                Button(action: { engine.statusNotice = nil }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(9)
            .background(Color.primary.opacity(0.05))
            .cornerRadius(8)
        }
    }

    // MARK: - Lid & Screen Mode Section

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("熄屏与合盖范围", systemImage: "laptopcomputer")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("电源/电池均生效")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            HStack {
                Text("熄屏保持进程与 Wi-Fi 不断连")
                    .font(.system(size: 12))
                Spacer()
                Text("始终启用")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.green)
            }

            Divider()

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("合盖时继续运行（Clamshell）")
                        .font(.system(size: 12))

                    switch engine.daemonState {
                    case .ready:
                        Text("✓ 已就绪 · 免密秒开（含崩溃与低电量自动恢复保护）")
                            .font(.system(size: 10))
                            .foregroundColor(.green)
                    case .startingDaemon:
                        Text("后台守护服务正在启动...")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    case .requiresApproval:
                        HStack(spacing: 6) {
                            Text("待在「系统设置 → 允许在后台运行」用指纹开启")
                                .font(.system(size: 10))
                                .foregroundColor(.orange)
                            Button("打开设置") {
                                engine.openLoginItemsSettings()
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .buttonStyle(.link)
                        }
                    case .notRegistered:
                        HStack(spacing: 6) {
                            Text("首次使用在系统设置中用当前账户指纹授权")
                                .font(.system(size: 10))
                                .foregroundColor(.orange)
                            Button("指纹授权") {
                                engine.authorizeHelperOnly()
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .buttonStyle(.link)
                        }
                    }
                }
                Spacer()
                Toggle("", isOn: $engine.allowLidClosed)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035))
        .cornerRadius(9)
    }

    // MARK: - Duration Limit Section

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("持续时长", systemImage: "timer")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(engine.showCustomDuration ? "收起自定义" : "自定义时长") {
                    engine.showCustomDuration.toggle()
                }
                .font(.system(size: 11))
                .buttonStyle(.link)
            }

            let columns = [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6)
            ]

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(durationPresets, id: \.label) { preset in
                    let selected = isPresetSelected(preset.minutes)
                    Button(action: {
                        selectDurationPreset(preset.minutes)
                    }) {
                        Text(preset.label)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .foregroundColor(selected ? .white : .primary)
                            .background(selected ? Color.accentColor : Color.primary.opacity(0.06))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            if engine.showCustomDuration || (!isMatchingAnyStandardPreset && engine.useDurationLimit) {
                HStack(spacing: 10) {
                    Text("自定义：")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)

                    Stepper(value: customHoursBinding, in: 0...72) {
                        Text("\(engine.durationMinutes / 60) 小时")
                            .font(.system(size: 11, design: .monospaced))
                    }
                    .controlSize(.small)

                    Stepper(value: customMinutesBinding, in: 0...59, step: 5) {
                        Text("\(engine.durationMinutes % 60) 分")
                            .font(.system(size: 11, design: .monospaced))
                    }
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035))
        .cornerRadius(9)
    }

    // MARK: - Battery Floor Section

    private var batterySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("电量下限保护", systemImage: "battery.50")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if engine.useBatteryLimit {
                    Text("≤ \(engine.minBatteryPercent)% 停止")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.accentColor)
                } else {
                    Text("已关闭")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Toggle("", isOn: $engine.useBatteryLimit)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if engine.useBatteryLimit {
                Slider(
                    value: Binding(
                        get: { Double(engine.minBatteryPercent) },
                        set: { engine.minBatteryPercent = Int($0.rounded()) }
                    ),
                    in: 5...90,
                    step: 5
                )
                .controlSize(.small)

                HStack(spacing: 6) {
                    ForEach(batteryPresets, id: \.self) { pct in
                        let selected = (engine.minBatteryPercent == pct)
                        Button(action: {
                            engine.minBatteryPercent = pct
                        }) {
                            Text("\(pct)%")
                                .font(.system(size: 11, weight: selected ? .semibold : .regular, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .foregroundColor(selected ? .white : .primary)
                                .background(selected ? Color.accentColor : Color.primary.opacity(0.06))
                                .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if engine.power.hasBattery && !engine.power.isOnACPower && engine.power.batteryPercentage <= engine.minBatteryPercent {
                    Text("⚠️ 当前电池电量（\(engine.power.batteryPercentage)%）已低于或等于设定下限（\(engine.minBatteryPercent)%）")
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                } else {
                    Text("使用电池供电且电量降至 \(engine.minBatteryPercent)% 时自动结束；合盖状态下将立即进入休眠。")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035))
        .cornerRadius(9)
    }

    // MARK: - Footer Options

    private var footerSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Toggle("菜单栏显示倒计时", isOn: $engine.showStatusInMenuBar)
                    .font(.system(size: 11))
                    .controlSize(.small)

                Spacer()

                Toggle("跟随 Orca 退出", isOn: $engine.followOrcaProcess)
                    .font(.system(size: 11))
                    .controlSize(.small)
            }

            Divider()

            HStack {
                Toggle(
                    "开机自动启动",
                    isOn: Binding(
                        get: { engine.launchAtLogin },
                        set: { engine.setLaunchAtLogin($0) }
                    )
                )
                .font(.system(size: 11))
                .controlSize(.small)

                Spacer()

                Menu {
                    Button("打开系统后台项设置...") {
                        engine.openLoginItemsSettings()
                    }
                    if engine.daemonState != .notRegistered {
                        Button("取消合盖后台服务授权") {
                            engine.uninstallHelper()
                        }
                    }
                    Divider()
                    Button("退出不眠守护") {
                        engine.handleAppTermination()
                        NSApplication.shared.terminate(nil)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "ellipsis.circle")
                        Text("更多")
                    }
                    .font(.system(size: 11))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    private var activeTitleText: String {
        if engine.isActive {
            return "正在守护运行中"
        }
        if engine.pendingActivateAfterApproval {
            return "等待系统设置指纹开启后台服务"
        }
        return "当前未开启防休眠"
    }

    private var activeSummarySubtitle: String {
        var conditions: [String] = []
        if engine.useDurationLimit {
            conditions.append("倒计时归零")
        }
        if engine.useBatteryLimit {
            conditions.append("电池降至 \(engine.minBatteryPercent)%")
        }
        if engine.followOrcaProcess {
            conditions.append("Orca 退出")
        }
        if conditions.isEmpty {
            return "将持续保持进程与 Wi-Fi 活跃，直到手动停止。"
        }
        return "触发任一条件自动恢复休眠：" + conditions.joined(separator: " / ")
    }

    private var inactiveSummarySubtitle: String {
        let durText = engine.useDurationLimit ? formatDurationChinese(engine.durationMinutes) : "不限时长"
        let battText = engine.useBatteryLimit ? "电量 ≤ \(engine.minBatteryPercent)% 停止" : "不限电量"
        let lidText = engine.allowLidClosed ? "支持熄屏与合盖" : "仅支持熄屏"
        return "预设：\(lidText) · \(durText) · \(battText)"
    }

    private var powerIconName: String {
        if engine.power.isOnACPower {
            return engine.power.isCharging ? "bolt.batteryblock.fill" : "powerplug.fill"
        }
        let pct = engine.power.batteryPercentage
        if pct <= 20 { return "battery.25" }
        if pct <= 60 { return "battery.50" }
        if pct <= 85 { return "battery.75" }
        return "battery.100"
    }

    private var powerIconColor: Color {
        if engine.power.isOnACPower { return .green }
        return engine.power.batteryPercentage <= 20 ? .red : .primary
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
        }
    }

    private var customHoursBinding: Binding<Int> {
        Binding(
            get: { engine.durationMinutes / 60 },
            set: { newHours in
                engine.useDurationLimit = true
                let remMins = engine.durationMinutes % 60
                let total = newHours * 60 + remMins
                engine.durationMinutes = max(1, total)
            }
        )
    }

    private var customMinutesBinding: Binding<Int> {
        Binding(
            get: { engine.durationMinutes % 60 },
            set: { newMins in
                engine.useDurationLimit = true
                let hrs = engine.durationMinutes / 60
                let total = hrs * 60 + newMins
                engine.durationMinutes = max(1, total)
            }
        )
    }

    private func formatDurationChinese(_ mins: Int) -> String {
        let h = mins / 60
        let m = mins % 60
        if h > 0 && m > 0 { return "\(h)小时\(m)分" }
        if h > 0 { return "\(h)小时" }
        return "\(m)分钟"
    }

    private static let shortTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()
}
