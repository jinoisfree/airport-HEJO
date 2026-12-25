// 기존 hejo 저장소 @ 79eb75a 의 PetActivity·PetPointerInteraction·PetView.animate 규칙을 시계 주입으로 확인한다.
import CoreGraphics
import Foundation
import Testing
@testable import HejoApp

@Suite struct PetPoseEngineTests {
    // 화면 1000×800, 펫 몸통 하나(가운데 100×100). 포인터는 기본으로 몸통 밖.
    private let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let body = CGRect(x: 450, y: 350, width: 100, height: 100)
    private let away = CGPoint(x: 50, y: 50)

    private func input(_ now: TimeInterval, _ edit: (inout PetPoseInput) -> Void = { _ in }) -> PetPoseInput {
        var value = PetPoseInput(now: now)
        value.pointer = away; value.sprite = body; value.display = display
        edit(&value)
        return value
    }

    // 규칙: 아무 신호가 없으면 쉬기(행 0).
    @Test func idleWhenNothingHappens() {
        var engine = PetPoseEngine(now: 0)
        #expect(engine.update(input(1)).frame.row == 0)
    }

    // 규칙: 허락·질문 대기는 폰 흔들기(행 6), 오류는 오류(행 5), 답 대기는 컴퓨터(행 8), 직원 작업 중은 작업 중(행 7).
    @Test func signalsChooseRows() {
        var engine = PetPoseEngine(now: 0)
        #expect(engine.update(input(1) { $0.asked = true }).frame.row == 6)
        #expect(engine.update(input(2) { $0.taskState = .failed }).frame.row == 5)
        #expect(engine.update(input(3) { $0.typing = true }).frame.row == 8)
        #expect(engine.update(input(4) { $0.taskState = .running }).frame.row == 7)
    }

    // 규칙: 우선순위는 허락 대기 > 답 대기 > 오류 > 작업 중이다(원본: asked ? waiting : typing ? running : taskState).
    @Test func priorityOrder() {
        var engine = PetPoseEngine(now: 0)
        #expect(engine.update(input(1) { $0.asked = true; $0.typing = true; $0.taskState = .failed }).animation == .waiting)
        #expect(engine.update(input(2) { $0.typing = true; $0.taskState = .failed }).animation == .replyWaiting)
        #expect(engine.update(input(3) { $0.taskState = .failed }).animation == .failed)
        #expect(engine.update(input(4) { $0.taskState = .running }).animation == .running)
    }

    // 규칙: 보낸 직후 0.7초 동안 손 흔들기(행 3), 그 뒤 원래 자세. 허락 대기·오류가 있으면 흔들지 않는다.
    @Test func waveRightAfterSend() {
        var engine = PetPoseEngine(now: 0)
        engine.noteSend(now: 10)
        #expect(engine.update(input(10.1) { $0.typing = true }).frame.row == 3)
        #expect(engine.update(input(10.69) { $0.typing = true }).frame.row == 3)
        #expect(engine.update(input(10.71) { $0.typing = true }).frame.row == 8)
        var blocked = PetPoseEngine(now: 0)
        blocked.noteSend(now: 10)
        #expect(blocked.update(input(10.1) { $0.asked = true }).frame.row == 6)
    }

    // 규칙: 마우스가 펫 몸통에 들어오면 점프(행 4)하고 0.84초 뒤 따라보기(행 9·10)로 넘어간다(몸통 한가운데면 방향이 없어 그대로).
    @Test func pointerEntryJumpsThenLooks() {
        var engine = PetPoseEngine(now: 0)
        _ = engine.update(input(1))
        let inside = CGPoint(x: body.midX + 20, y: body.midY + 30)
        let jump = engine.update(input(2) { $0.pointer = inside })
        #expect(jump.frame.row == 4 && jump.jumpElapsed == 0)
        let later = engine.update(input(2.9) { $0.pointer = inside })
        #expect(later.jumpElapsed == nil)
        #expect([9, 10].contains(later.frame.row) && later.looking)
    }

    // 따라보는 동안 방향 경계와 몸통 중심에서 직전 시선을 유지하고, 추적이 끊기면 잊는다.
    @Test func lookDirectionPersistsOnlyWhileTracking() {
        var engine = PetPoseEngine(now: 0)
        func point(_ time: TimeInterval, _ dx: CGFloat, _ dy: CGFloat) -> PetAnimationFrame {
            engine.update(input(time) {
                $0.pointer = CGPoint(x: body.midX + dx, y: body.midY + dy)
                $0.reducedMotion = true
            }).frame
        }
        let up = PetAnimationFrame(row: 9, column: 0)
        let next = PetAnimationFrame(row: 9, column: 1)
        #expect(point(1, 0, 40) == up)
        #expect(point(2, 8.5, 40) == up) // 약 12°
        #expect(point(3, 10, 40) == next) // 약 14°
        #expect(point(4, 0, 0) == next)
        _ = point(5, 1000, 1000)
        #expect(point(6, 0, 0).row == 0)
    }

