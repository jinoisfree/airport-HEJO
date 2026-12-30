// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import CoreGraphics
import Foundation
import HejoCore

/// 터미널 화면의 이름 있는 동작. 화면의 버튼·메뉴·키는 모델의 이 동작을 부르고(`TerminalModel.perform`),
/// 동작 시험(`ControlInventoryTests`)도 같은 이름으로 부른다. controls.md의 ID와는 `TerminalControlMap`이 잇는다.
enum TerminalAction {
    // T: 위쪽 막대·연결·로그인
    case jumpToNextAttention
    case closeTerminal
    /// 초록 단추(T6)는 전체 화면, Option을 누르면 가득 채우기. 노란 단추(T7)는 Dock으로 최소화.
    case toggleFullScreen
    case maximizeTerminal
    case minimizeTerminal
    case switchTerminalMode, toggleLightPin
    case reconnect
    case changeAddress(String)
    case login(provider: String, username: String, password: String)
    // G: GATES
    case selectProject(String)
    case projectRowAppeared(String)
    case showOverlay(TerminalOverlay)
    case dismissOverlay
    case createProject(name: String, workspacePath: String? = nil, members: [String]? = nil, lead: String? = nil)
    case loadProjectAgents
    case setProjectSearch(active: Bool, query: String)
    case retryProjects
    case completeFolder(String)
    case revealWorkspace(projectID: String)
    case copyWorkspacePath(projectID: String)
    case changeWorkspace(id: String, path: String)
    // 프로젝트 고정과 고정한 프로젝트끼리의 순서(문맥 메뉴·끌어다 놓기)
    case pinProject(String)
    case unpinProject(String)
    case movePinnedProject(id: String, offset: Int)
    case dropPinnedProject(id: String, onto: String)
    // C: 가운데
    case showCrewManager
    case dismissCrewManager
    case addMember(profile: String)
    case askRemoveMember(profile: String)
    case cancelRemoveMember
    case openAgentSettings
    case setFilter(TopicFilter)
    case selectTopic(String)
    case topicRowAppeared(String)
    case retryTopics
    // C4: "무엇을 할까요?" 질문창(hejo-v1-2). 여는 것은 `showOverlay(.newTopic)`, 닫는 것은 `dismissOverlay`·`tapOverlayBackground`.
    case setTopicStartText(String)
    case applyTopicStartMention(Member, MentionQuery)
    case attachToTopicStart([PendingFile])
    case attachURLsToTopicStart([URL])
    case removeTopicStartAttachment(id: String)
    case sendTopicStart
    case retryTopicStart
    case tapOverlayBackground
    case assignLead(profile: String)
    case clearLead
    case removeMember(profile: String)
    case renameProject(id: String, name: String)
    case deleteProject(id: String)
    case archiveTopic(id: String)
    case deleteTopic(id: String)
    // C7 선택 모드: 여러 주제를 골라 한 번에 보관.
    case startTopicBulk(checking: String?)
    case endTopicBulk
    case toggleTopicChecked(String)
    case toggleAllTopicsChecked
    case archiveCheckedTopics
    case deleteCheckedTopics
    case renameTopic(id: String, title: String)
    case showAgentInfo(profile: String)
    case dismissAgentInfo
    // H: 채팅
    case respondApproval(Pending, ApprovalChoice, scope: ApprovalScope? = nil)
    case respondQuestion(Pending, answers: [String: String?])
    case messageRowAppeared(String)
    case retryMessages
    case toggleActivityList(messageID: String)
    case copyMessage(messageID: String, bubbleIndex: Int? = nil)
    case copyConversation
    case retryDelivery(deliveryID: String)
    case requestUndo(messageID: String)
    // CU: 고객 채널(10단계)
    case sendCardButton(messageID: String, label: String)
    case toggleCardExpansion(messageID: String)
    case connectCustomerChannel(projectID: String, profile: String?, sources: [String])
    case disconnectCustomerChannel(projectID: String)
    // L: 창·너비(10단계 추가 3)
    case resizeTerminal(contentWidth: CGFloat)
    case setChatWidth(CGFloat)
    case resetChatWidth
    case adjustChatWidth(steps: Int)
    // I: 입력창
    case setDraftText(String)
    case applyMention(Member, MentionQuery)
    case sendDraft(SendMode)
    case stopAll
    case attach([PendingFile])
    case attachURLs([URL])
    case removeAttachment(chipID: String)
    case historyOlder
    case historyNewer
    case composerTargetChanged(profile: String?)
    case updateSettings(SettingsUpdate)
    case cycleModel
    case cycleReasoning
    case cyclePermission
    case compressContext

