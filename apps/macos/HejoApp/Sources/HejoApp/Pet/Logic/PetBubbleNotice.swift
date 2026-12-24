// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: BubbleReveal.swift의 Kind·Notice·Action·알림 고르기 우선순위).
// 변경: 대화 기록·달력·알림 예약·앱 갱신 알림은 가져오지 않았다. 입력을 HejoCore 상태(`PetSnapshot`)로 바꿨다.
// 종류(허락·오류·작성 중·답장·쉬기), 우선순위(질문·허락 > 오류 > 작성 중 > 답장 > 쉬기)와 문구 틀은 원본과 같다.
// 통합 인증(갈래 PET): 헤드의 보안 입력 요청(`SecureInputCenter.items`의 첫 대기 항목)을 허락 종류 말풍선으로 붙들어 보인다.
// 우선순위는 쉬기 > 연결 끊김 > 허락·질문 > 인증 > 오류 > 답 대기(작성 중) > 답장·인증 결과 > 도는 작업 > 쉬기다.
// 허락·질문이 인증보다 앞서지만 인증은 버려지지 않는다: 숫자 배지('내 답 필요 N')에 헤드 주제로 세고, 허락을 풀면 바로 보인다.
// 말풍선에는 인증 종류·목적·사이트·남은 시간만 싣고 값·그림·선택은 싣지 않는다.
// 헤드 통화(음성대화 갈래 PET): 통화 중에는 쉬기 > 연결 끊김 > 허락·질문 > 인증 > 오류 > 답장·이륙·인증 결과(정해진 시간만) > 통화 순이다.
// 통화 말풍선이 작성 중·도는 작업·쉬기 자리를 대신한다. 통화보다 앞선 말풍선에는 아래에 통화 줄(시간·음소거·끊기)이 붙고, 풀리면 통화로 돌아온다.
// 통화 중인 음성 주제의 답장은 알림으로 만들지 않는다(음성 주제의 이륙·완료 알림은 `VoiceCalling.quiets`가 앞에서 거른다).
import Foundation
import HejoCore

enum PetBubbleKind: String, Equatable {
    case approval, failure, writing, reply, idle, call
}

/// 말풍선 버튼.
enum PetBubbleAction: Equatable {
    case approve(pendingID: String, choice: ApprovalChoice)
    case answer(pendingID: String, qid: String, choice: String)
    /// 그림 없는 인증 대기를 끝낸다(인증 성공을 뜻하지 않는다).
    case finishSecureInput(id: String)
    /// 그림 없는 인증 대기를 취소한다.
    case cancelSecureInput(id: String)
    case link(URL)
    case openTerminal
    case dismiss

    var title: String {
        switch self {
        case .approve(_, let choice):
            switch choice {
            case .allowOnce: return "허락"
            case .allowAlwaysTopic: return "항상 허락"
            case .deny: return "거절"
            }
        case .answer(_, _, let choice): return choice
        case .finishSecureInput: return "완료"
        case .cancelSecureInput: return "취소"
        case .link: return "링크 열기"
        case .openTerminal: return "대화 열기"
        case .dismiss: return "닫기"
        }
    }
}

/// 통화 말풍선과 통화 줄의 버튼. 하는 일은 `VoiceCalling`에 있다(`PetController.performCall`).
enum PetCallButton: Hashable {
    case stopSpeaking, cancelTurn, mute, unmute, open, hangUp

    var title: String {
        switch self {
        case .stopSpeaking: return "멈추기"
        case .cancelTurn: return "취소"
        case .mute: return "음소거"
        case .unmute: return "음소거 해제"
        case .open: return "열기"
        case .hangUp: return "끊기"
        }
    }

    /// 접근성 이름과 도움말(짧은 제목만으로는 무엇을 하는지 모호한 버튼).
    var label: String {
        switch self {
        case .stopSpeaking: return "읽기 멈추기"
        case .cancelTurn: return "답 취소"
        case .mute, .unmute: return title
        case .open: return "대화 열기"
        case .hangUp: return "통화 끊기"
        }
    }
}

