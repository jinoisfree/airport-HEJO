import HejoCore
import SwiftUI

/// 움직임은 수신 순간부터 화면 시계로 잰다. 지시 번호는 같은 시각의 읽음도 구분한다.
struct InstructionNotice: Equatable {
    let stamp: Date
    var start: TimeInterval?
    var instructionID: String? = nil
    var hasAnimated = false
    var liveRecovery: UUID? = nil
    var recoveredFromPage = false
}

struct InstructionInbox: Equatable {
    enum RecoveryInput { case live(UUID), page(UUID) }

    private struct RecoveryBaseline: Equatable {
        let id: UUID
        let times: [String: Date]
        let hadBaseline: Bool
        var sawLive = false
    }

    private var hasBaseline = false
    private var latest: [String: Date] = [:]
    private var seenInstructions: [String: Set<String>] = [:]
    private var previousRows: Set<String> = []
    private var pending: [String: [InstructionNotice]] = [:]
    private var recovery: RecoveryBaseline?

    var unread: [String: InstructionNotice] { pending.compactMapValues(\.first) }
    var unreadCount: Int { pending.values.reduce(0) { $0 + $1.count } }
    var sawLiveDuringRecovery: Bool { recovery?.sawLive == true }

    mutating func beginRecovery(_ id: UUID) { recovery = RecoveryBaseline(id: id, times: latest, hadBaseline: hasBaseline) }

    mutating func endRecovery(_ id: UUID) {
        if recovery?.id == id { recovery = nil }
    }

    mutating func receive(_ tasks: TopicSubtasks, animate: Bool, now: TimeInterval, ordered: Bool = false,
                          recoveryInput: RecoveryInput? = nil) {
        let recoveringPage: UUID?
        let liveRecovery: UUID?
        switch recoveryInput {
        case .page(let id):
            guard recovery?.id == id, recovery?.hadBaseline == true else { return }
            recoveringPage = id
            liveRecovery = nil
        case .live(let id):
            if recovery?.id != id { beginRecovery(id) }
            recovery?.sawLive = true
            recoveringPage = nil
            liveRecovery = id
        case nil:
            recoveringPage = nil
            liveRecovery = nil
        }
        let ids = Set(tasks.items.map(\.id))
        if recoveringPage == nil { pending = pending.filter { ids.contains($0.key) } }
        // 한 번에 생긴 갈래들은 순서에 관계없이 직전 목록까지의 최댓값과 비교한다.
        let times = recoveringPage == nil ? latest : recovery?.times ?? [:]
        let previousMax = times.values.max()
        var offset = 0.0
        for item in tasks.items {
            if recoveringPage != nil && (item.instructionID == nil || (sawLiveDuringRecovery && !previousRows.contains(item.id))) {
                continue
            }
            guard let text = item.instructedAt, let stamp = Timestamp.date(from: text) else { continue }
            let ownStamp = times[item.id]
            let threshold = ownStamp ?? previousMax ?? .distantPast
            // 한 갈래에서 본 시각은 이미 읽었다. 미리 표시된 다른 갈래는 같은 시각에도 별도다.
            let firstForKnownRow = ownStamp == nil && previousRows.contains(item.id) && stamp == threshold
            let isNewTime = stamp > threshold || firstForKnownRow
            let isNew: Bool
            if let number = item.instructionID {
                let seen = seenInstructions[item.id]
                if seen?.contains(number) == true {
                    if ordered, var queue = pending[item.id], let index = queue.firstIndex(where: {
                        $0.instructionID == number && $0.recoveredFromPage && $0.start == nil && !$0.hasAnimated
                    }) {
                        var confirmed = queue.remove(at: index)
                        confirmed.recoveredFromPage = false
                        confirmed.liveRecovery = liveRecovery
                        queue.append(confirmed)
                        pending[item.id] = queue
                    }
                    continue
                }
                seenInstructions[item.id, default: []].insert(number)
                // 시각만 알던 지시에 처음 번호가 붙는 경우에도 다시 알리지 않는다.
                let firstNumberForNewRow = ownStamp == nil && stamp == threshold
                isNew = (seen != nil && (ordered || stamp >= threshold)) || isNewTime || firstNumberForNewRow
            } else {
                guard seenInstructions[item.id] == nil else { continue }
                isNew = isNewTime
            }
            latest[item.id] = max(stamp, latest[item.id] ?? .distantPast)
            guard hasBaseline, isNew else { continue }
            let queued = item.instructionID != nil && pending[item.id] != nil
            let notice = InstructionNotice(stamp: stamp, start: animate && !queued ? now + offset : nil,
                                           instructionID: item.instructionID, liveRecovery: liveRecovery,
                                           recoveredFromPage: recoveringPage != nil)
            if queued {
                if let recoveringPage, let position = pending[item.id]?.firstIndex(where: {
                    $0.liveRecovery == recoveringPage && $0.stamp >= stamp
                }) {
                    pending[item.id]?.insert(notice, at: position)
                } else { pending[item.id]?.append(notice) }
            } else {
                pending[item.id] = [notice]
                offset += InstructionLight.stagger
            }
        }
        if recoveringPage == nil { previousRows = ids }
        hasBaseline = true
    }

    mutating func stop(now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        for key in Array(pending.keys) {
            guard let notice = pending[key]?.first, let start = notice.start else { continue }
            if notice.instructionID != nil && start <= now { pending[key]?[0].hasAnimated = true }
            pending[key]?[0].start = nil
        }
    }

    mutating func present(_ ids: [String], now: TimeInterval) {
        var offset = 0.0
        for id in ids {
            guard let notice = pending[id]?.first, notice.instructionID != nil,
                  notice.start == nil, !notice.hasAnimated else { continue }
            pending[id]?[0].start = now + offset
            offset += InstructionLight.stagger
        }
    }

    mutating func discardUnread() { pending.removeAll() }

    mutating func read(_ id: String, notice: InstructionNotice, nextStart: TimeInterval? = nil) {
        guard var queue = pending[id], queue.first == notice else { return }
        queue.removeFirst()
        if queue.isEmpty { pending[id] = nil }
        else {
            queue[0].start = nextStart
            pending[id] = queue
        }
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
    var unreadCount: Int? = nil
    var summary: String { "새 지시 \(unreadCount ?? unread.count)건" }
}
