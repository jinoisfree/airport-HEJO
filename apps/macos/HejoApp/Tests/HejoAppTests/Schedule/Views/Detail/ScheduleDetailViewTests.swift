// 상세 화면(T4의 V2 해당분): 상태마다 보이는 글과 단추, 눌렀을 때 넘기는 일, 잠금, 최근 실행, 어둡게·밝게 그림.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("예약 상세", .serialized, .oneWindow)
struct ScheduleDetailViewTests {
    typealias F = ScheduleDetailFixture

    // MARK: 그리기

    @Test("탑승권 머리, 할 일, 언제, 받을 곳, 다른 설정, 최근 실행이 보인다")
    func contents() async throws {
        let stage = ScheduleDetailStage(F.words {
            $0.places += [SchedulePlace(id: "email", kind: .messenger, title: "이메일", warning: "받을 곳을 아직 정하지 않았어요")]
            $0.facts = [ScheduleFact(label: "횟수", value: "12번 중 4번 실행")]
        })
        defer { stage.close() }
        #expect(try await stage.node("schedule.detail.pass").label == "영어 단어 5개, 미라, HJ029 공부")
        #expect(try await stage.node("schedule.detail.stub").label == "다음 실행 오늘 오후 5:00")
        for text in ["여행에서 쓸 영어 단어 5개를", "평일 오후 5:00", "HJ029 공부", "이메일", "받을 곳을 아직 정하지 않았어요",
                     "횟수", "12번 중 4번 실행", "최근 실행"] {
            #expect(stage.shows(text), "\(text)")
        }
        #expect(try await stage.node("schedule.detail.run.r1").label == "어제 오후 5:00, 성공, 52초")
        #expect(try await stage.node("schedule.detail.run.r2").label == "12/22 화 오후 5:00, 실패, 9초")
        #expect(stage.find("schedule.detail.alert").isEmpty)
        #expect(stage.find("schedule.detail.error").isEmpty)
        try await stage.press("schedule.detail.place.topic", expect: [.openTopic(F.id)])
    }

    @Test("탑승권 오른쪽 칸은 지금 상태를 말한다", arguments: [
        (ScheduleCondition.running, "지금 실행 중"), (.finished, "끝난 예약"), (.paused, "멈춘 예약"),
        (.broken, "일정 오류"), (.stalled, "예약 실행기가 멈췄어요"), (.scheduled, "다음 실행 내일 오전 7:00"),
    ])
    func stub(condition: ScheduleCondition, spoken: String) {
        let state = F.words { $0.condition = condition; $0.next = F.at(12, 25, 7) }
        #expect(ScheduleDetailPlan.stub(state, text: ScheduleFixture.text, now: ScheduleFixture.now).spoken == spoken)
    }

