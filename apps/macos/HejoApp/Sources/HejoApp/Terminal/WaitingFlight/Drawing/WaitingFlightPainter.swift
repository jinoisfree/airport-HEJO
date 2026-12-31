import SwiftUI

/// 한 순간의 그림을 정하는 값. 같은 값이면 늘 같은 그림이다.
struct WaitingFlightFrame: Equatable, Sendable {
    var scene: WaitingScene
    var craft: FlightCraft
    /// 장면이 시작된 뒤 지난 시간(초).
    var elapsed: Double
    var size: CGSize
    /// 직원 사진 묶음의 중심 x. 사진이 없으면 `nil`.
    var anchorX: CGFloat?
    var reduceMotion = false

    /// 시작 시각이 미래이거나 셀 수 없는 값이면 막 시작한 것으로 본다.
    static func elapsed(at now: TimeInterval, since start: TimeInterval) -> Double {
        let elapsed = now - start
        return elapsed.isFinite ? max(0, elapsed) : 0
    }
}

extension WaitingScene {
    /// 장면의 색. 글자판과 같은 색을 쓴다.
    var tint: Color {
        switch self {
        case .working: BoardDisplayKind.boarding.boardInk
        case .asking: BoardDisplayKind.paging.boardInk
        case .landing: BoardDisplayKind.arrived.boardInk
        case .failed: BoardDisplayKind.error.boardInk
        }
    }
}

/// 네 장면을 그린다. 시계를 보지 않고 받은 순간만 그린다.
enum WaitingFlightPainter {
    private typealias Art = FlightCraftArt

    static func draw(_ frame: WaitingFlightFrame, paths: FlightPaths, in context: GraphicsContext) {
        var c = context
        let beyond = -FlightPaths.overhang
        c.clip(to: Path(CGRect(origin: .zero, size: frame.size).insetBy(dx: beyond, dy: beyond)))
        if frame.reduceMotion {
            still(frame, paths, c)
            return
        }
        switch frame.scene {
        case .working: working(frame, paths, c)
        case .asking: asking(frame, paths, c)
        case .landing: landing(frame, paths, c)
        case .failed: failed(frame, paths, c)
        }
    }

    // MARK: 작업 중

    private static func working(_ frame: WaitingFlightFrame, _ paths: FlightPaths, _ c: GraphicsContext) {
        let craft = frame.craft, tint = frame.scene.tint, loop = paths.loop
        outline(paths, tint, opacity: faintOutline, c)

        // 왼쪽 위 모서리에 막 붙어 출발하지 않게 조금 나아간 자리에서 시작한다.
        let laps = frame.elapsed / craft.lap + 0.06
        let lapTime = laps - laps.rounded(.down)
        let distance = craft.progress(lapTime) * loop.length
        let speed = 0.5 - 0.5 * cos(4 * .pi * lapTime + .pi)

        Art.trail(craft, on: loop, at: distance, tint: tint, in: c)
        if craft == .sst {
            if speed > 0.45 {
                Art.shockCone(on: loop, at: distance, strength: (speed - 0.45) * 1.3, tint: tint, in: c)
            }
            // 긴 변의 가운데를 지날 때마다 그 자리에 파동을 남긴다.
            for burst in [0.25, 0.75] {
                let since = (lapTime - burst + 1).truncatingRemainder(dividingBy: 1)
                Art.ring(
                    at: loop.at(craft.progress(burst) * loop.length).position, from: CGSize(width: 4, height: 3),
                    growth: CGSize(width: 34, height: 16), age: since / 0.2, opacity: 0.8, width: 1.6, tint: tint, in: c)
            }
        }
        Art.draw(
            craft, at: loop.at(distance), scale: craft.scale, tint: tint, thrust: craft == .liner ? nil : speed,
            time: frame.elapsed, in: c)
    }

    // MARK: 내 답 필요

