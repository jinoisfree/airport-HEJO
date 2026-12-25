// 다섯 칸 창과 Hermes 칸 사이의 변환(핸드오프 4.2절 표, REQ-SP-03 AC-01·AC-04).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

struct ScheduleFieldsTests {
    /// 창의 모든 칸을 기본값이 아닌 값으로 채운다.
    private static let full: ScheduleDraft = {
        var draft = ScheduleDraft()
        draft.name = "아침 브리핑"
        draft.ask = "오늘 일정을 정리해 줘"
        draft.rule = ScheduleRuleDraft(kind: .weekdays, time: 14 * 60, timeZone: "Asia/Seoul")
        draft.profile = "atlas"
        draft.deliver = ["telegram", "room:abc"]
        draft.failure = .to("discord")
        draft.wrap = false
        draft.attach = true
        draft.skills = ["요약", "검색"]
        draft.remembers = true
        draft.references = ["b1b1b1b1b1b1"]
        draft.monitor = .url("https://example.com/news")
        draft.script = "check.py"
        draft.interpreter = "python3.12"
        draft.workdir = "work"
        draft.provider = "openrouter"
        draft.model = .named("model-a")
        draft.baseURL = "http://127.0.0.1:8000"
        draft.effort = .xhigh
        draft.tools = .only(["web", "file"])
        draft.catchUp = true
        draft.graceMinutes = 30
        draft.repeatTimes = 12
        return draft
    }()