    /// 동작의 이름(인자 없음). ID 대응표와 시험이 쓴다.
    enum Name: String, CaseIterable, Sendable {
        case jumpToNextAttention, closeTerminal, toggleFullScreen, maximizeTerminal, minimizeTerminal, switchTerminalMode, toggleLightPin, reconnect, changeAddress, login
        case selectProject, projectRowAppeared, showOverlay, dismissOverlay, createProject, setProjectSearch, retryProjects
        case completeFolder, revealWorkspace, copyWorkspacePath, changeWorkspace, loadProjectAgents
        case pinProject, unpinProject, movePinnedProject, dropPinnedProject
        case showCrewManager, dismissCrewManager, addMember, askRemoveMember, cancelRemoveMember, openAgentSettings, setFilter, selectTopic, topicRowAppeared, retryTopics
        case setTopicStartText, applyTopicStartMention, attachToTopicStart, attachURLsToTopicStart, removeTopicStartAttachment
        case sendTopicStart, retryTopicStart, tapOverlayBackground
        case assignLead, clearLead, removeMember, renameProject, deleteProject, archiveTopic, deleteTopic
        case startTopicBulk, endTopicBulk, toggleTopicChecked, toggleAllTopicsChecked, archiveCheckedTopics, deleteCheckedTopics
        case renameTopic, showAgentInfo, dismissAgentInfo, copyMessage, copyConversation, retryDelivery, requestUndo, compressContext
        case respondApproval, respondQuestion, messageRowAppeared, retryMessages, toggleActivityList
        case setDraftText, applyMention, sendDraft, stopAll, attach, attachURLs, removeAttachment
        case historyOlder, historyNewer, composerTargetChanged, updateSettings, cycleModel, cycleReasoning, cyclePermission
        case sendCardButton, toggleCardExpansion, connectCustomerChannel, disconnectCustomerChannel
        case resizeTerminal, setChatWidth, resetChatWidth, adjustChatWidth
    }

