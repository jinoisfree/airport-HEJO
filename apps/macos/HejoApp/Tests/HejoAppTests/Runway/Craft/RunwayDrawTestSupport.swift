// 활주로 그림 시험의 공용 도구: 장면 만들기, 빈 바탕에 그려 화소 읽기, 그림 목록 살피기.
import AppKit
import SwiftUI

@testable import HejoApp

// MARK: 장면

enum RunwayDrawFixtures {
    static let width: CGFloat = 860
    static let px = RunwayMetrics.planeX
    static let g = RunwayMetrics.ground

    /// 평소 상태의 장면(기체만, 사람·버스 없음).
    static func idle(_ craft: RunwayCraft, width: CGFloat = width, time: Double = 1.3) -> RunwayScene {
        var scene = RunwayScene(width: width, time: time)
        scene.plane.craft = craft
        scene.plane.beam = craft == .ufo ? 1 : 0
        scene.ground.launchPad = craft == .rocket
        scene.ground.fueling = craft == .rocket ? 1 : 0
        return scene
    }

    static func passenger(_ seed: Int, foot: CGPoint, layer: RunwayFigure.Layer = .ground) -> RunwayFigure {
        var look = PersonLook()
        look.shirt = [0xF26B4E, 0x2F80ED, 0xF2C94C, 0x27AE60][seed % 4]
        look.phase = Double(seed) * 0.17
        return RunwayFigure(look: look, pose: PersonPose(act: .walk, size: 0.9), foot: foot, layer: layer)
    }

    static func robber(_ i: Int, sack: Bool, cap: Bool) -> RunwayFigure {
        var look = PersonLook()
        look.shirt = 0x2B3E9A
        look.pants = 0x15181F
        look.hair = 0x15181F
        look.phase = Double(i) * 0.13
        return RunwayFigure(
            look: look, pose: PersonPose(act: .run, size: 0.86),
            foot: CGPoint(x: px - 66 + 36 + CGFloat(i) * 7.5, y: g + 2 + CGFloat(i % 3) * 1.4),
            robber: RobberGear(sack: sack, cap: cap, armUp: i % 2 == 0))
    }

    static func swat(_ i: Int) -> RunwayFigure {
        var look = PersonLook()
        look.role = .swat(SwatBuild.allCases[i % SwatBuild.allCases.count])
        return RunwayFigure(
            look: look, pose: PersonPose(act: .stand, size: 0.86),
            foot: CGPoint(x: px - 50 + CGFloat(i) * 11, y: g + 3 + CGFloat(i % 3) * 1.3), tilt: 7)
    }

    /// 가장 붐비는 장면: 우주선 이륙 초반, 강도 7명, 특공대 5명, 차량 넷(SUV·순찰차 둘·스쿨버스), 승객 줄, 말풍선, 깃발·편명 빛.
    static func busiest(width: CGFloat = width) -> RunwayScene {
        var scene = idle(.rocket, width: width, time: 7.7)
        scene.phase = .takeoff
        scene.plane.y = -20
        scene.plane.engines = true
        scene.plane.beacon = true
        scene.plane.fire = 0.9
        scene.plane.door = 0
        scene.ground.smoke = 0.6
        scene.ground.crewAway = 1
        scene.ground.fueling = 0
        scene.flag = RunwayFlag(title: "결제 오류 수정", unfurl: 1, flying: true)
        scene.flightCode = "HJ001"
        scene.flightGlow = 1
        scene.bus = RunwayBus(position: CGPoint(x: px + 192, y: g + 2), facing: -1, opacity: 1, doorOpen: true, moving: false)
        var figures: [RunwayFigure] = []
        for i in 0..<12 {
            figures.append(passenger(i, foot: CGPoint(x: px + 105 + CGFloat(i) * 7, y: g + 3 + CGFloat(i % 2))))
        }
        figures.append(passenger(20, foot: CGPoint(x: px + 80, y: g - 10), layer: .stairs))
        figures.append(passenger(21, foot: CGPoint(x: px + 60, y: g - 22), layer: .enteringDoor))
        for i in 0..<7 { figures.append(robber(i, sack: i % 2 == 0, cap: i % 3 == 0)) }
        for i in 0..<5 { figures.append(swat(i)) }
        scene.figures = figures
        scene.vehicles = [
            RunwayVehicle(kind: .schoolBus, x: px - 66, opacity: 1, moving: false, sirenPhase: false),
            RunwayVehicle(kind: .patrolCar, x: px - 164 - 58, opacity: 1, moving: true, sirenPhase: true),
            RunwayVehicle(kind: .patrolCar, x: px - 122 - 58, opacity: 1, moving: true, sirenPhase: false),
            RunwayVehicle(kind: .swatSUV, x: px - 76 - 58, opacity: 1, moving: false, sirenPhase: true),
        ]
        scene.bubbles = [
            RunwayBubble(text: "저거다!", anchor: CGPoint(x: px - 20, y: g - 14), scale: 1),
            RunwayBubble(text: "우리도 데려가!", anchor: CGPoint(x: px - 10, y: g - 22), scale: 1),
            RunwayBubble(text: "거기 서!", anchor: CGPoint(x: px - 60, y: g - 14), scale: 1),
            RunwayBubble(text: "꼼짝 마!", anchor: CGPoint(x: px - 40, y: g - 22), scale: 0.8),
        ]
        return scene
    }
}

// MARK: 화소

