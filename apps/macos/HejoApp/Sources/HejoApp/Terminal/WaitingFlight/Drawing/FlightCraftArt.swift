import SwiftUI

/// 비행기마다 다른 빠르기와 크기.
extension FlightCraft {
    /// 줄 둘레를 한 바퀴 도는 시간(초).
    var lap: Double {
        switch self {
        case .liner: 5
        case .jet: 3.4
        case .sst: 4
        }
    }

    /// 한 바퀴 안에서 빨라졌다 느려지는 정도. 긴 변에서 빠르고 짧은 변에서 느리다.
    private var surge: Double {
        switch self {
        case .liner: 0
        case .jet: 0.045
        case .sst: 0.055
        }
    }

    /// 한 바퀴의 시간 비율(0~1)을 지나온 거리 비율로 바꾼다.
    func progress(_ lapTime: Double) -> Double { lapTime - surge * sin(4 * .pi * lapTime) }

    /// 사진 둘레를 도는 빠르기(초당 라디안).
    var circlingSpeed: Double {
        switch self {
        case .liner: 2.1
        case .jet: 4.6
        case .sst: 4
        }
    }

    /// 내려앉기 시작하는 때와 땅에 멈추기까지 걸리는 시간(초).
    var landing: (delay: Double, duration: Double) {
        switch self {
        case .liner: (0, 1.9)
        case .jet: (0, 1.45)
        case .sst: (0.35, 1.6)
        }
    }

    /// 줄 위를 날 때의 그림 배율.
    var scale: CGFloat { self == .sst ? 0.78 : 0.7 }
}

/// 비행기 모양과 자취. 오른쪽을 보는 비행기를 원점에 두고 그린다.
enum FlightCraftArt {
    /// 사진 둘레를 돌 때의 그림 배율.
    static let circlingScale: CGFloat = 0.58

    private static let body = Color(hex: 0xF4FBF7)
    private static let brokenBody = Color(hex: 0xFFC4C1)
    private static let canopy = Color(hex: 0x3B4650)

    private static let liner = RunwaySVGPath.parse(
        "M23 12c0-1.2-1.6-1.9-3.3-1.9h-4.5L9.3 1.5H6.8l2.9 8.6H5L2.9 7.4H1.1L2.3 12l-1.2 4.6h1.8L5 13.9h4.7l-2.9 8.6h2.5l5.9-8.6h4.5c1.7 0 3.3-.7 3.3-1.9z"
    ).offsetBy(dx: -12, dy: -12)
    private static let jet = mirrored([
        (13, 0), (6, -1.7), (1, -2.2), (-5, -9), (-8, -9), (-6, -2.5), (-10, -4.5), (-11, -4.5), (-9.5, -0.1),
    ])
    private static let sst = mirrored([
        (16, 0), (9, -1), (2, -1.9), (-5, -6.5), (-10, -8.2), (-10.5, -2.2), (-13.5, -0.7),
    ])

    /// 비행기 한 대. `thrust`가 없으면 엔진 불꽃이 꺼진 비행기다.
    static func draw(
        _ craft: FlightCraft, at point: FlightPoint, scale: CGFloat, tint: Color, thrust: Double?, isBroken: Bool = false,
        time: Double, in context: GraphicsContext
    ) {
        var c = context
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: .radians(point.heading))
        c.scaleBy(x: scale, y: scale)

