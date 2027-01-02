import Foundation
import HejoCore
import Observation

struct HeadDevRoomIdentity: Equatable {
    let jobID: String
    let leadTopicID: String
    let lead: String

    init(_ link: DevLink) {
        jobID = link.jobID
        leadTopicID = link.topicID
        lead = link.lead
    }
}

/// 헤드 채팅 전용 개발실 모델. 앞면의 개발실 창과 뒷면이 함께 쓰고, 선택은 헤드 주제와 짝인 작업에 고정한다.
/// AI 개발실 화면의 인스턴스와는 선택·초안·담당을 나누지 않는다(두 화면이 같은 것은 서버가 같기 때문이다).
@MainActor @Observable
final class HeadDevSession {
    let workspace: StudioWorkspaceModel
    private var target: DevLink?
    /// 지금 서버를 가리키는 값. 개발실 화면과 같은 값(설정의 서버 세대)이다.
    @ObservationIgnored private let server: @MainActor () -> String
    /// 직원 목록(팀장 이름용). 받지 못하면 빈 목록이다.
    @ObservationIgnored private let roster: @MainActor () async -> [SettingsAgentSummary]
    @ObservationIgnored private let interval: Duration
    /// 직원 목록을 받아 둔 서버. 서버가 바뀌면 다시 받는다.
    @ObservationIgnored private var rosterServer: String?
    @ObservationIgnored private var attachedServer: String?
    @ObservationIgnored private var scope = UUID()
    @ObservationIgnored private var reading: (scope: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var runningScope: UUID?
    @ObservationIgnored private var discarded = false

    /// runner는 앱 전체에 하나이고 화면 모델이 그 refresh를 가져가므로 여기서는 두지 않는다. 결정 알림은 개발실 쪽에서만 낸다.
    init(client: any StudioSessionClient, server: @escaping @MainActor () -> String,
         roster: @escaping @MainActor () async -> [SettingsAgentSummary] = { [] }, interval: Duration = .seconds(3)) {
        workspace = StudioWorkspaceModel(client: client, runner: nil, notifier: StudioSilentAttentionNotifier(),
                                         inbox: StudioDevRoomInbox())
        self.server = server
        self.roster = roster
        self.interval = interval
    }

    /// 설정 문맥이 없으면 nil. 직원 목록은 설정 모델을 거치지 않고 터미널 연결로 읽는다:
    /// 설정 화면을 연 적이 없어도 이름이 나오고, 설정 화면의 선택·편집 상태를 건드리지 않는다.
    static func make(for model: TerminalModel) -> HeadDevSession? {
        guard let settings = model.navigation.context?.agents else { return nil }
        return HeadDevSession(
            client: SettingsStudioSessionClient(model: settings),
            server: { settings.studioServerGeneration.uuidString },
            roster: { [weak model] in
                guard case .success(let agents)? = await model?.loadProjectAgents() else { return [] }
                return agents.map { SettingsAgentSummary(profile: $0.profile, displayName: $0.displayName) }
            })
    }

    /// 짝인 작업에 맞춘다. 이미 맞춰진 작업이면 서버를 부르지 않는다.
    /// 떠났다 돌아온 연결은 그동안 갱신을 멈췄으므로 한 번 바로 갱신한다(다음 주기까지 옛 카드를 보이지 않게).
    func attach(_ link: DevLink) async {
        guard !discarded, !Task.isCancelled else { return }
        let identity = HeadDevRoomIdentity(link)
        if let target, HeadDevRoomIdentity(target) != identity {
            discard()
            return
        }
        let returning = target != nil && !workspace.visible
        let currentServer = server()
        if attachedServer != currentServer {
            if target != nil { workspace.dropWork() }
            workspace.agents = []
            rosterServer = nil
            scope = UUID()
        }
        workspace.bindRoom(to: identity)
        attachedServer = currentServer
        target = link
        workspace.visible = true
        await update(scope, polling: returning)
    }

    /// 주기 갱신. 부른 쪽의 작업이 취소되면 하던 한 번만 마치고 끝난다.
    func run() async {
        let current = scope
        guard target != nil, isCurrent(current), runningScope != current else { return }
        runningScope = current
        defer { if runningScope == current { runningScope = nil } }
        while isCurrent(current), !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            await update(current, polling: true)
        }
    }

    /// 화면에서 내린다. 초안과 고른 탭은 보존하고 이 노출에서 시작한 조회는 화면에 반영하지 않는다.
    func detach() {
        guard workspace.visible else { return }
        scope = UUID()
        workspace.visible = false
    }

    /// 짝 해제·연결 초기화·퇴출 이후에는 화면에 남은 참조로 다시 열 수 없다.
    func discard() {
        discarded = true
        detach()
        target = nil
        workspace.dropWork()
        workspace.agents = []
    }

    /// 팀장 표시 이름. 아직 모르면 프로필이다.
    var leadName: String { target.map { workspace.leadName($0.lead) } ?? "" }

    private func isCurrent(_ token: UUID) -> Bool {
        !discarded && workspace.visible && scope == token
    }

    /// 같은 노출의 호출은 조회에 합류한다. 새 노출은 앞선 조회가 종료된 뒤 시작한다.
    private func update(_ token: UUID, polling: Bool) async {
        while isCurrent(token), let reading {
            await reading.task.value
            if reading.scope == token { return }
            guard !Task.isCancelled else { return }
        }
        guard isCurrent(token), let target else { return }
        let currentServer = server()
        let task = Task {
            defer { reading = nil }
            guard isCurrent(token) else { return }
            attachedServer = currentServer
            if workspace.developer != target.lead || workspace.server != currentServer {
                await workspace.configure(developer: target.lead, server: currentServer)
            } else if workspace.selectedID != target.jobID {
                await workspace.reload()
            } else if polling {
                await workspace.tick()
            }
            guard isCurrent(token), rosterServer != currentServer, server() == currentServer else { return }
            let agents = await roster()
            guard isCurrent(token), !agents.isEmpty, server() == currentServer else { return }
            workspace.agents = agents
            rosterServer = currentServer
        }
        reading = (token, task)
        await task.value
    }
}