/// 8비트 RGBA 화소(원점 왼쪽 위, 미리 곱하지 않은 값으로 읽는다).
struct RunwayPixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]
    let image: CGImage

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        bytes = data
        self.image = image
    }

    func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }

    /// (r, g, b, a) 미리 곱한 값.
    func rgba(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
    }

    /// 칠해진 화소 수(알파가 `threshold`보다 큰 것). `rect`를 주면 그 안만 센다(점 단위가 아니라 화소 단위).
    func paintedCount(in rect: CGRect? = nil, threshold: UInt8 = 2) -> Int {
        let area = clamp(rect)
        var count = 0
        for y in area.minY..<area.maxY {
            for x in area.minX..<area.maxX where alpha(x, y) > threshold { count += 1 }
        }
        return count
    }

    /// 알파 합(빛의 세기 비교용).
    func alphaSum(in rect: CGRect? = nil) -> Int {
        let area = clamp(rect)
        var sum = 0
        for y in area.minY..<area.maxY {
            for x in area.minX..<area.maxX { sum += Int(alpha(x, y)) }
        }
        return sum
    }

    /// 다른 그림과 채널 차이가 `tolerance`를 넘는 화소 수.
    func differingCount(_ other: RunwayPixels, tolerance: Int = 8) -> Int {
        guard width == other.width, height == other.height else { return Int.max }
        var count = 0
        var i = 0
        while i < bytes.count {
            if abs(Int(bytes[i]) - Int(other.bytes[i])) > tolerance || abs(Int(bytes[i + 1]) - Int(other.bytes[i + 1])) > tolerance
                || abs(Int(bytes[i + 2]) - Int(other.bytes[i + 2])) > tolerance
                || abs(Int(bytes[i + 3]) - Int(other.bytes[i + 3])) > tolerance
            {
                count += 1
            }
            i += 4
        }
        return count
    }

    private func clamp(_ rect: CGRect?) -> (minX: Int, minY: Int, maxX: Int, maxY: Int) {
        guard let rect else { return (0, 0, width, height) }
        return (
            max(0, Int(rect.minX)), max(0, Int(rect.minY)), min(width, Int(rect.maxX.rounded(.up))),
            min(height, Int(rect.maxY.rounded(.up)))
        )
    }
}

// MARK: 그리기

@MainActor
enum RunwayDrawRender {
    /// 빈(투명) 바탕에 그린다. `background`를 주면 그 색을 먼저 칠한다.
    static func pixels(
        width: CGFloat = RunwayDrawFixtures.width, height: CGFloat = RunwayMetrics.height, scale: CGFloat = 1,
        background: Color? = nil, _ draw: @escaping (inout GraphicsContext, CGSize) -> Void
    ) -> RunwayPixels? {
        let view = Canvas { context, size in
            if let background { context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background)) }
            draw(&context, size)
        }
        .frame(width: width, height: height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        return RunwayPixels(image)
    }

    /// 장면의 일부만 빈 바탕에 그린다.
    static func scene(
        _ scene: RunwayScene, night: Bool, parts: RunwayDrawParts = .all, scale: CGFloat = 1, background: Bool = false
    ) -> RunwayPixels? {
        let ops = RunwayPainter.drawList(scene: scene, night: night, parts: parts)
        return pixels(
            width: scene.width, scale: scale, background: background ? RunwayPainter.background(night: night) : nil
        ) { context, _ in
            RunwayPainter.render(ops, in: &context)
        }
    }

    /// 화소를 PNG로 저장한다(저장소 밖 /tmp).
    static func save(_ images: [CGImage], gap: Int = 8, to path: String) {
        let width = images.map(\.width).max() ?? 1
        let height = images.reduce(0) { $0 + $1.height } + gap * max(0, images.count - 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        context.setFillColor(CGColor(srgbRed: 0.05, green: 0.08, blue: 0.13, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var top = 0
        for image in images {
            context.draw(image, in: CGRect(x: 0, y: height - top - image.height, width: image.width, height: image.height))
            top += image.height + gap
        }
        guard let combined = context.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: combined)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

// MARK: 그림 목록 살피기

enum RunwayOpInspector {
    /// 묶음을 펼친 목록.
    static func flatten(_ ops: [RunwayOp]) -> [RunwayOp] {
        var out: [RunwayOp] = []
        for op in ops {
            if case .layer(let layer) = op { out.append(contentsOf: flatten(layer.ops)) } else { out.append(op) }
        }
        return out
    }

    static func texts(_ ops: [RunwayOp]) -> [RunwayText] {
        flatten(ops).compactMap { if case .text(let text) = $0 { return text } else { return nil } }
    }

    static func tags(_ ops: [RunwayOp]) -> [RunwayArtTag] {
        flatten(ops).compactMap { op in
            switch op {
            case .fill(_, _, let tag), .stroke(_, _, _, let tag): return tag
            case .text(let text): return text.tag
            default: return nil
            }
        }
    }

    /// 경로·글자의 범위(사람은 발 자리).
    static func bounds(_ op: RunwayOp) -> CGRect? {
        switch op {
        case .fill(let path, _, _), .stroke(let path, _, _, _): return path.boundingRect
        case .text(let text): return CGRect(origin: text.position, size: .zero).applying(text.transform)
        case .pathText(let text):
            return text.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }.applying(text.transform)
        case .person(let request, _): return CGRect(origin: request.foot, size: .zero)
        case .layer: return nil
        }
    }
}
