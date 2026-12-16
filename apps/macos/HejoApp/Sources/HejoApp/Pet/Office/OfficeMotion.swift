// 관제실 칸(첫 화면 GATES 맨 위)의 펫 동작 결정·컷 타임라인·시선 계산. AppKit 없는 순수 값이라 화면 없이 시험한다.
// 작업 head-control-room. 결정 원본: docs/changes/head-control-room/brainstorm.md(5·6번), 시안 hejo-chat-office-v6-1.html.
import CoreGraphics
import Foundation

/// 관제실 그림의 동작 다섯 가지. 그림 이름은 `<rawValue>-NN`(NN은 01부터).
enum OfficeMotion: String, CaseIterable, Sendable {
    /// 쉬기(둘러보기). 포인터가 칸 근처(사방 24pt)에서 움직일 때만 방향 컷으로 포인터를 본다.
    case look
    /// 작업 중(직원이 BOARDING).
    case work
    /// 답 기다리기(안경 쓰고 화면 보기).
    case glasses
    /// 허락·질문 대기(전화 받기).
    case phone
    /// 졸기(쉬기 상태로 180초 조용하면).
    case sleep

    /// 컷별 표시 시간(밀리초). 원본 `timing-ms.json`.
    var durationsMilliseconds: [Int] {
        switch self {
        case .work: [120, 120, 120, 120, 120, 220]
        case .glasses: [150, 150, 150, 150, 150, 280]
        case .phone: [1680, 660, 660, 840, 840, 1920]
        case .sleep: [900, 450, 600, 200, 440, 200, 600, 200, 440, 200, 600, 200, 440, 200, 150]
        case .look: [620, 140, 140, 170, 580, 160, 160, 180, 730, 170, 160, 160, 580, 150, 150, 180]
        }
    }

    var frameCount: Int { durationsMilliseconds.count }

    /// 한 바퀴 길이(밀리초).
    var cycleMilliseconds: Int { durationsMilliseconds.reduce(0, +) }

    /// 칸 왼쪽 위 글자판 옆에 쓰는 상태 글.
    var statusText: String {
        switch self {
        case .look: "쉬는 중"
        case .work: "작업 중"
        case .glasses: "답 기다리는 중"
        case .phone: "허락 대기"
        case .sleep: "조는 중"
        }
    }

    /// 번들 그림 이름(확장자 없음). `index`는 0부터이며 컷 수로 나눈 나머지를 쓴다.
    func resourceName(frame index: Int) -> String {
        let count = frameCount
        let wrapped = ((index % count) + count) % count
        return rawValue + "-" + String(format: "%02d", wrapped + 1)
    }

    /// 동작이 시작된 뒤 흐른 시간 → 컷 번호(0부터). 마지막 컷 뒤에는 처음으로 돌아간다.
    func frame(at elapsed: TimeInterval) -> Int {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        // 가장 가까운 밀리초로 센다(0.12초가 119.999…ms로 읽혀 컷 경계가 어긋나지 않게).
        var remaining = Int((elapsed * 1000).rounded()) % cycleMilliseconds
        for (index, duration) in durationsMilliseconds.enumerated() {
            if remaining < duration { return index }
            remaining -= duration
        }
        return frameCount - 1
    }

    /// 신호로 정하는 기본 동작(졸기 전). 바탕화면 펫과 같은 신호·우선순위: 허락 대기 → 답 대기 → 작업 중 → 쉬기.
    /// 오류(`failed`)는 관제실 그림이 아직 없어 무시한다(그림을 받은 뒤 추가, brainstorm 6번).
    static func base(asked: Bool, awaitingReply: Bool, working: Bool) -> OfficeMotion {
        if asked { return .phone }
        if awaitingReply { return .glasses }
        if working { return .work }
        return .look
    }

    static func base(for signals: PetSignals) -> OfficeMotion {
        base(asked: signals.asked, awaitingReply: signals.awaitingReply, working: signals.working)
    }
}

