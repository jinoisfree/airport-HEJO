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

    /// 기존 직원 지정은 담당 메뉴의 "개발팀장으로 고정" 하나로 옮겼다(REQ-2). 안내 줄에는 고용만 남는다.
    @Test func setupNoticeOffersHireWhenNoLead() async throws {
        let studio = try await StudioHost(jobs: [F.paseo("p")]) { fake in
            await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        }
        defer { studio.close() }
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.lead.offer" } }
        let nodes = studio.nodes
        let hire = nodes.first { $0.identifier == "studio.lead.hire" }
        #expect(hire != nil && hire?.enabled == false)                  // 고용 모델이 연결되지 않으면 버튼을 끈다
        #expect(!nodes.contains { $0.identifier == "studio.lead.designate" })
        #expect(studio.workspace.paseoJob?.jobID == "p")                // 그동안 개발실은 Paseo 직접 그대로
        studio.workspace.leadSetupDismissed = true
        await studio.settle { !studio.nodes.contains { $0.identifier == "studio.lead.offer" } }
        #expect(!studio.nodes.contains { $0.identifier == "studio.lead.offer" })
    }
}
