// HEJO v1 7단계 신규(갈래 S). 직원 탭(S18–S20)과 안전 탭(S21·S22). 설정은 그 직원의 Hermes 프로필 설정에 저장된다
// (Slack·Discord 같은 다른 경로에도 적용된다). 바꾼 뒤에는 서버에서 다시 읽어 화면 값을 정한다.
import Foundation
import HejoCore

enum AgentSettingsText {
    static let otherPathsNotice = "이 설정은 Hermes 프로필에 저장되어 Slack·Discord 같은 다른 경로에도 똑같이 적용돼요."
    static let modelNotClearableNotice = "모델은 직원(프로필)의 설정이라 기본으로 되돌릴 수 없어요. 다른 모델을 골라 바꿔 주세요."
    static let offWarningTitle = "승인 없이 실행할까요?"
    static let offWarningMessage = "off로 바꾸면 이 직원은 위험한 명령도 묻지 않고 실행해요. Slack·Discord 같은 다른 경로에서도 마찬가지예요."
    static let formatGuideTitle = "서식 안내"
    static let formatGuideNote = "켜면 이 직원이 대화 첫 답에서 HEJO 서식 규칙을 안내받아요(HEJO에만 저장·적용되고, 고객에게 보내는 글에는 쓰지 않아요)"
    static let formatGuideFollowing = "앱 공통 설정을 따르는 중"
    static let formatGuideFollowCommon = "공통 설정 따르기"
    /// 접근성 식별자(AX 스모크가 찾는다).
    static let formatGuideIdentifier = "settings.agents.formatGuide"
    static let formatGuideFollowCommonIdentifier = "settings.agents.formatGuide.followCommon"
    static let grantsNote = "‘이 직원은 항상’으로 허용한 연결 도구예요. 취소하면 다음 요청부터 다시 물어요."
    static let grantsEmpty = "항상 허용한 도구가 없어요. 승인 카드에서 ‘이 직원은 항상’을 누르면 여기에 보여요."
    static let grantsUnsupported = "서버의 hejo_app 플러그인이 이 목록을 아직 몰라요. 플러그인을 업데이트하면 볼 수 있어요."
}

@MainActor
final class AgentSettingsModel: ObservableObject {
    enum ModelOptionsState: Equatable {
        case idle, loading, loaded, failed(String)
    }

    /// '이 직원은 항상'으로 준 허용 목록. 읽지 못해도 설정의 나머지는 그대로 쓴다.
    enum GrantsState: Equatable {
        case loading, loaded([AgentGrant]), unsupported, failed(String)
    }

    private let api: any SettingsServerAPI
    let confirmation: any ConfirmationPrompting
    private let center: NotificationCenter

    /// 담당 배정의 기준은 이 서버에서 마지막으로 확인한 목록이다. 조회 실패는 직원 삭제가 아니다.
    @Published private(set) var confirmedAgents: [SettingsAgentSummary] = []
    @Published private var listFailed = false
    /// 조회에 실패하면 직원 설정은 편집할 수 없고 목록을 다시 읽을 수 있다.
    var agents: [SettingsAgentSummary] { listFailed ? [] : confirmedAgents }
    @Published private(set) var profile: String?
    @Published private(set) var config: SettingsAgentConfig?
    @Published private(set) var modelOptions: ModelOptions?
    @Published private(set) var modelOptionsState: ModelOptionsState = .idle
    @Published private(set) var message: String?
    @Published private(set) var busy = false
    @Published private(set) var grants: GrantsState = .loading
    /// 허용을 취소하지 못한 까닭. 목록 바로 아래에 보인다.
    @Published private(set) var grantsMessage: String?
    private var grantsRequest = UUID()

    /// 이 Mac의 승인 열쇠. 없으면 승인이 필요한 변경을 보내지 않는다.
    let studioSigner: StudioConsentSigner?
    /// 이 Mac을 승인 기기로 등록하는 화면을 연다. `App/`가 잇는다. 시트가 떠 있으면 열리지 않으므로 닫은 뒤에 부른다.
    var openStudioDevices: @MainActor () -> Void = {}

    init(api: any SettingsServerAPI, confirmation: any ConfirmationPrompting,
         center: NotificationCenter = .default, studioSigner: StudioConsentSigner? = nil) {
        self.api = api
        self.confirmation = confirmation
        self.center = center
        self.studioSigner = studioSigner
    }

