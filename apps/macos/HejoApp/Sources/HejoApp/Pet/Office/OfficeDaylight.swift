import SwiftUI
import HejoCore

struct OfficeDaylight {
    let hour: Double
    let seconds: Double
    let reduced: Bool

    init(date: Date, reduced: Bool) {
        let time = date.timeIntervalSince1970
        hour = ((time / 3600 + 9).truncatingRemainder(dividingBy: 24) + 24)
            .truncatingRemainder(dividingBy: 24)
        seconds = reduced ? 0 : time
        self.reduced = reduced
    }

    var coffee: Int { Int(min(16, ((hour + 19).truncatingRemainder(dividingBy: 24)) * 16 / 18)) }
    var snack: Bool { hour >= 20 || hour < 3 }
    var darkness: Double {
        let evening = hour < 12 ? hour + 24 : hour
        return min(1, max(0, min(evening - 17, 31 - evening) / 2))
    }
    var predawn: Double {
        if hour >= 23 { return hour - 23 }
        return min(1, max(0, 6 - hour))
    }
    var lights: Double { min(1, max(0, (darkness - 0.42) * 6)) }

    static func flightName(roll: Int) -> String {
        switch roll {
        case 0...3: return "ufo"
        case 4...7: return "ship"
        default: return ["side", "land", "take"][roll % 3]
        }
    }

    // 한 구간에 한 번만 결정한다. 다시 그릴 때마다 기체가 바뀌지 않는다.
    static let seed = Int.random(in: 0..<100_000)
    var flight: (name: String, progress: Double)? {
        guard !reduced else { return nil }
        let slot = Int(floor(seconds / 75))
        var random = Hasher()
        random.combine(slot)
        random.combine(Self.seed)
        let value = random.finalize() & Int.max
        let progress = (seconds - Double(slot) * 75 - Double(value % 48)) / 12
        guard (0..<1).contains(progress) else { return nil }
        let roll = value / 48 % 100
        return (Self.flightName(roll: roll), progress)
    }
}

@MainActor
struct OfficeScenery: View {
    let image: NSImage
    let pose: OfficeMotion
    let date: Date
    let reduced: Bool
    let visibleHeight: CGFloat
    var sprites: [String: Image]? = nil
    /// 앞 층 그림(`OfficeAtlas.foreground`, 432×309 투명). 창 영역 위 펫 행동(날파리·짜증 풍선)이라
    /// 배경 효과를 모두 그린 뒤 맨 마지막에 그리고, 방 전체 남색만 같은 양으로 입힌다(창밖 노을·밤 색·하늘은 입히지 않는다).
    var foreground: NSImage? = nil

    static let names = ["sky", "window-work", "window-idle", "window-glasses",
                        "cloud", "sun", "panel0", "panel1", "ramen", "take", "land", "side", "ship", "ufo"]
        + (0...16).map { "cup\($0)" }
    static let art: [String: Image] = {
        var images = [String: Image]()
        for name in names {
            if let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Pet/Daylight"),
               let sprite = NSImage(contentsOf: url) {
                images[name] = Image(nsImage: sprite)
            }
        }
        return images
    }()

    var body: some View {
        let state = OfficeDaylight(date: ServerDisplayClock.adjusted(date), reduced: reduced)
        let sprites = self.sprites ?? Self.art
        let window = pose == .work || pose == .glasses ? "window-" + pose.rawValue : "window-idle"
        let height = visibleHeight
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .overlay {
                if Self.names.allSatisfy({ sprites[$0] != nil }),
                   let mask = sprites[window], let sky = sprites["sky"] {
                    effects(state, sprites: sprites, mask: mask, sky: sky, height: height)
                        .allowsHitTesting(false)
                } else if let foreground {
                    // 효과 스프라이트가 없으면 효과 없이 바탕 그림만 보인다. 앞 층은 바탕 그림에도 들어 있는 픽셀이라
                    // 그 위에 그대로 얹어도 결과가 같다(남색도 바탕에 입히지 않았으니 앞 층에도 입히지 않는다).
                    Image(nsImage: foreground)
                        .resizable()
                        .interpolation(.high)
                        .allowsHitTesting(false)
                }
            }
    }

    /// 방 전체 남색의 양. 방(바탕 그림 전체)과 앞 층에 같은 양으로 입힌다.
    static func roomTint(_ state: OfficeDaylight) -> Double {
        state.darkness * (0.30 - 0.22 * state.lights)
    }

