// 벨트 그림의 밑바탕: 시안(people-mock.html)의 SVG 조각을 그대로 옮겨 적을 수 있는 작은 기록기.
// 경로를 먼저 모아 두고(`BeltSketch`), 그다음 `GraphicsContext`에 한 번에 칠한다. 모으는 쪽은 화면을 모른다.
import SwiftUI

/// SVG의 `d` 문법을 그대로 옮겨 적는 경로 작성기(절대 M·L·H·V·Q, 상대 l·h·v·q, Z).
struct SketchPath {
    private(set) var path = Path()
    private var current = CGPoint.zero
    private var start = CGPoint.zero

    mutating func M(_ x: CGFloat, _ y: CGFloat) {
        current = CGPoint(x: x, y: y)
        start = current
        path.move(to: current)
    }

    mutating func L(_ x: CGFloat, _ y: CGFloat) {
        current = CGPoint(x: x, y: y)
        path.addLine(to: current)
    }

    mutating func H(_ x: CGFloat) { L(x, current.y) }
    mutating func V(_ y: CGFloat) { L(current.x, y) }

    mutating func Q(_ cx: CGFloat, _ cy: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        current = CGPoint(x: x, y: y)
        path.addQuadCurve(to: current, control: CGPoint(x: cx, y: cy))
    }

    mutating func l(_ dx: CGFloat, _ dy: CGFloat) { L(current.x + dx, current.y + dy) }
    mutating func h(_ dx: CGFloat) { L(current.x + dx, current.y) }
    mutating func v(_ dy: CGFloat) { L(current.x, current.y + dy) }

    mutating func q(_ cdx: CGFloat, _ cdy: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
        Q(current.x + cdx, current.y + cdy, current.x + dx, current.y + dy)
    }

    /// SVG의 `a r,r 0 0 1 dx,dy`(사분원 모서리)를 접선 호로 옮긴다. `corner`는 두 변이 만나는 꼭짓점.
    mutating func corner(_ cx: CGFloat, _ cy: CGFloat, to x: CGFloat, _ y: CGFloat, radius: CGFloat) {
        path.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: x, y: y), radius: radius)
        current = CGPoint(x: x, y: y)
        path.addLine(to: current)
    }

    mutating func Z() {
        path.closeSubpath()
        current = start
    }
}

/// 모은 그림 한 조각.
struct SketchItem {
    enum Kind {
        case fill
        case stroke(StrokeStyle)
        /// 글자(시안의 `<text text-anchor="middle">`): `at`이 글자 바닥선의 가운데.
        case text(String, size: CGFloat, font: SketchFont, local: CGAffineTransform)
    }

    var kind: Kind
    var path: Path
    var color: UInt32
    var opacity: Double
}

enum SketchFont {
    /// 시안의 `Helvetica, Arial` 굵게.
    case helveticaBold
    /// 시안의 `-apple-system` 굵기 800.
    case systemHeavy
}

/// 같은 좌표 변환을 받는 조각 묶음(SVG의 `<g transform>` 하나).
struct SketchGroup {
    var transform: CGAffineTransform
    var items: [SketchItem] = []
}

/// 사람 한 명(또는 말풍선 하나)의 그림을 모은 것. 좌표는 시안 단위다.
struct BeltSketch {
    private(set) var groups: [SketchGroup] = []
    private var transform = CGAffineTransform.identity

    init() {}

    var itemCount: Int { groups.reduce(0) { $0 + $1.items.count } }

    // MARK: 묶음(SVG `<g transform>`)

    /// SVG `transform="A B"`는 `push(B)` 뒤 `push(A)`가 아니라 `push(A.then(B))`로 적는다. 돌려받은 값으로 `pop` 한다.
    mutating func push(_ local: CGAffineTransform) -> CGAffineTransform {
        let saved = transform
        transform = local.concatenating(transform)
        return saved
    }

