import Foundation

struct AutoStopRecord {
    let date: Date
    let reason: String
    let detail: String
}

enum HelperError: LocalizedError {
    case scriptNotFound(String)
    case authorizationCancelled
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .scriptNotFound(let name):
            return "未找到内置安装脚本：\(name)"
        case .authorizationCancelled:
            return "已取消系统授权（合盖防休眠需要一次性管理员授权）"
        case .executionFailed(let msg):
            return "特权组件执行失败：\(msg)"
        }
    }
}

final class HelperManager {
    static let shared = HelperManager()

    private let installedHelperPath = "/Library/Application Support/KeepAwake/keepawake-helper"
    private let autoStopFilePath = "/Library/Application Support/KeepAwake/autostop.info"

    private init() {}

    func checkAuthorized() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: installedHelperPath) else {
            return false
        }
        let result = runSudoHelper(args: ["status"])
        return result.exitCode == 0 && result.stdout.contains("installed=1")
    }

    func installHelper(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let installerURL = locateResourceScript(named: "install-helper.sh") else {
            completion(.failure(HelperError.scriptNotFound("install-helper.sh")))
            return
        }
        runAdminShellScript(scriptPath: installerURL.path, completion: completion)
    }

    func uninstallHelper(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let uninstallerURL = locateResourceScript(named: "uninstall-helper.sh") else {
            completion(.failure(HelperError.scriptNotFound("uninstall-helper.sh")))
            return
        }
        runAdminShellScript(scriptPath: uninstallerURL.path, completion: completion)
    }

    @discardableResult
    func startOrUpdateSession(isUpdate: Bool, deadlineEpoch: Int, minBattery: Int) -> Bool {
        let cmd = isUpdate ? "update" : "start"
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let res = runSudoHelper(args: [
            cmd,
            String(pid),
            String(max(0, deadlineEpoch)),
            String(max(0, minBattery))
        ])
        return res.exitCode == 0
    }

    func stopSession(allowAutoSleepIfLidClosed: Bool) {
        guard FileManager.default.isExecutableFile(atPath: installedHelperPath) else { return }
        _ = runSudoHelper(args: ["stop", allowAutoSleepIfLidClosed ? "1" : "0"])
    }

    func consumeAutoStopRecord() -> AutoStopRecord? {
        guard FileManager.default.isReadableFile(atPath: autoStopFilePath),
              let content = try? String(contentsOfFile: autoStopFilePath, encoding: .utf8) else {
            return nil
        }

        var ts: TimeInterval = 0
        var reason = ""
        var detail = ""

        for line in content.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "ts":
                ts = TimeInterval(parts[1]) ?? 0
            case "reason":
                reason = parts[1]
            case "detail":
                detail = parts[1]
            default:
                break
            }
        }

        _ = runSudoHelper(args: ["clear-autostop"])

        guard ts > 0, !reason.isEmpty else { return nil }
        return AutoStopRecord(date: Date(timeIntervalSince1970: ts), reason: reason, detail: detail)
    }

    private func locateResourceScript(named name: String) -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent(name),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let candidates = [
            execDir.appendingPathComponent("../Resources/\(name)").standardized,
            execDir.appendingPathComponent("Resources/\(name)").standardized
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    private func runSudoHelper(args: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", installedHelperPath] + args

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }

    private func runAdminShellScript(scriptPath: String, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let escaped = scriptPath
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let appleScript = "do shell script \"/bin/bash \" & quoted form of \"\(escaped)\" with administrator privileges"

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]

            let errPipe = Pipe()
            proc.standardOutput = Pipe()
            proc.standardError = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
                let errStr = String(
                    data: errPipe.fileHandleForReading.readDataToEndOfFile(),
                    encoding: .utf8
                )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                DispatchQueue.main.async {
                    if proc.terminationStatus == 0 {
                        completion(.success(()))
                    } else if errStr.contains("-128") || errStr.localizedCaseInsensitiveContains("User canceled") {
                        completion(.failure(HelperError.authorizationCancelled))
                    } else {
                        completion(.failure(HelperError.executionFailed(errStr.isEmpty ? "退出码 \(proc.terminationStatus)" : errStr)))
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }
}
