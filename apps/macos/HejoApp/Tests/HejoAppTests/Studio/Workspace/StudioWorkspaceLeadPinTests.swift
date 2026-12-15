import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 팀장 기본 담당(REQ-1)과 팀장 고정(REQ-2): T-A8 첫 배정, T-A10 고정 메뉴의 화면 모델.
@MainActor
struct StudioWorkspaceLeadPinTests {
    typealias F = StudioFixture
    private let server = UUID().uuidString
    private let agents = ["alpha", "beta", "gamma"]

    // MARK: T-A8 첫 배정

    @Test func firstAssignmentPrefersLeadAndWaitsForLookup() {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .unknown)
        #expect(state.profile == nil)                                       // 조회 전에는 다른 직원으로 먼저 배정하지 않는다
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .profile("beta"))
        #expect(state.profile == "beta")
        // 같은 서버에서는 다시 바꾸지 않는다.
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .profile("gamma"))
        #expect(state.profile == "beta")
    }

    @Test(arguments: [StudioLeadCandidate.none, .profile("ghost")])
    func noLeadOrFailedLookupUsesManagementSelection(_ lead: StudioLeadCandidate) {
        // 팀장 없음·조회 실패·이전 서버(.none), 직원 목록에 없는 팀장은 지금 규칙(관리 화면 선택)이다.
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .unknown)
        #expect(state.profile == nil)
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: lead)
        #expect(state.profile == "alpha")
    }

    @Test func leadWaitsForAgentList() {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: [], preferred: nil, lead: .profile("beta"))
        #expect(state.profile == nil)
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .profile("beta"))
        #expect(state.profile == "beta")
    }

    @Test func serverSwitchAssignsThatServersLeadAgain() {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .profile("beta"))
        #expect(state.profile == "beta")
        let next = UUID().uuidString
        state.reconcile(serverID: next, profiles: agents, preferred: "alpha", lead: .unknown)
        #expect(state.profile == nil)
        state.reconcile(serverID: next, profiles: agents, preferred: "alpha", lead: .profile("gamma"))
        #expect(state.profile == "gamma")

        // 팀장이 없는 서버로 바꾸면 지금 규칙대로 직접 고를 때까지 비어 있다.
        let third = UUID().uuidString
        state.reconcile(serverID: third, profiles: agents, preferred: "alpha", lead: .none)
        #expect(state.profile == nil)
        state.assign("alpha")
        #expect(state.profile == "alpha")
    }

    @Test func userChoiceIsKeptForThatServer() {
        var state = StudioAssignment()
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .profile("beta"))
        state.assign("gamma")
        #expect(state.profile == "gamma")
        state.reconcile(serverID: server, profiles: agents, preferred: "alpha", lead: .profile("beta"))
        state.reconcile(serverID: server, profiles: agents + ["delta"], preferred: "alpha", lead: .profile("beta"))
        #expect(state.profile == "gamma")
        // 사용자가 고른 담당이 지워지면 팀장으로 저절로 바꾸지 않고 다시 고르게 한다(기존 규칙).
        state.reconcile(serverID: server, profiles: ["alpha", "beta"], preferred: "alpha", lead: .profile("beta"))
        #expect(state.profile == nil)
    }

    // MARK: T-A10 개발팀장으로 고정(화면 모델)

    private func make(_ fake: FakeStudioSessionClient, lead: StudioDevLead?) async -> StudioWorkspaceModel {
        await fake.setJobs([])
        await fake.setLead(lead)
        await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    @Test func pinAsksFirstThenSendsLeadSetOnce() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, lead: F.leadPerson)
        model.requestPin("nobody")
        #expect(model.pinCandidate == nil)
        model.requestPin("helper")
        #expect(model.pinCandidate?.profile == "helper")
        #expect(await fake.count("lead_set") == 0)                           // 확인 전에는 보내지 않는다
        model.pinCandidate = nil                                             // 취소
        #expect(await fake.count("lead_set") == 0)

        #expect(StudioWorkspaceModel.pinTitle("도우미") == "개발팀장을 도우미(으)로 바꿀까요?")
        #expect(StudioWorkspaceModel.pinWarning == "이전 팀장과의 대화에서는 발주·진행 도구를 더 쓸 수 없어요.")

        let helper = StudioDevLead(profile: "helper", displayName: "도우미")
        await fake.scriptLead(.success(helper))
        model.requestPin("helper")
        let lead = await model.confirmPin("helper")
        #expect(lead == helper)
        #expect(await fake.count("lead_set") == 1)
        #expect(await fake.calls.first { $0.command == "lead_set" }?.profile == "helper")
        #expect(model.lead == helper)
        #expect(model.pinned?.lead == helper)                                // 화면이 담당을 새 팀장으로 옮기는 신호
        #expect(model.pinCandidate == nil)
    }

    @Test func pinFailureKeepsLeadAndShowsError() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, lead: F.leadPerson)
        await fake.scriptLead(.failure(F.refused))
        #expect(await model.confirmPin("helper") == nil)
        #expect(model.lead == F.leadPerson)
        #expect(model.pinned == nil)
        #expect(model.error == StudioWorkspaceModel.message(F.refused))
    }

    @Test func pinIsDisabledWhileRequestIsInFlight() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, lead: nil)
        let gate = StudioGate()
        await fake.hold("lead_set", gate)
        await fake.scriptLead(.success(StudioDevLead(profile: "other", displayName: "다른 직원")))
        let first = Task { await model.confirmPin("other") }
        #expect(await waitFor { model.leadBusy })
        model.requestPin("helper")
        #expect(model.pinCandidate == nil)                                   // 요청 중에는 고를 수 없다
        #expect(await model.confirmPin("helper") == nil)
        await gate.open()
        _ = await first.value
        #expect(await fake.count("lead_set") == 1)
        #expect(model.lead?.profile == "other")
    }

    @Test func pinWorksWithoutAssignedDeveloper() async {
        let fake = FakeStudioSessionClient()
        await fake.setLead(nil)
        let model = StudioWorkspaceModel(client: fake, makeID: { "rid" })
        model.agents = F.agents
        let other = StudioDevLead(profile: "other", displayName: "다른 직원")
        await fake.scriptLead(.success(other))
        #expect(await model.confirmPin("other") == other)                   // 팀장이 없는 서버에서 담당 없이도 지정한다
        #expect(model.pinned?.lead == other)
    }
}
