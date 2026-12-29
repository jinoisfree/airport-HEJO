import Foundation

/// 같은 서버에 연결해 쓰는 동안만 주제별 읽던 행을 기억한다. 기록이 없으면 최신 글을 따라간다.
@MainActor
final class ChatReadingPosition {
    struct Row: Equatable, Sendable {
        let id: String
        /// 대기 카드는 순번이 없다.
        let seq: Int?
        /// 폭을 바꾸면 같은 글의 높이도 바뀌므로 행 안에서 읽던 지점을 비율로 기록한다.
        let fraction: CGFloat
    }

    private var rows: [String: Row] = [:]

    subscript(topicID: String) -> Row? {
        get { rows[topicID] }
        set { rows[topicID] = newValue }
    }

    func remove(topicID: String) { rows.removeValue(forKey: topicID) }
    func removeAll() { rows.removeAll() }
}
