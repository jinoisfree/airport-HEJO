// HEJO v1 10단계 추가 4(갈래 D, C1). ＋ → '직원 입장·퇴장' 팝오버: 배치(＋는 마지막 칸), 목록, 입장·퇴장 요청 모양, 퇴장 확인, 409 안내,
// 담당·고객 채널 직원 퇴장 문구, 설정 열기 콜백, 이름표. 시험 이름은 `c1_`로 시작한다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private let agentsJSON = #"{"items":[{"profile":"mira","display_name":"Mira","role":"writer"},{"profile":"nova","display_name":"Nova","role":"researcher"},{"profile":"atlas","display_name":"Atlas","role":"developer"},{"profile":"juno","display_name":"Juno","role":"analyst"}]}"#

@Suite struct CrewFlowLayoutTests {
    typealias Flow = CrewFlowLayout
    static let width: CGFloat = 436   // 기본 창의 가운데 안쪽 너비(476 − 40)

    // 카드 폭은 3칸 폭 = (436 − 16) ÷ 3 = 140, ＋는 44×48.
    @Test func c1_cardWidthIsThreeColumnsAndPlusIs44() {
        #expect(Flow.cardWidth(in: Self.width) == 140)
        #expect(Flow.plusWidth == 44 && Flow.cardHeight == 48)
    }

    // 직원 1명: ＋는 그 카드 바로 오른쪽.
    @Test func c1_plusIsRightNextToTheOnlyCard() {
        let r = Flow.frames(cardCount: 1, width: Self.width)
        #expect(r.cards == [CGRect(x: 0, y: 0, width: 140, height: 48)])
        #expect(r.plus == CGRect(x: 148, y: 0, width: 44, height: 48))
        #expect(r.size.height == 48)
    }

    // 직원 2명: 같은 줄에 두 카드 다음 칸(296)에 ＋가 들어간다(296 + 44 ≤ 436).
    @Test func c1_plusFollowsTwoCardsOnTheSameRow() {
        let r = Flow.frames(cardCount: 2, width: Self.width)
        #expect(r.plus == CGRect(x: 296, y: 0, width: 44, height: 48))
        #expect(r.size.height == 48)
    }

    // 직원 3명: 줄이 차서 ＋는 다음 줄 처음 칸으로 넘어간다.
    @Test func c1_plusWrapsWhenTheRowIsFull() {
        let r = Flow.frames(cardCount: 3, width: Self.width)
        #expect(r.cards.map(\.minX) == [0, 148, 296] && r.cards.allSatisfy { $0.minY == 0 })
        #expect(r.plus == CGRect(x: 0, y: 56, width: 44, height: 48))
        #expect(r.size.height == 104)
    }

    // 직원 4명: 둘째 줄의 첫 카드 바로 오른쪽에 ＋.
    @Test func c1_plusFollowsTheFourthCardOnTheSecondRow() {
        let r = Flow.frames(cardCount: 4, width: Self.width)
        #expect(r.cards[3] == CGRect(x: 0, y: 56, width: 140, height: 48))
        #expect(r.plus == CGRect(x: 148, y: 56, width: 44, height: 48))
        #expect(r.plus.minX == r.cards[3].maxX + Flow.spacing && r.plus.minY == r.cards[3].minY)
        #expect(r.size.height == 104)
        // 직원이 없으면 ＋만 첫 칸에.
        #expect(Flow.frames(cardCount: 0, width: Self.width).plus == CGRect(x: 0, y: 0, width: 44, height: 48))
        // 7명: 셋째 줄에서 ＋가 첫 카드 옆.
        let seven = Flow.frames(cardCount: 7, width: Self.width)
        #expect(seven.plus.minY == 112 && seven.plus.minX == 148)
    }

    // 최소 가운데 너비의 직원 줄 안쪽 너비(384)에서도 같은 규칙이고 카드는 최소 카드 너비(104) 이상이다.
    @Test func c1_flowAtTheMinimumCenterWidthKeepsCardsReadable() {
        let inner = TerminalColumnLayout.centerMinimum - CenterMetrics.cardPadding * 2
        #expect(Flow.cardWidth(in: inner) >= CenterMetrics.crewCardMinimum)
        for count in [1, 3, 4, 6] {
            let r = Flow.frames(cardCount: count, width: inner)
            #expect(r.cards.allSatisfy { $0.maxX <= inner + 0.001 } && r.plus.maxX <= inner + 0.001)
        }
    }
}

