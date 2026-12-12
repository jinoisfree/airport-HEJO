// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 입력창이 구별하는 키. AppKit 키 코드는 뷰 쪽에서 이 값으로 바꾼다(순수 판단을 시험하려고 분리).
enum ComposerKey: Equatable, Sendable {
    case returnKey, escape, up, down, tab, slash, other

    /// `NSEvent.keyCode`(자판 배치와 무관한 물리 키 번호).
    init(keyCode: UInt16) {
        switch keyCode {
        case 36, 76: self = .returnKey
        case 53: self = .escape
        case 126: self = .up
        case 125: self = .down
        case 48: self = .tab
        case 44: self = .slash
        default: self = .other
        }
    }
}

struct ComposerKeyEvent: Equatable, Sendable {
    var key: ComposerKey
    var shift = false
    var option = false
    var command = false
    var control = false
    /// 한글 같은 입력기 조합 중인 글자가 있다(`NSTextView.hasMarkedText()`).
    var hasMarkedText = false
}

/// 키를 해석할 때 필요한 입력창 상태.
struct ComposerKeyContext: Equatable, Sendable {
    var mentionOpen = false
    /// 이 주제에서 직원 답이 진행 중이다.
    var running = false
    var draftIsEmpty = true
    /// 지난 메시지를 불러와 보는 중이다(본문이 그 메시지 그대로다).
    var browsingHistory = false
    /// Esc가 이 입력칸을 담은 카드를 닫는다(질문창, hejo-v1-2). 채팅 입력창은 `false`.
    var escapeCancels = false
}

enum ComposerKeyAction: Equatable, Sendable {
    /// 보내기. 진행 중이면 `.queue`는 대기, `.steer`는 끼워 넣기.
    case send(SendMode)
    case insertNewline
    case acceptMention, mentionPrevious, mentionNext, closeMention
    case stop
    /// 입력칸을 담은 카드를 닫는다(`escapeCancels`일 때의 Esc).
    case cancel
    case historyOlder, historyNewer
    case cycleModel, cycleReasoning, cyclePermission
    /// 입력창이 기본 동작을 하게 둔다(글자 입력·입력기 조합·커서 이동).
    case passThrough
}

/// 입력창 키 규칙(I1·I2·I4·I5·I6·I8). 순수 함수라 AppKit 없이 시험한다.
///
/// - Enter 보내기, Shift+Enter 줄바꿈, ⌘↩ 항상 보내기, ⌥↩ 진행 중에 끼워 넣기.
/// - 입력기 조합 중(`hasMarkedText`)에는 어떤 키도 가로채지 않는다(조합 확정이 Enter를 쓴다).
/// - @ 자동완성이 열려 있으면 ↑↓·Enter·Tab·Esc는 그 목록을 다룬다.
/// - Esc는 진행 중일 때 정지, 빈 입력(또는 불러온 지난 메시지) ↑↓는 히스토리.
/// - ⌘/ 모델, ⌘⇧/ 추론, ⇧Tab 허용 순환.
enum ComposerKeyPolicy {
    static func decide(_ event: ComposerKeyEvent, context: ComposerKeyContext) -> ComposerKeyAction {
        if event.hasMarkedText { return .passThrough }
        let plain = !event.shift && !event.option && !event.command && !event.control
        switch event.key {
        case .returnKey:
            if event.command { return .send(.queue) }
            if event.option { return .send(.steer) }
            if event.shift || event.control { return .insertNewline }
            return context.mentionOpen ? .acceptMention : .send(.queue)
        case .escape:
            if context.mentionOpen { return .closeMention }
            if context.running { return .stop }
            return context.escapeCancels ? .cancel : .passThrough
        case .up:
            guard plain else { return .passThrough }
            if context.mentionOpen { return .mentionPrevious }
            return context.draftIsEmpty || context.browsingHistory ? .historyOlder : .passThrough
        case .down:
            guard plain else { return .passThrough }
            if context.mentionOpen { return .mentionNext }
            return context.browsingHistory ? .historyNewer : .passThrough
        case .tab:
            if event.shift && !event.command && !event.option && !event.control { return .cyclePermission }
            if plain && context.mentionOpen { return .acceptMention }
            return .passThrough
        case .slash:
            guard event.command, !event.option, !event.control else { return .passThrough }
            return event.shift ? .cycleReasoning : .cycleModel
        case .other:
            return .passThrough
        }
    }
}
