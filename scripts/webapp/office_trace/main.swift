// 장면을 모두 돌려 기록을 표준 출력으로 낸다. 인자: 맥 원본의 경로와 sha256.
import CoreGraphics
import Foundation

enum Scenes {
    /// 켜진 뒤 흐른 시간처럼 작은 시각과 `Date.now()`만큼 큰 시각.
    static let clocks: [Double] = [0, 1_766_480_000_123]
    static let near: [Double] = [-1, 0, 1]

    static let calm = PetSignals()
    static let asked = PetSignals(asked: true)
    static let awaiting = PetSignals(awaitingReply: true)
    static let working = PetSignals(working: true)

    static let phone = Double(OfficeMotion.phone.cycleMilliseconds)
    static let doze = Double(OfficeMotion.sleep.cycleMilliseconds)
    static let hunt = Double(OfficeMotion.phoneHunt.cycleMilliseconds)
    static let drop = Double(OfficeIdle.dropTotalMilliseconds)

    static func all() -> [Scene] {
        [everyFrame(calm), everyFrame(asked), signalOrder()]
            + tours() + gazeEndings()
            + choices() + cooldowns() + gaps()
            + [circles(), jumps(), hysteresis(), deadZone(), regionEdges(), hold(), fingers()]
            + [reduced(), clockJumps(), outsideQuiet()]
            + [soak("오래 켜 둠 1", start: 1_766_480_000_123, seed: 11), soak("오래 켜 둠 2", start: 4_321.0625, seed: 12), quietSoak()]
    }

    // MARK: 동작과 전환

    /// 쉬는 동안의 여섯 그림과 작업·안경의 모든 컷.
    static func everyFrame(_ signals: PetSignals) -> Scene {
        let scene = Scene(
            signals.asked ? "모든 컷, 허락 대기" : "모든 컷", input: .init(signals: signals),
            draws: [0.1, 0.05, 0.2, 0.6, 0.05, 0.2, 0.1, 0.25, 0.1, 0.5, 0.1, 0.9, 0.1])
        scene.run(66_000, every: signals.asked ? 40 : 20)
        guard !signals.asked else { return scene }
        for signals in [working, awaiting] {
            scene.input.signals = signals
            scene.run(2_700, every: 20)
        }
        return scene
    }

    /// 신호 여덟 가지 조합의 우선순위와 서로 오가는 전환.
    static func signalOrder() -> Scene {
        let scene = Scene("신호 우선순위")
        let all = (0..<8).map { PetSignals(asked: $0 & 4 != 0, awaitingReply: $0 & 2 != 0, working: $0 & 1 != 0) }
        for from in all {
            for to in all where to != from {
                scene.change { $0.signals = from }
                scene.change { $0.signals = to }
            }
        }
        return scene
    }

    /// 쉬는 동안의 그림마다 거기까지 가는 난수와, 그 그림이 보이는 시각.
    static let idlePictures: [(name: String, draws: [Double], at: Double)] = [
        ("phone", [0.9], 900), ("scroll-music", [0.1, 0.05, 0.1], phone + 300), ("scroll-heart", [0.1, 0.05, 0.9], phone + 300),
        ("phone-hunt", [0.1, 0.25], phone + 300), ("sleep", [0.1, 0.5], phone + 300), ("phone-drop", [0.1, 0.95], phone + 6_200),
    ]

    static let inside = CGPoint(x: 120, y: 100)
    static let insideToo = CGPoint(x: 40, y: 190)
    static let outside = CGPoint(x: 330, y: 700)

    /// 그림마다 허락 대기로 바뀜, 따라보기, 작업·안경으로 끊김, 돌아옴을 모두 지난다.
    static func tours() -> [Scene] {
        idlePictures.enumerated().flatMap { order, picture in
            (0..<4).map { ending in
                let scene = Scene("\(picture.name)에서 끊김 \(ending + 1)", draws: picture.draws)
                scene.run(picture.at, every: 120)
                if ending == 0 { interrupt(scene) }
                if ending >= 2 { scene.change { $0.signals = asked } }
                scene.change { $0.signals = ending % 2 == 0 ? working : awaiting }
                scene.change { $0.pointer = outside }
                let back = (order + ending) % 4
                scene.change {
                    $0.signals = back >= 2 ? asked : calm
                    if back % 2 == 1 { $0.pointer = inside }
                }
                scene.run(600, every: 60)
                return scene
            }
        }
    }

