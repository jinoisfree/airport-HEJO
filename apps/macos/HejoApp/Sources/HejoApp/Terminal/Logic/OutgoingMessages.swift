// 서버가 받았다고 답하기 전의 내 글. **메모리에만** 둔다: 디스크·UserDefaults·로그에 쓰지 않는다.
// 서버 목록(`PageLoader`)에는 섞지 않고, 화면이 그릴 때만 `rows`로 합친다.
import Foundation
import HejoCore

/// 채팅 목록의 한 줄. `id`는 화면용이라 보내는 중인 글이 서버 글로 바뀌어도 그대로다.
struct ChatRow: Identifiable, Equatable, Sendable {
    let id: String
    let message: Message
    /// 서버 목록에 아직 없는 글.
    let isLocal: Bool
}

struct OutgoingMessage: Identifiable, Equatable, Sendable {
    /// `client_message_id`.
    let id: String
    let topicID: String
    /// 실패하면 되돌릴 초안.
    let snapshot: TopicDraft
    /// 화면용. `id`는 위 `id`와 같다.
    let message: Message
    /// 끼어들 때 진행 중이던 답 id. 비어 있으면 맨 끝.
    let before: [String]
}

struct OutgoingMessages: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var item: OutgoingMessage
        /// 서버가 받아들인 글. 서버 목록에 들어올 때까지 이 내용으로 그린다. `nil`이면 보내는 중.
        var accepted: Message?
    }

    private struct Alias: Equatable, Sendable {
        let rowID: String
        let topicID: String
    }

    /// 친 순서.
    private var entries: [Entry] = []
    /// 서버 글 id → 화면용 id. 그 글이 목록에 있는 동안 유지한다.
    private var aliases: [String: Alias] = [:]

    /// 맨 뒤에 더한다. 이미 있는 id면 그 자리에서 새 내용으로 바꾸고 다시 '보내는 중'으로 둔다.
    mutating func add(_ item: OutgoingMessage) {
        let entry = Entry(item: item)
        if let index = entries.firstIndex(where: { $0.item.id == item.id }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }

    /// 응답이나 이벤트가 왔다. 두 번 불러도 같고, 모르는 id면 아무것도 하지 않는다.
    mutating func accept(id: String, as message: Message) {
        guard let index = entries.firstIndex(where: { $0.item.id == id }), entries[index].accepted == nil else { return }
        entries[index].accepted = message
        // 화면용 id 하나에는 서버 글 하나만 잇는다(같은 id의 행이 둘이 되지 않게).
        aliases = aliases.filter { $0.value.rowID != id }
        aliases[message.id] = Alias(rowID: id, topicID: entries[index].item.topicID)
    }

    /// 보내지 못했다. 이미 `accept`됐거나 모르는 id면 `nil`.
    mutating func fail(id: String) -> OutgoingMessage? {
        guard let index = entries.firstIndex(where: { $0.item.id == id }), entries[index].accepted == nil else { return nil }
        return entries.remove(at: index).item
    }

    /// 서버 목록에 로컬 글을 합친다. 친 순서대로 한 건씩, 서버가 저장할 때와 같은 일을 한다:
    /// 글을 맨 끝(받아들인 글은 `seq` 자리)에 놓고, 끼어든 답(`before`)을 그 글 바로 뒤로 옮긴다.
    func rows(topicID: String, items: [Message]) -> [ChatRow] {
        var rows = aliases.isEmpty
            ? items.map { ChatRow(id: $0.id, message: $0, isLocal: false) }
            : items.map { ChatRow(id: aliases[$0.id]?.rowID ?? $0.id, message: $0, isLocal: false) }
        for entry in entries where entry.item.topicID == topicID {
            let item = entry.item
            let accepted = entry.accepted
            // 이미 서버 목록에 있으면 그 행이 이 글이다.
            if rows.contains(where: { $0.id == item.id }) { continue }
            if let accepted, Self.isAbove(accepted, items: items) { continue }
            // 받아들인 뒤에는 아직 옮겨지지 않은 진행 중인 답만 옮긴다. 끝난 답의 `seq`는 최종 자리다.
            let follows = { (row: ChatRow) -> Bool in
                guard !row.isLocal, item.before.contains(row.message.id) else { return false }
                guard let accepted else { return true }
                return row.message.state == .streaming && row.message.seq < accepted.seq
            }
            let answers = item.before.isEmpty ? [] : rows.filter(follows)
            if !answers.isEmpty { rows.removeAll(where: follows) }
            var index = rows.endIndex
            if let accepted, let next = rows.firstIndex(where: { !$0.isLocal && $0.message.seq > accepted.seq }) { index = next }
            rows.insert(contentsOf: [ChatRow(id: item.id, message: accepted ?? item.message, isLocal: true)] + answers, at: index)
        }
        return rows
    }

    /// 서버 목록에 들어온 글의 로컬 사본과 목록을 떠난 글의 대응을 치운다. 목록을 아직 불러오지 못했으면 그대로 둔다.
    /// 치울 것이 없으면 값이 같다. 관찰 대상에는 사본에서 부른 뒤 달라졌을 때만 대입한다.
    mutating func prune(topicID: String, items: [Message], isLoaded: Bool) {
        guard isLoaded, !(entries.isEmpty && aliases.isEmpty) else { return }
        let listed = Set(items.map(\.id))
        entries.removeAll { entry in
            guard entry.item.topicID == topicID, let accepted = entry.accepted else { return false }
            return listed.contains(accepted.id) || Self.isAbove(accepted, items: items)
        }
        // 다른 주제의 대응도 여기서 치운다. 그 주제로 돌아가면 목록을 새로 그리므로 화면용 id를 이을 일이 없다.
        let waiting = Set(entries.map(\.item.id))
        aliases = aliases.filter { listed.contains($0.key) || waiting.contains($0.value.rowID) }
    }

    /// 아직 응답도 이벤트도 받지 못한 글이 있는가. `nil`이면 전체 주제.
    func isSending(topicID: String?) -> Bool {
        entries.contains { $0.accepted == nil && (topicID == nil || $0.item.topicID == topicID) }
    }

    mutating func forget(topicID: String) {
        entries.removeAll { $0.item.topicID == topicID }
        aliases = aliases.filter { $0.value.topicID != topicID }
    }

    mutating func reset() {
        entries.removeAll()
        aliases.removeAll()
    }

    /// 불러온 목록보다 위쪽 페이지에 있을 글인가. 바로 앞 번호면 이어지는 글이라 위쪽으로 보지 않는다.
    private static func isAbove(_ message: Message, items: [Message]) -> Bool {
        guard let first = items.first else { return false }
        return message.seq + 1 < first.seq
    }
}
