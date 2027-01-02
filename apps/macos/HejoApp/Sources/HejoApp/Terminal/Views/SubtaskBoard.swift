import HejoCore
import SwiftUI

struct SubtaskFold: Equatable {
    private(set) var tasks: TopicSubtasks
    private(set) var open: Bool
    private var manual = false

    init(_ tasks: TopicSubtasks) {
        self.tasks = tasks
        open = tasks.items.contains { $0.state == .working || $0.state == .blocked }
    }

    mutating func toggle() {
        manual = true
        open.toggle()
    }

    mutating func update(_ next: TopicSubtasks) {
        // revision은 같은 일의 단계가 바뀌어도 달라진다.
        let previous = Set(tasks.items.map(\.id))
        if next.items.allSatisfy({ !previous.contains($0.id) }) ||
            (tasks.items.allSatisfy({ $0.state == .done }) && next.items.contains { $0.state != .done }) {
            self = Self(next)
            return
        }
        tasks = next
        guard !manual else { return }
        if next.items.allSatisfy({ $0.state == .done }) { open = false }
        else if next.items.contains(where: { $0.state == .working || $0.state == .blocked }) { open = true }
    }

    func height(line: CGFloat) -> CGFloat {
        open ? line * CGFloat(tasks.items.count) + SubtaskBoard.bottom : 0
    }

    var summary: String {
        let items = tasks.items
        let counts = [
            ("진행", items.filter { $0.state == .working }.count),
            ("대기", items.filter { $0.state == .waiting }.count),
            ("막힘", items.filter { $0.state == .blocked }.count),
            ("끝남", items.filter { $0.state == .done }.count),
            ("상태 미확인", items.filter { $0.state == .unknown }.count),
        ]
        let states = counts.compactMap { title, count in count > 0 ? "\(title) \(count)" : nil }
        return (["작업 \(items.count)"] + states).joined(separator: " · ")
    }
}

extension TopicSubtasks.Item {
    var detail: String {
        switch state {
        case .waiting: "대기 중"
        case .blocked: "막힘"
        case .done: "끝남"
        case .unknown: "상태 미확인"
        case .working:
            switch phase {
            case .building: "만드는 중"
            case .reviewing: "검증 중"
            case .fixing: "고치는 중"
            case nil: "작업 중"
            }
        }
    }

    func modelLabel(narrow: Bool) -> String {
        guard let model, !model.isEmpty else { return "" }
        guard let reasoning, !reasoning.isEmpty else { return model }
        return model + " " + (narrow ? reasoning.prefix(1).uppercased() : reasoning)
    }
}

/// 0초에 빛이 점에 도착한다. 도착 직전부터 밝아지고 이후에 천천히 식는다.
struct BranchPulse {
    let light: Double
    let intensity: Double

    init(seconds: Double, index: Int) {
        let cycle = (seconds - 0.71 * Double(index)) / 2.8
        let age = cycle - floor(cycle)
        let until = age == 0 ? 0 : 1 - age
        light = max(0, 1 - until / 0.68)
        intensity = max(0, 1 - min(until / 0.09, age / 0.31))
    }
}

/// 높이 보간 중에도 실제 배치와 비행기 경로가 같은 높이를 본다.
struct SubtaskReveal: View, Animatable {
    let tasks: TopicSubtasks?
    let visible: Bool
    let instructions: InstructionDisplay
    let line: CGFloat
    nonisolated var height: CGFloat
    nonisolated var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    var body: some View {
        if height > 0, let tasks {
            SubtaskBoard(tasks: tasks, visible: visible, instructions: instructions, line: line)
                .frame(height: height, alignment: .top).clipped()
        }
    }
}

struct SubtaskBoard: View {
    let tasks: TopicSubtasks
    let visible: Bool
    let instructions: InstructionDisplay
    @EffectiveReduceMotion private var reduced
    let line: CGFloat
    private var font: CGFloat { line / Self.baseLine * 11.5 }

