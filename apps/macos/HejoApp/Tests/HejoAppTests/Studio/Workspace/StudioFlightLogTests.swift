import Foundation
import HejoCore
import Testing
@testable import HejoApp

struct StudioFlightLogTests {
    @Test func onlyLastMatchingLeadMessageWaitsForAnswer() throws {
        let request = try JSONDecoder().decode(StudioDevQuestionRequest.self, from: JSONSerialization.data(
            withJSONObject: StudioFixture.question()))
        let question = try #require(request.questions.first?.question)
        let rows = StudioFlightEntry.entries([
            .init(seq: 1, kind: "lead_message", actor: "lead", summary: question),
            .init(seq: 2, kind: "lead_message", actor: "lead", summary: "확인할게요. " + question),
            .init(seq: 3, kind: "lead_message", actor: "user", summary: question),
            .init(seq: 4, kind: "relay", actor: "system", summary: "알림")
        ])
        #expect(StudioFlightEntry.waitingIDs(in: rows[...], requests: [request]) == [2])
        #expect(StudioFlightEntry.waitingIDs(in: rows[...], requests: []).isEmpty)
    }

    @Test func mixedHistory() {
        let items: [StudioDevTimelineItem] = [
            .init(seq: 8, kind: "lead_message", actor: "user", summary: "질문", at: "2026-01-01T01:00:00Z"),
            .init(seq: 2, kind: "lead_message", actor: "lead", summary: "요약", text: "전문", at: "2026-01-02T01:00:00.123Z"),
            .init(seq: 9, kind: "lead_message", actor: "user", summary: "대신", text: "[헤드가 대신 쓴 지시]\n확인"),
            .init(seq: 10, kind: "relay", actor: "system", summary: "진행"),
            .init(seq: 11, kind: "tool_call", actor: "assistant", summary: "조회", callID: "A"),
            .init(seq: 12, kind: "tool_call", actor: "assistant", summary: "조회", callID: "A", status: "done")
        ]
        let rows = StudioFlightEntry.entries(items)
        #expect(rows.map(\.id) == [8, 2, 9, 10, 11])
        #expect(rows.prefix(4).map(\.label) == ["나", "팀장", "헤드 지시", "자동 알림"])
        #expect(rows[1].startsDay && rows[2].date == nil)
        #expect(rows[1].row == .lead(seq: 2, actor: "lead", text: "전문"))
        guard case .tools(_, let lines) = rows.last?.row else { Issue.record("도구 누락"); return }
        #expect(lines.first?.status == "done")
    }

    @Test func delayedEventKeepsUnknownTimeInItsSlot() {
        let items: [StudioDevTimelineItem] = [
            .init(seq: 1, kind: "relay", actor: "system", summary: "나중", at: "2026-01-01T02:00:00Z"),
            .init(seq: 2, kind: "relay", actor: "system", summary: "모름"),
            .init(seq: 3, kind: "relay", actor: "system", summary: "먼저", at: "2026-01-01T01:00:00Z")
        ]
        let rows = StudioFlightEntry.entries(items)
        #expect(rows.count == 1)
        #expect(rows.first?.group.map(\.id) == [3, 2, 1])
        #expect(rows.first?.group.first(where: { $0.id == 2 })?.date == nil)
    }

    @Test func longHistory() {
        let items = (1...500).map { StudioDevTimelineItem(seq: $0, kind: "lead_message", actor: "lead", summary: "글") }
        #expect(StudioFlightEntry.entries(items).last?.id == 500)
        #expect(!StudioFlightEntry.needsFold("짧은 답"))
        #expect(StudioFlightEntry.needsFold(String(repeating: "답", count: 500)))
    }
}

extension StudioFlightLogTests {
    @Test func routes() {
        let start = StudioDevTimelineItem(seq: 4, kind: "card", actor: "system", summary: "",
                                         card: .init(kind: "mode-picker", id: "start", data: [:]))
        #expect(StudioFlightAction.route(attention: "start", items: [start]) == .card(4))
        #expect(StudioFlightAction.route(attention: "push", items: [start]) == .push)
        #expect(StudioFlightAction.route(attention: "review", items: []) == .missing)
        #expect(StudioFlightAction.route(attention: nil, items: []) == nil)
    }
}

extension StudioFlightLogTests {
    @Test func groupedNoticesKeepDecisionsAndFailuresVisible() {
        let texts = ["첫 글", "다음 글", "새 보고", "개발 세션이 실패했어요", "하나", "둘",
                     "검토 선택을 기다려요", "시작 카드가 도착했어요", "Paseo가 질문했어요", "푸시 준비가 됐어요"]
        let items = texts.enumerated().map { index, text in
            StudioDevTimelineItem(seq: index + 1, kind: "relay", actor: "system", summary: text)
        }
        let rows = StudioFlightEntry.entries(items)
        #expect(rows.map(\.id) == [1, 4, 5, 6, 7, 8, 9, 10])
        #expect(rows.first?.group.map(\.text) == Array(texts.prefix(3)))
        #expect(rows.last?.notice == texts.last)
    }

    @Test func notificationStatusStaysVisible() {
        let items = (1...5).map {
            StudioDevTimelineItem(seq: $0, kind: "notification", actor: "system", summary: "처리 상태",
                                  status: $0 == 3 ? "failed" : "completed")
        }
        #expect(StudioFlightEntry.entries(items).map(\.id) == [1, 2, 3, 4, 5])
    }

    @Test func displayOnlyHeadMarker() throws {
        let source = "[헤드가 대신 쓴 지시]\n첫째 줄\n둘째 줄"
        let row = try #require(StudioFlightEntry.entries([
            .init(seq: 1, kind: "lead_message", actor: "user", summary: "", text: source)
        ]).first)
        #expect(row.displayText(source) == "첫째 줄\n둘째 줄")
        #expect(row.row == .lead(seq: 1, actor: "user", text: source))
        #expect(StudioFlightEntry.preview(String(repeating: "글", count: 600), limit: 180).hasSuffix("…"))
    }
}

extension StudioFlightLogTests {
    @MainActor @Test func visibleLogUsesOnlyTheSelectedTimeline() async {
        let fake = FakeStudioSessionClient()
        let job = StudioFixture.leadJob("L")
        let link = DevLink(jobID: "L", topicID: "topic", flight: "HJ042", title: "일지", lead: "dev")
        await fake.setJobs([job, StudioFixture.leadJob("M")])
        let history = StudioFixture.status(job, timeline: [(1, "lead_message", "lead", "이전 글")])
        await fake.scriptStatus("L", .success(history))
        await fake.scriptStatus("L", .failure(HejoError.forbidden(ServerMessage())))
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        await workspace.select("L")
        #expect(workspace.flightJob(for: link)?.jobID == "L")
        #expect(workspace.flightEntries.count == 1)
        workspace.flightDisclosure.binding(1).wrappedValue = true
        await workspace.refreshStatus()
        #expect(workspace.flightEntries.isEmpty)
        #expect(!workspace.flightDisclosure.binding(1).wrappedValue)
        await workspace.select("M")
        #expect(workspace.flightJob(for: link) == nil)
    }
}
