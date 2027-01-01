// HEJO v1 신규. 펫이 터미널 모델·창을 읽고 쓰는 접점. D의 공개 API만 쓴다.
import AppKit
import Foundation
import HejoCore

/// 터미널 창 쪽 접점(`TerminalWindowController`가 따른다). 시험에서는 가짜로 바꾼다.
@MainActor
protocol PetTerminalHost: AnyObject {
    /// 창이 화면에 있다(가려져 있어도 참). 자리 저장·전환처럼 창의 수명을 볼 때만 쓴다.
    var isVisible: Bool { get }
    /// 사용자에게 창이 어떻게 놓여 있는가(마지막으로 계산한 값). 토글·펫·말풍선은 이 값을 본다.
    var windowState: TerminalWindowState { get }
    /// 창 상태를 지금 다시 계산한다.
    func refreshWindowState()
    /// 창 상태가 바뀌었을 때만 부른다.
    var onWindowStateChanged: (() -> Void)? { get set }
    /// 앞으로 올렸는데도 다른 앱 창에 계속 가려져 있다. 이때 토글은 창을 닫는다.
    var raiseFailed: Bool { get }
    /// 창 프레임(화면 좌표). 설정하면 위치·크기가 바뀐다(10단계 추가 2: 펫이 열 때·끌 때 창을 함께 옮긴다).
    var frame: CGRect { get set }
    /// 창이 줄어들 수 있는 최소 크기.
    var minimumSize: CGSize { get }
    /// 창의 윈도 높이. 펫은 창이 보이는 동안 이보다 한 단계 위에 떠서 창 머리에 걸터앉는다.
    var windowLevel: NSWindow.Level { get }
    /// 전체 화면 창이다. 전체 화면이면 펫과 붙어 다니지 않는다.
    var isFullScreen: Bool { get }
    /// 창 단추(최대화 ↔ 이전 크기 T6)가 프레임을 바꾸는 중이다. 이때 바뀐 크기는 사용자가 맞춘 크기가 아니라 저장하지 않는다.
    var isWindowCommandResize: Bool { get }
    /// 창이 옮겨지거나 크기가 바뀔 때마다(사용자가 끌어도, `frame`을 설정해도) 새 프레임과 함께 부른다.
    var onFrameChanged: ((CGRect) -> Void)? { get set }
    /// 창을 앞에 보인다. 닫혀 있으면 자리를 정해 열고, 최소화돼 있으면 자리와 모드를 그대로 되살리고, 가려져 있으면 앞으로 올린다.
    func show(makeKey: Bool)
    func hide()
    /// 나타남·사라짐 한 장면을 창에 입힌다(불투명도·펫 쪽 기준 크기).
    func applyAppearance(_ appearance: PetWindowAppearance)
    var onCloseRequested: (() -> Void)? { get set }
}

/// 새 요소의 기본값(창 배치를 모르는 호스트는 기존처럼 동작한다). 터미널 창 컨트롤러와 시험용 가짜 호스트가 필요한 것만 바꾼다.
extension PetTerminalHost {
    var windowState: TerminalWindowState { isVisible ? .front : .closed }
    func refreshWindowState() {}
    var onWindowStateChanged: (() -> Void)? {
        get { nil }
        set {}
    }
    var raiseFailed: Bool { false }
    var minimumSize: CGSize { .zero }
    var windowLevel: NSWindow.Level { .floating }
    var isFullScreen: Bool { false }
    var isWindowCommandResize: Bool { false }
    func applyAppearance(_ appearance: PetWindowAppearance) {}
    var onFrameChanged: ((CGRect) -> Void)? {
        get { nil }
        set {}
    }
}

extension TerminalWindowController: PetTerminalHost {}

/// 펫이 읽는 상태의 출처(`TerminalModel`이 따른다).
@MainActor
protocol PetStateSource: AnyObject {
    var petSnapshot: PetSnapshot { get }
}

extension TerminalModel: PetStateSource {}

