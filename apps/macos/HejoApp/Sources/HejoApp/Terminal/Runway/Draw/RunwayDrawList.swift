// 활주로 그림을 '그릴 것 목록'으로 먼저 만들고(경로 만들기), 그 목록을 `GraphicsContext`에 옮긴다(그리기).
// 경로 만들기는 화면 없이 돌 수 있어서 성능을 재고 무엇이 그려지는지를 시험할 수 있다.
import SwiftUI

/// 0xRRGGBB와 불투명도.
struct RunwayColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(_ hex: UInt32, _ alpha: Double = 1) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
        self.alpha = alpha
    }

    func opacity(_ value: Double) -> RunwayColor {
        var copy = self
        copy.alpha *= max(0, min(1, value))
        return copy
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    /// 시안의 `shade`: k<0이면 어둡게, k>0이면 밝게.
    static func shade(_ hex: UInt32, _ k: Double) -> UInt32 {
        func channel(_ c: UInt32) -> UInt32 {
            let v = Double(c)
            let shaded = k < 0 ? v + v * k : v + (255 - v) * k
            return UInt32(max(0, min(255, shaded.rounded())))
        }
        return channel((hex >> 16) & 0xFF) << 16 | channel((hex >> 8) & 0xFF) << 8 | channel(hex & 0xFF)
    }
}

/// 시험이 찾는 표시(무엇을 그린 것인지).
enum RunwayArtTag: Equatable {
    /// 전조등·앞을 비추는 빛(저녁에만).
    case headlight
    /// 바닥의 편명 빛.
    case flightGlow
    /// 깃발.
    case flag
    /// 화성과 별.
    case mars
}

/// 글자 한 줄(시안의 `<text>`). `position`은 기준선 위의 점이다.
struct RunwayText {
    enum Face { case system, mono, helvetica }
    var string: String
    var position: CGPoint
    var size: CGFloat
    var weight: Font.Weight
    var face: Face
    var color: RunwayColor
    var centered: Bool
    var tracking: CGFloat = 0
    var transform: CGAffineTransform = .identity
    var tag: RunwayArtTag?
}

/// 경로를 따라 쓰는 글자(깃발의 주제 이름, 시안의 `<textPath>`).
struct RunwayPathText {
    var string: String
    /// 글자가 놓일 선(왼쪽 끝부터).
    var points: [CGPoint]
    var startOffset: CGFloat
    var size: CGFloat
    var color: RunwayColor
    var transform: CGAffineTransform
}

/// 묶음(시안의 `<g opacity>`·`clip-path`·`filter`). 묶음 전체를 한 겹으로 합성한다.
struct RunwayLayer {
    var opacity: Double
    var clip: Path?
    var blur: CGFloat?
    var ops: [RunwayOp]
}

/// 그릴 것 하나.
enum RunwayOp {
    case fill(Path, RunwayColor, RunwayArtTag?)
    case stroke(Path, RunwayColor, StrokeStyle, RunwayArtTag?)
    case text(RunwayText)
    case pathText(RunwayPathText)
    /// 사람 한 명(그림은 `BeltPainter.drawPerson`). 변환은 몸 전체의 기울기.
    case person(PersonDrawRequest, CGAffineTransform)
    case layer(RunwayLayer)
}

/// 그릴 것 목록을 모은다. 시안의 `transform`은 `with`로 겹친다(경로는 만들 때 바로 옮겨 둔다).
struct RunwayRecorder {
    private(set) var ops: [RunwayOp] = []
    var transform: CGAffineTransform = .identity
    var tag: RunwayArtTag?

    init(transform: CGAffineTransform = .identity) {
        self.transform = transform
        ops.reserveCapacity(64)
    }

    // MARK: 변환

    /// 시안의 `translate(x y)`.
    static func translate(_ x: CGFloat, _ y: CGFloat) -> CGAffineTransform { CGAffineTransform(translationX: x, y: y) }

    /// 시안의 `scale(sx sy)`.
    static func scale(_ sx: CGFloat, _ sy: CGFloat) -> CGAffineTransform { CGAffineTransform(scaleX: sx, y: sy) }

