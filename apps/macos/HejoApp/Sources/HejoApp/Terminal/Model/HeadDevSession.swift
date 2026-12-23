import Foundation
import HejoCore
import Observation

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
        let returning = target != nil && !workspace.visible
        target = link
        workspace.visible = true
        await finish {
            if returning { await self.workspace.tick() }
            await self.align()
        }
    }

    /// 주기 갱신. 부른 쪽의 작업이 취소되면 하던 한 번만 마치고 끝난다.
    func run() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { break }
            await finish {
                await self.workspace.tick()
                await self.align()
            }
        }
    }

    /// 화면에서 내린다. 모델(초안·고른 탭)은 남고, 주기 갱신은 `run()`을 부른 작업의 취소로 끝난다.
    func detach() { workspace.visible = false }

    /// 팀장 표시 이름. 아직 모르면 프로필이다.
    var leadName: String { target.map { workspace.leadName($0.lead) } ?? "" }

    /// 화면이 사라져 취소돼도 보낸 조회는 끝까지 받는다. 끊으면 모델에 연결 오류 문구가 남는다.
    private func finish(_ work: @escaping @MainActor () async -> Void) async {
        await Task { await work() }.value
    }

    /// 담당·서버·선택을 짝인 작업에 맞춘다. 목록에 아직 없으면 다음 주기에 다시 본다.
    private func align() async {
        guard let target else { return }
        let current = server()
        if workspace.developer != target.lead || workspace.server != current {
            await workspace.configure(developer: target.lead, server: current)
        } else if !workspace.jobs.contains(where: { $0.jobID == target.jobID }) {
            await workspace.reload()
        }
        // 기다리는 사이 다른 헤드 주제로 옮겼으면 그쪽이 고른 작업을 그대로 둔다.
        guard self.target?.jobID == target.jobID else { return }
        await workspace.select(target.jobID)
        guard rosterServer != current else { return }
        let agents = await roster()
        guard !agents.isEmpty, server() == current else { return }
        workspace.agents = agents
        rosterServer = current
    }
}
