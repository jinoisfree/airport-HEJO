import SwiftUI

/// 주제 줄 위에 비행기를 그린다. 받은 장면을 시각에 맞춰 그리기만 하고 전환은 판단하지 않는다.
/// - Parameters:
///   - anchorX: 직원 사진 묶음의 중심 x(줄 기준). 사진이 없으면 `nil`.
///   - visible: 줄이 실제로 보이는가. 거짓이면 그리지 않는다.
struct WaitingFlightLayer: View {
    let playing: WaitingFlightPlaying?
    var anchorX: CGFloat?
    var visible = true

    @EffectiveReduceMotion private var reduceMotion
    @Local private var cache = FlightPathCache()

    init(playing: WaitingFlightPlaying?, anchorX: CGFloat? = nil, visible: Bool = true) {
        self.playing = playing
        self.anchorX = anchorX
        self.visible = visible
    }

    /// 초당 최대 30번 그린다.
    static var schedule: AnimationTimelineSchedule { .animation(minimumInterval: 1.0 / 30) }

    var body: some View {
        Group {
            if let playing, visible {
                if reduceMotion {
                    canvas(playing, now: playing.startedAt)
                } else {
                    TimelineView(Self.schedule) { timeline in
                        canvas(playing, now: timeline.date.timeIntervalSinceReferenceDate)
                    }
                }
            } else {
                Color.clear
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canvas(_ playing: WaitingFlightPlaying, now: TimeInterval) -> some View {
        let beyond = FlightPaths.overhang
        return Canvas { context, size in
            var row = context
            row.translateBy(x: beyond, y: beyond)
            Self.draw(
                playing, now: now, anchorX: anchorX, reduceMotion: reduceMotion, cache: cache,
                size: CGSize(width: size.width - 2 * beyond, height: size.height - 2 * beyond), in: row)
        }
        .padding(-beyond)
    }

    static func draw(
        _ playing: WaitingFlightPlaying, now: TimeInterval, anchorX: CGFloat?, reduceMotion: Bool, cache: FlightPathCache,
        size: CGSize, in context: GraphicsContext
    ) {
        guard size.width > 0, size.height > 0 else { return }
        let frame = WaitingFlightFrame(
            scene: playing.scene, craft: playing.craft,
            elapsed: WaitingFlightFrame.elapsed(at: now, since: playing.startedAt), size: size, anchorX: anchorX,
            reduceMotion: reduceMotion)
        WaitingFlightPainter.draw(frame, paths: cache.paths(width: size.width), in: context)
    }
}