    mutating func pop(_ saved: CGAffineTransform) { transform = saved }

    private mutating func append(_ item: SketchItem) {
        if groups.isEmpty || groups[groups.count - 1].transform != transform {
            groups.append(SketchGroup(transform: transform))
        }
        let g = groups.count - 1
        groups[g].items.append(item)
    }

    // MARK: 칠하기

    mutating func fill(_ color: UInt32, opacity: Double = 1, _ build: (inout SketchPath) -> Void) {
        var p = SketchPath()
        build(&p)
        fill(p.path, color, opacity: opacity)
    }

    mutating func fill(_ path: Path, _ color: UInt32, opacity: Double = 1) {
        append(SketchItem(kind: .fill, path: path, color: color, opacity: opacity))
    }

    mutating func stroke(
        _ color: UInt32, width: CGFloat, cap: CGLineCap = .butt, join: CGLineJoin = .miter, opacity: Double = 1,
        _ build: (inout SketchPath) -> Void
    ) {
        var p = SketchPath()
        build(&p)
        append(
            SketchItem(
                kind: .stroke(StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: join)), path: p.path, color: color,
                opacity: opacity))
    }

    mutating func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ color: UInt32, opacity: Double = 1) {
        fill(Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)), color, opacity: opacity)
    }

    mutating func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ color: UInt32, opacity: Double = 1) {
        ellipse(cx, cy, r, r, color, opacity: opacity)
    }

    mutating func rect(
        _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, rx: CGFloat = 0, _ color: UInt32, opacity: Double = 1
    ) {
        fill(Self.roundedRect(x, y, w, h, rx), color, opacity: opacity)
    }

    mutating func strokeRect(
        _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, rx: CGFloat = 0, _ color: UInt32, width: CGFloat
    ) {
        append(
            SketchItem(
                kind: .stroke(StrokeStyle(lineWidth: width)), path: Self.roundedRect(x, y, w, h, rx), color: color, opacity: 1))
    }

    mutating func strokeCircle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ color: UInt32, width: CGFloat) {
        append(
            SketchItem(
                kind: .stroke(StrokeStyle(lineWidth: width)),
                path: Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)), color: color, opacity: 1))
    }

    mutating func text(_ string: String, size: CGFloat, font: SketchFont, at local: CGAffineTransform, _ color: UInt32) {
        append(SketchItem(kind: .text(string, size: size, font: font, local: local), path: Path(), color: color, opacity: 1))
    }

    /// 굵기가 줄어드는 팔다리 한 마디(시안의 `seg`): 사다리꼴과 양 끝의 둥근 마개.
    mutating func seg(
        _ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat, _ wa: CGFloat, _ wb: CGFloat, _ color: UInt32
    ) {
        let dx = bx - ax, dy = by - ay
        var len = (dx * dx + dy * dy).squareRoot()
        if len == 0 { len = 1 }
        let nx = -dy / len, ny = dx / len
        // 사다리꼴과 두 마개를 모두 같은 방향으로 감아 겹친 곳이 비지 않게 한다(0이 아닌 감김 채우기).
        var corners = [
            CGPoint(x: ax + nx * wa / 2, y: ay + ny * wa / 2), CGPoint(x: bx + nx * wb / 2, y: by + ny * wb / 2),
            CGPoint(x: bx - nx * wb / 2, y: by - ny * wb / 2), CGPoint(x: ax - nx * wa / 2, y: ay - ny * wa / 2),
        ]
        var area: CGFloat = 0
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            area += a.x * b.y - b.x * a.y
        }
        if area < 0 { corners.reverse() }
        var p = Path()
        p.addLines(corners)
        p.closeSubpath()
        for (cx, cy, r) in [(ax, ay, wa / 2), (bx, by, wb / 2)] {
            p.move(to: CGPoint(x: cx + r, y: cy))
            p.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: .zero, endAngle: .radians(2 * .pi), clockwise: false)
            p.closeSubpath()
        }
        fill(p, color)
    }

    static func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rx: CGFloat) -> Path {
        let r = max(0, min(rx, w / 2, h / 2))
        let box = CGRect(x: x, y: y, width: w, height: h)
        return r > 0 ? Path(roundedRect: box, cornerRadius: r, style: .circular) : Path(box)
    }

    // MARK: 화면에 칠하기

    /// 모은 조각을 `context`의 지금 좌표계(시안 단위)에 칠한다.
    func render(in context: inout GraphicsContext) {
        for group in groups {
            var c = context
            c.concatenate(group.transform)
            for item in group.items {
                let color = BeltColor.color(item.color, opacity: item.opacity)
                switch item.kind {
                case .fill:
                    c.fill(item.path, with: .color(color))
                case .stroke(let style):
                    c.stroke(item.path, with: .color(color), style: style)
                case .text(let string, let size, let font, let local):
                    var t = c
                    t.concatenate(local)
                    let resolved = t.resolve(
                        Text(string).font(font == .helveticaBold ? .custom("Helvetica-Bold", size: size) : .system(size: size, weight: .heavy))
                            .foregroundColor(color))
                    let box = resolved.measure(in: CGSize(width: 1_000, height: 1_000))
                    let baseline = resolved.firstBaseline(in: box)
                    t.draw(resolved, in: CGRect(x: -box.width / 2, y: -baseline, width: box.width, height: box.height))
                }
            }
        }
    }
}

