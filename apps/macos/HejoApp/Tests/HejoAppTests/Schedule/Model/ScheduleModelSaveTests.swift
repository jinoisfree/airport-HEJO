// 만들기와 고치기(REQ-SP-03). 단계마다 실패를 넣어 예약이 둘로 늘지 않는지 본다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct ScheduleModelSaveTests {
    private static let timeout = HejoError.connectionFailed(.timeout)
    private static let down = ScheduleFakeCron.refusal(503, "busy")
    private static let id = ScheduleID.atlas("a1b2c3d4e5f6")

    // MARK: 만들기

    /// 멈춘 채 만들기 → 일곱 칸 → 대화 연결 → 켜기.
    @Test func createsPausedThenLinksThenTurnsOn() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft {
            $0.effort = .high
            $0.destination = .topic("t-head")
        }
        rig.cron.gate.clear()
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.gate.calls.filter { !$0.hasPrefix("jobs") && !$0.hasPrefix("targets") }
            == ["create atlas", "update atlas/made1", "resume atlas/made1"])
        #expect(rig.links.gate.count("resume") == 1)
        #expect(rig.cron.updates == [[.reasoningEffort: .string("high")]])
        #expect(rig.links.sent == [.init(name: "아침 브리핑", topicID: .some("t-head"))])
        let made = rig.cron.all()
        #expect(made.count == 1 && made[0].enabled)
        #expect(rig.state.editor == nil)
        #expect(rig.state.selected == .atlas("made1"))
        #expect(rig.state.toast?.text.contains("12월 25일(금) 오전 9:00") == true)
    }

    @Test func pausedReasonIsAOneTimeNumber() async {
        let rig = await ScheduleRig().open()
        await rig.send(.save(await rig.draft(), paused: true))
        await rig.send(.save(await rig.draft(), paused: true))
        let reasons = rig.cron.all().compactMap(\.pausedReason)
        #expect(reasons.allSatisfy { $0.hasPrefix("HEJO app:") })
        #expect(Set(reasons).count == 2)
        // 이 표시는 사용자가 적은 이유가 아니다.
        #expect(rig.state.detail?.pauseNote == "")
    }

    @Test func savingPausedNeverTurnsOn() async {
        let rig = await ScheduleRig().open()
        await rig.send(.save(await rig.draft(), paused: true))
        #expect(rig.cron.gate.count("resume") == 0)
        #expect(rig.cron.all().map(\.enabled) == [false])
        #expect(rig.state.toast?.text.hasPrefix("멈춘 채로 저장했어요") == true)
    }

    /// 0.8.19 플러그인에서도 새 예약이 한 번에 만들어지고 켜진다.
    @Test func newJobTurnsOnWithAnOlderPlugin() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.links.gate.fail("resume", HejoError.http(status: 405, ServerMessage()))
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor == nil)
        #expect(rig.cron.all().map(\.enabled) == [true] && rig.cron.gate.count("create") == 1 && rig.cron.gate.count("resume") == 1)
    }

    /// 어느 단계에서 실패해도 창은 남고, 이어서 저장하면 같은 예약으로 끝난다.
    @Test(arguments: ["update", "setLink", "resume"])
    func everyLaterStepContinuesWithTheSameJob(_ step: String) async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft {
            $0.effort = .high
            $0.destination = .topic("t-head")
        }
        let gate = step == "setLink" ? rig.links.gate : rig.cron.gate
        gate.fail(step, Self.down)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.canContinue == true)
        #expect(rig.state.editor?.saving == false)
        #expect(rig.state.editor?.error?.isEmpty == false)
        #expect(rig.cron.all().map(\.enabled) == [false])

        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor == nil)
        #expect(rig.cron.creations.count == 1)
        #expect(rig.cron.all().map(\.enabled) == [true])
        #expect(rig.cron.all().first?.reasoningEffort == "high")
        #expect(rig.links.link("made1")?.topicID == "t-head")
    }

    /// 이어서 저장하기 전에 고친 것도 같은 예약에 들어간다.
    @Test func continuingSendsWhatChangedInBetween() async {
        let rig = await ScheduleRig().open()
        var draft = await rig.draft { $0.destination = .topic("t-head") }
        rig.cron.gate.fail("resume", Self.down)
        await rig.send(.save(draft, paused: false))
        draft.name = "저녁 브리핑"
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.updates == [[.name: .string("저녁 브리핑")]])
        #expect(rig.links.link("made1")?.name == "저녁 브리핑")
        #expect(rig.cron.all().count == 1)
    }

    /// 답이 오지 않았지만 만들어졌으면 목록에서 찾아 이어 간다.
    @Test func lostCreateReplyIsFoundInTheList() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.fail("create", Self.timeout, applied: true)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor == nil)
        #expect(rig.cron.gate.count("create") == 1)
        #expect(rig.cron.all().map(\.enabled) == [true])
    }

    /// 목록에도 없으면 자동으로 다시 만들지 않는다. 사용자가 다시 저장하면 먼저 찾고, 없을 때만 만든다.
    @Test func unconfirmedCreateIsNotRepeated() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.fail("create", Self.timeout)
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.gate.count("create") == 1)
        #expect(rig.state.editor?.error == ScheduleNotice.unconfirmed.text)
        #expect(rig.state.editor?.canContinue == false)
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.gate.count("create") == 2)
        #expect(rig.cron.all().count == 1)
    }

    /// 만들어진 뒤 답도 목록도 받지 못했으면, 다시 저장할 때 찾아서 이어 간다.
    @Test func createdJobIsFoundOnTheNextSave() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.fail("create", Self.timeout, applied: true)
        rig.cron.gate.breaks("jobs", Self.down)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error == ScheduleNotice.unconfirmed.text)
        rig.cron.gate.breaks("jobs", nil)
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.gate.count("create") == 1)
        #expect(rig.cron.all().map(\.enabled) == [true])
    }

    /// 424는 저장된 것이다.
    @Test func savedButNotRegisteredCountsAsSaved() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.fail("create", ScheduleError.savedNotRegistered(jobID: ""), applied: true)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor == nil)
        #expect(rig.cron.creations.count == 1)
        #expect(rig.cron.all().map(\.enabled) == [true])
    }

    /// 거절당하면 아무것도 남지 않고 어느 칸인지 말한다.
    @Test func refusedCreateLeavesNothing() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.fail("create", ScheduleFakeCron.refusal(400, "Invalid timezone: x"))
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error?.hasPrefix("시간대") == true)
        #expect(rig.state.editor?.canContinue == false)
        #expect(rig.cron.all().isEmpty)
    }

    /// 켜기의 답을 받지 못했어도 켜졌으면 끝난 것이다.
    @Test func lostResumeReplyIsConfirmed() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.fail("resume", Self.timeout, applied: true)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor == nil)
        #expect(rig.cron.gate.count("resume") == 1)
    }

    /// 새 대화도 한 번만 만든다.
    @Test(arguments: [false, true])
    func newTopicIsMadeOnce(_ replyLost: Bool) async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft {
            $0.profile = "mira"
            $0.destination = .newTopic(projectID: "p-study")
        }
        if replyLost { rig.topicFailure = (Self.timeout, true) }
        rig.links.gate.fail("setLink", Self.down)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.canContinue == true)
        await rig.send(.save(draft, paused: false))
        #expect(rig.createdTopics == ["p-study"])
        #expect(rig.links.link("made1")?.topicID == "t-new1")
        #expect(rig.cron.all("mira").map(\.enabled) == [true])
    }

    @Test func savingTwiceSendsOneRequest() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.hold("create")
        rig.model.send(.save(draft, paused: false))
        rig.model.send(.save(draft, paused: false))
        #expect(await waitUntil { rig.cron.gate.waiting("create") == 1 })
        #expect(rig.state.editor?.saving == true)
        rig.cron.gate.release("create")
        await rig.idle()
        #expect(rig.cron.creations.count == 1)
    }

    /// 저장하는 사이 끊기면 멈춘 채로 남고, 다시 연결한 뒤 이어서 저장한다.
    @Test func disconnectWhileSavingContinuesLater() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft()
        rig.cron.gate.hold("create")
        rig.model.send(.save(draft, paused: false))
        #expect(await waitUntil { rig.cron.gate.waiting("create") == 1 })
        rig.model.connect(nil, links: nil, serverID: nil)
        rig.cron.gate.release("create")
        await rig.idle()
        #expect(rig.state.editor?.canContinue == true)
        #expect(rig.state.editor?.error == ScheduleNotice.offline.text)
        #expect(rig.cron.all().map(\.enabled) == [false])
        rig.model.connect(rig.cron, links: rig.links, serverID: "server-1")
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.all().map(\.enabled) == [true])
    }

    /// 보내기 전에 아는 거절은 서버를 부르지 않는다.
    @Test func refusesBeforeSending() async {
        let rig = await ScheduleRig().open()
        let good = await rig.draft()
        rig.cron.gate.clear()
        let bad: [(inout ScheduleDraft) -> Void] = [
            { $0.profile = "" }, { $0.ask = "  " }, { $0.rule.kind = nil }, { $0.rule.time = nil }, { $0.scriptOnly = true },
            { $0.repeatTimes = 0 }, { $0.references = ["없는 예약"] }, { $0.monitor = .url("") },
            { $0.rule = ScheduleRuleDraft(kind: .once, time: 0, date: DateComponents(year: 2026, month: 12, day: 24), timeZone: "Asia/Seoul") },
        ]
        for (index, edit) in bad.enumerated() {
            var draft = good
            edit(&draft)
            await rig.send(.save(draft, paused: false))
            #expect(rig.state.editor?.error != nil, "\(index)")
            #expect(rig.state.editor?.saving == false)
        }
        #expect(rig.cron.gate.count("create") == 0)
    }

    /// 스크립트만 실행하는 예약은 대화에 연결하지 않는다.
    @Test func scriptOnlyIsNeverLinked() async {
        let rig = await ScheduleRig().open()
        let draft = await rig.draft {
            $0.script = "check.py"
            $0.scriptOnly = true
            $0.destination = .topic("t-head")
        }
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.sent.isEmpty)
        #expect(rig.cron.all().first?.noAgent == true)
    }

    // MARK: 고치기

    @Test func editSendsOnlyWhatChanged() async {
        let rig = await ScheduleRig([ScheduleFixture.job()]).open()
        await rig.send(.edit(Self.id, .basic))
        guard var draft = rig.state.editor?.initial else { return #expect(Bool(false), "창이 열리지 않았다") }
        draft.repeatTimes = 5
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.updates == [[.repeatTimes: .number(5)]])
        #expect(rig.cron.gate.count("resume") + rig.cron.gate.count("pause") == 0)
        #expect(rig.links.sent.isEmpty)
        #expect(rig.state.toast?.text == "예약을 고쳤어요.")
    }

    /// 연결 정보가 있는 예약을 고치면 이름을 함께 맞춘다.
    @Test func renamingAlsoRenamesTheLink() async {
        let rig = await ScheduleRig(
            [ScheduleFixture.job()],
            links: [.init(profile: "atlas", jobID: "a1b2c3d4e5f6", name: "아침 브리핑", destination: .topic, topicID: "t-head")]).open()
        await rig.send(.edit(Self.id, .basic))
        var draft = rig.state.editor?.initial ?? .init()
        #expect(draft.destination == .topic("t-head"))
        draft.name = "저녁 브리핑"
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.sent == [.init(name: "저녁 브리핑")])
        // 대화를 끊는다.
        await rig.send(.edit(Self.id, .basic))
        draft.destination = .none
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.link("a1b2c3d4e5f6")?.destination == ScheduleLink.Destination.none)
    }

    /// 멈춘 예약을 고쳐도 켜지 않는다.
    @Test func editingAPausedJobKeepsItPaused() async {
        let rig = await ScheduleRig([ScheduleFixture.job { ($0.enabled, $0.state) = (false, "paused") }]).open()
        await rig.send(.edit(Self.id, .rules))
        #expect(rig.state.editor?.paused == true)
        var draft = rig.state.editor?.initial ?? .init()
        draft.catchUp = true
        await rig.send(.save(draft, paused: true))
        #expect(rig.cron.all().map(\.enabled) == [false])
        #expect(rig.cron.updates == [[.catchUp: .bool(true)]])
    }

    @Test func failedEditKeepsTheEditorButNothingToContinue() async {
        let rig = await ScheduleRig([ScheduleFixture.job()]).open()
        await rig.send(.edit(Self.id, .basic))
        var draft = rig.state.editor?.initial ?? .init()
        draft.name = "새 이름"
        rig.cron.gate.fail("update", Self.down)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error != nil)
        #expect(rig.state.editor?.canContinue == false)
    }

    /// `[]`는 `null`로 되돌아가지 않아 켜진 도구를 모두 적는다.
    @Test func emptyToolsSpellOutTheStaffTools() async {
        let rig = await ScheduleRig([ScheduleFixture.job { $0.enabledToolsets = [] }]).open()
        rig.toolsets = [.init(name: "web", configured: true, enabled: true), .init(name: "shell", configured: true, enabled: false)]
        await rig.send(.edit(Self.id, .ai))
        #expect(rig.state.editor?.toolsCannotInherit == true)
        var draft = rig.state.editor?.initial ?? .init()
        #expect(draft.tools == .only([]))
        draft.tools = .inherit
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.updates == [[.enabledToolsets: .array([.string("web")])]])
    }

    /// 고정하면 그 모델의 이름이 되고, 다시 저장해도 이름을 지우지 않는다.
    @Test func pinningBecomesTheModelName() async {
        let rig = await ScheduleRig([ScheduleFixture.job()]).open()
        await rig.send(.edit(Self.id, .ai))
        var draft = rig.state.editor?.initial ?? .init()
        draft.model = .pinCurrent
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.updates == [[.pinned: .bool(true)]])
        await rig.send(.edit(Self.id, .ai))
        #expect(rig.state.editor?.initial.model == .named("live-model"))
    }

    /// 끝난 예약의 일정은 고치지 않는다. `다시 예약`은 같은 내용의 새 예약이다.
    @Test func reschedulingAFinishedJobMakesANewOne() async {
        let rig = await ScheduleRig([ScheduleFixture.job { ($0.enabled, $0.state) = (false, "completed") }]).open()
        await rig.send(.edit(Self.id, .basic))
        #expect(rig.state.editor?.mode == .create)
        #expect(rig.state.editor?.initial.ask == "오늘 일정을 정리해 줘")
        await rig.send(.save(rig.state.editor?.initial ?? .init(), paused: false))
        #expect(rig.cron.gate.count("update atlas/a1b2c3d4e5f6") == 0)
        #expect(rig.cron.all().count == 2)
    }

    // MARK: 직원 바꾸기

    /// 새 직원에게 멈춘 채 만들고, 연결하고, 켠 뒤 옛 예약을 지운다.
    @Test func movingToAnotherStaff() async {
        let rig = await ScheduleRig(
            [ScheduleFixture.job { $0.deliver = "origin"; $0.hasOrigin = true }],
            links: [.init(profile: "atlas", jobID: "a1b2c3d4e5f6", name: "아침 브리핑", destination: .topic, topicID: "t-head")]).open()
        await rig.send(.edit(Self.id, .basic))
        var draft = rig.state.editor?.initial ?? .init()
        draft.profile = "mira"
        draft.destination = .topic("t-study")
        rig.cron.gate.clear()
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.gate.calls.filter { !$0.hasPrefix("jobs") && !$0.hasPrefix("targets") && !$0.hasPrefix("runs") }
            == ["create mira", "resume mira/made1", "delete atlas/a1b2c3d4e5f6"])
        #expect(rig.cron.all().isEmpty)
        // 새 예약에는 이야기한 곳이 없다.
        #expect(rig.cron.all("mira").first?.deliver == "local")
        #expect(rig.links.link("made1")?.topicID == "t-study")
        #expect(rig.state.selected == .job(profile: "mira", jobID: "made1"))
    }

    /// 어느 단계든 실패하면 옛 예약을 지우지 않고, 이어서 저장하면 하나만 남는다.
    @Test(arguments: ["create", "setLink", "resume", "delete"])
    func movingKeepsTheOldJobOnFailure(_ step: String) async {
        let rig = await ScheduleRig([ScheduleFixture.job()]).open()
        await rig.send(.edit(Self.id, .basic))
        var draft = rig.state.editor?.initial ?? .init()
        draft.profile = "mira"
        draft.destination = .topic("t-study")
        (step == "setLink" ? rig.links.gate : rig.cron.gate).fail(step, Self.down)
        await rig.send(.save(draft, paused: false))
        #expect(rig.cron.all().map(\.id) == ["a1b2c3d4e5f6"])
        #expect(rig.cron.all().first?.enabled == true)
        #expect(rig.state.editor?.error != nil)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor == nil)
        #expect(rig.cron.all().isEmpty)
        #expect(rig.cron.all("mira").map(\.enabled) == [true])
    }

    @Test func movingARunningJobIsRefused() async {
        let rig = await ScheduleRig([ScheduleFixture.job { $0.live = .at(16, 20, "running") }]).open()
        await rig.send(.edit(Self.id, .basic))
        var draft = rig.state.editor?.initial ?? .init()
        draft.profile = "mira"
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error?.contains("실행 중") == true)
        #expect(rig.cron.gate.count("create") == 0)
    }

    // MARK: 창

    @Test func emptyListExampleOpensWithItsSchedule() async throws {
        let rig = await ScheduleRig().open()
        let example = try #require(ScheduleEmptyView.examples.first { $0.title == "아침 브리핑" })
        await rig.send(.newSchedule(text: example.text, profile: nil))
        let initial = try #require(rig.state.editor?.initial)
        var desk = ScheduleEditorDesk(isNew: true, initial: initial, now: ScheduleFixture.now, zone: ScheduleFixture.seoul)
        #expect(!desk.isDirty)
        #expect(desk.payload.rule.kind == .daily)
        #expect(desk.payload.rule.time == 420)
        #expect(desk.payload.ask == "오늘 일정, 날씨, 급한 메일을 정리해 줘")
        desk.write("매일 9시에 뉴스를 알려 줘", now: ScheduleFixture.now)
        #expect(desk.payload.rule.kind == nil)
        #expect(desk.hint?.matched == false)
    }

    /// 맡길 직원: 정해 준 직원, 고른 직원, 헤드 순서. 받을 대화는 헤드면 관제실, 아니면 그 직원이 있는 프로젝트의 새 대화.
    @Test func defaultStaffAndDestination() async {
        let rig = await ScheduleRig().open()
        await rig.send(.newSchedule(text: "매일 아침 9시에 뉴스", profile: nil))
        #expect(rig.state.editor?.initial.profile == "atlas")
        #expect(rig.state.editor?.initial.destination == .topic("t-head"))
        #expect(rig.state.editor?.initial.text == "매일 아침 9시에 뉴스")
        #expect(rig.state.editor?.initial.rule.timeZone == "Asia/Seoul")
        await rig.send(.closeEditor)
        await rig.send(.filterStaff("nova"))
        await rig.send(.newSchedule(text: "", profile: nil))
        #expect(rig.state.editor?.initial.profile == "nova")
        #expect(rig.state.editor?.initial.destination == .newTopic(projectID: "p-work"))
        await rig.send(.closeEditor)
        await rig.send(.newSchedule(text: "", profile: "mira"))
        #expect(rig.state.editor?.initial.profile == "mira")
    }

    /// 직원을 빠르게 바꾸면 앞 직원의 선택지가 뒤의 것을 덮지 않는다.
    @Test func lateChoicesAreDropped() async {
        let rig = await ScheduleRig([ScheduleFixture.job("words", profile: "mira", name: "영어 단어")]).open()
        rig.cron.setTargets("mira", [.init(id: "telegram", name: "Telegram")])
        await rig.send(.newSchedule(text: "", profile: "atlas"))
        rig.cron.gate.hold("targets")
        rig.model.send(.loadChoices(profile: "atlas"))
        #expect(await waitUntil { rig.cron.gate.waiting("targets") == 1 })
        rig.model.send(.loadChoices(profile: "mira"))
        #expect(await waitUntil { rig.cron.gate.waiting("targets") == 2 })
        rig.cron.gate.releaseLast("targets")
        #expect(await waitUntil { rig.state.editor?.choices.phase == .ready })
        rig.cron.gate.release("targets")
        await rig.idle()
        #expect(rig.state.editor?.choices.profile == "mira")
        #expect(rig.state.editor?.choices.targets.map(\.id) == ["telegram"])
        #expect(rig.state.editor?.choices.jobs.map(\.name) == ["영어 단어"])
        #expect(rig.state.editor?.choices.skills == ["요약"])
    }

    /// 쓰던 내용이 있을 때만 묻고, 계속 쓰기면 창이 남는다.
    @Test func leavingAsksOnlyWhenDirty() async {
        let rig = await ScheduleRig().open()
        await rig.send(.newSchedule(text: "", profile: nil))
        var left = 0
        await rig.send(.setEditorDirty(true))
        rig.model.requestLeave { left += 1 }
        #expect(rig.state.prompt == .discardDraft)
        await rig.send(.cancelPrompt)
        #expect(left == 0 && rig.state.editor != nil && rig.state.prompt == nil)
        rig.model.requestLeave { left += 1 }
        await rig.send(.confirmPrompt)
        #expect(left == 1 && rig.state.editor == nil)
        await rig.send(.newSchedule(text: "", profile: nil))
        await rig.send(.closeEditor)
        #expect(rig.state.prompt == nil && rig.state.editor == nil)
    }

    // MARK: 견본

    @Test func templateSavesAndContinues() async {
        let rig = ScheduleRig()
        rig.cron.setBlueprints([.init(key: "morning", title: "Morning brief")])
        await rig.open()
        await rig.send(.selectTab(.templates))
        #expect(rig.state.templates.blueprints.map(\.key) == ["morning"])
        #expect(rig.state.templates.topics.map(\.id) == ["t-head", "t-study"])
        var draft = ScheduleDraft()
        draft.profile = "atlas"
        draft.name = "아침 브리핑"
        draft.ask = "오늘 일정을 정리해 줘"
        draft.rule = ScheduleRuleDraft(kind: .daily, time: 8 * 60)
        rig.cron.gate.fail("resume", Self.down)
        await rig.send(.createFromTemplate(draft))
        #expect(rig.state.templates.error?.contains("이어서") == true)
        await rig.send(.createFromTemplate(draft))
        #expect(rig.cron.all().map(\.enabled) == [true])
        #expect(rig.cron.creations.first?[.timezone] == .string("Asia/Seoul"))
        #expect(rig.state.tab == .list && rig.state.selected == .atlas("made1"))
    }

    @Test func templateFailureCanBeRetried() async {
        let rig = await ScheduleRig().open()
        rig.cron.gate.fail("blueprints", Self.down)
        await rig.send(.selectTab(.templates))
        guard case .failed = rig.state.templates.phase else { return #expect(Bool(false), "\(rig.state.templates.phase)") }
        await rig.send(.retryTemplates)
        #expect(rig.state.templates.phase == .ready)
    }
}
