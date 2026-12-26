import Foundation

/// HEJO 웹앱 서비스(launchd)의 지금 pid. 서비스가 다시 시작될 수 있어 연결마다 새로 묻는다.
public enum ServiceProcess {
    static let label = "app.hejo.hermes-web"

    @Sendable public static func currentPID() -> pid_t? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "gui/\(getuid())/\(label)"]
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        // launchctl이 멈추면 끊는다. 그때는 읽기가 빈 글로 끝나 pid를 모르는 것이 된다.
        let limit = DispatchWorkItem { process.terminate() }
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: limit)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        limit.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return pid(in: String(decoding: data, as: UTF8.self))
    }

    /// `launchctl print`에서 서비스 자신의 `pid` 줄(탭 하나)만 본다. 더 들여 쓴 줄은 다른 항목의 것이다.
    static func pid(in output: String) -> pid_t? {
        for line in output.split(separator: "\n") where line.hasPrefix("\tpid = ") {
            return pid_t(line.dropFirst("\tpid = ".count))
        }
        return nil
    }
}
