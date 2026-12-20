// HEJO v1 6단계 신규. `PetAction`을 실제로 하는 곳. 화면 부품(펫 뷰·말풍선·설정 창·세 손가락 탭)은 동작 이름만 넘기고,
// 설정 저장·터미널 여닫기·요청 보내기는 여기서 일어난다. AppKit 창 없이 시험할 수 있게 부수 효과는 `Effects`로 주입한다.
import Foundation

@MainActor
final class PetActionRunner {
    /// 화면 쪽 부수 효과(창을 열고 닫고 다시 그리는 일). 시험에서는 기록하는 모의로 바꾼다.
    struct Effects {
        var toggleTerminal: () -> Void = {}
        var openTerminal: () -> Void = {}
        /// 저장된 설정을 화면에 맞춘다(P4 체크 즉시 반영).
        var applySettings: () -> Void = {}
        var previewMotion: () -> Void = {}
        var previewPointer: () -> Void = {}
        /// 펫을 기본 자리로 옮긴다.
        var movePetToDefault: () -> Void = {}
        var dismissBubble: () -> Void = {}
        var openLink: (URL) -> Void = { _ in }
        /// 요청이 끝난 뒤 말풍선·자세를 새로 읽는다.
        var refresh: () -> Void = {}
        /// 세 손가락 탭을 받아도 되는 때(펫이 보이고 쉬는 중이 아닐 때).
        var gestureAllowed: () -> Bool = { true }
    }

    private let actions: PetActions
    private let settings: PetSettings
    private let threeTap: ThreeTapController?
    var effects: Effects
    private var replyAttempt: PetReplyAttempt

    init(actions: PetActions, settings: PetSettings, threeTap: ThreeTapController? = nil, effects: Effects = Effects(),
         makeClientMessageID: @escaping () -> String = { UUID().uuidString }) {
        self.actions = actions; self.settings = settings; self.threeTap = threeTap; self.effects = effects
        replyAttempt = PetReplyAttempt(make: makeClientMessageID)
    }

    /// 세 손가락 탭을 `toggleTerminal(.threeFingerTap)`에 잇는다.
    func bindThreeTap() {
        threeTap?.onTap = { [weak self] in self?.dispatch(.toggleTerminal(.threeFingerTap)) }
    }

    /// 말풍선 입력줄이 넘긴 글에 멱등 키를 붙인다. 같은 주제·수신자·글의 재시도는 같은 키다.
    func replyAction(topicID: String, text: String, to recipients: [String]?) -> PetAction {
        .reply(topicID: topicID, text: text, to: recipients,
               clientMessageID: replyAttempt.clientMessageID(topicID: topicID, text: text, recipients: recipients))
    }

    /// 화면에서 부르는 길: 그 자리에서 끝나는 동작은 바로, 요청은 작업으로 돌린다.
    func dispatch(_ action: PetAction) {
        if action.isRemote { Task { @MainActor in _ = await perform(action) } } else { _ = performLocal(action) }
    }

    /// 요청까지 마치고 성공 여부를 돌려준다(그 자리 동작은 하면 `true`, 아무 일도 안 했으면 `false`).
    @discardableResult
    func perform(_ action: PetAction) async -> Bool {
        switch action {
        case .approve(let id, let choice):
            let done = await actions.respond(pendingID: id, choice: choice)
            effects.refresh()
            return done
        case .answer(let id, let qid, let choice):
            let done = await actions.answer(pendingID: id, qid: qid, choice: choice)
            effects.refresh()
            return done
        case .reply(let topicID, let text, let recipients, let clientMessageID):
            let done = await actions.sendReply(topicID: topicID, text: text, to: recipients, clientMessageID: clientMessageID)
            if done { replyAttempt.succeeded() }
            return done
        default:
            return performLocal(action)
        }
    }

    /// 그 자리에서 끝나는 동작. 요청 동작이면 `false`.
    @discardableResult
    func performLocal(_ action: PetAction) -> Bool {
        switch action {
        case .toggleTerminal(let trigger):
            if trigger == .threeFingerTap, !settings.threeTapEnabled || !effects.gestureAllowed() { return false }
            effects.toggleTerminal()
        case .openTerminal:
            effects.openTerminal()
        case .setBubbleAlwaysShown(let on):
            settings.bubbleAlwaysShown = on; effects.applySettings()
        case .setBubbleReplyEnabled(let on):
            settings.bubbleReplyEnabled = on; effects.applySettings()
        case .setThreeTapEnabled(let on):
            // 이 Mac에서 쓸 수 없으면 저장값을 바꾸지 않는다(`ThreeTapController.setEnabled`의 규칙).
            guard let threeTap else { settings.threeTapEnabled = on; effects.applySettings(); return true }
            threeTap.setEnabled(on)
        case .previewMotion:
            effects.previewMotion()
        case .previewPointer:
            effects.previewPointer()
        case .resetPosition:
            settings.position = nil          // 저장 자리를 지워 기본값(오른쪽 아래)으로 돌린다
            effects.movePetToDefault()
        case .openLink(let url):
            effects.openLink(url)
        case .dismissBubble:
            effects.dismissBubble()
        case .approve, .answer, .reply:
            return false
        }
        return true
    }
}
