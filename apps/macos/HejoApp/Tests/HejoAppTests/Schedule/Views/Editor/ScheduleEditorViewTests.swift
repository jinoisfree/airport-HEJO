// 다섯 칸 창을 실제 창에서 누르고 적어, 고친 값이 `save`에 그대로 담기는지 본다(T4의 V3 해당분).
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("다섯 칸 창", .serialized, .oneWindow)
struct ScheduleEditorViewTests {
    typealias F = ScheduleEditorFixture
    typealias Stage = ScheduleEditorStage

    /// 새 창에 문장까지 적은 상태.
    private func written() async throws -> Stage {
        let stage = Stage(F.create())
        try await stage.write("평일 아침 9시에 오늘 일정을 정리해 줘", in: "schedule.editor.text")
        return stage
    }

    private static func wall(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        ScheduleFixture.date(year, month, day, hour, minute, zone: .gmt)
    }

    // MARK: 기본

    @Test("빈 창: 견본이 보이고 저장이 잠겨 있으며 까닭을 알린다")
    func empty() async throws {
        let stage = Stage(F.create())
        defer { stage.close() }
        #expect(await stage.waitFor("견본을 눌러 시작할 수도 있어요."))
        #expect(await stage.waitFor("저장하려면: 언제 할지 골라 주세요"))
        #expect(try await !stage.enabled("schedule.editor.save"))
        #expect(try await !stage.enabled("schedule.editor.hold"))
        #expect(stage.box.sent.isEmpty, "아무것도 하지 않았으면 넘기는 일이 없다")
        try await stage.press("schedule.editor.talk", expect: [.closeEditor, .talkToHead])
        try await stage.press("schedule.editor.example.0")
        #expect(await stage.waitFor("‘매일 오전 7:00’ 일정으로 맞췄어요."))
        #expect(await stage.waitGone("schedule.editor.example.0"))
        #expect(await stage.waitFor("12월 25일(금) 오전 7:00"))
        let sent = try await stage.save()
        #expect(sent.draft.ask == "오늘 일정, 날씨, 급한 메일을 정리해 줘" && sent.draft.rule.kind == .daily && !sent.paused)
    }

    @Test("문장만 적어도 저장된다. 쓰던 내용이 있는지는 바뀔 때 한 번씩만 알린다")
    func sentence() async throws {
        let stage = try await written()
        defer { stage.close() }
        #expect(await stage.waitFor("‘평일 오전 9:00’ 일정으로 맞췄어요."))
        #expect(await stage.waitFor("12월 25일(금) 오전 9:00"))
        #expect(try await stage.save().draft == F.written())
        #expect(stage.dirties == [true])
        try await stage.write("", in: "schedule.editor.text")
        #expect(await waitUntil(timeout: .seconds(5)) { stage.dirties == [true, false] })
    }

