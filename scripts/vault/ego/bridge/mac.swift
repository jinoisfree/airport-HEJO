// One synthetic approval per process. No persisted identity or browser access.
import CryptoKit
import Foundation

private let limit = 1024
private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}()

private enum Invalid: Error { case frame, request }

private func send<T: Encodable>(_ value: T, to pipe: FileHandle) throws {
    let body = try encoder.encode(value)
    guard body.count <= limit else { throw Invalid.frame }
    let header = withUnsafeBytes(of: UInt32(body.count).littleEndian) { Data($0) }
    try pipe.write(contentsOf: header + body)
    try pipe.close()
}

private func readInput() throws -> Input {
    var bytes = Data()
    // Read at most one extra byte to detect trailing data, and require EOF.
    while let chunk = try FileHandle.standardInput.read(upToCount: limit + 5 - bytes.count),
          !chunk.isEmpty {
        bytes.append(chunk)
        guard bytes.count <= limit + 4 else { throw Invalid.frame }
    }
    guard bytes.count >= 4 else { throw Invalid.frame }
    let size = bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
    let body = bytes.dropFirst(4)
    guard size == body.count else { throw Invalid.frame }
    let input = try JSONDecoder().decode(Input.self, from: body)
    // JSONDecoder alone would silently discard extra and duplicate keys.
    guard try encoder.encode(input) == body else { throw Invalid.frame }
    return input
}

private struct Input: Codable {
    struct Request: Codable {
        let id, employee, session: String
    }
    struct Target: Codable {
        let tabId, windowId, frameId: Int
        let documentId, origin, url, nonce: String
        let issuedAt, expiresAt: Int
    }
    let request: Request
    let target: Target

    func message(decision: String) throws -> Data {
        let t = target
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let safe = 0...9_007_199_254_740_991
        let uuid = #/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/#
        guard request.id.wholeMatch(of: uuid) != nil,
              request.employee == "employee-a", request.session == "session-a",
              safe.contains(t.tabId), safe.contains(t.windowId), t.frameId == 0,
              t.documentId.wholeMatch(of: #/document-[1-9][0-9]*/#) != nil,
              t.nonce.wholeMatch(of: uuid) != nil,
              t.origin == "https://example.com", t.url == t.origin + "/hejo-document-fixture",
              safe.contains(t.issuedAt), t.expiresAt == t.issuedAt + 30_000,
              t.issuedAt <= now, now < t.expiresAt else { throw Invalid.request }
        // Keep the independent verifier's ordered JSON array in flow/approval.mjs.
        let fields: [Any] = [
            "HEJO-FIXTURE-ONLY", request.id, request.employee, request.session, decision,
            t.tabId, t.windowId, t.frameId, t.documentId, t.origin, t.url, t.nonce,
            t.issuedAt, t.expiresAt,
        ]
        return try JSONSerialization.data(withJSONObject: fields, options: [.withoutEscapingSlashes])
    }
}

do {
    let key = P256.Signing.PrivateKey()
    try send(key.publicKey.derRepresentation, to: FileHandle(fileDescriptor: 3))
    let decision = "allow-fixture"
    let message = try readInput().message(decision: decision)
    let signature = try key.signature(for: message).derRepresentation.base64EncodedString()
    try send(["decision": decision, "signature": signature], to: .standardOutput)
} catch {
    exit(1)
}
