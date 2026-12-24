// HEJO v1 신규(원본의 작업 상태·입력 중 판단을 HejoCore 상태로 바꾼 부분). 원본 대응: PetView의 hasAsked·isTyping·sendFailed·taskState.
import Foundation
import HejoCore

/// 말풍선·자세에 붙이는 최신 활동 이름 한 줄(`message.activity`의 `label`). 순수 값이라 AppKit 없이 시험한다.
struct ActivityLine: Equatable {
    static let maximumLength = 24
    var kind: ActivityKind
    var text: String

    init(kind: ActivityKind, text: String) { self.kind = kind; self.text = text }

    /// 직원 답의 활동 목록(시작 시각 순)에서 가장 최근에 시작한 진행 중 활동. 없으면 `nil`.
    /// 이름은 공백을 정리하고 `maximumLength`자를 넘으면 `…`로 줄인다. `args`·`context`는 쓰지 않는다.
    static func latest(in activities: [Activity]) -> ActivityLine? {
        guard let running = activities.last(where: { $0.state == .running }) else { return nil }
        let source = running.label.isEmpty ? running.name : running.label
        let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return ActivityLine(kind: running.kind, text: text.count > maximumLength ? String(text.prefix(maximumLength - 1)) + "…" : text)
    }
}

/// 말풍선에 보이는 헤드 통화의 사본(`VoiceCalling`에서 뽑는다). 통화 중일 때만 있다.
struct PetCallStatus: Equatable {
    var phase: VoicePhase
    /// 통화 중인 음성 주제.
    var topicID: String?
    /// 연결된 시각. 연결 전에는 `nil`.
    var startedAt: Date?
    var muted = false
    var deepNext = false
    var caption: VoiceCaption?
}

extension PetCallStatus {
    /// 통화 중이 아니면 `nil`. 관찰 추적 안에서 부르면 읽은 값이 바뀔 때 알림을 받는다.
    @MainActor init?(_ calling: any VoiceCalling) {
        let phase = calling.phase
        guard phase.isInCall else { return nil }
        self.init(phase: phase, topicID: calling.topicID, startedAt: calling.startedAt, muted: calling.muted,
                  deepNext: calling.deepNext, caption: calling.caption)
    }
}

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
        /// 고객 카드가 붙은 메시지(조용한 답 판정에서 빠진다).
        var hasCard = false
        /// 백그라운드 작업 뒤에 온 답. 통화가 소리로 읽지 않는다.
        var followUp = false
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
    /// 지금 주제의 가장 최근 내 글 id(없으면 `nil`). 끼어든 글은 답보다 위에 있어 마지막 메시지가 아니다.
    var lastUserMessageID: String?
    /// 그 글의 순번. 새로 보낸 글과 위쪽에서 이어 받은 옛 글을 가른다.
    var lastUserMessageSeq: Int?
    /// 새 주제를 만들며 보낸 첫 글 id. 첫 페이지에 이미 들어 있어도 방금 보낸 글이다.
    var startedMessageID: String?
    /// 지금 주제의 첫 페이지를 읽었다. 아직 읽는 중인 빈 목록과 정말 빈 주제를 가른다.
    var messagesLoaded = false
    /// 지금 주제에 쓰는 중인 직원 답이 있다.
    var hasStreamingMessage = false
    /// 알림용 이륙(있으면). 활주로가 장면을 만들지 않은 이륙도 여기에 온다.
    var takeoff: Takeoff?
    /// 지금 주제에서 쓰는 중인 직원 답의 최신 활동(도구·스킬·생각). 진행 중(`running`)인 것만 담는다.
    var activity: ActivityLine?

    /// 고객 카드 대기 주제 id(`PendingBoard.cardTopics` 순서). 자세·말풍선에는 쓰지 않고 숫자 배지에만 센다.
    var cardTopicIDs: [String] = []

    /// 헤드 주제의 대기 중인 보안 입력 요청(`SecureInputCenter.items` 순서). 종류·목적·출처·만료·그림 유무만 있고 값·그림은 없다.
    var secureInputs: [SecureInputRequest] = []
    /// 서버 응답을 기다리는 보안 입력 요청 id(이 동안 말풍선 버튼을 끈다).
    var secureInputSending: Set<String> = []
    /// 보안 입력 목록을 읽는 헤드 주제(말풍선 '대화 열기'가 여는 주제).
    var secureInputTopicID: String?

    /// 헤드와 통화 중이면 그 상태(`PetController.voiceCalling`에서 채운다). 말풍선에만 쓰고 자세는 바꾸지 않는다.
    var call: PetCallStatus?

    /// 말풍선 배지에 쓰는 '내 답 필요 N'(대기 항목의 답할 주제·카드 대기·인증 대기를 합친 서로 다른 주제 수).
    var attentionCount: Int {
        let secure = secureInputs.isEmpty ? [] : [secureInputTopicID ?? "secure-input"]
        return Set(pending.map(\.answerTopicID) + cardTopicIDs + secure).count
    }

    func displayName(_ profile: String?) -> String {
        guard let profile else { return "직원" }
        return names[profile] ?? profile
    }
}