        let shape = silhouette(craft)
        // 그림자 효과 대신 옅은 선을 겹쳐 둘레 빛을 낸다(줄마다 매 프레임 그리므로 가벼워야 한다).
        let glow: [CGFloat] = isBroken ? [2, 4] : [2, 4, 6, 8, 10]
        for width in glow {
            c.stroke(shape, with: .color(tint.opacity(0.13)), style: StrokeStyle(lineWidth: width / scale, lineJoin: .round))
        }
        if let thrust { flame(craft, thrust: thrust, tint: tint, time: time, in: c) }
        c.fill(shape, with: .color(isBroken ? brokenBody : body))
        switch craft {
        case .liner: break
        case .jet: c.fill(.runwayEllipse(5, 0, 2.6, 1), with: .color(canopy))
        case .sst: c.fill(.runwayEllipse(8.5, 0, 1.8, 0.7), with: .color(canopy))
        }
    }

    /// 비행기 뒤에 남는 줄. `distance`는 비행기가 있는 자리다.
    static func trail(
        _ craft: FlightCraft, on track: FlightTrack, at distance: CGFloat, tint: Color, in context: GraphicsContext
    ) {
        switch craft {
        case .liner:
            streak(track, to: distance, length: 210, width: 6, tint: tint, opacity: 0.1, in: context)
            streak(track, to: distance, length: 210, width: 2, tint: tint, in: context)
        case .jet:
            for side in [-2.6, 2.6] {
                streak(track, to: distance - 8, length: 260, beside: side, width: 1.3, tint: tint, in: context)
            }
        case .sst:
            for side in [-1.8, 1.8] {
                streak(track, to: distance - 8, length: 270, beside: side, width: 1.1, tint: tint, in: context)
            }
        }
    }

    /// 뒤로 갈수록 흐려지는 줄 하나. 조각마다 밝기를 달리해 그린다.
    static func streak(
        _ track: FlightTrack, to end: CGFloat, length: CGFloat, beside side: CGFloat = 0, width: CGFloat, tint: Color,
        opacity: Double = 0.95, in context: GraphicsContext
    ) {
        let pieces = 30, steps = 3
        for piece in 0..<pieces {
            let strength = opacity * pow(Double(piece + 1) / Double(pieces), 1.6)
            var path = Path()
            for step in 0...steps {
                let ratio = CGFloat(piece * steps + step) / CGFloat(pieces * steps)
                // 조각 사이에 틈이 비치지 않게, 진한 조각일수록 앞 조각과 조금 더 겹친다.
                let overlap = step == 0 ? 0.35 * strength * strength : 0
                let point = track.at(end - length * (1 - ratio) - overlap).beside(side)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(tint.opacity(strength)), lineWidth: width)
        }
    }

    /// 초음속기의 뾰족한 충격파. `strength`는 0에서 1.
    static func shockCone(
        on track: FlightTrack, at distance: CGFloat, strength: Double, tint: Color, in context: GraphicsContext
    ) {
        for i in 0..<3 {
            let back = CGFloat(i) * 7
            var path = Path()
            for side in [-1.0, 1.0] {
                path.move(to: track.at(distance + 5 - back).position)
                path.addLine(to: track.at(distance - 7 - back).beside(side * (5 + CGFloat(i) * 1.8)))
            }
            context.stroke(
                path, with: .color(tint.opacity(strength * (1 - Double(i) / 3.5))), lineWidth: 1.2)
        }
    }

    /// 퍼지며 사라지는 고리. `age`가 0에서 1 사이일 때만 보인다.
    static func ring(
        at center: CGPoint, from: CGSize, growth: CGSize, age: Double, opacity: Double, width: CGFloat, tint: Color,
        in context: GraphicsContext
    ) {
        guard age > 0, age < 1 else { return }
        let rx = from.width + growth.width * age, ry = from.height + growth.height * age
        context.stroke(
            .runwayEllipse(center.x, center.y, rx, ry), with: .color(tint.opacity(opacity * (1 - age))), lineWidth: width)
    }

    /// 낙하산. 줄이 모이는 자리가 `point`이고 `angle`이 0이면 위로 펼쳐진다.
    static func parachute(
        at point: CGPoint, angle: Double, scale: CGFloat, color: Color, in context: GraphicsContext
    ) {
        guard scale > 0 else { return }
        var c = context
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: .radians(angle))
        c.scaleBy(x: scale, y: scale)
        var cords = Path()
        for x in [-6.0, 0, 6] {
            cords.move(to: .zero)
            cords.addLine(to: CGPoint(x: x, y: -9))
        }
        c.stroke(cords, with: .color(.white.opacity(0.6)), lineWidth: 0.8)
        var dome = Path()
        dome.addArc(
            center: CGPoint(x: 0, y: -9), radius: 6.5, startAngle: .radians(.pi), endAngle: .radians(2 * .pi), clockwise: false)
        dome.closeSubpath()
        c.fill(dome, with: .color(color))
    }

    private static func silhouette(_ craft: FlightCraft) -> Path {
        switch craft {
        case .liner: liner
        case .jet: jet
        case .sst: sst
        }
    }

    private static func flame(
        _ craft: FlightCraft, thrust: Double, tint: Color, time: Double, in context: GraphicsContext
    ) {
        switch craft {
        case .liner: break
        case .jet:
            let length = 5 + 4 * thrust + 1.6 * sin(time * 70)
            context.fill(polygon([(-9, -1.7), (-9 - length, 0), (-9, 1.7)]), with: .color(tint.opacity(0.95)))
            context.fill(polygon([(-9, -0.9), (-9 - length * 0.55, 0), (-9, 0.9)]), with: .color(.white))
        case .sst:
            for side in [-1.0, 1.0] {
                context.fill(
                    polygon([(-10.5, side * 3.2), (-14 - 3 * thrust, side * 3.9), (-10.5, side * 4.6)]),
                    with: .color(tint.opacity(0.95)))
            }
        }
    }

    /// 위쪽 반만 적은 모양을 가운데 축에 비춰 완성한다.
    private static func mirrored(_ half: [(CGFloat, CGFloat)]) -> Path {
        polygon(half + half.reversed().map { ($0.0, -$0.1) })
    }

    private static func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        return path
    }
}
