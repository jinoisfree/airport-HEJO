import Foundation
import HejoCore
import Observation
import SwiftUI

/// 금융 창이 지금 보여 주는 달(YYYY-MM)과 탭. 금융 주제로 보내는 글의 `finance_context`가 된다.
struct FinanceScreen: Equatable {
    var month: String
    var page: FinanceContext.Page
}

/// "금융 총괄에게 묻기"로 입력창 위에 붙인 금융 항목 하나. `label`은 표시용이고 서버에는 종류와 id만 간다.
struct FinanceFocus: Equatable {
    /// 계약 6절: `focus.id`는 1~128자.
    static let idMaxChars = 128
    var kind: FinanceContext.FocusKind
    var id: String
    var label: String
}

/// 열려 있는 금융 창이 터미널 모델에 거는 연결. `id`로 어느 창의 것인지 가려 닫을 때 자기 것만 뗀다.
struct FinanceWindow {
    let id: UUID
    /// 지금 달·탭.
    var screen: @MainActor () -> FinanceScreen?
    /// 금융 주제의 직원 답이 끝났다.
    var turnCompleted: @MainActor () -> Void
    var firstVisibleTopic: (@MainActor () -> String?)?
}

enum FinanceDeskText {
    static let newTopic = "＋ New Topic"
    static let assignLead = "금융 총괄을 지정하세요"
    static let toolUnsupported = "이 Hermes에서는 금융 자료 도구를 쓸 수 없어요"
    static let undoRejected = "그 뒤에 바뀐 내용이 있어 자동으로 되돌릴 수 없어요"
    static let undoUnknown = "되돌리기 결과를 확인하지 못했어요. 목록을 다시 읽었어요."
    static let leadUnavailable = "금융 총괄을 확인하지 못했어요. 연결 상태를 확인하고 새로고침하세요."
    static let spaceUnavailable = "금융 대화 공간을 열지 못했어요. 새로고침하세요."
    static let assignFailed = "금융 총괄을 바꾸지 못했어요. 다시 시도하세요."
    static let changesUnavailable = "변경 기록을 읽지 못했어요. 새로고침하세요."

    static func status(_ status: FinanceChangeStatus) -> String {
        switch status {
        case .undoable: "되돌릴 수 있음"
        case .undone: "되돌림"
        case .locked: "되돌릴 수 없음"
        }
    }
}

/// 금융 창 하나의 상태: 장부(`FinanceModel`), 금융 총괄 지정(`chat_state`·`chat_assign`), 변경 기록, 그리고
/// 일반 채팅 모델(`TerminalModel`)과의 연결. 대화 자체는 `TerminalModel`이 내장 금융 공간의 주제로 그대로 돈다.
@MainActor @Observable
final class FinanceDesk {
    let ledger: FinanceModel
    @ObservationIgnored private let client: PluginClient
    @ObservationIgnored private weak var terminal: TerminalModel?
    @ObservationIgnored private let windowID = UUID()
    @ObservationIgnored private var opened = false

    /// 마지막으로 읽은 `chat_state`. 아직 읽지 못했으면 `nil`.
    private(set) var lead: FinanceChatState?
    private(set) var leadBusy = false
    private(set) var leadError: String?
    /// 변경 기록(새 것부터, 서버 순서 그대로).
    private(set) var changes: [FinanceChange] = []
    private(set) var changesError: String?
    /// 되돌리기 결과 안내(거절 문구 등). 다음 되돌리기를 시작하면 지운다.
    private(set) var changesNotice: String?
    /// 되돌리는 중인 변경 id.
    private(set) var undoing: String?

    init(ledger: FinanceModel, terminal: TerminalModel?) {
        self.ledger = ledger
        self.client = ledger.client
        self.terminal = terminal
    }

    // MARK: 금융 총괄

    var assigned: Bool { lead?.profile.isEmpty == false }

    /// 지정된 금융 총괄의 표시 이름(서버가 준 `chat_agent.name` 그대로). 미지정이면 `nil`.
    var leadName: String? {
        guard let lead, !lead.profile.isEmpty else { return nil }
        return lead.agents.first { $0.profile == lead.profile }?.name ?? lead.profile
    }

