import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct StudioPushReviewTests {
    private func open(_ server: FakePushServer, now: @escaping @MainActor () -> Date = { Date() }) async -> StudioPushReviewModel {
        let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server), now: now)
        await model.prepare()
        return model
    }

    // MARK: 막힌 이유

    @Test func aBlockedReviewOpensAndCanBeApprovedAfterReopening() async throws {
        let server = FakePushServer()
        let moved = try PushFixtures.reason("remote_moved")
        await server.configure { $0.blocking = [moved] }
        let blocked = await open(server)
        #expect(blocked.phase == .ready && !blocked.canConfirm)
        #expect(blocked.review?.push.reasons == [moved])
        await blocked.confirm()
        #expect(await server.confirms.isEmpty)
        // 창을 닫고 원인을 푼 뒤 다시 연다.
        await server.configure { $0.blocking = [] }
        let reopened = await open(server)
        #expect(reopened.canConfirm && reopened.blockers.isEmpty)
        await reopened.confirm()
        #expect(reopened.phase == .pushed)
        #expect(await server.executions == 1)
    }

    @Test func failedCheckBlocksFinalButton() async {
        let server = FakePushServer()
        await server.configure { $0.failed = "paths" }
        let model = await open(server)
        #expect(model.phase == .ready && !model.canConfirm)
        #expect(model.blockers == ["통과하지 못한 검사: 바뀐 파일의 범위"])
        await model.confirm()
        #expect(await server.confirms.isEmpty)
    }

    @Test func checkNamesAreShownInPlainWords() {
        let names = ["policy", "conflicts", "paths", "changes", "brand_new_check"]
        let labels = names.map(StudioPushReviewModel.checkLabel)
        #expect(Set(labels).count == names.count)
        #expect(labels.allSatisfy { $0.range(of: "[A-Za-z_]", options: .regularExpression) == nil })
    }

    @Test func labelsNeverContainRepositoryNames() async {
        let invented = "demo-tools-repo"
        func opened(_ push: StudioDevPush) async -> StudioPushReviewModel {
            let model = StudioPushReviewModel(job: PushFixtures.job(), client: StaticPushClient(review: PushFixtures.review(push)))
            await model.prepare()
            return model
        }
        for (target, label) in [("tool", "도구 저장소"), ("skill", "스킬 저장소"), ("public", "공개 저장소")] {
            let model = await opened(PushFixtures.push(target: target))
            #expect(model.targetLabel == label && model.canConfirm)
        }
        let unknown = await opened(PushFixtures.push(target: invented))
        #expect(unknown.targetLabel == nil && !unknown.canConfirm)
        #expect(!(await opened(PushFixtures.push(commit: "abc1234"))).canConfirm)
        #expect(!(await opened(PushFixtures.push(approval: nil))).canConfirm)
    }

    // MARK: 기기 등록

    @Test func finalButtonTurnsOnOnlyAfterThisMacIsRegistered() async throws {
        let server = FakePushServer()
        for enrollment in [StudioEnrollment.notRegistered, .tooManyDevices] {
            await server.configure { $0.enrollment = enrollment }
            let model = await open(server)
            #expect(model.review?.push.approval != nil && model.review?.enrollment == enrollment)
            #expect(!model.canConfirm)
            await model.confirm()
        }
        #expect(await server.confirms.isEmpty)
        await server.configure { $0.enrollment = .ready }
        let registered = await open(server)
        #expect(registered.canConfirm)
        // 서버가 등록부의 문제를 알리면 승인 기록이 있어도 끈다.
        let device = try PushFixtures.reason("no_device")
        await server.configure { $0.device = [device] }
        let refused = await open(server)
        #expect(refused.review?.push.approval != nil && refused.review?.enrollment == .ready && !refused.canConfirm)
    }

    // MARK: 만료

    @Test func approvalLastsTwentyFourHours() async {
        // 서버 대역과 모델이 같은 주입 시계를 쓴다. 보여 준 때는 정수 초다.
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        var clock = start
        let server = FakePushServer()
        await server.configure { $0.now = start }
        let model = await open(server) { clock }
        for seconds in [31, 60 * 60, 24 * 60 * 60 - 1] {
            clock = start + TimeInterval(seconds)
            #expect(model.canConfirm, "\(seconds)초")
        }
        clock = start + 24 * 60 * 60
        #expect(!model.canConfirm && model.blockers.contains { $0.contains("시간이 지났어요") })
        await model.confirm()
        #expect(await server.confirms.isEmpty)
        let later = clock
        await server.configure { $0.now = later }
        await model.prepare()
        #expect(model.review?.push.approval?.approvalID == "ap_2" && model.canConfirm)
    }

    // MARK: 보내지 않은 승인

    @Test func aChangeAfterApprovalShowsTheReasonAndPreparesAgain() async throws {
        let server = FakePushServer()
        let model = await open(server)
        let moved = try PushFixtures.reason("remote_moved")
        await server.configure { $0.answer = .stale([moved]); $0.blocking = [moved] }
        await model.confirm()
        #expect(model.notice?.contains("푸시하지 않았어요") == true && model.notice?.contains(moved.title) == true)
        #expect(model.phase == .ready && !model.canConfirm && model.review?.push.reasons == [moved])
        #expect(await server.prepares == 2)
        #expect(await server.confirms == ["ap_1"])
        // 원인이 풀려도 사용자가 다시 준비하고 버튼을 다시 눌러야만 보낸다.
        await server.configure { $0.answer = .pushed; $0.blocking = [] }
        await model.prepare()
        #expect(model.canConfirm && model.notice == nil)
        #expect(await server.confirms.count == 1)
        await model.confirm()
        #expect(model.phase == .pushed)
        #expect(await server.confirms == ["ap_1", "ap_2"])
        #expect(await server.executions == 1)
    }

    @Test func aRefusedSignatureCanBeApprovedAgainByTheUser() async {
        let server = FakePushServer()
        let model = await open(server)
        await server.configure { $0.answer = .refused(PushConfirmError.rejected(status: 403)); $0.enrollment = .notRegistered }
        await model.confirm()
        #expect(model.notice?.contains("승인을 확인하지 못해") == true)
        #expect(model.phase == .ready && !model.canConfirm)            // 다시 읽은 등록 상태로 끈다
        #expect(await server.confirms.count == 1)
        // 서버가 승인을 쓰지 않았으므로 같은 승인을 다시 준다.
        await server.configure { $0.answer = .pushed; $0.enrollment = .ready }
        await model.prepare()
        #expect(model.review?.push.approval?.approvalID == "ap_1" && model.canConfirm)
        #expect(await server.confirms.count == 1)
        await model.confirm()
        #expect(model.phase == .pushed)
        #expect(await server.executions == 1)
    }

    @Test func anApprovalThatNeverLeftKeepsItsPlace() async {
        let server = FakePushServer()
        let model = await open(server)
        // 누르는 사이 이 Mac의 등록이 사라졌다: 등록 안내만 바뀐다.
        await server.configure { $0.answer = .refused(PushConfirmError.notEnrolled(.notRegistered)) }
        await model.confirm()
        #expect(model.phase == .ready && model.review?.enrollment == .notRegistered && !model.canConfirm)
        await model.prepare()
        #expect(model.canConfirm)
        for error in [PushConfirmError.notSent, .rejected(status: 401)] {
            await server.configure { $0.answer = .refused(error) }
            await model.confirm()
            guard case .failed(let text) = model.phase else { Issue.record("\(error)"); return }
            #expect(text.contains("푸시하지 않았어요") && !text.contains("401"))
            #expect(!model.canConfirm)
            await model.prepare()
            #expect(model.review?.push.approval?.approvalID == "ap_1" && model.canConfirm)
        }
        await server.configure { $0.answer = .pushed }
        await model.confirm()
        #expect(model.phase == .pushed)
        #expect(await server.executions == 1)
    }

    @Test func aFailedReviewSaysWhyAndCanBeRetried() async {
        let server = FakePushServer()
        await server.configure { $0.prepareError = HejoError.http(status: 503, ServerMessage(code: "studio_unavailable")) }
        let model = await open(server)
        #expect(model.phase == .failed("개발 세션에 연결할 수 없어요. 잠시 뒤 다시 준비해 주세요."))
        await server.configure { $0.prepareError = nil }
        await model.prepare()
        #expect(model.canConfirm)
        // 다른 작업의 검토는 받지 않는다.
        let foreign = StudioPushReviewModel(job: StudioFixture.job("other"),
                                            client: StaticPushClient(review: PushFixtures.review(PushFixtures.push())))
        await foreign.prepare()
        #expect(foreign.review == nil && !foreign.canConfirm)
    }

    @Test func onlyJobsWithoutArchiveAreCheckingAPush() throws {
        for (example, checking) in [("studio-approvals-post-unknown", true), ("studio-approvals-post-ok", false),
                                    ("studio-jobs-post-prepare-push", false), ("studio-jobs-post-archive", false)] {
            let job = try #require(try ConsentFixtures.example(example).response["job"])
            let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
            #expect(decoded.isCheckingPush == checking, "\(example)")
        }
        #expect(!StudioFixture.job("old").isCheckingPush)              // 보관 칸이 없는 이전 서버
    }

    // MARK: 손으로 완료 처리한 작업

    static let finishedByHand = "푸시가 확인되지 않은 채 완료 처리된 작업이에요. 푸시하려면 작업을 다시 열어 주세요."

    /// 창을 연 사이 다른 기기가 완료 처리했다. 푸시가 끝난 것이 아니다. 서버가 원격에서 확인한 뒤에만 끝났다고 한다.
    @Test func aJobFinishedByHandIsNotPushed() async {
        let server = FakePushServer()
        let model = await open(server)
        await server.configure { $0.outcome = .finished }
        await model.prepare()
        #expect(model.phase == .failed(Self.finishedByHand) && !model.canConfirm)
        await server.configure { $0.outcome = .pushed }
        await model.prepare()
        #expect(model.phase == .pushed)
        #expect(await server.prepares == 1)
        #expect(await server.confirms.isEmpty)
    }
}

