import HejoCore
import Observation

/// 한 로그인 세션 안에서 원본 행과 전달이 모두 같은 화면만 다시 보여 준다.
/// 어느 답의 화면이 살아 있는지는 여기서만 정한다(`preview(for:)`).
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

    /// 답이 만들어진 순서. 글이 끼어들면 진행 중인 답의 `seq`는 맨 끝 번호로 커지지만(계약 6절 **끼워 넣은 글의 순서**)
    /// 서버는 화면 주인을 전달이 생긴 순서로 정하므로, 바뀌지 않는 `createdAt`을 먼저 보고 같을 때만 `seq`를 본다.
    private struct Order {
        let createdAt: String
        let seq: Int

        init(_ row: Message) {
            createdAt = row.createdAt
            seq = row.seq
        }

        static func < (a: Order, b: Order) -> Bool { (a.createdAt, a.seq) < (b.createdAt, b.seq) }
    }

    private struct Entry {
        let key: Key
        let order: Order
        let preview: BrowserPreview
        var state: MessageState
        var bytes = 0
        var wasLiveOnExit = false
        /// 더 새 답에 밀려났다. 조작하거나 그리는 중이면 끝날 때까지 살려 둔다.
        var superseded = false
    }

    private static let byteLimit = 32 * 1024 * 1024
    private static let perTopicLimit = 3
    private static let topicLimit = 5
    private static let totalLimit = 10
    /// 앞선 답의 화면 없음이 이만큼 이어지면 보관한다.
    private static let blankLimit: Duration = .seconds(3)
    private var selected: String?
    private var screenActive = false
    /// 살아 있는 답. 답이 만들어진 순서대로 둔다.
    private var live: [Entry] = []
    private var completed: [Entry] = []
    @ObservationIgnored private var newest: Key?
    /// 이번 실행에서 화면을 보인 답과 보관으로 끝난 답. 화면을 지워도 남겨 같은 답을 다시 고른다.
    @ObservationIgnored private var shown: Set<Key> = []
    @ObservationIgnored private var ended: Set<Key> = []
    @ObservationIgnored private var blankTimers: [Key: Task<Void, Never>] = [:]
    private let dismissals: BrowserPreviewDismissals
    private let blankWait: @MainActor (Duration) async throws -> Void
    private let makePreview: () -> BrowserPreview

    /// `blankWait`는 화면 없음을 확인하기 전 기다리는 시간이다(시험에서 바꾼다).
    init(dismissals: BrowserPreviewDismissals = .shared,
         blankWait: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         makePreview: @escaping () -> BrowserPreview = { BrowserPreview() }) {
        self.dismissals = dismissals
        self.blankWait = blankWait
        self.makePreview = makePreview
        follow()
    }

    func select(topicID: String?) {
        guard selected != topicID else { return }
        markSuperseded()
        selected = topicID
        newest = nil
        let leaving = live
        live.removeAll()
        for entry in leaving {
            if entry.superseded { ended.insert(entry.key) }
            if entry.state == .completed { archive(entry, wasLiveOnExit: !entry.superseded) }
            else { discard(entry) }
        }
        for entry in completed {
            if entry.preview.enlarged { entry.preview.enlarged = false }
            if !entry.preview.collapsed { entry.preview.toggleCollapse() }
        }
        updateBlankTimers()
    }

    /// 여러 주제가 같은 브라우저를 쓸 수 있다. 인계 전 촬영과 주제를 떠날 때 보관한 최신 화면도 폐기한다.
    func setScreenActive(_ active: Bool) {
        guard screenActive != active else { return }
        screenActive = active
        guard active else { return }
        markSuperseded()
        for entry in live {
            if entry.superseded { ended.insert(entry.key) }
            discard(entry)
        }
        live.removeAll()
        for entry in completed {
            if entry.wasLiveOnExit { discard(entry) }
            else if entry.preview.enlarged { entry.preview.enlarged = false }
        }
        completed.removeAll { $0.wasLiveOnExit }
        updateBlankTimers()
    }

    /// 이 답 아래에 둘 화면. 아직 화면을 받지 못한 살아 있는 답의 것도 돌려줘야 조회가 시작된다.
    func preview(for message: Message) -> BrowserPreview? {
        guard !screenActive, message.topicID == selected, let key = Key(message), !isDismissed(key) else { return nil }
        if let current = live.first(where: { $0.key == key }) { return current.preview }
        guard message.state == .completed else { return nil }
        return completed.first { $0.key == key }?.preview
    }

    /// 확대 창이 열린 항목. 보관된 '마지막 화면'을 크게 본 것도 포함한다.
    var enlargedEntry: (topicID: String, deliveryID: String, preview: BrowserPreview)? {
        (live + completed).first { $0.preview.enlarged }.map { ($0.key.topic, $0.key.delivery, $0.preview) }
    }

    /// 조작하거나 그리거나 한마디를 쓰는 다른 큰 화면이 있으면 그 창을 지킨다.
    func canEnlarge(_ preview: BrowserPreview) -> Bool {
        !(live + completed).contains { $0.preview !== preview && $0.preview.enlarged && $0.preview.holding }
    }

    /// 큰 화면은 하나만 연다. 보기만 하던 다른 창은 닫는다.
    func enlarge(_ preview: BrowserPreview) {
        guard canEnlarge(preview) else { return }
        for entry in live + completed where entry.preview !== preview && entry.preview.enlarged {
            entry.preview.enlarged = false
        }
        preview.enlarged = true
    }

    /// 현재 주제의 원본 목록과 대조한다. 화면을 그리는 뷰의 수명과 전달의 수명은 다르다.
    func sync(topicID: String, messages: [Message], headProfile: String?) {
        guard !screenActive, selected == topicID else { return }
        let rows = messages.compactMap { row -> (key: Key, message: Message)? in
            guard row.topicID == topicID, let key = Key(row), key.profile == headProfile else { return nil }
            return (key, row)
        }.sorted { Order($0.message) < Order($1.message) }
        let keys = Set(rows.map(\.key))
        purge { $0.topic == topicID && !keys.contains($0) }
        newest = rows.last?.key
        markSuperseded()
        let chosen = liveKeys(in: rows)
        for (key, message) in rows {
            if let index = live.firstIndex(where: { $0.key == key }) {
                if live[index].state != message.state { live[index].state = message.state }
                guard !chosen.contains(key) else { continue }
                if shown.contains(key), !isDismissed(key) {
                    if !live[index].superseded { live[index].superseded = true }
                } else {
                    discard(live.remove(at: index))
                }
            } else if chosen.contains(key) {
                let entry = Entry(key: key, order: Order(message), preview: openPreview(key), state: message.state)
                live.insert(entry, at: live.firstIndex { entry.order < $0.order } ?? live.endIndex)
            } else if let index = completed.firstIndex(where: { $0.key == key && $0.wasLiveOnExit }) {
                completed[index].wasLiveOnExit = false
                ended.insert(key)
            }
        }
        settle()
    }

    /// `past`면 가장 새 답은 빼고 찾는다. 아직 살아 있는 앞선 답의 화면도 지난 화면이다.
    func reopen(topicID: String, past: Bool) -> String? {
        guard !screenActive, selected == topicID else { return nil }
        if let current = live.last(where: {
            (!past || $0.key != newest) && ($0.preview.frame != nil || $0.preview.collapsed)
        }) {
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

    // MARK: 살아 있는 답

    /// 가장 새 답, 그보다 앞서 브라우저를 쓴 가장 새 답, 그것보다 새로운 답 가운데 일을 맡긴 가장 새 답.
    /// 실제로 화면을 내줄 답은 서버가 정한다. 닫은 답과 보관으로 끝난 답 대신 더 옛 답을 고르지 않는다.
    private func liveKeys(in rows: [(key: Key, message: Message)]) -> Set<Key> {
        guard let newest = rows.last else { return [] }
        let used = rows.dropLast().lastIndex { shown.contains($0.key) || Self.usedBrowser($0.message) }
        let delegated = rows[(used.map { $0 + 1 } ?? 0)...].last {
            $0.message.delegations?.contains { $0.role == "sent" } == true
        }
        return Set([newest, used.map { rows[$0] }, delegated].compactMap { $0?.key }.filter { !ended.contains($0) && !isDismissed($0) })
    }

    private static func usedBrowser(_ message: Message) -> Bool {
        message.activities.contains { $0.name.hasPrefix("browser_") || $0.name == "hejo_secure_input" }
    }

    private func isDismissed(_ key: Key) -> Bool {
        dismissals.isDismissed(topicID: key.topic, deliveryID: key.delivery)
    }

    /// 주제를 떠날 때 보관한 것이면 이어 쓰고, 아니면 새로 만든다.
    private func openPreview(_ key: Key) -> BrowserPreview {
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
            default: self?.remove(topicID: key.topic)
            }
        }
        return preview
    }

    // MARK: 앞선 답의 보관

    /// `sync`를 기다리지 않고 살아 있는 화면의 변화를 따라간다. 등록은 늘 하나이고, 지워진 항목은 다시 등록할 때 빠진다.
    private func follow() {
        withObservationTracking {
            for entry in live {
                _ = entry.preview.holding
                _ = Self.isBlank(entry.preview)
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.settle()
                self?.follow()
            }
        }
    }

    private func settle() {
        markSuperseded()
        for entry in live where entry.superseded && !entry.preview.holding { retire(entry.key) }
        updateBlankTimers()
    }

    /// 더 새 답이 화면을 냈으면 앞선 답은 밀려난 것이다.
    private func markSuperseded() {
        for entry in live where entry.preview.hasShownFrame { shown.insert(entry.key) }
        guard let latest = live.lastIndex(where: { shown.contains($0.key) }) else { return }
        for index in live.indices.prefix(upTo: latest) where !live[index].superseded { live[index].superseded = true }
    }

    /// 살아 있던 답을 끝낸다. 다시 살리지 않는다.
    private func retire(_ key: Key) {
        guard let index = live.firstIndex(where: { $0.key == key }) else { return }
        let entry = live.remove(at: index)
        ended.insert(key)
        if entry.state == .completed { archive(entry) } else { discard(entry) }
    }

    /// 화면을 보인 뒤 없어졌는가. 접거나 일시정지한 것과 조작·그리기 중인 것은 세지 않는다.
    /// 서버가 화면 없음으로 답한 것만 센다. 다른 조작 때문에 거절되면(`preview_stale`) 안내가 남으므로 빠진다.
    private static func isBlank(_ preview: BrowserPreview) -> Bool {
        preview.hasShownFrame && preview.screenGone && preview.streaming && !preview.holding && preview.notice == nil
    }

    private func updateBlankTimers() {
        let blank = live.filter { $0.key != newest && Self.isBlank($0.preview) }
        let keys = Set(blank.map(\.key))
        for (key, timer) in blankTimers where !keys.contains(key) {
            timer.cancel()
            blankTimers[key] = nil
        }
        for entry in blank where blankTimers[entry.key] == nil {
            blankTimers[entry.key] = waitWhileBlank(entry.key, entry.preview)
        }
    }

    private func waitWhileBlank(_ key: Key, _ preview: BrowserPreview) -> Task<Void, Never> {
        Task { [weak self, weak preview, blankWait] in
            do { try await blankWait(Self.blankLimit) } catch { return }
            guard !Task.isCancelled, let self, let preview else { return }
            self.blankTimers[key] = nil
            if Self.isBlank(preview) { self.retire(key) }
        }
    }

    // MARK: 정리

    private func purge(_ matches: (Key) -> Bool) {
        for entry in live + completed where matches(entry.key) { discard(entry) }
        if live.contains(where: { matches($0.key) }) { live.removeAll { matches($0.key) } }
        if completed.contains(where: { matches($0.key) }) { completed.removeAll { matches($0.key) } }
        updateBlankTimers()
    }

    private func discard(_ entry: Entry) {
        if entry.preview.enlarged { entry.preview.enlarged = false }
        entry.preview.discard()
    }

    private func archive(_ entry: Entry, wasLiveOnExit: Bool = false) {
        guard let bytes = entry.preview.finish(), bytes <= Self.byteLimit else {
            discard(entry)
            return
        }
        if entry.preview.enlarged { entry.preview.enlarged = false }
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
            discard(completed.remove(at: inTopic[0]))
        }
        while Set(completed.map(\.key.topic)).count > Self.topicLimit {
            remove(topicID: completed[0].key.topic)
        }
        while completed.count > Self.totalLimit || completed.reduce(0, { $0 + $1.bytes }) > Self.byteLimit {
            discard(completed.removeFirst())
        }
    }
}
