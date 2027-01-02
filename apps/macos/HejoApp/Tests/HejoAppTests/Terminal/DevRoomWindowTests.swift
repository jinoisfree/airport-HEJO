// 헤드 채팅 앞면의 개발실 창(AC-22·23·24): 띠 문구, 최근 행, 새 기록 반영, 크기, 안쪽이 눌리지 않음.
// 통신은 개발실 시험의 가짜(`FakeStudioSessionClient`)를 쓴다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("헤드 채팅의 개발실 창", .serialized, .oneWindow)
struct DevRoomWindowTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    private static func link(_ attention: DevAttention? = nil, hold: String? = nil, stage: DevStage = .build,
                             status: DevStatus = .boarding, jobID: String = "L") -> DevLink {
        DevLink(jobID: jobID, topicID: "topic-L", flight: "HJ042", title: "답 복사 버튼 추가", lead: "dev",
                attention: attention, hold: hold, stage: stage, status: status)
    }

    private static func message(_ seq: Int, actor: String = "lead") -> Item {
        Item(seq: seq, kind: "lead_message", actor: actor, summary: "글 \(seq)", text: "글 \(seq)")
    }

    private static func card(_ seq: Int, _ kind: String) -> Item {
        Item(seq: seq, kind: "card", actor: "parent", summary: "카드", card: F.card(kind, id: "card-\(seq)"))
    }

    /// 상태 응답을 차례로 주는 모델. 설정이 끝나면 첫 응답까지 받은 상태다(마지막 응답은 계속 쓴다).
    private static func workspace(_ fake: FakeStudioSessionClient, job: StudioDevJob = F.leadJob("L", session: "s1", topicID: "topic-L"),
                                  timelines: [[Item]]) async -> StudioWorkspaceModel {
        await fake.setJobs([job])
        await fake.setLead(F.leadPerson)
        for timeline in timelines { await fake.scriptStatus(job.jobID, .success(F.richStatus(job, timeline))) }
        let model = StudioWorkspaceModel(client: fake, inbox: StudioDevRoomInbox())
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    private static func view(_ link: DevLink, _ workspace: StudioWorkspaceModel,
                             onOpen: @escaping () -> Void = {}) -> DevRoomWindowView {
        DevRoomWindowView(link: link, leadName: "개발팀장", workspace: workspace, onOpen: onOpen)
    }

    @Test("개발팀장 기록과 대화를 개발실 관제 화면과 구분한다")
    func leadTitleAndMessages() {
        #expect(DevRoomWindow.leadTitle("개발팀장") == "개발팀장")
        #expect(DevRoomWindow.leadTitle("미라") == "개발팀장 미라")
        #expect(DevRoomWindow.loadingText.contains("개발팀장"))
        #expect(DevRoomWindow.failedText.contains("개발팀장"))
        #expect(DevRoomBackView.openingText.contains("개발팀장"))
        #expect(DevRoomBackView.noSettingsText.contains("개발팀장"))
    }

    // MARK: 상수와 띠 문구

    @Test("크기 상수가 시안과 같다")
    func constants() {
        #expect(DevRoomWindow.bodyHeight == 196)
        #expect(DevRoomWindow.maxWidth == 408)
        #expect(DevRoomWindow.scale == 0.6)
        #expect(DevRoomWindow.rowLimit == 20)
    }

    @Test("결정 대기 다섯은 종류별 문구다", arguments: [
        (DevAttention.start, "개발 시작 방식 선택이 필요합니다"),
        (DevAttention.question, "질문에 답이 필요합니다"),
        (DevAttention.review, "검토 선택이 필요합니다"),
        (DevAttention.push, "푸시 승인이 필요합니다"),
        (DevAttention.other, "결정이 필요합니다"),
    ])
    func attentionNotice(attention: DevAttention, text: String) {
        #expect(DevRoomWindow.notice(for: Self.link(attention, status: .paging)) == text)
        // 멈춤이 함께 있어도 결정 대기가 먼저다.
        #expect(DevRoomWindow.notice(for: Self.link(attention, hold: "base_dirty", status: .delayed)) == text)
    }

    @Test("멈춤 사유 여덟은 표의 문장 그대로다(AC-24)", arguments: [
        ("base_dirty", "작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다."),
        ("base_diverged", "작업 사본이 원격 main과 갈라졌습니다."),
        ("base_busy", "작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다."),
        ("base_branch", "작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다."),
        ("base_unreachable", "원격 main을 읽지 못했습니다."),
        ("base_failed", "작업 사본을 원격 main에 맞추지 못했습니다."),
        ("not_ready", "개발팀장과의 연결이 준비되지 않았습니다."),
        ("order_failed", "개발 세션을 열지 못했습니다."),
    ])
    func holdNotice(code: String, text: String) {
        #expect(DevRoomWindow.notice(for: Self.link(hold: code, status: .delayed)) == text)
        #expect(DevRoomWindow.holdText.count == 8)
    }

    @Test("모르는 코드와 코드 없는 멈춤은 기본 문장, 둘 다 없으면 띠가 없다(AC-24)")
    func fallbackNotice() {
        let fallback = "개발이 멈췄습니다. 개발 화면에서 확인하세요."
        #expect(DevRoomWindow.notice(for: Self.link(hold: "something_new", status: .delayed)) == fallback)
        #expect(DevRoomWindow.notice(for: Self.link(status: .delayed)) == fallback)
        #expect(DevRoomWindow.notice(for: Self.link(status: .boarding)) == nil)
        #expect(DevRoomWindow.notice(for: Self.link(stage: .landed, status: .departed)) == nil)
    }

    // MARK: 그릴 행

    @Test("최근 20행만 원래 순서로 고른다")
    func recentRowsKeepOrder() {
        let rows = DevRoomWindow.recentRows((1...25).map { Self.message($0) })
        #expect(rows.map(\.id) == Array(6...25))
        #expect(DevRoomWindow.recentRows([]).isEmpty)
        #expect(DevRoomWindow.recentRows([Self.message(1, actor: "user")]) == [.lead(seq: 1, actor: "user", text: "글 1")])
    }

    @Test("개발실 쪽 새 기록이 다음 갱신에 창의 행에 나타난다(AC-22)")
    func newRecordAppearsAfterTick() async {
        let fake = FakeStudioSessionClient()
        let first = [Self.message(1, actor: "user"), Self.message(2)]
        let model = await Self.workspace(fake, timelines: [first, first + [Self.message(3)]])
        #expect(DevRoomWindow.rows(in: model, for: Self.link()).map(\.id) == [1, 2])
        await model.tick()
        #expect(DevRoomWindow.rows(in: model, for: Self.link()).map(\.id) == [1, 2, 3])
    }

    @Test("고른 작업이 짝이 아니거나 기록이 없으면 행 대신 한 줄 글이다")
    func placeholderWithoutRecord() async {
        let fake = FakeStudioSessionClient()
        let model = await Self.workspace(fake, timelines: [[Self.message(1)]])
        let other = Self.link(jobID: "M")
        #expect(DevRoomWindow.rows(in: model, for: other).isEmpty)
        #expect(DevRoomWindow.placeholder(in: model, for: other) == DevRoomWindow.loadingText)

        let empty = await Self.workspace(FakeStudioSessionClient(), timelines: [[]])
        #expect(DevRoomWindow.rows(in: empty, for: Self.link()).isEmpty)
        #expect(DevRoomWindow.placeholder(in: empty, for: Self.link()) == DevRoomWindow.emptyText)

        let broken = FakeStudioSessionClient()
        await broken.scriptStatus("L", .failure(F.lost))
        let failed = await Self.workspace(broken, timelines: [])
        #expect(DevRoomWindow.placeholder(in: failed, for: Self.link()) == DevRoomWindow.failedText)
    }

    @Test("같은 작업 번호의 이전 연결은 앞면 기록과 진입을 차단한다", arguments: [false, true])
    func refusesSameJobFromAnotherLink(changedLead: Bool) async throws {
        let fake = FakeStudioSessionClient()
        let model = await Self.workspace(fake, timelines: [[Self.message(1), Self.card(2, "push-approval")]])
        let current = Self.link()
        try #require(!DevRoomWindow.rows(in: model, for: current).isEmpty)
        let changed = DevLink(jobID: current.jobID, topicID: changedLead ? current.topicID : "topic-new",
                              flight: current.flight, title: current.title, lead: changedLead ? "other" : current.lead)
        #expect(DevRoomWindow.rows(in: model, for: changed).isEmpty)
        #expect(DevRoomWindow.placeholder(in: model, for: changed) == DevRoomWindow.unavailableText)
        let window = RowInteraction.show(Self.view(changed, model) { Issue.record("이전 연결을 열었다") },
                                         size: CGSize(width: 408, height: 240))
        defer { RowInteraction.close(window) }
        #expect(await waitUntil {
            StudioViewLabels.nodes(window).contains { $0.identifier == "chat.devRoomWindow" && !$0.enabled }
        })
        #expect(await fake.count("message") == 0)
    }

    @Test("뒷면에서 다른 탭을 고르면 창도 갱신되는 그 탭의 기록을 흐름 카드 없이 보인다")
    func followsSelectedTab() async {
        let fake = FakeStudioSessionClient()
        let job = F.amend(F.leadJob("L", session: "s1", topicID: "topic-L"), archived: false,
                          tabs: [F.tab("s1", main: true), F.tab("s2")])
        await fake.scriptTabStatus("L", tab: "s2", .success(F.tabStatus(job, tab: "s2", [
            Item(seq: 7, kind: "assistant_message", actor: "parent", summary: "답", text: "다른 탭의 답"),
            Self.card(8, "push-approval"),
        ])))
        let model = await Self.workspace(fake, job: job, timelines: [[Self.message(1)]])
        #expect(DevRoomWindow.rows(in: model, for: Self.link()).map(\.id) == [1])
        await model.selectTab("s2")
        #expect(DevRoomWindow.rows(in: model, for: Self.link()) == [.message(seq: 7, actor: "parent", text: "다른 탭의 답")])
    }

    // MARK: 모양

    @Test("본문 높이는 기록 길이와 무관하고, 띠가 있을 때만 커지며, 너비는 408을 넘지 않는다")
    func sizeStaysFixed() async {
        let short = await Self.workspace(FakeStudioSessionClient(), timelines: [[]])
        let long = await Self.workspace(FakeStudioSessionClient(), timelines: [(1...25).map { Self.message($0) }])
        let base = ViewProbe.fittingHeight(of: Self.view(Self.link(), short), width: 408)
        #expect(base > DevRoomWindow.bodyHeight)
        #expect(ViewProbe.fittingHeight(of: Self.view(Self.link(), long), width: 408) == base)
        #expect(ViewProbe.fittingHeight(of: Self.view(Self.link(.push, status: .paging), long), width: 408) > base)
        #expect(ViewProbe.reportedSize(of: Self.view(Self.link(), long), proposedWidth: 700).width <= DevRoomWindow.maxWidth)
        #expect(ViewProbe.reportedSize(of: Self.view(Self.link(), long), proposedWidth: 300).width <= 300)
    }

    // MARK: 누르기

    /// 창을 실제로 띄우고 본문 전체를 촘촘히 눌러 본다. 카드의 단추가 있는 자리도 뒤집기만 한다.
    @Test("어디를 눌러도 onOpen만 불리고 시작·푸시 카드의 동작은 일어나지 않는다(AC-22)",
          arguments: ["push-approval", "mode-picker"])
    func clicksOnlyOpen(kind: String) async throws {
        let fake = FakeStudioSessionClient()
        let model = await Self.workspace(fake, timelines: [[Self.message(1), Self.card(2, kind)]])
        // 카드의 단추가 눌렸다면 실제로 동작했을 상태다.
        #expect(model.pushBlocker == nil)
        #expect(DevRoomWindow.rows(in: model, for: Self.link()).last?.id == 2)

        var opened = 0
        let view = Self.view(Self.link(.push, status: .paging), model) { opened += 1 }
        let height = ViewProbe.fittingHeight(of: view, width: 408)
        let window = RowInteraction.show(
            view.environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true),
            size: CGSize(width: 408, height: height))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil { RowInteraction.find(window, identifier: "chat.devRoomWindow").count == 1 })

        let points = stride(from: CGFloat(12), to: height - 8, by: 10).flatMap { y in
            [CGFloat(36), 200].map { CGPoint(x: $0, y: height - y) }
        }
        for (index, point) in points.enumerated() {
            // 전체 시험의 부하로 누름과 뗌 사이가 벌어지면 누름이 유실된다(자리는 매번 다르다). 그 자리만 다시 누른다.
            for _ in 0..<5 where opened == index {
                await RowInteraction.click(window, screenPoint: window.convertPoint(toScreen: point))
                _ = await waitUntil(timeout: .seconds(1)) { opened > index }
            }
            #expect(opened == index + 1, "\(point)를 눌러 \(opened - index)번 열렸다")
        }
        #expect(model.reviewing == nil)
        #expect(await fake.count("flow") == 0)
    }

    @Test("버튼 이름과 띠 문구가 읽히고 안쪽 카드는 읽히지 않는다")
    func accessibility() async throws {
        let model = await Self.workspace(FakeStudioSessionClient(), timelines: [[Self.message(1), Self.card(2, "push-approval")]])
        let window = RowInteraction.show(Self.view(Self.link(.push, status: .paging), model), size: CGSize(width: 408, height: 270))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil { RowInteraction.find(window, identifier: "chat.devRoomWindow").count == 1 })
        let button = try #require(RowInteraction.find(window, identifier: "chat.devRoomWindow").first)
        #expect([button.label, button.title].contains("개발 화면으로 뒤집기, HJ042 답 복사 버튼 추가"))
        let notice = try #require(RowInteraction.find(window, identifier: "chat.devRoomWindow.notice").first)
        #expect([notice.label, notice.value, notice.title].contains("푸시 승인이 필요합니다"))
        #expect(!RowInteraction.nodes(window).contains { $0.identifier?.hasPrefix("studio.") == true })
    }

    @Test("반영(departed) 뒤에도 창과 기록이 남고 띠는 없다(AC-23)")
    func departedStillDraws() async throws {
        let job = F.leadJob("L", completed: true, session: "s1", topicID: "topic-L")
        let model = await Self.workspace(FakeStudioSessionClient(), job: job, timelines: [[Self.message(1), Self.message(2)]])
        let link = Self.link(stage: .landed, status: .departed)
        #expect(DevRoomWindow.rows(in: model, for: link).map(\.id) == [1, 2])
        let window = RowInteraction.show(Self.view(link, model), size: CGSize(width: 408, height: 240))
        defer { RowInteraction.close(window) }
        #expect(await waitUntil { RowInteraction.find(window, identifier: "chat.devRoomWindow").count == 1 })
        #expect(RowInteraction.find(window, identifier: "chat.devRoomWindow.notice").isEmpty)
    }

    @Test("소스: 뒷면과 같은 행 뷰를 쓰고, 버튼은 하나이며, 스스로 갱신하지 않는다")
    func sourceKeepsContract() throws {
        let source = try SourceFiles.terminalView("DevRoomWindowView.swift")
        #expect(source.contains("StudioPaseoRows(workspace: workspace, job: job, rows: rows)"))
        #expect(source.contains(".allowsHitTesting(false)"))
        #expect(source.contains(".disabled(true)"))
        #expect(source.components(separatedBy: "Button(action:").count == 2)
        for word in [".task", "Timer", ".tick()", "refreshStatus", ".onTapGesture"] {
            #expect(!source.contains(word), "\(word)")
        }
    }
}