/// 말풍선에 그리는 통화 한 줄. 문구·색·움직임·시간을 상태에서 정한다.
struct PetCallLine: Equatable {
    enum Tone { case listening, resting, deep, speaking, asking }
    enum Motion { case wave, pulse, still }

    static let inCall = "헤드와 통화 중"

    var status: String
    var detail: String
    /// 내용 줄이 지금 말하는 자막이다(긴 자막은 앞을 줄여 최근 말을 보인다).
    var live = false
    var tone: Tone
    var motion: Motion
    /// 통화 시간. 연결 전에는 `nil`.
    var clock: String?
    /// 통화 말풍선의 버튼.
    var buttons: [PetCallButton]
    /// 다른 말풍선 아래 통화 줄의 버튼.
    var stripButtons: [PetCallButton]

    init(_ call: PetCallStatus, date: Date) {
        let mute: PetCallButton = call.muted ? .unmute : .mute
        stripButtons = [mute, .hangUp]
        buttons = [mute, .open, .hangUp]
        clock = call.startedAt.map { Self.clock(date.timeIntervalSince($0)) }
        func caption(_ role: VoiceCaption.Role) -> String? {
            guard let caption = call.caption, caption.role == role else { return nil }
            let text = caption.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.isEmpty ? nil : text
        }
        switch call.phase {
        case .connecting:
            status = "연결하는 중"; detail = "마이크와 음성 엔진을 준비하고 있어요"; tone = .listening; motion = .pulse
        case .thinking(let deep):
            status = deep ? "고급 모델로 생각하는 중" : "답을 준비하는 중"
            detail = caption(.assistant) ?? "헤드가 요청을 처리하고 있어요"
            tone = deep ? .deep : .resting; motion = .pulse
            if deep { buttons.insert(.cancelTurn, at: 0) }
        case .speaking:
            let words = caption(.assistant)
            status = "말하는 중"; detail = words ?? Self.inCall; live = words != nil; tone = .speaking; motion = .wave
            buttons.insert(.stopSpeaking, at: 0)
        case .asking:
            status = "화면에서 확인해 주세요"; detail = "헤드가 허락이나 답을 기다리고 있어요"; tone = .asking; motion = .still
        case .listening, .idle, .needsSetup, .failed:
            // 통화 중이 아닌 상태는 `PetCallStatus`가 거르므로 여기에는 듣는 중만 온다.
            if call.muted {
                status = "음소거됨"; detail = "마이크가 꺼져 있어 헤드가 듣지 못해요"; tone = .resting; motion = .still
            } else {
                let words = call.deepNext ? nil : caption(.user)
                status = "듣는 중"; live = words != nil; tone = .listening; motion = .wave
                detail = words ?? (call.deepNext ? "다음 요청은 고급 모델로 답해요" : Self.inCall)
            }
        }
    }

    /// `분:초`. 한 시간이 넘으면 `시:분:초`.
    static func clock(_ elapsed: TimeInterval) -> String {
        let seconds = Int(max(0, elapsed))
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%02d:%02d", minutes, rest)
    }
}

struct PetNotice: Equatable {
    var kind: PetBubbleKind
    var headline: String
    var detail: String
    var id: String?
    var topicID: String?
    /// 답장 알림의 보낸 직원(말풍선 답하기가 받는 사람).
    var profile: String?
    var sender = ""
    var replyBody: String?
    /// 진행 중에는 단조 시계의 만료 시각, 읽는 동안에는 남은 초만 보관한다. 최초 선택 전에는 둘 다 없다.
    var until: TimeInterval?
    var remaining: TimeInterval?
    var workState: PetWorkState?
    var actions: [PetBubbleAction] = []
    /// 버튼을 누를 수 있는지(인증 요청을 보내는 동안은 끈다).
    var actionsEnabled = true
    /// 통화 중이면 그 표시. 통화 말풍선(`.call`)은 이것으로 그리고, 다른 종류에는 아래에 통화 줄로 붙는다.
    var call: PetCallLine?
    /// 눌러 풀 때까지 말풍선을 붙들어 둔다(허락·질문·인증). 통화 중에는 끊을 때까지 붙들어 둔다.
    var held: Bool { kind == .approval && workState == nil || call != nil }