    static func interrupt(_ scene: Scene) {
        for signals in [asked, calm] { scene.change { $0.signals = signals } }
        for pointer in [outside, inside] { scene.change { $0.pointer = pointer } }
        for signals in [asked, calm] { scene.change { $0.signals = signals } }
        scene.change { $0.pointer = outside }
        scene.change { $0.signals = asked }
        for pointer in [insideToo, outside] { scene.change { $0.pointer = pointer } }
        scene.change { $0.signals = calm }
    }

    static func gazeEndings() -> [Scene] {
        [calm, asked].flatMap { before in
            [working, awaiting].map { after in
                let scene = Scene("따라보다 끊김", input: .init(signals: before, pointer: outside))
                scene.change { $0.pointer = inside }
                scene.change { $0.signals = after }
                scene.change { $0.signals = before }
                return scene
            }
        }
    }

    // MARK: 무작위 행동의 경계

    static func choices() -> [Scene] {
        let edges: [Double] = [
            0, 0.099_999, 0.1, 0.179_999, 0.18, 0.199_999, 0.2, 0.299_999, 0.3, 0.749_999, 0.75, 0.849_999, 0.85, 0.999_999,
            1, 7, -1, .nan, .infinity,
        ]
        // 휴대폰 두 바퀴와 졸기를 네 번 지나면 조용한 지 60초가 넘는다.
        let lead = Array(repeating: [0.6, 0.5], count: 4).flatMap { $0 } + [0.6]
        let long = (2 * phone + doze) * 4 + 2 * phone
        var scenes: [Scene] = []
        for edge in edges {
            let short = Scene("고르기 \(edge), 조용한 지 얼마 안 됨", draws: [0.1, edge])
            for offset in near + [400, 6_100] { short.go(to: phone + offset) }
            let quiet = Scene("고르기 \(edge), 오래 조용함", draws: lead + [edge])
            for offset in near + [400, 6_100] { quiet.go(to: long + offset) }
            scenes += [short, quiet]
        }
        for clock in clocks {
            for offset in near {
                // 고르는 시각에서 60초 앞뒤에 손가락이 움직이거나 신호가 바뀐다.
                let moved = Scene("손가락이 움직이고 60초", start: clock, input: .init(pointer: outside), draws: lead + [0.15])
                moved.go(to: long - 60_000 + offset - 10)
                moved.input.pointer = CGPoint(x: 300, y: 650)
                moved.go(to: long - 60_000 + offset)
                moved.go(to: long + 500)
                scenes.append(moved)
                // 허락 대기 중에는 작업·답 대기가 바뀌어도 동작은 그대로지만 조용함은 깨진다.
                for (before, after) in [
                    (calm, asked), (asked, PetSignals(asked: true, working: true)), (asked, PetSignals(asked: true, awaitingReply: true)),
                ] {
                    let changed = Scene("신호가 바뀌고 60초", start: clock, input: .init(signals: before), draws: lead + [0.15])
                    changed.go(to: long - 60_000 + offset - 10)
                    changed.input.signals = after
                    changed.go(to: long - 60_000 + offset)
                    changed.go(to: long + 500)
                    scenes.append(changed)
                }
            }
        }
        // 날파리를 쉬는 동안에는 날파리 몫만 스크롤로 가고, 그 경계부터는 졸기다.
        let resting = Scene("날파리를 쉬는 동안의 고르기", draws: [0.1, 0.25, 0.1, 0.299_999, 0.1, 0.1, 0.3, 0.1, 0.2, 0.9, 0.1])
        resting.run(45_000, every: 410)
        scenes.append(resting)
        for draw in [0.499_999, 0.5, 1, .nan] {
            let first = Scene("첫 스크롤과 바퀴 수 \(draw)",draws: [0.1, 0.05, draw, draw, 0.5])
            first.run(18_000, every: 330)
            scenes.append(first)
        }
        for first in [0.1, 0.9] {
            for draw in [0.749_999, 0.75] {
                let second = Scene("둘째 스크롤 \(draw)", draws: [0.1, 0.05, first, 0.1, 0.05, draw, 0.1, 0.05, draw])
                second.run(24_000, every: 330)
                scenes.append(second)
            }
        }
        return scenes
    }

