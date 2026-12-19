// 주제 상태·이륙 이벤트·프로젝트 삭제 응답·목록 스냅샷·다시 연결 때의 단건 조회를 활주로 장면 명령으로 바꾼다.
// 순수 값 타입이라 화면·시계·통신 없이 시험한다. 장면이 비어 있는지(`sceneIdle`)는 부르는 쪽이 장면 계산에서 읽어 넘긴다.
import Foundation
import HejoCore

/// 활주로 장면이 맡을 주제를 정하는 규칙.
///
/// - 맡기: 장면이 평소이고 맡은 주제가 없을 때 어떤 주제가 진행 중(`BOARDING`·`HOLDING`·`PAGING`, 보관 아님)으로 바뀌면 맡는다(`start`).
/// - 유지: 맡은 주제가 진행 중 상태 사이를 오가는 동안은 그대로다.
/// - 이륙: 맡은 주제의 이륙 이벤트가 오면 `finish`(한 번만). 평소 상태에서 시작을 보지 못했고 제외되지 않은 주제의 이륙은 `startAndFinish`.
/// - 제외: 장면이 바쁜 동안 일을 시작한 주제는 제외 목록에 들어가 그 일이 끝날 때까지 장면을 만들지 않는다(프로젝트와 무관).
///   그 주제의 이륙이 오면 장면 없이 빠진다. 이륙 없이 끝난 것이 확인되면 "끝남 확인"으로 표시해 두고,
///   그 뒤 이륙이 오면 장면 없이 빠지고, 새로 일을 시작하면 빠진 뒤 평소 규칙을 따른다. 없는 주제(404·삭제)는 곧바로 빠진다.
/// - 놓기(`cancel`): 이륙 이벤트를 받지 못한 채 끝난 것이 확인될 때만. ① 그 주제 프로젝트의 삭제 성공 응답,
///   ② 스냅샷에 들어 있고 끝난 상태, ③ 스냅샷에 없으면 다시 연결할 때 단건 조회로 404이거나 끝난 상태. 이벤트로 끝난 상태를 받아도 놓는다.
///   스냅샷에 없다는 것만으로는 놓지 않는다. ④ 이륙 이벤트를 이미 받았으면 어떤 경로로도 놓지 않는다.
/// - 단건 조회 결과는 그 조회 차례가 지금 차례이고, 조회를 시작한 뒤 그 주제의 이벤트·스냅샷을 처리하지 않았을 때만 반영한다
///   (늦게 온 결과가 더 새로운 이벤트를 덮지 않게).
/// - 쉬기(`rest`): 창이 오래 보이지 않으면 맡은 주제·제외 목록·"끝남 확인"을 모두 버린다. 쉬는 동안은 일 시작을 맡지도 제외하지도
///   않고, 이륙도 장면을 만들지 않으며, 단건 조회할 주제도 없다. 다시 보이면(`wake`) 빈 상태에서 평소 규칙을 따른다.
struct RunwayDirector: Equatable {
    /// 맡은 주제.
    struct Claim: Equatable {
        var topicID: String
        var projectID: String
        /// 이 주제의 이륙 이벤트를 받았다(받은 뒤에는 장면을 취소하지 않는다).
        var takeoffReceived: Bool
    }

    /// 제외 목록의 한 주제.
    struct Exclusion: Equatable {
        var projectID: String
        /// 이륙 없이 끝난 것이 확인됐다(스냅샷·단건 조회·이벤트, 또는 맡았다가 놓은 주제).
        var endConfirmed: Bool
    }

    /// 단건 조회(`GET /topics/{id}`) 결과.
    enum Lookup: Equatable {
        case found(Topic)
        /// `404 topic_not_found`.
        case notFound
        /// 통신 오류 등. 유지하고 다음 다시 연결 때 다시 확인한다.
        case failed
    }

    /// "끝남 확인" 기록이 이보다 많아지면 가장 오래된 것부터 잊는다(진행 중인 제외는 지우지 않는다).
    static let confirmedEndLimit = 256

