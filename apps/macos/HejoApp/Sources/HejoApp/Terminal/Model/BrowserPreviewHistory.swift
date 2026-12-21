import HejoCore
import Observation

/// 한 로그인 세션 안에서 원본 행과 전달이 모두 같은 화면만 다시 보여 준다.
@MainActor @Observable
final class BrowserPreviewHistory {
    private struct Key: Hashable {
        let topic: String
        let message: String
        let delivery: String
        let profile: String

        init?(_ row: Message) {
            guard row.authorKind == .agent, let author = row.authorProfile, !author.isEmpty,
                  let deliveryID = row.deliveryID else { return nil }
            topic = row.topicID
            message = row.id
            delivery = deliveryID
            profile = author
        }
    }

    private struct Entry {
        let key: Key
        let preview: BrowserPreview
        var state: MessageState
        var bytes = 0
        var wasLiveOnExit = false
    }

    private static let byteLimit = 32 * 1024 * 1024
    private static let perTopicLimit = 3
    private static let topicLimit = 5
    private static let totalLimit = 10
    private var selected: String?
    private var screenActive = false
    private var live: [Entry] = []
    private var completed: [Entry] = []
    private let makePreview: () -> BrowserPreview

    init(makePreview: @escaping () -> BrowserPreview = { BrowserPreview() }) {
        self.makePreview = makePreview
    }

    func select(topicID: String?) {
        guard selected != topicID else { return }
        selected = topicID
        let leaving = live
        live.removeAll()
        for entry in leaving {
            if entry.state == .completed { archive(entry, wasLiveOnExit: true) }
            else { entry.preview.discard() }
        }
        for entry in completed where !entry.preview.collapsed { entry.preview.toggleCollapse() }
    }

    /// 여러 주제가 같은 브라우저를 쓸 수 있다. 인계 전 촬영과 주제를 떠날 때 보관한 최신 화면도 폐기한다.
    func setScreenActive(_ active: Bool) {
        guard screenActive != active else { return }
        screenActive = active
        guard active else { return }
        for entry in live { entry.preview.discard() }
        live.removeAll()
        for entry in completed where entry.wasLiveOnExit { entry.preview.discard() }
        completed.removeAll { $0.wasLiveOnExit }
    }

    func preview(for message: Message) -> BrowserPreview? {
        guard !screenActive, message.topicID == selected, let key = Key(message) else { return nil }
        if let current = live.first(where: { $0.key == key }) { return current.preview }
        guard message.state == .completed else { return nil }
        return completed.first { $0.key == key }?.preview
    }

    /// 현재 주제의 원본 목록과 대조한다. 화면을 그리는 뷰의 수명과 전달의 수명은 다르다.
    func sync(topicID: String, messages: [Message], headProfile: String?, latestLiveDeliveryID: String? = nil) {
        guard !screenActive, selected == topicID else { return }
        let rows = messages.compactMap { row -> (Key, MessageState, Bool)? in
            guard row.topicID == topicID, let key = Key(row), key.profile == headProfile else { return nil }
            let isLive = latestLiveDeliveryID.map { $0 == key.delivery } ?? (row.state == .streaming)
            guard isLive || row.state == .completed else { return nil }
            return (key, row.state, isLive)
        }
        let keys = Set(rows.map(\.0))
        purge { $0.topic == topicID && !keys.contains($0) }
        for (key, state, isLive) in rows {
            if !isLive {
                if let index = live.firstIndex(where: { $0.key == key }) { archive(live.remove(at: index)) }
                if let index = completed.firstIndex(where: { $0.key == key && $0.wasLiveOnExit }) {
                    completed[index].wasLiveOnExit = false
                }
            } else if let index = live.firstIndex(where: { $0.key == key }) {
                if live[index].state != state { live[index].state = state }
            } else {
                let preview: BrowserPreview
                if let index = completed.firstIndex(where: { $0.key == key }) {
                    preview = completed.remove(at: index).preview
                    preview.resume()
                } else {
                    preview = makePreview()
                }
                preview.onAccessLost = { [weak self] error in
                    switch error {
                    case .unauthorized, .pluginNotEnabled: self?.clear()
                    case .notFound(.delivery, _): self?.remove(messageID: key.message)
                    default: self?.remove(topicID: topicID)
                    }
                }
                live.append(Entry(key: key, preview: preview, state: state))
            }
        }
    }

    func reopen(topicID: String, past: Bool) -> String? {
        guard !screenActive, selected == topicID else { return nil }
        if !past, let current = live.last(where: { $0.preview.frame != nil || $0.preview.collapsed }) {
            if current.preview.collapsed { current.preview.toggleCollapse() }
            return current.key.message
        }
        guard let entry = completed.last(where: { $0.key.topic == topicID }) else { return nil }
        if entry.preview.collapsed { entry.preview.toggleCollapse() }
        return entry.key.message
    }

    func remove(topicID: String) { purge { $0.topic == topicID } }
    func remove(messageID: String) { purge { $0.message == messageID } }
    func clear() { purge { _ in true } }

    private func purge(_ matches: (Key) -> Bool) {
        for entry in live + completed where matches(entry.key) { entry.preview.discard() }
        if live.contains(where: { matches($0.key) }) { live.removeAll { matches($0.key) } }
        if completed.contains(where: { matches($0.key) }) { completed.removeAll { matches($0.key) } }
    }

    private func archive(_ entry: Entry, wasLiveOnExit: Bool = false) {
        guard let bytes = entry.preview.finish(), bytes <= Self.byteLimit else {
            entry.preview.discard()
            return
        }
        var saved = entry
        saved.state = .completed
        saved.bytes = bytes
        saved.wasLiveOnExit = wasLiveOnExit
        completed.append(saved)
        trim(topic: entry.key.topic)
    }

    private func trim(topic: String) {
        let inTopic = completed.indices.filter { completed[$0].key.topic == topic }
        if inTopic.count > Self.perTopicLimit {
            completed.remove(at: inTopic[0]).preview.discard()
        }
        while Set(completed.map(\.key.topic)).count > Self.topicLimit {
            remove(topicID: completed[0].key.topic)
        }
        while completed.count > Self.totalLimit || completed.reduce(0, { $0 + $1.bytes }) > Self.byteLimit {
            completed.removeFirst().preview.discard()
        }
    }
}