    /// 시안의 `rotate(도 cx cy)`.
    static func rotate(_ degrees: Double, _ cx: CGFloat = 0, _ cy: CGFloat = 0) -> CGAffineTransform {
        CGAffineTransform(translationX: -cx, y: -cy)
            .concatenating(CGAffineTransform(rotationAngle: CGFloat(degrees * .pi / 180)))
            .concatenating(CGAffineTransform(translationX: cx, y: cy))
    }

    /// 시안의 `transform="a b c"`처럼 왼쪽부터 적은 변환을 하나로 합친다(점에는 오른쪽 것부터 적용된다).
    static func chain(_ parts: CGAffineTransform...) -> CGAffineTransform {
        parts.reversed().reduce(CGAffineTransform.identity) { $0.concatenating($1) }
    }

    /// 지역 변환을 얹어 `body`를 그린다.
    mutating func with(_ local: CGAffineTransform, _ body: (inout RunwayRecorder) -> Void) {
        let saved = transform
        transform = local.concatenating(transform)
        body(&self)
        transform = saved
    }

    /// 묶음. 불투명도가 1이고 자르기·흐림이 없으면 그냥 이어 그린다.
    mutating func group(
        opacity: Double = 1, clip: Path? = nil, blur: CGFloat? = nil, _ body: (inout RunwayRecorder) -> Void
    ) {
        let alpha = max(0, min(1, opacity))
        if alpha <= 0 { return }
        if alpha >= 1, clip == nil, blur == nil {
            body(&self)
            return
        }
        var inner = RunwayRecorder(transform: transform)
        inner.tag = tag
        body(&inner)
        if inner.ops.isEmpty { return }
        ops.append(.layer(RunwayLayer(opacity: alpha, clip: clip?.applying(transform), blur: blur, ops: inner.ops)))
    }

    /// 표시를 달아 `body`를 그린다.
    mutating func tagged(_ tag: RunwayArtTag, _ body: (inout RunwayRecorder) -> Void) {
        let saved = self.tag
        self.tag = tag
        body(&self)
        self.tag = saved
    }

    // MARK: 그리기

    mutating func fill(_ path: Path, _ hex: UInt32, _ opacity: Double = 1) {
        guard opacity > 0 else { return }
        ops.append(.fill(path.applying(transform), RunwayColor(hex, min(1, opacity)), tag))
    }

    mutating func fill(_ svg: String, _ hex: UInt32, _ opacity: Double = 1) {
        fill(RunwaySVGPath.cached(svg), hex, opacity)
    }

    mutating func stroke(
        _ path: Path, _ hex: UInt32, width: CGFloat, opacity: Double = 1, cap: CGLineCap = .butt,
        join: CGLineJoin = .miter
    ) {
        guard opacity > 0 else { return }
        ops.append(
            .stroke(
                path.applying(transform), RunwayColor(hex, min(1, opacity)),
                StrokeStyle(lineWidth: width * scaleFactor, lineCap: cap, lineJoin: join), tag))
    }

    mutating func stroke(
        _ svg: String, _ hex: UInt32, width: CGFloat, opacity: Double = 1, cap: CGLineCap = .butt,
        join: CGLineJoin = .miter
    ) {
        stroke(RunwaySVGPath.cached(svg), hex, width: width, opacity: opacity, cap: cap, join: join)
    }

    mutating func text(
        _ string: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: Font.Weight, face: RunwayText.Face,
        color: UInt32, opacity: Double = 1, centered: Bool, tracking: CGFloat = 0
    ) {
        guard opacity > 0, !string.isEmpty else { return }
        ops.append(
            .text(
                RunwayText(
                    string: string, position: CGPoint(x: x, y: y), size: size, weight: weight, face: face,
                    color: RunwayColor(color, min(1, opacity)), centered: centered, tracking: tracking,
                    transform: transform, tag: tag)))
    }

    mutating func pathText(
        _ string: String, points: [CGPoint], startOffset: CGFloat, size: CGFloat, color: UInt32
    ) {
        guard !string.isEmpty, points.count > 1 else { return }
        ops.append(
            .pathText(
                RunwayPathText(
                    string: string, points: points, startOffset: startOffset, size: size, color: RunwayColor(color),
                    transform: transform)))
    }

    mutating func person(_ request: PersonDrawRequest) {
        guard request.opacity > 0 else { return }
        ops.append(.person(request, transform))
    }

