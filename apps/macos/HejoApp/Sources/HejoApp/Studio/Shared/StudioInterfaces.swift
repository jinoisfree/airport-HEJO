import Foundation
import CryptoKit
import HejoCore
struct StudioJob: Codable, Sendable {
    let id: UUID
    let phase, prompt, model, reasoning, mode: String
    let files: [String: Data]
    var assignment: UUID? = nil
    var attachments: [String: Data]? = nil

    func encodedInput() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(self)
        guard bytes.count <= 1 << 20 else { throw StudioFailure.invalidResponse }
        return bytes
    }

    func inputHash() throws -> Data { Data(SHA256.hash(data: try encodedInput())) }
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
struct StudioHelperExecutor: StudioRecovery {
    private let jobs = StudioJobRegistry()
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
        let process = Process()
        process.executableURL = helper
        process.environment = [:]
        return try await jobs.execute(job, process: process)
    }

    func recover(id: UUID, inputHash: Data) async throws -> StudioResult {
        try await jobs.recover(id: id, inputHash: inputHash)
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
