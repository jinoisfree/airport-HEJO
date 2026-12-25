// 점검 탭을 실제 창에 띄워 단추마다 맞는 일이 한 번 가는지, 상태를 사실대로 말하는지 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Observable
private final class CheckBox {
    var state: ScheduleCheckState
    var canChange = true
    private(set) var sent: [ScheduleAction] = []
    init(_ state: ScheduleCheckState) { self.state = state }
    func send(_ action: ScheduleAction) { sent.append(action) }
}

@MainActor
@Suite("예약 점검 화면", .serialized, .oneWindow)
struct ScheduleCheckViewTests {
    private typealias Stage = SkillLibraryStage

    private static func id(_ job: String) -> ScheduleID { .job(profile: "atlas", jobID: job) }
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { ScheduleFixture.date(2026, 12, day, hour, minute) }

    /// 확정 시안의 점검 화면.
    private static let sample = ScheduleCheckState(
        runner: .alive(seconds: 8), overdue: 1,
        findings: [
            ScheduleFinding(id: "f1", job: .artifact("chart"), name: "반년 지출 흐름", text: "마지막 실행이 실패했어요"),
            ScheduleFinding(id: "f2", job: id("news"), name: "이번 주 새 소식 모음", text: "제시간에 실행하지 못했어요"),
            ScheduleFinding(id: "f3", job: id("report"), name: "주간 업무 보고 초안", text: "이메일로 받을 곳을 아직 정하지 않았어요", fix: .results),
        ],
        incidentsPhase: .ready,
        incidents: [
            ScheduleIncidentRow(id: "atlas/i1", profile: "atlas", incidentID: "i1", name: "반년 지출 흐름", kind: "로그인", detail: "가계부 자료를 읽지 못함",
                                lastSeen: at(24, 8), state: .alerted),
            ScheduleIncidentRow(id: "mira/i1", profile: "mira", incidentID: "i1", name: "제주 항공권 가격 보기", kind: "시간 초과", detail: nil,
                                lastSeen: at(20, 9), state: .resolved),
        ],
        recentPhase: .ready,
        recent: [
            ScheduleRecentRun(id: "r1", job: id("flight"), runID: "s1", name: "제주 항공권 가격 보기", at: at(24, 15), mark: .ok, duration: 125),
            ScheduleRecentRun(id: "r2", job: id("mail"), runID: "s2", name: "분기 보고 답장 초안", at: at(24, 14), mark: .needsAnswer, duration: 38),
            ScheduleRecentRun(id: "r3", job: id("news"), runID: "s3", name: "이번 주 새 소식 모음", at: at(21, 8, 30), mark: .missed),
        ])

    private func show(_ box: CheckBox, size: CGSize = CGSize(width: 820, height: 820), dark: Bool = true) -> NSWindow {
        Stage.show(size: size, dark: dark) {
            ScheduleCheckView(state: box.state, now: ScheduleFixture.now, canChange: box.canChange, text: ScheduleFixture.text, send: box.send)
                .padding(12)
        }
    }

    private func press(_ window: NSWindow, _ id: String, _ box: CheckBox, _ expected: [ScheduleAction] = []) async throws {
        let before = box.sent.count
        try await Stage.press(window, id)
        _ = await waitUntil(timeout: .seconds(3)) { box.sent.count >= before + expected.count }
        #expect(Array(box.sent.dropFirst(before)) == expected, "\(id)")
    }

    private func shows(_ window: NSWindow, _ words: String) async -> Bool {
        await waitUntil(timeout: .seconds(5)) { Stage.allText(window).contains(words) }
    }