    @Test("모든 단추에 이름이 있다")
    func everyButtonIsNamed() async throws {
        let stage = ScheduleDetailStage(F.words {
            $0.alert = .init(mark: .failed, at: F.at(12, 24, 8), detail: "못 했어요")
            $0.pane = .notes(F.notes())
            $0.canLoadMoreRuns = true
        })
        defer { stage.close() }
        _ = try await stage.node("schedule.detail.primary")
        let buttons = RowInteraction.nodes(stage.window).filter { $0.role == "AXButton" && $0.identifier?.hasPrefix("schedule.") == true }
        #expect(buttons.count >= 8)
        for button in buttons { #expect(button.spoken != nil, "\(button.identifier ?? "")") }
    }

    // MARK: 아래쪽 단추

    @Test("큰 단추는 상태마다 맞는 일을 한 번 넘기고 진행 중에는 눌리지 않는다")
    func primary() async throws {
        let stage = ScheduleDetailStage(F.words())
        defer { stage.close() }
        let cases: [(ScheduleDetailState.Primary, String, ScheduleAction?)] = [
            (.run, "지금 실행", .run(F.id)), (.rerun, "지금 다시 실행", .run(F.id)), (.starting, "시작하는 중", nil),
            (.stop, "실행 멈추기", .openStopPane), (.stopping, "멈추는 중", nil), (.answer, "대화에서 답하기", .openTopic(F.id)),
            (.onceMore, "한 번 더 실행", .onceMore(F.id)), (.openArtifact, "아티팩트 열기", .openArtifact(F.id)),
        ]
        for (primary, title, action) in cases {
            stage.box.state.primary = primary
            #expect(await waitUntil { stage.find("schedule.detail.primary").first?.label == title }, "\(title)")
            #expect(try await stage.enabled("schedule.detail.primary") == (action != nil), "\(title)")
            try await stage.press("schedule.detail.primary", expect: action.map { [$0] } ?? [])
        }
        stage.box.state.primary = .none
        #expect(await stage.waitGone("schedule.detail.primary"))
    }

    @Test("옆 단추: 고치기, 다시 예약, 매일 새로 만들기 끄기")
    func secondary() async throws {
        let stage = ScheduleDetailStage(F.words())
        defer { stage.close() }
        let cases: [(ScheduleDetailState.Secondary, String, ScheduleAction)] = [
            (.edit, "고치기", .edit(F.id, .basic)), (.reschedule, "다시 예약", .edit(F.id, .basic)),
            (.turnOffDaily, "매일 새로 만들기 끄기", .turnOffDaily(F.id)),
        ]
        for (secondary, title, action) in cases {
            stage.box.state.secondary = secondary
            #expect(await waitUntil { stage.find("schedule.detail.secondary").first?.label == title }, "\(title)")
            try await stage.press("schedule.detail.secondary", expect: [action])
        }
        stage.box.state.secondary = .none
        #expect(await stage.waitGone("schedule.detail.secondary"))
    }

    @Test("⋯ 메뉴의 항목마다 맞는 일을 넘긴다", arguments: ScheduleDetailState.MenuItem.allCases)
    func menuItems(item: ScheduleDetailState.MenuItem) async throws {
        let (title, action): (String, ScheduleAction) = switch item {
        case .runWith: ("이번만 덧붙여 실행", .openPane(.runWith))
        case .notes: ("메모장", .openPane(.notes))
        case .pause: ("멈추기", .setOn(F.id, false))
        case .resume: ("다시 켜기", .setOn(F.id, true))
        case .at: ("다음 실행 시각 정하기", .openPane(.at))
        case .delete: ("지우기", .delete(F.id))
        }
        let stage = ScheduleDetailStage(F.words { $0.menu = ScheduleDetailState.MenuItem.allCases })
        defer { stage.close() }
        #expect(try await stage.node("schedule.detail.menu").spoken == "더 보기")
        let items = try await stage.menu(choose: title)
        #expect(Set(items.keys) == ["이번만 덧붙여 실행", "메모장", "멈추기", "다시 켜기", "다음 실행 시각 정하기", "지우기"])
        #expect(await waitUntil { !stage.box.sent.isEmpty })
        #expect(stage.box.sent == [action])
    }

    @Test("연결이 끊기면 바꾸는 단추만 잠기고 읽는 단추는 그대로다")
    func offline() async throws {
        let stage = ScheduleDetailStage(F.words {
            $0.alert = .init(mark: .failed, at: F.at(12, 24, 8), detail: "못 했어요")
            $0.canLoadMoreRuns = true
        })
        defer { stage.close() }
        stage.knobs.canChange = false
        for id in ["schedule.detail.primary", "schedule.detail.secondary", "schedule.detail.skip"] {
            #expect(await stage.waitEnabled(id, false), "\(id)")
            try await stage.press(id)
        }
        #expect(try await stage.menu() == ["이번만 덧붙여 실행": false, "메모장": true, "멈추기": false, "다음 실행 시각 정하기": false, "지우기": false])
        try await stage.press("schedule.detail.runs.more", expect: [.loadMoreRuns])
        try await stage.press("schedule.detail.place.topic", expect: [.openTopic(F.id)])

        // 요청이 진행 중일 때도 같다.
        stage.knobs.canChange = true
        #expect(await stage.waitEnabled("schedule.detail.primary", true))
        stage.box.state.busy = true
        #expect(await stage.waitEnabled("schedule.detail.primary", false))
        try await stage.press("schedule.detail.primary")
    }

    // MARK: 출처

    @Test("HEJO 내부용은 단추를 하나도 보이지 않는다")
    func hejoInternal() async throws {
        let stage = ScheduleDetailStage(F.words {
            $0.source = .hejoInternal
            $0.condition = .paused
            $0.places = []
            $0.primary = .none
            $0.secondary = .none
            $0.menu = []
        })
        defer { stage.close() }
        _ = try await stage.node("schedule.detail.pass")
        for id in ["schedule.detail.primary", "schedule.detail.secondary", "schedule.detail.menu", "schedule.pane.paused"] {
            #expect(stage.find(id).isEmpty, "\(id)")
        }
    }

    @Test("아티팩트 줄은 열기와 끄기만 있다")
    func artifact() async throws {
        let stage = ScheduleDetailStage(F.artifact())
        defer { stage.close() }
        try await stage.press("schedule.detail.place.artifact", expect: [.openArtifact(F.artifactID)])
        try await stage.press("schedule.detail.primary", expect: [.openArtifact(F.artifactID)])
        try await stage.press("schedule.detail.secondary", expect: [.turnOffDaily(F.artifactID)])
        #expect(stage.find("schedule.detail.menu").isEmpty)
        #expect(!stage.shows("최근 실행"), "읽을 기록이 없으면 제목도 없다")
    }

    // MARK: 알림

    @Test("알림은 언제 무엇이 잘못됐는지 말하고 이번은 넘어가기를 넘긴다")
    func alert() async throws {
        let stage = ScheduleDetailStage(F.words {
            $0.alert = .init(mark: .failed, at: F.at(12, 24, 8), detail: "가계부 자료를 읽지 못했어요.")
        })
        defer { stage.close() }
        #expect(await stage.waitFor("오늘 오전 8:00에 실패했어요"))
        #expect(stage.shows("가계부 자료를 읽지 못했어요."))
        try await stage.press("schedule.detail.skip", expect: [.skip(F.id)])

        stage.box.state.alert = .init(mark: .needsAnswer, at: F.at(12, 24, 14), detail: "보내도 될까요?", canSkip: false)
        #expect(await stage.waitFor("내 답을 기다리고 있어요"))
        #expect(await stage.waitGone("schedule.detail.skip"))
        stage.box.state.alert = nil
        #expect(await stage.waitGone("schedule.detail.alert"))
    }

    @Test("알림의 제목", arguments: [
        (ScheduleMark.missed, "12/21 월 오전 8:30 실행을 놓쳤어요"), (.undelivered, "12/21 월 오전 8:30 결과를 보내지 못했어요"),
        (.unknown, "12/21 월 오전 8:30 결과 모름"),
    ])
    func alertTitle(mark: ScheduleMark, title: String) {
        let alert = ScheduleDetailState.Alert(mark: mark, at: F.at(12, 21, 8, 30), detail: "")
        #expect(ScheduleDetailPlan.alertTitle(alert, text: ScheduleFixture.text, now: ScheduleFixture.now) == title)
        let undated = ScheduleDetailState.Alert(mark: .failed, at: nil, detail: "")
        #expect(ScheduleDetailPlan.alertTitle(undated, text: ScheduleFixture.text, now: ScheduleFixture.now) == "실패했어요")
    }

    @Test("오류는 위에 보이고 나머지는 그대로다")
    func error() async throws {
        let stage = ScheduleDetailStage(F.words { $0.error = "Hermes에 연결하지 못했어요" })
        defer { stage.close() }
        #expect(try await stage.node("schedule.detail.error").spoken == "오류: Hermes에 연결하지 못했어요")
        #expect(try await stage.enabled("schedule.detail.primary"))
    }

    // MARK: 최근 실행

    @Test("기록을 누르면 답이 펼쳐지고 대화에서 보기는 대화가 있을 때만 나온다")
    func runs() async throws {
        let stage = ScheduleDetailStage(F.words { $0.canLoadMoreRuns = true })
        defer { stage.close() }
        #expect(!stage.shows("aisle"))
        try await stage.press("schedule.detail.run.r1")
        #expect(await stage.waitFor("aisle"))
        #expect(try await stage.node("schedule.detail.run.r1").value == "펼쳐짐")
        try await stage.press("schedule.detail.run.topic", expect: [.openTopic(F.id)])

        try await stage.press("schedule.detail.run.r2")
        #expect(await stage.waitFor("모델이 답하지 않았어요."))
        #expect(!stage.shows("aisle"), "하나만 펼친다")
        #expect(stage.find("schedule.detail.run.topic").isEmpty)
        try await stage.press("schedule.detail.run.r2")
        #expect(await waitUntil { !stage.shows("모델이 답하지 않았어요.") })

        #expect(try await !stage.enabled("schedule.detail.run.r3"), "볼 것이 없는 줄은 펼치지 않는다")
        try await stage.press("schedule.detail.runs.more", expect: [.loadMoreRuns])
    }

    @Test("답은 펼칠 때 한 번 읽고, 읽지 못하면 다시 읽을 수 있다")
    func answer() async throws {
        let stage = ScheduleDetailStage(F.words { $0.runs[0].answer = .unread })
        defer { stage.close() }
        #expect(stage.box.sent.isEmpty, "펼치기 전에는 읽지 않는다")
        try await stage.press("schedule.detail.run.r1", expect: [.readAnswer(runID: "r1")])
        #expect(await stage.waitFor("답을 읽고 있어요"))
        stage.box.state.runs[0].answer = .loading
        stage.box.state.runs[0].answer = .failed("답을 읽지 못했어요")
        #expect(await stage.waitFor("답을 읽지 못했어요"))
        try await stage.press("schedule.detail.run.answer.retry", expect: [.readAnswer(runID: "r1")])
        stage.box.state.runs[0].answer = .text("오늘의 단어예요")
        #expect(await stage.waitFor("오늘의 단어예요"))
        stage.box.state.runs[0].answer = .empty
        #expect(await stage.waitFor("남긴 답이 없어요"))
        #expect(stage.box.sent == [.readAnswer(runID: "r1"), .readAnswer(runID: "r1")])
    }

    @Test("점검에서 고른 실행은 기록을 다 읽은 뒤에 펼쳐진다")
    func requestedRun() async throws {
        let rows = F.words().runs
        let stage = ScheduleDetailStage(F.words { $0.runs = []; $0.runsPhase = .loading; $0.openRun = "r2" })
        defer { stage.close() }
        #expect(await stage.waitFor("기록을 불러오고 있어요"))
        stage.box.state.runs = rows
        stage.box.state.runsPhase = .ready
        #expect(await stage.waitFor("모델이 답하지 않았어요."))
        #expect(try await stage.node("schedule.detail.run.r2").value == "펼쳐짐")
    }

    @Test("기록을 읽는 중, 읽지 못함, 없음")
    func runPhases() async throws {
        let stage = ScheduleDetailStage(F.words { $0.runs = []; $0.runsPhase = .loading })
        defer { stage.close() }
        #expect(await stage.waitFor("기록을 불러오고 있어요"))
        stage.box.state.runsPhase = .failed("시간이 넘었어요")
        #expect(await stage.waitFor("시간이 넘었어요"))
        try await stage.press("schedule.detail.runs.retry", expect: [.retryRuns])
        stage.box.state.runsPhase = .ready
        #expect(await stage.waitFor("아직 실행한 적이 없어요. 첫 실행은 12월 24일(목) 오후 5:00이에요."))
    }

    // MARK: 그림

    @Test("어둡게와 밝게 모두 그려진다", arguments: [true, false])
    func shots(dark: Bool) async throws {
        let tone = dark ? "dark" : "light"
        let scenes: [(String, ScheduleDetailState)] = [
            ("base", F.words { $0.canLoadMoreRuns = true }),
            ("bad", F.artifact {
                $0.alert = .init(mark: .failed, at: F.at(12, 24, 8), detail: "가계부 자료를 읽지 못했어요. 12월 23일에 만든 것이 그대로 남아 있습니다.")
            }),
            ("paused", F.words {
                $0.condition = .paused
                $0.pauseNote = "여행 다녀올 때까지"
                $0.menu = [.runWith, .notes, .resume, .at, .delete]
            }),
            ("notes", F.words {
                $0.pane = .notes(F.notes([ScheduleNote(key: "지난 최저가", value: "89,000원"),
                                          ScheduleNote(key: "본 항공편", value: "아침 7시 출발\n점심 12시 출발"),
                                          ScheduleNote(key: "긴 기록", value: "앞부분만 읽혔어요", editable: false)]))
            }),
            ("at", F.words { $0.pane = .at(revive: false) }),
            ("runWith", F.words { $0.pane = .runWith; $0.error = "Hermes에 연결하지 못했어요. 연결을 확인해 주세요" }),
            ("stop", F.words { $0.condition = .running; $0.primary = .stop; $0.pane = .stop }),
            ("long", F.words {
                $0.name = "매주 월요일 아침에 보내는 아주 길고 긴 이름의 주간 업무 보고 초안"
                $0.staff = ScheduleStaff(profile: "nova", name: "이름이 아주 긴 직원 노바노바노바노바")
                $0.condition = .stalled
                $0.alert = .init(mark: .undelivered, at: F.at(12, 24, 8), detail: "텔레그램이 받지 않았어요.")
                $0.places = [SchedulePlace(id: "lost", kind: .lost, title: "받을 대화가 없어졌어요"),
                             SchedulePlace(id: "email", kind: .messenger, title: "이메일", warning: "받을 곳을 아직 정하지 않았어요")]
                $0.facts = [ScheduleFact(label: "바뀔 때만", value: "https://example.com/a-very-long-path/without-any-break/that-should-wrap-inside-the-card"),
                            ScheduleFact(label: "모델 제공자", value: "OpenRouter")]
            }),
        ]
        for (name, state) in scenes {
            let stage = ScheduleDetailStage(state, dark: dark, height: 640)
            defer { stage.close() }
            _ = try await stage.node("schedule.detail.pass")
            if name == "base" { try await stage.press("schedule.detail.run.r1") }
            try await stage.snapshot("V2-\(name)-\(tone)")
        }
    }
}

extension ScheduleDetailFixture {
    /// 시안의 `반년 지출 흐름`(아티팩트 갱신).
    static func artifact(_ edit: (inout ScheduleDetailState) -> Void = { _ in }) -> ScheduleDetailState {
        var state = ScheduleDetailState(
            id: artifactID, name: "반년 지출 흐름", staff: ScheduleFixture.head, source: .artifact, condition: .scheduled,
            caption: "아티팩트 갱신", next: at(12, 25, 8), ask: "가계부를 읽고 반년 지출 흐름을 새로 만들어 줘", when: "매일 오전 8:00")
        state.weekdays = Set(0...6)
        state.places = [SchedulePlace(id: "artifact", kind: .artifact, title: "아티팩트 새 판으로 저장")]
        state.primary = .openArtifact
        state.secondary = .turnOffDaily
        edit(&state)
        return state
    }
}
