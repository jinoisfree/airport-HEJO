// 활주로 장면 계산 시험의 도움: 씨앗을 고정한 엔진을 만들고 정해진 시간만큼 돌린다.
import CoreGraphics
@testable import HejoApp

enum RunwayTestDriver {
    static let dt = 1.0 / 30

    /// 미리 돌리지 않은 엔진. `craft`로 시작 기체를 정한다.
    static func engine(seed: UInt32 = 7, width: CGFloat = 860, craft: RunwayCraft = .jet, warmUp: Double = 0,
                       heist: Bool? = nil, robbers: Int? = nil) -> RunwayEngine {
        var e = RunwayEngine(seed: seed, width: width, warmUp: warmUp)
        e.flow.craft = craft
        e.incident.forceHeist = heist
        e.incident.forceRobbers = robbers
        e.step(dt: 0, reduceMotion: false)
        return e
    }

    static func start(_ e: inout RunwayEngine, id: String = "top_a") {
        e.apply(.start(topicID: id, title: "결제 오류 수정", flightCode: "HJ001"))
    }

    /// `seconds`초 동안 돌리며 걸음마다 `each`를 부른다.
    static func run(_ e: inout RunwayEngine, _ seconds: Double, each: (RunwayEngine) -> Void = { _ in }) {
        var left = seconds
        while left > 1e-9 {
            e.step(dt: dt, reduceMotion: false)
            each(e)
            left -= dt
        }
    }

    /// 조건이 참이 될 때까지 돌린다(최대 `limit`초). 참이 되면 `true`.
    @discardableResult
    static func run(_ e: inout RunwayEngine, until done: (RunwayEngine) -> Bool, limit: Double = 60,
                    each: (RunwayEngine) -> Void = { _ in }) -> Bool {
        var left = limit
        while left > 1e-9 {
            e.step(dt: dt, reduceMotion: false)
            each(e)
            if done(e) { return true }
            left -= dt
        }
        return false
    }

    static func isSwat(_ look: PersonLook) -> Bool {
        if case .swat = look.role { return true }
        return false
    }

    static func isMechanic(_ look: PersonLook) -> Bool { look.role == .staff(.mechanic) }
}