    var name: Name {
        switch self {
        case .jumpToNextAttention: return .jumpToNextAttention
        case .closeTerminal: return .closeTerminal
        case .toggleFullScreen: return .toggleFullScreen
        case .maximizeTerminal: return .maximizeTerminal
        case .minimizeTerminal: return .minimizeTerminal
        case .switchTerminalMode: return .switchTerminalMode
        case .toggleLightPin: return .toggleLightPin
        case .reconnect: return .reconnect
        case .changeAddress: return .changeAddress
        case .login: return .login
        case .selectProject: return .selectProject
        case .projectRowAppeared: return .projectRowAppeared
        case .showOverlay: return .showOverlay
        case .dismissOverlay: return .dismissOverlay
        case .createProject: return .createProject
        case .setProjectSearch: return .setProjectSearch
        case .retryProjects: return .retryProjects
        case .completeFolder: return .completeFolder
        case .loadProjectAgents: return .loadProjectAgents
        case .revealWorkspace: return .revealWorkspace
        case .copyWorkspacePath: return .copyWorkspacePath
        case .changeWorkspace: return .changeWorkspace
        case .pinProject: return .pinProject
        case .unpinProject: return .unpinProject
        case .movePinnedProject: return .movePinnedProject
        case .dropPinnedProject: return .dropPinnedProject
        case .showCrewManager: return .showCrewManager
        case .dismissCrewManager: return .dismissCrewManager
        case .addMember: return .addMember
        case .askRemoveMember: return .askRemoveMember
        case .cancelRemoveMember: return .cancelRemoveMember
        case .openAgentSettings: return .openAgentSettings
        case .setFilter: return .setFilter
        case .selectTopic: return .selectTopic
        case .topicRowAppeared: return .topicRowAppeared
        case .retryTopics: return .retryTopics
        case .setTopicStartText: return .setTopicStartText
        case .applyTopicStartMention: return .applyTopicStartMention
        case .attachToTopicStart: return .attachToTopicStart
        case .attachURLsToTopicStart: return .attachURLsToTopicStart
        case .removeTopicStartAttachment: return .removeTopicStartAttachment
        case .sendTopicStart: return .sendTopicStart
        case .retryTopicStart: return .retryTopicStart
        case .tapOverlayBackground: return .tapOverlayBackground
        case .assignLead: return .assignLead
        case .clearLead: return .clearLead
        case .removeMember: return .removeMember
        case .renameProject: return .renameProject
        case .deleteProject: return .deleteProject
        case .archiveTopic: return .archiveTopic
        case .deleteTopic: return .deleteTopic
        case .startTopicBulk: return .startTopicBulk
        case .endTopicBulk: return .endTopicBulk
        case .toggleTopicChecked: return .toggleTopicChecked
        case .toggleAllTopicsChecked: return .toggleAllTopicsChecked
        case .archiveCheckedTopics: return .archiveCheckedTopics
        case .deleteCheckedTopics: return .deleteCheckedTopics
        case .renameTopic: return .renameTopic
        case .showAgentInfo: return .showAgentInfo
        case .dismissAgentInfo: return .dismissAgentInfo
        case .copyMessage: return .copyMessage
        case .copyConversation: return .copyConversation
        case .retryDelivery: return .retryDelivery
        case .requestUndo: return .requestUndo
        case .compressContext: return .compressContext
        case .respondApproval: return .respondApproval
        case .respondQuestion: return .respondQuestion
        case .messageRowAppeared: return .messageRowAppeared
        case .retryMessages: return .retryMessages
        case .toggleActivityList: return .toggleActivityList
        case .setDraftText: return .setDraftText
        case .applyMention: return .applyMention
        case .sendDraft: return .sendDraft
        case .stopAll: return .stopAll
        case .attach: return .attach
        case .attachURLs: return .attachURLs
        case .removeAttachment: return .removeAttachment
        case .historyOlder: return .historyOlder
        case .historyNewer: return .historyNewer
        case .composerTargetChanged: return .composerTargetChanged
        case .updateSettings: return .updateSettings
        case .cycleModel: return .cycleModel
        case .cycleReasoning: return .cycleReasoning
        case .cyclePermission: return .cyclePermission
        case .sendCardButton: return .sendCardButton
        case .toggleCardExpansion: return .toggleCardExpansion
        case .connectCustomerChannel: return .connectCustomerChannel
        case .disconnectCustomerChannel: return .disconnectCustomerChannel
        case .resizeTerminal: return .resizeTerminal
        case .setChatWidth: return .setChatWidth
        case .resetChatWidth: return .resetChatWidth
        case .adjustChatWidth: return .adjustChatWidth
        }
    }
}