    private(set) var claim: Claim?
    private(set) var exclusions: [String: Exclusion] = [:]
    /// 쉬는 상태(창이 오래 보이지 않음).
    private(set) var resting = false
    /// 단건 조회 차례 번호. 새 차례를 시작하거나 쉬면 올라가 앞 차례의 결과를 버린다.
    private(set) var verificationRound = 0
    /// 지금 차례에서 결과를 기다리는 주제. 그 주제의 이벤트·스냅샷을 처리했거나 기록에서 지우면 빠지고, 빠진 주제의 결과는 버린다.
    /// 한 차례의 대상만 담고 차례마다 새로 채우므로 커지지 않는다.
    private(set) var awaitingLookup: Set<String> = []
    /// "끝남 확인" 기록의 순서(오래된 것부터).
    private var confirmedOrder: [String] = []

    init() {}

    // MARK: 입력

    /// `topic.updated` 하나(재생이 아닌 것). `takeoff`는 이륙 관측(`TakeoffTracker`)이 이륙으로 센 이벤트인지,
    /// `sceneIdle`은 장면 계산이 평소 상태이고 맡은 주제가 없는지다.
    mutating func topicUpdated(_ topic: Topic, takeoff: Bool, sceneIdle: Bool) -> RunwayCommand? {
        let id = topic.id
        awaitingLookup.remove(id)
        guard !resting else { return nil }
        if takeoff {
            if var current = claim, current.topicID == id {
                guard !current.takeoffReceived else { return nil }
                current.takeoffReceived = true
                claim = current
                return .finish(topicID: id)
            }
            if exclusions[id] != nil {
                removeExclusion(id)
                return nil
            }
            guard claim == nil, sceneIdle else { return nil }
            claim = Claim(topicID: id, projectID: topic.projectID, takeoffReceived: true)
            return .startAndFinish(topicID: id, title: topic.title, flightCode: topic.flightCode)
        }
        if let current = claim, current.topicID == id {
            return Self.isWorking(topic) ? nil : release(id, rememberEnd: true)
        }
        if let exclusion = exclusions[id] {
            if !Self.isWorking(topic) {
                confirmEnd(id)
                return nil
            }
            guard exclusion.endConfirmed else { return nil }
            // 끝난 것이 확인된 뒤 새로 일을 시작했다: 기록을 지우고 평소 규칙을 따른다.
            removeExclusion(id)
        }
        guard Self.isWorking(topic) else { return nil }
        if claim == nil, sceneIdle {
            claim = Claim(topicID: id, projectID: topic.projectID, takeoffReceived: false)
            return .start(topicID: id, title: topic.title, flightCode: topic.flightCode)
        }
        exclusions[id] = Exclusion(projectID: topic.projectID, endConfirmed: false)
        return nil
    }

    mutating func topicDeleted(_ id: String) -> RunwayCommand? {
        removeExclusion(id)
        return release(id, rememberEnd: false)
    }

    /// 프로젝트 삭제 요청이 **성공 응답**을 받았다(409 등 거절에서는 부르지 않는다).
    mutating func projectDeleted(_ projectID: String) -> RunwayCommand? {
        for (id, exclusion) in exclusions where exclusion.projectID == projectID { removeExclusion(id) }
        guard let current = claim, current.projectID == projectID else { return nil }
        return release(current.topicID, rememberEnd: false)
    }

    /// 목록을 새로 불러온 스냅샷. 장면을 만들지 않는다. 들어 있는 주제만 판단하고, 없다는 것은 근거로 쓰지 않는다.
    mutating func snapshot(_ topics: [Topic]) -> RunwayCommand? {
        var command: RunwayCommand?
        for topic in topics {
            awaitingLookup.remove(topic.id)
            if let current = claim, current.topicID == topic.id {
                if Self.isEnded(topic) { command = release(topic.id, rememberEnd: true) ?? command }
                continue
            }
            guard let exclusion = exclusions[topic.id] else { continue }
            if Self.isEnded(topic) {
                confirmEnd(topic.id)
            } else if exclusion.endConfirmed {
                // 끝난 뒤 새로 시작한 일(시작 이벤트는 보지 못함): 기록을 지운다.
                removeExclusion(topic.id)
            }
        }
        return command
    }

    /// 다시 연결할 때 단건 조회로 확인할 주제: 맡은 주제(이륙을 아직 받지 않은 것)와 끝남이 확인되지 않은 제외 주제 가운데
    /// 지금 목록(`listed`)에 들어 있지 않은 것. 맡은 주제가 먼저이고 나머지는 id 순서.
    func topicsToVerify(listed: Set<String>) -> [String] {
        guard !resting else { return [] }
        var result: [String] = []
        if let current = claim, !current.takeoffReceived, !listed.contains(current.topicID) { result.append(current.topicID) }
        let excluded = exclusions.filter { !$0.value.endConfirmed && !listed.contains($0.key) }.keys.sorted()
        result.append(contentsOf: excluded)
        return result
    }

