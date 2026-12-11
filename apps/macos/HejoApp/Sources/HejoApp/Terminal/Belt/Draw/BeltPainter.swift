// 벨트 그림의 진입점. 시안(people-mock.html)의 `person()`과 `draw()`를 SwiftUI `Canvas`로 옮겼다.
import SwiftUI

/// 사람 한 명과 벨트 장면을 SwiftUI `Canvas`에 그린다.
enum BeltPainter {
    /// 사람 한 명을 주어진 자리·크기·자세로 그린다(벨트와 활주로가 함께 쓴다).
    /// 시안의 `translate(x y) rotate(±84·넘어짐) scale(±size size)`와 같다: 넘어지면 보는 쪽으로 고꾸라진다.
    static func drawPerson(_ request: PersonDrawRequest, in context: inout GraphicsContext) {
        guard request.opacity > 0, request.scale > 0 else { return }
        let sketch = personSketch(look: request.look, pose: request.pose, time: request.time)
        var c = context
        c.translateBy(x: request.foot.x, y: request.foot.y)
        if request.pose.fallen > 0 {
            c.rotate(by: .degrees((request.pose.flip ? -1 : 1) * 84 * request.pose.fallen))
        }
        let k = request.scale * request.pose.size
        c.scaleBy(x: request.pose.flip ? -k : k, y: k)
        if request.opacity < 1 {
            // 겹친 조각이 비치지 않게 사람 하나를 통째로 옅게 한다.
            c.opacity = request.opacity
            c.drawLayer { layer in sketch.render(in: &layer) }
        } else {
            sketch.render(in: &c)
        }
    }

    /// 사람 한 명의 그림 조각(시안 단위, 발밑 가운데 원점, 오른쪽을 봄). 그리기 전 단계라 시험에서 따로 잴 수 있다.
    static func personSketch(look: PersonLook, pose: PersonPose, time: Double?) -> BeltSketch {
        var sketch = BeltSketch()
        PersonFigurePainter.draw(BeltFigure(look: look, pose: pose), time: time, into: &sketch)
        return sketch
    }

