import SwiftUI

/// 길 위의 한 점과 그곳에서 나아가는 방향.
struct FlightPoint: Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat
    /// 나아가는 방향(길이 1).
    var dx: CGFloat = 1
    var dy: CGFloat = 0

    var position: CGPoint { CGPoint(x: x, y: y) }
    var heading: Double { atan2(dy, dx) }

    /// 나아가는 방향의 옆으로 `distance`만큼 비켜난 자리.
    func beside(_ distance: CGFloat) -> CGPoint {
        CGPoint(x: x - dy * distance, y: y + dx * distance)
    }
}

/// 같은 간격으로 미리 재어 둔 길. 매 프레임에는 표에서 읽기만 한다.
struct FlightTrack: Sendable {
    let length: CGFloat
    /// 둥글게 이어진 길인가. 이어진 길은 끝을 지나면 처음으로 돌아온다.
    private let isLoop: Bool
    private let points: [FlightPoint]

    private static let spacing: CGFloat = 0.5
    private static let curveSteps = 48

    init(_ path: Path, isLoop: Bool = false) {
        let corners = Self.flatten(path)
        var distances: [CGFloat] = [0]
        for i in corners.indices.dropFirst() {
            distances.append(distances[i - 1] + hypot(corners[i].x - corners[i - 1].x, corners[i].y - corners[i - 1].y))
        }
        let total = distances.last ?? 0
        let count = max(1, Int((total / Self.spacing).rounded(.up)))
        var points: [FlightPoint] = []
        points.reserveCapacity(count + 1)
        var piece = 1
        for i in 0...count {
            let distance = total * CGFloat(i) / CGFloat(count)
            while piece < corners.count - 1, distances[piece] < distance { piece += 1 }
            let a = corners[piece - 1], b = corners[piece]
            let span = max(distances[piece] - distances[piece - 1], .ulpOfOne)
            let ratio = (distance - distances[piece - 1]) / span
            points.append(FlightPoint(
                x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio, dx: (b.x - a.x) / span, dy: (b.y - a.y) / span))
        }
        self.length = total
        self.isLoop = isLoop
        self.points = points
    }

    /// 출발점에서 `distance`만큼 간 자리. 열린 길은 출발점 앞을 곧게 늘여 읽고 끝에서는 멈춘다.
    func at(_ distance: CGFloat) -> FlightPoint {
        var distance = distance
        if isLoop {
            distance = distance.truncatingRemainder(dividingBy: length)
            if distance < 0 { distance += length }
        } else if distance < 0 {
            var start = points[0]
            start.x += start.dx * distance
            start.y += start.dy * distance
            return start
        }
        let place = min(distance, length) / length * CGFloat(points.count - 1)
        let index = min(points.count - 2, Int(place))
        let ratio = place - CGFloat(index)
        var point = points[index]
        let next = points[index + 1]
        point.x += (next.x - point.x) * ratio
        point.y += (next.y - point.y) * ratio
        return point
    }

    private static func flatten(_ path: Path) -> [CGPoint] {
        var corners: [CGPoint] = []
        var start = CGPoint.zero
        func add(_ point: CGPoint) { if corners.last != point { corners.append(point) } }
        path.forEach { element in
            let from = corners.last ?? .zero
            switch element {
            case .move(let to):
                start = to
                add(to)
            case .line(let to): add(to)
            case .quadCurve(let to, let control):
                for i in 1...curveSteps {
                    let t = CGFloat(i) / CGFloat(curveSteps), s = 1 - t
                    add(CGPoint(
                        x: s * s * from.x + 2 * s * t * control.x + t * t * to.x,
                        y: s * s * from.y + 2 * s * t * control.y + t * t * to.y))
                }
            case .curve(let to, let c1, let c2):
                for i in 1...curveSteps {
                    let t = CGFloat(i) / CGFloat(curveSteps), s = 1 - t
                    let a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
                    add(CGPoint(
                        x: a * from.x + b * c1.x + c * c2.x + d * to.x, y: a * from.y + b * c1.y + c * c2.y + d * to.y))
                }
            case .closeSubpath: add(start)
            }
        }
        return corners
    }
}