    fileprivate func expired(at now: TimeInterval) -> Bool {
        guard let until else { return false }
        return now >= until
    }

    static let idle = PetNotice(kind: .idle, headline: "", detail: "")
}

/// 알림 하나를 고른다. 시간은 호출자가 넘긴다(시계 주입).
struct PetNoticeEngine {
    static let alertStay: TimeInterval = 12
    private static let replyStay: TimeInterval = 8
    static let maximumActions = 3

    private var initialized = false
    private var baseline: (topicID: String, messageID: String)?
    private var seenTakeoff: Int?
    private var current: PetNotice?
    private var dismissed: Set<String> = []
    /// 말풍선에서 누른 인증 동작의 마지막 결과 안내(값 없음). 그 요청이 남아 있으면 12초 동안 내용 줄에 보인다.
    private var secureResult: SecureResult?
    private var secureResultCount = 0
    private(set) var notice = PetNotice.idle

    struct SecureResult: Equatable {
        var id: String
        var text: String
        var until: TimeInterval
    }

    /// 답장·이륙 알림이 새로 생겼으면 `true`(펫이 점프한다).
    /// - Parameters:
    ///   - terminalOpen: 사용자가 창을 보고 있다(`PetTerminalFlow.isSeen`). 가려졌거나 최소화된 창은 거짓이다.
    ///   - date: 인증 요청의 남은 시간·만료를 재는 벽시계(시험에서 바꾼다). `now`는 알림 유지 시간용 단조 시계다.
    @discardableResult
    mutating func update(_ snapshot: PetSnapshot, now: TimeInterval, paused: Bool, terminalOpen: Bool,
                         reading: Bool = false, date: Date = Date()) -> Bool {
        guard snapshot.connected else {
            self = PetNoticeEngine()
            notice = Self.pick(snapshot, current: nil, paused: paused, date: date, result: nil)
            return false
        }
        var fresh = false
        let names = snapshot.names
        // 사용자가 창을 보고 있으면 거기서 바로 보므로 새 알림을 만들지 않는다.
        // 통화 중인 음성 주제의 답은 소리로 듣는다(후속 답은 읽지 않으므로 알린다). 기준선은 그대로 옮겨 끊은 뒤에도 다시 알리지 않는다.
        let voiceTopic = snapshot.call?.topicID
        let candidate = Self.newestReply(snapshot, baseline: &baseline, initialized: initialized)
            .flatMap { $0.topicID == voiceTopic && !$0.followUp ? nil : $0 }
        let takeoffIsNew = initialized && snapshot.takeoff != nil && snapshot.takeoff?.id != seenTakeoff
        initialized = true
        seenTakeoff = snapshot.takeoff?.id ?? seenTakeoff
        if !terminalOpen && !paused {
            if let message = candidate {
                current = Self.replyNotice(message, names: names, now: now)
                fresh = true
            } else if takeoffIsNew, let takeoff = snapshot.takeoff {
                current = PetNotice(kind: .reply, headline: "\(takeoff.flightCode) · 이륙", detail: "작업이 끝났어요",
                                    id: "takeoff:\(takeoff.id)", until: now + Self.alertStay, actions: [.openTerminal, .dismiss])
                fresh = true
            }
        }
        if terminalOpen || paused { current = nil }
        let unheard = snapshot.lastMessage.flatMap { $0.followUp ? $0.id : nil }
        if let voiceTopic, current?.topicID == voiceTopic, current?.id != unheard { current = nil }
        if let shown = current, shown.expired(at: now) || shown.id.map({ dismissed.contains($0) }) == true {
            current = nil
        }
        if let result = secureResult, result.until <= now { secureResult = nil }
        notice = Self.pick(snapshot, current: current, paused: paused, date: date, result: secureResult)
        if var reply = current, reply.replyBody != nil {
            let selected = notice.replyBody != nil
            if selected && reading {
                if reply.remaining == nil {
                    reply.remaining = reply.until.map { $0 - now } ?? Self.replyStay
                    reply.until = nil
                }
            } else if reply.until == nil && (selected || reply.remaining != nil) {
                // 가림은 읽기 정지를 해제하되, 한 번도 보이지 않은 답변은 시작하지 않는다.
                reply.until = now + (reply.remaining ?? Self.replyStay)
                reply.remaining = nil
            }
            current = reply
            if selected { notice = reply }
        }
        if !paused { notice.call = snapshot.call.map { PetCallLine($0, date: date) } }
        return fresh
    }