@Suite @MainActor struct CrewManagerTests {
    private static func project(members: [String], lead: String? = "atlas") -> String {
        Fixture.project("proj_a", "랜딩 페이지", lead: lead, members: members)
    }
    private static let mira = Fixture.member("mira", "Mira", role: "writer")
    private static let nova = Fixture.member("nova", "Nova", role: "researcher")
    private static let atlas = Fixture.member("atlas", "Atlas")
    private static let juno = Fixture.member("juno", "Juno", role: "analyst")

    // 실제 배치(`CrewFlow` 레이아웃)가 순수 계산과 같은 높이를 낸다(카드 1·3·4명 + ＋).
    @Test func c1_crewFlowLayoutAppliesThePureFrames() {
        for (count, expected) in [(1, 48.0), (3, 104.0), (4, 104.0)] as [(Int, CGFloat)] {
            let view = CrewFlow {
                ForEach(0..<count, id: \.self) { _ in Color.red.frame(maxWidth: .infinity, maxHeight: .infinity) }
                Color.blue
            }
            #expect(ViewProbe.fittingHeight(of: view, width: 436) == expected, "카드 \(count)명")
        }
    }

    // ＋ → 팝오버: GET /agents로 Hermes의 모든 직원을 읽는다(프로젝트에 없는 직원 포함).
    @Test func c1_plusLoadsEveryAgentFromHermes() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agentsJSON)) }
        defer { h.cleanup() }
        let m = h.model
        #expect(m.crewManager == nil)
        #expect(await waitUntil { m.schedules.state.phase != .loading })  // 연결 직후 예약 배지도 직원을 읽는다
        let before = h.server.sent("GET", "/agents").count
        await m.perform(.showCrewManager)
        #expect(h.server.sent("GET", "/agents").count == before + 1)
        guard case .loaded(let agents)? = m.crewManager?.phase else { Issue.record("목록을 읽지 못했다"); return }
        #expect(agents.map(\.profile) == ["mira", "nova", "atlas", "juno"])
        // 이 프로젝트 멤버는 mira·nova·atlas, juno는 밖이다.
        let inside = Set(m.crew.map(\.profile))
        #expect(agents.filter { inside.contains($0.profile) }.count == 3)
        await m.perform(.dismissCrewManager)
        #expect(m.crewManager == nil)
    }

    // 목록을 못 읽으면 안내만 남기고 팝오버는 열려 있다.
    @Test func c1_agentListFailureIsShown() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .error(500, code: "internal", message: "서버 오류")) }
        defer { h.cleanup() }
        await h.model.perform(.showCrewManager)
        guard case .failed(let text)? = h.model.crewManager?.phase else { Issue.record("실패가 기록되지 않았다"); return }
        #expect(!text.isEmpty)
        #expect(h.model.crewManager != nil)
    }

    // 입장: POST /projects/proj_a/members {profiles:[juno]} → 직원 줄에 바로 반영.
    @Test func c1_enterPostsProfilesAndAddsTheCard() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/agents", .ok(agentsJSON))
            $0.plugin("POST", "/projects/proj_a/members", .ok(Self.project(members: Fixture.defaultMembers + [Self.juno])))
        }
        defer { h.cleanup() }
        let m = h.model
        await m.perform(.showCrewManager)
        #expect(await m.perform(.addMember(profile: "juno")) == nil)
        let post = h.server.sent("POST", "/projects/proj_a/members")
        #expect(post.count == 1)
        #expect(post[0].json["profiles"] == .array([.string("juno")]))
        #expect(await waitUntil { m.crew.map(\.profile) == ["mira", "nova", "atlas", "juno"] })
        #expect(m.crewManager?.busy.isEmpty == true && m.crewManager?.message == nil)
    }

    // 퇴장: 단추는 확인 단계로만 가고 요청을 보내지 않는다. 확인하면 DELETE /projects/proj_a/members/nova, 직원 줄에서 빠진다.
    @Test func c1_leaveAsksForConfirmationThenDeletes() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/agents", .ok(agentsJSON))
            $0.plugin("DELETE", "/projects/proj_a/members/nova", .ok(Self.project(members: [Self.mira, Self.atlas])))
        }
        defer { h.cleanup() }
        let m = h.model
        await m.perform(.showCrewManager)
        await m.perform(.askRemoveMember(profile: "nova"))
        #expect(m.crewManager?.pendingRemoval == "nova")
        #expect(h.server.sent("DELETE", "/projects/proj_a/members/nova").isEmpty)
        // 취소하면 아무 일도 없다.
        await m.perform(.cancelRemoveMember)
        #expect(m.crewManager?.pendingRemoval == nil && h.server.sent("DELETE", "/projects/proj_a/members/nova").isEmpty)
        await m.perform(.askRemoveMember(profile: "nova"))
        #expect(await m.perform(.removeMember(profile: "nova")) == nil)
        #expect(h.server.sent("DELETE", "/projects/proj_a/members/nova").count == 1)
        #expect(await waitUntil { m.crew.map(\.profile) == ["mira", "atlas"] })
        #expect(m.crewManager?.pendingRemoval == nil && m.crewManager?.message == nil)
    }

    // 409 member_busy: 안내 문구를 보이고 직원 줄은 그대로다.
    @Test func c1_leaveWhileWorkingShowsTheBusyGuidance() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/agents", .ok(agentsJSON))
            $0.plugin("DELETE", "/projects/proj_a/members/atlas", .error(409, code: "member_busy", message: "진행 중"))
        }
        defer { h.cleanup() }
        let m = h.model
        await m.perform(.showCrewManager)
        await m.perform(.askRemoveMember(profile: "atlas"))
        let result = await m.perform(.removeMember(profile: "atlas"))
        #expect(CrewManagerText.memberBusy == "지금 일하는 중이라 뺄 수 없어요(답이 끝나면 다시)")
        #expect(result == CrewManagerText.memberBusy)
        #expect(m.crewManager?.message == CrewManagerText.memberBusy)
        #expect(m.crewManager?.pendingRemoval == nil && m.crewManager?.busy.isEmpty == true)
        #expect(m.crew.map(\.profile) == ["mira", "nova", "atlas"])
    }

    // 퇴장 확인 문구: 보통은 기본 문장, 담당이면 '담당이 비게 돼요', 고객 채널 직원이면 '고객 채널도 꺼져요'(둘 다 해당하면 둘 다).
    @Test func c1_leaveConfirmationMentionsLeadAndCustomerChannel() async throws {
        let plain = CrewManagerText.leaveConfirmMessage(name: "Nova", isLead: false, hasCustomerChannel: false)
        #expect(plain == "Nova 님을 이 프로젝트에서 빼요. 직원 자체는 지워지지 않아요.")
        let lead = CrewManagerText.leaveConfirmMessage(name: "Atlas", isLead: true, hasCustomerChannel: false)
        #expect(lead.hasSuffix(" 담당이 비게 돼요.") && !lead.contains("고객 채널"))
        let channel = CrewManagerText.leaveConfirmMessage(name: "Nova", isLead: false, hasCustomerChannel: true)
        #expect(channel.hasSuffix(" 고객 채널도 꺼져요.") && !channel.contains("담당이"))
        let both = CrewManagerText.leaveConfirmMessage(name: "Atlas", isLead: true, hasCustomerChannel: true)
        #expect(both.contains("담당이 비게 돼요.") && both.contains("고객 채널도 꺼져요."))
        // 실제 프로젝트(담당 atlas, 고객 채널 atlas)에서 문구가 고른다.
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects", .ok(Fixture.page([Fixture.projectWithChannel("proj_a", "랜딩 페이지", profile: "atlas", sources: ["instagram"])])))
        }
        defer { h.cleanup() }
        let project = try #require(h.model.selectedProject)
        #expect(project.leadProfile == "atlas" && project.customerChannel?.profile == "atlas")
        let atlasText = CrewManagerText.leaveConfirmMessage(profile: "atlas", name: "Atlas", in: project)
        #expect(atlasText.contains("담당이 비게 돼요.") && atlasText.contains("고객 채널도 꺼져요."))
        let novaText = CrewManagerText.leaveConfirmMessage(profile: "nova", name: "Nova", in: project)
        #expect(novaText == plain)
    }

    // 팝오버 맨 아래 링크: 팝오버를 닫고 설정 창 직원 탭("agents")을 열어 달라고 콜백을 부른다.
    @Test func c1_hireLinkAsksTheAppToOpenTheAgentsSettingsTab() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agentsJSON)) }
        defer { h.cleanup() }
        let m = h.model
        var opened: [String] = []
        m.onOpenSettings = { opened.append($0) }
        await m.perform(.showCrewManager)
        await m.perform(.openAgentSettings)
        #expect(opened == ["agents"] && m.crewManager == nil)
        // 콜백이 없어도 팝오버만 닫히고 아무 일도 없다.
        m.onOpenSettings = nil
        await m.perform(.showCrewManager)
        await m.perform(.openAgentSettings)
        #expect(m.crewManager == nil)
    }

    // 프로젝트를 바꾸면 팝오버가 닫힌다.
    @Test func c1_switchingProjectClosesThePopover() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agentsJSON)) }
        defer { h.cleanup() }
        await h.model.perform(.showCrewManager)
        #expect(h.model.crewManager != nil)
        await h.model.perform(.selectProject("proj_b"))
        #expect(h.model.crewManager == nil)
    }

    // 접근성 이름: ＋ '직원 입장·퇴장', 팝오버 제목, 행 단추 '입장'·'퇴장', 확인 단추, 맨 아래 링크. 고용 오버레이는 터미널에 없다.
    // (접근성 트리는 창 없는 호스팅 뷰에서 만들어지지 않아 상수와 소스로 확인하고, 실제 AXPress는 scripts/ui-smoke가 확인한다.)
    @Test func c1_accessibilityNamesAndNoHireOverlay() throws {
        #expect(CrewManagerText.plusAccessibilityName == "직원 입장·퇴장" && CrewManagerText.title == "직원 입장·퇴장")
        #expect(CrewManagerText.enterTitle == "입장" && CrewManagerText.leaveTitle == "퇴장" && CrewManagerText.confirmLeaveTitle == "퇴장 확인")
        #expect(CrewManagerText.hireLinkTitle == "새 직원 고용은 설정 › 직원에서")
        let center = try SourceFiles.terminalView("CenterView.swift")
        #expect(center.contains(".accessibilityLabel(CrewManagerText.plusAccessibilityName)"))
        #expect(center.contains("model.submit(.showCrewManager)") && !center.contains(".hire"))
        let popover = try SourceFiles.terminalView("CrewManagerPopover.swift")
        #expect(popover.contains("Text(CrewManagerText.title)") && popover.contains(".accessibilityLabel(title)"))
        #expect(popover.contains(".accessibilityLabel(CrewManagerText.hireLinkTitle)") && popover.contains("model.submit(.openAgentSettings)"))
        let overlay = try SourceFiles.terminalView("OverlayHost.swift")
        #expect(!overlay.contains("HireCard") && !overlay.contains(".hire"))
    }

    // 팝오버를 실제로 그리면 제목과 네 줄이 보이고, 퇴장 확인 단계에서는 더 커진다.
    @Test func c1_popoverRendersRowsAndGrowsForConfirmation() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agentsJSON)) }
        defer { h.cleanup() }
        let m = h.model
        await m.perform(.showCrewManager)
        let before = ViewProbe.fittingHeight(of: CrewManagerPopover(model: m), width: 320, dark: false)
        #expect(before > 4 * 32, "목록이 그려지지 않았다(\(before))")
        await m.perform(.askRemoveMember(profile: "atlas"))
        let after = ViewProbe.fittingHeight(of: CrewManagerPopover(model: m), width: 320, dark: false)
        #expect(after > before + 20, "확인 단계가 보이지 않는다(\(before) → \(after))")
    }
}
