// 벨트 사람 그림(REQ-HV11-18 AC-01, AC-07의 그림 몫): 종류마다 그림이 비어 있지 않고 서로 다르며, 25명 장면의 경로 만들기가 빠르다.
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@Suite("BeltDraw") @MainActor struct BeltDrawTests {
    // 규칙: 종류마다(승객 변형, 직원 8, 특공대 4와 방패, 캐릭터 5, 묶인 자세, 넘어진 자세) 빈 바탕에 그린 그림이 비어 있지 않다.
    @Test func everyKindDrawsSomething() throws {
        for sample in BeltDrawProbe.all {
            let image = try #require(BeltDrawProbe.person(sample), "\(sample.name)")
            let inked = BeltDrawProbe.bitmap(image).inkedPixels
            // 8배에서 어른 한 명은 수천 화소다. 아이(0.68배)도 1,000을 넘는다.
            #expect(inked > 1_000, "\(sample.name): \(inked)")
        }
    }

    // 규칙: 종류가 다르면 그림이 다르다(어느 두 종류도 화소가 같지 않고, 충분히 많은 화소가 다르다).
    @Test func differentKindsDiffer() throws {
        let samples = BeltDrawProbe.all
        let bitmaps = try samples.map { try BeltDrawProbe.bitmap(#require(BeltDrawProbe.person($0))) }
        for i in bitmaps.indices {
            for j in bitmaps.indices where j > i {
                let diff = bitmaps[i].differingPixels(from: bitmaps[j])
                #expect(diff > 40, "\(samples[i].name) vs \(samples[j].name): \(diff)")
            }
        }
    }

    // 규칙: 무리 표시가 그림을 바꾼다(같은 생김새 값에서 무리만 바꿔도 다르다). 직원 옷차림·캐릭터 옷이 무리에서 정해진다.
    @Test func roleDrivesOutfit() throws {
        let plain = BeltDrawProbe.base()
        var images: [BeltBitmap] = []
        for role in [PersonRole.passenger, .staff(.pilot), .swat(.classic), .fun(.astronaut)] {
            var look = plain
            look.role = role
            let sample = BeltDrawSample(name: "\(role)", look: look, pose: BeltDrawProbe.pose(.stand))
            images.append(BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(sample))))
        }
        for i in images.indices { for j in images.indices where j > i { #expect(images[i] != images[j]) } }
    }

    // 규칙: 좌우 뒤집기는 거울상이다(발밑 원점이 가운데인 상자에서 뒤집은 그림을 다시 뒤집으면 원래와 거의 같다).
    @Test func flipMirrors() throws {
        let box = CGRect(x: -11, y: -21, width: 22, height: 23.5)
        let sample = BeltDrawProbe.passengers[0]
        var flipped = sample.pose
        flipped.flip = true
        let a = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(sample, box: box)))
        let b = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(.init(name: "f", look: sample.look, pose: flipped), box: box)))
        #expect(a != b)
        var mirrored = [UInt8](repeating: 0, count: b.bytes.count)
        for y in 0..<b.height {
            for x in 0..<b.width {
                let from = (y * b.width + (b.width - 1 - x)) * 4, to = (y * b.width + x) * 4
                for k in 0..<4 { mirrored[to + k] = b.bytes[from + k] }
            }
        }
        let back = BeltBitmap(width: b.width, height: b.height, bytes: mirrored)
        // 가장자리 안티에일리어싱 차이만 남는다.
        #expect(Double(a.differingPixels(from: back)) < Double(a.inkedPixels) * 0.15)
    }

    // 규칙: 시각이 `nil`이면 멈춘 한 장면이라 매번 같고, 시각이 흐르면 걷는 사람·빛이 움직인다.
    @Test func timeAnimatesAndNilFreezes() throws {
        for sample in [BeltDrawProbe.passengers[0], BeltDrawProbe.funs[3], BeltDrawProbe.swat[2]] {
            var moving = sample.pose
            moving.act = .walk
            let s = BeltDrawSample(name: sample.name, look: sample.look, pose: moving)
            let frozenA = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(s, time: nil)))
            let frozenB = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(s, time: nil)))
            #expect(frozenA == frozenB, "\(sample.name)")
            let t0 = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(s, time: 1.0)))
            let t1 = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(s, time: 1.25)))
            #expect(t0.differingPixels(from: t1) > 100, "\(sample.name)")
        }
    }

    // 규칙: 넘어짐은 보는 쪽으로 눕는다(다 누우면 그림이 가로로 길어진다).
    @Test func fallenLiesDown() throws {
        let look = BeltDrawProbe.base { $0.role = .fun(.dino) }
        let box = CGRect(x: -20, y: -20, width: 40, height: 40)
        func extent(_ fallen: Double, flip: Bool) throws -> (w: Int, h: Int, minX: Int) {
            let s = BeltDrawSample(name: "f", look: look, pose: BeltDrawProbe.pose(.stand, fallen: fallen, flip: flip))
            let bmp = BeltDrawProbe.bitmap(try #require(BeltDrawProbe.person(s, zoom: 4, box: box)))
            var minX = bmp.width, maxX = 0, minY = bmp.height, maxY = 0
            for y in 0..<bmp.height {
                for x in 0..<bmp.width where bmp.bytes[(y * bmp.width + x) * 4 + 3] > 60 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            return (maxX - minX, maxY - minY, minX)
        }
        let up = try extent(0, flip: false), down = try extent(1, flip: false), downFlip = try extent(1, flip: true)
        #expect(up.h > up.w)
        #expect(down.w > down.h)
        // 오른쪽을 보는 사람은 오른쪽으로, 뒤집힌 사람은 왼쪽으로 눕는다.
        #expect(downFlip.minX < down.minX)
    }

    // 규칙: 투명도 0이면 아무것도 그리지 않고, 0.5면 화소는 같은 자리에 옅게 남는다. 발밑 자리와 크기를 따른다.
    @Test func standaloneRequestHonorsFootScaleOpacity() throws {
        let sample = BeltDrawProbe.passengers[0]
        func draw(foot: CGPoint, scale: CGFloat, opacity: Double) throws -> BeltBitmap {
            let image = try #require(
                BeltDrawProbe.image(size: CGSize(width: 200, height: 200)) { context, _ in
                    BeltPainter.drawPerson(
                        PersonDrawRequest(look: sample.look, pose: sample.pose, foot: foot, scale: scale, time: nil, opacity: opacity), in: &context)
                })
            return BeltDrawProbe.bitmap(image)
        }
        #expect(try draw(foot: CGPoint(x: 100, y: 150), scale: 6, opacity: 0).inkedPixels == 0)
        let full = try draw(foot: CGPoint(x: 100, y: 150), scale: 6, opacity: 1)
        let half = try draw(foot: CGPoint(x: 100, y: 150), scale: 6, opacity: 0.5)
        #expect(full.inkedPixels > 0)
        let maxAlpha = stride(from: 3, to: half.bytes.count, by: 4).map { half.bytes[$0] }.max() ?? 0
        #expect(maxAlpha <= 130)
        let small = try draw(foot: CGPoint(x: 100, y: 150), scale: 3, opacity: 1)
        #expect(small.inkedPixels * 3 < full.inkedPixels)
        let moved = try draw(foot: CGPoint(x: 60, y: 150), scale: 6, opacity: 1)
        #expect(moved != full)
        #expect(abs(moved.inkedPixels - full.inkedPixels) < full.inkedPixels / 20)
    }

    // 규칙: 말풍선(느낌표, 글, 빨간 글, 점 셋), 먼지, 포승줄, 줄무늬, 위아래 흐림이 장면에 그려진다.
    @Test func sceneOverlaysDraw() throws {
        let base = BeltDrawScenes.overlayScene(time: 2)
        func render(_ scene: BeltScene) throws -> BeltBitmap {
            let image = try #require(
                BeltDrawProbe.image(size: CGSize(width: 28 * 6, height: 80 * 6)) { context, size in
                    BeltPainter.draw(scene: scene, in: &context, size: size, scale: 6, palette: BeltDrawProbe.darkPalette)
                })
            return BeltDrawProbe.bitmap(image)
        }
        let full = try render(base)
        #expect(full.inkedPixels > 0)
        var noBubbles = base
        for i in noBubbles.people.indices { noBubbles.people[i].bubble = nil }
        #expect(try render(noBubbles).differingPixels(from: full) > 200)
        var noRope = base
        noRope.rope = nil
        #expect(try render(noRope).differingPixels(from: full) > 10)
        var noDust = base
        for i in noDust.people.indices { noDust.people[i].dust = nil }
        #expect(try render(noDust).differingPixels(from: full) > 50)
        var alertOff = base
        for i in alertOff.people.indices {
            if case .text(let words, true) = alertOff.people[i].bubble?.style { alertOff.people[i].bubble?.style = .text(words, alert: false) }
        }
        #expect(try render(alertOff).differingPixels(from: full) > 20)
        // 줄무늬는 시각에 따라 흐른다.
        var later = base
        later.time = 2.3
        let laterPlan = BeltPainter.scenePlan(later, height: 80), basePlan = BeltPainter.scenePlan(base, height: 80)
        #expect(laterPlan.stripes != basePlan.stripes)
        #expect(abs(basePlan.stripes[0] - (-12 + 20.0.truncatingRemainder(dividingBy: 12))) < 0.0001)
        var still = base
        still.time = nil
        #expect(BeltPainter.scenePlan(still, height: 80).stripes.first == -12)
    }

    // 규칙(18.AC-07 그림 몫): 20명과 특공대 5명이 있는 장면의 그림 경로 만들기 200회 중앙값이 4ms 이하.
    @Test func pathBuildingIsFast() {
        let scene = BeltDrawScenes.crowd25(time: 3)
        #expect(scene.people.count == 25)
        _ = BeltPainter.scenePlan(scene, height: 480)
        var samples: [Double] = []
        var items = 0
        for run in 0..<200 {
            var s = scene
            s.time = 3 + Double(run) / 60
            let start = DispatchTime.now().uptimeNanoseconds
            let plan = BeltPainter.scenePlan(s, height: 480)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            items = plan.entries.count
        }
        samples.sort()
        let median = samples[samples.count / 2]
        print("BeltDraw path building (25 people): median \(String(format: "%.3f", median)) ms, p90 \(String(format: "%.3f", samples[179])) ms, entries \(items)")
        #expect(median <= 4)
    }

    // 참고 값(판정 아님): 같은 장면을 GraphicsContext에 그리는 호출까지 포함한 시간.
    @Test func drawCallTimingReport() throws {
        let scene = BeltDrawScenes.crowd25(time: 3)
        nonisolated(unsafe) var samples: [Double] = []
        _ = BeltDrawProbe.image(size: CGSize(width: 28 * 2, height: 480 * 2)) { context, size in
            for run in 0..<200 {
                var s = scene
                s.time = 3 + Double(run) / 60
                let start = DispatchTime.now().uptimeNanoseconds
                BeltPainter.draw(scene: s, in: &context, size: size, scale: 2, palette: BeltDrawProbe.darkPalette)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
        }
        samples.sort()
        #expect(samples.count == 200)
        print("BeltDraw path building + draw calls (25 people): median \(String(format: "%.3f", samples[100])) ms")
    }

    // 비교 그림 만들기: HEJO_BELT_DRAW_PNG=1일 때만 /tmp/hv11-people-*.png를 쓴다(저장소에는 쓰지 않는다).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_BELT_DRAW_PNG"] == "1")) func writeComparisonImages() throws {
        let groups: [(String, [BeltDrawSample])] = [
            ("passengers", BeltDrawProbe.passengers), ("staff", BeltDrawProbe.staff), ("swat", BeltDrawProbe.swat), ("fun", BeltDrawProbe.funs),
        ]
        let box = CGRect(x: -10, y: -21, width: 20, height: 23.5), zoom: CGFloat = 8
        for (group, samples) in groups {
            for sample in samples {
                let image = try #require(BeltDrawProbe.person(sample, zoom: zoom, box: box, background: BeltDrawProbe.mockBackground))
                BeltDrawProbe.writePNG(image, to: "/tmp/hv11-people-\(sample.name).png")
            }
            let columns = 5, cell = CGSize(width: box.width * zoom, height: box.height * zoom)
            let rows = (samples.count + columns - 1) / columns
            let sheet = try #require(
                BeltDrawProbe.image(size: CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows)), background: BeltDrawProbe.mockBackground) {
                    context, _ in
                    for (i, sample) in samples.enumerated() {
                        let ox = CGFloat(i % columns) * cell.width, oy = CGFloat(i / columns) * cell.height
                        context.stroke(Path(CGRect(x: ox + 1, y: oy + 1, width: cell.width - 2, height: cell.height - 2)), with: .color(.white.opacity(0.15)))
                        BeltPainter.drawPerson(
                            PersonDrawRequest(
                                look: sample.look, pose: sample.pose, foot: CGPoint(x: ox - box.minX * zoom, y: oy - box.minY * zoom), scale: zoom, time: nil),
                            in: &context)
                    }
                })
            BeltDrawProbe.writePNG(sheet, to: "/tmp/hv11-people-sheet-\(group).png")
        }
        for (name, scene, zoom) in [
            ("scene-overlays-6x", BeltDrawScenes.overlayScene(time: 2), CGFloat(6)), ("scene-crowd25-3x", BeltDrawScenes.crowd25(time: 3), CGFloat(3)),
        ] {
            let height = name.contains("crowd") ? 480 / 3 * zoom : 80 * zoom
            let image = try #require(
                BeltDrawProbe.image(size: CGSize(width: 28 * zoom, height: height), background: BeltDrawProbe.mockBackground) { context, size in
                    BeltPainter.draw(scene: scene, in: &context, size: size, scale: zoom, palette: BeltDrawProbe.darkPalette)
                })
            BeltDrawProbe.writePNG(image, to: "/tmp/hv11-people-\(name).png")
        }
    }
}

