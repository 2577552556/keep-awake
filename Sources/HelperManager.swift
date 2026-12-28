import Darwin
import Foundation
import ServiceManagement

struct AutoStopRecord {
    let date: Date
    let reason: String
    let detail: String
}

enum DaemonAuthState: Equatable {
    case notRegistered
    case requiresApproval
    case startingDaemon
    case ready
}

enum HelperError: LocalizedError {
    case registrationFailed(String)

    var errorDescription: String? {
        switch self {
        case .registrationFailed(let msg):
            return "注册后台守护服务失败：\(msg)"
        }
    }
}

final class HelperManager {
    static let shared = HelperManager()

    static let daemonPlistName = "com.orca.keepawake.daemon.plist"
    static let socketPath = "/var/run/com.orca.keepawake.sock"

    private var daemonService: SMAppService {
        SMAppService.daemon(plistName: Self.daemonPlistName)
    }

    private init() {}

    func currentAuthState() -> DaemonAuthState {
        switch daemonService.status {
        case .enabled:
            return pingDaemon() ? .ready : .startingDaemon
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .notRegistered
        @unknown default:
            return .notRegistered
        }
    }

    func checkAuthorized() -> Bool {
        return currentAuthState() == .ready
    }

    func registerAndRequestApproval() -> Result<DaemonAuthState, Error> {
        let state = currentAuthState()
        if state == .ready || state == .startingDaemon {
            return .success(state)
        }
        if state == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return .success(.requiresApproval)
        }

        do {
            try daemonService.register()
            let newState = currentAuthState()
            if newState == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
            return .success(newState)
        } catch {
            let afterStatus = daemonService.status
            if afterStatus == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                return .success(.requiresApproval)
            } else if afterStatus == .enabled {
                return .success(pingDaemon() ? .ready : .startingDaemon)
            }
            return .failure(HelperError.registrationFailed(error.localizedDescription))
        }
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func unregisterDaemon() -> Result<Void, Error> {
        stopSession(allowAutoSleepIfLidClosed: false)
        do {
            try daemonService.unregister()
            return .success(())
        } catch {
            if daemonService.status == .notRegistered || daemonService.status == .notFound {
                return .success(())
            }
            return .failure(HelperError.registrationFailed(error.localizedDescription))
        }
    }

    func pingDaemon() -> Bool {
        guard let resp = sendSocketCommand("STATUS") else { return false }
        return resp.hasPrefix("OK")
    }

    @discardableResult
    func startOrUpdateSession(isUpdate: Bool, deadlineEpoch: Int, minBattery: Int) -> Bool {
        let cmd = isUpdate ? "UPDATE" : "START"
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        guard let resp = sendSocketCommand("\(cmd) \(pid) \(max(0, deadlineEpoch)) \(max(0, minBattery))") else {
            return false
        }
        return resp == "OK"
    }

    func stopSession(allowAutoSleepIfLidClosed: Bool) {
        _ = sendSocketCommand("STOP \(allowAutoSleepIfLidClosed ? 1 : 0)")
    }

    func consumeAutoStopRecord() -> AutoStopRecord? {
        guard let resp = sendSocketCommand("CONSUME_AUTOSTOP"),
              resp.hasPrefix("AUTOSTOP ") else {
            return nil
        }
        let parts = resp.split(separator: " ").map(String.init)
        guard parts.count >= 3,
              let ts = TimeInterval(parts[1]), ts > 0 else {
            return nil
        }
        let reason = parts[2]
        let detail = parts.count >= 4 ? parts[3] : ""
        return AutoStopRecord(date: Date(timeIntervalSince1970: ts), reason: reason, detail: detail)
    }

    // MARK: - Unix Domain Socket Client

    @discardableResult
    func sendSocketCommand(_ command: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(Self.socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<min(pathBytes.count, buf.count - 1) {
                buf[i] = UInt8(bitPattern: pathBytes[i])
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else { return nil }

        let payload = Array((command + "\n").utf8)
        let wroteOK: Bool = payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return false }
            var sent = 0
            while sent < payload.count {
                let w = Darwin.write(fd, base.advanced(by: sent), payload.count - sent)
                if w <= 0 { return false }
                sent += w
            }
            return true
        }
        guard wroteOK else { return nil }

        var readBuf = [UInt8](repeating: 0, count: 512)
        let n = Darwin.read(fd, &readBuf, readBuf.count - 1)
        guard n > 0 else { return nil }

        return String(decoding: readBuf[0..<n], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
