// 활주로 장면 계산의 진입점. 흐름(Flow)과 소동(Incident)을 한 걸음씩 돌려 그릴 장면 값(`RunwayScene`)을 만든다.
// 좌표는 활주로 칸의 점 단위(왼쪽 위 원점, y는 아래로, 높이 128, 땅 110)이고 시안(runway-mock.html)과 같다.
import CoreGraphics
import Foundation

/// 활주로 장면을 한 걸음씩 계산한다(순수 계산, 화면·시계에 의존하지 않는다).
struct RunwayEngine {
    private(set) var scene: RunwayScene
    var flow = RunwayFlow()
    var incident = RunwayIncident()
    var rng: SeededRandom
    private(set) var width: Double
    /// 장면 시각(초).
    private(set) var time = 0.0
    /// 마지막 걸음이 동작 줄이기였다. 그동안 받은 명령은 움직임 없이 곧바로 반영한다.
    private(set) var frozen = false

    /// 처음 장면이 비어 보이지 않도록 미리 돌려 두는 시간(시안의 첫 프레임과 같다).
    static let warmUp = 14.0
    static let warmUpStep = 1.0 / 30

    /// `seed`는 첫 기체·버스·승객·소동 난수의 씨앗, `width`는 활주로 칸 너비.
    init(seed: UInt32, width: CGFloat) {
        self.init(seed: seed, width: width, warmUp: Self.warmUp)
    }

    /// `warmUp`초만큼 평소 장면을 미리 돌린다(시험은 0을 줄 수 있다).
    init(seed: UInt32, width: CGFloat, warmUp: Double) {
        rng = SeededRandom(seed: seed)
        self.width = Double(width)
        scene = RunwayScene(width: width, time: 0)
        flow.craft = rng.pick(RunwayCraft.allCases)                            // 첫 기체는 다섯 가운데 무작위
        var left = warmUp
        while left > 1e-9 {
            let dt = min(Self.warmUpStep, left)
            advance(dt)
            left -= dt
        }
        rebuild()
    }

    /// 지금 맡은 주제(평소이거나 취소되어 돌아가는 중이면 `nil`).
    var topicID: String? {
        flow.phase == .idle || flow.phase == .cancel ? nil : flow.topic?.id
    }

    /// 명령을 반영한다. `start`·`startAndFinish`는 평소일 때만, `finish`·`cancel`은 맡은 주제일 때만 받는다.
    mutating func apply(_ command: RunwayCommand) {
        switch command {
        case let .start(id, title, code):
            _ = flow.start(RunwayTopic(id: id, title: title, flightCode: code), rng: &rng, incident: &incident)
        case let .finish(id):
            guard id == flow.topic?.id, flow.phase != .idle, flow.phase != .cancel else { break }
            flow.finish(incident: incident)
        case let .startAndFinish(id, title, code):
            flow.startAndFinish(RunwayTopic(id: id, title: title, flightCode: code), rng: &rng, incident: &incident)
        case let .cancel(id):
            guard id == flow.topic?.id else { break }
            flow.cancel(incident: &incident)
        }
        if frozen { settleWithoutMotion() }
        rebuild()
    }

    /// 장면을 곧바로 평소 상태로 둔다(움직임 없이, 이륙을 만들지 않는다). 맡은 주제와 이미 받은 끝 신호·소동은 버린다.
    /// 이륙 중이었으면 떠난 기체 대신 새 기체가 서 있다.
    mutating func rest() {
        if flow.phase == .takeoff { flow.swapCraft(&rng) }
        restWithoutMotion()
        rebuild()
    }

    /// 칸 너비가 바뀌었다. 왼쪽 기준 요소는 그대로이고 이륙 활주·화성·편명 빛만 새 너비를 따른다.
    mutating func resize(width: CGFloat) {
        self.width = Double(width)
        rebuild()
    }