@MainActor @Observable private final class ReviewHold {
    var reason: String?
}

/// 실제 창에 띄운 검토 화면.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioPushReviewViewTests {
    /// 계약 6절의 이유 코드와 서버의 검사 이름. 화면 어디에도 보이면 안 된다.
    static let codes = ["head_moved", "wrong_branch", "uncommitted_changes", "outside_paths", "no_changes", "shared_checkout",
                        "base_moved", "remote_moved", "remote_unknown", "not_a_repository", "multiple_targets", "outside_target",
                        "no_device", "too_many_devices", "policy", "conflicts", "paths", "changes"]

    private func show(_ job: StudioDevJob, _ client: any PushReviewClient, clipboard: MockClipboard = MockClipboard()) -> NSWindow {
        RowInteraction.show(StudioPushReviewView(job: job, client: client, clipboard: clipboard, openDevices: {}, close: {}),
                            size: CGSize(width: 600, height: 760))
    }

    static let pushOnly = "푸시만 해요. 릴리스는 하지 않아요"

    private func node(_ window: NSWindow, _ identifier: String) -> StudioViewLabels.Node? {
        StudioViewLabels.nodes(window).first { $0.identifier == identifier }
    }

    @Test func blockedReviewShowsTheServerSentencesAndNoCodes() async throws {
        let prepared = try PushFixtures.blockedExample(), clipboard = MockClipboard()
        let review = StudioPushReview(job: prepared.job, push: prepared.push, enrollment: .notRegistered, serverID: "fixture")
        let window = show(prepared.job, StaticPushClient(review: review), clipboard: clipboard)
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(10)) { node(window, "studio.push.copy") != nil })
        let labels = StudioViewLabels.collect(window)
        #expect(prepared.push.reasons.count == 2)
        for reason in prepared.push.reasons {
            #expect(labels.contains(reason.title) && labels.contains(reason.action), "\(labels)")
        }
        let say = try #require(prepared.push.reasons.first?.say)
        #expect(labels.contains(say), "\(labels)")
        #expect(labels.contains(prepared.job.title), "\(labels)")
        for code in Self.codes { #expect(!labels.contains { $0.contains(code) }, "\(code): \(labels)") }
        #expect(node(window, "studio.push.approve")?.enabled == false)
        #expect(node(window, "studio.enrollment.open")?.enabled == true)
        // 부하로 누름이 유실되면 다시 누른다.
        for _ in 0..<5 where clipboard.copied.isEmpty {
            await RowInteraction.click(window, try #require(RowInteraction.find(window, identifier: "studio.push.copy").first))
            _ = await waitUntil(timeout: .seconds(1)) { !clipboard.copied.isEmpty }
        }
        #expect(clipboard.copied == [say])
    }

    @Test func cleanReviewShowsTheSignedTitleAndOneFinalButton() async throws {
        let review = PushFixtures.review(PushFixtures.push(title: "서명할 제목"))
        let window = show(PushFixtures.job(), StaticPushClient(review: review))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(10)) { node(window, "studio.push.approve")?.enabled == true })
        let labels = StudioViewLabels.collect(window)
        #expect(labels.contains("서명할 제목") && labels.contains(PushFixtures.commit), "\(labels)")
        #expect(!labels.contains { $0.contains("남은 시간") }, "\(labels)")
        #expect(node(window, "studio.enrollment.open") == nil && node(window, "studio.push.copy") == nil)
    }

    /// 방의 상태를 읽지 못한 동안에는 창을 두고 최종 승인만 막는다.
    @Test func aHeldRoomKeepsTheReviewAndBlocksOnlyApproval() async throws {
        let hold = ReviewHold(), reason = "개발 대화를 읽지 못했어요."
        let window = RowInteraction.show(
            StudioPushReviewView(job: PushFixtures.job(), client: StaticPushClient(review: PushFixtures.review(PushFixtures.push())),
                                 clipboard: MockClipboard(), openDevices: {}, close: {}, hold: { hold.reason }),
            size: CGSize(width: 600, height: 760))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(10)) { node(window, "studio.push.approve")?.enabled == true })
        hold.reason = reason
        try #require(await waitUntil(timeout: .seconds(10)) { node(window, "studio.push.approve")?.enabled == false })
        #expect(StudioViewLabels.collect(window).contains(reason))
        #expect(node(window, "studio.push.close")?.enabled == true)
        hold.reason = nil
        #expect(await waitUntil(timeout: .seconds(10)) { node(window, "studio.push.approve")?.enabled == true })
    }

    @Test func pushOnlyNoteSharesTheRowWithoutSqueezingTheButtons() async throws {
        let window = show(PushFixtures.job(), StaticPushClient(review: PushFixtures.review(PushFixtures.push())))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(10)) { node(window, "studio.push.approve")?.enabled == true })
        let nodes = RowInteraction.nodes(window)
        let note = try #require(nodes.first { $0.text == Self.pushOnly }).frame
        func button(_ name: String) throws -> CGRect { try #require(nodes.first { $0.identifier == "studio.push." + name }).frame }
        let prepare = try button("prepare"), close = try button("close"), approve = try button("approve")
        // 왼쪽에 빈자리가 남으면 글도 단추도 줄어들지 않은 것이다.
        #expect(note.minX - prepare.maxX > 20 && note.maxX <= close.minX && close.maxX <= approve.minX,
                "\(prepare) \(note) \(close) \(approve)")
        #expect(note.minY < approve.maxY && approve.minY < note.maxY && window.frame.contains(approve), "\(note) \(approve)")
    }

    @Test func checkingReviewOffersNoWayToSendOrRecheck() async throws {
        let server = FakePushServer()
        await server.configure { $0.outcome = .checking }
        let window = show(PushFixtures.job(), FakePushClient(server: server))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(10)) {
            StudioViewLabels.collect(window).contains("푸시 결과를 확인하고 있어요. 1분마다 확인해 알려 드려요")
        })
        let nodes = StudioViewLabels.nodes(window)
        #expect(nodes.contains { $0.identifier == "studio.push.close" })
        #expect(!nodes.contains { ["studio.push.approve", "studio.push.prepare"].contains($0.identifier) })
        #expect(!nodes.contains { $0.label.contains("다시 확인") || $0.label == Self.pushOnly })
        #expect(await server.prepares == 0)
    }

    /// 푸시가 확인된 작업이면 스스로 닫히고, 손으로 완료 처리한 작업이면 까닭을 보이고 열려 있다.
    @Test(arguments: [true, false]) func theWindowClosesOnlyForAConfirmedPush(confirmed: Bool) async throws {
        let server = FakePushServer()
        await server.configure { $0.outcome = confirmed ? .pushed : .finished }
        var closed = 0
        let window = RowInteraction.show(
            StudioPushReviewView(job: PushFixtures.job(), client: FakePushClient(server: server), clipboard: MockClipboard(),
                                 openDevices: {}, close: { closed += 1 }), size: CGSize(width: 600, height: 760))
        defer { RowInteraction.close(window) }
        if confirmed {
            #expect(await waitUntil(timeout: .seconds(10)) { closed == 1 })
        } else {
            #expect(await waitUntil(timeout: .seconds(10)) {
                StudioViewLabels.collect(window).contains(StudioPushReviewTests.finishedByHand)
            })
            #expect(closed == 0 && node(window, "studio.push.approve")?.enabled != true)
        }
    }
}
