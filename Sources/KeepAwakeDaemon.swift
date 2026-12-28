import Darwin
import Foundation

private struct GuardSession {
    var ownerPID: pid_t
    var deadlineEpoch: Int
    var minBattery: Int
}

final class KeepAwakeDaemonServer {
    static let socketPath = "/var/run/com.orca.keepawake.sock"
    static let autoStopPath = "/var/run/com.orca.keepawake.autostop"

    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var watchdogTimer: DispatchSourceTimer?
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    private var session: GuardSession? = nil

    func run() {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        // Boot/restart safety cleanup: always ensure system sleep is restored until an active GUI session requests otherwise
        setDisableSleep(false)

        setupSignalHandlers()
        guard setupUnixSocket() else {
            fputs("KeepAwakeDaemon: failed to bind unix socket at \(Self.socketPath)\n", stderr)
            exit(1)
        }
        setupWatchdogTimer()

        dispatchMain()
    }

    // MARK: - Socket Server

    private func setupUnixSocket() -> Bool {
        unlink(Self.socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(Self.socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<min(pathBytes.count, buf.count - 1) {
                buf[i] = UInt8(bitPattern: pathBytes[i])
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard bindResult == 0 else {
            close(fd)
            return false
        }

        // Restrict socket access strictly to root (0) and admin group (80)
        _ = chown(Self.socketPath, 0, 80)
        _ = chmod(Self.socketPath, 0o660)

        guard listen(fd, 16) == 0 else {
            close(fd)
            unlink(Self.socketPath)
            return false
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        self.serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.acceptSource = source
        return true
    }

    private func acceptPendingConnections() {
        while true {
            var clientAddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(serverFD, sockPtr, &len)
                }
            }
            if clientFD < 0 {
                break
            }
            handleClientConnection(clientFD)
        }
    }

    private func handleClientConnection(_ fd: Int32) {
        defer { close(fd) }

        // Verify peer UID is root or member of admin group
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        if getpeereid(fd, &peerUID, &peerGID) != 0 {
            return
        }
        if !isAuthorizedPeer(uid: peerUID) {
            writeAll(fd: fd, text: "ERR unauthorized\n")
            return
        }

        var buffer = [UInt8](repeating: 0, count: 512)
        let n = read(fd, &buffer, buffer.count - 1)
        guard n > 0 else { return }

        let raw = String(decoding: buffer[0..<n], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let response = processCommand(raw)
        writeAll(fd: fd, text: response + "\n")

        if raw == "RESTART" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.gracefulShutdown()
            }
        }
    }

    private func isAuthorizedPeer(uid: uid_t) -> Bool {
        if uid == 0 { return true }
        guard let pw = getpwuid(uid) else { return false }
        guard let adminGroup = getgrnam("admin") else { return false }
        let adminGID = adminGroup.pointee.gr_gid
        if pw.pointee.pw_gid == adminGID { return true }

        var ngroups: Int32 = 32
        var groups = [Int32](repeating: 0, count: Int(ngroups))
        let rc = getgrouplist(pw.pointee.pw_name, Int32(pw.pointee.pw_gid), &groups, &ngroups)
        if rc == -1 && ngroups > 32 {
            groups = [Int32](repeating: 0, count: Int(ngroups))
            _ = getgrouplist(pw.pointee.pw_name, Int32(pw.pointee.pw_gid), &groups, &ngroups)
        }
        for i in 0..<Int(max(0, ngroups)) {
            if gid_t(bitPattern: groups[i]) == adminGID {
                return true
            }
        }
        return false
    }

    private func writeAll(fd: Int32, text: String) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                let w = Darwin.write(fd, base.advanced(by: sent), bytes.count - sent)
                if w <= 0 { break }
                sent += w
            }
        }
    }

    // MARK: - Command Dispatcher

    private func processCommand(_ line: String) -> String {
        let parts = line.split(separator: " ").map(String.init)
        guard let cmd = parts.first else { return "ERR empty" }

        switch cmd {
        case "PING", "STATUS":
            let snap = PowerMonitor.shared.readSnapshot()
            let activeFlag = (session != nil) ? 1 : 0
            let sdFlag = snap.isKernelSleepDisabled ? 1 : 0
            return "OK active=\(activeFlag) sleep_disabled=\(sdFlag)"

        case "START", "UPDATE":
            guard parts.count == 4,
                  let pidVal = Int32(parts[1]), pidVal > 1,
                  let deadline = Int(parts[2]), deadline >= 0,
                  let minBatt = Int(parts[3]), minBatt >= 0 else {
                return "ERR invalid_args"
            }
            guard isProcessAlive(pidVal) else {
                return "ERR dead_owner"
            }
            if cmd == "START" {
                unlink(Self.autoStopPath)
            }
            session = GuardSession(ownerPID: pidVal, deadlineEpoch: deadline, minBattery: minBatt)
            let ok = setDisableSleep(true)
            return ok ? "OK" : "ERR pmset_failed"

        case "STOP":
            let autoSleep = (parts.count >= 2 && parts[1] == "1")
            session = nil
            _ = setDisableSleep(false)
            if autoSleep {
                let snap = PowerMonitor.shared.readSnapshot()
                if snap.shouldSleepWhenGuardEnds {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        self?.triggerImmediateSleep()
                    }
                }
            }
            return "OK"

        case "CONSUME_AUTOSTOP":
            guard FileManager.default.fileExists(atPath: Self.autoStopPath),
                  let content = try? String(contentsOfFile: Self.autoStopPath, encoding: .utf8)
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty else {
                return "NONE"
            }
            unlink(Self.autoStopPath)
            return "AUTOSTOP \(content)"

        case "RESTART":
            return "OK"

        default:
            return "ERR unknown_cmd"
        }
    }

    // MARK: - Watchdog Loop

    private func setupWatchdogTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            self?.evaluateWatchdog()
        }
        timer.resume()
        self.watchdogTimer = timer
    }

    private func evaluateWatchdog() {
        guard let cur = session else { return }

        // 1. GUI owner process died or was force-killed -> restore sleep immediately
        if !isProcessAlive(cur.ownerPID) {
            session = nil
            recordAutoStop(reason: "owner_exit", detail: "0")
            _ = setDisableSleep(false)
            return
        }

        // 2. Duration deadline reached
        let now = Int(Date().timeIntervalSince1970)
        if cur.deadlineEpoch > 0 && now >= cur.deadlineEpoch {
            session = nil
            recordAutoStop(reason: "duration", detail: String(cur.deadlineEpoch))
            _ = setDisableSleep(false)
            let snap = PowerMonitor.shared.readSnapshot()
            if snap.shouldSleepWhenGuardEnds {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.triggerImmediateSleep()
                }
            }
            return
        }

        // 3. Battery floor reached while discharging on Battery Power
        if cur.minBattery > 0 {
            let snap = PowerMonitor.shared.readSnapshot()
            if snap.hasBattery && !snap.isOnACPower && snap.batteryPercentage <= cur.minBattery {
                session = nil
                recordAutoStop(reason: "battery", detail: String(snap.batteryPercentage))
                _ = setDisableSleep(false)
                if snap.shouldSleepWhenGuardEnds {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        self?.triggerImmediateSleep()
                    }
                }
                return
            }
        }
    }

    private func isProcessAlive(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    private func recordAutoStop(reason: String, detail: String) {
        let ts = Int(Date().timeIntervalSince1970)
        let payload = "\(ts) \(reason) \(detail)"
        try? payload.write(toFile: Self.autoStopPath, atomically: true, encoding: .utf8)
        _ = chmod(Self.autoStopPath, 0o644)
    }

    // MARK: - Power Commands

    @discardableResult
    private func setDisableSleep(_ disabled: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func triggerImmediateSleep() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["sleepnow"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
    }

    // MARK: - Signals & Cleanup

    private func setupSignalHandlers() {
        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSrc.setEventHandler { [weak self] in
            self?.gracefulShutdown()
        }
        termSrc.resume()
        self.sigTermSource = termSrc

        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intSrc.setEventHandler { [weak self] in
            self?.gracefulShutdown()
        }
        intSrc.resume()
        self.sigIntSource = intSrc
    }

    private func gracefulShutdown() {
        session = nil
        _ = setDisableSleep(false)
        unlink(Self.socketPath)
        exit(0)
    }
}

@main
struct KeepAwakeDaemonMain {
    static let server = KeepAwakeDaemonServer()

    static func main() {
        server.run()
    }
}