    /// 놓치기 뒤 120초, 날파리 뒤 180초의 앞뒤에서 다시 고른다.
    static func cooldowns() -> [Scene] {
        let cases: [(name: String, draw: Double, length: Double, wait: Double)] = [
            ("놓치기 뒤 120초", 0.99, drop, 120_000), ("날파리 뒤 180초", 0.25, hunt, 180_000),
        ]
        return cases.flatMap { item in
            clocks.flatMap { clock in
                near.map { offset in
                    let scene = Scene(item.name, start: clock, draws: [0.1, item.draw, 0.1, item.draw, 0.3])
                    scene.go(to: phone + 1_000)
                    scene.input.signals = working
                    // 작업에서 돌아오면 그때부터 휴대폰 한 바퀴를 돌고 고른다.
                    let choice = phone + item.length + item.wait + offset
                    scene.go(to: choice - phone - 500)
                    scene.input.signals = calm
                    scene.go(to: choice - phone)
                    for offset in near + [400, 6_100] { scene.go(to: choice + offset) }
                    return scene
                }
            }
        }
    }

    /// 그리기가 끊겼다가 돌아온다. 60초까지는 밀린 행동을 따라 돌고, 넘으면 휴대폰부터 다시 시작한다.
    static func gaps() -> [Scene] {
        clocks.flatMap { clock in
            (near + [-30_000, 3_600_000]).map { offset in
                let scene = Scene("끊겼다 돌아옴", start: clock, draws: [0.1], seed: 5)
                scene.step(phone + 60_000 + offset)
                scene.run(9_000, every: 450)
                scene.step(59_000)
                scene.run(9_000, every: 450)
                return scene
            }
        }
    }

    // MARK: 따라보기

    static let gazeBox = CGRect(x: 100, y: 200, width: 216, height: 138)
    /// `gazeBox`의 시선 기준점(웹 좌표).
    static let anchor = CGPoint(
        x: gazeBox.minX + gazeBox.width * OfficeLayout.gazeAnchorUnit.x,
        y: gazeBox.maxY - OfficeLayout.imageHeight(forWidth: gazeBox.width) * (1 - OfficeLayout.gazeAnchorUnit.y))

