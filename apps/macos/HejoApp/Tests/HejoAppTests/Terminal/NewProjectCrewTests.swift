// HEJO v1 10단계 추가 6(갈래 D, G3m). 새 프로젝트 창의 '참여 직원' 고르기: 규칙(순수 로직), 요청 모양, 오류 문구, 폴더 미리 보기.
// 시험 이름은 `g3m_`로 시작한다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

private let agentsJSON = #"{"items":[{"profile":"mira","display_name":"Mira","role":"writer"},{"profile":"nova","display_name":"Nova","role":"researcher"},{"profile":"atlas","display_name":"Atlas","role":"developer"},{"profile":"juno","display_name":"Juno","role":"analyst"}]}"#

@Suite struct NewProjectCrewDraftTests {
    // 0명이면 만들기 비활성 + 안내 문구, 1명 이상이면 켜지고 안내가 사라진다.
    @Test func g3m_createNeedsAtLeastOneAgent() {
        var draft = NewProjectCrewDraft()
        #expect(!draft.canCreate && draft.hint == "참여할 직원을 1명 이상 골라 주세요" && draft.lead == nil)
        draft.toggle("nova")
        #expect(draft.canCreate && draft.hint == nil)
        draft.toggle("nova")
        #expect(!draft.canCreate && draft.hint == NewProjectText.noMemberHint)
    }

    // 기본 담당은 처음 고른 직원이고, 다른 직원을 더 골라도 담당은 그대로다.
    @Test func g3m_leadDefaultsToTheFirstChosenAgent() {
        var draft = NewProjectCrewDraft()
        draft.toggle("nova")
        draft.toggle("mira")
        #expect(draft.selected == ["nova", "mira"] && draft.lead == "nova")
    }

    // 담당은 고른 직원 중에서 하나만. 고르지 않은 직원은 담당이 될 수 없다.
    @Test func g3m_leadIsASingleChoiceAmongChosenAgents() {
        var draft = NewProjectCrewDraft()
        draft.toggle("nova")
        draft.toggle("mira")
        draft.setLead("mira")
        #expect(draft.lead == "mira" && !draft.isLead("nova") && draft.isLead("mira"))
        draft.setLead("atlas")
        #expect(draft.lead == "mira")
    }

    // 담당을 체크 해제하면 남은 첫 직원으로 옮겨 간다. 담당이 아닌 직원을 빼면 담당은 그대로. 마지막 직원을 빼면 담당도 없다.
    @Test func g3m_uncheckingTheLeadMovesItToTheFirstRemainingAgent() {
        var draft = NewProjectCrewDraft()
        for profile in ["nova", "mira", "atlas"] { draft.toggle(profile) }
        draft.setLead("mira")
        draft.toggle("atlas")
        #expect(draft.lead == "mira")
        draft.toggle("mira")
        #expect(draft.selected == ["nova"] && draft.lead == "nova")
        draft.toggle("nova")
        #expect(draft.selected.isEmpty && draft.lead == nil)
        draft.toggle("atlas")
        #expect(draft.lead == "atlas")
    }

    // 목록을 다시 읽었을 때 사라진 직원은 고른 것에서 빠지고 담당도 따라 옮긴다.
    @Test func g3m_pruneDropsAgentsThatVanished() {
        var draft = NewProjectCrewDraft()
        draft.toggle("nova")
        draft.toggle("mira")
        draft.prune(keeping: ["mira", "atlas"])
        #expect(draft.selected == ["mira"] && draft.lead == "mira")
    }

    // 작업 폴더 미리 보기는 이름을 입력하는 대로 바뀌고, 이름이 비었을 때만 project.
    @Test func g3m_folderPreviewFollowsTheTypedName() {
        #expect(NewProjectText.folderPreview(name: "") == "~/HEJO/project")
        #expect(NewProjectText.folderPreview(name: "   ") == "~/HEJO/project")
        #expect(NewProjectText.folderPreview(name: "랜") == "~/HEJO/랜")
        #expect(NewProjectText.folderPreview(name: "랜딩 페이지") == "~/HEJO/랜딩 페이지")
        #expect(NewProjectText.folderPreview(name: "a/b:c") == "~/HEJO/a-b-c")
    }

    // 목록은 직원 수만큼 자라다 최대 6줄 높이에서 멈춘다(넘으면 스크롤).
    @Test func g3m_listHeightStopsAtSixRows() {
        let row = NewProjectCrewLayout.rowHeight
        #expect(NewProjectCrewLayout.listHeight(rowCount: 0) == 0)
        #expect(NewProjectCrewLayout.listHeight(rowCount: 1) == row)
        #expect(NewProjectCrewLayout.listHeight(rowCount: 6) == 6 * row)
        #expect(NewProjectCrewLayout.listHeight(rowCount: 7) == 6 * row)
        #expect(NewProjectCrewLayout.listHeight(rowCount: 40) == 6 * row)
    }

    // 화면에 나가는 이름(AX).
    @Test func g3m_accessibilityNames() {
        #expect(NewProjectText.memberAccessibilityName("Mira") == "참여 직원 Mira")
        #expect(NewProjectText.leadAccessibilityName("Mira") == "Mira 담당으로 지정")
        #expect(NewProjectText.membersTitle == "참여 직원" && NewProjectText.leadTitle == "담당" && NewProjectText.createTitle == "만들기")
    }
}

