import HejoCore
import SwiftUI

/// 서버 시각은 중복 판정에만 쓴다. 움직임은 수신 순간부터 화면 시계로 잰다.
struct InstructionNotice: Equatable {
    let stamp: Date
    var start: TimeInterval?
}

struct InstructionInbox: Equatable {
    private var hasBaseline = false
    private var latest: [String: Date] = [:]
    private(set) var unread: [String: InstructionNotice] = [:]

    mutating func receive(_ tasks: TopicSubtasks, animate: Bool, now: TimeInterval) {
        let ids = Set(tasks.items.map(\.id))
        unread = unread.filter { ids.contains($0.key) }
        // 한 번에 생긴 갈래들은 순서에 관계없이 직전 목록까지의 최댓값과 비교한다.
        let previousMax = latest.values.max()
        var offset = 0.0
        for item in tasks.items {
            guard let text = item.instructedAt, let stamp = Timestamp.date(from: text),
                  stamp > (latest[item.id] ?? .distantPast) else { continue }
            let threshold = latest[item.id] ?? previousMax ?? .distantPast
            latest[item.id] = stamp
            guard hasBaseline, stamp > threshold else { continue }
            unread[item.id] = InstructionNotice(stamp: stamp, start: animate ? now + offset : nil)
            offset += InstructionLight.stagger
        }
        hasBaseline = true
    }

    mutating func stop() {
        for key in Array(unread.keys) { unread[key]?.start = nil }
    }

    mutating func read(_ id: String, notice: InstructionNotice) {
        if unread[id] == notice { unread[id] = nil }
    }
}

enum InstructionLight {
    static let travel = 0.9, flash = 0.95, sweep = 1.45, stagger = 0.145
    static let hold = 5.0, fade = 3.0
    static let duration = travel + hold + fade
    static let dwell = 2.0
    static let ice = Color(hex: 0xBEF1FF)

    static func glow(after seconds: Double) -> Double {
        guard seconds >= 0 else { return 0 }
        let t = min(1, max(0, (seconds - hold) / fade))
        return min(1, seconds / 0.25) * (1 - t * t * (3 - 2 * t))
    }

    static func canvas(_ starts: [Int: Double], line: CGFloat, now: Double) -> Canvas<EmptyView> {
        Canvas { context, size in
            for (index, start) in starts {
                let elapsed = now - start
                guard elapsed >= 0, elapsed < duration else { continue }
                let y = (CGFloat(index) + 0.5) * line
                let age = elapsed - travel
                if age < 0 {
                    var path = Path()
                    path.move(to: CGPoint(x: 12, y: 0))
                    path.addLine(to: CGPoint(x: 12, y: y - 5))
                    path.addQuadCurve(to: CGPoint(x: 17, y: y), control: CGPoint(x: 12, y: y))
                    path.addLine(to: CGPoint(x: 40, y: y))
                    let t = elapsed / travel
                    let end = t * t * (3 - 2 * t)
                    let beam = path.trimmedPath(from: max(0, end - 0.15), to: end)
                    context.stroke(beam, with: .color(ice.opacity(0.24)), style: .init(lineWidth: 7, lineCap: .round))
                    context.stroke(beam, with: .color(.white), style: .init(lineWidth: 3.6, lineCap: .round))
                    continue
                }
                let rect = CGRect(x: 30, y: y - line / 2 + 1, width: max(0, size.width - 36), height: line - 2)
                let band = Path(roundedRect: rect, cornerRadius: 6)
                let power = glow(after: age)
                context.fill(band, with: .linearGradient(
                    Gradient(colors: [ice.opacity(0.22 * power), ice.opacity(0.075 * power)]),
                    startPoint: CGPoint(x: 30, y: y), endPoint: CGPoint(x: size.width, y: y)))
                if age < sweep {
                    let x = (age / sweep * 1.6 - 0.3) * size.width
                    context.fill(band, with: .linearGradient(
                        Gradient(colors: [.clear, ice.opacity(0.26), .clear]),
                        startPoint: CGPoint(x: x - size.width * 0.28, y: y),
                        endPoint: CGPoint(x: x + size.width * 0.28, y: y)))
                }
                if age < flash {
                    let brightness = max(0, 1 - age / flash)
                    let radius = 4 + 3 * sin(.pi * min(1, age / flash * 2))
                    context.fill(Path(ellipseIn: CGRect(x: 40 - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                                 with: .color(.white.opacity(brightness)))
                }
            }
        }
    }
}

/// 읽음 대기는 각 줄이 실제로 보이는 동안만 유지한다.
struct InstructionReceipt: ViewModifier {
    let notice: InstructionNotice?
    let enabled: Bool
    let read: (InstructionNotice) -> Void
    @Local private var shown = false

    @ViewBuilder func body(content: Content) -> some View {
        if let notice, enabled {
            content
                .onGeometryChange(for: Bool.self) { proxy in
                    guard let viewport = proxy.bounds(of: .scrollView) else { return false }
                    return viewport.minY <= 0 && viewport.maxY >= proxy.size.height
                } action: { shown = $0 }
                .onDisappear { shown = false }
                .task(id: shown ? notice : nil) {
                    guard shown else { return }
                    do {
                        try await Task.sleep(for: .seconds(InstructionLight.dwell))
                        try Task.checkCancellation()
                        read(notice)
                    } catch { return }
                }
        } else {
            content
        }
    }
}

struct InstructionDisplay {
    var unread: [String: InstructionNotice] = [:]
    var canRead = false
    var read: (String, InstructionNotice) -> Void = { _, _ in }
    var summary: String { "새 지시 \(unread.count)건" }
}