    var studioPreferences = ChatPreferences()
    @Published var studioAssignment = StudioAssignment()
    @Published var studioServerGeneration = UUID()
    let studioInbox = StudioDevRoomInbox()
    private var retainedWorkspace: StudioWorkspaceModel?

    /// 설정 탭·채팅·창 너비가 바뀌어도 같은 개발실의 미전송 글과 사진을 유지한다.
    func studioWorkspace(client: any StudioSessionClient, runner: StudioDevelopmentRunner?) -> StudioWorkspaceModel {
        if let retainedWorkspace { return retainedWorkspace }
        let workspace = StudioWorkspaceModel(client: client, runner: runner, notifier: StudioSystemAttentionNotifier(),
                                             inbox: studioInbox)
        workspace.windowSeen = { StudioSystemAttentionNotifier.windowSeen() }
        retainedWorkspace = workspace
        return workspace
    }

    func reconcileStudioAssignment(lead: StudioLeadCandidate) {
        studioAssignment.reconcile(serverID: studioServerGeneration.uuidString,
                                   profiles: confirmedAgents.map(\.profile), preferred: profile, lead: lead)
    }

    func dropStudioWork() {
        confirmedAgents = []
        listFailed = false
        resetSelection(nil)
        studioAssignment.reconcile(serverID: nil, profiles: [], preferred: nil)
        retainedWorkspace?.agents = []
        studioInbox.clear()
        retainedWorkspace?.dropWork()
    }

    private var pinnedServer: String?
    private var assignmentValid: () -> Bool = { true }

    func studioClient() async -> PluginClient? {
        let client = await (api as? PluginSettingsAPI)?.plugin()
        guard assignmentValid(), pinnedServer == nil || client?.studioServerID == pinnedServer else { return nil }
        return client
    }

    /// 개발실의 검색과 등록은 왼쪽 설정 선택을 변경하지 않는다.
    func studioAgent(_ name: String, server: String) -> AgentSettingsModel? {
        guard !server.isEmpty, studioAssignment.profile == name,
              agents.contains(where: { $0.profile == name }) else { return nil }
        let agent = AgentSettingsModel(api: api, confirmation: confirmation, studioSigner: studioSigner)
        agent.openStudioDevices = openStudioDevices
        agent.pinnedServer = server
        agent.profile = name
        let generation = studioAssignment.generation
        let serverGeneration = studioServerGeneration
        agent.assignmentValid = { [weak self] in
            guard let self else { return false }
            return self.studioAssignment.generation == generation &&
                self.studioServerGeneration == serverGeneration &&
                self.agents.contains(where: { $0.profile == name })
        }
        return agent
    }

    func studioDefaults() async -> AgentConfig? {
        guard let profile, let client = await studioClient(),
              let config = try? await client.agentConfig(profile: profile), config.profile == profile,
              await studioClient()?.studioServerID == client.studioServerID else { return nil }
        return config
    }

    @Published private(set) var selection = UUID()
    private var listRequest = UUID()
    private var modelRequest = UUID()

    func loadAgents() async {
        let request = UUID()
        listRequest = request
        let server = studioServerGeneration
        let selected = selection
        do {
            let list = try await api.agents()
            guard request == listRequest, selection == selected, server == studioServerGeneration else { return }
            confirmedAgents = list
            listFailed = false
            message = nil
            if profile == nil || !agents.contains(where: { $0.profile == profile }) { await select(agents.first?.profile) }
        } catch {
            guard request == listRequest, selection == selected, server == studioServerGeneration else { return }
            listFailed = true
            resetSelection(nil)
            message = SettingsAPIError.displayText(for: error)
        }
    }

    private func resetSelection(_ newProfile: String?) {
        selection = UUID()
        profile = newProfile
        config = nil; modelOptions = nil; message = nil
        modelOptionsState = .idle
        grantsRequest = UUID(); grants = .loading; grantsMessage = nil
    }

    func select(_ newProfile: String?) async {
        resetSelection(newProfile)
        guard let newProfile else { return }
        await reloadDefaults(newProfile)
    }

    private func reloadDefaults(_ profile: String) async {
        let token = selection
        await reread(profile)
        guard token == selection, config != nil else { return }
        await reloadModelOptions(profile)
    }

