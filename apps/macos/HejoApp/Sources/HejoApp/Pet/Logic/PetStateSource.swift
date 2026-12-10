// HEJO v1 신규. 펫이 터미널 모델·창을 읽고 쓰는 접점. D의 공개 API만 쓴다.
import AppKit
import Foundation
import HejoCore

/// 터미널 창 쪽 접점(`TerminalWindowController`가 따른다). 시험에서는 가짜로 바꾼다.
@MainActor
protocol PetTerminalHost: AnyObject {
    var isVisible: Bool { get }
    var frame: CGRect { get }
    func show(makeKey: Bool)
    func hide()
    func captureImage() -> NSImage?
    var onCloseRequested: (() -> Void)? { get set }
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
        for project in projects.items { for member in project.members { snapshot.names[member.profile] = member.displayName } }
        snapshot.selectedTopicID = selectedTopicID
        snapshot.selectedTopicStatus = selectedTopic?.status
        snapshot.hasStreamingMessage = messages.items.contains { $0.state == .streaming }
        if let last = messages.items.last {
            snapshot.lastMessage = PetSnapshot.Message(
                id: last.id, topicID: last.topicID, seq: last.seq, fromUser: last.authorKind == .user,
                profile: last.authorProfile, text: last.text, state: last.state)
        }
        if let active = takeoff.active { snapshot.takeoff = PetSnapshot.Takeoff(id: active.id, flightCode: active.flightCode) }
        return snapshot
    }
}

/// 터미널 모델을 쓰는 기본 동작. 모델이 주제를 가리키지 않는 답하기는 지금 선택한 주제에만 보낸다.
@MainActor
final class TerminalModelPetActions: PetActions {
    private let model: TerminalModel
    init(model: TerminalModel) { self.model = model }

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

    func sendReply(topicID: String, text: String, to recipients: [String]?) async -> Bool {
        guard model.selectedTopicID == topicID else { return false }
        return await model.send(text: text, to: recipients)
    }
}
