// 기체 그림 시험(REQ-HV11-21 AC-01·05·06, 22의 깃발·불꽃·화성): 빈 바탕에 그려 화소로 단언한다.
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite struct RunwayCraftDrawTests {
    private typealias F = RunwayDrawFixtures

    /// 기체 다섯이 저녁·낮 모두 비어 있지 않고 서로 다르다.
    @Test func fiveCraftsDrawAndDiffer() throws {
        for night in [true, false] {
            var images: [RunwayPixels] = []
            for craft in RunwayCraft.allCases {
                let image = try #require(RunwayDrawRender.scene(F.idle(craft), night: night, parts: .craft))
                #expect(image.paintedCount() > 1_500, "\(craft) 그림이 비었다 (night=\(night))")
                images.append(image)
            }
            for a in 0..<images.count {
                for b in (a + 1)..<images.count {
                    #expect(images[a].differingCount(images[b]) > 800, "\(a)와 \(b)가 같다 (night=\(night))")
                }
            }
        }
    }

    /// 저녁에는 창에 불이 들어오고 전조등이 앞을 비춘다. 낮에는 전조등 빛이 하나도 없다.
    @Test func nightLightsDayNone() throws {
        let ahead = CGRect(x: F.px + 100, y: F.g - 24, width: 80, height: 18)
        for craft in [RunwayCraft.jet, .jumbo, .prop] {
            var scene = F.idle(craft)
            let night = try #require(RunwayDrawRender.scene(scene, night: true, parts: .craft))
            let day = try #require(RunwayDrawRender.scene(scene, night: false, parts: .craft))
            #expect(night.differingCount(day) > 100, "\(craft) 저녁과 낮이 같다")
            #expect(night.paintedCount(in: ahead) > 500, "\(craft) 저녁 전조등이 없다")
            #expect(day.paintedCount(in: ahead) == 0, "\(craft) 낮에 전조등 빛이 있다")
            #expect(!RunwayOpInspector.tags(RunwayPainter.drawList(scene: scene, night: false)).contains(.headlight))
            #expect(RunwayOpInspector.tags(RunwayPainter.drawList(scene: scene, night: true)).contains(.headlight))
            // 출발 준비(엔진)일 때 저녁 빛이 더 밝다
            scene.plane.engines = true
            let engines = try #require(RunwayDrawRender.scene(scene, night: true, parts: .craft))
            #expect(engines.alphaSum(in: ahead) > night.alphaSum(in: ahead))
        }
    }

    /// 깃발: 주제 이름이 적히고(펴진 정도 0.6 넘으면), 이륙 중에는 꼬리 뒤로 길게 날린다.
    @Test func flagCarriesTitleAndFlies() throws {
        var scene = F.idle(.jet)
        scene.plane.door = 0
        scene.flag = RunwayFlag(title: "", unfurl: 1, flying: false)
        let blank = try #require(RunwayDrawRender.scene(scene, night: true, parts: .craft, scale: 2))
        scene.flag?.title = "결제 오류 수정"
        let titled = try #require(RunwayDrawRender.scene(scene, night: true, parts: .craft, scale: 2))
        #expect(titled.differingCount(blank) > 80, "깃발에 주제 이름이 그려지지 않았다")
        let pathTexts = RunwayOpInspector.flatten(RunwayPainter.drawList(scene: scene, night: true)).compactMap {
            if case .pathText(let text) = $0 { return text.string } else { return nil }
        }
        #expect(pathTexts == ["결제 오류 수정"])
        scene.flag?.unfurl = 0.5
        #expect(
            !RunwayOpInspector.flatten(RunwayPainter.drawList(scene: scene, night: true)).contains {
                if case .pathText = $0 { return true } else { return false }
            }, "덜 펴진 깃발에는 글자가 없다")
        scene.flag = RunwayFlag(title: "결제 오류 수정", unfurl: 1, flying: true)
        let flying = try #require(RunwayDrawRender.scene(scene, night: true, parts: .craft))
        let tailRegion = CGRect(x: F.px - 230, y: F.g - 80, width: 50, height: 30)
        #expect(flying.paintedCount(in: tailRegion) > 100, "이륙 중 깃발이 꼬리 뒤로 길게 날리지 않는다")
        #expect(titled.paintedCount(in: tailRegion.applying(CGAffineTransform(scaleX: 2, y: 2))) == 0)
    }

    /// 우주선 불꽃·연기, UFO 빛기둥·빛무리가 세기에 따라 그려진다.
    @Test func rocketFireAndUfoBeam() throws {
        var rocket = F.idle(.rocket)
        let calm = try #require(RunwayDrawRender.scene(rocket, night: true, parts: .craft))
        rocket.plane.fire = 1
        let fire = try #require(RunwayDrawRender.scene(rocket, night: true, parts: .craft))
        let below = CGRect(x: F.px + 15, y: F.g - 9, width: 66, height: 18)
        #expect(fire.alphaSum(in: below) > calm.alphaSum(in: below) + 20_000, "불꽃이 없다")
        rocket.phase = .takeoff
        rocket.ground.smoke = 0.5
        let smoke = try #require(RunwayDrawRender.scene(rocket, night: true, parts: .craft))
        #expect(smoke.differingCount(fire) > 300, "연기가 없다")

        var ufo = F.idle(.ufo)
        ufo.plane.beam = 0
        let dark = try #require(RunwayDrawRender.scene(ufo, night: true, parts: .craft))
        ufo.plane.beam = 1
        let beam = try #require(RunwayDrawRender.scene(ufo, night: true, parts: .craft))
        let column = CGRect(x: F.px + 50, y: F.g - 2, width: 40, height: 6)
        #expect(beam.alphaSum(in: column) > dark.alphaSum(in: column) + 2_000, "빛기둥이 없다")
        ufo.plane.engines = true
        let glow = try #require(RunwayDrawRender.scene(ufo, night: true, parts: .craft))
        #expect(glow.differingCount(beam) > 300, "엔진 빛무리가 없다")
    }

    /// 멀리 간 모습은 작고 화성 쪽에 있다. 화성과 별은 칸 오른쪽 끝에서 잡히고 글자가 없다.
    @Test func farViewTowardMars() throws {
        for width in [CGFloat(600), 860, 1200] {
            var scene = F.idle(.rocket, width: width)
            scene.phase = .takeoff
            scene.ground.launchPad = false
            scene.plane.far = 0.9
            scene.mars = 1
            let image = try #require(RunwayDrawRender.scene(scene, night: true, parts: [.craft, .sky]))
            let mars = RunwaySkyArt.marsCenter(width: width)
            #expect(mars.x == width - 74)
            let (r, g, b, a) = image.rgba(Int(mars.x), Int(mars.y))
            #expect(a > 200 && r > g + 60 && r > b + 60, "화성이 빨갛지 않다 (width=\(width))")
            let craftOnly = try #require(RunwayDrawRender.scene(scene, night: true, parts: .craft))
            #expect(craftOnly.paintedCount() > 20 && craftOnly.paintedCount() < 1_500, "멀리 간 모습이 작지 않다")
            #expect(craftOnly.paintedCount(in: CGRect(x: 0, y: 0, width: width / 2, height: 128)) == 0, "멀리 간 모습이 화성 쪽에 있지 않다")
            let marsTexts = RunwayOpInspector.texts(RunwayPainter.drawList(scene: scene, night: true, parts: .sky))
            #expect(marsTexts.isEmpty, "화성에 글자가 있다")
        }
        var hidden = F.idle(.jet)
        hidden.mars = 0
        #expect(!RunwayOpInspector.tags(RunwayPainter.drawList(scene: hidden, night: true)).contains(.mars))
    }

    /// 기체의 자리: 시작점은 너비와 관계없이 같고, 기울기·바퀴 접기·문이 그림을 바꾼다.
    @Test func poseChangesDrawing() throws {
        let base = try #require(RunwayDrawRender.scene(F.idle(.jet), night: false, parts: .craft))
        let wide = try #require(RunwayDrawRender.scene(F.idle(.jet, width: 1200), night: false, parts: .craft))
        #expect(base.paintedCount() == wide.paintedCount(in: CGRect(x: 0, y: 0, width: 860, height: 128)))
        var scene = F.idle(.jet)
        scene.plane.rotation = -13
        scene.plane.y = -40
        scene.plane.gearUp = 1
        let lifted = try #require(RunwayDrawRender.scene(scene, night: false, parts: .craft))
        #expect(lifted.differingCount(base) > 1_000)
        scene = F.idle(.jet)
        scene.plane.door = 0
        let closed = try #require(RunwayDrawRender.scene(scene, night: false, parts: .craft))
        let door = CGRect(x: F.px + 58, y: F.g - 36, width: 7, height: 13)
        #expect(closed.differingCount(base) > 40 && base.paintedCount(in: door) > 0)
    }

    /// 시안의 `<g opacity>`처럼 묶음 전체를 한 번에 투명하게 합성한다(겹친 곳이 더 진해지지 않는다).
    @Test func groupOpacityCompositesOnce() throws {
        var recorder = RunwayRecorder()
        recorder.group(opacity: 0.5) { r in
            r.fill(.runwayRect(10, 10, 40, 40), 0xFFFFFF)
            r.fill(.runwayRect(30, 30, 40, 40), 0xFFFFFF)
        }
        let ops = recorder.ops
        let image = try #require(RunwayDrawRender.pixels(width: 100, height: 100) { context, _ in
            RunwayPainter.render(ops, in: &context)
        })
        #expect(abs(Int(image.alpha(20, 20)) - 128) <= 3)
        #expect(abs(Int(image.alpha(40, 40)) - 128) <= 3)
    }
}