/// controls.md의 컨트롤 ID(T·G·C·H·I·M)와 그 컨트롤이 부르는 동작 이름의 대응.
/// P(펫) ID는 펫 쪽(`PetAction`)이 맡는다. M1(메뉴 막대)은 `MenuBarCommand`가 맡아 동작 이름이 없다.
enum TerminalControlMap {
    static let actions: [String: [TerminalAction.Name]] = [
        "T1": [.jumpToNextAttention],
        "T2": [.closeTerminal],
        "T3": [.reconnect],
        "T4": [.changeAddress],
        "T5": [.login],
        "T6": [.toggleFullScreen, .maximizeTerminal],
        "T7": [.minimizeTerminal],
        "T8": [.switchTerminalMode],
        "T9": [.toggleLightPin],
        "G2": [.projectRowAppeared],
        "G3": [.showOverlay, .dismissOverlay, .createProject],
        "G3+": [.showOverlay, .createProject, .completeFolder],
        "G3m": [.showOverlay, .loadProjectAgents, .createProject],
        "G4": [.setProjectSearch],
        "G5": [.retryProjects],
        "G6": [.revealWorkspace],
        "G7": [.copyWorkspacePath],
        "G8": [.showOverlay, .changeWorkspace],
        // 프로젝트 박스의 고정·순서 바꾸기. controls.md에 따로 ID가 없어 박스(G1)에 붙인다(시험: ProjectPinsTests의 g1_…).
        "G1": [.selectProject, .pinProject, .unpinProject, .movePinnedProject, .dropPinnedProject],
        "C1": [.showCrewManager, .dismissCrewManager, .addMember, .askRemoveMember, .cancelRemoveMember, .removeMember, .openAgentSettings],
        "C2": [.setFilter],
        "C3": [.selectTopic, .composerTargetChanged, .topicRowAppeared, .retryTopics],
        // hejo-v1-2: ＋ New Topic → "무엇을 할까요?" 질문창(글·@직원·첨부) → POST /projects/{id}/topics/start.
        "C4": [
            .showOverlay, .setTopicStartText, .applyTopicStartMention, .attachToTopicStart, .attachURLsToTopicStart,
            .removeTopicStartAttachment, .sendTopicStart, .retryTopicStart, .dismissOverlay, .tapOverlayBackground,
        ],
        "C5": [.assignLead, .clearLead, .removeMember],
        "C6": [.showOverlay, .renameProject, .deleteProject],
        // 선택 모드(DEPARTURES ＋ 문맥 메뉴): 여러 주제를 골라 한 번에 보관.
        "C7": [
            .archiveTopic, .renameTopic, .deleteTopic, .showOverlay,
            .startTopicBulk, .endTopicBulk, .toggleTopicChecked, .toggleAllTopicsChecked, .archiveCheckedTopics, .deleteCheckedTopics,
        ],
        "C8": [.showAgentInfo, .dismissAgentInfo],
        "H1": [.respondApproval],
        "H2": [.respondQuestion],
        "H3": [.messageRowAppeared, .retryMessages],
        // H4(작업 줄)는 보여 주기만 한다(10단계: 중지 버튼 없음). 글자는 `message.activity` 이벤트로 바뀌고 중지는 I4가 맡는다.
        "H4": [],
        "H5": [.toggleActivityList],
        "H6": [.copyMessage],
        "H7": [.retryDelivery],
        "H8": [.requestUndo],
        "H9": [.copyConversation],
        "I1": [.sendDraft],
        "I2": [.setDraftText, .applyMention, .sendDraft],
        "I3": [.sendDraft],
        "I4": [.stopAll],
        "I4+": [.stopAll],
        "I5": [.sendDraft],
        "I6": [.cycleModel, .cycleReasoning, .cyclePermission, .updateSettings],
        "I7": [.attach, .attachURLs, .removeAttachment],
        "I8": [.historyOlder, .historyNewer],
        "I9": [.composerTargetChanged],
        "I9+": [.compressContext],
        "I10": [.selectTopic, .setDraftText],
        // 10단계 고객 채널(controls.md 정식 표)
        "CU1": [.sendCardButton],
        "CU2": [.toggleCardExpansion],
        "CU3": [.showOverlay, .connectCustomerChannel],
        "CU4": [.disconnectCustomerChannel],
        // 10단계 추가 3: 창 크기 조절(L1)과 가운데·채팅 너비 손잡이(L2)
        "L1": [.resizeTerminal],
        "L2": [.setChatWidth, .resetChatWidth, .adjustChatWidth],
        // 10단계 추가 7: 본문 칩. 직원 칩은 C8의 직원 정보, 편명 칩은 C3의 주제 선택을 그대로 쓴다(링크는 앱 밖 브라우저라 동작 없음).
        "R1": [.showAgentInfo, .selectTopic],
    ]

    /// 메뉴 막대(M1)는 동작 이름 대신 메뉴 항목이 눌릴 때 `MenuBarRouter`가 부르는 동작이다.
    static let menuBar: [String: [MenuBarCommand]] = [
        "M1": [.toggleTerminal, .showPetSettings, .quit],
    ]

    /// 동작 없이 보여 주기만 하는 컨트롤(대응 동작이 비어 있어도 되는 ID).
    static let displayOnly: Set<String> = ["H4"]

    /// 이 대응표가 덮는 ID 전부.
    static var allIDs: Set<String> { Set(actions.keys).union(menuBar.keys) }
}