/// 지금 그릴 한 컷.
struct OfficeFrame: Equatable, Sendable {
    var motion: OfficeMotion
    /// 0부터인 컷 번호.
    var index: Int
    /// 포인터를 따라보는 방향 컷이면 참(look 그림의 방향 컷).
    var gazing = false

    var resourceName: String { motion.resourceName(frame: index) }
}

/// 관제실 그림의 배치와 시선 기준점. 그림은 칸 폭에 맞춰 늘리고 아래쪽에 붙여 위쪽(하늘)만 잘린다.
enum OfficeLayout {
    /// 원본 그림 크기(1482×1062). 자원 그림(432×309)도 같은 비율로 줄인 것이다.
    static let sourceSize = CGSize(width: 1482, height: 1062)
    static var aspectRatio: CGFloat { sourceSize.width / sourceSize.height }
    /// 시선 기준점(그림 폭 30%, 그림 높이 62% — 위에서부터). 시안 HTML과 같다.
    static let gazeAnchorUnit = CGPoint(x: 0.30, y: 0.62)
    /// 기준점에서 이 거리 안의 포인터는 무시한다.
    static let gazeDeadZone: CGFloat = 6
    /// 방향 컷 수(0이 위쪽, 시계 방향으로 22.5도씩).
    static let gazeDirections = 16
    /// 따라보기 범위의 여백. 칸보다 사방 이만큼 넓은 범위 안의 포인터만 따라본다.
    static let gazeMargin: CGFloat = 24

    /// 따라보기 범위(칸을 사방 `gazeMargin`만큼 넓힌 사각형). 칸이 216×138이면 264×186이다.
    static func gazeRegion(inBox box: CGRect) -> CGRect {
        box.insetBy(dx: -gazeMargin, dy: -gazeMargin)
    }

    /// 포인터가 따라보기 범위 안인지. 경계선 위도 범위 안으로 친다.
    static func isInGazeRegion(pointer: CGPoint, box: CGRect) -> Bool {
        let region = gazeRegion(inBox: box)
        return pointer.x >= region.minX && pointer.x <= region.maxX
            && pointer.y >= region.minY && pointer.y <= region.maxY
    }

    /// 칸 안에서 그림이 놓이는 사각형(y가 위로 커지는 좌표: 화면 좌표·AppKit). 아래쪽이 칸 아래쪽에 붙는다.
    static func imageRect(inBox box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: box.minY, width: box.width, height: box.width / aspectRatio)
    }

    /// 그림 높이(칸 폭에 맞췄을 때). 칸 높이보다 크면 그 차이만큼 위쪽이 잘린다.
    static func imageHeight(forWidth width: CGFloat) -> CGFloat { width / aspectRatio }

    /// 시선 기준점(y가 위로 커지는 좌표). 잘리기 전 원본 그림 기준이다.
    static func gazeAnchor(inBox box: CGRect) -> CGPoint {
        let image = imageRect(inBox: box)
        return CGPoint(x: image.minX + image.width * gazeAnchorUnit.x,
                       y: image.maxY - image.height * gazeAnchorUnit.y)
    }

    /// 방향 컷. `dx`는 오른쪽 +, `dy`는 화면 아래쪽 +(시안 HTML의 좌표). 기준점에서 6pt 안이면 `nil`.
    static func gazeFrame(dx: CGFloat, dy: CGFloat) -> Int? {
        guard dx.isFinite, dy.isFinite, hypot(dx, dy) >= gazeDeadZone else { return nil }
        var degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        degrees = (degrees + 360).truncatingRemainder(dividingBy: 360)
        let step = 360 / Double(gazeDirections)
        return Int((degrees / step).rounded(.toNearestOrAwayFromZero)) % gazeDirections
    }

    /// 화면 좌표(y 위로 +)의 포인터와 칸 사각형으로 방향 컷을 구한다.
    static func gazeFrame(pointer: CGPoint, box: CGRect) -> Int? {
        let anchor = gazeAnchor(inBox: box)
        return gazeFrame(dx: pointer.x - anchor.x, dy: anchor.y - pointer.y)
    }
}