/// 자세 결정에 쓰는 네 신호. 연결이 안 되어 있으면 모두 꺼진다(쉬기).
struct PetSignals: Equatable {
    /// 허락·질문·인증 대기가 있다 → 폰 흔들기.
    var asked = false
    /// 오류(DELAYED) 주제가 있는 프로젝트가 있다 → 오류 자세.
    var failed = false
    /// 직원이 작업 중(BOARDING) → 작업 중 자세.
    var working = false
    /// 내가 보낸 말의 답을 기다린다 → 컴퓨터 자세.
    var awaitingReply = false
    /// 작업 중·답 대기일 때 붙이는 최신 활동 이름(말풍선 '작성 중'에 덧붙는다). 작업 중이 아니면 `nil`.
    var activityName: String?

    init() {}

    init(_ snapshot: PetSnapshot) {
        guard snapshot.connected else { return }
        asked = !snapshot.pending.isEmpty || !snapshot.secureInputs.isEmpty
        failed = snapshot.projects.contains { $0.status == .delayed }
        working = snapshot.projects.contains { $0.status == .boarding }
        awaitingReply = snapshot.hasStreamingMessage
            || (snapshot.lastMessage?.fromUser == true && snapshot.selectedTopicStatus == .boarding)
        if working || awaitingReply { activityName = snapshot.activity?.text }
    }

    /// 원본 `taskState`에 해당한다(오류면 failed, 작업 중이면 running, 아니면 idle).
    /// 허락 대기(`asked`)와 답 대기(`awaitingReply`)는 원본처럼 이 값보다 먼저 자세를 정한다.
    var taskState: PetWorkState { failed ? .failed : working ? .running : .idle }
}

/// 보낸 직후 손 흔들기 판단: 지금 주제에 내 글이 새로 생겼는가(처음 읽어 온 것·주제 바뀜은 제외).
/// 서버는 새 글에 늘 가장 큰 순번을 주므로, 이미 본 순번보다 큰 내 글만 새로 보낸 글이다(위쪽 옛 글 이어 받기는 더 작다).
struct PetSendDetector {
    private var topicID: String?
    private var lastUserMessageID: String?
    /// 이 주제에서 이미 본 순번. 첫 페이지를 읽기 전에는 `nil`.
    private var seenSeq: Int?
    /// 이미 흔든 새 주제의 첫 글. 그 주제를 다시 열어도 되풀이하지 않는다.
    private var greetedMessageID: String?

    /// 새로 보냈으면 `true`.
    mutating func update(_ snapshot: PetSnapshot) -> Bool {
        if snapshot.selectedTopicID != topicID {
            topicID = snapshot.selectedTopicID
            lastUserMessageID = nil
            seenSeq = nil
        }
        // 목록이 잠깐 비면(다시 읽는 중) 본 것을 그대로 둔다.
        guard topicID != nil, snapshot.messagesLoaded else { return false }
        guard let seen = seenSeq else {
            // 첫 페이지에 내 글이 없으면 마지막 메시지까지를 본 것으로 친다. 빈 주제는 0이라 첫 글에 흔든다.
            seenSeq = snapshot.lastUserMessageSeq ?? snapshot.lastMessage?.seq ?? 0
            lastUserMessageID = snapshot.lastUserMessageID
            guard let started = snapshot.startedMessageID, started == lastUserMessageID, started != greetedMessageID else { return false }
            greetedMessageID = started
            return true
        }
        guard let id = snapshot.lastUserMessageID, let seq = snapshot.lastUserMessageSeq,
              id != lastUserMessageID, seq > seen else { return false }
        lastUserMessageID = id
        seenSeq = seq
        return true
    }
}