    /// 지금 변환의 배율(선 굵기를 변환과 함께 줄이고 늘린다).
    private var scaleFactor: CGFloat {
        let t = transform
        return sqrt(abs(t.a * t.d - t.b * t.c))
    }
}

// MARK: 목록을 화면에 옮기기

enum RunwayOpRenderer {
    static func render(_ ops: [RunwayOp], in context: inout GraphicsContext) {
        for op in ops {
            switch op {
            case .fill(let path, let color, _):
                context.fill(path, with: .color(color.color))
            case .stroke(let path, let color, let style, _):
                context.stroke(path, with: .color(color.color), style: style)
            case .text(let text):
                draw(text, in: &context)
            case .pathText(let text):
                draw(text, in: &context)
            case .person(let request, let transform):
                if transform.isIdentity {
                    BeltPainter.drawPerson(request, in: &context)
                } else {
                    var local = context
                    local.concatenate(transform)
                    BeltPainter.drawPerson(request, in: &local)
                }
            case .layer(let layer):
                var outer = context
                outer.opacity *= layer.opacity
                if let blur = layer.blur { outer.addFilter(.blur(radius: blur)) }
                if let clip = layer.clip { outer.clip(to: clip) }
                outer.drawLayer { inner in render(layer.ops, in: &inner) }
            }
        }
    }

    private static func font(_ face: RunwayText.Face, size: CGFloat, weight: Font.Weight) -> Font {
        switch face {
        case .system: return .system(size: size, weight: weight)
        case .mono: return .system(size: size, weight: weight, design: .monospaced)
        case .helvetica: return .custom(weight == .regular ? "Helvetica" : "Helvetica-Bold", fixedSize: size)
        }
    }

    private static func draw(_ text: RunwayText, in context: inout GraphicsContext) {
        var local = context
        if !text.transform.isIdentity { local.concatenate(text.transform) }
        var resolved = local.resolve(
            Text(text.string).font(font(text.face, size: text.size, weight: text.weight)).tracking(text.tracking)
                .foregroundColor(text.color.color))
        let size = resolved.measure(in: CGSize(width: 10_000, height: 1_000))
        let baseline = resolved.firstBaseline(in: size)
        // SVG의 가운데 맞춤은 마지막 글자 뒤 자간을 빼고 잰다.
        let x = text.centered ? text.position.x - (size.width - text.tracking) / 2 : text.position.x
        resolved.shading = .color(text.color.color)
        local.draw(resolved, in: CGRect(x: x, y: text.position.y - baseline, width: size.width, height: size.height))
    }

    /// 시안의 `<textPath>`: 글자마다 선 위의 자리와 기울기를 잡아 놓는다. 선을 넘는 글자는 그리지 않는다.
    private static func draw(_ text: RunwayPathText, in context: inout GraphicsContext) {
        var local = context
        if !text.transform.isIdentity { local.concatenate(text.transform) }
        let points = text.points
        var lengths: [CGFloat] = [0]
        for i in 1..<points.count {
            lengths.append(lengths[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y))
        }
        let total = lengths.last ?? 0
        func place(_ distance: CGFloat) -> (CGPoint, CGFloat) {
            var i = 1
            while i < points.count - 1, lengths[i] < distance { i += 1 }
            let a = points[i - 1], b = points[i]
            let span = max(0.0001, lengths[i] - lengths[i - 1])
            let u = (distance - lengths[i - 1]) / span
            return (CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u), atan2(b.y - a.y, b.x - a.x))
        }
        var cursor = text.startOffset
        let font = Font.system(size: text.size, weight: .bold)
        for character in text.string {
            var resolved = local.resolve(Text(String(character)).font(font).foregroundColor(text.color.color))
            resolved.shading = .color(text.color.color)
            let size = resolved.measure(in: CGSize(width: 1_000, height: 1_000))
            let middle = cursor + size.width / 2
            if middle > total { break }
            let (point, angle) = place(middle)
            let baseline = resolved.firstBaseline(in: size)
            var glyph = local
            glyph.translateBy(x: point.x, y: point.y)
            glyph.rotate(by: .radians(Double(angle)))
            glyph.draw(resolved, in: CGRect(x: -size.width / 2, y: -baseline, width: size.width, height: size.height))
            cursor += size.width
        }
    }
}