    private func effects(_ state: OfficeDaylight, sprites: [String: Image], mask: Image, sky: Image,
                         height: CGFloat) -> some View {
        Canvas { context, size in
            let bounds = CGRect(x: 0, y: 0, width: 432, height: 309)
            context.scaleBy(x: size.width / 432, y: size.height / 309)
            let tint = Color.indigo.opacity(Self.roomTint(state))
            context.fill(Path(bounds), with: .color(tint))
            let top = max(0, 309 - height * 309 / size.height)
            let dark = state.darkness
            let h = state.hour
            let time = state.seconds
            let dusk = max(0, 1 - abs(h - 18) / 1.7)
            let dawn = max(0, 1 - abs(h - 6) / 1.7)
            let warmth = max(dawn, dusk)
            var outside = context
            outside.clipToLayer { $0.draw(mask, in: bounds) }
            outside.fill(Path(bounds), with: .color(.orange.opacity(warmth * 0.23)))
            outside.fill(Path(bounds), with: .color(Color(red: 0.02, green: 0.06, blue: 0.23).opacity(dark * 0.73)))
            var air = outside
            air.clipToLayer { $0.draw(sky, in: bounds) }
            func gradient(_ colors: [Color], opacity: Double) {
                var layer = air
                layer.opacity = opacity
                layer.fill(Path(bounds), with: .linearGradient(Gradient(colors: colors),
                    startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: 125)))
            }
            gradient([Color(red: 0.45, green: 0.78, blue: 1), Color(red: 0.64, green: 0.85, blue: 1), .white], opacity: 1)
            gradient([.indigo, .orange, .yellow], opacity: dusk)
            gradient([.blue, Color(red: 1, green: 0.73, blue: 0.59), .yellow], opacity: dawn)
            gradient([Color(red: 0.03, green: 0.06, blue: 0.2), .indigo], opacity: dark * (1 - warmth * 0.64))
            gradient([.black, Color(red: 0.06, green: 0.13, blue: 0.27)], opacity: state.predawn * 0.76)
            func stamp(_ name: String, _ c: GraphicsContext, _ x: Double, _ y: Double,
                       _ w: Double, _ height: Double, _ opacity: Double = 1, angle: Double = 0) {
                guard let sprite = sprites[name], opacity > 0 else { return }
                var layer = c
                layer.opacity = opacity
                layer.translateBy(x: x, y: y)
                layer.rotate(by: .radians(angle))
                layer.draw(sprite, in: CGRect(x: -w/2, y: -height/2, width: w, height: height))
            }
            func dot(_ c: GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ color: Color) {
                c.fill(Path(ellipseIn: CGRect(x: x-r, y: y-r, width: r*2, height: r*2)), with: .color(color))
            }
            if dark > 0 {
                let starlight = dark * (1 - warmth)
                for i in 0..<46 {
                    let x = Double(i * 137 % 432), y = Double(i * i * 17 % 101 + 12)
                    dot(air, x, y, 0.95, .white.opacity(starlight * (0.7 + 0.28 * sin(time + x))))
                }
                let moon = CGPoint(x: 344, y: top + 34)
                var crescent = Path(ellipseIn: CGRect(x: moon.x-12, y: moon.y-12, width: 24, height: 24))
                crescent = crescent.subtracting(Path(ellipseIn: CGRect(x: moon.x-17, y: moon.y-16, width: 22, height: 22)))
                air.fill(crescent, with: .color(.yellow.opacity(starlight)))
                for i in 0..<10 {
                    let f = pow(Double(i)/10, 1.75)
                    for x in [236 + 28*f, 257 + 128*f] {
                        dot(outside, x, 135 + 68*f, 3+f, .orange.opacity(0.36 * dark))
                        dot(outside, x, 135 + 68*f, 1+f, .yellow.opacity(dark))
                    }
                }
            }
            if warmth > 0 {
                let y = 90 + (h < 12 ? 6-h : h-18) * 43
                stamp("sun", air, h < 12 ? 202 : 281, y, 62, 62, min(1, warmth * 2))
            }
            for i in 0..<4 {
                let x = (time * 0.7 + Double(i*135)).truncatingRemainder(dividingBy: 540) - 54
                stamp("cloud", air, x, top + Double([33, 58, 25, 49][i]), 73, 36, 0.9 - dark * 0.76)
            }
            if let (name, q) = state.flight {
                let z = max(0, (q - 0.55) / 0.45)
                switch name {
                case "side": stamp(name, outside, 540*q-54, top+58-29*q, 86, 52, angle: -0.12)
                case "take":
                    let k = 1.25 - q
                    stamp(name, outside, 325-78*min(1,q/0.55), 236-108*min(1,q/0.55)-170*z*z, 100*k, 60*k)
                case "land":
                    let k = 0.28+q
                    stamp(name, outside, 197+50*min(1,q/0.55)+91*z, -30+158*min(1,q/0.55)+105*z, 100*k, 60*k)
                case "ufo":
                    stamp(name, outside, 490-240*min(1,q/0.4)+90*z*z, top+40+5*sin(q*24)+(193-top)*z*z, 77, 46)
                default:
                    stamp(name, outside, 250+92*max(0,1-q*3)+230*z, 225-91*min(1,q*3)-167*z, 75, 45, angle: -0.92)
                }
            }
            stamp("panel0", context, 216, top+8.5, 432, 17)
            stamp("panel1", context, 216, top+8.5, 432, 17, state.lights)
            stamp("cup\(state.coffee)", context, 44, 271.5, 38, 55)
            if state.snack {
                stamp("ramen", context, 88.5, 271.5, 53, 63)
                for i in 0..<3 {
                    var steam = Path()
                    for j in 0...16 {
                        let x = 78 + Double(i*6) + 2*sin(time*2 + Double(j)*0.32 + Double(i))
                        let p = CGPoint(x: x, y: Double(259-j))
                        if j == 0 { steam.move(to: p) } else { steam.addLine(to: p) }
                    }
                    context.stroke(steam, with: .color(.white.opacity(0.78)), lineWidth: 1.6)
                }
            }
            // 앞 층은 맨 마지막: 하늘·창밖 색·구름·비행기·해달·별에 덮이지 않고, 방 남색만 앞 층 알파 안에 같은 양으로 입힌다.
            if let foreground {
                let layer = Image(nsImage: foreground).interpolation(.high)
                context.draw(layer, in: bounds)
                var room = context
                room.clipToLayer { $0.draw(layer, in: bounds) }
                room.fill(Path(bounds), with: .color(tint))
            }
        }
    }
}