    private static func asking(_ frame: WaitingFlightFrame, _ paths: FlightPaths, _ c: GraphicsContext) {
        let craft = frame.craft, tint = frame.scene.tint, t = frame.elapsed
        // 1.8초에 한 번 숨 쉬듯 밝아졌다 흐려진다.
        outline(paths, tint, opacity: 0.675 + 0.325 * cos(2 * .pi * t / 1.8), c)

        guard let center = frame.anchorX else {
            // 에워쌀 사진이 없으면 작업 중일 때의 절반 빠르기로 줄을 돈다.
            let laps = t / (craft.lap * 2) + 0.06
            let distance = (laps - laps.rounded(.down)) * paths.loop.length
            Art.trail(craft, on: paths.loop, at: distance, tint: tint, in: c)
            Art.draw(craft, at: paths.loop.at(distance), scale: craft.scale, tint: tint, thrust: 0.3, time: t, in: c)
            return
        }

        let radius: CGFloat = 18
        let middle = CGPoint(x: center, y: FlightPaths.rowHeight / 2)
        c.stroke(
            .runwayCircle(middle.x, middle.y, radius), with: .color(tint.opacity(0.35)),
            style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        if craft == .sst {
            Art.ring(
                at: middle, from: CGSize(width: radius, height: radius), growth: CGSize(width: 22, height: 22),
                age: t.truncatingRemainder(dividingBy: 1.1) / 1.1, opacity: 0.7, width: 1.4, tint: tint, in: c)
        }

        let angle = (t * craft.circlingSpeed).truncatingRemainder(dividingBy: 2 * .pi)
        let pieces = 24, sweep = 2.4
        for piece in 0..<pieces {
            let from = angle - sweep * (1 - Double(piece) / Double(pieces))
            var arc = Path()
            arc.addArc(
                center: middle, radius: radius, startAngle: .radians(from),
                endAngle: .radians(from + sweep / Double(pieces)), clockwise: false)
            c.stroke(
                arc, with: .color(tint.opacity(0.9 * pow(Double(piece) / Double(pieces), 1.5))),
                lineWidth: craft == .jet ? 2.4 : 1.6)
        }
        Art.draw(
            craft, at: circling(around: middle, radius: radius, angle: angle), scale: Art.circlingScale, tint: tint,
            thrust: 0.6, time: t, in: c)
    }

    private static func circling(around center: CGPoint, radius: CGFloat, angle: Double) -> FlightPoint {
        FlightPoint(
            x: center.x + radius * cos(angle), y: center.y + radius * sin(angle), dx: -sin(angle), dy: cos(angle))
    }

    // MARK: 결과 도착

    private static func landing(_ frame: WaitingFlightFrame, _ paths: FlightPaths, _ c: GraphicsContext) {
        let craft = frame.craft, tint = frame.scene.tint, track = paths.landing
        let fade = 0.5
        var c = c
        c.opacity = 1 - eased((frame.elapsed - (WaitingFlightTiming.landingEnd - fade)) / fade)
        guard c.opacity > 0 else { return }

        outline(paths, tint, opacity: faintOutline, c)
        runwayLamps(paths, tint, elapsed: frame.elapsed, c)
        if craft == .sst {
            // 소리보다 먼저 닿는 파동이 왼쪽에서 줄을 훑고 지나간다.
            for i in 0..<3 {
                let age = (frame.elapsed - 0.15 - Double(i) * 0.16) / 0.9
                guard age > 0, age < 1 else { continue }
                var wave = Path()
                wave.addArc(
                    center: CGPoint(x: -20, y: 20 + paths.runwayOffset), radius: 20 + (paths.width - 31) * age, startAngle: .radians(-1),
                    endAngle: .radians(1), clockwise: false)
                c.stroke(wave, with: .color(tint.opacity(0.8 * (1 - age))), lineWidth: 2)
            }
        }

        let t = frame.elapsed - craft.landing.delay
        guard t >= 0 else { return }
        let flown = min(1, t / craft.landing.duration)
        let distance = (1 - pow(1 - flown, craft == .jet ? 2.8 : 2.2)) * track.length
        Art.streak(
            track, to: distance, length: 0.45 * track.length, width: 1.6, tint: tint,
            opacity: 0.8 * (1 - eased((t - craft.landing.duration) / 0.6)), in: c)
        let point = track.at(distance)
        if craft == .jet, flown > 0.42 {
            Art.parachute(
                at: CGPoint(x: point.x - 8, y: point.y), angle: -.pi / 2 + 0.12 * sin(t * 14),
                scale: eased((flown - 0.42) / 0.15) * 0.95 * (1 - eased((t - 2.2) / 0.6)), color: Color(hex: 0xEAF4FF), in: c)
        }
        Art.draw(craft, at: point, scale: craft.scale, tint: tint, thrust: 0.4, time: t, in: c)
    }

    /// 아랫변을 따라 왼쪽부터 켜지는 활주로 등.
    private static func runwayLamps(_ paths: FlightPaths, _ tint: Color, elapsed: Double, _ c: GraphicsContext) {
        let first: CGFloat = 9.5
        let run = paths.width - 2 * first
        let count = max(2, Int((run / 15.3).rounded()) + 1)
        for i in 0..<count {
            let place = Double(i) / Double(count - 1)
            let lit = eased((elapsed - 0.3 - 1.035 * place) / 0.25)
            guard lit > 0 else { continue }
            c.fill(.runwayCircle(first + run * place, 36.5 + paths.runwayOffset, 1.5), with: .color(tint.opacity(lit)))
        }
    }

    // MARK: 실패

    private static func failed(_ frame: WaitingFlightFrame, _ paths: FlightPaths, _ c: GraphicsContext) {
        let craft = frame.craft, t = frame.elapsed, track = paths.turnBack
        let red = frame.scene.tint, green = WaitingScene.working.tint
        let breaking = WaitingFlightTiming.failureBreak, parked = WaitingFlightTiming.failureParked
        let isBroken = t > breaking

        alarmOutline(paths, from: green, to: red, since: t - WaitingFlightTiming.failureFlip, c)

        let trailFade = min(1, 1 - (t - breaking) / 1.3)
        if trailFade > 0 {
            var fading = c
            fading.opacity = trailFade
            let end = min(failedDistance(t, paths), failedDistance(breaking, paths))
            Art.trail(craft, on: track, at: end, tint: green, in: fading)
            if craft == .sst { Art.shockCone(on: track, at: end, strength: 0.7, tint: green, in: fading) }
        }
        smoke(paths, elapsed: t, c)
        if craft == .jet { ejection(paths, since: t - breaking - 0.15, c) }
        if craft == .sst {
            // 고장 나면서 파동이 작아지다 끊긴다.
            for burst in [0.35, 0.75, 1.15, 1.5] {
                let weak = burst > 1
                Art.ring(
                    at: track.at(failedDistance(burst, paths)).position, from: CGSize(width: 3, height: 3),
                    growth: CGSize(width: weak ? 8 : 20, height: weak ? 4 : 10), age: (t - burst) / 0.6, opacity: 0.8,
                    width: 1.5, tint: weak ? red : green, in: c)
            }
        }

        var point = track.at(failedDistance(t, paths))
        if isBroken, t < turnedBack {
            // 흔들리며 돌아선다.
            let tilt = point.heading + 0.16 * sin(t * 38)
            point = FlightPoint(
                x: point.x + 0.9 * sin(t * 61), y: point.y + 1.1 * cos(t * 47), dx: cos(tilt), dy: sin(tilt))
        }
        Art.draw(
            craft, at: point, scale: craft.scale, tint: isBroken ? red : green, thrust: isBroken ? nil : 0.4,
            isBroken: isBroken, time: t, in: c)
        if t > parked { beacon(at: point.position, light: max(0, sin((t - parked) * 4.2)), c) }
    }

    /// 돌아서기를 마치고 곧게 돌아오기 시작하는 때(초).
    private static let turnedBack = WaitingFlightTiming.failureParked - 1.5

    /// 실패 장면에서 `t`초까지 날아온 거리. 고장 나면 느려지고, 돌아선 뒤에는 미끄러지듯 멈춘다.
    private static func failedDistance(_ t: Double, _ paths: FlightPaths) -> CGFloat {
        let breaking = WaitingFlightTiming.failureBreak, flip = WaitingFlightTiming.failureFlip
        let broken = 190 + paths.stretch, turning = 224 + paths.stretch, turned = 300 + paths.stretch
        if t < breaking { return mix(0, broken, t / breaking) }
        if t < flip { return mix(broken, turning, (t - breaking) / (flip - breaking)) }
        if t < turnedBack { return mix(turning, turned, (t - flip) / (turnedBack - flip)) }
        let left = 1 - min(1, (t - turnedBack) / (WaitingFlightTiming.failureParked - turnedBack))
        return mix(turned, paths.turnBack.length, 1 - left * left)
    }

    private static func smoke(_ paths: FlightPaths, elapsed t: Double, _ c: GraphicsContext) {
        let first = WaitingFlightTiming.failureBreak + 0.05, last = WaitingFlightTiming.failureParked - 0.3
        for puff in 0...Int((last - first) / 0.16) {
            let born = first + Double(puff) * 0.16
            let age = (t - born) / 1.3
            guard age >= 0, age < 1 else { continue }
            let from = paths.turnBack.at(failedDistance(born, paths))
            let color = puff.isMultiple(of: 2) ? Color(hex: 0x96969E) : Color(hex: 0xD2A0A0)
            c.fill(
                .runwayCircle(from.x + 2 * sin(Double(puff) * 2.3), from.y - 6 * age, 1.4 + 3.6 * age),
                with: .color(color.opacity(0.6 * (1 - age))))
        }
    }

    /// 제트기 조종사가 낙하산으로 내려온다.
    private static func ejection(_ paths: FlightPaths, since t: Double, _ c: GraphicsContext) {
        let shown = eased(t / 0.45) * (1 - eased((t - 4) / 0.5))
        guard t > 0, shown > 0 else { return }
        let sway = sin(t * 2.6)
        let place = CGPoint(
            x: 212 + paths.stretch + 3 * sway, y: min(35, 3 - 6 * sin(min(t, 0.5) * .pi) + 9 * max(0, t - 0.35)))
        Art.parachute(at: place, angle: 0.2 * sway, scale: 0.85 * shown, color: Color(hex: 0xFFE3B0), in: c)
        c.fill(.runwayEllipse(place.x, place.y + 1, 1.5, 1.9), with: .color(.white.opacity(shown)))
    }

    private static func beacon(at point: CGPoint, light: Double, _ c: GraphicsContext) {
        c.stroke(
            .runwayCircle(point.x, point.y, 3 + 6 * light),
            with: .color(WaitingScene.failed.tint.opacity(0.8 * light)), lineWidth: 1.5)
        c.fill(.runwayCircle(point.x, point.y, 2), with: .color(Color(hex: 0xFF3C37, opacity: light)))
    }

    // MARK: 동작 줄이기

    /// 멈춘 비행기 한 대와 또렷한 테두리. 지난 시간과 상관없이 같은 그림이다.
    private static func still(_ frame: WaitingFlightFrame, _ paths: FlightPaths, _ c: GraphicsContext) {
        let craft = frame.craft, tint = frame.scene.tint
        outline(paths, tint, opacity: 1, c)
        var point = paths.loop.at(0.23 * paths.loop.length)
        var scale = craft.scale
        switch frame.scene {
        case .working: break
        case .asking:
            if let center = frame.anchorX {
                point = circling(around: CGPoint(x: center, y: FlightPaths.rowHeight / 2), radius: 18, angle: -.pi / 4)
                scale = Art.circlingScale
            }
        case .landing:
            runwayLamps(paths, tint, elapsed: WaitingFlightTiming.landingEnd, c)
            point = paths.landing.at(paths.landing.length)
        case .failed: point = paths.turnBack.at(paths.turnBack.length)
        }
        let isBroken = frame.scene == .failed
        Art.draw(craft, at: point, scale: scale, tint: tint, thrust: isBroken ? nil : 0.4, isBroken: isBroken, time: 0, in: c)
        if isBroken { beacon(at: point.position, light: 1, c) }
    }

    // MARK: 테두리

    private static let faintOutline = 0.35

    private static func outline(_ paths: FlightPaths, _ color: Color, opacity: Double, _ c: GraphicsContext) {
        c.stroke(paths.outline, with: .color(color.opacity(opacity)), lineWidth: 1.2)
    }

    /// 글자판이 넘어가는 때부터 초록 테두리가 빨강으로 몇 번 깜박인 뒤 켜진 채로 남는다.
    private static func alarmOutline(
        _ paths: FlightPaths, from green: Color, to red: Color, since: Double, _ c: GraphicsContext
    ) {
        guard since > 0 else { return outline(paths, green, opacity: faintOutline, c) }
        let steps: [(at: Double, opacity: Double)] = [
            (0, faintOutline), (0.132, 1), (0.264, 0.15), (0.396, 1), (0.528, 0.15), (0.66, 1),
        ]
        guard let next = steps.firstIndex(where: { $0.at > since }) else { return outline(paths, red, opacity: 1, c) }
        let a = steps[next - 1], b = steps[next]
        outline(paths, red, opacity: mix(a.opacity, b.opacity, (since - a.at) / (b.at - a.at)), c)
    }

    // MARK: 계산

    private static func mix(_ a: Double, _ b: Double, _ ratio: Double) -> Double { a + (b - a) * min(1, max(0, ratio)) }

    /// 0과 1 사이를 부드럽게 잇는다. 밖의 값은 0이나 1이다.
    private static func eased(_ value: Double) -> Double {
        let v = min(1, max(0, value))
        return v * v * (3 - 2 * v)
    }
}
