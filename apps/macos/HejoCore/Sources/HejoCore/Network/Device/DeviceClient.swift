import CryptoKit
import Foundation
import os

/// 활성 연결의 채널만 메모리에 보관한다.
public enum DeviceChannel {
    private static let channels = OSAllocatedUnfairLock(initialState: [String: String]())

    public static func token() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    public static func set(_ token: String?, for server: String) {
        channels.withLock { $0[server] = token }
    }

    public static func current(for server: String) -> String? {
        channels.withLock { $0[server] }
    }
}

public struct DevicePoll: Codable, Sendable {
    public let request: DeviceRequest?
    public let activeIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case request, activeIDs = "active_ids"
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        request = try fields.decode(DeviceRequest?.self, forKey: .request)
        activeIDs = try fields.decode([String].self, forKey: .activeIDs)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(request, forKey: .request)
        try fields.encode(activeIDs, forKey: .activeIDs)
    }
}

private struct DeviceAck: Decodable {
    let accepted: Bool
}

extension PluginClient {
    /// 같은 주소라도 인증이 바뀌면 이전 채널을 사용할 수 없다.
    public var deviceServerKey: String? {
        guard core.baseURL.scheme != nil,
              let target = try? ConnectionTarget(parsing: core.baseURL.absoluteString) else { return nil }
        var digest = SHA256()
        digest.update(data: Data(target.baseURL.absoluteString.utf8))
        if case .sessionCookie(let cookie) = core.credential {
            digest.update(data: Data([0]))
            digest.update(data: Data(cookie.utf8))
        }
        return Data(digest.finalize()).base64EncodedString()
    }

    private func exchangeDevice<T: Decodable>(_ type: T.Type, body: some Encodable) async throws -> T {
        guard deviceServerKey != nil else { throw HejoError.invalidAddress("기기 작업에는 HTTPS 또는 루프백 주소가 필요하다") }
        return try await core.sendJSON(type, method: "POST", path: "/device", body: body)
    }

    public func pollDevice(channel: String, profiles: [String], workspace: String) async throws -> DevicePoll {
        struct Body: Encodable {
            let action = "poll"
            let channel: String
            let profiles: [String]
            let workspace: String
        }
        return try await exchangeDevice(DevicePoll.self, body: Body(channel: channel, profiles: profiles, workspace: workspace))
    }

    public func deviceResult(channel: String, id: String, ok: Bool, output: String, error: String) async throws -> Bool {
        struct Body: Encodable {
            let action = "result"
            let channel, id: String
            let ok: Bool
            let output, error: String
        }
        let body = Body(channel: channel, id: id, ok: ok,
                        output: ok ? String(output.unicodeScalars.prefix(4096)) : "", error: ok ? "" : error)
        return try await exchangeDevice(DeviceAck.self, body: body).accepted
    }

    public func closeDevice(channel: String) async throws {
        let response = try await exchangeDevice(DeviceAck.self, body: ["action": "close", "channel": channel])
        guard response.accepted else { throw HejoError.unexpected("기기 채널 종료가 거부되었다") }
    }
}
