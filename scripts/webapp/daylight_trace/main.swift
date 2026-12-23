// seed 하나의 낮밤 계산 기록을 JSON 한 덩어리로 출력한다. trace.sh가 seed마다 한 번씩 부른다.
import SwiftUI

/// 2026년 네 계절의 한국 시각 0시(1970년부터의 초).
let seasons: [(name: String, midnight: Int)] = [
    ("03-20", 1_773_932_400), ("06-21", 1_781_967_600), ("09-23", 1_790_089_200), ("12-22", 1_797_865_200),
]

func json(_ flag: Bool) -> String { flag ? "true" : "false" }

/// [시각(ms), reduced, hour, seconds, coffee, snack, darkness, predawn, lights, roomTint, 비행체 이름, 진행도, 초당 횟수, 격자 시각(초)]
@MainActor func row(_ ms: Int, reduced: Bool) -> String {
    let date = Date(timeIntervalSince1970: Double(ms) / 1000)
    let state = OfficeDaylight(date: date, reduced: reduced)
    let flight = state.flight
    return "[" + [
        "\(ms)", json(reduced), "\(state.hour)", "\(state.seconds)", "\(state.coffee)", json(state.snack),
        "\(state.darkness)", "\(state.predawn)", "\(state.lights)", "\(OfficeScenery.roomTint(state))",
        flight.map { "\"\($0.name)\"" } ?? "null", flight.map { "\($0.progress)" } ?? "null",
        "\(OfficeDaylight.redrawRate(at: date, reduced: reduced))",
        "\(OfficeDaylight.gridDate(date, reduced: reduced).timeIntervalSince1970)",
    ].joined(separator: ",") + "]"
}

/// 한 구간에서 비행체가 처음 보이는 초와 이름: [구간, 초, 이름]
func plan(slot: Int) -> String {
    for second in 0..<75 {
        let date = Date(timeIntervalSince1970: Double(slot * 75 + second))
        if let flight = OfficeDaylight(date: date, reduced: false).flight { return "[\(slot),\(second),\"\(flight.name)\"]" }
    }
    fatalError("구간 \(slot)에 비행체가 없다")
}

func colors(_ scheme: ColorScheme) -> String {
    var values = EnvironmentValues()
    values.colorScheme = scheme
    let named: [(String, Color)] = [("indigo", .indigo), ("orange", .orange), ("yellow", .yellow), ("blue", .blue)]
    return "{" + named.map { name, color in
        let c = color.resolve(in: values)
        return "\"\(name)\":[" + [c.red, c.green, c.blue].map { "\(Int(($0 * 255).rounded()))" }.joined(separator: ",") + "]"
    }.joined(separator: ",") + "}"
}

if CommandLine.arguments.contains("colors") {
    print("{\"light\":\(colors(.light)),\"dark\":\(colors(.dark))}")
    exit(0)
}

var rows: [String] = []
// 비행체 구간 둘을 촘촘히(격자와 진행도).
for step in 0..<242 { rows.append(row((seasons[1].midnight + 43_200) * 1000 + step * 620, reduced: false)) }
// 나머지는 seed에 따라 달라지는 것이 비행체뿐이라 한 번만 남긴다.
if OfficeDaylight.seed == 0 {
    // 하루: 계절마다 15분 3.377초 간격(정각과 겹치지 않게).
    for season in seasons {
        for step in 0..<96 { rows.append(row(season.midnight * 1000 + step * 903_377, reduced: step % 4 == 3)) }
    }
    // 값이 꺾이는 시각의 바로 앞, 그 순간, 바로 뒤.
    for hour in [0, 3, 5, 6, 7, 12, 17, 18, 19, 20, 23] {
        for offset in [-1, 0, 1] { rows.append(row((seasons[3].midnight + hour * 3600) * 1000 + offset, reduced: false)) }
    }
    // 1970년 앞의 음수 시각.
    for ms in [-200_000_123, -1, 0] { rows.append(row(ms, reduced: false)) }
}

let first = seasons[3].midnight / 75
let plans = (first..<first + 120).map(plan(slot:))
print("{\"seed\":\(OfficeDaylight.seed),\n\"rows\":[\n\(rows.joined(separator: ",\n"))\n],\n\"plans\":[\(plans.joined(separator: ","))]}")