    @Test("언제: 일곱 가지 반복과 그에 딸린 칸")
    func rules() async throws {
        let stage = try await written()
        defer { stage.close() }
        func rule(_ note: String, _ edit: (inout ScheduleRuleDraft) -> Void) async throws {
            let expected = F.written {
                edit(&$0.rule)
                $0.ruleIsManual = true
                if $0.rule.kind == .once { $0.repeatTimes = 1 }
            }
            #expect(try await stage.save().draft == expected, "\(note)")
        }
        try await stage.press("schedule.editor.kind.daily")
        try await stage.pick(.hourMinute, Self.wall(1970, 1, 1, 6, 45))
        try await rule("매일") { ($0.kind, $0.time) = (.daily, 405) }

        try await stage.press("schedule.editor.kind.weekly")
        try await stage.press("schedule.editor.day.0")
        try await stage.press("schedule.editor.day.1")
        try await rule("매주") { ($0.kind, $0.time, $0.weekdays) = (.weekly, 405, [0]) }

        try await stage.press("schedule.editor.kind.monthly")
        try await stage.menu("schedule.editor.month", "31일")
        #expect(await stage.waitFor("31일이 없는 달에는 실행하지 않아요."))
        try await rule("매월") { ($0.kind, $0.time, $0.weekdays, $0.dayOfMonth) = (.monthly, 405, [0], 31) }

        try await stage.press("schedule.editor.kind.once")
        try await stage.pick(.yearMonthDay, Self.wall(2027, 1, 3))
        try await rule("한 번") {
            ($0.kind, $0.time, $0.weekdays, $0.dayOfMonth) = (.once, 405, [0], 31)
            $0.date = DateComponents(year: 2027, month: 1, day: 3)
        }

        try await stage.press("schedule.editor.kind.every")
        try await stage.write("30", in: "schedule.editor.interval")
        try await stage.press("schedule.editor.unit.minutes")
        try await stage.press("schedule.editor.window")
        try await stage.menu("schedule.editor.window.from", "8시부터")
        try await stage.menu("schedule.editor.window.to", "18시까지")
        func after(_ rule: inout ScheduleRuleDraft) {
            (rule.time, rule.weekdays, rule.dayOfMonth, rule.interval) = (405, [0], 31, 30)
            rule.date = DateComponents(year: 2027, month: 1, day: 3)
            rule.window = .init(from: 8, to: 18)
        }
        try await rule("간격") {
            after(&$0)
            ($0.kind, $0.unit) = (.every, .minutes)
        }
        try await stage.write("3", in: "schedule.editor.interval")
        try await stage.press("schedule.editor.unit.days")
        #expect(await stage.waitFor("매월 1일부터 세요."))

        try await stage.press("schedule.editor.kind.cron")
        try await stage.write("0 7,19 * * *", in: "schedule.editor.cron")
        try await rule("직접 쓰기") {
            after(&$0)
            ($0.kind, $0.interval, $0.unit, $0.cron) = (.cron, 3, .days, "0 7,19 * * *")
        }
    }

    @Test("결과 받을 대화, 새 대화, 이름")
    func basics() async throws {
        let stage = try await written()
        defer { stage.close() }
        let titles = try await stage.menu("schedule.editor.topic", "HJ036 업무, 분기 업무 보고")
        #expect(titles == ["관제실, 오늘 할 일", "HJ036 업무, 분기 업무 보고", "새 대화 만들기", "HEJO 대화로 받지 않기"], "이 직원이 없는 대화는 고를 수 없다")
        try await stage.write("아침 정리", in: "schedule.editor.name")
        #expect(try await stage.save().draft == F.written { ($0.destination, $0.name) = (.topic("work"), "아침 정리") })
        try await stage.menu("schedule.editor.topic", "새 대화 만들기", "업무")
        #expect(try await stage.save().draft.destination == .newTopic(projectID: "p1"))
        try await stage.menu("schedule.editor.topic", "HEJO 대화로 받지 않기")
        #expect(try await stage.save().draft.destination == .none)
    }

    @Test("서버가 지원할 때만 고르기 카드 설정이 보이고, 일반 대화 한 곳만 고를 수 있다")
    func choiceOnly() async throws {
        let stage = Stage(F.edit {
            $0.tab = .results
            $0.initial.deliver = []
            $0.initial.failure = .same
        })
        defer { stage.close() }
        #expect(await stage.waitEnabled("schedule.editor.to.hejo", true))
        #expect(await stage.waitGone("schedule.editor.choiceOnly"))
        stage.box.state.choiceSupported = true
        try await stage.press("schedule.editor.choiceOnly")
        let titles = try await stage.menu("schedule.editor.topic", "새 대화 만들기", "업무")
        #expect(!titles.contains("관제실, 오늘 할 일"))
        let draft = try await stage.save().draft
        #expect(draft.choiceOnly && draft.destination == .newTopic(projectID: "p1"))
        try await stage.press("schedule.editor.to.telegram")
        #expect(await stage.waitEnabled("schedule.editor.save", false))
        try await stage.press("schedule.editor.choiceOnly")
        let changed = try await stage.save().draft
        #expect(!changed.choiceOnly && changed.deliver == ["telegram"])
    }