extension TerminalModel {
    /// 동작을 실행한다. 실패하면 사용자에게 보일 문구를, 성공이면 `nil`을 돌려준다.
    /// 화면 쪽에서는 `submit(_:)`로 부르면 기다리지 않고 실행한다.
    @discardableResult
    func perform(_ action: TerminalAction) async -> String? {
        switch action {
        case .jumpToNextAttention: jumpToNextAttention()
        case .closeTerminal: closeHandler?()
        case .toggleFullScreen: fullScreenHandler?()
        case .maximizeTerminal: maximizeHandler?()
        case .minimizeTerminal: minimizeHandler?()
        case .switchTerminalMode: switchTerminalMode()
        case .toggleLightPin: toggleLightPin()
        case .reconnect: await connectAndLoad()
        case .changeAddress(let address): return await changeAddress(address)
        case .login(let provider, let username, let password): return await login(provider: provider, username: username, password: password)
        case .selectProject(let id): selectProject(id)
        case .projectRowAppeared(let id): projectRowAppeared(id)
        case .showOverlay(let overlay): self.overlay = overlay
        case .dismissOverlay: overlay = nil
        case .createProject(let name, let folder, let members, let lead):
            return await createProject(name: name, workspacePath: folder, members: members, lead: lead)
        case .loadProjectAgents:
            if case .failure(let error) = await loadProjectAgents() { return TerminalErrorText.text(error) }
        case .setProjectSearch(let active, let query): setProjectSearch(active: active, query: query)
        case .retryProjects: retryProjects()
        case .completeFolder(let prefix):
            if case .failure(let error) = await completeFolder(prefix) { return TerminalErrorText.text(error) }
        case .revealWorkspace(let id): return revealWorkspace(projectID: id) ? nil : WorkspaceText.revealDisabledHelp
        case .copyWorkspacePath(let id): return copyWorkspacePath(projectID: id) ? nil : "작업 폴더 경로를 알 수 없어요"
        case .changeWorkspace(let id, let path): return await failureText(changeWorkspace(id: id, path: path))
        case .pinProject(let id): return pinProject(id)
        case .unpinProject(let id): unpinProject(id)
        case .movePinnedProject(let id, let offset): movePinnedProject(id, by: offset)
        case .dropPinnedProject(let id, let target): movePinnedProject(id, onto: target)
        case .showCrewManager: await showCrewManager()
        case .dismissCrewManager: dismissCrewManager()
        case .addMember(let profile): return await failureText(addMember(profile: profile))
        case .askRemoveMember(let profile): askRemoveMember(profile: profile)
        case .cancelRemoveMember: cancelRemoveMember()
        case .openAgentSettings: openAgentSettings()
        case .setFilter(let filter): setFilter(filter)
        case .selectTopic(let id):
            if id != selectedTopicID { stayInChat() }  // 아티팩트·예약 옆 대화의 편명 칩
            selectTopic(id)
        case .topicRowAppeared(let id): topicRowAppeared(id)
        case .retryTopics: retryTopics()
        case .setTopicStartText(let text): setTopicStartText(text)
        case .applyTopicStartMention(let member, let query): applyTopicStartMention(member, query: query)
        case .attachToTopicStart(let files): attachToTopicStart(files)
        case .attachURLsToTopicStart(let urls): await attachURLsToTopicStart(urls)
        case .removeTopicStartAttachment(let id): removeTopicStartAttachment(id: id)
        case .sendTopicStart: return await sendTopicStart()
        case .retryTopicStart: return await retryTopicStart()
        case .tapOverlayBackground: tapOverlayBackground()
        case .assignLead(let profile): return await failureText(assignLead(profile: profile))
        case .clearLead: return await failureText(clearLead())
        case .removeMember(let profile): return await failureText(removeMember(profile: profile))
        case .renameProject(let id, let name): return await failureText(renameProject(id: id, name: name))
        case .deleteProject(let id): return await failureText(deleteProject(id: id))
        case .archiveTopic(let id): return await failureText(archiveTopic(id: id))
        case .deleteTopic(let id): return await failureText(deleteTopic(id: id))
        case .startTopicBulk(let id): startTopicBulk(checking: id)
        case .endTopicBulk: endTopicBulk()
        case .toggleTopicChecked(let id): toggleTopicChecked(id)
        case .toggleAllTopicsChecked: toggleAllTopicsChecked()
        case .archiveCheckedTopics: return await failureText(archiveCheckedTopics())
        case .deleteCheckedTopics: return await failureText(deleteCheckedTopics())
        case .renameTopic(let id, let title): return await failureText(renameTopic(id: id, title: title))
        case .showAgentInfo(let profile): await showAgentInfo(profile: profile)
        case .dismissAgentInfo: dismissAgentInfo()
        case .copyMessage(let id, let index): copyMessage(id: id, bubbleIndex: index)
        case .copyConversation: return await failureText(copyConversation())
        case .retryDelivery(let id): return await failureText(retryDelivery(deliveryID: id))
        case .requestUndo(let id): return await failureText(requestUndo(messageID: id))
        case .compressContext: return await failureText(compressContext())
        case .respondApproval(let item, let choice, let scope):
            guard presentation.mode == .full || (lightReady && pendingForSelectedTopic.contains(item)) else { return nil }
            await respond(to: item, choice: choice, scope: scope)
        case .respondQuestion(let item, let answers):
            guard presentation.mode == .full || (lightReady && pendingForSelectedTopic.contains(item)) else { return nil }
            await respond(to: item, answers: answers)
        case .messageRowAppeared(let id): messageRowAppeared(id)
        case .retryMessages: retryMessages()
        case .toggleActivityList(let id): toggleActivityList(messageID: id)
        case .setDraftText(let text): setDraftText(text)
        case .applyMention(let member, let query): applyMention(member, query: query)
        case .sendDraft(let mode): return await failureText(sendDraft(mode: mode))
        case .stopAll: await stopAll()
        case .attach(let files): await attach(files)
        case .attachURLs(let urls): await attach(urls: urls)
        case .removeAttachment(let id): removeAttachment(chipID: id)
        case .historyOlder: historyOlder()
        case .historyNewer: historyNewer()
        case .composerTargetChanged(let profile): composerTargetChanged(profile: profile)
        case .updateSettings(let update): await updateSettings(update)
        case .cycleModel: await cycleModel()
        case .cycleReasoning: await cycleReasoning()
        case .cyclePermission: await cyclePermission()
        case .sendCardButton(let id, let label): return await failureText(sendCardButton(messageID: id, label: label))
        case .toggleCardExpansion(let id): toggleCardExpansion(messageID: id)
        case .connectCustomerChannel(let id, let profile, let sources):
            return await failureText(connectCustomerChannel(projectID: id, profile: profile, sources: sources))
        case .disconnectCustomerChannel(let id): return await failureText(disconnectCustomerChannel(projectID: id))
        case .resizeTerminal(let width): resizeTerminal(contentWidth: width)
        case .setChatWidth(let width): setChatWidth(width)
        case .resetChatWidth: resetChatWidth()
        case .adjustChatWidth(let steps): adjustChatWidth(steps: steps)
        }
        return nil
    }

