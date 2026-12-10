// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetAnimation.swift).
// 변경: WorkState를 PetWorkState로 바꿨다. 대화창이 펼쳐진 동안만 쓰던 ChatPetBehavior는 가져오지 않았다(터미널은 별도 창).
// 프레임 길이 표·졸기·따라보기 값은 원본과 같다.
import Foundation
import CoreGraphics

enum PetAnimation: Int, CaseIterable {
    case idle = 0, right, left, waving, jumping, failed, waiting, running, replyWaiting

    init(state: PetWorkState) { self = PetAnimation(rawValue: state.row) ?? .idle }
    var name: String {
        ["쉬는 중", "오른쪽 이동", "왼쪽 이동", "손 흔들기", "점프", "오류", "승인 대기 · 폰 흔들기", "작업 중", "응답 대기 · 컴퓨터"][rawValue]
    }
    var allowsLook: Bool { self == .idle || self == .running || self == .waving }
    var repeatsWhileActive: Bool { self == .waiting || self == .replyWaiting }
}

struct PetAnimationFrame: Equatable {
    let row: Int
    let column: Int
}

/// 짧은 동작은 세 번 돌고 쉬기로 돌아간다. 허락 대기와 답 대기는 계속 움직인다.
enum PetAnimationTimeline {
    private static let idleDurations: [Double] = [0.280, 0.110, 0.110, 0.140, 0.140, 0.320]

    private static let durationsByAnimation: [[Double]] = PetAnimation.allCases.map { animation in
        switch animation {
        case .idle: return idleDurations.map { $0 * 6 }
        case .right, .left: return Array(repeating: 0.120, count: 7) + [0.220]
        case .running: return Array(repeating: 0.120, count: 5) + [0.220]
        case .waving: return Array(repeating: 0.140, count: 3) + [0.280]
        case .jumping: return Array(repeating: 0.140, count: 4) + [0.280]
        case .failed: return Array(repeating: 0.140, count: 7) + [0.240]
        case .waiting: return Array(repeating: 0.120, count: 8)
        case .replyWaiting: return Array(repeating: 0.150, count: 5) + [0.280]
        }
    }

    static func frame(for animation: PetAnimation, elapsed: TimeInterval,
                      reducedMotion: Bool = false, loop: Bool = false) -> PetAnimationFrame {
        if reducedMotion { return PetAnimationFrame(row: animation.rawValue, column: 0) }
        let durations = durationsByAnimation[animation.rawValue]
        let cycle = durations.reduce(0, +)
        let time = max(0, elapsed.isFinite ? elapsed : 0)
        if animation != .idle && !animation.repeatsWhileActive && !loop && time >= cycle * 3 {
            return frame(for: .idle, elapsed: time - cycle * 3)
        }
        var remaining = time.truncatingRemainder(dividingBy: cycle)
        for (column, duration) in durations.enumerated() {
            if remaining < duration { return PetAnimationFrame(row: animation.rawValue, column: column) }
            remaining -= duration
        }
        return PetAnimationFrame(row: animation.rawValue, column: durations.count - 1)
    }

    /// AppKit 화면 좌표는 아래서 위로 커진다. 0번이 위쪽이고 시계 방향으로 22.5°씩 돈다.
    static func lookFrame(from origin: CGPoint, toward target: CGPoint, previous: PetAnimationFrame? = nil) -> PetAnimationFrame? {
        let dx = target.x - origin.x, dy = target.y - origin.y
        guard dx.isFinite, dy.isFinite else { return nil }
        let previousLook = previous.flatMap { (9...10).contains($0.row) && (0..<8).contains($0.column) ? $0 : nil }
        guard hypot(dx, dy) > 1 else { return previousLook }
        let angle = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        if let previousLook {
            let center = Double((previousLook.row - 9) * 8 + previousLook.column) * 22.5
            let distance = (angle - center + 540).truncatingRemainder(dividingBy: 360) - 180
            // 경계에서 자세가 떨리지 않게 작은 각도 여유를 둔다.
            if abs(distance) <= 13.25 { return previousLook }
        }
        let direction = Int((angle / 22.5).rounded()) % 16
        return PetAnimationFrame(row: 9 + direction / 8, column: direction % 8)
    }

    static func dragAnimation(horizontalDelta: CGFloat, previous: PetAnimation = .right) -> PetAnimation {
        abs(horizontalDelta) < 0.5 ? previous : horizontalDelta < 0 ? .left : .right
    }