// MARK: 좌표 변환 줄임말 (SVG `translate`·`scale`·`rotate(a cx cy)`)

enum SVG {
    static func translate(_ x: CGFloat, _ y: CGFloat) -> CGAffineTransform { CGAffineTransform(translationX: x, y: y) }
    static func scale(_ x: CGFloat, _ y: CGFloat) -> CGAffineTransform { CGAffineTransform(scaleX: x, y: y) }

    /// `rotate(deg cx cy)`.
    static func rotate(_ degrees: CGFloat, _ cx: CGFloat = 0, _ cy: CGFloat = 0) -> CGAffineTransform {
        CGAffineTransform(translationX: -cx, y: -cy)
            .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
            .concatenating(CGAffineTransform(translationX: cx, y: cy))
    }

    /// SVG `transform="A B C"`: 점에는 C, B, A 차례로 걸린다.
    static func chain(_ outerToInner: CGAffineTransform...) -> CGAffineTransform {
        outerToInner.reversed().reduce(CGAffineTransform.identity) { $0.concatenating($1) }
    }
}

// MARK: 색

enum BeltColor {
    /// 시안의 `shade(hex, k)`: k<0 어둡게, k>0 밝게.
    static func shade(_ hex: UInt32, _ k: Double) -> UInt32 {
        func f(_ c: UInt32) -> UInt32 {
            let v = Double(c)
            let out = (v + (k < 0 ? v * k : (255 - v) * k)).rounded(.toNearestOrAwayFromZero)
            return UInt32(max(0, min(255, out)))
        }
        return f(hex >> 16 & 255) << 16 | f(hex >> 8 & 255) << 8 | f(hex & 255)
    }

    /// CSS `hsl(h s% l%)` → `0xRRGGBB`(시안의 빛 색).
    static func hsl(_ h: Double, _ s: Double, _ l: Double) -> UInt32 {
        let hue = ((h.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360
        let a = s * min(l, 1 - l)
        func f(_ n: Double) -> UInt32 {
            let k = (n + hue * 12).truncatingRemainder(dividingBy: 12)
            let v = l - a * max(-1, min(k - 3, 9 - k, 1))
            return UInt32(max(0, min(255, (v * 255).rounded())))
        }
        return f(0) << 16 | f(8) << 8 | f(4)
    }

    static func color(_ hex: UInt32, opacity: Double = 1) -> Color {
        Color(
            .sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255,
            opacity: opacity)
    }
}