@Suite @MainActor struct NewProjectCrewModelTests {
    private static let created = Fixture.project(
        "proj_new", "새 프로젝트", lead: "nova",
        members: [Fixture.member("nova", "Nova", role: "researcher"), Fixture.member("juno", "Juno", role: "analyst")], topics: 0)

    // 새 프로젝트 창: GET /agents의 모든 직원을 읽어 온다.
    @Test func g3m_loadsEveryAgentForTheList() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agentsJSON)) }
        defer { h.cleanup() }
        #expect(await waitUntil { h.model.schedules.state.phase != .loading })  // 연결 직후 예약 배지도 직원을 읽는다
        let before = h.server.sent("GET", "/agents").count
        await h.model.perform(.showOverlay(.newProject))
        guard case .success(let agents) = await h.model.loadProjectAgents() else { Issue.record("직원 목록을 읽지 못했다"); return }
        #expect(agents.map(\.profile) == ["mira", "nova", "atlas", "juno"])
        #expect(await h.model.perform(.loadProjectAgents) == nil)
        #expect(h.server.sent("GET", "/agents").count == before + 2)
    }

    // 고른 직원과 담당이 요청 본문에 그대로 들어간다(고른 순서). 만든 뒤 직원 줄에 고른 직원이 바로 보인다.
    @Test func g3m_postsChosenMembersAndLeadAndShowsThemAtOnce() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/projects", .created(Self.created))
            $0.plugin("GET", "/projects/proj_new/topics", .ok(Fixture.page([])))
        }
        defer { h.cleanup() }
        let m = h.model
        await m.perform(.projectRowAppeared("proj_b"))                 // 목록 끝(마지막 쪽)까지 불러 둔다
        #expect(await waitUntil { m.projects.items.count == 3 && !m.projects.hasMoreBelow })
        var draft = NewProjectCrewDraft()
        for profile in ["nova", "juno"] { draft.toggle(profile) }
        #expect(await m.perform(.createProject(name: "새 프로젝트", workspacePath: "", members: draft.selected, lead: draft.lead)) == nil)
        let post = h.server.sent("POST", "/projects")
        #expect(post.count == 1)
        #expect(post[0].json["name"] == .string("새 프로젝트"))
        #expect(post[0].json["members"] == .array([.string("nova"), .string("juno")]))
        #expect(post[0].json["lead"] == .string("nova"))
        #expect(post[0].json["workspace_path"] == nil)
        #expect(await waitUntil { m.selectedProjectID == "proj_new" && m.crew.map(\.profile) == ["nova", "juno"] })
    }

    // 담당을 옮긴 뒤 만들면 옮긴 담당이 나간다.
    @Test func g3m_movedLeadIsWhatTheRequestCarries() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/projects", .created(Self.created))
            $0.plugin("GET", "/projects/proj_new/topics", .ok(Fixture.page([])))
        }
        defer { h.cleanup() }
        var draft = NewProjectCrewDraft()
        for profile in ["nova", "juno"] { draft.toggle(profile) }
        draft.toggle("nova")      // 담당 체크 해제 → juno로 이동
        #expect(await h.model.perform(.createProject(name: "새 프로젝트", members: draft.selected, lead: draft.lead)) == nil)
        let post = h.server.sent("POST", "/projects")[0]
        #expect(post.json["members"] == .array([.string("juno")]) && post.json["lead"] == .string("juno"))
    }

    // 0명이면 요청을 보내지 않고 안내 문구를 돌려준다.
    @Test func g3m_noAgentsSendsNothing() async {
        let h = await TerminalHarness.make { $0.plugin("POST", "/projects", .created(Self.created)) }
        defer { h.cleanup() }
        let text = await h.model.perform(.createProject(name: "새 프로젝트", members: [], lead: nil))
        #expect(text == "참여할 직원을 1명 이상 골라 주세요")
        #expect(h.server.sent("POST", "/projects").isEmpty)
    }

    // 404 profile_not_found·422 not_a_member는 문구로 보여 주고 프로젝트를 추가하지 않는다.
    @Test func g3m_serverErrorsBecomeSentences() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let before = m.projects.items.count
        h.server.plugin("POST", "/projects", .error(404, code: "profile_not_found", message: "없는 직원", details: #"{"profile":"ghost"}"#))
        #expect(await m.perform(.createProject(name: "새 프로젝트", members: ["ghost"], lead: "ghost")) == NewProjectText.profileNotFound)
        h.server.plugin("POST", "/projects", .error(422, code: "not_a_member", message: "멤버 아님", details: #"{"profiles":["atlas"]}"#))
        #expect(await m.perform(.createProject(name: "새 프로젝트", members: ["nova"], lead: "atlas")) == NewProjectText.leadNotMember)
        #expect(m.projects.items.count == before)
        #expect(h.server.sent("POST", "/projects").count == 2)
    }

    // 직원 목록을 못 읽으면 문구를 돌려준다.
    @Test func g3m_agentListFailureIsReported() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .error(500, code: "internal", message: "서버 오류")) }
        defer { h.cleanup() }
        #expect(await h.model.perform(.loadProjectAgents) != nil)
    }
}