    /// 벨트 장면 전체(줄무늬, 사람들, 말풍선, 빛, 포승줄)를 그린다. `scale`은 시안 단위 1의 점 수.
    static func draw(scene: BeltScene, in context: inout GraphicsContext, size: CGSize, scale: CGFloat, palette: BeltPalette) {
        guard scale > 0, size.width > 0, size.height > 0 else { return }
        let plan = scenePlan(scene, height: size.height / scale)
        var unit = context
        unit.scaleBy(x: scale, y: scale)
        // 줄무늬: 초당 10씩 아래로 흐르는 옅은 띠.
        for y in plan.stripes {
            unit.fill(Path(CGRect(x: 0, y: y, width: size.width / scale, height: 2)), with: .color(palette.ink.opacity(0.10)))
        }
        for entry in plan.entries {
            switch entry {
            case .person(let index, let sketch, let foot):
                let person = scene.people[index]
                var c = unit
                c.translateBy(x: foot.x, y: foot.y)
                if person.pose.fallen > 0 { c.rotate(by: .degrees((person.pose.flip ? -1 : 1) * 84 * person.pose.fallen)) }
                c.scaleBy(x: person.pose.flip ? -person.pose.size : person.pose.size, y: person.pose.size)
                sketch.render(in: &c)
            case .dust(let center, let g):
                let dots: [(CGFloat, CGFloat, CGFloat)] = [
                    (center.x - 3 - g * 3, center.y - 0.5, 1 + g * 1.5),
                    (center.x + 3 + g * 3, center.y - 1, 0.9 + g * 1.4),
                    (center.x, center.y + 1.2 + g, 0.8 + g * 1.2),
                ]
                var path = Path()
                for (x, y, r) in dots { path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
                unit.fill(path, with: .color(palette.ink.opacity(0.5 * (1 - g))))
            case .bubble(let sketch, let transform):
                var c = unit
                c.concatenate(transform)
                sketch.render(in: &c)
            case .dots(let at):
                var c = unit
                c.translateBy(x: at.x, y: at.y)
                c.fill(BeltSketch.roundedRect(-3, -2.2, 6, 3.2, 1.6), with: .color(.white.opacity(0.95)))
                var dots = Path()
                for x in [-1.4, 0, 1.4] as [CGFloat] { dots.addEllipse(in: CGRect(x: x - 0.45, y: -0.6 - 0.45, width: 0.9, height: 0.9)) }
                c.fill(dots, with: .color(palette.background))
            }
        }
        if let rope = plan.rope {
            unit.stroke(rope, with: .color(BeltColor.color(0xE2BF7E)), style: StrokeStyle(lineWidth: 0.4, lineCap: .round))
        }
        // 위아래 끝이 바탕색으로 사라진다.
        let fade = Gradient(stops: [
            .init(color: palette.background, location: 0),
            .init(color: palette.background.opacity(0), location: 0.07),
            .init(color: palette.background.opacity(0), location: 0.93),
            .init(color: palette.background, location: 1),
        ])
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(fade, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
    }

    // MARK: 장면의 경로 만들기 (화면과 무관, 시험에서 시간을 잰다)

    enum PlanEntry {
        case person(index: Int, sketch: BeltSketch, foot: CGPoint)
        /// 넘어질 때의 먼지: 발밑 자리와 진행 정도.
        case dust(CGPoint, CGFloat)
        case bubble(BeltSketch, CGAffineTransform)
        case dots(CGPoint)
    }

    struct ScenePlan {
        var stripes: [CGFloat] = []
        var entries: [PlanEntry] = []
        var rope: Path?
    }

    /// 장면 하나의 그릴 거리를 시안의 `draw()` 순서대로 만든다(시안 단위). `height`는 보이는 길이.
    static func scenePlan(_ scene: BeltScene, height: CGFloat) -> ScenePlan {
        var plan = ScenePlan()
        let t = scene.time ?? 0
        var offset = CGFloat((t * 10).truncatingRemainder(dividingBy: 12))
        if offset < 0 { offset += 12 }
        var y = -12 + offset
        while y < height {
            plan.stripes.append(y)
            y += 12
        }
        let width = scene.width
        for (index, person) in scene.people.enumerated() {
            let x = person.position.x, py = person.position.y - person.hop, size = person.pose.size
            plan.entries.append(
                .person(index: index, sketch: personSketch(look: person.look, pose: person.pose, time: scene.time), foot: CGPoint(x: x, y: py)))
            if let dust = person.dust { plan.entries.append(.dust(CGPoint(x: x, y: py), CGFloat(min(1, max(0, dust))))) }
            guard let bubble = person.bubble else { continue }
            let k = CGFloat(max(0, min(1, bubble.scale)))
            switch bubble.style {
            case .text(let words, let alert):
                // 말풍선 글: 벨트 안에 머물게 가로 자리를 좁힌다. 넘어진 사람은 낮게 뜬다.
                let bx = max(7, min(width - 7, x)), by = py - (person.pose.fallen > 0 ? 9 : 16 * size)
                plan.entries.append(
                    .bubble(textBubble(words, alert: alert), SVG.chain(SVG.translate(bx, by), SVG.scale(k * 0.8, k * 0.8))))
            case .exclamation:
                plan.entries.append(.bubble(exclamationBubble(), SVG.chain(SVG.translate(x, py - 15.9 * size), SVG.scale(k, k))))
            case .dots:
                // 이야기하는 두 사람 사이(벨트 가운데) 위.
                plan.entries.append(.dots(CGPoint(x: width / 2, y: py - 16.2 * size)))
            }
        }
        if let rope = scene.rope {
            var p = SketchPath()
            p.M(rope.from.x, rope.from.y)
            p.Q((rope.from.x + rope.to.x) / 2, max(rope.from.y, rope.to.y) + 2.2, rope.to.x, rope.to.y)
            plan.rope = p.path
        }
        return plan
    }

    /// 흰 말풍선 글(놀람·넘어짐·검거). `alert`이면 빨간 글.
    static func textBubble(_ words: String, alert: Bool) -> BeltSketch {
        var s = BeltSketch()
        s.fill(0xFFFFFF) {
            $0.M(-6.2, -6.4); $0.h(12.4); $0.corner(8, -6.4, to: 8, -4.6, radius: 1.8); $0.v(3); $0.corner(8, 0.2, to: 6.2, 0.2, radius: 1.8)
            $0.h(-4.6); $0.l(-1.6, 1.9); $0.l(-1.6, -1.9); $0.h(-4.6); $0.corner(-8, 0.2, to: -8, -1.6, radius: 1.8); $0.v(-3)
            $0.corner(-8, -6.4, to: -6.2, -6.4, radius: 1.8); $0.Z()
        }
        s.text(words, size: 3.6, font: .systemHeavy, at: SVG.translate(0, -1.75), alert ? 0xE5484D : 0x1B2130)
        return s
    }

    /// 흰 말풍선 느낌표(뛰는 사람이 스쳤을 때).
    static func exclamationBubble() -> BeltSketch {
        var s = BeltSketch()
        s.fill(0xFFFFFF) {
            $0.M(-2.4, -5.2); $0.h(4.8); $0.corner(3.9, -5.2, to: 3.9, -3.7, radius: 1.5); $0.v(2.6); $0.corner(3.9, 0.4, to: 2.4, 0.4, radius: 1.5)
            $0.h(-1.5); $0.l(-0.9, 1.2); $0.l(-0.9, -1.2); $0.h(-1.5); $0.corner(-3.9, 0.4, to: -3.9, -1.1, radius: 1.5); $0.v(-2.6)
            $0.corner(-3.9, -5.2, to: -2.4, -5.2, radius: 1.5); $0.Z()
        }
        s.rect(-0.42, -4.3, 0.84, 2.4, rx: 0.4, 0xE5484D)
        s.circle(0, -1.05, 0.5, 0xE5484D)
        return s
    }
}