    @Test("직원을 바꾸면 선택지를 다시 읽고, 없는 것을 뺐다고 알린다")
    func moveStaff() async throws {
        let stage = Stage(F.edit {
            $0.initial.skills = ["mail-digest", "weekly-report"]
            ($0.initial.provider, $0.initial.model, $0.initial.references) = ("", .inherit, ["j1"])
            $0.initial.tools = .inherit
        })
        defer { stage.close() }
        #expect(!stage.shows("지난 기록과 메모장은 옮겨지지 않아요"))
        try await stage.press("schedule.editor.staff.mira", expect: [.loadChoices(profile: "mira")])
        #expect(await stage.waitFor("지난 기록과 메모장은 옮겨지지 않아요."))
        #expect(await stage.waitFor("미라에게 없는 것은 뺐어요: 참고할 예약 1개, 받을 대화 ‘HJ036 업무, 분기 업무 보고’"))
        #expect(await stage.waitEnabled("schedule.editor.save", false), "확인하기 전에는 보내지 않는다")
        stage.box.state.choices = F.mira
        #expect(await stage.waitFor("스킬 ‘weekly-report’"))
        let sent = try await stage.save().draft
        #expect(sent.profile == "mira" && sent.skills == ["mail-digest"] && sent.references.isEmpty && sent.destination == .none)
        #expect(sent.deliver == ["origin", "telegram:-100200", "newchat"])
    }

    // MARK: 결과 보내기

