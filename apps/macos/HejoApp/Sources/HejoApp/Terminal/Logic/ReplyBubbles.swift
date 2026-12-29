import Foundation
import HejoCore

/// 앞말을 보내지 않는 옛 서버에서만 열린 대화에서 직접 본 경계를 쓴다. 재연결 때 활동은 재생되지만 글 조각은 재생되지 않는다.
struct ReplyBubbles {
    private var fresh: Set<String> = []
    private var breaks: [String: Breaks] = [:]

    private struct Breaks {
        let deliveryID: String
        var prefix = ""
        var ends: [Int] = []

        mutating func record(_ text: String) {
            // 코드와 결과물은 펜스가 있는 구간부터 끝까지 한 번에 파싱한다.
            guard text.utf8.starts(with: prefix.utf8), !text.contains("```"), !text.contains("~~~"),
                  let start = String.Index(text.utf8.index(text.startIndex, offsetBy: prefix.utf8.count), within: text),
                  text[start...].contains(where: { !$0.isWhitespace }) else { return }
            ends.append(text.utf8.count)
            prefix = text
        }

        func matches(_ message: Message) -> Bool {
            message.deliveryID == deliveryID && message.text.utf8.starts(with: prefix.utf8)
        }
    }

    mutating func received(_ delta: MessageDeltaData) {
        if !delta.text.isEmpty { fresh.insert(delta.messageID) }
    }

    mutating func reconnected() { fresh.removeAll() }

    /// 목록에서 내려간 글이나 재조회로 바뀐 앞말은 들고 있지 않는다.
    mutating func keepListed(_ items: [Message]) {
        guard !breaks.isEmpty else { return }
        var kept: [String: Breaks] = [:]
        for message in items {
            if let saved = breaks[message.id], saved.matches(message) { kept[message.id] = saved }
        }
        breaks = kept
    }

    mutating func completed(_ message: Message) {
        fresh.remove(message.id)
        if breaks[message.id]?.matches(message) == false { breaks[message.id] = nil }
    }

    func needsText(_ data: MessageActivityData) -> Bool {
        data.prelude == nil && data.activity.state == .running && (data.activity.kind == .tool || data.activity.kind == .skill)
            && fresh.contains(data.messageID)
    }

    mutating func record(_ data: MessageActivityData, before message: Message) {
        guard message.state == .streaming, message.authorKind == .agent, message.deliveryID == data.deliveryID,
              !message.activities.contains(where: { $0.id == data.activity.id }) else { return }
        fresh.remove(message.id)
        breaks[message.id, default: Breaks(deliveryID: data.deliveryID)].record(message.text)
    }

    /// 완료·재조회로 앞말이 바뀌었거나 한 글자 안에 경계가 생기면 원문을 그대로 그린다.
    func texts(for message: Message) -> [String] {
        let text = CustomerCardRules.fallbackText(for: message)
        guard message.card == nil, message.authorKind == .agent, message.deliveryID != nil else { return [text] }
        if let saved = message.preludes, !saved.isEmpty {
            var start = text.startIndex
            var parts: [String] = []
            for part in saved {
                guard part.index == parts.count, part.text.contains(where: { !$0.isWhitespace }) else { return [text] }
                if part.inText {
                    guard text[start...].utf8.starts(with: part.text.utf8),
                          let end = String.Index(text.utf8.index(start, offsetBy: part.text.utf8.count), within: text)
                    else { return [text] }
                    start = end
                }
                parts.append(part.text)
            }
            if text[start...].contains(where: { !$0.isWhitespace }) { parts.append(String(text[start...])) }
            return parts
        }
        guard let saved = breaks[message.id], !saved.ends.isEmpty, saved.matches(message) else { return [text] }
        var parts: [String] = []
        var start = text.startIndex
        for offset in saved.ends {
            let byte = text.utf8.index(text.startIndex, offsetBy: offset)
            guard let end = String.Index(byte, within: text) else { return [text] }
            parts.append(String(text[start..<end]))
            start = end
        }
        if text[start...].contains(where: { !$0.isWhitespace }) { parts.append(String(text[start...])) }
        return parts
    }
}
