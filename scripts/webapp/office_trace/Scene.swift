// 기록 한 장면. 맥 원본(OfficePlayback)에 입력을 차례로 넣고, 넣은 것과 나온 컷을 모두 남긴다.
import CoreGraphics
import Foundation

/// 앱의 `PetSignals` 대신 쓰는 타입. 웹앱이 넣는 세 신호만 있다.
struct PetSignals: Equatable, Sendable {
    var asked = false
    var awaitingReply = false
    var working = false
}

/// 씨앗이 같으면 늘 같은 수열(SplitMix64).
struct Seeded {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// `range` 안의 정수.
    mutating func integer(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func chance(_ percent: Int) -> Bool { integer(1...100) <= percent }
    mutating func pick<T>(_ values: [T]) -> T { values[integer(0...(values.count - 1))] }
}

/// 정한 수를 먼저 주고, 다 쓰면 씨앗에서 뽑는다. 준 수와 그때의 순번을 남긴다.
final class Dice {
    private var planned: ArraySlice<Double>
    private var seeded: Seeded
    var tick = 0
    private(set) var log: [(tick: Int, value: Double)] = []

    init(planned: [Double], seed: UInt64) {
        self.planned = planned[...]
        seeded = Seeded(state: seed)
    }

    func next() -> Double {
        let value = planned.popFirst() ?? Double(seeded.integer(0...9999)) / 10_000
        log.append((tick, value))
        return value
    }
}

/// 시각은 밀리초, 좌표는 웹(y가 아래로 커짐)으로 적는다. 맥 원본에 넣을 때 초와 y가 위로 커지는 좌표로 바꾼다.
final class Scene {
    struct Input: Equatable {
        var signals = PetSignals()
        var pointer: CGPoint?
        var box: CGRect? = CGRect(x: 16, y: 71.5, width: 178.5, height: 138)
        var reduced = false
        /// 밖에서 아는 마지막 활동 시각. 맥의 재생 상태에는 없는 입력이라, 있으면 `OfficeIdle`에 바로 넣는다.
        var quietSince: Double?
    }

    static let letters: [OfficeMotion: String] = [
        .look: "l", .work: "w", .glasses: "g", .phone: "p", .sleep: "s",
        .scrollMusic: "m", .scrollHeart: "h", .phoneDrop: "d", .phoneHunt: "f",
    ]

    var input: Input
    let start: Double
    private let name: String
    private let dice: Dice
    private var now: Double
    private var tick = 0
    private var playback: OfficePlayback
    private var idle: OfficeIdle?
    private var recorded: Input?
    private var steps: [(count: Int, step: Double)] = []
    private var inputs: [String] = []
    private var frames: [(token: String, count: Int)] = []

    /// 처음 한 번을 그린 상태로 시작한다. `draws`를 다 쓰면 `seed`에서 난수를 뽑는다.
    init(_ name: String, start: Double = 0, input: Input = Input(), draws: [Double] = [], seed: UInt64 = 1) {
        self.name = name
        self.input = input
        self.start = start
        now = start
        let dice = Dice(planned: draws, seed: seed)
        self.dice = dice
        playback = OfficePlayback(random: dice.next)
        step(0)
    }

    /// `milliseconds`만큼 지난 뒤 한 번 그린다.
    func step(_ milliseconds: Double) {
        now += milliseconds
        dice.tick = tick
        if steps.last?.step == milliseconds { steps[steps.count - 1].count += 1 } else { steps.append((1, milliseconds)) }
        record(input)
        record(frame(at: now / 1000))
        tick += 1
    }

    func run(_ milliseconds: Double, every interval: Double) {
        for _ in 0..<Int((milliseconds / interval).rounded(.up)) { step(interval) }
    }

    /// 시작에서 `milliseconds` 지난 시각으로 간다. 밀린 행동을 버리지 않게 30초씩 나눠 간다.
    func go(to milliseconds: Double) {
        while start + milliseconds - now > 30_000 { step(30_000) }
        step(start + milliseconds - now)
    }

    /// 입력을 바꾸고 곧바로 그린 뒤 조금 더 본다.
    func change(_ edit: (inout Input) -> Void) {
        edit(&input)
        step(40)
        step(35)
    }

    private func frame(at time: TimeInterval) -> OfficeFrame {
        if let quietSince = input.quietSince {
            var routine = idle ?? OfficeIdle(start: time, random: dice.next)
            let frame = routine.frame(at: time, quietSince: max(start, quietSince) / 1000, random: dice.next)
            idle = routine
            return frame
        }
        return playback.update(
            now: time, signals: input.signals,
            pointer: input.pointer.map { CGPoint(x: $0.x, y: -$0.y) },
            box: input.box.map {
                CGRect(x: $0.origin.x, y: -($0.origin.y + $0.size.height), width: $0.size.width, height: $0.size.height)
            },
            reduceMotion: input.reduced)
    }

    private func record(_ frame: OfficeFrame) {
        precondition(frame.gazing == (frame.picture == .look), "look 그림은 따라볼 때만 나온다")
        let index = String(frame.index, radix: 36)
        let token = Self.letters[frame.motion]! + Self.letters[frame.picture]! + (index.count < 2 ? "0" : "") + index
        if frames.last?.token == token { frames[frames.count - 1].count += 1 } else { frames.append((token, 1)) }
    }

    /// 앞 순번과 달라진 입력만 남긴다.
    private func record(_ input: Input) {
        var changes: [String] = []
        if recorded?.signals != input.signals {
            let signals = [input.signals.asked, input.signals.awaitingReply, input.signals.working]
            changes.append("\"signals\":[" + signals.map { $0 ? "1" : "0" }.joined(separator: ",") + "]")
        }
        if recorded?.pointer != input.pointer {
            changes.append("\"pointer\":" + json(input.pointer.map { [$0.x, $0.y] }))
        }
        if recorded == nil || recorded?.box != input.box {
            let box = input.box.map { [$0.origin.x, $0.origin.y, $0.size.width, $0.size.height] }
            changes.append("\"box\":" + json(box))
        }
        if recorded?.reduced != input.reduced { changes.append("\"reduced\":\(input.reduced)") }
        if recorded?.quietSince != input.quietSince { changes.append("\"quietSince\":" + json(input.quietSince!)) }
        recorded = input
        if !changes.isEmpty { inputs.append("[\(tick),{\(changes.joined(separator: ","))}]") }
    }

    var line: String {
        let rows = stride(from: 0, to: frames.count, by: 24).map { from in
            "\"" + frames[from..<min(from + 24, frames.count)].map { $0.token + ($0.count > 1 ? String($0.count) : "") }
                .joined(separator: " ") + "\""
        }
        return """
        {"name":"\(name)","start":\(json(start)),
        "steps":[\(steps.map { "[\($0.count),\(json($0.step))]" }.joined(separator: ","))],
        "inputs":[\(inputs.joined(separator: ","))],
        "draws":[\(dice.log.map { "[\($0.tick),\(json($0.value))]" }.joined(separator: ","))],
        "frames":[
        \(rows.joined(separator: ",\n"))]}
        """
    }
}

/// 다시 읽으면 같은 값이 되는 가장 짧은 글자. 수가 아니면 `null`.
func json(_ value: Double) -> String {
    guard value.isFinite else { return "null" }
    return value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : "\(value)"
}

func json(_ values: [CGFloat]?) -> String {
    values.map { "[" + $0.map { json(Double($0)) }.joined(separator: ",") + "]" } ?? "null"
}