    /// 4.2절의 표 그대로다.
    @Test func everyFieldHasItsHermesName() {
        #expect(ScheduleFields.all(Self.full) == [
            .name: .string("아침 브리핑"), .prompt: .string("오늘 일정을 정리해 줘"), .schedule: .string("0 14 * * 1-5"),
            .timezone: .string("Asia/Seoul"), .deliver: .string("telegram,room:abc"), .failureDeliver: .string("discord"),
            .wrapResponse: .bool(false), .attachToSession: .bool(true), .skills: .array([.string("요약"), .string("검색")]),
            .contextFrom: .array([.string("self"), .string("b1b1b1b1b1b1")]), .monitorURL: .string("https://example.com/news"),
            .monitorScript: .null, .script: .string("check.py"), .noAgent: .bool(false), .interpreter: .string("python3.12"),
            .workdir: .string("work"), .provider: .string("openrouter"), .model: .string("model-a"),
            .baseURL: .string("http://127.0.0.1:8000"), .reasoningEffort: .string("xhigh"),
            .enabledToolsets: .array([.string("web"), .string("file")]), .catchUp: .bool(true), .graceMinutes: .number(30),
            .repeatTimes: .number(12),
        ])
    }

    /// 비운 칸은 `null`, 스킬만 `[]`다. 받을 곳이 없으면 저장만 한다.
    @Test func emptyFieldsAreCleared() {
        var draft = ScheduleDraft()
        draft.ask = "물 마시기"
        draft.rule = ScheduleRuleDraft(kind: .daily, time: 0)
        let fields = ScheduleFields.all(draft)
        #expect(fields[.skills] == .array([]))
        #expect(fields[.deliver] == .string("local"))
        for field in [ScheduleField.model, .provider, .contextFrom, .enabledToolsets, .repeatTimes, .graceMinutes, .wrapResponse, .catchUp, .failureDeliver] {
            #expect(fields[field] == .null, "\(field)")
        }
        #expect(fields[.pinned] == nil)
    }

    @Test func savedJobOpensWithTheSameValues() throws {
        var job = ScheduleJob(id: "x", profile: "atlas", name: "", timing: .init(kind: .cron))
        try ScheduleFakeCron.apply(ScheduleFields.all(Self.full), to: &job)
        var opened = ScheduleFields.draft(of: job, link: nil)
        // 저장된 할 일에서는 일정을 다시 읽지 않는다.
        #expect(opened.ruleIsManual)
        #expect(opened.text == Self.full.ask)
        opened.ruleIsManual = false
        opened.text = ""
        #expect(opened == Self.full)
    }

    @Test(arguments: [
        ScheduleRuleDraft(kind: .every, interval: 45, unit: .minutes, timeZone: "Asia/Seoul"),
        ScheduleRuleDraft(kind: .once, time: 9 * 60, date: DateComponents(year: 2026, month: 12, day: 30), timeZone: "Asia/Seoul"),
    ])
    func otherRulesOpenTheSame(_ rule: ScheduleRuleDraft) throws {
        var draft = Self.full
        draft.rule = rule
        let fields = ScheduleFields.all(draft)
        // 늦어도 되는 시간은 cron식에만 있다.
        #expect(fields[.graceMinutes] == .null)
        if rule.kind == .once { #expect(fields[.repeatTimes] == .number(1)) }
        var job = ScheduleJob(id: "x", profile: "atlas", name: "", timing: .init(kind: .cron))
        try ScheduleFakeCron.apply(fields, to: &job)
        #expect(ScheduleFields.draft(of: job, link: nil).rule == rule)
    }

    /// 화면이 모르는 값이 있는 예약도 손대지 않은 칸은 보내지 않는다.
    @Test func onlyChangedFieldsAreSent() {
        let job = ScheduleFixture.job {
            $0.hasOrigin = true
            $0.deliver = "origin,matrix:abc"
            $0.enabledToolsets = ["처음 보는 도구"]
            $0.reasoningEffort = "처음 보는 깊이"
            $0.timing = .init(kind: .cron, expr: "0 9 L * *", display: "0 9 L * *")
        }
        var draft = ScheduleFields.draft(of: job, link: nil)
        #expect(ScheduleFields.requests(from: ScheduleFields.all(draft), to: ScheduleFields.all(draft)).isEmpty)
        let stored = ScheduleFields.all(draft)
        draft.name = "새 이름"
        #expect(ScheduleFields.requests(from: stored, to: ScheduleFields.all(draft)) == [[.name: .string("새 이름")]])
    }

    /// 간격이나 한 번짜리로 바꿀 때는 `grace_minutes: null`을 함께 보낸다.
    @Test func intervalAlwaysClearsTheGrace() {
        var draft = Self.full
        draft.graceMinutes = nil
        let stored = ScheduleFields.all(draft)
        draft.rule = ScheduleRuleDraft(kind: .every, interval: 2, unit: .hours, timeZone: "Asia/Seoul")
        #expect(ScheduleFields.requests(from: stored, to: ScheduleFields.all(draft)) == [[.schedule: .string("every 2h"), .graceMinutes: .null]])
    }

    /// 고정과 모델 이름은 한 요청에 넣지 않는다.
    @Test func pinningIsItsOwnRequest() {
        var draft = Self.full
        let stored = ScheduleFields.all(draft)
        draft.model = .pinCurrent
        let requests = ScheduleFields.requests(from: stored, to: ScheduleFields.all(draft))
        #expect(requests == [[.model: .null, .provider: .null], [.pinned: .bool(true)]])
    }

    @Test func creationLeavesOutTheSevenFields() {
        let fields = ScheduleFields.all(Self.full)
        let creation = ScheduleFields.creation(fields)
        #expect(ScheduleField.updateOnly.isDisjoint(with: creation.keys))
        #expect(!creation.values.contains(.null))
        // 만든 뒤에는 버려진 칸만 보낸다.
        let rest = ScheduleFields.requests(from: ScheduleFields.stored(afterCreating: fields), to: fields)
        #expect(rest == [[
            .failureDeliver: .string("discord"), .reasoningEffort: .string("xhigh"), .monitorURL: .string("https://example.com/news"),
            .interpreter: .string("python3.12"), .attachToSession: .bool(true),
        ]])
    }

    /// 한 번짜리 사본: ISO 시각, `repeat` 1, 이름 `(한 번)`, `self`는 원래 번호. `grace_minutes`와 `origin`은 옮기지 않는다.
    @Test func copyFollowsTheRules() {
        let job = ScheduleFixture.job {
            $0.skills = ["요약"]
            $0.contextFrom = ["self", "b1b1b1b1b1b1"]
            $0.graceMinutes = 30
            $0.repeatTimes = 12
            $0.deliver = "origin,telegram"
            $0.failureDeliver = "origin"
            $0.reasoningEffort = "처음 보는 깊이"
            $0.model = "model-a"
        }
        let copy = ScheduleFields.copy(of: job, at: ScheduleFixture.date(2026, 12, 26, 11), adding: "짧게 써 줘", zone: ScheduleFixture.seoul)
        #expect(copy[.name] == .string("아침 브리핑 (한 번)"))
        #expect(copy[.schedule] == .string("2026-12-26T11:00:00+09:00"))
        #expect(copy[.repeatTimes] == .number(1))
        #expect(copy[.graceMinutes] == .null)
        #expect(copy[.contextFrom] == .array([.string("a1b2c3d4e5f6"), .string("b1b1b1b1b1b1")]))
        #expect(copy[.deliver] == .string("telegram"))
        #expect(copy[.failureDeliver] == .null)
        #expect(copy[.reasoningEffort] == .string("처음 보는 깊이"))
        #expect(copy[.model] == .string("model-a"))
        #expect(copy[.skills] == .array([.string("요약")]))
        guard case .string(let prompt)? = copy[.prompt] else { Issue.record("할 일이 없다"); return }
        #expect(prompt.hasPrefix("오늘 일정을 정리해 줘\n") && prompt.hasSuffix("짧게 써 줘"))
    }

    /// Hermes의 글에 섞인 경로는 보이지 않고, 고칠 수 있는 칸은 이름을 말한다.
    @Test func errorsNeverShowThePath() {
        let secret = "$HERMES_HOME/scripts/x.py"
        for (status, message) in [(400, "Script not found: \(secret)"), (409, "locked by \(secret)"), (500, "crash at \(secret)")] {
            #expect(!ScheduleErrorText.korean(ScheduleFakeCron.refusal(status, message)).contains("HERMES_HOME"))
        }
        #expect(ScheduleErrorText.korean(ScheduleFakeCron.refusal(400, "Script not found: \(secret)")).hasPrefix("스크립트"))
        #expect(ScheduleErrorText.korean(ScheduleFakeCron.refusal(400, "Invalid cron expression")).hasPrefix("언제"))
    }
}