extension TerminalModel {
    /// 펫이 읽는 사본. 관찰 추적 안에서 부르면 읽은 값이 바뀔 때 알림을 받는다.
    var petSnapshot: PetSnapshot {
        var snapshot = PetSnapshot()
        if case .connected = phase { snapshot.connected = true }
        snapshot.projects = projects.items.map { project in
            PetSnapshot.Project(id: project.id, name: project.name, status: project.status,
                                boardingMembers: project.members.filter { $0.status == .boarding }.map(\.displayName))
        }
        snapshot.pending = pending.items
        snapshot.cardTopicIDs = pending.cardTopics.map(\.topicID)
        for project in projects.items { for member in project.members { snapshot.names[member.profile] = member.displayName } }
        snapshot.selectedTopicID = selectedTopicID
        snapshot.selectedTopicStatus = selectedTopic?.status
        snapshot.hasStreamingMessage = messages.items.contains { $0.state == .streaming }
        // 쓰는 중인 직원 답의 최신 활동(도구·스킬·생각) 이름. `message.activity`가 합쳐진 `Message.activities`에서 읽는다.
        if let streaming = messages.items.last(where: { $0.state == .streaming }) {
            snapshot.activity = ActivityLine.latest(in: streaming.activities)
        }
        if let last = messages.items.last {
            // 문자 카드만 붙은 조용한 답은 글이 `[SILENT]`다. 펫은 그 글자 대신 카드가 왔다고 알린다.
            let isSmsOnly = SilentReply.isMarkerOnly(last) && last.smsCards?.isEmpty == false
            snapshot.lastMessage = PetSnapshot.Message(
                id: last.id, topicID: last.topicID, seq: last.seq, fromUser: last.authorKind == .user,
                profile: last.authorProfile, text: isSmsOnly ? "보낼 문자를 확인해 주세요" : last.text, state: last.state, hasCard: last.card != nil, followUp: last.followUp)
        }
        // 손 흔들기용 내 글: 서버가 받은 목록만 본다. 보내는 중인 글은 실패할 수 있어 넣지 않는다.
        snapshot.startedMessageID = startedMessageID
        snapshot.messagesLoaded = messages.hasLoadedInitialPage
        if let mine = messages.items.last(where: { $0.authorKind == .user }) {
            snapshot.lastUserMessageID = mine.id
            snapshot.lastUserMessageSeq = mine.seq
        }
        // 이륙 알림: 활주로 장면과 별개로 이륙 이벤트마다 하나씩, 도착 순서대로 차례가 오는 알림용 이륙
        // (번호가 바뀌면 펫이 새 알림으로 본다).
        if let notice = takeoff.currentNotice { snapshot.takeoff = PetSnapshot.Takeoff(id: notice.id, flightCode: notice.flightCode) }
        // 헤드 인증 요청(채팅창이 닫혀 있어도 모델이 읽는다). 목록·보내는 중·주제만 읽고 그림·키·선택은 읽지 않는다.
        snapshot.secureInputs = secureInputs.items
        if !snapshot.secureInputs.isEmpty {
            let ids = Set(snapshot.secureInputs.map(\.id))
            snapshot.secureInputSending = secureInputs.sending.intersection(ids)
            snapshot.secureInputTopicID = headSecureInputTopicID ?? secureInputs.topicID
        }
        return snapshot
    }
}

/// 터미널 모델이 펫에 연결 클라이언트를 내주는 접점. 모델 안쪽(`clients`)은 Terminal 쪽이 비공개로 들고 있어서,
/// Terminal 쪽에서 `extension TerminalModel: PetPluginSource { var pluginClient: PluginClient? { clients?.plugin } }`로 채운다.
/// 채우기 전에는 `TerminalModelPetActions`가 이전 동작(지금 선택한 주제에만 답하기)으로 물러난다.
@MainActor
protocol PetPluginSource: AnyObject {
    var pluginClient: PluginClient? { get }
}

/// 터미널 모델을 쓰는 기본 동작. 허락·질문 응답은 모델의 응답 함수(성공하면 대기 목록에서 바로 뺀다)를 쓰고,
/// 바로 답하기는 말풍선의 주제로 `PluginClient`를 직접 불러 보낸다(터미널이 고른 주제와 무관).
@MainActor
final class TerminalModelPetActions: PetActions {
    private let model: TerminalModel
    private let plugin: @MainActor () -> PluginClient?
    private let secureInputs: SecureInputCenter