/// 시험용 장면.
@MainActor
enum BeltDrawScenes {
    /// 말풍선 넷(느낌표, 글, 빨간 글, 점), 먼지, 포승줄이 있는 짧은 장면(길이 80).
    static func overlayScene(time: Double?) -> BeltScene {
        let look = BeltDrawProbe.base()
        var people: [BeltPerson] = [
            BeltPerson(id: 0, look: look, pose: BeltDrawProbe.pose(.stand), position: CGPoint(x: 8, y: 22), bubble: BeltBubble(style: .exclamation, scale: 1)),
            BeltPerson(
                id: 1, look: BeltDrawProbe.base { $0.shirt = 0xE86AA6 }, pose: BeltDrawProbe.pose(.chat), position: CGPoint(x: 10.5, y: 40),
                bubble: BeltBubble(style: .dots, scale: 1)),
            BeltPerson(id: 2, look: BeltDrawProbe.base { $0.shirt = 0x27AE60 }, pose: BeltDrawProbe.pose(.chat, flip: true), position: CGPoint(x: 17.5, y: 40.6)),
            BeltPerson(
                id: 3, look: BeltDrawProbe.base { $0.role = .fun(.dino) }, pose: BeltDrawProbe.pose(.stand, fallen: 0.8), position: CGPoint(x: 14, y: 55),
                bubble: BeltBubble(style: .text("으악!", alert: true), scale: 1), dust: 0.3),
            BeltPerson(
                id: 4, look: BeltDrawProbe.base { $0.shirt = 0xF2C94C }, pose: BeltDrawProbe.pose(.stand), position: CGPoint(x: 20, y: 62), hop: 1.2,
                bubble: BeltBubble(style: .text("헉!", alert: false), scale: 1)),
            BeltPerson(id: 5, look: BeltDrawProbe.base { $0.role = .fun(.blueHero) }, pose: BeltDrawProbe.pose(.walk, tied: true), position: CGPoint(x: 14, y: 72)),
            BeltPerson(id: 6, look: BeltDrawProbe.base { $0.role = .swat(.classicShield) }, pose: BeltDrawProbe.pose(.walk), position: CGPoint(x: 10, y: 76)),
        ]
        people.sort { $0.position.y < $1.position.y }
        let tied = people.first { $0.id == 5 }!, holder = people.first { $0.id == 6 }!
        let from = CGPoint(x: tied.position.x - 2.3, y: tied.position.y - 9.9), to = CGPoint(x: holder.position.x + 2, y: holder.position.y - 8)
        return BeltScene(length: 80, time: time, people: people, rope: (from, to))
    }

