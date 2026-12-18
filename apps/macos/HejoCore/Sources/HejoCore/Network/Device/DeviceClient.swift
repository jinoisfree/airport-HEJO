import CryptoKit
import Foundation
import os

/// 활성 연결의 채널만 메모리에 보관한다.
public enum DeviceChannel {
    struct Binding: Sendable {
        let token: String
        var workspace: String?
        var version: Int? { workspace == nil ? nil : 2 }
    }

    private struct State {
        var binding: Binding
        var sessions: Set<String> = []
        var subscription = 0
        var run: String?
        var sequence = 0
        var pending = false
    }

    private static let channels = OSAllocatedUnfairLock(initialState: [String: State]())

    public static func token() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    public static func set(_ token: String?, for server: String) {
        channels.withLock { $0[server] = token.map { State(binding: Binding(token: $0)) } }
    }

    public static func current(for server: String) -> String? {
        binding(for: server)?.token
    }

    static func binding(for server: String) -> Binding? {
        channels.withLock { $0[server]?.binding }
    }

    fileprivate static func update(_ server: String, channel: String, workspace: String?, sessions: Set<String>) {
        channels.withLock { states in
            guard var state = states[server], state.binding.token == channel else { return }
            state.binding.workspace = workspace
            state.sessions = sessions
            if let run = state.run, !state.sessions.contains(run) { state.run = nil }
            states[server] = state
        }
    }

    fileprivate static func remove(_ server: String, channel: String) {
        channels.withLock { states in
            if states[server]?.binding.token == channel { states[server] = nil }
        }
    }

    fileprivate static func beginFrame(_ server: String, channel: String, id: String, subscription: Int) -> Bool {
        channels.withLock { states in
            guard var state = states[server], state.binding.token == channel, state.binding.version == 2,
                  state.sessions.contains(id), !state.pending, subscription >= state.subscription else { return false }
            if subscription > state.subscription {
                state.subscription = subscription
                state.run = id
                state.sequence = 0
            }
            guard state.run == id else { return false }
            state.pending = true
            states[server] = state
            return true
        }
    }

    fileprivate static func finishFrame(_ server: String, channel: String, id: String, subscription: Int,
                                        frame: DeviceFrame?) -> DeviceFrame? {
        channels.withLock { states in
            guard var state = states[server], state.binding.token == channel else { return nil }
            defer { states[server] = state }
            state.pending = false
            guard state.run == id, state.subscription == subscription,
                  let frame, frame.sequence > state.sequence else { return nil }
            state.sequence = frame.sequence
            return frame
        }
    }

    fileprivate static func unsubscribe(_ server: String, channel: String, id: String, subscription: Int) {
        channels.withLock { states in
            guard let state = states[server], state.binding.token == channel,
                  subscription > state.subscription || (subscription == state.subscription && state.run == id)
            else { return }
            states[server]?.subscription = subscription
            states[server]?.run = nil
        }
    }
}

public struct DevicePoll: Codable, Sendable {
    public let request: DeviceRequest?
    public let activeIDs: [String]
    public let deviceVersion: Int?
    public let sessions: [DeviceRequest]

    private enum CodingKeys: String, CodingKey {
        case request, activeIDs = "active_ids", deviceVersion = "device_version", sessions
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        request = try fields.decode(DeviceRequest?.self, forKey: .request)
        activeIDs = try fields.decode([String].self, forKey: .activeIDs)
        deviceVersion = try fields.decodeIfPresent(Int.self, forKey: .deviceVersion)
        sessions = try fields.decodeIfPresent([DeviceRequest].self, forKey: .sessions) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(request, forKey: .request)
        try fields.encode(activeIDs, forKey: .activeIDs)
        try fields.encodeIfPresent(deviceVersion, forKey: .deviceVersion)
        if deviceVersion != nil || !sessions.isEmpty { try fields.encode(sessions, forKey: .sessions) }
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
        let body = Body(channel: channel, profiles: profiles, workspace: workspace)
        let key = deviceServerKey
        if let key, profiles.isEmpty { DeviceChannel.remove(key, channel: channel) }
        let poll = try await exchangeDevice(DevicePoll.self, body: body)
        if let key, !profiles.isEmpty {
            let mode = poll.deviceVersion == 2 ? workspace : nil
            let sessions = poll.sessions.filter {
                (mode == "auto" || mode == "isolated") && $0.location == "isolated" && profiles.contains($0.profile)
            }
            DeviceChannel.update(key, channel: channel, workspace: mode, sessions: Set(sessions.map(\.id)))
        }
        return poll
    }

    public func deviceAction(_ action: String, channel: String, id: String) async throws -> Bool {
        guard ["approve", "deny", "stop"].contains(action) else { throw HejoError.unexpected("잘못된 기기 작업") }
        let body = ["action": action, "channel": channel, "id": id]
        return try await exchangeDevice(DeviceAck.self, body: body).accepted
    }

    private struct Subscription: Encodable {
        let action, channel, id: String
        let subscription: Int
    }

    public func deviceFrame(channel: String, id: String, subscription: Int) async throws -> DeviceFrame? {
        try Task.checkCancellation()
        guard subscription > 0 else { throw HejoError.unexpected("잘못된 기기 구독 번호") }
        let body = Subscription(action: "frame", channel: channel, id: id, subscription: subscription)
        guard let key = deviceServerKey,
              DeviceChannel.beginFrame(key, channel: channel, id: id, subscription: subscription) else { return nil }
        do {
            let response = try await exchangeDevice(DeviceFrameResponse.self, body: body)
            try Task.checkCancellation()
            return DeviceChannel.finishFrame(key, channel: channel, id: id, subscription: subscription, frame: response.frame)
        } catch {
            _ = DeviceChannel.finishFrame(key, channel: channel, id: id, subscription: subscription, frame: nil)
            throw error
        }
    }

    public func unsubscribeDevice(channel: String, id: String, subscription: Int) async throws -> Bool {
        guard subscription > 0 else { throw HejoError.unexpected("잘못된 기기 구독 번호") }
        if let key = deviceServerKey {
            DeviceChannel.unsubscribe(key, channel: channel, id: id, subscription: subscription)
        }
        let body = Subscription(action: "unsubscribe", channel: channel, id: id, subscription: subscription)
        return try await exchangeDevice(DeviceAck.self, body: body).accepted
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