    @Test("단추마다 제 일을 한 번 보낸다")
    func everyButton() async throws {
        let box = CheckBox(Self.sample)
        box.state.canLoadMore = true
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.check.overdue", box, [.runOverdue])
        try await press(window, "schedule.check.recheck", box, [.recheck])
        try await press(window, "schedule.check.finding.f1", box, [.select(.artifact("chart"))])
        try await press(window, "schedule.check.finding.f2", box, [.select(Self.id("news"))])
        try await press(window, "schedule.check.finding.f3", box, [.edit(Self.id("report"), .results)])
        // 직원이 다르면 번호가 같아도 다른 기록이다.
        try await press(window, "schedule.check.ack.atlas/i1", box, [.acknowledge(incident: "atlas/i1")])
        try await press(window, "schedule.check.ack.mira/i1", box, [.acknowledge(incident: "mira/i1")])
        try await press(window, "schedule.check.problems", box, [.showOnlyProblems(true)])
        try await press(window, "schedule.check.run.r1", box, [.openRun(Self.id("flight"), runID: "s1")])
        try await press(window, "schedule.check.more", box, [.loadMoreRecent])
        box.state.onlyProblems = true
        #expect(await shows(window, "모두 보기"))
        try await press(window, "schedule.check.problems", box, [.showOnlyProblems(false)])
    }

    @Test("이름과 상태를 글로도 읽을 수 있다")
    func spoken() async throws {
        let window = show(CheckBox(Self.sample))
        defer { RowInteraction.close(window) }
        #expect(await shows(window, "마지막 신호 8초 전. 밀린 예약 1개"))
        #expect(try await Stage.node(window, "schedule.check.finding.f3").label == "주간 업무 보고 초안 고치기")
        #expect(try await Stage.node(window, "schedule.check.finding.f1").label == "반년 지출 흐름 보기")
        #expect(try await Stage.node(window, "schedule.check.ack.atlas/i1").label == "반년 지출 흐름 문제 확인함")
        #expect(try await Stage.node(window, "schedule.check.run.r3").label == "이번 주 새 소식 모음, 12/21 월 오전 8:30, 놓침")
        for words in ["예약 검사, 3개", "문제 기록, 2개", "알림 보냄", "저절로 해결됨", "로그인, 가계부 자료를 읽지 못함", "2분 5초", "내 답 기다림"] {
            #expect(Stage.allText(window).contains(words), "\(words)")
        }
        #expect(!Stage.exists(window, "schedule.check.more"))
    }

    @Test("실행기 신호: 모름, 멈춤, 끊김")
    func runner() async throws {
        let box = CheckBox(Self.sample)
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(await shows(window, "정상으로 돌고 있어요"))
        box.state.runner = .stalled(seconds: 723)
        #expect(await shows(window, "실행기가 멈춘 것 같아요"))
        #expect(await shows(window, "마지막 신호 12분 3초 전."))
        box.state.runner = .unknown
        #expect(await shows(window, "상태를 알 수 없어요"))

        // 끊기면 옛 신호로 정상이라고 말하지 않고, 바꾸는 단추만 잠근다.
        box.state.runner = .alive(seconds: 8)
        box.canChange = false
        #expect(await shows(window, "Hermes와 다시 연결되면 확인할 수 있어요."))
        #expect(!Stage.allText(window).contains("정상으로 돌고 있어요"))
        for id in ["schedule.check.overdue", "schedule.check.recheck", "schedule.check.finding.f3", "schedule.check.ack.atlas/i1"] {
            #expect(!Stage.isEnabled(try await Stage.node(window, id)), "\(id)")
            try await press(window, id, box)
        }
        try await press(window, "schedule.check.finding.f2", box, [.select(Self.id("news"))])
        try await press(window, "schedule.check.run.r2", box, [.openRun(Self.id("mail"), runID: "s2")])
    }

    @Test("밀린 예약이 없거나 실행하는 중이면 다시 누를 수 없다")
    func overdue() async throws {
        let box = CheckBox(Self.sample)
        box.state.overdue = 0
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.check.overdue", box)
        box.state.overdue = 2
        box.state.runningOverdue = true
        #expect(await shows(window, "실행하는 중"))
        try await press(window, "schedule.check.overdue", box)
        box.state.checking = true
        #expect(await shows(window, "검사하는 중"))
        try await press(window, "schedule.check.recheck", box)
    }