/// 관제실 펫의 재생 상태. 화면이 그릴 때마다 지금 시각·신호·포인터를 넣으면 그릴 컷을 돌려준다.
/// - 기본 동작은 `OfficeMotion.base(for:)`, 동작이 바뀌면 타임라인을 처음부터 시작한다.
/// - 쉬기 상태가 180초(`PetDoze.delay`) 조용하면(포인터 움직임·신호 변화 없음) 졸고, 포인터가 움직이거나 신호가 바뀌면 깬다.
/// - 쉬기에서 포인터가 최근 2.5초 안에 칸 근처 범위 안에서 움직였으면 타임라인 대신 포인터 쪽 방향 컷을 쓴다.
/// - 포인터가 칸 근처 범위(`OfficeLayout.gazeRegion`)를 벗어나면 2.5초를 기다리지 않고 따라보기를 즉시 해제한다.
/// - 동작 줄이기면 각 동작의 첫 컷만 쓴다(방향 컷도 쓰지 않는다).
struct OfficePlayback {
    static let dozeDelay: TimeInterval = PetDoze.delay
    static let gazeHold: TimeInterval = 2.5

    private(set) var motion: OfficeMotion = .look
    private var motionStart: TimeInterval?
    private var quietSince: TimeInterval?
    private var signals: PetSignals?
    private var pointer: CGPoint?
    private var gaze: (frame: Int, at: TimeInterval)?

    init() {}

    /// - Parameters:
    ///   - now: 단조 증가 시각(초).
    ///   - pointer: 화면 좌표(y 위로 +)의 포인터. 모르면 `nil`.
    ///   - box: 이 칸의 화면 좌표 사각형. 모르면 `nil`(움직임은 세지만 방향 컷은 못 정한다).
    mutating func update(now: TimeInterval, signals newSignals: PetSignals, pointer newPointer: CGPoint?,
                         box: CGRect?, reduceMotion: Bool) -> OfficeFrame {
        // 신호 변화·포인터 움직임은 '조용함'을 깬다. 처음 받은 값은 변화로 세지 않는다.
        let signalsChanged = signals != nil && signals != newSignals
        signals = newSignals
        var pointerMoved = false
        if let newPointer {
            pointerMoved = pointer != nil && pointer != newPointer
            pointer = newPointer
            // 칸 근처 범위 밖이면 시선을 바로 해제한다(깨우기 판정은 화면 전체 기준이라 멀리서 움직이면 깨기만 한다).
            // 범위 안이라도 기준점 6pt 안의 움직임은 깨우기만 하고 시선은 그대로 둔다(시안과 같다).
            if let box, !OfficeLayout.isInGazeRegion(pointer: newPointer, box: box) {
                gaze = nil
            } else if pointerMoved, let box, let frame = OfficeLayout.gazeFrame(pointer: newPointer, box: box) {
                gaze = (frame, now)
            }
        }

        let base = OfficeMotion.base(for: newSignals)
        if base != .look || signalsChanged || pointerMoved || quietSince == nil { quietSince = now }
        var next = base
        if base == .look, let quietSince, now - quietSince >= Self.dozeDelay { next = .sleep }
        if next != motion || motionStart == nil {
            motion = next
            motionStart = next == .sleep ? (quietSince ?? now) + Self.dozeDelay : now
        }
        if next != .look { gaze = nil }

        if reduceMotion { return OfficeFrame(motion: motion, index: 0) }
        if motion == .look, let gaze, now - gaze.at < Self.gazeHold {
            return OfficeFrame(motion: .look, index: gaze.frame, gazing: true)
        }
        return OfficeFrame(motion: motion, index: motion.frame(at: now - (motionStart ?? now)))
    }
}