    /// - Parameters:
    ///   - plugin: 연결된 클라이언트를 주는 함수. 비우면 모델이 `PetPluginSource`를 따를 때 그것을 쓴다.
    ///   - secureInputs: 인증 말풍선이 끝내는 보안 입력 상태. 비우면 모델의 것(채팅창 카드와 같은 것)을 쓴다.
    init(model: TerminalModel, plugin: (@MainActor () -> PluginClient?)? = nil, secureInputs: SecureInputCenter? = nil) {
        self.model = model
        self.plugin = plugin ?? { [weak model] in (model as AnyObject?).flatMap { $0 as? PetPluginSource }?.pluginClient }
        self.secureInputs = secureInputs ?? model.secureInputs
    }

    /// 그림 없는 인증 대기를 끝낸다. 전송 규칙(응답 뒤 닫기·중복 전송 막기·결과 안내)은 `SecureInputCenter`가 정하고,
    /// 여기서는 말풍선에서 끝낼 수 있는 항목인지만 본다. 그림은 읽지 않는다.
    func finishSecureInput(id: String) async -> String? {
        let item: SecureInputRequest
        switch bubbleItem(id) {
        case .success(let found): item = found
        case .failure(let reason): return reason.notice
        }
        await secureInputs.finish(item)
        return secureInputs.notice
    }

    /// 그림 없는 인증 대기를 취소한다.
    func cancelSecureInput(id: String) async -> String? {
        let item: SecureInputRequest
        switch bubbleItem(id) {
        case .success(let found): item = found
        case .failure(let reason): return reason.notice
        }
        await secureInputs.cancel(item)
        return secureInputs.notice
    }

    private enum BubbleRefusal: Error {
        /// 목록에 없다(다른 곳에서 답했거나 만료·연결 끊김).
        case gone
        /// 말풍선에서 끝낼 수 없는 방식(입력·그림 숫자판·그림 있는 대기). 채팅창 카드에서만 응답한다.
        case notInBubble

        @MainActor var notice: String {
            switch self {
            case .gone: return SecureInputCenter.replacedNotice
            case .notInBubble: return SecureInputCenter.wrongActionNotice
            }
        }
    }

    /// 지금 목록에 있고 말풍선에서 끝낼 수 있는(그림 없는 대기) 항목. 아니면 서버에 아무것도 보내지 않는다.
    private func bubbleItem(_ id: String) -> Result<SecureInputRequest, BubbleRefusal> {
        guard let item = secureInputs.items.first(where: { $0.id == id }) else { return .failure(.gone) }
        guard PetNoticeEngine.finishesInBubble(item) else { return .failure(.notInBubble) }
        return .success(item)
    }

    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool {
        guard let item = model.pending.items.first(where: { $0.id == pendingID }) else { return false }
        await model.respond(to: item, choice: choice)
        // 모델의 응답 함수는 결과를 돌려주지 않는다. 대기 목록에서 빠졌으면 성공으로 본다.
        return !model.pending.items.contains { $0.id == pendingID }
    }

    func answer(pendingID: String, qid: String, choice: String) async -> Bool {
        guard let item = model.pending.items.first(where: { $0.id == pendingID }) else { return false }
        await model.respond(to: item, answers: [qid: choice])
        return !model.pending.items.contains { $0.id == pendingID }
    }

    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool {
        let mode = model.replyMode(topicID: topicID)
        guard let client = plugin() else {
            // 클라이언트를 얻을 수 없으면 지금 선택한 주제에만 보낸다(이전 동작).
            guard model.selectedTopicID == topicID else { return false }
            return await model.send(text: text, to: recipients, mode: mode, clientMessageID: clientMessageID)
        }
        do {
            let questions = QuestionAnswers.answeredByReply(model.pending.items, topicID: topicID, recipients: recipients ?? [])
            let result = try await client.sendMessage(
                topicID: topicID, text: text, to: recipients, clientMessageID: clientMessageID, mode: questions.isEmpty ? mode : .steer)
            await model.closeQuestions(questions, text: text, after: result.deliveries)
            return true     // 목록 반영은 서버가 내는 `message.created` 이벤트가 한다
        } catch {
            return false
        }
    }
}
