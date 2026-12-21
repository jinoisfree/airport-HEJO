// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: BubbleReveal.swift의 Kind·Notice·Action·알림 고르기 우선순위).
// 변경: 대화 기록·달력·알림 예약·앱 갱신 알림은 가져오지 않았다. 입력을 HejoCore 상태(`PetSnapshot`)로 바꿨다.
// 종류(허락·오류·작성 중·답장·쉬기), 우선순위(질문·허락 > 오류 > 작성 중 > 답장 > 쉬기)와 문구 틀은 원본과 같다.
import Foundation
import HejoCore

enum PetBubbleKind: String, Equatable {
    case approval, failure, writing, reply, idle
}

/// 말풍선 버튼.
enum PetBubbleAction: Equatable {
    case approve(pendingID: String, choice: ApprovalChoice)
    case answer(pendingID: String, qid: String, choice: String)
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
        case .link: return "링크 열기"
        case .openTerminal: return "대화 열기"
        case .dismiss: return "닫기"
        }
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
    /// 눌러 풀 때까지 말풍선을 붙들어 둔다(허락·질문).
    var held: Bool { kind == .approval && workState == nil }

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
    private(set) var notice = PetNotice.idle

    /// 답장·이륙 알림이 새로 생겼으면 `true`(펫이 점프한다).
    @discardableResult
    mutating func update(_ snapshot: PetSnapshot, now: TimeInterval, paused: Bool, terminalOpen: Bool,
                         reading: Bool = false) -> Bool {
        guard snapshot.connected else {
            self = PetNoticeEngine()
            notice = Self.pick(snapshot, current: nil, paused: paused)
            return false
        }
        var fresh = false
        let names = snapshot.names
        // 터미널이 열려 있으면 바로 보고 있으므로 새 알림을 만들지 않는다.
        let candidate = Self.newestReply(snapshot, baseline: &baseline, initialized: initialized)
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
        if let shown = current, shown.expired(at: now) || shown.id.map({ dismissed.contains($0) }) == true {
            current = nil
        }
        notice = Self.pick(snapshot, current: current, paused: paused)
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
        return fresh
    }

    /// 밖에서 온 알림(설정 창의 알림 정책이 '펫 말풍선'으로 보낸 것)을 답장 알림 종류로 12초 동안 보인다.
    /// 새 말풍선 종류를 늘리지 않고, 같은 `id`를 이미 닫았으면 다시 띄우지 않는다. 지금 보이는 것을 바꾼다는 점은 답장 알림과 같다.
    /// 쉬는 중이거나 터미널이 열려 있으면 다음 `update`에서 사라진다(호출자가 미리 거른다).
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

    private static func pick(_ snapshot: PetSnapshot, current: PetNotice?, paused: Bool) -> PetNotice {
        if paused { return PetNotice(kind: .idle, headline: "쉬고 있어요", detail: "메뉴에서 다시 깨울 수 있어요") }
        guard snapshot.connected else { return .idle }
        if let pending = snapshot.pending.first { return approvalNotice(pending, names: snapshot.names) }
        if let project = snapshot.projects.first(where: { $0.status == .delayed }) {
            return PetNotice(kind: .failure, headline: "\(project.name) · 오류", detail: "확인이 필요해요 · 클릭하면 터미널",
                             id: "failure:\(project.id)", workState: .failed, actions: [.openTerminal])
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
                             topicID: item.topicID, profile: item.profile, sender: name, actions: Array(actions.prefix(maximumActions)))
        case .question(let item):
            let question = item.questions.first
            var actions: [PetBubbleAction] = [.openTerminal]
            if item.questions.count == 1, let question, question.multiSelect == false, let choices = question.choices, !choices.isEmpty {
                let buttons = choices.map { PetBubbleAction.answer(pendingID: item.id, qid: question.qid, choice: $0) }
                actions = choices.count <= maximumActions ? buttons : Array(buttons.prefix(maximumActions - 1)) + [.openTerminal]
            }
            return PetNotice(kind: .approval, headline: "\(name) · 답변이 필요해요", detail: question?.question ?? "확인할 요청이 있어요",
                             id: item.id, topicID: item.topicID, profile: item.profile, sender: name, actions: actions)
        }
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
        var actions: [PetBubbleAction] = []
        if let url = firstLink(in: message.text) { actions.append(.link(url)) }
        actions += [.openTerminal, .dismiss]
        let body = message.text.isEmpty ? nil : message.text
        return PetNotice(kind: .reply, headline: name + " · 새 메시지", detail: preview(message.text), id: message.id,
                         topicID: message.topicID, profile: message.profile, sender: name, replyBody: body,
                         until: body == nil ? now + alertStay : nil,
                         actions: Array(actions.prefix(maximumActions)))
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
