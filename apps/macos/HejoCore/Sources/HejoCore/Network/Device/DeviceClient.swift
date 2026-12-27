import Foundation
import os

/// 활성 연결의 채널만 메모리에 보관한다.
public enum DeviceChannel {
    struct Binding: Sendable {
        let token: String
        var workspace: String?
        var version: Int? { workspace == nil ? nil : 2 }
    }

    private static let channels = OSAllocatedUnfairLock(initialState: [String: Binding]())

    public static func token() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    public static func set(_ token: String?, for server: String) {
        channels.withLock { $0[server] = token.map { Binding(token: $0) } }
    }

    public static func current(for server: String) -> String? {
        binding(for: server)?.token
    }

    static func binding(for server: String) -> Binding? {
        channels.withLock { $0[server] }
    }

    fileprivate static func update(_ server: String, channel: String, workspace: String?) {
        channels.withLock { states in
            guard states[server]?.token == channel else { return }
            states[server]?.workspace = workspace
        }
    }

    fileprivate static func remove(_ server: String, channel: String) {
        channels.withLock { states in
            if states[server]?.token == channel { states[server] = nil }
        }
    }
}

public struct DevicePoll: Codable, Sendable {
    public let request: DeviceRequest?
    public let activeIDs: [String]
    public let deviceVersion: Int?

    private enum CodingKeys: String, CodingKey {
        case request, activeIDs = "active_ids", deviceVersion = "device_version"
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        request = try fields.decode(DeviceRequest?.self, forKey: .request)
        activeIDs = try fields.decode([String].self, forKey: .activeIDs)
        deviceVersion = try fields.decodeIfPresent(Int.self, forKey: .deviceVersion)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(request, forKey: .request)
        try fields.encode(activeIDs, forKey: .activeIDs)
        try fields.encodeIfPresent(deviceVersion, forKey: .deviceVersion)
    }
}

private struct DeviceAck: Decodable {
    let accepted: Bool
}

extension PluginClient {
    /// 직원별 허용과 채널의 열쇠는 서버 주소다(계약 6절 **기기 작업 교환**). 다시 로그인해도 허용이 남는다.
    public var deviceServerKey: String? {
        guard core.baseURL.scheme != nil else { return nil }
        return try? ConnectionTarget(parsing: core.baseURL.absoluteString).baseURL.absoluteString
    }

    private func exchangeDevice<T: Decodable>(_ type: T.Type, body: some Encodable) async throws -> T {
        guard deviceServerKey != nil else { throw HejoError.invalidAddress("기기 작업에는 HTTPS 또는 루프백 주소가 필요하다") }
        return try await core.sendJSON(type, method: "POST", path: "/device", body: body)
    }

    public func pollDevice(channel: String, profiles: [String], workspace: String) async throws -> DevicePoll {
        guard workspace == "auto" || workspace == "desktop" else {
            throw HejoError.unexpected("지원하지 않는 기기 작업 모드")
        }
        struct Body: Encodable {
            let action = "poll"
            let channel: String
            let profiles: [String]
            let workspace: String
        }
        let body = Body(channel: channel, profiles: profiles, workspace: workspace)
        let key = deviceServerKey
        if let key, profiles.isEmpty { DeviceChannel.remove(key, channel: channel) }
        let poll = try await exchangeDevice(DevicePoll.self, body: body)
        if let key, !profiles.isEmpty {
            let mode = poll.deviceVersion == 2 ? workspace : nil
            DeviceChannel.update(key, channel: channel, workspace: mode)
        }
        return poll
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
        if let key = deviceServerKey { DeviceChannel.remove(key, channel: channel) }
        let response = try await exchangeDevice(DeviceAck.self, body: ["action": "close", "channel": channel])
        guard response.accepted else { throw HejoError.unexpected("기기 채널 종료가 거부되었다") }
    }
}
