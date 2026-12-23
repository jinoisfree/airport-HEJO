// 통화 페이지와 주고받는 메시지의 변환(lane-contract.md 1절 표). 모르는 종류·틀린 형·지나치게 큰 값은 버린다.
import CoreFoundation
import Foundation
import HejoCore

enum VoiceBridgeCodec {
    /// 글 하나의 상한(UTF-8 바이트). 정상 통화의 값보다 훨씬 크다.
    static let maxTextBytes = 64 * 1024
    static let maxSDPBytes = 256 * 1024
    static let maxHistoryItems = 200
    static let maxNameBytes = 128

    // MARK: 앱 → 페이지

    static func body(for command: VoiceEngineCommand) -> [String: Any] {
        switch command {
        case .start(let greeting, let history):
            return ["type": "start", "greeting": greeting, "history": history.map { ["role": $0.role.rawValue, "text": $0.text] }]
        case .mute(let on): return ["type": "mute", "on": on]
        case .stopSpeaking: return ["type": "stopSpeaking"]
        case .cancelTurn: return ["type": "cancelTurn"]
        case .deepNext(let on): return ["type": "deepNext", "on": on]
        case .turn(let turn):
            var body: [String: Any] = ["type": "turn", "id": turn.id, "state": turn.state.rawValue, "text": turn.text]
            if let activity = turn.activity, ["tool", "skill", "thinking"].contains(activity) { body["activity"] = activity }
            return body
        case .attention(let open): return ["type": "attention", "open": open]
        case .end: return ["type": "end"]
        }
    }

    // MARK: 페이지 → 앱

    static func message(from body: Any) -> VoiceEngineMessage? {
        guard let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
        switch type {
        case "session":
            guard let sdp = text(body["sdp"], limit: maxSDPBytes), !sdp.isEmpty, let history = history(body["history"]) else { return nil }
            return .session(sdp: sdp, history: history)
        case "delegate":
            guard let prompt = text(body["prompt"]), !prompt.isEmpty, let context = text(body["context"]),
                  let route = (body["route"] as? String).flatMap(VoiceRoute.init(rawValue:)),
                  let action = (body["action"] as? String).flatMap(VoiceEngineMessage.Action.init(rawValue:)) else { return nil }
            return .delegate(prompt: prompt, context: context, route: route, action: action)
        case "cancel":
            guard let id = text(body["turnId"], limit: maxNameBytes), !id.isEmpty else { return nil }
            return .cancel(turnID: id)
        case "phase":
            guard let name = body["name"] as? String, ["connecting", "listening", "thinking", "speaking", "asking"].contains(name),
                  let deep = bool(body["deep"]) else { return nil }
            return .phase(name: name, deep: deep)
        case "muted":
            return bool(body["on"]).map(VoiceEngineMessage.muted)
        case "caption":
            guard let role = (body["role"] as? String).flatMap(VoiceCaption.Role.init(rawValue:)),
                  let text = text(body["text"]), let final = bool(body["final"]) else { return nil }
            return .caption(VoiceCaption(role: role, text: text, final: final))
        case "ended":
            guard let reason = (body["reason"] as? String).flatMap(VoiceEngineMessage.EndReason.init(rawValue:)) else { return nil }
            // 코드가 이상해도 끝난 것은 끝난 것이다. 코드만 버린다.
            return .ended(reason: reason, code: code(body["code"]))
        default:
            return nil
        }
    }

    /// 버린 메시지의 답. 페이지가 기다리는 모양으로 거절해 통화가 매달리지 않게 한다.
    static func refusal(for body: Any) -> [String: Any] {
        switch (body as? [String: Any])?["type"] as? String {
        case "session": ["ok": false, "code": "start_failed"]
        case "delegate": ["error": "invalid_request"]
        default: [:]
        }
    }

    /// 앱의 답. 메시지 종류와 맞지 않는 답은 거절로 바꾼다.
    static func body(for reply: VoiceEngineReply, to message: VoiceEngineMessage) -> [String: Any] {
        switch (message, reply) {
        case (.session, .session(let sdp, let name)):
            ["ok": true, "transport": ["type": "answer", "sdp": sdp], "protocol": name]
        case (.session, .refused(let code)): ["ok": false, "code": code]
        case (.session, _): ["ok": false, "code": "start_failed"]
        case (.delegate, .turn(let id)): ["turnId": id]
        case (.delegate, .refused(let code)): ["error": code]
        case (.delegate, _): ["error": "invalid_request"]
        default: [:]
        }
    }

    // MARK: 값

    private static func text(_ value: Any?, limit: Int = maxTextBytes) -> String? {
        guard let text = value as? String, text.utf8.count <= limit else { return nil }
        return text
    }

    /// 자바스크립트의 참·거짓만 받는다(숫자 0·1은 참·거짓이 아니다).
    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func code(_ value: Any?) -> String? {
        text(value, limit: maxNameBytes).flatMap { $0.wholeMatch(of: /[a-z0-9_]+/) == nil ? nil : $0 }
    }

    private static func history(_ value: Any?) -> [VoiceHistoryItem]? {
        guard let items = value as? [Any], items.count <= maxHistoryItems else { return nil }
        var history: [VoiceHistoryItem] = []
        for item in items {
            guard let item = item as? [String: Any], let text = text(item["text"]),
                  let role = (item["role"] as? String).flatMap(VoiceHistoryItem.Role.init(rawValue:)) else { return nil }
            history.append(VoiceHistoryItem(role: role, text: text))
        }
        return history
    }
}
