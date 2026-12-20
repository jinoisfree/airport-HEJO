// HEJO v1 6단계 신규. 펫의 버튼·클릭 동작에 이름을 붙인 `PetAction`과 controls.md 펫 항목(P1–P4) 대응표.
// 화면(펫 뷰·말풍선·설정 창)은 사용자 조작을 이 값으로 바꿔 `PetActionRunner`에 넘기기만 하고, 하는 일은 러너가 한다.
import Foundation
import HejoCore

/// 펫이 할 수 있는 이름 있는 동작.
enum PetAction: Equatable {
    /// 터미널 창 여닫기를 일으킨 입력.
    enum Trigger: String, Equatable { case click, threeFingerTap }

    // P1 클릭 · 세 손가락 탭
    case toggleTerminal(Trigger)
    /// 말풍선 '대화 열기'(P1과 같은 창을 펼치기만 한다).
    case openTerminal

    // P2 말풍선 허락·항상·거절(질문 선택지 포함). H1과 같은 `POST /pending/{id}/respond`.
    case approve(pendingID: String, choice: ApprovalChoice)
    case answer(pendingID: String, qid: String, choice: String)

    // P3 말풍선 바로 답하기: 그 말풍선의 주제로 보낸다(현재 선택 주제와 무관). `clientMessageID`는 재시도를 위한 멱등 키.
    case reply(topicID: String, text: String, to: [String]?, clientMessageID: String)

    // P4 펫 설정 창
    case setBubbleAlwaysShown(Bool)
    case setBubbleReplyEnabled(Bool)
    case setThreeTapEnabled(Bool)
    case previewMotion
    case previewPointer
    case resetPosition

    // 그 밖의 말풍선 버튼(controls.md에 번호 없음)
    case openLink(URL)
    case dismissBubble
    /// 인증 말풍선의 완료·취소(그림 없는 대기만). 계약 6절 **보안 입력 카드**의 `{action:"done"}`·취소와 같은 길(`SecureInputCenter`).
    case finishSecureInput(id: String)
    case cancelSecureInput(id: String)

    /// 값을 뺀 종류. 대응표(`PetControls`)가 이 종류를 쓴다.
    enum Kind: String, CaseIterable, Equatable {
        case toggleTerminalByClick, toggleTerminalByThreeFingerTap, openTerminal
        case approve, answer
        case reply
        case setBubbleAlwaysShown, setBubbleReplyEnabled, setThreeTapEnabled, previewMotion, previewPointer, resetPosition
        case openLink, dismissBubble
        case finishSecureInput, cancelSecureInput
    }

    var kind: Kind {
        switch self {
        case .toggleTerminal(.click): return .toggleTerminalByClick
        case .toggleTerminal(.threeFingerTap): return .toggleTerminalByThreeFingerTap
        case .openTerminal: return .openTerminal
        case .approve: return .approve
        case .answer: return .answer
        case .reply: return .reply
        case .setBubbleAlwaysShown: return .setBubbleAlwaysShown
        case .setBubbleReplyEnabled: return .setBubbleReplyEnabled
        case .setThreeTapEnabled: return .setThreeTapEnabled
        case .previewMotion: return .previewMotion
        case .previewPointer: return .previewPointer
        case .resetPosition: return .resetPosition
        case .openLink: return .openLink
        case .dismissBubble: return .dismissBubble
        case .finishSecureInput: return .finishSecureInput
        case .cancelSecureInput: return .cancelSecureInput
        }
    }

    /// 네트워크를 거치는 동작(나머지는 그 자리에서 끝난다).
    var isRemote: Bool {
        switch self {
        case .approve, .answer, .reply, .finishSecureInput, .cancelSecureInput: return true
        default: return false
        }
    }

    /// 말풍선 버튼 → 동작.
    init(_ bubble: PetBubbleAction) {
        switch bubble {
        case .approve(let id, let choice): self = .approve(pendingID: id, choice: choice)
        case .answer(let id, let qid, let choice): self = .answer(pendingID: id, qid: qid, choice: choice)
        case .finishSecureInput(let id): self = .finishSecureInput(id: id)
        case .cancelSecureInput(let id): self = .cancelSecureInput(id: id)
        case .link(let url): self = .openLink(url)
        case .openTerminal: self = .openTerminal
        case .dismiss: self = .dismissBubble
        }
    }
}

/// controls.md의 펫 항목 ID → 그 항목이 부르는 동작 종류. 구현 담당의 `ControlInventoryTests`가 이 표와 시험 이름(`P1`·`P2`·`P3`·`P4`)을 맞춘다.
enum PetControls {
    static let actions: [String: [PetAction.Kind]] = [
        "P1": [.toggleTerminalByClick, .toggleTerminalByThreeFingerTap],
        "P2": [.approve, .answer],
        "P3": [.reply],
        "P4": [.setBubbleAlwaysShown, .setBubbleReplyEnabled, .setThreeTapEnabled, .previewMotion, .previewPointer, .resetPosition],
    ]
    /// controls.md에 번호가 없는 말풍선 버튼.
    static let unnumbered: [PetAction.Kind] = [.openTerminal, .openLink, .dismissBubble, .finishSecureInput, .cancelSecureInput]
    static var ids: [String] { actions.keys.sorted() }
}

/// 말풍선 바로 답하기의 멱등 키 관리. 같은 주제·수신자·글을 실패 뒤 다시 보내면 같은 `client_message_id`를 쓴다
/// (첫 요청이 서버에는 닿았을 때 재전송이 중복 메시지를 만들지 않는다). 성공하면 비운다. 메모리에만 있다.
struct PetReplyAttempt {
    private var topicID: String?
    private var recipients: [String]?
    private var text: String?
    private var id: String?
    private let make: () -> String

    init(make: @escaping () -> String = { UUID().uuidString }) { self.make = make }

    mutating func clientMessageID(topicID: String, text: String, recipients: [String]? = nil) -> String {
        if let id, self.topicID == topicID, self.text == text, self.recipients == recipients { return id }
        let fresh = make()
        self.recipients = recipients
        self.topicID = topicID; self.text = text; self.id = fresh
        return fresh
    }

    mutating func succeeded() { topicID = nil; recipients = nil; text = nil; id = nil }
}
