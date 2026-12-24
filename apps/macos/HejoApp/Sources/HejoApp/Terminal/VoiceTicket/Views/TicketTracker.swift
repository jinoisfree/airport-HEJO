import Foundation
import HejoCore
import SwiftUI

/// 탑승권 한 줄이 화면에 있는 동안 기억하는 것: 앞자리, 하는 말, 지금 진행 중인 한 번짜리 움직임의 시작 시각.
/// 그리는 중에는 `updated`의 값을 그대로 쓰고, 담는 것은 그린 뒤에 한다.
struct TicketTracker: Equatable {
    /// 여러 명이 모두 작업 중일 때 한 직원이 앞자리에 머무는 시간.
    static let turnLength: TimeInterval = 3
    /// 조각의 뒤집힘과 깜빡임, 사진의 반응까지 모두 끝나는 때.
    static let flipLength: TimeInterval = 2.1

    private(set) var front: TicketHolder?
    /// 앞자리 직원의 조각이 뒤집히기 시작한 때. 움직임이 끝나면 지운다.
    private(set) var flippedAt: Date?
    /// 지금 말이 올라오기 시작한 때.
    private(set) var spokeAt: Date?
    /// 앞자리 사진이 바뀐 때.
    private(set) var swappedAt: Date?
    /// 결과 도착이나 실패의 모습으로 화면에 나온 위임 id.
    private(set) var shown: Set<String> = []
    private var pacer = SpeechPacer()
    private var spoken: [String] = []
    private var phases: [String: TicketPhase?] = [:]
    private var visible = false

    var speech: String { pacer.shown }

    /// 새 값이 오지 않아도 다시 그려야 하는 가장 이른 때.
    var wake: Date? {
        [
            pacer.nextDeadline.map(Date.init(timeIntervalSinceReferenceDate:)),
            flippedAt?.addingTimeInterval(Self.flipLength),
            spokeAt?.addingTimeInterval(TicketMotion.riseLength),
            swappedAt?.addingTimeInterval(TicketMotion.swapLength),
        ].compactMap(\.self).min()
    }

    /// 앞자리가 돌아가는 줄인가(일하는 직원이 둘 이상이고 모두 작업 중).
    static func takesTurns(_ holders: [TicketHolder]) -> Bool {
        let open = holders.compactMap(\.phase)
        return open.count > 1 && open.allSatisfy { $0 == .working }
    }

    /// `pressedID`는 지금 누르고 있는 앞자리 직원이다. 누르는 동안에는 앞자리를 바꾸지 않는다.
    func updated(
        holders: [TicketHolder], showsTools: Bool, visible nowVisible: Bool, reduceMotion: Bool,
        pressedID: String? = nil, seen: Set<String>, now: Date
    ) -> Self {
        let seconds = now.timeIntervalSinceReferenceDate
        let turn = nowVisible && !reduceMotion ? Int((seconds / Self.turnLength).rounded(.down)) : 0
        let pressed = holders.first { $0.id == pressedID && $0.phase != nil }
        guard let holder = pressed ?? TicketRules.front(holders, turn: turn).map({ holders[$0] }), let phase = holder.phase else {
            return Self()
        }
        var next = self
        next.front = holder
        next.visible = nowVisible
        next.phases = Dictionary(holders.map { ($0.id, $0.phase) }, uniquingKeysWith: { $1 })
        next.shown = nowVisible ? Set(holders.filter { $0.phase?.turnsOver == true }.map(\.id)) : []

        let watched = visible && nowVisible
        let swapped = front?.id != holder.id
        let changed = phases[holder.id].map { $0 != phase } ?? false
        if swapped || changed { next.flippedAt = nil }
        if changed, watched, phase.turnsOver, !seen.contains(holder.id) { next.flippedAt = now }

        let spoken = [holder.id, "\(phase)", TicketSpeech.line(phase: phase, activity: holder.activity, showsTools: showsTools)]
        if spoken != self.spoken {
            next.spoken = spoken
            next.pacer.update(spoken[2], key: spoken[0] + "|" + spoken[1], now: seconds)
        }
        if nowVisible { next.pacer.advance(now: seconds) }
        if watched, swapped { next.swappedAt = now }
        if watched, swapped || next.speech != speech { next.spokeAt = now }

        func ended(_ start: Date?, _ length: TimeInterval) -> Bool { start.map { now >= $0.addingTimeInterval(length) } ?? false }
        if ended(next.flippedAt, Self.flipLength) { next.flippedAt = nil }
        if ended(next.spokeAt, TicketMotion.riseLength) { next.spokeAt = nil }
        if ended(next.swappedAt, TicketMotion.swapLength) { next.swappedAt = nil }
        return next
    }
}

extension TicketPhase {
    /// 조각이 뒤집혀 뒷면을 보이는 상태인가.
    var turnsOver: Bool { self == .arrived || self == .failed }
}

/// 앞자리가 바뀌는 때와 `wake`에만 탑승권을 다시 그리는 시계.
struct TicketClock: TimelineSchedule, Equatable {
    let takesTurns: Bool
    let wake: Date?

    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        sequence(first: startDate) { next(after: $0) }
    }

    func next(after date: Date) -> Date? {
        let length = TicketTracker.turnLength
        let turn = (date.timeIntervalSinceReferenceDate / length).rounded(.down) + 1
        let boundary = takesTurns ? Date(timeIntervalSinceReferenceDate: turn * length) : nil
        // `TimelineView`는 맨 끝 시각을 그리지 않으므로 `wake` 뒤에 하나를 더 낸다.
        return [boundary, wake, wake?.addingTimeInterval(1)].compactMap(\.self).filter { $0 > date }.min()
    }
}

/// 결과 도착이나 실패의 모습을 이미 보인 위임 id. 앱을 끌 때까지 메모리에만 남아, 줄이 사라졌다 돌아와도 다시 뒤집히지 않게 한다.
@MainActor final class TicketFlipMemory {
    static let shared = TicketFlipMemory()

    private(set) var seen: Set<String> = []

    func remember(_ ids: Set<String>) { seen.formUnion(ids) }
}

private struct TicketFlipMemoryKey: EnvironmentKey {
    static let defaultValue: TicketFlipMemory? = nil
}

private struct TicketNowKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

extension EnvironmentValues {
    /// 비어 있으면 앱에 하나뿐인 기억(`TicketFlipMemory.shared`)을 쓴다.
    var ticketFlipMemory: TicketFlipMemory? {
        get { self[TicketFlipMemoryKey.self] }
        set { self[TicketFlipMemoryKey.self] = newValue }
    }

    /// 시험이 정해 둔 지금 시각. 앱에서는 비어 있다.
    var ticketNow: Date? {
        get { self[TicketNowKey.self] }
        set { self[TicketNowKey.self] = newValue }
    }
}