    /// 기다리지 않고 동작을 실행한다(화면의 버튼·키가 부른다).
    func submit(_ action: TerminalAction) {
        let connectionID = pluginClient?.connectionID
        let topic = selectedTopicID
        let project = selectedProjectID
        let composer = composerGeneration
        let mode = presentation.mode
        let generation = presentation.generation
        Task {
            switch action {
            case .switchTerminalMode, .toggleLightPin:
                // 같은 화면에서 연달아 들어온 전환이나 닫힌 창에서 예약한 동작을 실행하지 않는다.
                guard generation == presentation.generation, mode == presentation.mode else { return }
            case .deleteTopic:
                guard connectionID == pluginClient?.connectionID, project == selectedProjectID else { return }
            case .attach, .attachURLs, .attachToTopicStart, .attachURLsToTopicStart, .sendDraft,
                 .stopAll, .compressContext, .updateSettings, .cycleModel, .cycleReasoning, .cyclePermission,
                 .sendTopicStart, .retryTopicStart, .respondApproval, .respondQuestion, .applyMention, .removeAttachment,
                 .setDraftText, .historyOlder, .historyNewer, .setTopicStartText, .applyTopicStartMention,
                 .removeTopicStartAttachment, .retryDelivery, .requestUndo, .sendCardButton:
                guard connectionID == pluginClient?.connectionID, mode == presentation.mode,
                      generation == presentation.generation, mode == .full || lightReady,
                      topic == selectedTopicID, project == selectedProjectID,
                      composer == composerGeneration else { return }
            default: break
            }
            await perform(action)
        }
    }

    private func failureText(_ succeeded: Bool) -> String? {
        succeeded ? nil : (notice ?? "실행하지 못했어요")
    }
}