    @Test("결과 보내기: 여러 곳, 실패하면, 머리말, 답장")
    func results() async throws {
        let stage = try await written()
        defer { stage.close() }
        try await stage.tab(.results)
        #expect(stage.find("schedule.editor.attach").isEmpty, "메신저로 보내지 않으면 답장 설정이 없다")
        for id in ["inbox", "telegram", "discord"] { try await stage.press("schedule.editor.to.\(id)") }
        #expect(await stage.waitFor("디스코드: 받을 채널을 아직 정하지 않아서 지금은 보내지 못해요."))
        try await stage.menu("schedule.editor.to.bot", "미라의 봇 대화")
        try await stage.press("schedule.editor.to.discord")
        try await stage.press("schedule.editor.to.room")
        #expect(await stage.waitFor("저장하려면: 단체 대화방 번호를 적어 주세요"))
        try await stage.write("team-1", in: "schedule.editor.room")
        try await stage.command(#selector(NSResponder.insertNewline(_:)), in: "schedule.editor.room")
        #expect(await stage.waitFor("단체 대화방 team-1 빼기"))
        try await stage.press("schedule.editor.to.address")
        try await stage.write("slack:C1", in: "schedule.editor.address")
        try await stage.press("schedule.editor.address.add")
        try await stage.menu("schedule.editor.failure", "Hermes 받은함")
        try await stage.press("schedule.editor.wrap.off")
        try await stage.press("schedule.editor.attach")
        var expected = F.written {
            $0.deliver = ["inbox", "telegram", "bot-chat:mira", "room:team-1", "slack:C1"]
            ($0.failure, $0.wrap, $0.attach) = (.to("inbox"), false, true)
        }
        #expect(try await stage.save().draft == expected)

        try await stage.press("schedule.editor.place.slack:C1")
        try await stage.press("schedule.editor.to.all")
        try await stage.menu("schedule.editor.failure", "알리지 않기")
        try await stage.press("schedule.editor.wrap.on")
        try await stage.press("schedule.editor.attach")
        try await stage.press("schedule.editor.to.hejo")
        expected.deliver = ["inbox", "telegram", "bot-chat:mira", "room:team-1", "all"]
        (expected.failure, expected.wrap, expected.attach, expected.destination) = (.silent, true, false, .none)
        #expect(try await stage.save().draft == expected)

        try await stage.press("schedule.editor.to.local")
        #expect(try await stage.save().draft.deliver.isEmpty)
        try await stage.press("schedule.editor.to.hejo")
        #expect(try await stage.save().draft.destination == .topic("head"))
    }

    @Test("처음 보는 받을 곳은 그대로 보이고 뺄 수 있다")
    func unknownPlaces() async throws {
        let stage = Stage(F.edit { $0.tab = .results })
        defer { stage.close() }
        #expect(await stage.waitFor("예약을 만든 대화 빼기"))
        #expect(stage.shows("텔레그램 -100200 빼기"))
        #expect(stage.shows("newchat: 이 직원에게 연결되어 있지 않아요."))
        try await stage.press("schedule.editor.place.newchat")
        #expect(try await stage.save().draft.deliver == ["origin", "telegram:-100200"])
    }

    // MARK: 참고할 것

    @Test("참고할 것: 스킬 순서, 지난 결과, 다른 예약, 지켜보기, 스크립트, 폴더")
    func materials() async throws {
        let stage = try await written()
        defer { stage.close() }
        try await stage.tab(.materials)
        try await stage.menu("schedule.editor.skill.add", "weekly-report")
        try await stage.menu("schedule.editor.skill.add", "price-watch")
        try await stage.menu("schedule.editor.skill.add", "mail-digest")
        #expect(await stage.waitFor("고른 순서대로 읽어요."))
        try await stage.press("schedule.editor.skill.price-watch")
        try await stage.press("schedule.editor.remembers")
        try await stage.menu("schedule.editor.reference.add", "가격 지켜보기")
        try await stage.press("schedule.editor.monitor.url")
        #expect(await stage.waitFor("저장하려면: 지켜볼 주소나 스크립트를 적어 주세요"))
        #expect(try await !stage.enabled("schedule.editor.scriptOnly"), "지켜보기와 AI 없이는 함께 쓰지 못한다")
        try await stage.write("https://example.com/price", in: "schedule.editor.monitor.value")
        try await stage.write("report.py", in: "schedule.editor.script")
        try await stage.write("/usr/bin/python3", in: "schedule.editor.interpreter")
        try await stage.write("~/notes", in: "schedule.editor.workdir")
        var expected = F.written {
            ($0.skills, $0.remembers, $0.references) = (["weekly-report", "mail-digest"], true, ["j2"])
            ($0.monitor, $0.script) = (.url("https://example.com/price"), "report.py")
            ($0.interpreter, $0.workdir) = ("/usr/bin/python3", "~/notes")
        }
        #expect(try await stage.save().draft == expected)

        try await stage.press("schedule.editor.monitor.script")
        try await stage.write("watch.py", in: "schedule.editor.monitor.value")
        try await stage.press("schedule.editor.reference.j2")
        expected.monitor = .script("watch.py")
        expected.references = []
        #expect(try await stage.save().draft == expected)

        try await stage.press("schedule.editor.monitor.off")
        try await stage.press("schedule.editor.scriptOnly")
        #expect(await stage.waitEnabled("schedule.editor.monitor.url", false))
        (expected.monitor, expected.scriptOnly, expected.destination) = (.off, true, .none)
        #expect(try await stage.save().draft == expected)

        // HEJO 대화는 두 칸 모두에서 잠기고 까닭이 보인다.
        try await stage.tab(.results)
        #expect(await stage.waitFor("AI 없이 스크립트만 실행하면 대화 기록이 없어 HEJO 대화로 받을 수 없어요."))
        #expect(try await !stage.enabled("schedule.editor.to.hejo"))
        try await stage.tab(.basic)
        #expect(await stage.waitGone("schedule.editor.topic"))
        #expect(stage.shows("HEJO 대화로 받을 수 없어요."))
    }

    // MARK: AI

    @Test("AI: 제공자, 모델, 고정, 직접 적기, 생각 깊이, 도구, 주소")
    func ai() async throws {
        let stage = try await written()
        defer { stage.close() }
        try await stage.tab(.ai)
        try await stage.menu("schedule.editor.model", "강물", "flow-1")
        try await stage.menu("schedule.editor.effort", "더 깊게")
        try await stage.press("schedule.editor.tools.only")
        #expect(await stage.waitFor("하나도 고르지 않으면 도구 없이 답만 해요."))
        #expect(try await stage.save().draft.tools == .only([]))
        #expect(stage.find("schedule.editor.tool.moa").isEmpty, "준비되지 않은 도구는 보이지 않는다")
        try await stage.press("schedule.editor.tool.file")
        try await stage.press("schedule.editor.tool.web")
        var expected = F.written {
            ($0.provider, $0.model, $0.effort, $0.tools) = ("river", .named("flow-1"), .xhigh, .only(["file", "web"]))
        }
        #expect(try await stage.save().draft == expected)

        try await stage.menu("schedule.editor.provider", "직접 연결한 서버")
        try await stage.menu("schedule.editor.model", "직접 적기")
        try await stage.write("my-model", in: "schedule.editor.model.name")
        try await stage.write("http://127.0.0.1:8080/v1", in: "schedule.editor.baseURL")
        try await stage.press("schedule.editor.tool.file")
        (expected.provider, expected.model, expected.baseURL, expected.tools) = ("custom", .named("my-model"), "http://127.0.0.1:8080/v1", .only(["web"]))
        #expect(try await stage.save().draft == expected)

        try await stage.menu("schedule.editor.model", "지금 모델로 고정")
        try await stage.menu("schedule.editor.effort", "직원 설정 그대로")
        try await stage.press("schedule.editor.tools.inherit")
        #expect(await stage.waitFor("저장하면 지금 쓰는 모델의 이름으로 바뀌어요."))
        #expect(try await stage.save().draft == F.written { $0.model = .pinCurrent })
        try await stage.menu("schedule.editor.model", "직원 설정 그대로")
        #expect(try await stage.save().draft == F.written())
    }

    @Test("모르는 모델과 도구는 이름 그대로 보이고, 도구를 되돌릴 수 없으면 알린다")
    func unknownModel() async throws {
        let stage = Stage(F.edit { $0.tab = .ai; $0.toolsCannotInherit = true })
        defer { stage.close() }
        #expect(await stage.waitFor("strange-tool"))
        #expect(try await stage.node("schedule.editor.provider").value == "old-provider")
        #expect(try await stage.node("schedule.editor.model").value == "old-model")
        try await stage.press("schedule.editor.tools.inherit")
        #expect(await stage.waitFor("지금은 도구가 모두 꺼져 있어요."))
        #expect(try await stage.save().draft.tools == .inherit)
    }

    // MARK: 실행 규칙

    @Test("실행 규칙: 놓쳤을 때, 늦어도 되는 시간, 횟수, 시간대")
    func timing() async throws {
        let stage = try await written()
        defer { stage.close() }
        try await stage.tab(.rules)
        try await stage.press("schedule.editor.catchUp.skip")
        try await stage.write("90", in: "schedule.editor.grace")
        try await stage.press("schedule.editor.repeat.count")
        #expect(try await stage.field("schedule.editor.repeat.times").string == "5")
        try await stage.write("12", in: "schedule.editor.repeat.times")
        try await stage.menu("schedule.editor.zone", "뉴욕 시각")
        var expected = F.written {
            ($0.catchUp, $0.graceMinutes, $0.repeatTimes) = (false, 90, 12)
            $0.rule.timeZone = "America/New_York"
        }
        #expect(try await stage.save().draft == expected)

        for (id, words) in [("schedule.editor.grace", "늦어도 되는 시간을"), ("schedule.editor.repeat.times", "실행 횟수를")] {
            let old = try await stage.field(id).string
            try await stage.write("많이", in: id)
            #expect(await stage.waitFor("저장하려면: \(words)"))
            #expect(try await stage.field(id).string == "많이", "틀린 값도 지우지 않는다")
            #expect(try await !stage.enabled("schedule.editor.save"))
            try await stage.write(old, in: id)
        }
        try await stage.press("schedule.editor.catchUp.run")
        try await stage.write("", in: "schedule.editor.grace")
        try await stage.press("schedule.editor.repeat.forever")
        try await stage.menu("schedule.editor.zone", "직원의 기본 시간대")
        (expected.catchUp, expected.graceMinutes, expected.repeatTimes, expected.rule.timeZone) = (true, nil, nil, nil)
        #expect(try await stage.save().draft == expected)
        try await stage.press("schedule.editor.catchUp.auto")
        #expect(try await stage.save().draft.catchUp == nil)

        try await stage.tab(.basic)
        try await stage.press("schedule.editor.kind.once")
        try await stage.tab(.rules)
        #expect(await stage.waitGone("schedule.editor.grace"))
        #expect(stage.shows("한 번만 실행하는 예약이에요.") && stage.find("schedule.editor.repeat.count").isEmpty)
    }

    // MARK: 저장과 닫기

    @Test("새로 읽거나 저장이 실패해도 글과 커서가 남고, 새 창이면 다시 읽는다")
    func keepsWriting() async throws {
        let stage = try await written()
        defer { stage.close() }
        let field = try await stage.field("schedule.editor.text")
        field.setSelectedRange(NSRange(location: 3, length: 2))
        _ = try await stage.save()
        stage.box.state.saving = true
        #expect(await stage.waitFor("저장하고 있어요"))
        #expect(await stage.waitEnabled("schedule.editor.save", false))
        stage.box.state.saving = false
        stage.box.state.error = "Hermes에 닿지 못했어요"
        stage.box.state.initial.text = "다른 글"
        stage.box.state.topics.removeLast()
        stage.box.state.choices.skills.append("new-skill")
        #expect(await stage.waitFor("Hermes에 닿지 못했어요"))
        #expect(field.string == "평일 아침 9시에 오늘 일정을 정리해 줘" && field.selectedRange() == NSRange(location: 3, length: 2))
        #expect(stage.window.firstResponder === field)
        #expect(try await stage.save().draft == F.written())

        stage.knobs.canChange = false
        #expect(await stage.waitFor("연결이 끊겨 지금은 저장할 수 없어요"))
        #expect(await stage.waitEnabled("schedule.editor.save", false))
        #expect(await stage.waitEnabled("schedule.editor.hold", false))
        #expect(stage.window.firstResponder === field)

        stage.box.state = F.create { $0.initial.text = "매일 저녁 8시에 하루를 정리해 줘" }
        #expect(await stage.waitFor("‘매일 오후 8:00’ 일정으로 맞췄어요."))
        #expect(try await stage.field("schedule.editor.text").string == "매일 저녁 8시에 하루를 정리해 줘")
    }

    @Test("조합 중인 마지막 글자도 저장된다")
    func composing() async throws {
        let stage = try await written()
        defer { stage.close() }
        let name = try await stage.field("schedule.editor.name")
        try await stage.write("아", in: "schedule.editor.name")
        name.setMarkedText("침", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(name.hasMarkedText())
        #expect(try await stage.save().draft == F.written { $0.name = "아침" })
    }

    @Test("멈춘 채 저장, 이어서 저장, 멈춘 예약 고치기")
    func paused() async throws {
        let stage = try await written()
        defer { stage.close() }
        let held = try await stage.save("schedule.editor.hold")
        #expect(held.paused && held.draft == F.written())
        stage.box.state.canContinue = true
        stage.box.state.error = "대화에 연결하지 못했어요"
        #expect(await stage.waitFor("이어서 저장"))
        #expect(await stage.waitGone("schedule.editor.hold"))
        #expect(try await stage.save().paused, "멈춘 채 저장을 이어 간다")

        for paused in [false, true] {
            let edit = Stage(F.edit { $0.paused = paused })
            defer { edit.close() }
            #expect(edit.find("schedule.editor.hold").isEmpty)
            #expect(try await edit.save().paused == paused)
            #expect(edit.shows("멈춘 예약이라 저장해도 켜지지 않아요.") == paused)
            #expect(edit.dirties.isEmpty)
        }
    }

    @Test("저장할 수 없는 까닭을 누르면 그 칸으로 가고, 바꾼 칸에는 표시가 있다")
    func problemJump() async throws {
        let stage = try await written()
        defer { stage.close() }
        #expect(try await (stage.node("schedule.editor.tab.materials").value ?? "").isEmpty)
        try await stage.tab(.materials)
        try await stage.write("notes", in: "schedule.editor.workdir")
        try await stage.tab(.rules)
        try await stage.press("schedule.editor.problem")
        #expect(try await stage.field("schedule.editor.workdir").string == "notes")
        #expect(try await stage.node("schedule.editor.tab.materials").value == "바꾼 설정 있음")
    }

    @Test("X, 닫기, Esc로 닫고 ⌘Return으로 저장한다")
    func keys() async throws {
        let stage = try await written()
        defer { stage.close() }
        try await stage.press("schedule.editor.close", expect: [.closeEditor])
        try await stage.press("schedule.editor.cancel", expect: [.closeEditor])
        var count = stage.box.sent.count
        try await stage.command(#selector(NSResponder.cancelOperation(_:)), in: "schedule.editor.name")
        #expect(stage.box.sent.dropFirst(count) == [.closeEditor])
        count = stage.box.sent.count
        #expect(try stage.key("\r", code: 36, .command))
        #expect(await waitUntil(timeout: .seconds(5)) { stage.box.sent.count > count })
        #expect(stage.box.sent.dropFirst(count) == [.save(F.written(), paused: false)])
    }

    @Test("선택지를 읽지 못하면 다시 읽을 수 있다. 다른 직원의 선택지면 열 때 읽는다")
    func choices() async throws {
        let stage = Stage(F.create { $0.tab = .materials; $0.choices = F.mira })
        defer { stage.close() }
        #expect(await waitUntil(timeout: .seconds(5)) { stage.box.sent == [.loadChoices(profile: "atlas")] })
        #expect(await stage.waitFor("고를 수 있는 것을 읽고 있어요"))
        #expect(try await !stage.enabled("schedule.editor.skill.add"))
        stage.box.state.choices = ScheduleChoices(profile: "atlas", phase: .failed("시간이 넘었어요."))
        #expect(await stage.waitFor("고를 수 있는 것을 읽지 못했어요. 시간이 넘었어요."))
        try await stage.press("schedule.editor.retry", expect: [.loadChoices(profile: "atlas")])
        stage.box.state.choices = F.atlas
        #expect(await stage.waitEnabled("schedule.editor.skill.add", true))
    }

    @Test("모든 단추와 칸에 VoiceOver 이름이 있다")
    func names() async throws {
        let stage = Stage(F.edit { $0.initial.rule.kind = .weekly })
        defer { stage.close() }
        for tab in ScheduleEditorState.Tab.allCases {
            try await stage.tab(tab)
            let nodes = stage.nodes().filter { $0.identifier?.hasPrefix("schedule.editor.") == true }
            #expect(nodes.count > 8)
            for node in nodes {
                #expect([node.label, node.title, node.value].contains { $0?.isEmpty == false }, "\(node.identifier ?? "")")
            }
        }
        try await stage.tab(.basic)
        #expect(stage.shows("월요일"))
    }

    // MARK: 그림

    @Test("어둡게·밝게 그림", arguments: [true, false])
    func shots(dark: Bool) async throws {
        let look = dark ? "dark" : "light"
        let empty = Stage(F.create(), dark: dark)
        defer { empty.close() }
        try await empty.snapshot("V3-empty-\(look)")

        let stage = Stage(F.create(), dark: dark)
        defer { stage.close() }
        try await stage.write("매주 월요일 오후 3시에 회의 자료를 모아 줘", in: "schedule.editor.text")
        try await stage.snapshot("V3-basic-\(look)")
        try await stage.tab(.results)
        for id in ["telegram", "discord", "room"] { try await stage.press("schedule.editor.to.\(id)") }
        try await stage.snapshot("V3-results-\(look)")
        try await stage.press("schedule.editor.to.room")
        try await stage.tab(.materials)
        try await stage.menu("schedule.editor.skill.add", "weekly-report")
        try await stage.menu("schedule.editor.skill.add", "mail-digest")
        try await stage.press("schedule.editor.monitor.url")
        try await stage.snapshot("V3-materials-\(look)")
        try await stage.press("schedule.editor.monitor.off")
        try await stage.tab(.ai)
        try await stage.menu("schedule.editor.model", "강물", "flow-1")
        try await stage.press("schedule.editor.tools.only")
        try await stage.press("schedule.editor.tool.web")
        try await stage.snapshot("V3-ai-\(look)")
        try await stage.tab(.rules)
        try await stage.press("schedule.editor.repeat.count")
        try await stage.snapshot("V3-rules-\(look)")

        let moved = Stage(F.edit(), dark: dark, size: CGSize(width: 620, height: 480))
        defer { moved.close() }
        try await moved.press("schedule.editor.staff.mira", expect: [.loadChoices(profile: "mira")])
        moved.box.state.choices = F.mira
        moved.box.state.error = "Hermes에 닿지 못했어요. 쓴 글은 그대로예요."
        #expect(await moved.waitFor("Hermes에 닿지 못했어요."))
        try await moved.snapshot("V3-moved-small-\(look)")
    }
}
