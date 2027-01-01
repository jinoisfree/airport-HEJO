import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 실제 창에서 본 개발팀장 대화: 팀장 말풍선과 이름, 흐린 진행 알림, 접힌 Paseo 메시지, 팀장 안내.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioWorkspaceLeadViewTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    @Test func failedReadShowsRetryUntilConversationArrives() async throws {
        let job = F.leadJob("L")
        let studio = try await StudioHost(jobs: [job]) { fake in
            await fake.setLead(F.leadPerson)
            await fake.scriptStatus("L", .failure(F.lost))
            await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "user", "새 지시")])))
        }
        defer { studio.close() }
        await studio.settle { studio.labels.contains("다시 읽기") }
        #expect(studio.labels.contains("다시 읽기"))
        #expect(!studio.labels.contains { $0.contains("다시 보내면") })
        await studio.workspace.tick()
        await studio.settle { studio.labels.contains { $0.contains("새 지시") } }
        #expect(studio.labels.contains { $0.contains("새 지시") })
        #expect(!studio.labels.contains("다시 읽기"))
    }

    @Test func leadChatMergesBubblesRelaysAndFoldedPaseo() async throws {
        let job = F.leadJob("L", title: "엑셀 분석 도구", session: "ses-1")
        let studio = try await StudioHost(jobs: [job]) { fake in
            await fake.setLead(F.leadPerson)
            await fake.scriptStatus("L", .success(F.richStatus(job, [
                Item(seq: 1, kind: "lead_message", actor: "user", summary: "만들어 줘", text: "시트별 합계 도구를 만들어 줘"),
                Item(seq: 2, kind: "lead_message", actor: "lead", summary: "맡겼어요", text: "요청서를 정리해 Paseo에 맡겼어요"),
                Item(seq: 3, kind: "user_message", actor: "user", summary: "요청서", text: "요청서 첫 줄\n숨은 둘째 줄"),
                Item(seq: 4, kind: "relay", actor: "system", summary: "시작 카드가 도착했어요")
            ])))
        }
        defer { studio.close() }
        await studio.settle { studio.labels.contains { $0.contains("Paseo에 맡겼어요") } }
        let labels = studio.labels
        #expect(labels.contains { $0.contains("시트별 합계 도구를 만들어 줘") }, "\(labels)")
        #expect(labels.contains { $0.contains("요청서를 정리해 Paseo에 맡겼어요") }, "\(labels)")
        #expect(labels.contains(F.leadPerson.displayName), "\(labels)")                // 팀장 말풍선의 이름
        #expect(labels.contains { $0.contains("시작 카드가 도착했어요") }, "\(labels)")
        #expect(labels.contains("Paseo 메시지 펼치기"), "\(labels)")
        #expect(!labels.contains { $0.contains("숨은 둘째 줄") }, "\(labels)")          // 접혀 있으면 전문을 보이지 않는다
        #expect(labels.contains("팀장"), "\(labels)")                                   // 받는 쪽 칩
        #expect(labels.filter { $0 == "Push" }.count == 1, "\(labels)")
        for word in StudioWorkspaceViewTests.forbidden {
            #expect(!labels.contains { $0.contains(word) }, "\(word) 표시됨")
        }
    }

    /// 출처(U13): Paseo 앱에서 직접 한 지시는 접지 않은 말풍선과 라벨, 자동 지시는 접힌 줄, HEJO 발주서는 기존대로 접힌 줄.
    @Test func leadChatShowsPaseoAppInstructionUnfolded() async throws {
        let job = F.leadJob("L", title: "엑셀 분석 도구", session: "ses-1")
        let studio = try await StudioHost(jobs: [job]) { fake in
            await fake.setLead(F.leadPerson)
            await fake.scriptStatus("L", .success(F.richStatus(job, [
                Item(seq: 1, kind: "user_message", actor: "user", summary: "요청서", text: "요청서 첫 줄\n숨은 발주 전문", origin: "hejo"),
                Item(seq: 2, kind: "user_message", actor: "user", summary: "자동", text: "흐름 지시 첫 줄\n숨은 흐름 전문", origin: "workflow"),
                Item(seq: 3, kind: "user_message", actor: "user", summary: "직접", text: "시트 이름도 같이 보여 줘\n둘째 줄도 보여요", origin: "paseo"),
                Item(seq: 4, kind: "relay", actor: "system", summary: "Paseo 앱에서 직접 지시했어요")
            ])))
        }
        defer { studio.close() }
        await studio.settle { studio.labels.contains { $0.contains("둘째 줄도 보여요") } }
        let labels = studio.labels
        #expect(labels.contains { $0.contains("둘째 줄도 보여요") }, "\(labels)")                          // 접지 않은 전문
        #expect(labels.contains(StudioPaseoMessage.paseoAppAccessibility), "\(labels)")
        #expect(labels.contains("Paseo 메시지 펼치기"), "\(labels)")
        #expect(labels.contains("개발 흐름 자동 지시 펼치기"), "\(labels)")
        #expect(!labels.contains { $0.contains("숨은 발주 전문") || $0.contains("숨은 흐름 전문") }, "\(labels)")
        #expect(labels.contains { $0.contains("Paseo 앱에서 직접 지시했어요") }, "\(labels)")
    }

    /// 팀장이 없으면 안내 줄에 기존 직원 선택과 고용이 나란히 있다.
    @Test func setupNoticeOffersHireWhenNoLead() async throws {
        let studio = try await StudioHost(jobs: [F.paseo("p")]) { fake in
            await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        }
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.lead.offer" } }
        let nodes = studio.nodes
        let hire = nodes.first { $0.identifier == "studio.lead.hire" }
        #expect(hire != nil && hire?.enabled == false)                  // 고용 모델이 연결되지 않으면 버튼을 끈다
        #expect(nodes.first { $0.identifier == "studio.lead.designate" }?.enabled == true)
        #expect(studio.workspace.paseoJob?.jobID == "p")                // 그동안 개발실은 Paseo 직접 그대로
        studio.workspace.leadSetupDismissed = true
        await studio.settle { !studio.nodes.contains { $0.identifier == "studio.lead.offer" } }
        #expect(!studio.nodes.contains { $0.identifier == "studio.lead.offer" })
    }

    // MARK: T-8 안내 줄에서 개발팀장 선택(AC-2.1·2.2·2.5)

    /// 팀장이 없는 개발실. 담당은 관리 화면 선택인 dev다.
    private func leaderless(_ state: String, stored: [String: Double] = [:]) async throws -> StudioHost {
        let studio = try await StudioHost(jobs: [], stored: stored) { fake in
            await fake.setReadiness(F.readiness(state, guide: nil))
        }
        let shown = await studio.settle {
            studio.settings.studioAssignment.profile == "dev" && studio.nodes.contains { $0.identifier == "studio.lead.designate" }
        }
        if !shown { Issue.record("\(state): 개발팀장 선택 메뉴가 없음") }
        return studio
    }

    /// 안내 줄의 메뉴를 실제로 열어 직원을 고르고, 뜬 확인 알림을 돌려준다.
    private func choose(_ name: String, in studio: StudioHost) async throws -> NSWindow {
        let menu = try #require(RowInteraction.find(studio.window, identifier: "studio.lead.designate").first)
        let hand = try await ScheduleMenuHand.open(studio.window, menu, choose: [name])
        #expect(hand.titles == studio.settings.agents.map(\.displayName))
        try #require(await waitUntil(timeout: .seconds(5)) { studio.window.attachedSheet?.contentView != nil }, "확인 알림")
        return try #require(studio.window.attachedSheet)
    }

    private func press(_ title: String, in alert: NSWindow, of studio: StudioHost) async throws {
        let buttons = studio.descendants(alert.contentView).compactMap { $0 as? NSButton }
        try #require(buttons.first { $0.title == title }, "\(title) 버튼").performClick(nil)
        try #require(await waitUntil(timeout: .seconds(5)) { studio.window.attachedSheet == nil }, "알림이 닫혀야 한다")
    }

    @Test(arguments: ["paseo_denied", "ready"])
    func choosingLeadAsksFirstThenMovesAssignment(state: String) async throws {
        let studio = try await leaderless(state)
        defer { studio.close() }
        #expect(studio.nodes.contains { $0.identifier == "studio.lead.hire" })
        #expect(studio.nodes.contains { $0.identifier == "studio.readiness.message" } == (state != "ready"))
        await studio.fake.scriptLead(.success(StudioDevLead(profile: "helper", displayName: "Helper")))

        // 취소하면 아무것도 보내지 않는다.
        try await press("취소", in: try await choose("Helper", in: studio), of: studio)
        await studio.settle()
        #expect(await studio.fake.count("lead_set") == 0)
        #expect(studio.workspace.lead == nil && studio.settings.studioAssignment.profile == "dev")

        let alert = try await choose("Helper", in: studio)
        #expect(studio.workspace.pinCandidate?.profile == "helper")
        #expect(await studio.fake.count("lead_set") == 0)                           // 확인 전에는 보내지 않는다
        try await press("바꾸기", in: alert, of: studio)
        await studio.settle {
            studio.settings.studioAssignment.profile == "helper" && studio.nodes.contains { $0.identifier == "studio.developer.pinned" }
        }
        #expect(await studio.fake.calls.filter { $0.command == "lead_set" }.map(\.profile) == ["helper"])
        #expect(studio.workspace.lead?.profile == "helper")
        #expect(studio.settings.studioAssignment.profile == "helper")                // 담당도 새 팀장으로
        #expect(studio.nodes.contains { $0.identifier == "studio.developer.pinned" })
        #expect(!studio.nodes.contains { $0.identifier == "studio.lead.offer" })
    }

    @Test(arguments: ["paseo_denied", "ready"])
    func failedLeadChoiceKeepsEverythingAndShowsError(state: String) async throws {
        let studio = try await leaderless(state)
        defer { studio.close() }
        await studio.fake.scriptLead(.failure(F.refused))
        try await press("바꾸기", in: try await choose("Helper", in: studio), of: studio)
        let message = StudioWorkspaceModel.message(F.refused)
        await studio.settle { studio.labels.contains(message) }
        #expect(await studio.fake.count("lead_set") == 1)
        #expect(studio.labels.contains(message), "\(studio.labels)")
        #expect(studio.workspace.lead == nil && studio.workspace.pinned == nil)
        #expect(studio.settings.studioAssignment.profile == "dev")
        #expect(studio.nodes.first { $0.identifier == "studio.lead.designate" }?.enabled == true)   // 다시 고를 수 있다
    }

    @Test func leadChoiceIsOffWhileRequestIsInFlight() async throws {
        let studio = try await leaderless("paseo_denied")
        defer { studio.close() }
        let gate = StudioGate()
        await studio.fake.hold("lead_set", gate)
        await studio.fake.scriptLead(.failure(F.refused))
        let request = Task { await studio.workspace.confirmPin("helper") }
        await studio.settle { studio.nodes.first { $0.identifier == "studio.lead.designate" }?.enabled == false }
        #expect(studio.nodes.first { $0.identifier == "studio.lead.designate" }?.enabled == false)
        await gate.open()
        _ = await request.value
    }

    /// 가장 좁은 채팅 칸(380)에서도 문구와 단추가 칸 안에 있고 서로 겹치지 않는다.
    @Test func narrowNoticeKeepsTextAndButtonsApart() async throws {
        let studio = try await leaderless("paseo_denied", stored: ["studio.chat.width": 380])
        defer { studio.close() }
        let right = studio.window.frame.maxX, left = right - 380
        let nodes = studio.nodes
        let ids = ["studio.lead.offer", "studio.lead.designate", "studio.lead.hire", "studio.lead.dismiss"]
        let frames = try ids.map { id in
            try #require(nodes.first { $0.identifier == id }.flatMap { StudioViewLabels.frame($0.element) }, "\(id) 없음")
        }
        for (index, frame) in frames.enumerated() {
            #expect(frame.width > 0 && frame.minX >= left - 0.5 && frame.maxX <= right + 0.5, "\(ids[index]) \(frame)")
            for other in frames[(index + 1)...] {
                #expect(!frame.insetBy(dx: 0.5, dy: 0.5).intersects(other), "\(ids[index]) \(frame) / \(other)")
            }
        }
    }
}
