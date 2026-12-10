// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetActivity.swift). 변경: 손 흔들기 경과 시간 `waveElapsed(now:)`를 더했다(자세 결정 로직은 그대로).
import Foundation

/// 보여 주기 위한 상태. 영속 정보는 없다(대화 원본은 플러그인 DB).
struct PetActivity {
    enum Pose: Equatable { case idle, phone, laptop, wave, failure, doze }
    static let idleDelay: TimeInterval = 180
    static let waveDuration: TimeInterval = 0.7
    private(set) var lastActivity: TimeInterval
    private var waveUntil: TimeInterval = -.infinity
    init(now: TimeInterval) { lastActivity = now }
    mutating func touch(now: TimeInterval) { lastActivity = now }
    mutating func sent(now: TimeInterval) { lastActivity = now; waveUntil = now + Self.waveDuration }
    func pose(now: TimeInterval, asked: Bool, typing: Bool, failed: Bool, paused: Bool) -> Pose {
        if paused { return .idle }
        if failed { return .failure }
        if asked { return .phone }
        if now < waveUntil { return .wave }
        if typing { return .laptop }
        if now - lastActivity >= Self.idleDelay { return .doze }
        return .idle
    }
    /// 손 흔들기를 시작한 뒤 흐른 시간(흔드는 중이 아니면 `nil`).
    func waveElapsed(now: TimeInterval) -> TimeInterval? {
        now < waveUntil ? Self.waveDuration - (waveUntil - now) : nil
    }
}
