// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetPointerInteraction.swift). 변경 없음.
import Foundation
import CoreGraphics

/// 포인터가 펫에 들어오면 점프하고 10초 동안 따라본다(거리 반경 없음).
/// 펫이 있는 화면이 원본의 '호스트 창'에 해당한다.
struct PetPointerInteraction {
    static let trackingDuration: TimeInterval = 10
    static let jumpDuration: TimeInterval = 0.140 * 4 + 0.280
    enum Phase: Equatable { case inactive, jumping(TimeInterval), looking }
    private var wasInside = false
    private var jumpStarted: TimeInterval?
    private var trackingUntil: TimeInterval = -.infinity

    mutating func reset() {
        wasInside = false; jumpStarted = nil; trackingUntil = -.infinity
    }

    mutating func update(pointer: CGPoint, sprite: CGRect, display: CGRect, now: TimeInterval,
                         enabled: Bool = true, reducedMotion: Bool = false) -> Phase {
        guard enabled, pointer.x.isFinite, pointer.y.isFinite, display.contains(pointer) else {
            reset(); return .inactive
        }
        let inside = sprite.contains(pointer)
        if inside && !wasInside {
            if now >= trackingUntil { jumpStarted = now }
            trackingUntil = now + Self.trackingDuration
        }
        wasInside = inside
        guard now < trackingUntil else { return .inactive }
        if !reducedMotion, let start = jumpStarted, now - start < Self.jumpDuration {
            return .jumping(max(0, now - start))
        }
        return .looking
    }
}