    /// 기준점에서 본 각도(0이 위쪽, 시계 방향)와 거리에 있는 손가락. 0.001px로 맞춘다.
    static func at(_ degrees: Double, _ radius: Double) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: ((anchor.x + radius * sin(radians)) * 1000).rounded() / 1000,
                       y: ((anchor.y - radius * cos(radians)) * 1000).rounded() / 1000)
    }

    static func gazeScene(_ name: String, seed: UInt64 = 21) -> Scene {
        Scene(name, input: .init(pointer: outside, box: gazeBox), seed: seed)
    }

    static func circles() -> Scene {
        let scene = gazeScene("둘레를 한 바퀴씩")
        for (count, interval) in [(240, 16.7), (-90, 33.3)] {
            for turn in 0...abs(count) {
                scene.input.pointer = at(Double(turn) * 360 / Double(count), 62)
                scene.step(interval)
            }
            scene.run(700, every: interval)
        }
        return scene
    }

    /// 멀리 떨어진 방향으로 옮겨 가며 도는 길과 속도를 본다. 정반대(13칸)도 지난다.
    static func jumps() -> Scene {
        let scene = gazeScene("방향 건너뛰기", seed: 22)
        var seeded = Seeded(state: 7)
        var direction = 0
        for turn in 0..<72 {
            // 등 돌린 컷을 뺀 26칸에서 13칸씩, 그 사이에는 아무 데나 간다.
            direction = turn % 2 == 0 ? seeded.integer(0...31) : (direction + 16) % 32
            scene.input.pointer = at(Double(direction) * 11.25 + Double(seeded.integer(-50...50)) / 10, 70)
            scene.step(seeded.pick([10, 25, 50]))
            scene.run(seeded.pick([60, 200, 400]), every: seeded.pick([8.3, 16.7, 25, 50, 75]))
        }
        return scene
    }

    /// 목표 방향에서 0.75칸(8.4375도) 앞뒤로 움직인다.
    static func hysteresis() -> Scene {
        let scene = gazeScene("목표를 지키는 여유", seed: 23)
        for direction in [0, 3, 7, 14, 17, 22, 28, 31] {
            for side in [-1.0, 1.0] {
                scene.input.pointer = outside
                scene.step(30)
                for offset in [0, 8.42, 8.455, 0.5, 5.6] {
                    scene.input.pointer = at(Double(direction) * 11.25 + side * offset, 80)
                    scene.step(30)
                }
            }
        }
        // 5.625도 앞뒤에서는 새로 볼 때의 반올림이 갈린다.
        for direction in 0..<32 {
            for offset in [5.61, 5.64] {
                scene.input.pointer = outside
                scene.step(20)
                scene.input.pointer = at(Double(direction) * 11.25 + offset, 80)
                scene.step(20)
            }
        }
        return scene
    }

    static func deadZone() -> Scene {
        let scene = gazeScene("기준점에서 16px", seed: 24)
        for degrees in stride(from: 0.0, to: 360, by: 40) {
            for radius in [15.99, 16.01, 3, 15.99] {
                scene.input.pointer = at(degrees, radius)
                scene.step(45)
            }
            scene.input.pointer = outside
            scene.step(45)
            scene.input.pointer = at(degrees, 15.99)
            scene.step(45)
        }
        // 기준점이 딱 떨어지는 칸에서 정확히 16px은 본다.
        let box = CGRect(x: 0, y: 0, width: 100, height: 138)
        let level = -OfficeLayout.gazeAnchor(inBox: CGRect(x: 0, y: -138, width: 100, height: 138)).y
        scene.change { $0.box = box; $0.pointer = outside }
        scene.change { $0.pointer = CGPoint(x: 30 + 16, y: level) }
        return scene
    }

    static func regionEdges() -> Scene {
        let scene = gazeScene("따라보기 범위의 경계", seed: 25)
        // 칸에서 가로 90px, 세로 70.5px까지가 범위다.
        for (x, y) in [(10.0, 250.0), (9.99, 250), (406, 250), (406.01, 250), (200, 129.5), (200, 129.49), (200, 408.5), (200, 408.51)] {
            scene.change { $0.pointer = CGPoint(x: 150, y: 210) }
            scene.change { $0.pointer = CGPoint(x: x, y: y) }
        }
        for box in [CGRect(x: 12, y: 68, width: 188.64, height: 138), CGRect(x: 0, y: 0, width: 432, height: 200), nil] {
            for (x, y) in [(5.0, 60.0), (150, 230), (290, 100), (90, 320), (60, 60)] {
                scene.change { $0.box = box; $0.pointer = CGPoint(x: x, y: y) }
            }
        }
        return scene
    }

    /// 마지막으로 움직인 뒤 2.5초의 앞뒤.
    static func hold() -> Scene {
        let scene = gazeScene("2.5초 동안 바라보기", seed: 26)
        for (turn, wait) in [2_499.0, 2_500, 2_501].enumerated() {
            for next in [false, true] {
                scene.change { $0.pointer = at(Double(turn) * 40 + 20, 60) }
                scene.input.pointer = at(Double(turn) * 40 + (next ? 200 : 20.5), 60)
                scene.step(400)
                if next { scene.input.pointer = at(Double(turn) * 40 + 30, 60) }
                scene.step(wait)
                scene.run(120, every: 30)
                scene.step(2_600)
            }
        }
        return scene
    }

    /// 아이폰처럼 손가락이 닿았다 떨어지고, 신호가 함께 바뀐다.
    static func fingers() -> Scene {
        let scene = Scene("손가락이 닿았다 떨어짐", seed: 27)
        var seeded = Seeded(state: 8)
        for touch in 0..<40 {
            var point = CGPoint(x: Double(seeded.integer(0...300)), y: Double(seeded.integer(20...320)))
            for _ in 0..<seeded.integer(1...9) {
                point.x += Double(seeded.integer(-80...80)) / 4
                point.y += Double(seeded.integer(-80...80)) / 4
                scene.input.pointer = point
                scene.step(16.7)
            }
            scene.input.pointer = nil
            if touch % 5 == 4 { scene.input.signals = seeded.pick([calm, asked, working, awaiting]) }
            scene.run(Double(seeded.pick([100, 900, 3_000])), every: 70)
        }
        return scene
    }

    // MARK: 동작 줄이기, 시계, 밖에서 아는 활동

    static func reduced() -> Scene {
        let scene = Scene("동작 줄이기", input: .init(pointer: outside, reduced: true), draws: [0.1, 0.5], seed: 31)
        for signals in [calm, asked, working, awaiting, calm] {
            scene.change { $0.signals = signals }
            scene.change { $0.pointer = $0.pointer == inside ? insideToo : inside }
            scene.change { $0.reduced = false }
            scene.run(300, every: 60)
            scene.change { $0.reduced = true }
            scene.step(900)
        }
        // 줄인 동안에는 행동을 고르지 않는다. 60초 안팎으로 끈 뒤 이어 간다.
        for wait in [20_000.0, 58_000, 70_000] {
            scene.change { $0.reduced = true }
            scene.step(wait)
            scene.change { $0.reduced = false }
            scene.run(6_000, every: 300)
        }
        return scene
    }

    /// 시계가 멈추거나 뒤로 간다.
    static func clockJumps() -> Scene {
        let scene = Scene("시계가 뒤로 감", input: .init(pointer: outside), draws: [0.1, 0.95, 0.1, 0.25], seed: 32)
        for turn in 0..<24 {
            scene.run(1_500, every: 125)
            if turn % 4 == 1 { scene.input.pointer = turn % 8 == 1 ? inside : insideToo }
            scene.step(turn % 3 == 0 ? 0 : -400)
            scene.step(30)
        }
        scene.step(-20_000)
        scene.run(21_000, every: 500)
        return scene
    }

    static func outsideQuiet() -> Scene {
        let start = 9_000.0
        let scene = Scene("밖에서 아는 활동", start: start, input: .init(quietSince: 0), seed: 33)
        scene.run(240_000, every: 180)
        for quietSince in [200_000.0, 300_000, 460_000, 620_000] {
            scene.input.quietSince = quietSince
            scene.run(140_000, every: 210)
        }
        return scene
    }

    // MARK: 오래 켜 둠

    static func soak(_ name: String, start: Double, seed: UInt64) -> Scene {
        let scene = Scene(name, start: start, seed: seed)
        var seeded = Seeded(state: seed &* 1000)
        for _ in 0..<520 {
            if seeded.chance(14) {
                scene.input.signals = seeded.chance(55) ? calm
                    : PetSignals(asked: seeded.chance(45), awaitingReply: seeded.chance(35), working: seeded.chance(50))
            }
            if seeded.chance(4) { scene.input.reduced.toggle() } else if seeded.chance(40) { scene.input.reduced = false }
            if seeded.chance(3) {
                scene.input.box = seeded.pick([nil, gazeBox, CGRect(x: 16, y: 71.5, width: 178.5, height: 138)])
            }
            let interval = seeded.pick([16.7, 33.3, 50, 50, 50, 100, 250, 1_000])
            if seeded.chance(18) {
                var point = CGPoint(x: Double(seeded.integer(0...360)), y: Double(seeded.integer(40...380)))
                for _ in 0..<seeded.integer(2...12) {
                    point.x += Double(seeded.integer(-240...240)) / 8
                    point.y += Double(seeded.integer(-240...240)) / 8
                    scene.input.pointer = point
                    scene.step(interval)
                }
                if seeded.chance(70) { scene.input.pointer = nil }
            }
            for _ in 0..<seeded.integer(1...45) { scene.step(interval) }
            if seeded.chance(2) { scene.step(Double(seeded.integer(2_000...80_000))) }
        }
        return scene
    }

    /// 아무 일 없이 20분. 비율·쉬는 간격·반복 줄이기의 기억이 함께 돈다.
    static func quietSoak() -> Scene {
        let scene = Scene("아무 일 없이 20분", start: 77_000, seed: 41)
        scene.run(1_200_000, every: 190)
        return scene
    }
}

func motions() -> String {
    OfficeMotion.allCases.map { motion in
        let foreground = motion.hasForeground ? "\"\(motion.foregroundResourceName(frame: 0).dropLast(4))\"" : "null"
        return "\"\(motion.rawValue)\":{\"letter\":\"\(Scene.letters[motion]!)\",\"status\":\"\(motion.statusText)\","
            + "\"foreground\":\(foreground),\"durations\":[\(motion.durationsMilliseconds.map(String.init).joined(separator: ","))]}"
    }.joined(separator: ",\n")
}

let arguments = CommandLine.arguments
precondition(arguments.count == 3, "맥 원본의 경로와 sha256이 필요하다")
print("""
{"version":1,
"source":{"path":"\(arguments[1])","sha256":"\(arguments[2])"},
"motions":{
\(motions())},
"scenes":[
\(Scenes.all().map(\.line).joined(separator: ",\n"))]}
""")