    /// `dt`초만큼 진행한다. `reduceMotion`이면 움직임 없이 한 장면으로 둔다:
    /// 시각이 흐르지 않고, 일이 진행 중이면 깃발과 편명 빛만 다 켠 채 멈추며, 끝나면 움직임 없이 다음 기체가 선다.
    mutating func step(dt: Double, reduceMotion: Bool) {
        frozen = reduceMotion
        if reduceMotion {
            settleWithoutMotion()
        } else if dt > 0 {
            advance(dt)
        }
        rebuild()
    }

    // MARK: 안쪽

    private mutating func advance(_ dt: Double) {
        time += dt
        flow.step(dt: dt, width: width, rng: &rng, incident: &incident)
    }

    /// 동작 줄이기: 움직임이 필요한 단계를 곧바로 끝 상태로 옮긴다.
    private mutating func settleWithoutMotion() {
        switch flow.phase {
        case .idle:
            break
        case .closing, .ready:
            if flow.wantGo {
                nextCraftWithoutMotion()
            } else {
                flow.flag = 1; flow.glow = 1
            }
        case .takeoff:
            nextCraftWithoutMotion()
        case .arrive, .cancel:
            restWithoutMotion()
        }
    }

    private mutating func nextCraftWithoutMotion() {
        if flow.phase != .takeoff { flow.takeoffs += 1 }
        flow.swapCraft(&rng)
        restWithoutMotion()
    }

    private mutating func restWithoutMotion() {
        flow.becomeIdle()
        flow.stairs = 0; flow.crew = 0; flow.door = 1; flow.glow = 0
        incident.heist = nil; incident.copsLeave = false
    }

    private mutating func rebuild() {
        var s = RunwayScene(width: CGFloat(width), time: time)
        s.phase = flow.phase
        flow.fillCraft(&s, time: time)
        flow.fillCrew(&s, time: time)
        incident.fill(&s, phase: flow.phase, phaseTime: flow.tm, craft: flow.craft, time: time)
        flow.fillPeople(&s, time: time)
        s.heistHoldsTakeoff = !frozen
            && ((flow.phase == .closing && flow.heistRoll) || (flow.phase == .ready && incident.heist != nil && !incident.heistReady))
        scene = s
    }
}

extension RunwayEngine {
    /// 멀리 간 모습(`RunwayPlane.far`)의 자리·크기·불투명도(시안 `planeSvg`의 far 분기). 우주선은 90도 눕혀
    /// `translate(-48, 50)`, 그 밖은 -8도 기울여 `translate(-70, 42)`한 뒤 이 크기로 그린다.
    static func farPose(_ far: Double, width: CGFloat) -> (center: CGPoint, scale: Double, opacity: Double) {
        let mars = RunwayTuning.mars(width: Double(width)), px = RunwayTuning.planeX, e = RunwayTuning.ease(far)
        let x = px + 70 + (mars.x - 16 - px - 70) * e
        let y = 46 + (mars.y + 2 - 46) * e - sin(far * .pi) * 9
        return (CGPoint(x: x, y: y), 0.4 - 0.33 * e, min(1, far * 6, (1 - far) * 5 + 0.15))
    }

    /// 화성의 가운데와 반지름.
    static func mars(width: CGFloat) -> (center: CGPoint, radius: CGFloat) {
        let m = RunwayTuning.mars(width: Double(width))
        return (CGPoint(x: m.x, y: m.y), CGFloat(m.r))
    }

    /// 편명 빛 글자의 가운데.
    static func flightGlowCenter(width: CGFloat) -> CGPoint { RunwayTuning.flightGlowCenter(width: Double(width)) }

    /// 무빙워크가 끝나는 가로 자리(버스 길의 시작).
    static var walkEndX: CGFloat { CGFloat(RunwayTuning.walkEndX) }

    /// 기내로 들어가는 사람을 자르는 문 자리.
    static var doorClip: CGRect { RunwayTuning.doorClip }
}
