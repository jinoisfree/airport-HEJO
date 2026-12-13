import Foundation
import HejoCore
struct StudioJob: Codable, Sendable {
    let id: UUID
    let phase, prompt, model, reasoning, mode: String
    let files: [String: Data]
}
struct StudioResult: Codable, Sendable {
    let id: UUID
    let passed: Bool
    let output: String
    let files: [String: Data]
}
protocol StudioExecutor: Sendable {
    func execute(_ job: StudioJob) async throws -> StudioResult
}

import Security
import Virtualization

enum StudioFailure: Error { case unavailable, invalidResponse }

/// 호스트 Paseo로 재시도하지 않는다. 서명된 번들 안의 전용 실행 파일만 호출한다.
struct StudioHelperExecutor: StudioExecutor {
    private var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/HejoStudioHelper") }
    var isAvailable: Bool {
        guard VZVirtualMachine.isSupported, Bundle.main.bundleURL.pathExtension == "app",
              FileManager.default.isExecutableFile(atPath: helper.path),
              Bundle.main.url(forResource: "StudioImage", withExtension: "sha256") != nil else { return false }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        return SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, flags, &code) == errSecSuccess &&
            code.map { SecStaticCodeCheckValidity($0, flags, nil) == errSecSuccess } == true
    }

    func execute(_ job: StudioJob) async throws -> StudioResult {
        guard isAvailable else { throw StudioFailure.unavailable }
        let input = try JSONEncoder().encode(job)
        guard input.count <= 1 << 20 else { throw StudioFailure.invalidResponse }
        let process = Process()
        process.executableURL = helper
        process.environment = [:]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        let deadline = Task {
            try await Task.sleep(for: .seconds(120))
            if process.isRunning { process.terminate() }
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            let result = try await Task.detached {
                defer { if process.isRunning { process.terminate() } }
                try stdin.fileHandleForWriting.write(contentsOf: input)
                try stdin.fileHandleForWriting.close()
                var bytes = Data()
                while let chunk = try stdout.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                    guard bytes.count + chunk.count <= 1 << 20 else { throw StudioFailure.invalidResponse }
                    bytes.append(chunk)
                }
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw StudioFailure.unavailable }
                let reply = try JSONDecoder().decode(StudioResult.self, from: bytes)
                guard reply.id == job.id else { throw StudioFailure.invalidResponse }
                return reply
            }.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

extension StudioHelperExecutor {
    // 서명된 릴리스에서 게스트와 시험한 옵션만 표시한다.
    private func options(_ key: String) -> [String] {
        guard isAvailable, let values = Bundle.main.object(forInfoDictionaryKey: key) as? [String] else { return [] }
        return values.filter { !$0.isEmpty && $0.utf8.count <= 96 }
    }
    var models: [String] { options("StudioModels") }
    var reasoningLevels: [String] { options("StudioReasoningLevels") }
}