    // macOS에서는 고정 크기의 글꼴이 Dynamic Type 환경을 따라 커지지 않는다.
    static func lineHeight(_ size: DynamicTypeSize) -> CGFloat {
        if size.isAccessibilitySize { return baseLine * 1.4 }
        if size >= .xxLarge { return baseLine * 1.2 }
        return baseLine
    }

    nonisolated static let baseLine: CGFloat = 30
    nonisolated static let bottom: CGFloat = 8
    private static let trailingPadding: CGFloat = 12
    @Environment(\.boardFrameTime) private var frameTime
    @Local private var mounted = false
    @Local private var finished = 0.0

    private var starts: [Int: Double] {
        guard visible && !reduced else { return [:] }
        let now = max(finished, frameTime ?? Date.timeIntervalSinceReferenceDate)
        var result: [Int: Double] = [:]
        for (index, item) in tasks.items.enumerated() {
            if let start = instructions.unread[item.id]?.start, now < start + InstructionLight.duration {
                result[index] = start
            }
        }
        return result
    }

    var body: some View {
        let active = starts
        let end = active.values.min().map { $0 + InstructionLight.duration }
        HStack(spacing: 5) {
            let working = tasks.items.indices.filter { tasks.items[$0].state == .working }
            ZStack {
                if let frameTime {
                    Self.lights(working, line: line, seconds: frameTime, still: reduced || Self.carrying(active, at: frameTime))
                } else if visible && mounted && !reduced && !working.isEmpty {
                    SceneCanvas(interval: WaitingFlightLayer.interval) { date, _ in
                        let now = date.timeIntervalSinceReferenceDate
                        let carrying = Self.carrying(active, at: now)
                        return Self.lights(working, line: line, seconds: now, still: carrying)
                    }
                } else {
                    Self.lights(working, line: line, seconds: 0, still: true)
                }
                VStack(spacing: 0) {
                    ForEach(tasks.items) { item in
                        mark(item.state).frame(width: 16, height: line)
                    }
                }.offset(x: 16)
            }
            .frame(width: 48, height: line * CGFloat(tasks.items.count))
            .background {
                Self.tracks(count: tasks.items.count, line: line)
            }
            .accessibilityHidden(true)
            GeometryReader { proxy in
                let narrow = proxy.size.width + 53 + Self.trailingPadding <= 360
                VStack(spacing: 0) {
                    ForEach(tasks.items) { item in
                        let notice = instructions.unread[item.id]
                        let lit = notice?.start.map { active.values.contains($0) } ?? false
                        let label = [item.title, item.detail, item.modelLabel(narrow: false), notice == nil ? "" : "새 지시"]
                            .filter { !$0.isEmpty }.joined(separator: ", ")
                        HStack(spacing: 6) {
                            HStack(spacing: 5) {
                                Text(item.title).font(.system(size: font))
                                    .foregroundStyle(TerminalPalette.boardText)
                                Circle().fill(InstructionLight.ice).frame(width: 4, height: 4)
                                    .opacity(notice == nil || lit ? 0 : 1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            let model = item.modelLabel(narrow: narrow)
                            if !model.isEmpty {
                                SubtaskModelLayout(limit: proxy.size.width * 0.45) {
                                    Text(model)
                                        .font(.system(size: font * (narrow ? 9.5 : 10) / 11.5))
                                        .foregroundStyle(Color(hex: 0xA0A9AD))
                                }
                                .layoutPriority(1)
                            }
                        }
                        .lineLimit(1).frame(height: line)
                        .contentShape(Rectangle()).help(label)
                        .accessibilityElement(children: .ignore).accessibilityLabel(label)
                        .modifier(InstructionReceipt(notice: notice, enabled: !lit && instructions.canRead && visible) {
                            instructions.read(item.id, $0)
                        })
                    }
                }
            }
            .frame(height: line * CGFloat(tasks.items.count))
        }
        .padding(.trailing, Self.trailingPadding)
        .overlay {
            if let end {
                Group {
                    if mounted && frameTime == nil {
                        SceneCanvas(interval: WaitingFlightLayer.interval) { date, _ in
                            InstructionLight.canvas(active, line: line, now: date.timeIntervalSinceReferenceDate)
                        }
                    } else {
                        InstructionLight.canvas(active, line: line, now: frameTime ?? Date.timeIntervalSinceReferenceDate)
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
                .task(id: end) {
                    guard frameTime == nil else { return }
                    do {
                        try await Task.sleep(for: .seconds(max(0, end - Date.timeIntervalSinceReferenceDate)))
                        try Task.checkCancellation()
                        finished = end
                    } catch { return }
                }
            }
        }
        .padding(.bottom, Self.bottom)
        .onAppear { mounted = true }.onDisappear { mounted = false }
    }

    @ViewBuilder private func mark(_ state: TopicSubtasks.Item.State) -> some View {
        switch state {
        case .working: Color.clear
        case .blocked:
            ZStack {
                Path { path in
                    path.addLines([CGPoint(x: 4, y: 0), CGPoint(x: 9, y: 0), CGPoint(x: 13, y: 4),
                                   CGPoint(x: 13, y: 9), CGPoint(x: 9, y: 13), CGPoint(x: 4, y: 13),
                                   CGPoint(x: 0, y: 9), CGPoint(x: 0, y: 4)])
                    path.closeSubpath()
                }.fill(TerminalPalette.error)
                Capsule().fill(TerminalPalette.boardBackground).frame(width: 7, height: 2)
            }.frame(width: 13, height: 13)
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(Self.green.opacity(0.8))
        case .waiting, .unknown: Circle().stroke(Color.white.opacity(0.32)).frame(width: 8, height: 8)
        }
    }

    nonisolated private static let green = Color(hex: 0x70DDA8)

    static func tracks(count: Int, line: CGFloat) -> Canvas<EmptyView> {
        Canvas { context, _ in
            var path = Path()
            for index in 0..<count {
                let y = CGFloat(index) * line
                path.move(to: CGPoint(x: 12, y: y))
                path.addLine(to: CGPoint(x: 12, y: y + line / 2 - 5))
                path.addQuadCurve(to: CGPoint(x: 17, y: y + line / 2),
                                  control: CGPoint(x: 12, y: y + line / 2))
                path.addLine(to: CGPoint(x: 32, y: y + line / 2))
                if index + 1 < count {
                    path.move(to: CGPoint(x: 12, y: y + line / 2 - 5))
                    path.addLine(to: CGPoint(x: 12, y: y + line))
                }
            }
            context.stroke(path, with: .color(Self.green.opacity(0.36)), lineWidth: 1)
        }
    }

    static func carrying(_ starts: [Int: Double], at now: Double) -> Bool {
        starts.values.contains { now >= $0 && now < $0 + InstructionLight.travel }
    }

    static func lights(_ working: [Int], line: CGFloat, seconds: Double, still: Bool = false) -> Canvas<EmptyView> {
        Canvas { context, _ in
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ opacity: Double) {
                let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(green.opacity(opacity)))
            }
            for i in working {
                let pulse = BranchPulse(seconds: seconds, index: i)
                let y = (CGFloat(i) + 0.5) * line
                let power = still ? 0.0 : pulse.intensity
                if !still && pulse.light > 0 {
                    // 42%까지 부모에서 내려오고 52%에 모서리를 지난다.
                    let travel = pulse.light * 0.68
                    let trunk = min(1, travel / 0.42)
                    let bend = min(1, max(0, (travel - 0.42) / 0.10))
                    let branch = max(0, (travel - 0.52) / 0.16)
                    let x = 12 + 5 * bend * bend + 23 * branch
                    let top = (y - 5) * trunk
                    let dy = 5 * bend * (2 - bend)
                    dot(x, top + dy, 1.6, min(0.95, travel * 5))
                }
                dot(40, y, 7, 0.12 * power)
                dot(40, y, 3.1 + 1.2 * power, 0.68 + 0.32 * power)
            }
        }
    }
}


/// 모델 글자의 자연 너비를 쓰고, 긴 이름만 오른쪽 칸의 상한에서 줄인다.
private struct SubtaskModelLayout: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let text = subviews[0]
        let width = min(limit, text.sizeThatFits(.unspecified).width)
        let height = text.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
