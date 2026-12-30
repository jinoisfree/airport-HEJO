// 실행, 중지, 멈춤, 켜기, 사본, 지우기(REQ-SP-04).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct ScheduleModelActionTests {
    private static let timeout = HejoError.connectionFailed(.timeout)
    private static let jobID = "a1b2c3d4e5f6"
    private static let id = ScheduleID.atlas(jobID)
    private static let once = ScheduleFixture.date(2026, 12, 24, 10)

    /// 예약 하나를 고른 채 연다.
    private func rig(_ edit: (inout ScheduleJob) -> Void = { _ in }, links: [ScheduleLink] = []) async -> ScheduleRig {
        let rig = await ScheduleRig([ScheduleFixture.job(Self.jobID, edit)], links: links).open()
        await rig.send(.select(Self.id))
        return rig
    }

    private static func finishedOnce(_ job: inout ScheduleJob) {
        job.timing = .init(kind: .once, runAt: once, display: "once")
        (job.enabled, job.state, job.repeatTimes, job.repeatCompleted) = (false, "completed", 1, 1)
    }

    // MARK: 지금 실행

    /// 답이 아직 없어도 목록의 실행으로 시작과 끝을 안다. 그 사이 다시 눌러도 요청은 한 번이다.
    @Test func runFollowsTheListNotTheReply() async {
        let rig = await rig()
        rig.cron.gate.hold("trigger")
        rig.model.send(.run(Self.id))
        rig.model.send(.run(Self.id))
        #expect(rig.state.detail?.primary == .starting)
        #expect(await waitUntil { rig.cron.gate.waiting("trigger") == 1 && rig.clock.polling == [.seconds(5)] })
        rig.cron.edit(Self.jobID) { $0.live = .at(16, 22, id: "e9", "running") }
        rig.clock.poll()
        #expect(await waitUntil { rig.state.detail?.primary == .stop && rig.clock.polling == [.seconds(5)] })
        rig.model.send(.run(Self.id))
        rig.cron.edit(Self.jobID) {
            $0.live = nil
            $0.latest = .at(16, 22, id: "e9", "completed")
        }
        rig.clock.poll()
        #expect(await waitUntil { rig.state.toast?.text == "‘아침 브리핑’ 실행을 마쳤어요." })
        #expect(rig.state.detail?.primary == .run)
        rig.cron.gate.release("trigger")
        await rig.idle()
        #expect(rig.cron.gate.count("trigger") == 1)
        #expect(rig.state.detail?.error == nil)
    }

    /// 시간이 넘은 것은 실패가 아니다. 목록에서 도는 것이 보이면 그대로 간다.
    @Test func timeoutIsNotAFailure() async {
        let rig = await rig()
        rig.cron.gate.fail("trigger", Self.timeout)
        await rig.send(.run(Self.id))
        #expect(rig.state.detail?.error == nil)
        #expect(rig.state.detail?.primary == .starting)
        rig.cron.edit(Self.jobID) { $0.live = .at(16, 22, id: "e9", "running") }
        await rig.poll()
        #expect(rig.state.detail?.primary == .stop)
        #expect(rig.cron.gate.count("trigger") == 1)
    }

    /// 여러 번 봐도 시작한 흔적이 없으면 성공도 실패도 아니라고 알린다.
    @Test func neverSeenRunIsUnknown() async {
        let rig = await rig()
        rig.cron.gate.fail("trigger", Self.timeout)
        await rig.send(.run(Self.id))
        for _ in 0..<3 { await rig.poll() }
        #expect(rig.state.detail?.error?.contains("확인하지 못했어요") == true)
        #expect(rig.state.detail?.primary == .run)
    }

    @Test func refusedRunSaysWhy() async {
        let rig = await rig()
        rig.cron.gate.fail("trigger", ScheduleFakeCron.refusal(409, "Job is already running or was claimed by another scheduler"))
        await rig.send(.run(Self.id))
        #expect(rig.state.detail?.error == "이미 실행 중이에요.")
        #expect(rig.state.detail?.primary == .run)
    }

    /// 실행이 실패로 끝나면 실패로 알리고 다시 실행을 권한다.
    @Test func failedRunIsReported() async {
        let rig = await rig()
        await rig.send(.run(Self.id))
        rig.cron.edit(Self.jobID) { $0.latest = .at(16, 22, id: "e9", "failed") }
        await rig.poll()
        #expect(rig.state.toast?.text == "‘아침 브리핑’ 실행이 실패했어요.")
        #expect(rig.state.detail?.primary == .rerun)
    }

    /// 멈춘 예약은 다시 켜진다고 먼저 알린다.
    @Test func runningAPausedJobAsksFirst() async {
        let rig = await rig { ($0.enabled, $0.state) = (false, "paused") }
        await rig.send(.run(Self.id))
        #expect(rig.state.prompt == .runPaused(Self.id, name: "아침 브리핑"))
        await rig.send(.cancelPrompt)
        #expect(rig.cron.gate.count("trigger") == 0)
        await rig.send(.run(Self.id))
        await rig.send(.confirmPrompt)
        #expect(rig.cron.gate.count("trigger") == 1)
        #expect(rig.row(Self.jobID)?.isOn == true)
    }

    // MARK: 중지

    /// 요청이 받아들여져도 같은 실행이 `cancelled`가 될 때까지는 멈추는 중이다.
    @Test func stopIsARequestUntilTheRunIsCancelled() async {
        let rig = await rig { $0.live = .at(16, 20, id: "e9", "running") }
        await rig.send(.openStopPane)
        #expect(rig.state.detail?.pane == .stop)
        await rig.send(.stop(Self.id, reason: "  "))
        #expect(rig.cron.gate.count("cancel") == 1 && rig.links.gate.count("cancel") == 0)
        #expect(rig.state.detail?.primary == .stopping)
        #expect(rig.state.detail?.pane == nil)
        #expect(rig.state.toast == nil)
        rig.cron.edit(Self.jobID) {
            $0.live = nil
            $0.latest = .at(16, 20, id: "e9", "cancelled")
        }
        await rig.poll()
        #expect(rig.state.toast?.text == "실행을 멈췄어요. 다음 예약은 그대로예요.")
        #expect(rig.row(Self.jobID)?.last == .stopped)
    }

    @Test func runThatEndedFirstIsNotStopped() async {
        let rig = await rig { $0.live = .at(16, 20, id: "e9", "running") }
        await rig.send(.stop(Self.id, reason: ""))
        rig.cron.edit(Self.jobID) {
            $0.live = nil
            $0.latest = .at(16, 20, id: "e9", "completed")
        }
        await rig.poll()
        #expect(rig.state.toast?.text == "멈추기 전에 실행이 끝났어요.")
        #expect(rig.row(Self.jobID)?.last == .ok)
    }

    /// 이유가 있으면 플러그인으로 보낸다. 실패하면 창과 쓴 글을 둔다.
    @Test func stopReasonGoesThroughThePlugin() async {
        let rig = await rig { $0.live = .at(16, 20, id: "e9", "running") }
        await rig.send(.openStopPane)
        rig.links.gate.fail("cancel", HejoError.hermesError(ServerMessage(code: "hermes_error")))
        await rig.send(.stop(Self.id, reason: "너무 길어요"))
        #expect(rig.state.detail?.pane == .stop)
        #expect(rig.state.detail?.error != nil)
        #expect(rig.state.detail?.primary == .stop)
        await rig.send(.stop(Self.id, reason: "너무 길어요"))
        #expect(rig.links.cancelReasons == ["너무 길어요"])
        #expect(rig.cron.gate.count("cancel") == 0)
        #expect(rig.state.detail?.pane == nil)
    }

    // MARK: 켜고 끄기

    @Test func pauseAndResume() async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        #expect(rig.section(Self.jobID) == .paused)
        #expect(rig.state.detail?.menu.contains(.resume) == true && rig.state.detail?.menu.contains(.pause) == false)
        await rig.send(.setPauseNote(Self.id, "연말까지 쉬어요"))
        #expect(rig.state.detail?.pauseNote == "연말까지 쉬어요")
        #expect(rig.links.sent.last?.name == "아침 브리핑")
        await rig.send(.setOn(Self.id, true))
        #expect(rig.links.gate.count("resume") == 1)
        #expect(rig.section(Self.jobID) == .upcoming)
        #expect(rig.state.toast?.text == "‘아침 브리핑’ 예약을 다시 켰어요. 다음 실행은 12월 25일(금) 오전 9:00이에요.")
        // 다음에 멈출 때 옛 이유가 나오지 않는다.
        #expect(rig.links.link(Self.jobID)?.pauseNote == nil)
    }

    /// 0.8.19 플러그인에는 켜기 경로가 없다. 그때는 그 판의 앱처럼 Hermes에서 켠다.
    @Test(arguments: [404, 405])
    func resumeOnAnOlderPluginTurnsOnThroughHermes(_ status: Int) async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        rig.links.gate.fail("resume", HejoError.http(status: status, ServerMessage()))
        await rig.send(.setOn(Self.id, true))
        #expect(rig.links.gate.count("resume") == 1 && rig.cron.gate.count("resume") == 1)
        #expect(rig.section(Self.jobID) == .upcoming && rig.state.detail?.error == nil)
    }

    /// 플러그인이 까닭을 적어 거절하면 Hermes에서 켜지 않고 그 까닭을 쉬운 말로 보인다.
    @Test(arguments: [("예약을 옮기거나 정리하는 중입니다. 잠시 뒤 다시 시도해 주세요.", "잠시 뒤"),
                      ("지난 한 번짜리 예약은 켤 수 없습니다.", "다시 예약"),
                      ("금융 예약은 헤드에게 다시 켜 달라고 요청해 주세요.", "헤드"),
                      ("지금 상태에서는 예약을 켤 수 없습니다.", "목록을 확인")])
    func refusedResumeSaysWhy(_ message: String, _ words: String) async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        rig.links.gate.fail("resume", HejoError.conflict(.other, ServerMessage(code: "conflict", message: message)))
        await rig.send(.setOn(Self.id, true))
        #expect(rig.state.detail?.error?.contains(words) == true)
        #expect(rig.cron.gate.count("resume") == 0 && rig.section(Self.jobID) == .paused)
    }

    @Test func missingJobAndStaffAreNotUpdateErrors() async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        rig.links.gate.fail("resume", ScheduleError.jobGone)
        await rig.send(.setOn(Self.id, true))
        #expect(rig.state.detail?.error == "이미 지워진 예약이에요.")
        rig.links.gate.fail("resume", HejoError.notFound(.profile, ServerMessage(code: "profile_not_found")))
        await rig.send(.setOn(Self.id, true))
        #expect(rig.state.detail?.error == "이 직원을 찾지 못했어요.")
        #expect(rig.cron.gate.count("resume") == 0)
    }

    @Test func lostResumeReplyUsesListWithoutRetry() async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        rig.links.gate.fail("resume", Self.timeout, applied: true)
        await rig.send(.setOn(Self.id, true))
        #expect(rig.links.gate.count("resume") == 1)
        #expect(rig.cron.gate.count("resume") == 1)
        #expect(rig.state.detail?.error == nil && rig.section(Self.jobID) == .upcoming)
    }

    @Test func resumeRequiresAnEnabledJobOnTheList() async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        rig.cron.gate.breaks("jobs atlas", Self.timeout)
        await rig.send(.setOn(Self.id, true))
        #expect(rig.state.detail?.error != nil)
        #expect(rig.links.gate.count("resume") == 1 && rig.cron.gate.count("resume") == 1)
        rig.cron.gate.breaks("jobs atlas", nil)
        await rig.poll()
        #expect(rig.section(Self.jobID) == .upcoming)
    }

    /// 켰다는 답만 믿지 않는다. 목록에서 켜진 것을 봐야 켜진 것이다.
    @Test func resumeAnswerWithoutAnEnabledJobIsAFailure() async {
        let rig = await rig()
        await rig.send(.setOn(Self.id, false))
        rig.links.resumeAnswersOnly = true
        await rig.send(.setOn(Self.id, true))
        #expect(rig.links.gate.count("resume") == 1 && rig.cron.gate.count("resume") == 0)
        #expect(rig.state.detail?.error?.contains("확인하지 못했어요") == true)
        #expect(rig.section(Self.jobID) == .paused)
    }

    /// 누르는 동안 바로 바뀌어 보이고 두 번 눌러도 요청은 한 번이다. 실패하면 되돌아온다.
    @Test func togglingTwiceSendsOnce() async {
        let rig = await rig()
        rig.cron.gate.hold("pause")
        rig.cron.gate.fail("pause", ScheduleFakeCron.refusal(409, "locked"))
        rig.model.send(.setOn(Self.id, false))
        rig.model.send(.setOn(Self.id, false))
        #expect(await waitUntil { rig.cron.gate.waiting("pause") == 1 })
        #expect(rig.row(Self.jobID)?.isOn == false && rig.row(Self.jobID)?.busy == true)
        rig.cron.gate.release("pause")
        await rig.idle()
        #expect(rig.cron.gate.count("pause") == 1)
        #expect(rig.row(Self.jobID)?.isOn == true && rig.row(Self.jobID)?.busy == false)
        #expect(rig.state.detail?.error != nil)
    }

    @Test func lostPauseReplyIsConfirmed() async {
        let rig = await rig()
        rig.cron.gate.fail("pause", Self.timeout, applied: true)
        await rig.send(.setOn(Self.id, false))
        #expect(rig.state.detail?.error == nil)
        #expect(rig.row(Self.jobID)?.isOn == false)
    }

    /// 지난 한 번짜리에는 `resume`을 부르지 않는다.
    @Test func pastOneShotIsNeverResumed() async {
        let rig = await rig {
            Self.finishedOnce(&$0)
            ($0.state, $0.repeatCompleted) = ("paused", 0)
        }
        #expect(rig.row(Self.jobID)?.canToggle == false)
        await rig.send(.setOn(Self.id, true))
        #expect(rig.cron.gate.count("resume") == 0)
        // 새 시각을 먼저 적고 켠다.
        await rig.send(.runAt(Self.id, ScheduleFixture.date(2026, 12, 26, 11)))
        #expect(rig.links.gate.count("resume") == 1)
        #expect(rig.cron.gate.calls.filter { $0.hasPrefix("update") || $0.hasPrefix("resume") }
            == ["update atlas/\(Self.jobID)", "resume atlas/\(Self.jobID)"])
        #expect(rig.cron.all().first?.nextRunAt == ScheduleFixture.date(2026, 12, 26, 11))
    }

    // MARK: 한 번 더

    /// 덧붙여 실행: 30초 뒤에 한 번 도는 사본을 같은 대화에 연결한다. 원래 예약은 그대로다.
    @Test func runWithMakesAOneTimeCopy() async {
        let rig = await rig(links: [.init(profile: "atlas", jobID: Self.jobID, name: "아침 브리핑", destination: .topic, topicID: "t-head")])
        await rig.send(.openPane(.runWith))
        await rig.send(.runWith(Self.id, "짧게"))
        let jobs = rig.cron.all()
        #expect(jobs.count == 2)
        #expect(jobs[0].enabled && jobs[0].timing.expr == "0 9 * * *" && jobs[0].prompt == "오늘 일정을 정리해 줘")
        #expect(jobs[1].name == "아침 브리핑 (한 번)" && jobs[1].enabled && jobs[1].repeatTimes == 1)
        #expect(jobs[1].timing.runAt == ScheduleFixture.now.addingTimeInterval(30))
        #expect(jobs[1].prompt.hasSuffix("짧게"))
        #expect(rig.links.link("made1")?.topicID == "t-head")
        #expect(rig.state.detail?.pane == nil)
        #expect(rig.state.toast?.text == "1분 안에 시작해요.")
        #expect(rig.cron.gate.count("trigger") == 0)
    }

    /// 만들다 실패하면 창과 까닭이 남고, 다시 눌러도 사본은 하나다.
    @Test func copyContinuesAfterAFailure() async {
        let rig = await rig()
        await rig.send(.openPane(.at))
        #expect(rig.state.detail?.pane == .at(revive: false))
        rig.cron.gate.fail("resume", ScheduleFakeCron.refusal(503, "busy"))
        let at = ScheduleFixture.date(2026, 12, 26, 11)
        await rig.send(.runAt(Self.id, at))
        #expect(rig.state.detail?.pane == .at(revive: false))
        #expect(rig.state.detail?.error != nil)
        await rig.send(.runAt(Self.id, at.addingTimeInterval(3600)))
        #expect(rig.cron.creations.count == 1)
        #expect(rig.cron.all().last?.timing.runAt == at.addingTimeInterval(3600))
        #expect(rig.cron.all().last?.enabled == true)
        #expect(rig.state.detail?.pane == nil)
    }

    @Test func pastTimeIsRefused() async {
        let rig = await rig()
        await rig.send(.openPane(.at))
        await rig.send(.runAt(Self.id, ScheduleFixture.now))
        #expect(rig.state.detail?.error != nil && rig.state.detail?.pane != nil)
        #expect(rig.cron.gate.count("create") == 0)
    }

    /// 끝난 한 번짜리는 같은 예약으로 되살린다. `한 번 더 실행`은 30초 뒤다.
    @Test func finishedOneShotIsRearmed() async {
        let rig = await rig(Self.finishedOnce)
        #expect(rig.state.detail?.primary == .onceMore)
        #expect(rig.state.detail?.secondary == .reschedule)
        await rig.send(.onceMore(Self.id))
        #expect(rig.links.gate.count("rearm") == 1)
        #expect(rig.cron.all().count == 1)
        #expect(rig.cron.all().first?.nextRunAt == ScheduleFixture.now.addingTimeInterval(30))
        #expect(rig.section(Self.jobID) == .upcoming)
        #expect(rig.cron.gate.count("update") + rig.cron.gate.count("trigger") == 0)
    }

    @Test func reviveAtAChosenTime() async {
        let rig = await rig(Self.finishedOnce)
        await rig.send(.openPane(.at))
        #expect(rig.state.detail?.pane == .at(revive: true))
        rig.links.gate.fail("rearm", Self.timeout, applied: true)
        await rig.send(.runAt(Self.id, ScheduleFixture.date(2026, 12, 26, 11)))
        // 답은 못 받았지만 목록에서 되살아난 것을 봤다.
        #expect(rig.state.detail?.pane == nil && rig.state.detail?.error == nil)
        #expect(rig.cron.all().first?.nextRunAt == ScheduleFixture.date(2026, 12, 26, 11))
    }

    // MARK: 지우기

    /// 7초 동안 숨기기만 하고, 그 뒤에 지운다.
    @Test func deletesAfterSevenSeconds() async {
        let rig = await rig()
        await rig.send(.delete(Self.id))
        #expect(rig.row(Self.jobID) == nil)
        #expect(rig.state.toast?.undo == true)
        #expect(rig.cron.gate.count("delete") == 0)
        await rig.poll()
        #expect(rig.row(Self.jobID) == nil && rig.cron.all().count == 1)
        rig.clock.fire(.seconds(7))
        await rig.idle()
        #expect(rig.cron.gate.count("delete") == 1)
        #expect(rig.cron.all().isEmpty)
        #expect(rig.state.toast == nil)
    }

    @Test func undoKeepsTheJob() async {
        let rig = await rig()
        await rig.send(.delete(Self.id))
        await rig.send(.undo)
        #expect(rig.row(Self.jobID) != nil && rig.state.selected == Self.id && rig.state.toast == nil)
        rig.clock.fire(.seconds(7))
        await rig.idle()
        #expect(rig.cron.gate.count("delete") == 0)
    }

    /// 기다리는 사이 끊기거나 서버가 바뀌면 지우지 않는다.
    @Test(arguments: [false, true])
    func losingTheServerCancelsTheDelete(_ switched: Bool) async {
        let rig = await rig()
        await rig.send(.delete(Self.id))
        if switched {
            let other = ScheduleFakeCron()
            rig.model.connect(other, links: ScheduleFakeLinks(other), serverID: "server-2")
        } else {
            rig.model.connect(nil, links: nil, serverID: nil)
            #expect(rig.row(Self.jobID) != nil)
            #expect(rig.state.toast?.text.contains("지우지 않았어요") == true)
        }
        rig.clock.fire(.seconds(7))
        await rig.idle()
        #expect(rig.cron.gate.count("delete") == 0)
        #expect(rig.cron.all().count == 1)
    }

    /// 지우기 직전에 그 직원의 예약인지 다시 본다. 이미 없으면 지우기를 부르지 않는다.
    @Test func deleteChecksTheOwnerFirst() async {
        let rig = await rig()
        await rig.send(.delete(Self.id))
        rig.cron.drop(Self.jobID)
        rig.clock.fire(.seconds(7))
        await rig.idle()
        #expect(rig.cron.gate.count("delete") == 0)
        #expect(rig.state.toast == nil)
    }

    @Test func failedDeleteBringsTheJobBack() async {
        let rig = await rig()
        await rig.send(.delete(Self.id))
        rig.cron.gate.fail("delete", ScheduleError.profileMismatch)
        rig.clock.fire(.seconds(7))
        await rig.idle()
        #expect(rig.row(Self.jobID) != nil)
        #expect(rig.state.toast?.text.contains("지우지 못했어요") == true)
    }

    /// 둘을 잇따라 지우면 앞의 것은 바로 지우고 뒤의 것만 되돌릴 수 있다.
    @Test func deletingAnotherCommitsTheFirst() async {
        let rig = await ScheduleRig([ScheduleFixture.job(), ScheduleFixture.job("second", name: "둘째")]).open()
        await rig.send(.delete(Self.id))
        await rig.send(.delete(.atlas("second")))
        #expect(rig.cron.all().map(\.id) == ["second"])
        #expect(rig.state.toast?.undo == true)
        await rig.send(.undo)
        #expect(rig.row("second") != nil)
    }

    /// 되돌리기가 떠 있는 동안의 알림은 그 뒤에 보인다.
    @Test func noticesWaitForTheUndo() async {
        let rig = await ScheduleRig([ScheduleFixture.job(), ScheduleFixture.job("second", name: "둘째")]).open()
        await rig.send(.delete(Self.id))
        await rig.send(.setOn(.atlas("second"), false))
        #expect(rig.state.toast?.undo == true)
        rig.clock.fire(.seconds(7))
        await rig.idle()
        #expect(rig.state.toast?.text == "‘둘째’ 예약을 멈췄어요.")
        await rig.send(.dismissToast(rig.state.toast?.id ?? UUID()))
        #expect(rig.state.toast == nil)
    }

    // MARK: 바꿀 수 없는 예약

    /// HEJO 내부용은 보기만 한다.
    @Test func internalJobsCannotBeTouched() async {
        let rig = await rig { $0.name = "hejo-recall-backup" }
        #expect(rig.state.detail?.source == .hejoInternal)
        #expect(rig.state.detail?.primary == ScheduleDetailState.Primary.none)
        #expect(rig.state.detail?.secondary == ScheduleDetailState.Secondary.none)
        #expect(rig.state.detail?.menu == [])
        #expect(rig.row(Self.jobID)?.canToggle == false)
        rig.cron.gate.clear()
        for action: ScheduleAction in [.run(Self.id), .setOn(Self.id, false), .delete(Self.id), .edit(Self.id, .basic), .openPane(.notes),
                                       .runWith(Self.id, "짧게"), .runAt(Self.id, ScheduleFixture.date(2026, 12, 30))] {
            await rig.send(action)
        }
        #expect(rig.cron.gate.calls.isEmpty)
        #expect(rig.state.editor == nil)
    }

    @Test(arguments: [true, false])
    func signalsStayReadOnlyEvenWithoutLinks(_ loaded: Bool) async {
        let job = ScheduleFixture.job {
            $0.script = "hejo-signal.py"
            $0.noAgent = true
            $0.live = .at(16, 20, id: "e9", "running")
        }
        let link = ScheduleLink(profile: "atlas", jobID: Self.jobID, name: "금융 예약", signal: .finance)
        let rig = ScheduleRig([job], links: [link])
        if !loaded { rig.links.gate.breaks("links", Self.timeout) }
        await rig.open()
        await rig.send(.select(Self.id))
        #expect(rig.state.detail?.source == .signal)
        #expect(rig.state.detail?.name == (loaded ? "금융 예약" : "예약 신호"))
        #expect(rig.state.detail?.ask.contains("헤드") == true)
        #expect(rig.state.detail?.primary == ScheduleDetailState.Primary.none)
        #expect(rig.state.detail?.secondary == ScheduleDetailState.Secondary.none)
        #expect(rig.state.detail?.menu == [])
        #expect(rig.row(Self.jobID)?.canToggle == false)
        rig.cron.gate.clear()
        rig.links.gate.clear()
        for action: ScheduleAction in [.run(Self.id), .setOn(Self.id, false), .delete(Self.id), .edit(Self.id, .basic),
                                       .openPane(.notes), .stop(Self.id, reason: "중지")] {
            await rig.send(action)
        }
        #expect(rig.cron.gate.calls.isEmpty && rig.links.gate.calls.isEmpty)
        #expect(rig.state.editor == nil)
    }

    @Test func artifactSignalUsesTheMatchingStaffAndJob() async {
        let next = ScheduleFixture.date(2026, 12, 25, 11)
        let job = ScheduleFixture.job(cron: "0 11 * * *") {
            $0.nextRunAt = next
            $0.script = "hejo-signal.py"
        }
        let link = ScheduleLink(profile: "atlas", jobID: Self.jobID, name: "아티팩트 새로 만들기",
                                signal: .artifact, artifactID: "art1")
        let other = ScheduleFixture.job(Self.jobID, profile: "mira")
        let rig = ScheduleRig([job, other], links: [link])
        rig.artifacts = [Artifact(
            id: "art1", topicID: nil, projectID: nil, projectName: "공부", flightCode: "HJ029", profile: "atlas", slug: "chart", kind: .table,
            title: "반년 지출 흐름", version: 3, openedVersion: 3, daily: true, createdAt: "", updatedAt: "")]
        await rig.open()
        await rig.send(.select(.artifact("art1")))
        #expect(rig.state.list.total == 2)
        #expect(rig.row(Self.jobID)?.staff.profile == "mira" && rig.row(Self.jobID)?.canToggle == true)
        #expect(rig.state.detail?.next == next && rig.state.detail?.when.contains("11") == true)
        #expect(rig.state.detail?.secondary == .turnOffDaily)
        rig.cron.edit(Self.jobID) { ($0.enabled, $0.state) = (false, "paused") }
        await rig.poll()
        #expect(rig.state.detail?.condition == .paused && rig.state.detail?.next == nil)
        rig.artifacts = []
        rig.links.edit { $0.schedules = [] }
        await rig.poll()
        #expect(rig.state.detail == nil)
        #expect(rig.model.entry(Self.id)?.source == .signal)
    }

    /// 다른 직원의 신호는 같은 아티팩트 번호를 적어 와도 그 아티팩트의 줄에 합치지 않는다.
    @Test func anotherStaffsSignalIsNotMergedIntoTheArtifact() async {
        let job = ScheduleFixture.job(Self.jobID, profile: "mira", cron: "0 11 * * *") { $0.script = "hejo-signal.py" }
        let link = ScheduleLink(profile: "mira", jobID: Self.jobID, name: "아티팩트 새로 만들기", signal: .artifact, artifactID: "art1")
        let rig = ScheduleRig([job], links: [link])
        rig.artifacts = [LibraryBench.artifact("art1", profile: "atlas")]
        await rig.open()
        #expect(rig.state.list.total == 2 && rig.model.entry(.job(profile: "mira", jobID: Self.jobID))?.source == .signal)
        await rig.send(.select(.artifact("art1")))
        #expect(rig.state.detail?.when.contains("11") == false && rig.state.detail?.next == nil)
    }

    /// 연결 정보를 읽지 못했거나, 넘어간 신호의 예약이 목록에 없으면 시각을 지어내지 않는다.
    @Test(arguments: [true, false])
    func artifactScheduleIsNotInventedWhenTheSignalIsUnknown(_ read: Bool) async {
        let link = ScheduleLink(profile: "atlas", jobID: "gone1", name: "아티팩트 새로 만들기", signal: .artifact, artifactID: "art1")
        let rig = ScheduleRig([ScheduleFixture.job()], links: [link])
        if !read { rig.links.gate.breaks("links", Self.timeout) }
        rig.artifacts = [LibraryBench.artifact("art1", profile: "atlas")]
        await rig.open()
        await rig.send(.select(.artifact("art1")))
        #expect(rig.state.detail?.when == "일정 확인 중" && rig.state.detail?.next == nil)
        #expect(rig.state.detail?.secondary == .turnOffDaily)
    }

    @Test func oldEditorCannotOverwriteAnArtifactSignal() async throws {
        let rig = await rig()
        await rig.send(.edit(Self.id, .basic))
        var draft = try #require(rig.state.editor?.initial)
        draft.name = "새 이름"
        rig.links.edit {
            $0.schedules = [ScheduleLink(profile: "atlas", jobID: Self.jobID, name: "아티팩트 새로 만들기",
                                         signal: .artifact, artifactID: "art1")]
        }
        rig.artifacts = [LibraryBench.artifact("art1", profile: "atlas")]
        await rig.poll()
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error?.contains("헤드") == true)
        #expect(rig.cron.updates.isEmpty)
    }

    /// 아티팩트 줄은 끄기와 열기만 된다.
    @Test func artifactRowsCanOnlyBeTurnedOff() async {
        let rig = ScheduleRig([ScheduleFixture.job()])
        rig.artifacts = [Artifact(
            id: "art1", topicID: nil, projectID: nil, projectName: "공부", flightCode: "HJ029", profile: "mira", slug: "chart", kind: .table,
            title: "반년 지출 흐름", version: 3, openedVersion: 3, daily: true, createdAt: "", updatedAt: "")]
        await rig.open()
        let id = ScheduleID.artifact("art1")
        await rig.send(.select(id))
        #expect(rig.state.detail?.caption == "아티팩트 갱신")
        // 신호로 넘어가지 않은 것은 매일 아침 8시(서울).
        #expect(rig.state.detail?.next == ScheduleFixture.date(2026, 12, 25, 8))
        #expect(rig.state.detail?.when.contains("8:00") == true)
        #expect(rig.state.detail?.primary == .openArtifact && rig.state.detail?.secondary == .turnOffDaily)
        await rig.send(.openArtifact(id))
        #expect(rig.opened == ["art1"])
        rig.turnOffFailure = Self.timeout
        await rig.send(.setOn(id, false))
        #expect(rig.state.detail?.error != nil && rig.state.list.total == 2)
        rig.turnOffFailure = nil
        rig.artifacts = []
        await rig.send(.setOn(id, false))
        #expect(rig.turnedOff == ["art1"])
        #expect(rig.state.list.total == 1)
    }

    // MARK: 메모장

    @Test func notesReadWriteAndDelete() async {
        let rig = await rig()
        rig.links.setNotes([.init(key: "진도", value: "1과\n2과")])
        await rig.send(.openPane(.notes))
        func notes() -> ScheduleNotesState? { if case .notes(let notes)? = rig.state.detail?.pane { notes } else { nil } }
        #expect(notes()?.phase == .ready && notes()?.notes.map(\.value) == ["1과\n2과"])
        await rig.send(.setNote(key: "말투", value: "짧게"))
        #expect(notes()?.notes.map(\.key) == ["진도", "말투"])
        rig.links.gate.fail("setNote", HejoError.hermesError(ServerMessage(code: "hermes_error")))
        await rig.send(.removeNote(key: "진도"))
        #expect(notes()?.error != nil && notes()?.saving == nil && notes()?.notes.count == 2)
        await rig.send(.removeNote(key: "진도"))
        #expect(notes()?.notes.map(\.key) == ["말투"] && notes()?.error == nil)
        await rig.send(.closePane)
        #expect(rig.state.detail?.pane == nil)
    }

    /// 창을 닫은 뒤에 온 메모는 다시 열지 않는다.
    @Test func lateNotesAreDropped() async {
        let rig = await rig()
        rig.links.gate.hold("notes")
        rig.model.send(.openPane(.notes))
        #expect(await waitUntil { rig.links.gate.waiting("notes") == 1 })
        rig.model.send(.closePane)
        rig.links.gate.release("notes")
        await rig.idle()
        #expect(rig.state.detail?.pane == nil)
    }
}