    /// 말풍선의 인증 완료·취소 결과(`SecureInputCenter`의 안내 문구, 값 없음)를 12초 동안 알린다.
    /// 요청이 남아 있으면 인증 말풍선의 내용 줄에, 닫혔으면 답장 알림 종류로 보인다(눌렀는데 아무 안내도 없는 경우를 두지 않는다).
    /// 화면 반영은 다음 `update`에서 한다.
    mutating func noteSecureInputResult(id: String, text: String, now: TimeInterval) {
        secureResultCount += 1
        secureResult = SecureResult(id: id, text: text, until: now + Self.alertStay)
        current = PetNotice(kind: .reply, headline: Self.secureInputResultHeadline, detail: text,
                            id: "secure-input-result:\(id):\(secureResultCount)", until: now + Self.alertStay, actions: [.dismiss])
    }

    /// 밖에서 온 알림(설정 창의 알림 정책이 '펫 말풍선'으로 보낸 것)을 답장 알림 종류로 12초 동안 보인다.
    /// 새 말풍선 종류를 늘리지 않고, 같은 `id`를 이미 닫았으면 다시 띄우지 않는다. 지금 보이는 것을 바꾼다는 점은 답장 알림과 같다.
    /// 쉬는 중이거나 사용자가 창을 보고 있으면 다음 `update`에서 사라진다(호출자가 미리 거른다).
    @discardableResult
    mutating func post(id: String, headline: String, detail: String, now: TimeInterval) -> Bool {
        if let reply = current, reply.replyBody != nil, let messageID = reply.id,
           id == "completed:" + messageID, !reply.expired(at: now) { return false }
        let key = "notice:" + id
        guard !dismissed.contains(key) else { return false }
        current = PetNotice(kind: .reply, headline: headline, detail: Self.preview(detail), id: key,
                            until: now + Self.alertStay, actions: [.openTerminal, .dismiss])
        return true
    }

    /// 말풍선의 '닫기'. 같은 알림은 다시 띄우지 않는다.
    mutating func dismiss() {
        if let id = current?.id { dismissed.insert(id) }
        current = nil
        notice = .idle
    }

    private static func pick(_ snapshot: PetSnapshot, current: PetNotice?, paused: Bool, date: Date,
                             result: SecureResult?) -> PetNotice {
        if paused { return PetNotice(kind: .idle, headline: "쉬고 있어요", detail: "메뉴에서 다시 깨울 수 있어요") }
        guard snapshot.connected else { return .idle }
        if let pending = snapshot.pending.first { return approvalNotice(pending, names: snapshot.names) }
        // 인증은 허락·질문 바로 다음이다(만료 시각이 있고 헤드가 기다리는 중이라 오류·작성 중보다 앞선다).
        if let secure = secureInputNotice(snapshot, date: date, result: result) { return secure }
        if let project = snapshot.projects.first(where: { $0.status == .delayed }) {
            return PetNotice(kind: .failure, headline: "\(project.name) · 오류", detail: "확인이 필요해요 · 클릭하면 터미널",
                             id: "failure:\(project.id)", workState: .failed, actions: [.openTerminal])
        }
        // 통화 중: 새 알림은 정해진 시간만 먼저 보이고 통화로 돌아온다.
        if let call = snapshot.call {
            if let current { return current }
            let line = PetCallLine(call, date: date)
            return PetNotice(kind: .call, headline: line.status, detail: line.detail, id: "call", actions: [.openTerminal])
        }
        let writers = Array(NSOrderedSet(array: snapshot.projects.flatMap(\.boardingMembers))).compactMap { $0 as? String }
        let signals = PetSignals(snapshot)
        var writingDetail = writers.isEmpty ? "작성 중…" : writers.joined(separator: ", ") + " 작성 중…"
        // 최신 활동 이름(도구·스킬·생각)이 있으면 '작성 중' 줄 끝에 붙인다(새 말풍선 종류는 만들지 않는다).
        if let activity = signals.activityName { writingDetail += " · " + activity }
        // 내가 보낸 말의 답을 기다리는 중(원본의 '입력 중')은 답장 알림보다 앞선다.
        if signals.awaitingReply {
            return PetNotice(kind: .writing, headline: "답변을 생각하고 있어요", detail: writingDetail, id: "writing")
        }
        if let current { return current }
        // 그냥 도는 작업(원본의 실행 중 작업)은 답장 알림보다 뒤다.
        if let project = snapshot.projects.first(where: { $0.status == .boarding }) {
            return PetNotice(kind: .writing, headline: "\(project.name) · 작업 중", detail: writingDetail,
                             id: "running:\(project.id)", workState: .running)
        }
        return .idle
    }

