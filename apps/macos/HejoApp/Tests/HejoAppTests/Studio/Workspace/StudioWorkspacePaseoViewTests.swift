import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 실제 창에서 본 Paseo 작업 채팅: 메시지 전문, 흐름 안내, 격리 UI(파일 범위·권한 칩) 없음.
/// 카드 모양은 Studio/Workflow 갈래의 시험이 본다.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioWorkspacePaseoViewTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    @Test func paseoChatShowsFullTextAndHidesIsolationUI() async throws {
        let note = "이 서버의 Paseo에는 개발 흐름 플러그인이 없어 일반 채팅으로 진행해요"
        let job = F.paseo("p", title: "엑셀 분석 도구", flow: nil, flowNote: note)
        let studio = try await StudioHost(jobs: [job]) { fake in
            await fake.scriptStatus("p", .success(F.richStatus(job, [
                Item(seq: 1, kind: "user_message", actor: "user", summary: "요약", text: "시트별 합계를 내 줘"),
                Item(seq: 2, kind: "tool_call", actor: "parent", summary: "Read", callID: "c1", status: "completed"),
                Item(seq: 3, kind: "assistant_message", actor: "parent", summary: "요약", text: "합계 도구를 만들었어요")
            ])))
        }
        defer { studio.close() }
        await studio.settle { studio.labels.contains { $0.contains("합계 도구를 만들었어요") } }
        let labels = studio.labels
        #expect(labels.contains { $0.contains("시트별 합계를 내 줘") }, "\(labels)")
        #expect(labels.contains { $0.contains("합계 도구를 만들었어요") }, "\(labels)")
        #expect(!labels.contains("요약"), "\(labels)")                       // 전문이 있으면 요약을 쓰지 않는다
        #expect(labels.contains { $0.contains("Read") }, "\(labels)")
        #expect(labels.contains(note), "\(labels)")
        #expect(labels.contains(StudioWorkspaceModel.paseoPermissionLabel), "\(labels)")
        #expect(!labels.contains("사용자 승인") && !labels.contains("자동 허용"), "\(labels)")
        #expect(!labels.contains("이 파일들로 개발 시작"))
        #expect(!studio.nodes.contains { $0.identifier.hasPrefix("studio.scope") })
        #expect(labels.filter { $0 == "Push" }.count == 1, "\(labels)")
        #expect(labels.filter { $0.contains("New Project") }.count == 1, "\(labels)")
        for word in StudioWorkspaceViewTests.forbidden {
            #expect(!labels.contains { $0.contains(word) }, "\(word) 표시됨")
        }
    }

    /// 출처(U13): Paseo 앱에서 직접 보낸 지시는 라벨과 함께 전문, 플러그인 자동 지시는 접힌 한 줄.
    @Test func paseoChatShowsOriginLabelAndFoldsWorkflowInstruction() async throws {
        let job = F.paseo("p", title: "엑셀 분석 도구")
        let studio = try await StudioHost(jobs: [job]) { fake in
            await fake.scriptStatus("p", .success(F.richStatus(job, [
                Item(seq: 1, kind: "user_message", actor: "user", summary: "요약", text: "시트별 합계를 내 줘", origin: "hejo"),
                Item(seq: 2, kind: "user_message", actor: "user", summary: "요약", text: "자동 지시 첫 줄\n숨은 지시 전문", origin: "workflow"),
                Item(seq: 3, kind: "user_message", actor: "user", summary: "요약", text: "시트 이름도 같이 보여 줘", origin: "paseo"),
                Item(seq: 4, kind: "assistant_message", actor: "parent", summary: "요약", text: "이름도 넣었어요")
            ])))
        }
        defer { studio.close() }
        await studio.settle { studio.labels.contains { $0.contains("이름도 넣었어요") } }
        let labels = studio.labels
        #expect(labels.contains { $0.contains("시트별 합계를 내 줘") }, "\(labels)")
        #expect(labels.contains { $0.contains("시트 이름도 같이 보여 줘") }, "\(labels)")
        #expect(labels.filter { $0 == StudioPaseoMessage.paseoAppAccessibility }.count == 1, "\(labels)")   // 라벨은 Paseo 앱 지시에만
        #expect(labels.contains("개발 흐름 자동 지시 펼치기"), "\(labels)")
        #expect(!labels.contains { $0.contains("숨은 지시 전문") }, "\(labels)")                              // 접혀 있으면 전문을 보이지 않는다
        #expect(studio.nodes.contains { $0.identifier == "studio.paseo.instruction" })
        #expect(studio.nodes.filter { $0.identifier == "studio.paseo.source" }.count == 1)
    }

    @Test func sourceRoutesPaseoJobsThroughCardsAndOnePushPath() throws {
        let view = try StudioSources.read("Studio/Workspace/StudioWorkspace.swift")
        // 상단 Push와 푸시 승인 카드는 같은 길(openPushReview)을 쓴다.
        #expect(view.contains("workspace.openPushReview()"))
        #expect(view.contains("StudioPaseoComposer(workspace:"))
        #expect(view.contains("StudioPaseoQuestions(workspace:"))
        #expect(view.contains("StudioPaseoFlowHeader(job:"))
        let rows = try StudioSources.read("Studio/Workspace/StudioPaseoTimeline.swift")
        #expect(rows.contains("StudioFlowCardView(card: card, job: job, actions: workspace)"))
        #expect(rows.contains("StudioQuestionCardView(request: request, actions: workspace)"))
        #expect(rows.contains("StudioFlowStatusLine(flow: flow, push: job.pushProgress)"))
        #expect(rows.contains("FormattedMessageText("))
        // 시트가 떠 있으면 승인 기기 설정이 열리지 않으므로 부여 시트도 닫는 길을 넘긴다.
        let lead = try StudioSources.read("Studio/Workspace/StudioLeadWorkspace.swift")
        #expect(lead.contains("StudioLibraryView(model: model, closeSheet: close)"))
    }
}
