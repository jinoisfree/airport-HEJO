// 다섯 칸 창의 규칙: 문장과 일정, 직원 바꾸기, 저장할 수 없는 까닭, 저장할 값, 첫 실행.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("다섯 칸 창의 규칙")
struct ScheduleEditorDeskTests {
    typealias F = ScheduleEditorFixture
    private let now = ScheduleFixture.now

    private func desk(_ state: ScheduleEditorState, zone: TimeZone = ScheduleFixture.seoul) -> ScheduleEditorDesk {
        var desk = ScheduleEditorDesk(isNew: state.mode == .create, initial: state.initial, now: now, zone: zone)
        desk.settle(state.choices)
        return desk
    }

    private func written(_ text: String = "평일 아침 9시에 오늘 일정을 정리해 줘") -> ScheduleEditorDesk {
        var desk = desk(F.create())
        desk.write(text, now: now)
        return desk
    }

    private func problem(_ desk: ScheduleEditorDesk, _ choices: ScheduleChoices = F.atlas) -> ScheduleEditorDesk.Problem? {
        desk.problem(now: now, staff: F.staff, choices: choices)
    }

    // MARK: 문장과 일정

    @Test("견본 문장 여섯은 모두 일정과 할 일로 나뉜다")
    func examples() {
        let expected: [(ScheduleRuleDraft.Kind, Int?, String)] = [
            (.daily, 7 * 60, "오늘 일정, 날씨, 급한 메일을 정리해 줘"), (.every, nil, "메일을 보고 답이 급한 것만 알려 줘"),
            (.weekly, 18 * 60, "이번 주에 한 일과 남은 일을 정리해 줘"), (.weekdays, 18 * 60, "관심 분야의 새 소식 다섯 개를 골라 줘"),
            (.every, nil, "이 상품 가격을 보고 내려가면 알려 줘:"), (.monthly, 10 * 60, "관리비 낼 날이라고 알려 줘"),
        ]
        #expect(ScheduleEmptyView.examples.count == expected.count)
        for (example, want) in zip(ScheduleEmptyView.examples, expected) {
            let desk = written(example.text), saved = desk.payload
            #expect(saved.rule.kind == want.0 && saved.ask == want.2, "\(example.title)")
            if let time = want.1 { #expect(saved.rule.time == time) }
            #expect(problem(desk) == nil)
        }
    }

    @Test("새 예약의 시간대는 이 Mac, 고치기에서는 저장된 대로다")
    func timeZone() {
        #expect(desk(F.create()).draft.rule.timeZone == "Asia/Seoul")
        #expect(desk(F.create(), zone: TimeZone(identifier: "America/New_York")!).draft.rule.timeZone == "America/New_York")
        #expect(desk(F.edit()).draft.rule.timeZone == nil)
        #expect(!desk(F.create()).isDirty, "기본값은 쓰던 내용이 아니다")
    }

    @Test("문장을 고치면 일정이 따라 바뀌고, 손으로 고른 뒤에는 바뀌지 않는다")
    func manual() {
        var desk = written()
        #expect(desk.hint?.matched == true)
        desk.write("매주 월요일 오후 3시에 회의 자료를 모아 줘", now: now)
        #expect(desk.draft.rule.kind == .weekly && desk.draft.rule.weekdays == [1] && desk.draft.rule.time == 900)
        desk.write("회의 자료를 모아 줘", now: now)
        #expect(desk.draft.rule.kind == nil, "일정 말을 지우면 읽었던 일정도 없어진다")

        desk.choose(.daily, now: now)
        #expect(desk.draft.ruleIsManual)
        desk.write("매주 월요일 오후 3시에 회의 자료를 모아 줘", now: now)
        #expect(desk.draft.rule.kind == .daily)
        #expect(desk.draft.ask == "회의 자료를 모아 줘")
        #expect(desk.hint?.text == "문장의 시각 대신 아래에서 고른 일정으로 실행해요.")
    }

    @Test("애매하면 짐작하지 않고 고르게 한다")
    func ambiguous() {
        var desk = written("매일 9시에 메일을 정리해 줘")
        #expect(desk.draft.rule.kind == nil)
        #expect(desk.hint?.text == "언제 할지 정확히 읽지 못했어요. 아래에서 골라 주세요.")
        #expect(problem(desk) == .init(tab: .basic, text: "언제 할지 골라 주세요"))
        desk.choose(.daily, now: now)
        #expect(problem(desk) == nil)
        #expect(desk.payload.ask == "매일 9시에 메일을 정리해 줘", "읽지 못한 문장은 자르지 않는다")
    }

    @Test("시각이 없는 문장은 시각을 정해야 저장된다")
    func missingTime() {
        var desk = written("매일 뉴스를 요약해 줘")
        #expect(desk.draft.rule.kind == .daily && desk.draft.rule.time == nil)
        #expect(desk.hint?.text == "몇 시에 할지 아래에서 정해 주세요.")
        #expect(problem(desk)?.tab == .basic)
        desk.choose { $0.time = 420 }
        #expect(problem(desk) == nil)
    }

    @Test("`30분 뒤`는 시간대를 바꾸면 그 시간대로 다시 읽는다")
    func relativeTime() {
        var desk = written("30분 뒤에 빨래를 꺼내라고 알려 줘")
        #expect(desk.draft.rule.time == 16 * 60 + 52)
        desk.setTimeZone("UTC", now: now)
        #expect(desk.draft.rule.time == 7 * 60 + 52 && desk.draft.rule.timeZone == "UTC")
        #expect(desk.preview(now: now, text: ScheduleFixture.text).main == "12월 24일(목) 오후 4:52")
    }

    @Test("저장된 할 일에 있던 때의 말은 일정으로 읽지 않는다")
    func storedText() {
        var desk = desk(F.edit { $0.initial.ask = "매일 아침 9시에 온 메일을 정리해 줘" })
        #expect(desk.draft.rule.kind == .weekdays && desk.draft.text == "매일 아침 9시에 온 메일을 정리해 줘")
        desk.write("매일 아침 9시에 온 메일을 짧게 정리해 줘", now: now)
        #expect(desk.draft.rule == ScheduleRuleDraft(kind: .weekdays, time: 14 * 60))
        #expect(desk.draft.ask == "매일 아침 9시에 온 메일을 짧게 정리해 줘")
    }

    // MARK: 직원

    @Test("새 직원에게 없는 것은 알리고 뺀다")
    func moveStaff() {
        var desk = written()
        desk.draft.skills = ["mail-digest", "weekly-report"]
        desk.draft.references = ["j1", "j2"]
        desk.choose(model: .named("flow-1"), provider: "river")
        desk.draft.tools = .only(["web", "file"])
        let before = desk.draft

        desk.choose(staff: "mira", topics: F.topics, projects: F.projects)
        #expect(desk.draft.references.isEmpty && desk.draft.destination == .topic("head"), "관제실은 누구의 결과든 받는다")
        #expect(problem(desk, ScheduleChoices(profile: "mira", phase: .loading))?.text == "이 직원에게 있는 스킬과 모델을 확인하고 있어요")
        #expect(problem(desk, F.atlas) != nil, "옛 직원의 선택지로는 확인한 것이 아니다")
        desk.settle(F.atlas)
        #expect(desk.draft.skills.count == 2)
        desk.settle(F.mira)
        #expect(desk.draft.skills == ["mail-digest"])
        #expect(desk.draft.model == .inherit && desk.draft.provider.isEmpty)
        #expect(desk.draft.tools == .only(["web"]))
        #expect(desk.dropped == ["참고할 예약 2개", "스킬 ‘weekly-report’", "모델 ‘flow-1’", "도구 ‘파일’"])
        #expect(problem(desk, F.mira) == nil)

        desk.choose(staff: "atlas", topics: F.topics, projects: F.projects)
        #expect(desk.draft == before && desk.dropped.isEmpty, "되돌아오면 골라 둔 것이 돌아온다")
    }

    @Test("새 직원이 없는 대화와 프로젝트는 뺀다")
    func moveDestination() {
        for (place, kept, dropped) in [
            (ScheduleDraft.Destination.topic("work"), false, "받을 대화 ‘HJ036 업무, 분기 업무 보고’"), (.newTopic(projectID: "p1"), false, "새 대화 ‘업무’"),
            (.topic("study"), true, ""), (.topic("lost"), false, "받을 대화"),
        ] {
            var desk = written()
            desk.draft.destination = place
            desk.choose(staff: "mira", topics: F.topics, projects: F.projects)
            #expect(desk.draft.destination == (kept ? place : .none))
            #expect(desk.dropped == (kept ? [] : [dropped]))
        }
    }

    @Test("고른 도구가 모두 없어도 모든 도구로 넓히지 않는다")
    func keepsToolLimit() {
        var desk = written()
        desk.draft.tools = .only(["file"])
        desk.choose(staff: "mira", topics: F.topics, projects: F.projects)
        desk.settle(F.mira)
        #expect(desk.draft.tools == .only([]))
    }

    @Test("견본이 채운 스킬도 이 직원에게 있는지 확인한다")
    func templateSkills() {
        var state = F.create { $0.initial.skills = ["mail-digest", "none-such"] }
        state.choices = ScheduleChoices(profile: "atlas", phase: .loading)
        var desk = desk(state)
        desk.write("평일 아침 9시에 메일을 정리해 줘", now: now)
        #expect(problem(desk, state.choices) != nil)
        #expect(problem(desk, ScheduleChoices(profile: "atlas", phase: .failed("x")))?.text == "이 직원에게 있는 스킬과 모델을 확인하지 못했어요")
        desk.settle(F.atlas)
        #expect(desk.draft.skills == ["mail-digest"] && desk.dropped == ["스킬 ‘none-such’"])
    }

    // MARK: 저장할 수 없는 까닭

    /// 값, 고칠 칸. Hermes가 거절하거나 다르게 받아들이는 조합이다.
    @Test func blocks() {
        let cases: [(String, ScheduleEditorDesk.Tab, (inout ScheduleEditorDesk) -> Void)] = [
            ("직원 없음", .basic, { $0.draft.profile = "" }),
            ("떠난 직원", .basic, { $0.draft.profile = "left" }),
            ("할 일 비움", .basic, { $0.draft.ask = " \n" }),
            ("요일 없음", .basic, { $0.choose { $0.kind = .weekly; $0.weekdays = [] } }),
            ("지난 시각", .basic, { $0.choose { $0.kind = .once; $0.date = DateComponents(year: 2026, month: 12, day: 24); $0.time = 60 } }),
            ("잘못된 식", .basic, { $0.choose { $0.kind = .cron; $0.cron = "아침마다" } }),
            ("간격 0", .basic, { $0.choose { $0.kind = .every; $0.interval = 0 } }),
            ("빈 방 번호", .results, { $0.room = " " }),
            ("틀린 방 번호", .results, { $0.room = "방 1" }),
            ("빈 주소", .results, { $0.address = "" }),
            ("HEJO 주소", .results, { $0.address = "hejo_app:t1" }),
            ("저장만에 딸린 주소", .results, { $0.address = "local:t1" }),
            ("빈 지켜볼 주소", .materials, { $0.draft.monitor = .url("") }),
            ("웹이 아닌 주소", .materials, { $0.draft.monitor = .url("ftp://example.com") }),
            ("빈 지켜볼 스크립트", .materials, { $0.draft.monitor = .script(" ") }),
            ("스크립트 없이 스크립트만", .materials, { $0.draft.scriptOnly = true }),
            ("AI 없이 지켜보기", .materials, { ($0.draft.script, $0.draft.scriptOnly, $0.draft.monitor) = ("a.py", true, .script("b.py")) }),
            ("상대 경로 폴더", .materials, { $0.draft.workdir = "notes" }),
            ("상대 경로 파이썬", .materials, { $0.draft.interpreter = "python3" }),
            ("빈 모델 이름", .ai, { $0.choose(model: .named(" ")) }),
            ("제공자 없는 주소", .ai, { $0.draft.baseURL = "https://example.com/v1" }),
            ("웹이 아닌 모델 주소", .ai, { ($0.draft.provider, $0.draft.baseURL) = ("custom", "example.com") }),
            ("늦어도 되는 시간 초과", .rules, { $0.draft.graceMinutes = 1441 }),
            ("늦어도 되는 시간이 숫자가 아님", .rules, { $0.draft.graceMinutes = -1 }),
            ("횟수 0", .rules, { $0.draft.repeatTimes = 0 }),
        ]
        for (name, tab, change) in cases {
            var desk = written()
            change(&desk)
            #expect(problem(desk)?.tab == tab, "\(name)")
            #expect(problem(desk)?.text.isEmpty == false)
        }
    }

    @Test("할 일이 없어도 스킬이나 스크립트가 있으면 저장된다")
    func workWithoutText() {
        var desk = desk(F.create())
        desk.choose(.daily, now: now)
        #expect(problem(desk)?.text == "할 일을 적어 주세요")
        desk.draft.skills = ["mail-digest"]
        #expect(problem(desk) == nil && desk.payload.name == "mail-digest")
        (desk.draft.skills, desk.draft.script) = ([], "report.py")
        #expect(problem(desk) == nil && desk.payload.name == "report.py")
    }

    @Test("늦어도 되는 시간의 끝값과 간격 예약")
    func grace() {
        var desk = written()
        for minutes in [0, 1440] {
            desk.draft.graceMinutes = minutes
            #expect(problem(desk) == nil && desk.payload.graceMinutes == minutes)
        }
        desk.choose { ($0.kind, $0.unit, $0.interval) = (.every, .hours, 3) }
        desk.draft.graceMinutes = 5000
        #expect(problem(desk) == nil && desk.payload.graceMinutes == nil, "간격 예약에는 이 값을 보내지 않는다")
    }

    // MARK: 저장할 값

    @Test("고치기에서 손대지 않으면 모르는 값까지 그대로다")
    func untouched() {
        let state = F.edit(), desk = desk(state)
        var expected = state.initial
        expected.text = expected.ask
        #expect(!desk.isDirty && problem(desk) == nil)
        #expect(desk.payload == expected)
        #expect(desk.dropped.isEmpty)
    }

    @Test("적던 방 번호와 주소도 함께 저장하고, 새로 적은 글의 앞뒤 빈칸은 뺀다")
    func pendingPlaces() {
        var desk = written()
        (desk.room, desk.address) = (" team-1 ", "telegram:-100, slack")
        (desk.draft.name, desk.draft.workdir) = (" 아침 ", " ~/notes ")
        desk.draft.monitor = .url(" https://example.com ")
        #expect(problem(desk) == nil)
        #expect(desk.payload.deliver == ["room:team-1", "telegram:-100", "slack"])
        #expect(desk.payload.name == "아침" && desk.payload.workdir == "~/notes" && desk.payload.monitor == .url("https://example.com"))
        desk.addRoom()
        #expect(desk.draft.deliver == ["room:team-1"] && desk.room == nil)
        desk.room = "room:team-1@mira"
        desk.addRoom()
        #expect(desk.draft.deliver == ["room:team-1", "room:team-1@mira"])
    }

    @Test("한 번짜리는 횟수 1, 반복으로 바꾸면 그 1이 남지 않는다")
    func once() {
        var desk = written("내일 저녁 7시에 식당 예약을 확인해 줘")
        desk.draft.repeatTimes = 5
        #expect(desk.payload.repeatTimes == 1)

        var old = self.desk(F.edit {
            $0.initial.rule = ScheduleRuleDraft(kind: .once, time: 1140, date: DateComponents(year: 2026, month: 12, day: 25))
            $0.initial.repeatTimes = 1
        })
        #expect(old.payload.repeatTimes == 1)
        old.choose(.daily, now: now)
        #expect(old.payload.repeatTimes == nil)
    }

    @Test("스크립트만 실행하면 HEJO 대화로 보내지 않는다. 끄면 고른 대화가 돌아온다")
    func scriptOnly() {
        var desk = written()
        (desk.draft.script, desk.draft.scriptOnly) = ("report.py", true)
        #expect(problem(desk) == nil && !desk.toHejo && desk.payload.destination == .none)
        desk.draft.scriptOnly = false
        #expect(desk.payload.destination == .topic("head"))
    }

    @Test("제공자를 바꾸면 다른 제공자의 모델을 보내지 않고, 고정은 제공자를 비운다")
    func provider() {
        var desk = written()
        desk.choose(model: .named("flow-1"), provider: "river")
        desk.choose(provider: "river")
        #expect(desk.draft.model == .named("flow-1"), "같은 제공자를 다시 골라도 모델은 남는다")
        desk.choose(provider: "cloud")
        #expect(desk.draft.model == .inherit && desk.draft.provider == "cloud")
        desk.choose(model: .pinCurrent)
        #expect(desk.draft.provider.isEmpty)
    }

    // MARK: 첫 실행

    @Test("첫 실행과 그다음 두 번을 이 Mac의 시각으로 보인다")
    func preview() {
        let text = ScheduleFixture.text
        var desk = written()
        // 2026-12-24는 목요일이다. 평일이라 토·일을 건너뛴다.
        #expect(desk.preview(now: now, text: text)
            == .init(title: "첫 실행", main: "12월 25일(금) 오전 9:00", sub: ["그다음 12월 28일(월), 12월 29일(화)"]))
        desk.setTimeZone("America/New_York", now: now)
        // 뉴욕 24일(목) 오전 9시는 서울 24일 오후 11시다.
        let abroad = desk.preview(now: now, text: text)
        #expect(abroad.main == "12월 24일(목) 오후 11:00" && abroad.sub.last == "이 Mac의 시각으로 바꿔 적었어요.")
        desk.setTimeZone("Asia/Seoul", now: now)
        desk.draft.repeatTimes = 1
        #expect(desk.preview(now: now, text: text).sub.isEmpty, "한 번만 돌면 그다음이 없다")
        desk.choose { ($0.kind, $0.interval, $0.unit) = (.every, 5, .days) }
        desk.draft.repeatTimes = nil
        // 매월 1일부터 5일마다: 26일, 31일, 그리고 다시 1일.
        #expect(desk.preview(now: now, text: text)
            == .init(title: "첫 실행", main: "12월 26일(토) 오전 9:00", sub: ["그다음 12월 31일(목), 1월 1일(금)"]))
    }
}