    /// 대화 입력을 막는 이유. 금융 총괄이 지정되어 있으면 `nil`.
    var composerLock: String? {
        guard let lead else { return nil }
        return lead.profile.isEmpty ? FinanceDeskText.assignLead : nil
    }

    /// 이 Hermes가 도구 등록을 지원하지 않을 때의 안내(대화는 된다).
    var toolNotice: String? { lead?.tool == .unsupported ? FinanceDeskText.toolUnsupported : nil }

    /// 금융 창의 대화 칸이 일반 채팅 화면을 보여 줄 수 있는가(내장 금융 공간이 골라져 있다).
    var chatReady: Bool { terminal?.isFinanceSelected == true }

    var screen: FinanceScreen { FinanceScreen(month: ledger.month, page: ledger.page.contextPage) }

    /// 금융 창이 나타났다: 터미널 모델에 연결을 걸고 금융 총괄·금융 공간·변경 기록을 읽는다.
    func open() async {
        opened = true
        terminal?.financeWindow = FinanceWindow(
            id: windowID, screen: { [weak self] in self?.screen }, turnCompleted: { [weak self] in self?.turnCompleted() })
        await refreshLead()
        await reloadChanges()
    }

    /// 금융 창이 사라졌다: 연결을 떼고 일반 채팅을 들어가기 전 자리로 돌린다.
    func close() {
        pendingReport = nil
        opened = false
        guard let terminal else { return }
        if terminal.financeWindow?.id == windowID {
            terminal.financeWindow = nil
            terminal.leaveFinance()
        }
    }

    func refreshLead() async {
        guard !leadBusy else { return }
        leadBusy = true
        defer { leadBusy = false }
        await loadLead()
    }

    /// 금융 총괄을 지정한다(빈 값은 해제). 성공·실패와 무관하게 서버 상태를 다시 읽는다.
    func assign(_ profile: String) async {
        guard !leadBusy, let revision = lead?.revision else { return }
        leadBusy = true
        defer { leadBusy = false }
        var failed = false
        do { _ = try await client.financeChat(.assign(revision: revision, profile: profile)) } catch { failed = true }
        await loadLead()
        if failed, leadError == nil { leadError = FinanceDeskText.assignFailed }
    }

    private func loadLead() async {
        do {
            guard let state = try await client.financeChat(.state).chatState else { throw CocoaError(.coderInvalidValue) }
            lead = state
            leadError = nil
            guard opened else { return }
            var entered = false
            if !state.projectID.isEmpty, let terminal { entered = await terminal.enterFinance(projectID: state.projectID) }
            if !entered { leadError = FinanceDeskText.spaceUnavailable }
        } catch {
            leadError = FinanceDeskText.leadUnavailable
        }
    }

    // MARK: 금융 주제(일반 Topic)

    /// "금융 채팅" 목록의 줄. 금융 공간의 주제 = 일반 Topic이고, 완료는 DEPARTED다.
    var topicRows: [TopicRowData] {
        guard let terminal, terminal.isFinanceSelected else { return [] }
        return terminal.displayedTopics.map {
            TopicRowData(id: $0.id, title: $0.title, preview: "\($0.flightCode) · \($0.status.rawValue)",
                         completed: $0.status == .departed, busy: $0.status == .boarding, pinned: $0.pinOrder != nil)
        }
    }

    var selectedTopicID: String? { chatReady ? terminal?.selectedTopicID : nil }

    /// 가운데 "금융 채팅" 목록이 쓰는 값. 만들기 단추 문구는 금융 창에서만 "＋ New Topic"이다.
    func topicSelection(search: Binding<String>, filter: Binding<TopicListFilter>) -> TopicSelection {
        if terminal?.financeWindow?.id == windowID {
            terminal?.financeWindow?.firstVisibleTopic = { [weak self] in
                let chosen = filter.wrappedValue
                let visible = TopicResults(self?.topicRows ?? [], search: search.wrappedValue)
                    .rows(TopicListFilter.standard.contains(chosen) ? chosen : .all)
                let ids = Set(visible.map(\.id))
                return self?.terminal?.topics.items.first { ids.contains($0.id) }?.id
            }
        }
        return TopicSelection(
            rows: topicRows, selectedID: selectedTopicID, search: search, filter: filter,
            select: { [weak self] in self?.selectTopic($0) },
            create: { [weak self] in
                search.wrappedValue = ""
                filter.wrappedValue = .all
                self?.newTopic()
            },
            toggleCompletion: {}, createTitle: FinanceDeskText.newTopic,
            deletionTarget: { [weak self] id in
                guard let self, self.chatReady, let terminal = self.terminal,
                      let topic = terminal.displayedTopics.first(where: { $0.id == id }) else { return nil }
                return terminal.deletionTarget(for: topic)
            }, pinModel: chatReady ? terminal : nil)
    }