    private static func approvalNotice(_ pending: Pending, names: [String: String]) -> PetNotice {
        let name = names[pending.profile] ?? pending.profile
        switch pending {
        case .approval(let item):
            let first = item.command.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let detail = first.isEmpty ? (item.description.isEmpty ? "확인할 요청이 있어요" : item.description) : first
            let actions: [PetBubbleAction] = item.availableChoices.map { .approve(pendingID: item.id, choice: $0) }
            let title = item.restrictedVaultNotice == nil ? "허락이 필요해요" : "금고 요청"
            return PetNotice(kind: .approval, headline: "\(name) · \(title)", detail: item.restrictedVaultNotice ?? detail, id: item.id,
                             topicID: pending.answerTopicID, profile: item.profile, sender: name, actions: Array(actions.prefix(maximumActions)))
        case .question(let item):
            let question = item.questions.first
            var actions: [PetBubbleAction] = [.openTerminal]
            if item.questions.count == 1, let question, question.multiSelect == false, let choices = question.choices, !choices.isEmpty {
                let buttons = choices.map { PetBubbleAction.answer(pendingID: item.id, qid: question.qid, choice: $0) }
                actions = choices.count <= maximumActions ? buttons : Array(buttons.prefix(maximumActions - 1)) + [.openTerminal]
            }
            return PetNotice(kind: .approval, headline: "\(name) · 답변이 필요해요", detail: question?.question ?? "확인할 요청이 있어요",
                             id: item.id, topicID: pending.answerTopicID, profile: item.profile, sender: name, actions: actions)
        }
    }

    // MARK: 인증(보안 입력) 알림

    static let secureInputResultHeadline = "인증 · 결과"
    static let secureInputSendingDetail = "보내는 중이에요 · 결과를 기다려 주세요"

    /// 인증 종류를 짧은 말로(말풍선 제목 앞부분).
    static func secureInputKind(_ mode: SecureInputMode) -> String {
        switch mode {
        case .text: return "인증번호 입력"
        case .keypad: return "숫자판 입력"
        case .screen: return "인증 화면 열기"
        case .picture: return "그림 숫자판 입력"
        case .wait: return "인증 대기"
        }
    }