    /// 다시 연결할 때의 단건 조회 차례를 시작한다(`topics`는 `topicsToVerify`의 결과). 앞 차례의 결과는 이제 버린다.
    mutating func beginVerification(_ topics: [String]) -> Int {
        verificationRound += 1
        awaitingLookup = resting ? [] : Set(topics)
        return verificationRound
    }

    /// `round`가 아직 지금 차례다(새 차례가 시작되거나 쉬는 상태가 되지 않았다).
    func isCurrentVerification(_ round: Int) -> Bool { round == verificationRound && !resting }

    /// 단건 조회 결과를 반영한다. 차례가 지났거나 조회를 시작한 뒤 그 주제의 이벤트·스냅샷을 처리했으면 버린다.
    /// 조회하는 동안 상태가 바뀌었을 수 있으므로 지금 기록에 맞춰 판단한다.
    mutating func verified(topicID: String, round: Int, _ result: Lookup) -> RunwayCommand? {
        guard isCurrentVerification(round), awaitingLookup.remove(topicID) != nil else { return nil }
        switch result {
        case .failed:
            return nil
        case .found(let topic):
            return snapshot([topic])
        case .notFound:
            removeExclusion(topicID)
            guard let current = claim, current.topicID == topicID else { return nil }
            return release(topicID, rememberEnd: false)
        }
    }

    /// 장면이 평소로 돌아왔다(맡은 주제가 없어졌다). 이륙이 끝나 새 기체가 들어왔거나 취소가 끝난 것이다.
    mutating func sceneSettled() {
        claim = nil
    }

    /// 쉬는 상태로 들어간다: 맡은 주제(이륙 신호를 받았든 아니든)와 제외 목록·"끝남 확인"을 모두 버린다.
    /// 장면은 부르는 쪽이 곧바로 평소로 돌린다(이륙을 만들지 않는다).
    mutating func rest() {
        resting = true
        claim = nil
        exclusions = [:]
        confirmedOrder = []
        awaitingLookup = []
        verificationRound += 1
    }

    /// 쉬는 상태에서 나온다(창이 다시 보인다). 빈 상태에서 평소 규칙을 따른다.
    mutating func wake() {
        resting = false
    }

    // MARK: 상태 판단

    /// 진행 중인 일(`BOARDING`·`HOLDING`·`PAGING`, 보관 아님).
    static func isWorking(_ topic: Topic) -> Bool {
        !topic.archived && (topic.status == .boarding || topic.status == .holding || topic.status == .paging)
    }

    /// 끝난 일(`DEPARTED`·`DELAYED`, 또는 보관).
    static func isEnded(_ topic: Topic) -> Bool { !isWorking(topic) }

    // MARK: 내부

    /// 맡은 주제를 놓는다. 이륙 이벤트를 이미 받았으면 놓지 않는다(④).
    /// `rememberEnd`면 그 주제를 "끝남 확인"으로 남겨, 같은 일의 이륙 이벤트가 뒤늦게 와도 장면을 만들지 않게 한다.
    private mutating func release(_ topicID: String, rememberEnd: Bool) -> RunwayCommand? {
        guard let current = claim, current.topicID == topicID, !current.takeoffReceived else { return nil }
        claim = nil
        awaitingLookup.remove(topicID)
        if rememberEnd {
            exclusions[topicID] = Exclusion(projectID: current.projectID, endConfirmed: false)
            confirmEnd(topicID)
        }
        return .cancel(topicID: topicID)
    }

    private mutating func confirmEnd(_ topicID: String) {
        guard var exclusion = exclusions[topicID] else { return }
        if !exclusion.endConfirmed {
            exclusion.endConfirmed = true
            exclusions[topicID] = exclusion
            confirmedOrder.append(topicID)
        }
        while confirmedOrder.count > Self.confirmedEndLimit {
            let oldest = confirmedOrder.removeFirst()
            if exclusions[oldest]?.endConfirmed == true { exclusions[oldest] = nil }
        }
    }

    private mutating func removeExclusion(_ topicID: String) {
        exclusions[topicID] = nil
        awaitingLookup.remove(topicID)
        confirmedOrder.removeAll { $0 == topicID }
    }
}