    // 규칙: 따라보기는 들어온 뒤 10초 동안 이어지고(몸통을 벗어나도), 10초가 되면 끝난다. 거리 반경은 없다.
    @Test func lookingLastsTenSeconds() {
        var engine = PetPoseEngine(now: 0)
        _ = engine.update(input(0))
        let inside = CGPoint(x: body.midX, y: body.midY)
        _ = engine.update(input(1) { $0.pointer = inside })              // 진입 t=1 → 11초까지
        let near = CGPoint(x: 900, y: 700)                               // 몸통 밖, 같은 화면
        #expect(engine.update(input(10.99) { $0.pointer = near }).looking)
        #expect(!engine.update(input(11.0) { $0.pointer = near }).looking)
        #expect(PetPointerInteraction.trackingDuration == 10)
    }

    // 규칙: 포인터가 화면 밖이면 따라보기를 지운다.
    @Test func pointerOutsideDisplayResets() {
        var engine = PetPoseEngine(now: 0)
        let inside = CGPoint(x: body.midX, y: body.midY)
        _ = engine.update(input(1) { $0.pointer = inside })
        #expect(!engine.update(input(2) { $0.pointer = CGPoint(x: 5000, y: 5000) }).looking)
    }

    // 규칙: 180초 동안 쉬기만 하면 졸기(행 11). 179.99초는 아직 아니고 180초부터다.
    @Test func dozesAfterOneHundredEightySeconds() {
        var engine = PetPoseEngine(now: 0)
        _ = engine.update(input(0))
        let before = engine.update(input(179.99))
        #expect(before.frame.row == 0 && before.activityPose == .idle)
        let after = engine.update(input(180))
        #expect(after.frame.row == 11 && after.activityPose == .doze)
        #expect(PetDoze.delay == 180 && PetActivity.idleDelay == 180)
    }

    // 규칙: 졸다가 무슨 일이든 생기면(허락 대기) 바로 깬다. 터미널이 열려 있으면 졸지 않는다.
    @Test func dozeStopsOnEventAndWhileTerminalOpen() {
        var engine = PetPoseEngine(now: 0)
        _ = engine.update(input(0))
        #expect(engine.update(input(200)).frame.row == 11)
        #expect(engine.update(input(201) { $0.asked = true }).frame.row == 6)
        #expect(engine.update(input(202)).frame.row == 0)                       // 깨어난 뒤 다시 쉬기
        var open = PetPoseEngine(now: 0)
        _ = open.update(input(0) { $0.terminalOpen = true })
        #expect(open.update(input(500) { $0.terminalOpen = true }).frame.row == 0)
    }

    // 규칙: 동작 줄이기에서는 점프하지 않고 모든 자세가 첫 열에 멈춘다.
    @Test func reducedMotionFreezes() {
        var engine = PetPoseEngine(now: 0)
        let inside = CGPoint(x: body.midX, y: body.midY)
        let out = engine.update(input(1) { $0.pointer = inside; $0.reducedMotion = true; $0.typing = true })
        #expect(out.jumpElapsed == nil && out.frame == PetAnimationFrame(row: 8, column: 0))
        #expect(engine.update(input(7) { $0.reducedMotion = true; $0.typing = true }).frame.column == 0)
    }

    // 규칙: 답이 도착해 점프를 요청하면 한 번(0.84초) 점프하고 끝난다.
    @Test func replyJumpPlaysOnce() {
        var engine = PetPoseEngine(now: 0)
        #expect(engine.update(input(1) { $0.replyJump = true }).frame.row == 4)
        #expect(engine.update(input(1.5)).jumpElapsed == 0.5)
        #expect(engine.update(input(2)).jumpElapsed == nil)
        #expect(PetChatPlayback.jumpDuration == 0.84)
    }

    // 규칙: 쉬는 중(일시정지)에는 모든 신호를 무시하고 쉬기 첫 열에 멈춘다.
    @Test func pausedIgnoresEverything() {
        var engine = PetPoseEngine(now: 0)
        let out = engine.update(input(1) { $0.paused = true; $0.asked = true; $0.failed = true })
        #expect(out.frame == PetAnimationFrame(row: 0, column: 0) && out.activityPose == .idle)
    }

    // 규칙: PetActivity의 자세 우선순위(일시정지 > 오류 > 허락 대기 > 손 흔들기 > 답 대기 > 졸기 > 쉬기)가 원본과 같다.
    @Test func activityPoseOrder() {
        var activity = PetActivity(now: 0)
        activity.sent(now: 100)
        #expect(activity.pose(now: 100.1, asked: true, typing: true, failed: true, paused: true) == .idle)
        #expect(activity.pose(now: 100.1, asked: true, typing: true, failed: true, paused: false) == .failure)
        #expect(activity.pose(now: 100.1, asked: true, typing: true, failed: false, paused: false) == .phone)
        #expect(activity.pose(now: 100.1, asked: false, typing: true, failed: false, paused: false) == .wave)
        #expect(activity.pose(now: 100.8, asked: false, typing: true, failed: false, paused: false) == .laptop)
        #expect(activity.pose(now: 100.8, asked: false, typing: false, failed: false, paused: false) == .idle)
        #expect(activity.pose(now: 280, asked: false, typing: false, failed: false, paused: false) == .doze)
        #expect(activity.pose(now: 279.99, asked: false, typing: false, failed: false, paused: false) == .idle)
    }
}
