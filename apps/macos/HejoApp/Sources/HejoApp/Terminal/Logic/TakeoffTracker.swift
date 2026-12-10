// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 활주로에서 한 번 이륙할 비행기(주제 하나가 DEPARTED로 바뀐 순간).
struct TakeoffEvent: Equatable, Identifiable {
    /// 이륙마다 늘어나는 번호(같은 주제가 나중에 다시 이륙해도 서로 다르다).
    let id: Int
    let topicID: String
    let projectID: String
    /// 비행기에 다는 전체 편명(예: `HJ108`).
    let flightCode: String
}

/// 주제가 DEPARTED로 바뀔 때마다 이륙을 정확히 한 번만 만들고, 이륙 대기열과 TODAY 숫자를 관리하는 값 타입.
///
/// 규칙(계약 8절 파생 규칙):
/// - 이륙은 `topic.updated`의 `takeoff == true`인 이벤트에서만 생긴다(이전 상태가 DEPARTED가 아니고 새 상태가 DEPARTED).
/// - 같은 이벤트 `id`를 다시 받으면(재연결 재생) 무시한다.
/// - 이미 DEPARTED로 알고 있는 주제의 DEPARTED 상태를 다시 받으면(보관·담당 변경 등) 이륙이 아니다.
/// - 목록을 새로 불러온 스냅샷은 상태만 기록하고 이륙을 만들지 않는다.
/// - 이륙은 한 번에 하나만 보이고, 나머지는 도착 순서대로 대기한다.
struct TakeoffTracker: Equatable {
    /// 중복 판정을 위해 기억하는 이벤트 id 수의 상한.
    static let rememberedEventLimit = 256

    private(set) var knownStatus: [String: TopicStatus] = [:]
    private var seenEventIDs: [String] = []
    private var seenEventIDSet: Set<String> = []
    private var nextSequence = 1
    /// 지금 활주로를 달리는 이륙.
    private(set) var active: TakeoffEvent?
    /// 차례를 기다리는 이륙(도착 순서).
    private(set) var waiting: [TakeoffEvent] = []
    /// 서버가 알려 준 오늘 이륙 수(`GET /summary`).
    private(set) var summaryBase = 0
    /// `summaryBase`를 받은 뒤 이벤트로 본 이륙 수.
    private(set) var takeoffsSinceSummary = 0

    init() {}

    /// 활주로 TODAY 숫자.
    var todayCount: Int { summaryBase + takeoffsSinceSummary }

    /// `GET /summary`의 `departed_today`를 기준으로 맞춘다(그 뒤 이벤트로 본 이륙은 다시 0부터 센다).
    mutating func setSummary(departedToday: Int) {
        summaryBase = max(0, departedToday)
        takeoffsSinceSummary = 0
    }

    /// 목록을 새로 불러온 상태(처음 불러오기·새로 고침·커서 만료 복구)를 기록한다. 이륙을 만들지 않는다.
    mutating func record(snapshot topics: [Topic]) {
        for topic in topics { knownStatus[topic.id] = topic.status }
    }

    /// `topic.updated` 이벤트를 반영한다. 이륙이 새로 생기면 그것을 돌려준다.
    @discardableResult
    mutating func observe(_ data: TopicUpdatedData, eventID: String?) -> TakeoffEvent? {
        if let eventID {
            guard !seenEventIDSet.contains(eventID) else { return nil }
            remember(eventID)
        }
        let topic = data.topic
        let prior = knownStatus[topic.id]
        knownStatus[topic.id] = topic.status
        guard data.takeoff, topic.status == .departed, prior != .departed else { return nil }
        let event = TakeoffEvent(id: nextSequence, topicID: topic.id, projectID: topic.projectID, flightCode: topic.flightCode)
        nextSequence += 1
        takeoffsSinceSummary += 1
        if active == nil { active = event } else { waiting.append(event) }
        return event
    }

    /// 지금 보이는 이륙이 끝났다. 대기 중인 다음 이륙이 있으면 그것이 이어서 시작된다.
    /// `id`가 지금 이륙과 다르면(이미 끝난 것을 다시 알림) 아무것도 하지 않는다.
    mutating func finish(id: Int) {
        guard active?.id == id else { return }
        active = waiting.isEmpty ? nil : waiting.removeFirst()
    }

    private mutating func remember(_ eventID: String) {
        seenEventIDs.append(eventID)
        seenEventIDSet.insert(eventID)
        if seenEventIDs.count > Self.rememberedEventLimit {
            seenEventIDSet.remove(seenEventIDs.removeFirst())
        }
    }
}