/// 줄 크기 하나에 맞춘 길 셋. 만드는 데 드는 계산이 커서 크기가 바뀔 때만 다시 만든다.
struct FlightPaths: Sendable {
    static let rowHeight: CGFloat = 40
    /// 둘레 길과 테두리가 줄 끝에서 떨어진 거리와 모서리 둥글기.
    static let inset: CGFloat = 2
    static let cornerRadius: CGFloat = 8
    /// 비행기는 줄 가장자리를 타고 날아 바깥 날개와 윤곽선이 줄 밖으로 나간다. 그림판을 사방으로 이만큼 더 넓힌다.
    static let overhang: CGFloat = 9
    /// 수치를 잰 기준 너비. 회항 길은 이 너비와의 차이만큼 곧은 부분만 늘이거나 줄인다.
    private static let referenceWidth: CGFloat = 371
    /// 상태 글자판 앞에서 비행기가 멈추는 자리(줄 오른쪽 끝에서).
    private static let landingGap: CGFloat = 123
    /// 이보다 좁은 줄은 없다. 줄이 자리를 잡기 전의 너비에서도 길이 뒤집히지 않게 한다.
    private static let minimumWidth: CGFloat = 240

    let outline: Path
    /// 줄 둘레를 시계 방향으로 도는 길. 왼쪽 위에서 시작한다.
    let loop: FlightTrack
    /// 왼쪽 위에서 들어와 글자판 앞에 내려앉는 길.
    let landing: FlightTrack
    /// 윗변을 따라가다가 글자판 앞에서 돌아 왼쪽 위로 되돌아오는 길.
    let turnBack: FlightTrack
    /// 기준 너비보다 넓은 만큼(좁으면 음수).
    let stretch: CGFloat
    let width: CGFloat
    let runwayOffset: CGFloat

    init(width: CGFloat, height: CGFloat = rowHeight) {
        let width = max(width, Self.minimumWidth)
        self.width = width
        runwayOffset = max(0, height - Self.rowHeight)
        stretch = width - Self.referenceWidth

        let rect = CGRect(x: 0, y: 0, width: width, height: max(height, Self.rowHeight)).insetBy(dx: Self.inset, dy: Self.inset)
        let r = Self.cornerRadius
        var around = Path()
        around.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        let corners = [
            CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY),
        ]
        for i in corners.indices {
            around.addArc(tangent1End: corners[i], tangent2End: corners[(i + 1) % corners.count], radius: r)
        }
        around.closeSubpath()
        outline = around
        loop = FlightTrack(around, isLoop: true)

        let end = width - Self.landingGap
        let k = end / (Self.referenceWidth - Self.landingGap)
        var down = Path()
        down.move(to: CGPoint(x: -14, y: -12))
        down.addCurve(
            to: CGPoint(x: 175 * k, y: 36), control1: CGPoint(x: 70 * k, y: -10), control2: CGPoint(x: 110 * k, y: 36))
        down.addLine(to: CGPoint(x: end, y: 36))
        landing = FlightTrack(down.offsetBy(dx: 0, dy: runwayOffset))

        let s = stretch
        var back = Path()
        back.move(to: CGPoint(x: 4, y: 3))
        back.addLine(to: CGPoint(x: 224 + s, y: 3))
        back.addCurve(
            to: CGPoint(x: 243 + s, y: 22), control1: CGPoint(x: 250 + s, y: 3), control2: CGPoint(x: 258 + s, y: 22))
        back.addCurve(
            to: CGPoint(x: 204 + s, y: 3), control1: CGPoint(x: 228 + s, y: 22), control2: CGPoint(x: 230 + s, y: 3))
        back.addLine(to: CGPoint(x: 26, y: 3))
        turnBack = FlightTrack(back)
    }
}

/// 마지막으로 쓴 크기의 길을 들고 있는다.
@MainActor
final class FlightPathCache {
    private let make: (CGFloat) -> FlightPaths
    private var last: (size: CGSize, paths: FlightPaths)?

    init(make: @escaping (CGFloat) -> FlightPaths = { FlightPaths(width: $0) }) { self.make = make }

    func paths(width: CGFloat, height: CGFloat = FlightPaths.rowHeight) -> FlightPaths {
        let size = CGSize(width: width, height: height)
        if let last, last.size == size { return last.paths }
        let paths = height == FlightPaths.rowHeight ? make(width) : FlightPaths(width: width, height: height)
        last = (size, paths)
        return paths
    }

    // 둘레가 늘어도 이미 지난 비행 시간을 다시 환산하지 않는다.
    private var clock: (scene: WaitingFlightPlaying, elapsed: Double, adjusted: Double)?

    func loopTime(_ scene: WaitingFlightPlaying, elapsed: Double, length: CGFloat, height: CGFloat) -> Double {
        let previous = clock.flatMap { $0.scene == scene && elapsed >= $0.elapsed ? $0 : nil }
        let ratio = 1 - 2 * max(0, height - FlightPaths.rowHeight) / length
        let time = (previous?.adjusted ?? 0) + (elapsed - (previous?.elapsed ?? 0)) * ratio
        clock = (scene, elapsed, time)
        return time
    }
}