    /// 졸기는 쉬기 자세에서 머리만 바뀐다: 눈 뜸, 한쪽 감음, 둘 다 감고 고개를 세 번 끄덕이며 z가 하나씩 늘고, 깨어나며 끝난다.
    static let dozeRow = 11
    /// 단계마다 (어느 그림, 몇 초, z 개수).
    static let dozeSteps: [(image: Int, seconds: Double, zs: Int)] =
        [(0, 0.900, 0), (1, 0.450, 0)] + (1...3).flatMap { [(2, 0.600, $0), (3, 0.200, $0), (4, 0.440, $0), (3, 0.200, $0)] } + [(1, 0.150, 0)]
    static let dozeCycle = dozeSteps.reduce(0) { $0 + $1.seconds }
    /// 동작 줄이기에서는 고개를 든 채 z 세 개로 그냥 잔다.
    static let dozeStill = dozeSteps.lastIndex { $0.image == 2 } ?? 0
    static func dozeFrame(elapsed: TimeInterval, reducedMotion: Bool = false) -> PetAnimationFrame {
        if reducedMotion { return PetAnimationFrame(row: dozeRow, column: dozeStill) }
        var remaining = max(0, elapsed.isFinite ? elapsed : 0).truncatingRemainder(dividingBy: dozeCycle)
        for (column, step) in dozeSteps.enumerated() {
            if remaining < step.seconds { return PetAnimationFrame(row: dozeRow, column: column) }
            remaining -= step.seconds
        }
        return PetAnimationFrame(row: dozeRow, column: dozeSteps.count - 1)
    }
    /// 졸기 그림 위의 z들(스프라이트 칸 왼쪽 위 기준 정사각형).
    static func dozeZs(column: Int) -> [CGRect] {
        guard dozeSteps.indices.contains(column) else { return [] }
        let start = CGPoint(x: 132, y: 56)
        return (0..<dozeSteps[column].zs).map { index in
            let size: CGFloat = [6, 8, 10.5][index]
            return CGRect(x: start.x + [0, 9.5, 21.5][index], y: start.y - [0, 12.5, 27.5][index], width: size, height: size)
        }
    }
}

/// 한동안 아무 일도 없으면 졸고, 무슨 일이든 생기면 깬다.
struct PetDoze {
    static let delay: TimeInterval = 180
    private var quietSince: TimeInterval?
    /// `quiet`는 쉬기 자세이면서 따라볼 것도 반응할 것도 없다는 뜻. 졸기 시작 뒤 흐른 시간을 돌려준다.
    mutating func update(now: TimeInterval, quiet: Bool, after delay: TimeInterval = PetDoze.delay) -> TimeInterval? {
        guard quiet else { quietSince = nil; return nil }
        let since = quietSince ?? now
        quietSince = since
        return now - since >= delay ? now - since - delay : nil
    }
}

/// 답이 도착했을 때와 포인터가 들어왔을 때가 같은 점프 하나를 쓴다. 이미 도는 점프는 다시 시작하지 않는다.
struct PetChatPlayback {
    static let jumpDuration: TimeInterval = 0.84
    private var started: TimeInterval?
    private var previousPointerElapsed: TimeInterval?
    mutating func update(now: TimeInterval, reply: Bool, pointerElapsed: TimeInterval?, enabled: Bool) -> TimeInterval? {
        let pointerStarted = pointerElapsed != nil && (previousPointerElapsed == nil || pointerElapsed! < previousPointerElapsed!)
        previousPointerElapsed = pointerElapsed
        guard enabled else { started = nil; return nil }
        if let start = started, now - start >= Self.jumpDuration { started = nil }
        if started == nil && (reply || pointerStarted) { started = now - (pointerStarted && !reply ? pointerElapsed! : 0) }
        guard let start = started, now - start < Self.jumpDuration else { return nil }
        return max(0, now - start)
    }
    static func animation(state: PetWorkState, typing: Bool, jumping: Bool, drag: PetAnimation?, preview: PetAnimation?) -> PetAnimation {
        if let preview { return preview }
        if let drag { return drag }
        if state == .waiting || state == .failed { return PetAnimation(state: state) }
        if jumping { return .jumping }
        return typing ? .replyWaiting : PetAnimation(state: state)
    }
}
