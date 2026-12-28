import Foundation
import IOKit
import IOKit.ps

struct PowerSnapshot: Equatable {
    var hasBattery: Bool
    var batteryPercentage: Int
    var isOnACPower: Bool
    var isCharging: Bool
    var timeToEmptyMinutes: Int?
    var isLidClosed: Bool
    var clamshellCausesSleep: Bool
    var isKernelSleepDisabled: Bool

    var shouldSleepWhenGuardEnds: Bool {
        clamshellCausesSleep || (isLidClosed && !isOnACPower)
    }

    static let initial = PowerSnapshot(
        hasBattery: true,
        batteryPercentage: 100,
        isOnACPower: true,
        isCharging: false,
        timeToEmptyMinutes: nil,
        isLidClosed: false,
        clamshellCausesSleep: false,
        isKernelSleepDisabled: false
    )
}

final class PowerMonitor {
    static let shared = PowerMonitor()

    private var runLoopSource: CFRunLoopSource?
    var onPowerChanged: (() -> Void)?

    private init() {}

    func startObserving() {
        guard runLoopSource == nil else { return }
        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx = ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async {
                monitor.onPowerChanged?()
            }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
    }

    func readSnapshot() -> PowerSnapshot {
        var hasBattery = false
        var percentage = 100
        var isOnAC = true
        var isCharging = false
        var timeToEmpty: Int? = nil

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            if let providingType = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? {
                isOnAC = (providingType == kIOPSACPowerValue)
            }
            if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
                for ps in list {
                    guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else {
                        continue
                    }
                    if let type = desc[kIOPSTypeKey as String] as? String,
                       type == kIOPSInternalBatteryType {
                        hasBattery = true
                    } else if desc[kIOPSCurrentCapacityKey as String] != nil {
                        hasBattery = true
                    }

                    if let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
                       let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                       maxCap > 0 {
                        percentage = min(100, max(0, Int(round(Double(cur) / Double(maxCap) * 100.0))))
                    }

                    if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                        isOnAC = (state == kIOPSACPowerValue)
                    }

                    if let charging = desc[kIOPSIsChargingKey as String] as? Bool {
                        isCharging = charging
                    }

                    if let tte = desc[kIOPSTimeToEmptyKey as String] as? Int, tte > 0 {
                        timeToEmpty = tte
                    }
                }
            }
        }

        let flags = readRootDomainFlags()

        return PowerSnapshot(
            hasBattery: hasBattery,
            batteryPercentage: percentage,
            isOnACPower: isOnAC,
            isCharging: isCharging,
            timeToEmptyMinutes: timeToEmpty,
            isLidClosed: flags.lidClosed,
            clamshellCausesSleep: flags.clamshellCausesSleep,
            isKernelSleepDisabled: flags.sleepDisabled
        )
    }

    private func readRootDomainFlags() -> (lidClosed: Bool, clamshellCausesSleep: Bool, sleepDisabled: Bool) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else {
            return (false, false, false)
        }
        defer { IOObjectRelease(service) }

        var lidClosed = false
        var clamshellCausesSleep = false
        var sleepDisabled = false

        if let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool {
            lidClosed = prop
        }

        if let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellCausesSleep" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool {
            clamshellCausesSleep = prop
        }

        if let prop = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool {
            sleepDisabled = prop
        }

        return (lidClosed, clamshellCausesSleep, sleepDisabled)
    }
}
