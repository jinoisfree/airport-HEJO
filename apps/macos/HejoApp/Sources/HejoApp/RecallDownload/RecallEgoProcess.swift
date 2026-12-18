import Darwin
import Foundation

/// 검증된 설치 경로를 호출자가 지정한다. 셸이나 PATH로 실행 파일을 찾지 않는다.
struct RecallEgoProcess: Sendable {
    let executable: URL
    let directory: URL
    var timeout: Duration = .seconds(60)

    func run(_ script: String) async throws {
        try Task.checkCancellation()
        guard executable.isFileURL, directory.isFileURL, timeout > .zero,
              !script.isEmpty, script.utf8.count <= 64 << 10 else {
            throw RecallEgoDownload.Failure.unavailable
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["nodejs"]
        process.currentDirectoryURL = directory
        process.environment = [
            "PATH": "/usr/bin:/bin", "TMPDIR": directory.path,
            "HOME": NSHomeDirectory()
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let input = Pipe()
        process.standardInput = input
        let writer = input.fileHandleForWriting
        let fd = writer.fileDescriptor
        defer { try? writer.close() }
        // 읽기 전에 종료하거나 입력을 전혀 소비하지 않는 프로세스도 제한 시간 안에 정리한다.
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw RecallEgoDownload.Failure.unavailable
        }
        let deadline = ContinuousClock.now + timeout
        func check() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw RecallEgoDownload.Failure.rejected }
        }
        try check()
        try process.run()
        do {
            let bytes = Data(script.utf8)
            var offset = 0
            while offset < bytes.count {
                try check()
                let count = bytes.withUnsafeBytes {
                    Darwin.write(fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset)
                }
                if count > 0 {
                    offset += count
                } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                    try await Task.sleep(for: .milliseconds(10))
                } else {
                    throw RecallEgoDownload.Failure.rejected
                }
            }
            try writer.close()
            while process.isRunning {
                try check()
                try await Task.sleep(for: .milliseconds(20))
            }
            try check()
            guard process.terminationReason == .exit, process.terminationStatus == 0
            else { throw RecallEgoDownload.Failure.rejected }
        } catch {
            if process.isRunning {
                process.terminate()
                // 취소된 Task에서도 종료 유예 시간을 보장한다.
                await Task.detached { try? await Task.sleep(for: .milliseconds(200)) }.value
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
            }
            throw error
        }
    }
}
