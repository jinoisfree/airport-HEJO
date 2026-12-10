// HEJO v1 신규(원본의 작업 상태·입력 중 판단을 HejoCore 상태로 바꾼 부분). 원본 대응: PetView의 hasAsked·isTyping·sendFailed·taskState.
import Foundation
import HejoCore

/// 펫이 읽는 HejoCore 상태의 사본(터미널 모델에서 뽑는다). AppKit과 네트워크 없이 시험할 수 있다.
struct PetSnapshot: Equatable {
    struct Project: Equatable {
        var id: String
        var name: String
        var status: ProjectStatus
        /// 작업 중(BOARDING)인 직원의 표시 이름.
        var boardingMembers: [String] = []
    }
    struct Message: Equatable {
        var id: String
        var topicID: String
        var seq: Int
        var fromUser: Bool
        var profile: String?
        var text: String
        var state: MessageState
    }
    struct Takeoff: Equatable {
        var id: Int
        var flightCode: String
    }
    var connected = false
    var projects: [Project] = []
    /// 오래된 것부터.
    var pending: [Pending] = []
    /// 프로필 → 표시 이름.
    var names: [String: String] = [:]
    var selectedTopicID: String?
    var selectedTopicStatus: TopicStatus?
    /// 지금 주제의 마지막 메시지(없으면 `nil`).
    var lastMessage: Message?
    /// 지금 주제에 쓰는 중인 직원 답이 있다.
    var hasStreamingMessage = false
    /// 활주로가 보여 줄 이륙(있으면).
    var takeoff: Takeoff?

    /// 말풍선 배지에 쓰는 '내 답 필요 N'(답이 필요한 주제 수).
    var attentionCount: Int { Set(pending.map(\.topicID)).count }

    func displayName(_ profile: String?) -> String {
        guard let profile else { return "직원" }
        return names[profile] ?? profile
    }
}

/// 자세 결정에 쓰는 네 신호. 연결이 안 되어 있으면 모두 꺼진다(쉬기).
struct PetSignals: Equatable {
    /// 허락·질문 대기가 있다 → 폰 흔들기.
    var asked = false
    /// 오류(DELAYED) 주제가 있는 프로젝트가 있다 → 오류 자세.
    var failed = false
    /// 직원이 작업 중(BOARDING) → 작업 중 자세.
    var working = false
    /// 내가 보낸 말의 답을 기다린다 → 컴퓨터 자세.
    var awaitingReply = false

    init() {}

    init(_ snapshot: PetSnapshot) {
        guard snapshot.connected else { return }
        asked = !snapshot.pending.isEmpty
        failed = snapshot.projects.contains { $0.status == .delayed }
        working = snapshot.projects.contains { $0.status == .boarding }
        awaitingReply = snapshot.hasStreamingMessage
            || (snapshot.lastMessage?.fromUser == true && snapshot.selectedTopicStatus == .boarding)
    }

    /// 원본 `taskState`에 해당한다(오류면 failed, 작업 중이면 running, 아니면 idle).
    /// 허락 대기(`asked`)와 답 대기(`awaitingReply`)는 원본처럼 이 값보다 먼저 자세를 정한다.
    var taskState: PetWorkState { failed ? .failed : working ? .running : .idle }
}

/// 보낸 직후 손 흔들기 판단: 지금 주제의 마지막 사용자 메시지가 새로 생겼는가(처음 읽어 온 것·주제 바뀜은 제외).
struct PetSendDetector {
    private var topicID: String?
    private var lastUserMessageID: String?

    /// 새로 보냈으면 `true`.
    mutating func update(_ snapshot: PetSnapshot) -> Bool {
        let last = snapshot.lastMessage
        let userID = last?.fromUser == true ? last?.id : nil
        defer {
            topicID = snapshot.selectedTopicID
            if topicID == nil || userID != nil { lastUserMessageID = userID ?? lastUserMessageID }
        }
        guard snapshot.selectedTopicID != nil, snapshot.selectedTopicID == topicID, let userID else { return false }
        return userID != lastUserMessageID
    }
}