    /// 말풍선에 쓰는 사이트(출처의 호스트[:포트]). 읽지 못하면 출처 그대로.
    static func secureInputSite(_ origin: String) -> String {
        guard let url = URL(string: origin), let host = url.host, !host.isEmpty else { return origin }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// 말풍선에서 바로 끝낼 수 있는 인증인지(그림 없는 대기만). 나머지는 채팅창 카드에서만 응답한다.
    static func finishesInBubble(_ item: SecureInputRequest) -> Bool { item.mode == .wait && !item.image }

    /// 헤드 주제의 첫 대기 인증 요청(만료된 것은 뺀다)으로 붙드는 말풍선을 만든다. 값·그림·선택은 싣지 않는다.
    /// 그림 없는 대기는 [완료, 취소], 그 밖(글자·숫자판·그림 숫자판·그림 있는 대기)은 헤드 채팅창을 여는 [대화 열기]만 둔다.
    /// 보내는 중이면 버튼을 끈다.
    private static func secureInputNotice(_ snapshot: PetSnapshot, date: Date, result: SecureResult?) -> PetNotice? {
        guard let item = snapshot.secureInputs.first(where: { !SecureInputCenter.isExpired($0, now: date) }) else { return nil }
        let sending = snapshot.secureInputSending.contains(item.id)
        let site = secureInputSite(item.origin)
        var detail = site.isEmpty ? item.label : item.label + " · " + site
        if sending {
            detail = secureInputSendingDetail
        } else if let result, result.id == item.id {
            detail = result.text
        }
        let actions: [PetBubbleAction] = finishesInBubble(item)
            ? [.finishSecureInput(id: item.id), .cancelSecureInput(id: item.id)]
            : [.openTerminal]
        let headline = secureInputKind(item.mode) + " · "
            + SecureInputCenter.remainingText(expires: item.expires, now: date)
        return PetNotice(kind: .approval, headline: headline, detail: detail, id: "secure-input:\(item.id)",
                         topicID: snapshot.secureInputTopicID, actions: actions, actionsEnabled: !sending)
    }

    /// 마지막 직원 답이 기준선과 다르면 새 답. 주제가 바뀌면 기준선만 다시 잡는다. 쓰는 중인 답은 완료될 때까지 기다린다.
    private static func newestReply(_ snapshot: PetSnapshot, baseline: inout (topicID: String, messageID: String)?, initialized: Bool) -> PetSnapshot.Message? {
        guard let last = snapshot.lastMessage, last.state != .streaming else { return nil }
        defer { baseline = (last.topicID, last.id) }
        guard !last.fromUser, last.state == .completed, initialized,
              !SilentReply.isSilent(authorKind: .agent, text: last.text, hasCard: last.hasCard), let known = baseline,
              known.topicID == last.topicID, known.messageID != last.id else { return nil }
        return last
    }

    private static func replyNotice(_ message: PetSnapshot.Message, names: [String: String], now: TimeInterval) -> PetNotice {
        let name = message.profile.flatMap { names[$0] } ?? message.profile ?? "직원"
        let text = replyText(message.text)
        var actions: [PetBubbleAction] = []
        if let url = firstLink(in: text) { actions.append(.link(url)) }
        actions += [.openTerminal, .dismiss]
        let body = text.isEmpty ? nil : text
        return PetNotice(kind: .reply, headline: name + " · 새 메시지", detail: preview(text), id: message.id,
                         topicID: message.topicID, profile: message.profile, sender: name, replyBody: body,
                         until: body == nil ? now + alertStay : nil,
                         actions: Array(actions.prefix(maximumActions)))
    }

    /// 답에 결과물이 있으면 펜스 원문을 뺀 글, 글이 없으면 결과물 제목. 결과물이 없으면 그대로다.
    static func replyText(_ text: String) -> String {
        let titles = ArtifactFence.segments(text).compactMap { segment -> String? in
            if case .artifact(let block) = segment { block.title } else { nil }
        }
        guard let first = titles.first else { return text }
        let plain = ArtifactFence.plainText(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard plain.isEmpty else { return plain }
        return "새 결과물: \(first)" + (titles.count > 1 ? " 외 \(titles.count - 1)개" : "")
    }

    /// 첫 줄만, 목록 기호·제목 기호를 떼고.
    static func preview(_ text: String) -> String {
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            while let first = line.first, "#•>".contains(first) { line.removeFirst(); line = line.trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = String(line.dropFirst(2)) }
            if let value = try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { line = String(value.characters) }
            if !line.isEmpty { return line }
        }
        return ""
    }

    /// http·https 링크만 연다(file·mailto 등은 제외).
    static func firstLink(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }
}