    /// 구독 확인이 첫 조회보다 늦게 끝날 수 있다. 같은 직원의 이전 응답도 새 목록을 덮지 않게 한다.
    private func reloadModelOptions(_ profile: String) async {
        let token = selection, request = UUID()
        modelRequest = request
        modelOptionsState = .loading
        do {
            let options = try await api.modelOptions(profile: profile)
            guard token == selection, request == modelRequest else { return }
            modelOptions = options
            modelOptionsState = .loaded
        } catch {
            guard token == selection, request == modelRequest else { return }
            modelOptionsState = .failed(SettingsAPIError.displayText(for: error))
        }
    }

    /// 직원 설정 화면이 열릴 때마다 부른다. 보던 직원은 그대로 두고 값만 다시 읽어, 다른 곳(스킬 장터 등)에서 바뀐 것이 보이게 한다.
    func refreshOnOpen() async {
        let shown = config == nil ? nil : profile
        await loadAgents()
        guard let profile, message == nil else { return }
        if config == nil {
            await select(profile)
        } else if profile == shown {
            await reloadDefaults(profile)
        }
    }

    /// 서버에서 다시 읽어 화면 값을 맞춘다.
    private func reread(_ profile: String) async {
        guard self.profile == profile else { return }
        let token = selection
        do {
            let value = try await api.agentConfig(profile: profile)
            if token == selection { config = value }
        } catch {
            if token == selection { message = SettingsAPIError.displayText(for: error) }
        }
    }

    // MARK: S18 모델 · S19 추론 · S21 승인 모드 · S22 시간 제한

    func setModel(_ ref: AgentModelRef) async {
        let saved = await apply(SettingsAgentConfigUpdate(model: ref)) { $0.model == ref }
        if saved, let profile { await reloadModelOptions(profile) }
    }

    // 모델 '되돌리기'는 없다(B1): 모델은 프로필 설정 자체라 되돌릴 대상이 없고, 모델을 null로 보내는 경로도 타입에 없다.

    /// 추론을 프로필 기본으로 되돌린다(서버에 명시적 `null`). 서버가 받지 않는 것으로 정해진 프로필(`reasoningClearable == false`)에는 보내지 않는다.
    func clearReasoning() async {
        guard config?.reasoningClearable ?? true else { return }
        _ = await apply(SettingsAgentConfigUpdate(reasoning: .clear)) { $0.reasoning == nil }
    }

    func setReasoning(_ value: String) async {
        if value.isEmpty { return }  // 빈 문자열은 보내지 않는다(서버 400). 되돌리기는 clearReasoning()만.
        guard ReasoningChoices.all.contains(value) else { message = "허용되지 않는 추론 단계예요."; return }
        _ = await apply(SettingsAgentConfigUpdate(reasoning: .set(value))) { $0.reasoning == value }
    }

    /// `off`는 먼저 확인 질문을 띄우고, 허락하지 않으면 아무것도 보내지 않는다.
    func setApprovalMode(_ mode: SettingsApprovalMode) async {
        if mode == .off {
            let ok = await confirmation.confirm(
                title: AgentSettingsText.offWarningTitle, message: AgentSettingsText.offWarningMessage, confirmTitle: "off로 바꾸기")
            guard ok else { if let profile { await reread(profile) }; return }
        }
        _ = await apply(SettingsAgentConfigUpdate(approvalMode: mode), preConfirmed: mode == .off) { $0.approvals.mode == mode }
    }

    /// 입력 글을 정수·범위로 검사한다. 잘못되면 보내지 않고 `false`.
    @discardableResult
    func setApprovalTimeout(_ text: String) async -> Bool {
        guard let seconds = ApprovalTimeoutRule.parse(text) else { message = "승인 시간 제한은 \(ApprovalTimeoutRule.hint)여야 해요."; return false }
        return await apply(SettingsAgentConfigUpdate(approvalTimeout: seconds)) { $0.approvals.timeout == seconds }
    }

    /// 질문 대기 시간. 제한 없음(0)을 고치지 않고 저장하면 보내지 않는다(서버는 0을 쓰기로 받지 않는다).
    @discardableResult
    func setQuestionTimeout(_ text: String) async -> Bool {
        if config?.approvals.questionTimeout == 0, ["", "0"].contains(text.trimmingCharacters(in: .whitespaces)) {
            message = nil
            return true
        }
        guard let seconds = QuestionTimeoutRule.parse(text) else { message = "질문 대기 시간은 \(QuestionTimeoutRule.hint)여야 해요."; return false }
        return await apply(SettingsAgentConfigUpdate(questionTimeout: seconds)) { $0.approvals.questionTimeout == seconds }
    }