    @Test("확인한 문제는 다시 알리지 않는다고 말하고 단추를 거둔다")
    func acknowledged() async throws {
        let box = CheckBox(Self.sample)
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(await shows(window, "문제 기록, 2개"))
        #expect(!Stage.allText(window).contains("같은 문제는 다시 알리지 않아요"))
        box.state.incidents[0].busy = true
        #expect(await waitUntil { RowInteraction.find(window, identifier: "schedule.check.ack.atlas/i1").first.map(Stage.isEnabled) == false })
        try await press(window, "schedule.check.ack.atlas/i1", box)
        box.state.incidents[0].busy = false
        box.state.incidents[0].state = .closed
        #expect(await shows(window, "같은 문제는 다시 알리지 않아요"))
        #expect(await shows(window, "문제 기록, 1개"))
        #expect(!Stage.exists(window, "schedule.check.ack.atlas/i1"))
        #expect(Stage.exists(window, "schedule.check.ack.mira/i1"))
    }

    @Test("읽지 못한 직원과 옮기는 중인 예약을 적고, 그동안 다 괜찮다고 말하지 않는다")
    func partial() async throws {
        var state = Self.sample
        state.findings = []
        let box = CheckBox(state)
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(await shows(window, "고칠 것이 없어요"))
        #expect(!Stage.exists(window, "schedule.check.unreadable"))
        #expect(!Stage.exists(window, "schedule.check.moving"))
        box.state.unreadable = ["미라", "노바"]
        box.state.moving = 3
        #expect(await shows(window, "예약을 읽지 못한 직원: 미라, 노바"))
        #expect(await shows(window, "옮기는 중인 매일 예약 3개"))
        #expect(await shows(window, "읽은 예약 가운데 고칠 것은 없어요"))
        #expect(!Stage.allText(window).contains("고칠 것이 없어요"))
        box.state.checking = true
        #expect(await shows(window, "예약을 검사하고 있어요"))
    }

    @Test("비어 있음, 읽는 중, 읽지 못함")
    func phases() async throws {
        let box = CheckBox(ScheduleCheckState())
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(await shows(window, "문제 기록을 읽고 있어요"))
        #expect(await shows(window, "최근 실행을 읽고 있어요"))
        box.state.incidentsPhase = .ready
        box.state.recentPhase = .ready
        #expect(await shows(window, "남아 있는 문제가 없어요"))
        #expect(await shows(window, "아직 실행한 적이 없어요"))
        box.state.onlyProblems = true
        #expect(await shows(window, "문제가 있던 실행이 없어요"))
        box.state.incidentsPhase = .failed("이 Hermes에서는 문제 기록을 쓸 수 없어요")
        box.state.recentPhase = .failed("서버가 답하지 않았어요")
        #expect(await shows(window, "이 Hermes에서는 문제 기록을 쓸 수 없어요"))
        #expect(!Stage.allText(window).contains("남아 있는 문제가 없어요"))
        try await press(window, "schedule.check.incidents.retry", box, [.recheck])
        try await press(window, "schedule.check.recent.retry", box, [.recheck])
    }

    @Test("좁은 창에서도 단추가 창 안에 있다. 어둡게와 밝게 모두 그려진다", arguments: [true, false])
    func layout(dark: Bool) async throws {
        var state = Self.sample
        state.unreadable = ["노바"]
        state.moving = 2
        state.canLoadMore = true
        state.incidents[1].state = .closed
        state.findings[1] = ScheduleFinding(id: "f2", job: Self.id("news"), name: "이름이 아주 길어서 한 줄에 다 들어가지 않는 예약을 만들어 두면 어떻게 보이는지",
                                            text: "제시간에 실행하지 못했어요")
        let box = CheckBox(state)
        for (name, size) in [("wide", CGSize(width: 820, height: 900)), ("small", CGSize(width: 520, height: 900))] {
            let window = show(box, size: size, dark: dark)
            defer { RowInteraction.close(window) }
            for id in ["schedule.check.overdue", "schedule.check.recheck", "schedule.check.finding.f2", "schedule.check.ack.atlas/i1", "schedule.check.problems"] {
                let frame = try await Stage.node(window, id).frame
                #expect(window.frame.contains(frame), "\(name) \(id)")
            }
            try Stage.snapshot(window, name: "V4-check-\(name)-\(dark ? "dark" : "light")")
        }
    }
}
