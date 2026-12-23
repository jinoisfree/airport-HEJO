import Foundation
import HejoCore
import SwiftUI

/// 프로젝트 칸의 직원 사진 규칙: 순서, 겹쳐 그리는 장수, 사진에 붙는 고리.
enum GateCrew {
    /// 겹쳐 그리는 사진 수. 나머지는 `+N`으로 센다.
    static let shownCount = 3

    /// 컴퓨터의 언어와 상관없이 가나다순으로 세운다.
    private static let korean = Locale(identifier: "ko_KR")

    /// 가장 많이 답한 한 명이 맨 앞, 나머지는 가나다순. 아무도 답하지 않았으면 모두 가나다순이다.
    static func ordered(_ members: [Member]) -> [Member] {
        var crew = members.sorted { left, right in
            switch left.displayNameOrProfile.compare(right.displayNameOrProfile, locale: korean) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return left.profile < right.profile
            }
        }
        let most = crew.map(\.replyCount).max() ?? 0
        if most > 0, let top = crew.firstIndex(where: { $0.replyCount == most }) {
            crew.insert(crew.remove(at: top), at: 0)
        }
        return crew
    }

    /// 이 직원 사진에 붙는 고리. 쉬는 프로젝트는 직원에게 옛 오류가 남아 있어도 고리가 없고, 새 답이 왔으면 답한 직원에게만 붙는다.
    static func mark(for member: Member, gate: GatePresentation, unreadAuthors: Set<String>) -> GateMark? {
        if gate.isArrived { return unreadAuthors.contains(member.profile) ? .arrived : nil }
        return GateMark(gate.status) == nil ? nil : GateMark(member.status)
    }

    /// `+N`의 색. 숨은 직원이 여럿이면 가장 급한 것을 쓴다.
    static func hiddenMark(_ hidden: some Sequence<Member>, gate: GatePresentation, unreadAuthors: Set<String>) -> GateMark? {
        hidden.compactMap { mark(for: $0, gate: gate, unreadAuthors: unreadAuthors) }.min { $0.rawValue < $1.rawValue }
    }
}

/// 고리·테두리·`+N`의 색 의미. 앞에 있을수록 급하다.
enum GateMark: Int, CaseIterable {
    case waiting, error, working, arrived

    init?(_ tone: StatusTone) {
        switch tone {
        case .waiting: self = .waiting
        case .error: self = .error
        case .running: self = .working
        case .idle: return nil
        }
    }

    init?(_ status: MemberStatus) { self.init(StatusTone(status)) }
    init?(_ status: ProjectStatus) { self.init(StatusTone(status)) }

    /// 프로젝트 칸 전체의 상태. 쉬는 칸은 색이 없다.
    init?(_ gate: GatePresentation) {
        if gate.isArrived { self = .arrived } else { self.init(gate.status) }
    }
}

/// 새 답 도착 장면의 시간표. 값은 모두 장면이 시작된 뒤의 초다.
enum GateArrival {
    /// 고리가 한 바퀴 닫히는 시간.
    static let ringClose: TimeInterval = 0.6
    static let hopStart: TimeInterval = 0.55
    static let hopDuration: TimeInterval = 0.6
    static let hopPeak: CGFloat = 1.16
    /// 첫 글자판이 넘어가는 때와 다음 칸까지의 간격.
    static let flipStart: TimeInterval = 0.6
    static let flipStagger: TimeInterval = 0.06
    static let sweepStart: TimeInterval = 0.6
    static let sweepDuration: TimeInterval = 0.9
    /// 물결 하나가 퍼져 사라지는 시간.
    static let rippleDuration: TimeInterval = 1.12
    /// 한 번짜리 움직임(고리, 사진, 글자판, 빛, 첫 물결)이 모두 끝나는 때.
    static let sceneEnd = ringClose + rippleDuration
    /// 옅은 물결이 되풀이되기 시작하는 때와 그 간격.
    static let calmStart: TimeInterval = 3.6
    static let calmPeriod: TimeInterval = 4

    private static let closing = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.4, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1))

    /// 고리가 닫힌 정도(0~1).
    static func closed(at elapsed: TimeInterval) -> Double {
        closing.value(at: progress(elapsed, from: 0, over: ringClose))
    }

    /// 사진이 톡 튀는 배율.
    static func hop(at elapsed: TimeInterval) -> CGFloat {
        let t = progress(elapsed, from: hopStart, over: hopDuration)
        let lift = t < 0.4 ? UnitCurve.easeOut.value(at: t / 0.4) : 1 - UnitCurve.easeInOut.value(at: (t - 0.4) / 0.6)
        return 1 + (hopPeak - 1) * lift
    }

    /// 그 칸의 글자판이 새 글자로 넘어갔는가.
    static func isFlipped(cell: Int, at elapsed: TimeInterval) -> Bool {
        elapsed >= flipStart + flipStagger * Double(cell)
    }

    /// 칸을 지나가는 빛의 위치(0~1). 지나가는 중이 아니면 없다.
    static func sweep(at elapsed: TimeInterval) -> Double? {
        let t = progress(elapsed, from: sweepStart, over: sweepDuration)
        return t > 0 && t < 1 ? UnitCurve.easeOut.value(at: t) : nil
    }

    /// 퍼지는 물결의 진행(0~1). 고리가 닫힐 때 한 번, 그 뒤로는 되풀이 주기마다 한 번이고 사이에는 없다.
    static func ripple(at elapsed: TimeInterval) -> Double? {
        let since = elapsed < calmStart ? elapsed - ringClose : (elapsed - calmStart).truncatingRemainder(dividingBy: calmPeriod)
        guard since >= 0, since < rippleDuration else { return nil }
        return UnitCurve.easeOut.value(at: since / rippleDuration)
    }

    private static func progress(_ elapsed: TimeInterval, from start: TimeInterval, over duration: TimeInterval) -> Double {
        min(1, max(0, (elapsed - start) / duration))
    }
}

/// 프로젝트 칸이 새 답 도착 장면을 언제 보일지 정한다. 시각은 밖에서 넣는다.
/// 움직일 수 있는 채로(보이고, 덮이지 않고, 동작 줄이기가 아님) 도착으로 바뀐 순간에만 처음부터 보인다.
/// 이미 도착해 있던 칸과 다시 보이게 된 칸은 옅은 물결부터 시작한다.
struct GateArrivalTracker: Equatable {
    private var gate: GatePresentation?
    private var moves = false
    /// 장면의 시작 시각. 없으면 멈춘 모습이다.
    private(set) var start: Date?
    /// 글자판이 넘어가기 전의 모습.
    private(set) var previous: GatePresentation?

    func updated(gate next: GatePresentation, moves nextMoves: Bool, now: Date) -> Self {
        guard gate != next || moves != nextMoves else { return self }
        var result = self
        result.gate = next
        result.moves = nextMoves
        if !next.isArrived || !nextMoves {
            result.start = nil
            result.previous = nil
        } else if moves, gate?.isArrived == false {
            result.start = now
            result.previous = gate
        } else if !moves {
            result.start = now.addingTimeInterval(-GateArrival.calmStart)
        }
        return result
    }
}