    func selectTopic(_ id: String) {
        guard chatReady else { return }
        terminal?.selectTopic(id)
    }

    /// "＋ New Topic": 일반 채팅의 새 주제 흐름(첫 글과 함께 만드는 질문창)을 금융 공간에서 연다.
    func newTopic() {
        guard let terminal, chatReady, assigned else { return }
        terminal.overlay = .newTopic
    }

    struct ReportDraft {
        let text: String
        let topicID: String?
    }

    var pendingReport: ReportDraft?

    private var reportTopicID: String? {
        guard let topic = terminal?.selectedTopic, !topic.archived else { return nil }
        return topic.id
    }

    /// 보고서 질문은 보내지 않고 초안으로만 넣는다. 이전 첨부가 새 질문에 딸려 가지 않게 한다.
    func draft(_ text: String) {
        guard let terminal, chatReady, assigned else { return }
        let report = ReportDraft(text: text, topicID: reportTopicID)
        let occupied = report.topicID == nil
            ? terminal.hasNewTopicDraft || terminal.topicStart?.hasContent == true
            : !terminal.draft.text.isEmpty || !terminal.draft.attachments.isEmpty
        if occupied { pendingReport = report }
        else { applyReport(report) }
    }

    func applyReport(_ report: ReportDraft) {
        pendingReport = nil
        guard let terminal, chatReady, assigned, report.topicID == reportTopicID else { return }
        if report.topicID != nil {
            for file in terminal.draft.attachments { terminal.removeAttachment(chipID: file.id) }
            terminal.setDraftText(report.text)
        } else {
            terminal.overlay = .newTopic
            for file in terminal.topicStart?.attachments ?? [] { terminal.removeTopicStartAttachment(id: file.id) }
            terminal.setTopicStartText(report.text)
        }
    }

    // MARK: 화면 맥락

    /// 입력창 위에 붙어 있는 항목.
    var focus: FinanceFocus? { terminal?.financeFocus }

    /// "금융 총괄에게 묻기": 그 항목을 입력창 위에 붙인다.
    func ask(_ focus: FinanceFocus) { terminal?.attachFinanceFocus(focus) }

    func clearFocus() { terminal?.clearFinanceFocus() }

    // MARK: 변경 기록

    func reloadChanges() async {
        do {
            changes = try await client.finance(.changes).changes
            changesError = nil
        } catch {
            changesError = FinanceDeskText.changesUnavailable
        }
    }

    /// 되돌리기. 성공하면 목록과 장부를 다시 읽고, 400으로 거절되면 안내를 보이고 목록을 다시 읽는다.
    func undo(_ id: String) async {
        guard undoing == nil, changes.contains(where: { $0.id == id && $0.status == .undoable }) else { return }
        undoing = id
        defer { undoing = nil }
        changesNotice = nil
        do {
            _ = try await client.finance(.changeUndo(id: id))
            await reloadChanges()
            await ledger.reread()
        } catch {
            if case .invalidRequest? = error as? HejoError {
                changesNotice = FinanceDeskText.undoRejected
                await reloadChanges()
            } else {
                // 서버에 닿았는지 알 수 없다: 둘 다 다시 읽어 실제 상태를 보인다.
                changesNotice = FinanceDeskText.undoUnknown
                await reloadChanges()
                await ledger.reread()
            }
        }
    }

    /// 금융 주제의 직원 답이 끝났다: 직원이 장부를 바꿨을 수 있으니 장부와 변경 기록을 다시 읽는다.
    func turnCompleted() {
        Task {
            await ledger.reread()
            await reloadChanges()
        }
    }
}