    // MARK: 직원 단위 허용

    /// 허용 목록을 읽는다. 결과는 `grants`에만 남기고 `message`·`busy`는 건드리지 않는다.
    func loadGrants() async {
        guard let profile else { return }
        let request = UUID()
        grantsRequest = request
        grants = .loading
        grantsMessage = nil
        let result: GrantsState
        do {
            result = try await api.agentGrants(profile: profile).map { .loaded($0) } ?? .unsupported
        } catch {
            result = .failed(SettingsAPIError.displayText(for: error))
        }
        // 화면을 떠나 취소된 읽기는 실패로 보이지 않는다. 다시 열면 새로 읽는다.
        guard request == grantsRequest, !Task.isCancelled else { return }
        grants = result
    }

    /// 허용 하나를 취소하고 서버가 준 남은 목록으로 바꾼다. 실패하면 목록을 그대로 두고 알린다.
    func removeGrant(_ id: String) async {
        guard let profile else { return }
        let token = selection
        let server = studioServerGeneration
        grantsMessage = nil
        do {
            let rest = try await api.deleteAgentGrant(profile: profile, id: id)
            guard token == selection, server == studioServerGeneration else { return }
            grantsRequest = UUID()  // 취소 전 목록을 들고 늦게 온 읽기를 버린다.
            grants = .loaded(rest)
        } catch {
            guard token == selection, server == studioServerGeneration else { return }
            grantsMessage = "허용을 취소하지 못했어요. \(SettingsAPIError.displayText(for: error))"
        }
    }

    /// 보내고, 확인 요구(409)면 질문한 뒤 `confirm: true`로 다시 보내고, 끝나면 다시 읽어 `expected`가 맞는지 본다.
    private func apply(_ update: SettingsAgentConfigUpdate, preConfirmed: Bool = false, expected: (SettingsAgentConfig) -> Bool) async -> Bool {
        guard let profile, !update.isEmpty else { return false }
        let token = selection
        busy = true; defer { busy = false }
        do {
            do {
                _ = try await api.updateAgentConfig(profile: profile, update: update, confirm: preConfirmed)
            } catch SettingsAPIError.confirmationRequired(let question) {
                guard token == selection else { return false }
                let ok = await confirmation.confirm(title: "확인이 필요해요", message: question, confirmTitle: "계속")
                guard token == selection else { return false }
                guard ok else { message = nil; await reread(profile); return false }
                _ = try await api.updateAgentConfig(profile: profile, update: update, confirm: true)
            }
            center.post(name: .hejoAgentConfigDidChange, object: nil,
                        userInfo: [AgentConfigChangeNotice.profileKey: profile])
            let fresh = try await api.agentConfig(profile: profile)
            guard token == selection else { return false }
            config = fresh
            guard expected(fresh) else { message = "서버에 저장했지만 값이 그대로예요. 다시 확인해 주세요."; return false }
            message = nil
            return true
        } catch {
            guard token == selection else { return false }
            message = SettingsAPIError.displayText(for: error)
            await reread(profile)
            return false
        }
    }

    // MARK: 서식 안내(직원별)

    /// 이 직원의 서식 안내 값을 저장한다(`format_guide: true|false`). 이후 앱 공통 설정과 무관하게 이 값이 쓰인다.
    func setFormatGuide(_ on: Bool) async {
        _ = await apply(SettingsAgentConfigUpdate(formatGuide: .set(on))) { $0.formatGuide == on && $0.formatGuideSet }
    }

    /// 이 직원의 서식 안내 값을 지워 앱 공통 설정을 따르게 한다(`format_guide: null`).
    func followCommonFormatGuide() async {
        _ = await apply(SettingsAgentConfigUpdate(formatGuide: .clear)) { !$0.formatGuideSet }
    }

    // MARK: S20 툴셋·스킬

    func setToolset(_ name: String, enabled: Bool) async {
        guard let profile else { return }
        do {
            try await api.setToolset(profile: profile, name: name, enabled: enabled)
            message = nil
        } catch { message = SettingsAPIError.displayText(for: error) }
        await reread(profile)
    }

    func setSkill(_ name: String, enabled: Bool) async {
        guard let profile else { return }
        do {
            try await api.setSkill(profile: profile, name: name, enabled: enabled)
            message = nil
        } catch { message = SettingsAPIError.displayText(for: error) }
        await reread(profile)
    }
}
