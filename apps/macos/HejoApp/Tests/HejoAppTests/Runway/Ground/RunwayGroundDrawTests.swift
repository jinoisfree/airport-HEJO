// 땅 그림 시험(REQ-HV11-21 AC-02·06·07·08, 22.AC-02의 편명 빛, 23의 차량·강도·말풍선, 24.AC-02의 그림 경로 부담).
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite struct RunwayGroundDrawTests {
    private typealias F = RunwayDrawFixtures

    private static func busScene(night: Bool = true) -> RunwayScene {
        var scene = F.idle(.jet)
        scene.bus = RunwayBus(position: CGPoint(x: F.px + 192, y: F.g + 2), facing: -1, opacity: 1, doorOpen: true, moving: false)
        return scene
    }

    private static func vehicleScene(_ kind: RunwayVehicle.Kind) -> RunwayScene {
        var scene = F.idle(.rocket)
        scene.vehicles = [RunwayVehicle(kind: kind, x: 120, opacity: 1, moving: false, sirenPhase: true)]
        return scene
    }

    private static func alienScene() -> RunwayScene {
        var scene = F.idle(.ufo)
        scene.aliens = (0..<4).map { i in
            RunwayAlien(
                index: i, position: CGPoint(x: F.px + [24, 40, 112, 128][i], y: F.g + 3), opacity: 1, scale: 1, boardingGlow: 0)
        }
        return scene
    }

    /// 버스·계단차·발사탑·외계인·경찰차 둘·스쿨버스가 각각 비어 있지 않고 서로 다르다.
    @Test func groundPiecesDrawAndDiffer() throws {
        let pieces: [(String, RunwayScene, RunwayDrawParts)] = [
            ("버스", Self.busScene(), .bus),
            ("계단차", F.idle(.jet), .equipment),
            ("발사탑", F.idle(.rocket), .equipment),
            ("외계인", Self.alienScene(), .aliens),
            ("SUV", Self.vehicleScene(.swatSUV), .vehicles),
            ("순찰차", Self.vehicleScene(.patrolCar), .vehicles),
            ("스쿨버스", Self.vehicleScene(.schoolBus), .vehicles),
        ]
        var images: [(String, RunwayPixels)] = []
        for (name, scene, parts) in pieces {
            let image = try #require(RunwayDrawRender.scene(scene, night: true, parts: parts))
            #expect(image.paintedCount() > 150, "\(name) 그림이 비었다")
            images.append((name, image))
        }
        for a in 0..<images.count {
            for b in (a + 1)..<images.count {
                #expect(images[a].1.differingCount(images[b].1) > 100, "\(images[a].0)와 \(images[b].0)가 같다")
            }
        }
        // UFO는 계단차가 없다
        var ufo = F.idle(.ufo)
        ufo.ground.crewAway = 1
        let noStairs = try #require(RunwayDrawRender.scene(ufo, night: true, parts: .equipment))
        #expect(noStairs.paintedCount() == 0)
    }

    /// 저녁에는 버스·경찰차·스쿨버스가 전조등을 켜고 창에 불이 들어온다. 낮에는 전조등 빛이 없다.
    @Test func vehiclesNightAndDay() throws {
        let cases: [(RunwayScene, RunwayDrawParts, CGRect)] = [
            (Self.busScene(), .bus, CGRect(x: F.px + 192 - 80, y: F.g - 12, width: 50, height: 12)),
            (Self.vehicleScene(.swatSUV), .vehicles, CGRect(x: 120 + 30, y: F.g - 9, width: 45, height: 12)),
            (Self.vehicleScene(.patrolCar), .vehicles, CGRect(x: 120 + 25, y: F.g - 6, width: 40, height: 10)),
            (Self.vehicleScene(.schoolBus), .vehicles, CGRect(x: 120 + 35, y: F.g - 9, width: 45, height: 12)),
        ]
        for (scene, parts, ahead) in cases {
            let night = try #require(RunwayDrawRender.scene(scene, night: true, parts: parts))
            let day = try #require(RunwayDrawRender.scene(scene, night: false, parts: parts))
            #expect(night.differingCount(day) > 30, "저녁과 낮이 같다: \(parts)")
            #expect(night.paintedCount(in: ahead) > 100, "저녁 전조등이 없다: \(parts)")
            #expect(day.paintedCount(in: ahead) == 0, "낮에 전조등 빛이 있다: \(parts)")
        }
        let busiest = F.busiest()
        #expect(!RunwayOpInspector.tags(RunwayPainter.drawList(scene: busiest, night: false)).contains(.headlight))
        #expect(RunwayOpInspector.tags(RunwayPainter.drawList(scene: busiest, night: true)).contains(.headlight))
    }

    /// 저녁 장면과 낮 장면 전체가 서로 다르다(바닥색, 창 불빛).
    @Test func wholeSceneNightAndDayDiffer() throws {
        let scene = Self.busScene()
        let night = try #require(RunwayDrawRender.scene(scene, night: true, background: true))
        let day = try #require(RunwayDrawRender.scene(scene, night: false, background: true))
        #expect(night.differingCount(day) > 20_000)
    }

    /// 가장자리 등이 시간과 자리에 따라 왼쪽에서 오른쪽으로 차례로 깜박인다.
    @Test func edgeLightsSweepLeftToRight() throws {
        // 같은 때 자리마다 밝기가 다르고, 밝은 자리가 시간이 지나면 오른쪽으로 간다
        let t0 = 0.5
        let brightest0 = (0..<30).max { RunwayFloorArt.edgeBrightness(index: $0, time: t0) < RunwayFloorArt.edgeBrightness(index: $1, time: t0) }!
        let brightest1 = (brightest0..<(brightest0 + 12)).max {
            RunwayFloorArt.edgeBrightness(index: $0, time: t0 + 0.1) < RunwayFloorArt.edgeBrightness(index: $1, time: t0 + 0.1)
        }!
        #expect(brightest1 > brightest0)
        let levels = Set((0..<12).map { Int(RunwayFloorArt.edgeBrightness(index: $0, time: t0) * 100) })
        #expect(levels.count >= 4)
        var a = F.idle(.jet)
        a.time = 0.2
        var b = a
        b.time = 0.6
        let imageA = try #require(RunwayDrawRender.scene(a, night: true, parts: .floor))
        let imageB = try #require(RunwayDrawRender.scene(b, night: true, parts: .floor))
        let lights = CGRect(x: 0, y: 119, width: 860, height: 7)
        #expect(imageA.differingCount(imageB) > 20)
        #expect(imageA.paintedCount(in: lights) > 0)
    }

    /// 편명 빛: 그 주제의 편명 글자를 바닥에 그리고(흐린 글자와 또렷한 글자), 밝기를 따르며, 너비에 맞춰 옮겨진다.
    @Test func flightGlowDrawsCode() throws {
        var scene = F.idle(.jet)
        scene.flightCode = "HJ001"
        scene.flightGlow = 0
        let off = try #require(RunwayDrawRender.scene(scene, night: true, parts: .floor))
        scene.flightGlow = 1
        let on = try #require(RunwayDrawRender.scene(scene, night: true, parts: .floor))
        scene.flightGlow = 0.3
        let dim = try #require(RunwayDrawRender.scene(scene, night: true, parts: .floor))
        let region = CGRect(x: 860 / 2 + 150 - 60, y: 98, width: 120, height: 20)
        #expect(on.differingCount(off) > 200, "편명 빛이 그려지지 않았다")
        #expect(on.paintedCount(in: CGRect(x: 0, y: 0, width: 860 / 2, height: 128)) == off.paintedCount(in: CGRect(x: 0, y: 0, width: 860 / 2, height: 128)))
        func lift(_ image: RunwayPixels) -> Int {
            var sum = 0
            for y in Int(region.minY)..<Int(region.maxY) {
                for x in Int(region.minX)..<Int(region.maxX) {
                    let (r, g, _, _) = image.rgba(x, y)
                    sum += r + g
                }
            }
            return sum
        }
        #expect(lift(on) > lift(dim) && lift(dim) > lift(off), "편명 빛이 밝기를 따르지 않는다")
        for width in [CGFloat(600), 860, 1200] {
            var wide = scene
            wide.width = width
            let glow = RunwayOpInspector.texts(RunwayPainter.drawList(scene: wide, night: true)).filter { $0.tag == .flightGlow }
            #expect(glow.count == 2 && glow.allSatisfy { $0.string == "HJ001" && $0.position.x == width / 2 + 150 })
        }
        scene.flightCode = nil
        #expect(!RunwayOpInspector.tags(RunwayPainter.drawList(scene: scene, night: true)).contains(.flightGlow))
    }

    /// 유도로 선·대기 비행기·안내 글자가 없다: 평소 장면의 글자는 09·27뿐이고, 위쪽 하늘(유도로 자리)에는 아무것도 없다.
    @Test func noTaxiwayHoldingPlanesOrLabels() throws {
        for craft in [RunwayCraft.jet, .jumbo, .prop] {
            let scene = F.idle(craft)
            let ops = RunwayPainter.drawList(scene: scene, night: true)
            #expect(Set(RunwayOpInspector.texts(ops).map(\.string)) == ["09", "27"])
            let sky = RunwayOpInspector.flatten(ops).compactMap(RunwayOpInspector.bounds).filter { $0.minY < 30 }
            #expect(sky.isEmpty, "\(craft): 위쪽에 그린 것이 있다")
            let image = try #require(RunwayDrawRender.scene(scene, night: true))
            #expect(image.paintedCount(in: CGRect(x: 0, y: 0, width: 860, height: 30)) == 0)
        }
        let all = RunwayOpInspector.texts(RunwayPainter.drawList(scene: F.busiest(), night: true)).map(\.string)
        #expect(!all.contains { $0.contains("무빙워크") || $0.contains("TODAY") })
    }

    /// 계단 층: 문턱을 넘는 사람은 문 안쪽으로 잘리고 기체 뒤에, 계단 위 사람은 계단 뒤판과 난간 사이에 그린다.
    @Test func stairsLayeringAndDoorClip() {
        var scene = F.idle(.jet)
        scene.figures = [
            F.passenger(1, foot: CGPoint(x: F.px + 60, y: F.g - 22), layer: .enteringDoor),
            F.passenger(2, foot: CGPoint(x: F.px + 80, y: F.g - 10), layer: .stairs),
            F.passenger(3, foot: CGPoint(x: F.px + 150, y: F.g + 3)),
        ]
        let ops = RunwayPainter.drawList(scene: scene, night: true)
        var clippedIndex: Int?
        var personIndices: [CGFloat: Int] = [:]
        for (index, op) in ops.enumerated() {
            switch op {
            case .layer(let layer) where layer.clip != nil:
                clippedIndex = index
                let inside = layer.ops.compactMap { if case .person(let request, _) = $0 { return request.foot.x } else { return nil } }
                #expect(inside == [F.px + 60])
                #expect(layer.clip!.boundingRect == RunwayStairsArt.doorClip.boundingRect)
            case .person(let request, _):
                personIndices[request.foot.x] = index
            default: break
            }
        }
        let rail = ops.lastIndex {
            if case .stroke(_, let color, _, _) = $0 { return color == RunwayColor(0x2F4A8A) } else { return false }
        }
        let stepsBack = ops.firstIndex {
            if case .fill(_, let color, _) = $0 { return color == RunwayColor(0xDCE3EE) } else { return false }
        }
        let doorFill = ops.lastIndex {
            if case .fill(_, let color, _) = $0 { return color == RunwayColor(0x1D4B45) } else { return false }
        }
        guard let clip = clippedIndex, let rail, let stepsBack, let doorFill, let onStairs = personIndices[F.px + 80],
            let onGround = personIndices[F.px + 150]
        else {
            Issue.record("층을 찾지 못했다")
            return
        }
        #expect(doorFill < clip && clip < stepsBack && stepsBack < onStairs && onStairs < rail && rail < onGround)
        // UFO는 계단이 없고, 빛기둥 속 손님은 빛이 감돈다
        var ufo = F.idle(.ufo)
        var floating = F.passenger(4, foot: CGPoint(x: F.px + 70, y: F.g - 10), layer: .stairs)
        floating.levitationGlow = 0.8
        floating.tilt = 6
        ufo.figures = [floating]
        let ufoOps = RunwayPainter.drawList(scene: ufo, night: true)
        #expect(!ufoOps.contains { if case .fill(_, let c, _) = $0 { return c == RunwayColor(0xDCE3EE) } else { return false } })
        #expect(ufoOps.contains { if case .fill(_, let c, _) = $0 { return c.red == RunwayColor(0xC6FFF3).red && abs(c.alpha - 0.176) < 0.001 } else { return false } })
        #expect(ufoOps.contains { if case .person(_, let t) = $0 { return !t.isIdentity } else { return false } })
    }

    /// 버스는 손님과 땅 위 높이 순으로 섞여 그려지고, 멀리(위쪽 길) 있으면 기체 뒤에 그린다.
    @Test func busLayering() {
        var scene = Self.busScene()
        scene.figures = [F.passenger(1, foot: CGPoint(x: F.px + 170, y: F.g + 5))]
        let ops = RunwayPainter.drawList(scene: scene, night: false)
        let busBody = ops.firstIndex { if case .fill(_, let c, _) = $0 { return c == RunwayColor(0xE9EEF6) } else { return false } }
        let person = ops.firstIndex { if case .person = $0 { return true } else { return false } }
        #expect(busBody != nil && person != nil && busBody! < person!)
        scene.bus?.position = CGPoint(x: 300, y: 16)
        let far = RunwayPainter.drawList(scene: scene, night: false)
        let farBus = far.firstIndex { if case .fill(_, let c, _) = $0 { return c == RunwayColor(0xE9EEF6) } else { return false } }
        let farCraft = far.firstIndex { if case .fill(_, let c, _) = $0 { return c == RunwayColor(0xF4F7FB) } else { return false } }
        #expect(farBus != nil && farCraft != nil && farBus! < farCraft!)
    }

    /// 정비 장비: 꼬리날개 작업대·공구는 비행기 셋에만, 물러나면 사라진다. 우주선은 발사대·발사탑·연료 호스와 김.
    @Test func crewGear() throws {
        var jet = F.idle(.jet)
        jet.ground.stairsAway = 1
        let working = try #require(RunwayDrawRender.scene(jet, night: true, parts: .equipment))
        let lift = CGRect(x: F.px - 140, y: F.g - 50, width: 30, height: 55)
        #expect(working.paintedCount(in: lift) > 100, "작업대가 없다")
        jet.ground.crewAway = 1
        let gone = try #require(RunwayDrawRender.scene(jet, night: true, parts: .equipment))
        #expect(gone.paintedCount() == 0)
        var rocket = F.idle(.rocket)
        rocket.ground.stairsAway = 1
        let fueling = try #require(RunwayDrawRender.scene(rocket, night: true, parts: .equipment))
        rocket.ground.fueling = 0
        let dry = try #require(RunwayDrawRender.scene(rocket, night: true, parts: .equipment))
        #expect(fueling.differingCount(dry) > 30, "연료 호스와 김이 없다")
        let tower = CGRect(x: F.px, y: F.g - 100, width: 16, height: 95)
        #expect(dry.paintedCount(in: tower) > 300, "발사탑이 없다")
        rocket.ground.crewAway = 1
        let launched = try #require(RunwayDrawRender.scene(rocket, night: true, parts: .equipment))
        #expect(launched.paintedCount(in: tower) > 300, "발사탑은 땅에 남는다")
    }

    /// 강도 덧그림(복면·총·자루·모자)과 외계인 빛, 말풍선 글자.
    @Test func robbersAliensBubbles() throws {
        var scene = F.idle(.rocket)
        scene.ground.launchPad = false
        scene.figures = [F.robber(0, sack: true, cap: true)]
        let full = try #require(RunwayDrawRender.scene(scene, night: true, parts: .figures, scale: 3))
        scene.figures = [F.robber(0, sack: false, cap: false)]
        let bare = try #require(RunwayDrawRender.scene(scene, night: true, parts: .figures, scale: 3))
        #expect(bare.paintedCount() > 10, "복면·총이 없다")
        #expect(full.paintedCount() > bare.paintedCount() + 10, "자루·모자가 없다")
        var flipped = scene
        flipped.figures[0].pose.flip = true
        let mirrored = try #require(RunwayDrawRender.scene(flipped, night: true, parts: .figures, scale: 3))
        #expect(mirrored.differingCount(bare) > 5, "강도 덧그림이 좌우를 따르지 않는다")

        var aliens = Self.alienScene()
        let still = try #require(RunwayDrawRender.scene(aliens, night: true, parts: .aliens))
        aliens.aliens[0].boardingGlow = 1
        let boarding = try #require(RunwayDrawRender.scene(aliens, night: true, parts: .aliens))
        #expect(boarding.differingCount(still) > 20, "올라타는 빛이 없다")

        var talk = F.idle(.jet)
        talk.bubbles = [RunwayBubble(text: "어서 와요!", anchor: CGPoint(x: 300, y: 80), scale: 1)]
        let bubble = try #require(RunwayDrawRender.scene(talk, night: true, parts: .bubbles))
        let area = RunwayBubbleArt.width("어서 와요!")
        #expect(bubble.paintedCount() > Int(area * 6), "말풍선이 비었다")
        #expect(RunwayOpInspector.texts(RunwayPainter.drawList(scene: talk, night: true, parts: .bubbles)).map(\.string) == ["어서 와요!"])
        talk.bubbles[0].scale = 0
        #expect(RunwayPainter.drawList(scene: talk, night: true, parts: .bubbles).isEmpty)
        // 왼쪽 끝에서는 풍선이 칸 안으로 밀려 들어온다
        talk.bubbles = [RunwayBubble(text: "꼼짝 마!", anchor: CGPoint(x: 0, y: 80), scale: 1)]
        let edge = try #require(RunwayDrawRender.scene(talk, night: true, parts: .bubbles))
        #expect(edge.paintedCount(in: CGRect(x: 0, y: 60, width: 3, height: 25)) > 0)
    }

    /// 24.AC-02의 그림 쪽: 가장 붐비는 장면의 경로 만들기 200회 중앙값 ≤ 4ms.
    @Test func busiestPathBuildingIsFast() {
        let scene = F.busiest()
        for night in [true, false] {
            _ = RunwayPainter.drawList(scene: scene, night: night)
            var samples: [Double] = []
            samples.reserveCapacity(200)
            var count = 0
            for i in 0..<200 {
                var frame = scene
                frame.time += Double(i) / 60
                let start = DispatchTime.now().uptimeNanoseconds
                let ops = RunwayPainter.drawList(scene: frame, night: night)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                count = ops.count
            }
            samples.sort()
            let median = samples[samples.count / 2]
            print("RUNWAY_PERF night=\(night) ops=\(count) median=\(String(format: "%.3f", median))ms p90=\(String(format: "%.3f", samples[179]))ms")
            #expect(median <= 4, "경로 만들기 중앙값 \(median)ms")
        }
    }
}
