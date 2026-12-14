import CryptoKit
import Foundation

/// 검증된 설치 사본 이외에 실행 명령, 계정 정보, 개발 모드를 전달하지 않는다.
struct ToolRequest: Sendable {
    private struct Envelope: Decodable {
        let kind, id, commit, sha256, input: String
        let files: [String: Data]
    }
    private struct Reply: Codable {
        let id, commit, sha256, output, outputSHA256: String
        let writersStopped: Bool
        let exitCode: Int
    }
    private struct Manifest: Decodable {
        let kind, service: String
        let scopes, dependencies: [String]
    }
    private let job: Envelope
    let payload: Data

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= StudioVM.limit else { throw IsolationError.protocolViolation }
        let job = try JSONDecoder().decode(Envelope.self, from: data)
        guard job.kind == "tool-v1", job.input.unicodeScalars.count <= 8192,
              job.id.range(of: #"\A[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}\z"#,
                           options: .regularExpression) != nil,
              job.commit.range(of: #"\A[a-f0-9]{40}\z"#, options: .regularExpression) != nil,
              let descriptor = job.files["manifest.json"] else { throw IsolationError.protocolViolation }
        let manifest = try JSONDecoder().decode(Manifest.self, from: descriptor)
        guard manifest.kind == "tool", manifest.service.isEmpty, manifest.scopes.isEmpty,
              manifest.dependencies.isEmpty else { throw IsolationError.protocolViolation }
        try GuestFiles.check(job.files)
        // Foundation의 숫자 정렬 대신 게시 검사기와 같은 ASCII 경로 정렬을 쓴다.
        var files = Data("{".utf8)
        var source = false
        for path in job.files.keys.sorted() {
            guard path.range(of: #"\A(?:manifest\.json|README\.md|SKILL\.md|(?:src|tests/fake|docs)/(?:[\w-]+/)*[\w-]+\.(?:py|js|ts|swift|md))\z"#,
                             options: .regularExpression) != nil,
                  let bytes = job.files[path], let text = String(data: bytes, encoding: .utf8)
            else { throw IsolationError.protocolViolation }
            if path.hasPrefix("src/"), !path.hasSuffix(".md"),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { source = true }
            if files.count > 1 { files.append(0x2c) }
            files.append(contentsOf: #""\#(path)":"\#(bytes.base64EncodedString())""#.utf8)
        }
        files.append(0x7d)
        guard source, files.count <= 1 << 20, digest(files) == job.sha256 else { throw IsolationError.protocolViolation }
        var canonical = Data(#"{"commit":"\#(job.commit)","files":"#.utf8)
        canonical.append(files)
        canonical.append(contentsOf: #","id":"\#(job.id)","input":"#.utf8)
        canonical.append(try encode(job.input))
        canonical.append(contentsOf: #","kind":"tool-v1","sha256":"\#(job.sha256)"}"#.utf8)
        guard canonical == data else { throw IsolationError.protocolViolation }
        return Self(job: job, payload: data)
    }

    func probe(ready: Bool) throws -> Data {
        try Self.encode(["kind": ready ? "tool-ready" : "tool-probe", "id": job.id,
                         "commit": job.commit, "sha256": job.sha256])
    }

    func checkedResult(_ data: Data) throws -> Data {
        guard data.count <= 512 * 1024 else { throw IsolationError.protocolViolation }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.id == job.id, reply.commit == job.commit, reply.sha256 == job.sha256,
              reply.writersStopped, reply.exitCode == 0, reply.output.utf8.count <= 65536,
              Self.digest(Data(reply.output.utf8)) == reply.outputSHA256,
              try Self.encode(reply) == data else { throw IsolationError.protocolViolation }
        return data
    }
}