    /// 20명(승객·직원·캐릭터 섞음)과 특공대 5명(길이 480).
    static func crowd25(time: Double?) -> BeltScene {
        var random = SeededRandom(seed: 224)
        var people: [BeltPerson] = []
        let acts: [PersonAct] = [.stand, .walk, .phone, .chat, .run, .stand, .walk, .phone]
        let bags: [PersonBag] = [.carrier, .backpack, .handbag]
        for i in 0..<20 {
            var look = BeltDrawProbe.base {
                $0.shirt = random.pick([0xF26B4E, 0x2F80ED, 0xF2C94C, 0x27AE60, 0x9B6BDF, 0xE86AA6, 0x3FB6C9, 0xF4F1EA])
                $0.bag = random.pick(bags)
                $0.longHair = random.next() < 0.4
                $0.skirt = random.next() < 0.25
                $0.cap = random.next() < 0.2
                $0.phase = random.next()
            }
            if i % 3 == 1 { look.role = .staff(StaffJob.allCases[i % StaffJob.allCases.count]) }
            if i == 7 { look.role = .fun(.fighter) }
            let pose = BeltDrawProbe.pose(acts[i % acts.count], size: 0.92 + CGFloat(random.next()) * 0.16, flip: random.next() < 0.5)
            people.append(
                BeltPerson(
                    id: i, look: look, pose: pose, position: CGPoint(x: 9 + CGFloat(random.next()) * 10, y: CGFloat(i) * 24 + 8),
                    bubble: i % 5 == 0 ? BeltBubble(style: .text("헉!", alert: false), scale: 1) : i % 5 == 2 ? BeltBubble(style: .exclamation, scale: 1) : nil))
        }
        for (k, build) in SwatBuild.allCases.enumerated() {
            people.append(
                BeltPerson(
                    id: 20 + k, look: BeltDrawProbe.base { $0.role = .swat(build); $0.phase = Double(k) / 5 }, pose: BeltDrawProbe.pose(.run, flip: k % 2 == 1),
                    position: CGPoint(x: 6 + CGFloat(k) * 4, y: 150 + CGFloat(k) * 3)))
        }
        people.sort { $0.position.y < $1.position.y }
        return BeltScene(length: 480, time: time, people: people, rope: (CGPoint(x: 12, y: 140), CGPoint(x: 16, y: 146)))
    }
}
