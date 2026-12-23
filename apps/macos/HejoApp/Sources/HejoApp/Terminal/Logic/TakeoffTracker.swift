// 이륙 관측: 이륙 이벤트를 한 번씩만 세고(TODAY), 펫이 읽는 "알림용 이륙"을 이벤트마다 하나 내준다.
// 활주로 장면을 맡을지는 `RunwayDirector`가 정한다. 여기의 알림 차례 목록(`noticeBacklog`)은 펫 알림 전용이고 장면과 무관하다.
import Foundation
import HejoCore

/// 펫이 읽는 알림용 이륙(이륙 이벤트 하나에 하나). 장면을 만들지 않은 이륙(겹쳐서 제외한 것 포함)도 똑같이 나온다.
struct TakeoffNotice: Equatable, Identifiable {
    /// 이륙마다 늘어나는 번호(같은 주제가 나중에 다시 이륙해도 서로 다르다).
    let id: Int
    let topicID: String
    let projectID: String
    /// 전체 편명(예: `HJ108`).
    let flightCode: String
}

/// `topic.updated` 하나를 관측한 결과.
struct TakeoffObservation: Equatable {
    /// 이 이벤트가 이륙이면 그 알림. 아니면 `nil`.
    var takeoff: TakeoffNotice?
}

/// 주제가 DEPARTED로 바뀔 때마다 이륙을 정확히 한 번만 세고, TODAY 숫자와 펫 알림용 이륙을 관리하는 값 타입.
///
/// 규칙(계약 8절 파생 규칙):
/// - 이륙은 `topic.updated`의 `takeoff == true`인 이벤트에서만 생긴다(이전 상태가 DEPARTED가 아니고 새 상태가 DEPARTED).
/// - 같은 이벤트 `id`를 다시 받으면(재연결 재생) 무시한다.
/// - 이미 DEPARTED로 알고 있는 주제의 DEPARTED 상태를 다시 받으면(보관·담당 변경 등) 이륙이 아니다.
/// - 목록을 새로 불러온 스냅샷은 상태만 기록하고 이륙을 만들지 않는다.
/// - TODAY = 서버 요약 값 + 그 뒤 이벤트로 본 이륙 수.
struct TakeoffTracker: Equatable {
    /// 중복 판정을 위해 기억하는 이벤트 id 수의 상한.
    static let rememberedEventLimit = 256

    private(set) var knownStatus: [String: TopicStatus] = [:]
    /// 이벤트·스냅샷으로 본 주제의 프로젝트(전달 완료 이벤트의 프로젝트를 알 때 쓴다).
    private(set) var knownProject: [String: String] = [:]
    private var seenEventIDs: [String] = []
    private var seenEventIDSet: Set<String> = []
    /// 다음 알림 번호. 세션을 새로 시작해도 이어 간다(펫이 같은 번호를 이미 본 알림으로 여기지 않게).
    private(set) var nextNoticeID: Int
    /// 가장 최근에 생긴 알림용 이륙.
    private(set) var lastNotice: TakeoffNotice?
    /// 펫 알림 차례 목록(도착 순서). 활주로 장면과 무관하다: 이륙이 겹쳐도 펫이 이벤트마다 한 번씩 알리도록
    /// 맨 앞 하나를 일정 시간 보인 뒤(`noticeShown`) 다음으로 넘긴다.
    private(set) var noticeBacklog: [TakeoffNotice] = []
    /// 서버가 알려 준 오늘 이륙 수(`GET /summary`).
    private(set) var summaryBase = 0
    /// `summaryBase`를 받은 뒤 이벤트로 본 이륙 수.
    private(set) var takeoffsSinceSummary = 0

    /// `notices`는 앞 관측기에서 아직 보이지 않은 알림(같은 서버로 세션을 새로 시작할 때 이어 받는다). 다음 번호는 그 뒤에서 시작한다.
    init(nextNoticeID: Int = 1, notices: [TakeoffNotice] = []) {
        self.nextNoticeID = max(1, nextNoticeID, (notices.map(\.id).max() ?? 0) + 1)
        noticeBacklog = notices
    }

    /// 펫 스냅샷이 보이는 알림용 이륙(차례 목록의 맨 앞). 없으면 `nil`.
    var currentNotice: TakeoffNotice? { noticeBacklog.first }

    mutating func remove(topicID: String) {
        knownStatus[topicID] = nil
        knownProject[topicID] = nil
        if lastNotice?.topicID == topicID { lastNotice = nil }
        noticeBacklog.removeAll { $0.topicID == topicID }
    }

    /// 맨 앞 알림을 다 보였다. `id`가 맨 앞과 다르면(이미 넘긴 것) 아무것도 하지 않는다.
    mutating func noticeShown(id: Int) {
        guard noticeBacklog.first?.id == id else { return }
        noticeBacklog.removeFirst()
    }

    /// 활주로 TODAY 숫자.
    var todayCount: Int { summaryBase + takeoffsSinceSummary }

    /// `GET /summary`의 `departed_today`를 기준으로 맞춘다(그 뒤 이벤트로 본 이륙은 다시 0부터 센다).
    mutating func setSummary(departedToday: Int) {
        summaryBase = max(0, departedToday)
        takeoffsSinceSummary = 0
    }

    /// 목록을 새로 불러온 상태(처음 불러오기·새로 고침·커서 만료 복구)를 기록한다. 이륙을 만들지 않는다.
    mutating func record(snapshot topics: [Topic]) {
        for topic in topics {
            knownStatus[topic.id] = topic.status
            knownProject[topic.id] = topic.projectID
        }
    }

    /// `topic.updated` 이벤트를 반영한다. 이미 받은 이벤트 id면 `nil`(재생), 아니면 관측 결과(이륙이면 알림 포함).
    /// `quiet`이면 이륙은 세되 알림 차례에는 넣지 않는다(통화 중인 음성대화 주제).
    @discardableResult
    mutating func observe(_ data: TopicUpdatedData, eventID: String?, quiet: Bool = false) -> TakeoffObservation? {
        if let eventID {
            guard !seenEventIDSet.contains(eventID) else { return nil }
            remember(eventID)
        }
        let topic = data.topic
        let prior = knownStatus[topic.id]
        knownStatus[topic.id] = topic.status
        knownProject[topic.id] = topic.projectID
        guard data.takeoff, topic.status == .departed, prior != .departed else { return TakeoffObservation() }
        let notice = TakeoffNotice(id: nextNoticeID, topicID: topic.id, projectID: topic.projectID, flightCode: topic.flightCode)
        nextNoticeID += 1
        takeoffsSinceSummary += 1
        if !quiet {
            lastNotice = notice
            noticeBacklog.append(notice)
        }
        return TakeoffObservation(takeoff: notice)
    }

    private mutating func remember(_ eventID: String) {
        seenEventIDs.append(eventID)
        seenEventIDSet.insert(eventID)
        if seenEventIDs.count > Self.rememberedEventLimit {
            seenEventIDSet.remove(seenEventIDs.removeFirst())
        }
    }
}
