import SwiftUI

/// 주제 줄 위에 비행기를 그린다. 받은 장면을 시각에 맞춰 그리기만 하고 전환은 판단하지 않는다.
/// - Parameters:
///   - anchorX: 직원 사진 묶음의 중심 x(줄 기준). 사진이 없으면 `nil`.
///   - visible: 줄이 실제로 보이는가. 거짓이면 그리지 않는다.
struct WaitingFlightLayer: View {
    let playing: WaitingFlightPlaying?
    var anchorX: CGFloat?
    var visible = true

    @Environment(\.boardFrameTime) private var frameTime
    @EffectiveReduceMotion private var reduceMotion
    @Local private var mounted = false
    @Local private var cache = FlightPathCache()

    init(playing: WaitingFlightPlaying?, anchorX: CGFloat? = nil, visible: Bool = true) {
        self.playing = playing
        self.anchorX = anchorX
        self.visible = visible
    }

    /// 초당 최대 30번 그린다.
    static let interval = 1.0 / 30
    static var schedule: AnimationTimelineSchedule { .animation(minimumInterval: interval) }

    var body: some View {
        Group {
            if let playing, visible {
                if let frameTime {
                    canvas(playing, now: frameTime)
                } else if reduceMotion || !mounted {
                    // 창에 붙기 전이나 정지 화면을 그릴 때도 첫 컷을 보여 준다.
                    canvas(playing, now: playing.startedAt)
                } else {
                    SceneCanvas(interval: Self.interval) { date, _ in
                        canvas(playing, now: date.timeIntervalSinceReferenceDate)
                    }
                }
            } else {
                Color.clear
            }
        }
        .padding(-FlightPaths.overhang)
        .onAppear { mounted = true }
        .onDisappear { mounted = false }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canvas(_ playing: WaitingFlightPlaying, now: TimeInterval) -> Canvas<EmptyView> {
        let beyond = FlightPaths.overhang
        return Canvas { context, size in
            var row = context
            row.translateBy(x: beyond, y: beyond)
            Self.draw(
                playing, now: now, anchorX: anchorX, reduceMotion: reduceMotion, cache: cache,
                size: CGSize(width: size.width - 2 * beyond, height: size.height - 2 * beyond), in: row)
        }
    }

    static func draw(
        _ playing: WaitingFlightPlaying, now: TimeInterval, anchorX: CGFloat?, reduceMotion: Bool, cache: FlightPathCache,
        size: CGSize, in context: GraphicsContext
    ) {
        guard size.width > 0, size.height > 0 else { return }
        var frame = WaitingFlightFrame(
            scene: playing.scene, craft: playing.craft,
            elapsed: WaitingFlightFrame.elapsed(at: now, since: playing.startedAt), size: size, anchorX: anchorX,
            reduceMotion: reduceMotion)
        let paths = cache.paths(width: size.width, height: size.height)
        if playing.scene == .working || (playing.scene == .asking && anchorX == nil) {
            frame.elapsed = cache.loopTime(playing, elapsed: frame.elapsed, length: paths.loop.length, height: size.height)
        }
        WaitingFlightPainter.draw(frame, paths: paths, in: context)
    }
}
