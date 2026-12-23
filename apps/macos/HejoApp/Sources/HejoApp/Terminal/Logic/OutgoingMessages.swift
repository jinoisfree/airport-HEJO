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
    private var items: [OutgoingMessage] = []

    mutating func add(_ item: OutgoingMessage) { items.append(item) }

    /// 응답이나 이벤트가 왔다. 두 번 불러도 같다.
    mutating func accept(id: String, as message: Message) { items.removeAll { $0.id == id } }

    /// 보내지 못했다. 이미 `accept`됐으면 `nil`.
    mutating func fail(id: String) -> OutgoingMessage? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    func rows(topicID: String, items: [Message]) -> [ChatRow] {
        items.map { ChatRow(id: $0.id, message: $0, isLocal: false) }
            + self.items.filter { $0.topicID == topicID }.map { ChatRow(id: $0.id, message: $0.message, isLocal: true) }
    }

    /// 서버 목록에 들어온 글의 로컬 사본을 치운다.
    mutating func prune(topicID: String, items: [Message], isLoaded: Bool) {}

    /// 아직 응답도 이벤트도 받지 못한 글이 있는가. `nil`이면 전체 주제.
    func isSending(topicID: String?) -> Bool { items.contains { topicID == nil || $0.topicID == topicID } }

    mutating func forget(topicID: String) { items.removeAll { $0.topicID == topicID } }

    mutating func reset() { items.removeAll() }
}
