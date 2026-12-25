import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 실제 창에서 본 개발실의 탭 줄·보관 버튼·목록 탭·팀장 고정 표시(T-A3·A4·A8·A9·A10·A12·A13 화면 쪽).
@MainActor
@Suite(.serialized, .oneWindow) struct StudioWorkspaceTabViewTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    static let threeTabs = StudioWorkspaceTabTests.threeTabs

    // MARK: T-A12 탭 줄

    @Test func tabBarShowsTabsWithStateAndPending() async throws {
        let studio = try await StudioHost(jobs: [F.workspaceJob("w", title: "엑셀 분석 도구", tabs: Self.threeTabs)])
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.tab.s3" } }
        let nodes = studio.nodes
        #expect(nodes.contains { $0.identifier == "studio.tabs" })
        for id in ["m", "s2", "s3"] {
            #expect(nodes.contains { $0.identifier == "studio.tab." + id }, "\(id)")
        }
        #expect(nodes.contains { $0.identifier == "studio.tab.new" })
        let labels = studio.labels
        #expect(labels.contains("계획 탭"), "\(labels)")
        #expect(labels.contains("구현 탭, 실행 중"), "\(labels)")
        #expect(labels.contains("검증 탭, 결정 대기 2건"), "\(labels)")
        #expect(studio.workspace.selectedTab == "m")
    }

    @Test(arguments: [false, true])
    func noTabBarForOldServerOrSingleTab(oldServer: Bool) async throws {
        let job = oldServer ? F.paseo("p", title: "엑셀 분석 도구")
                            : F.workspaceJob("p", title: "엑셀 분석 도구", capabilities: F.paseoCapabilities + ["archive"])
        let studio = try await StudioHost(jobs: [job])
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.push" } }
        let nodes = studio.nodes
        #expect(!nodes.contains { $0.identifier == "studio.tabs" || $0.identifier.hasPrefix("studio.tab.") })
        #expect(nodes.contains { $0.identifier == "studio.push" })                   // 지금 화면 그대로
    }

    // MARK: T-A13 다른 탭 화면

    @Test func otherTabHasNoPushFlowHeaderOrSummary() async throws {
        let note = "이 서버의 Paseo에는 개발 흐름 플러그인이 없어 일반 채팅으로 진행해요"
        let job = F.workspaceJob("w", title: "엑셀 분석 도구", tabs: Self.threeTabs, flowNote: note)
        let studio = try await StudioHost(jobs: [job]) { fake in
            await fake.scriptStatus("w", .success(F.status(job, timeline: [(1, "assistant_message", "parent", "주 탭 답")],
                                                           files: ["a.py"], commits: ["abc123 주 탭 커밋"])))
            await fake.scriptTabStatus("w", tab: "s2", .success(F.tabStatus(job, tab: "s2", [
                Item(seq: 1, kind: "assistant_message", actor: "parent", summary: "답", text: "구현 탭의 답이에요"),
                Item(seq: 2, kind: "card", actor: "system", summary: "카드", card: F.card("mode-picker"))
            ], questions: [F.question("tq")])))
        }
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.flow.note" } }
        #expect(studio.nodes.contains { $0.identifier == "studio.push" })
        #expect(studio.labels.contains { $0.contains("변경 파일 1개") }, "\(studio.labels)")

        await studio.workspace.selectTab("s2")
        await studio.settle { studio.labels.contains { $0.contains("구현 탭의 답이에요") } }
        let nodes = studio.nodes
        let labels = studio.labels
        #expect(labels.contains { $0.contains("구현 탭의 답이에요") }, "\(labels)")
        #expect(!nodes.contains { $0.identifier == "studio.push" })
        #expect(!nodes.contains { $0.identifier == "studio.flow.note" })
        #expect(!labels.contains { $0.contains("변경 파일") }, "\(labels)")
        #expect(nodes.contains { $0.identifier == "studio.tab.questions" })
        #expect(labels.contains(StudioWorkspaceModel.tabSettingsNote), "\(labels)")
        #expect(labels.contains("정지"), "\(labels)")                                  // 실행 중인 탭은 멈출 수 있다
    }

    // MARK: T-A3·T-A4 목록 탭과 보관 버튼

    @Test func listHasFourShortTabsAndArchiveButtonSitsByCompletion() async throws {
        let studio = try await StudioHost(jobs: [F.workspaceJob("w", title: "엑셀 분석 도구"),
                                                 F.workspaceJob("z", title: "보관한 도구", archived: true, tabs: [])])
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.topic.archive" } }
        let labels = studio.labels
        // 탭 버튼의 접근성 이름은 "이름, 개수"다. 개수도 AC-4.1 기준(전체·진행은 보관 제외).
        #expect(labels.contains("전체, 1") && labels.contains("진행, 1") && labels.contains("완료, 0") && labels.contains("보관, 1"),
                "\(labels)")
        #expect(!labels.contains { $0 == "진행 중" || $0.hasPrefix("진행 중, ") }, "\(labels)")
        let archive = try #require(studio.nodes.first { $0.identifier == "studio.topic.archive" })
        #expect(archive.label == "보관 처리" && archive.enabled)
        #expect(studio.nodes.contains { $0.identifier == "studio.topic.completion" })
    }

    // MARK: T-A8·T-A9 팀장 기본 담당과 고정 표시

    @Test func leadBecomesFirstAssigneeAndIsPinned() async throws {
        let helper = StudioDevLead(profile: "helper", displayName: "Helper")
        let studio = try await StudioHost(jobs: []) { fake in await fake.setLead(helper) }
        defer { studio.close() }
        await studio.settle { studio.settings.studioAssignment.profile == "helper" }
        #expect(studio.settings.profile == "dev")                                      // 관리 화면 선택은 dev였다
        #expect(studio.settings.studioAssignment.profile == "helper")
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.developer.pinned" } }
        let pin = try #require(studio.nodes.first { $0.identifier == "studio.developer.pinned" })
        #expect(pin.label == "개발팀장 고정")

        studio.settings.studioAssignment.assign("dev")                                // 사용자가 다른 직원을 고르면
        await studio.settle { !studio.nodes.contains { $0.identifier == "studio.developer.pinned" } }
        #expect(!studio.nodes.contains { $0.identifier == "studio.developer.pinned" })
        #expect(studio.settings.studioAssignment.profile == "dev")
    }

    @Test func withoutLeadManagementSelectionIsUsedAndNothingIsPinned() async throws {
        let studio = try await StudioHost(jobs: [F.workspaceJob("w")])
        defer { studio.close() }
        await studio.settle { studio.settings.studioAssignment.profile != nil }
        #expect(studio.settings.studioAssignment.profile == "dev")
        #expect(!studio.nodes.contains { $0.identifier == "studio.developer.pinned" })
    }

    @Test func menuSourceMarksLeadAndOffersPinSubmenu() throws {
        let view = try StudioSources.read("Studio/Workspace/StudioWorkspace.swift")
        #expect(view.contains("agent.displayName + (agent.profile == leadProfile ? StudioWorkspaceModel.pinSuffix : \"\")"))
        #expect(view.contains("Menu(\"개발팀장으로 고정\")"))
        #expect(view.contains("Label(agent.displayName, systemImage: \"checkmark\")"))
        #expect(view.contains(".disabled(workspace.leadBusy)"))
        #expect(StudioWorkspaceModel.pinSuffix == " · 고정")
        let lead = try StudioSources.read("Studio/Workspace/StudioLeadWorkspace.swift")
        #expect(!lead.contains("기존 직원 지정"))                                        // 옛 지정 메뉴의 이름은 쓰지 않는다
    }

    // MARK: T-A10 고정 뒤 담당 이동

    @Test func pinMovesLeadAndAssignment() async throws {
        let studio = try await StudioHost(jobs: []) { fake in
            await fake.setLead(StudioDevLead(profile: "dev", displayName: "Dev"))
            await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        }
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.developer.pinned" } }
        #expect(studio.settings.studioAssignment.profile == "dev")
        await studio.fake.scriptLead(.success(StudioDevLead(profile: "helper", displayName: "Helper")))
        studio.workspace.requestPin("helper")
        #expect(await studio.fake.count("lead_set") == 0)
        _ = await studio.workspace.confirmPin("helper")
        await studio.settle { studio.settings.studioAssignment.profile == "helper" }
        #expect(studio.settings.studioAssignment.profile == "helper")                   // 담당도 새 팀장으로
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.developer.pinned" } }
        #expect(studio.nodes.contains { $0.identifier == "studio.developer.pinned" })    // 고정 표시가 옮겨 간다
        #expect(await studio.fake.count("lead_set") == 1)
    }

    @Test func setupNoticeHasDesignateMenu() async throws {
        let studio = try await StudioHost(jobs: [F.paseo("p")]) { fake in
            await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        }
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.lead.offer" } }
        let nodes = studio.nodes
        #expect(nodes.contains { $0.identifier == "studio.lead.hire" })
        #expect(nodes.first { $0.identifier == "studio.lead.designate" }?.label == "개발팀장 선택")
        #expect(!studio.labels.contains("기존 직원 지정"))
        #expect(studio.labels.contains(StudioLeadSetupNotice.offerText), "\(studio.labels)")
    }
}
