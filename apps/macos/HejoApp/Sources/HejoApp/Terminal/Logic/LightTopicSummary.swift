import Foundation
import HejoCore

/// 관제실에서 보이는 주제만 모은다. 불완전한 목록에서도 읽은 행은 찾을 수 있지만 합계는 확정하지 않는다.
struct LightTopicSummary {
    enum ListKind: String {
        case running = "진행 중"
        case waiting = "확인 필요"
        case topics = "주제 선택"
    }

    let topics: [Topic]
    let running: [Topic]
    let waiting: [Topic]
    let runningCount: Int?
    let waitingCount: Int?
    let complete: Bool

    init(projectID: String?, page: ListState<Topic>, pending: PendingBoard?, stream: EventStreamStatus) {
        var seen = Set<String>()
        topics = page.items.filter { $0.projectID == projectID && !$0.archived && seen.insert($0.id).inserted }
        running = topics.filter {
            TopicWaiting.status(for: $0, hasPending: pending?.items(forTopic: $0.id).isEmpty == false) == .boarding
        }
        let byID = Dictionary(uniqueKeysWithValues: topics.map { ($0.id, $0) })
        // PendingBoard가 직접 대기, 헤드가 넘긴 일의 대기, 카드 대기를 순서대로 합치고 같은 주제는 한 번만 남긴다.
        let targets = pending.map { AttentionNavigator.targets(from: $0) }?.filter { $0.projectID == projectID } ?? []
        let waiting = targets.compactMap { byID[$0.topicID] }
        self.waiting = waiting
        complete = projectID != nil && page.hasLoadedInitialPage && page.phase == .idle
            && page.failure == nil && !page.hasMoreAbove && !page.hasMoreBelow
        let current = complete && stream == .live
        runningCount = current ? running.count : nil
        waitingCount = current && pending?.truncated == false && targets.count == waiting.count ? waiting.count : nil
    }

    func rows(_ kind: ListKind, query: String = "") -> [Topic] {
        switch kind {
        case .running: return running
        case .waiting: return waiting
        case .topics:
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return topics }
            return topics.filter { $0.title.localizedStandardContains(term) || $0.flightCode.localizedStandardContains(term) }
        }
    }
}

extension TerminalModel {
    var lightTopicSummary: LightTopicSummary {
        var page = topics
        page.items = displayedTopics
        return LightTopicSummary(
            projectID: lightReady && topicFilter == .all ? selectedProjectID : nil, page: page,
            pending: pendingLoaded ? pending : nil, stream: eventStream)
    }

    /// 팝오버가 열린 사이 보관·삭제·해결된 행은 무시한다. 응답은 본문의 대기 카드에서만 한다.
    @discardableResult
    func selectLightTopic(_ id: String, from kind: LightTopicSummary.ListKind) -> Bool {
        guard presentation.mode == .light, lightReady, overlay == nil,
              lightTopicSummary.rows(kind).contains(where: { $0.id == id }) else { return false }
        selectTopic(id)
        guard selectedTopicID == id else { return false }
        presentation.pendingFocusTopicID = nil
        if kind == .waiting { focusPending(topicID: id) }
        return true
    }

    func startLightTopic() {
        guard presentation.mode == .light, lightReady, overlay == nil else { return }
        overlay = .newTopic
    }
}
