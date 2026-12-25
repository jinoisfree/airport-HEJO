// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetView.swift의 animate()·updateActivityPresentation()).
// 변경: 화면에 그리던 판단 부분만 AppKit 없는 값 타입으로 뽑아 시계·입력을 주입해 시험할 수 있게 했다.
// 우선순위(일시정지 > 오류 > 허락 대기 > 손 흔들기 > 답 대기 > 졸기 > 쉬기)와 시간 값은 원본과 같다.
import Foundation
import CoreGraphics

/// 한 번 갱신에 필요한 입력. 화면 좌표는 AppKit 전역 좌표(아래가 0).
struct PetPoseInput {
    var now: TimeInterval
    /// HejoCore 상태에서 온 신호(`PetSignals`).
    var asked = false
    var typing = false
    var failed = false
    var paused = false
    var taskState: PetWorkState = .idle
    /// 마우스 위치, 펫의 보이는 몸통, 펫이 있는 화면.
    var pointer: CGPoint = .zero
    var sprite: CGRect = .zero
    var display: CGRect = .zero
    var dragging = false
    var dragAnimation: PetAnimation = .right
    var previewRow: Int?
    var previewLook = false
    var reducedMotion = false
    /// 답이 도착해 점프를 한 번 하라는 요청.
    var replyJump = false
    /// 사용자가 창을 보고 있으면 졸지 않는다(원본의 대화창 펼침과 같은 처리). 가려졌거나 최소화된 창은 거짓이다.
    var terminalOpen = false
}

struct PetPoseOutput: Equatable {
    var frame: PetAnimationFrame
    var activityPose: PetActivity.Pose
    var jumpElapsed: TimeInterval?
    var looking: Bool
    var animation: PetAnimation
}

/// 신호와 시계로 자세 한 컷을 정한다.
struct PetPoseEngine {
    private(set) var activity: PetActivity
    private var doze = PetDoze()
    private var pointer = PetPointerInteraction()
    private var previousLook: PetAnimationFrame?
    private var playback = PetChatPlayback()
    private var currentAnimation = PetAnimation.idle
    private var animationStarted: TimeInterval

    init(now: TimeInterval) {
        activity = PetActivity(now: now)
        animationStarted = now
    }

    mutating func noteActivity(now: TimeInterval) { activity.touch(now: now) }
    /// 메시지를 보낸 직후(손 흔들기 시작).
    mutating func noteSend(now: TimeInterval) { activity.sent(now: now) }
    /// 미리보기 행이 바뀌면 그 행의 시작 시각을 다시 잡는다.
    mutating func restartAnimation(now: TimeInterval) { animationStarted = now }

    mutating func update(_ input: PetPoseInput) -> PetPoseOutput {
        let now = input.now
        var activityPose = activity.pose(now: now, asked: input.asked, typing: input.typing, failed: input.failed, paused: input.paused)
        let lastLook = previousLook
        previousLook = nil
        if input.paused {
            let still = PetAnimationTimeline.frame(for: .idle, elapsed: now, reducedMotion: true)
            return PetPoseOutput(frame: still, activityPose: .idle, jumpElapsed: nil, looking: false, animation: .idle)
        }
        // 원본은 활동 자세의 졸기를 쓰지 않고 아래 PetDoze로 졸기를 정한다.
        if activityPose == .doze { activityPose = .idle }
        let phase = pointer.update(pointer: input.pointer, sprite: input.sprite, display: input.display.isEmpty ? input.sprite : input.display,
                                   now: now, enabled: !input.dragging && input.previewRow == nil && !input.previewLook,
                                   reducedMotion: input.reducedMotion)
        let pointerElapsed: TimeInterval?
        if case .jumping(let elapsed) = phase { pointerElapsed = elapsed } else { pointerElapsed = nil }
        let jump = playback.update(now: now, reply: input.replyJump, pointerElapsed: pointerElapsed,
                                   enabled: !input.asked && !input.dragging && input.previewRow == nil && !input.previewLook && !input.reducedMotion)
        let state: PetWorkState = input.asked ? .waiting : input.typing ? .running : input.taskState
        var animation = PetChatPlayback.animation(
            state: state, typing: input.typing && !input.previewLook, jumping: jump != nil,
            drag: input.dragging ? input.dragAnimation : nil, preview: input.previewRow.flatMap(PetAnimation.init(rawValue:)))
        // 보낸 직후 손 흔들기: 허락 대기·오류·끌기·미리보기 다음, 점프·답 대기보다 앞.
        let waving = activity.waveElapsed(now: now)
        if waving != nil, input.previewRow == nil, !input.dragging, animation != .waiting, animation != .failed { animation = .waving }
        if animation != currentAnimation { currentAnimation = animation; animationStarted = now }
        var elapsed = jump ?? (now - animationStarted)
        var loop = input.dragging || input.previewRow != nil || animation == .replyWaiting
        if animation == .waving, let waving { elapsed = waving; loop = true }
        var frame = PetAnimationTimeline.frame(for: animation, elapsed: elapsed, reducedMotion: input.reducedMotion, loop: loop)
        var looking = false
        if input.previewRow == PetAnimationTimeline.dozeRow {
            frame = PetAnimationTimeline.dozeFrame(elapsed: now - animationStarted, reducedMotion: input.reducedMotion)
        } else if let row = input.previewRow, row >= 9 {
            frame = PetAnimationFrame(row: row, column: Int((now - animationStarted) / 0.25) % 8)
        } else if input.previewRow == nil, !input.dragging, !input.asked, !input.failed, jump == nil,
                  (!input.typing || input.previewLook), animation.allowsLook {
            let center = CGPoint(x: input.sprite.midX, y: input.sprite.midY)
            var isLooking = input.previewLook
            if case .looking = phase { isLooking = true }
            if isLooking {
                previousLook = PetAnimationTimeline.lookFrame(from: center, toward: input.pointer, previous: lastLook)
                frame = previousLook ?? frame
                looking = true
            }
        }
        let quiet = animation == .idle && input.previewRow == nil && !input.previewLook && !looking && phase == .inactive && !input.terminalOpen
        if let dozing = doze.update(now: now, quiet: quiet) {
            frame = PetAnimationTimeline.dozeFrame(elapsed: dozing, reducedMotion: input.reducedMotion)
            activityPose = .doze
        }
        return PetPoseOutput(frame: frame, activityPose: activityPose, jumpElapsed: jump, looking: looking, animation: animation)
    }
}
