import HejoCore
import SwiftUI

/// 탑승권에 나오는 직원 얼굴. 실패면 흐린 회색이다.
private struct TicketFace: View {
    let profile: String
    let name: String
    let size: CGFloat
    let phase: TicketPhase?

    var body: some View {
        AvatarView(profile: profile, name: name, size: size)
            .grayscale(phase == .failed ? 0.75 : 0)
            .colorMultiply(Color(white: phase == .failed ? 0.8 : 1))
    }
}

/// 앞자리 직원의 큰 사진과 상태 표시. 작업 중이면 까딱이고, 내 답이 필요하면 뛰고, 결과 도착과 실패에는 한 번 반응한다.
struct TicketPortrait: View {
    static let size: CGFloat = 40

    let profile: String
    let name: String
    let phase: TicketPhase
    let flippedAt: Date?
    let swappedAt: Date?
    /// 화면에 보이고 동작 줄이기가 아닌가.
    let moves: Bool
    @Environment(\.ticketNow) private var fixedNow

    var body: some View {
        let loops = TicketMotion.loops(phase)
        let moving = moves && (loops || flippedAt != nil || swappedAt != nil)
        TimelineView(.animation(minimumInterval: TicketMotion.step, paused: !moving)) { timeline in
            let now = fixedNow ?? timeline.date
            let flip = moving ? flippedAt.map(now.timeIntervalSince) : nil
            let swap = TicketMotion.swap(at: moving ? swappedAt.map(now.timeIntervalSince) : nil)
            let pose = TicketMotion.pose(phase, at: loops && moving ? now.timeIntervalSinceReferenceDate : flip)
            // 내 답 필요는 표시까지 함께 뛰고, 나머지는 얼굴만 움직인다.
            let together = phase.symbol != nil && loops
            TicketFace(profile: profile, name: name, size: Self.size, phase: phase)
                .scaleEffect(0.6 + 0.4 * swap)
                .opacity(0.2 + 0.8 * swap)
                .rotationEffect(.degrees(pose.degrees))
                .offset(x: pose.x, y: together ? 0 : pose.y)
                .overlay(alignment: .bottomTrailing) {
                    TicketMark(phase: phase).scaleEffect(TicketMotion.markScale(at: flip)).offset(x: 4, y: 3)
                }
                .offset(y: together ? pose.y : 0)
        }
        .frame(width: Self.size, height: Self.size)
    }
}

/// 큰 사진 오른쪽 아래의 `!`·`✓`. 작업 중과 멈춤에는 없다.
private struct TicketMark: View {
    let phase: TicketPhase
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let symbol = phase.symbol {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .black))
                .foregroundStyle(Color(hex: 0x0B0D12))
                .frame(width: 15, height: 15)
                .background(TicketTone.color(phase, scheme: scheme), in: Circle())
                .background { Circle().fill(TicketTone.card(scheme: scheme)).padding(-2) }
        }
    }
}

private extension TicketPhase {
    var symbol: String? {
        switch self {
        case .asking, .failed: "exclamationmark"
        case .arrived: "checkmark"
        case .working, .stopped: nil
        }
    }
}

/// 앞자리에 없는 직원의 작은 사진. 상태색 고리가 있고, 먼저 끝난 직원은 고리가 없다. 누르면 그 직원의 주제로 간다.
struct TicketMates: View {
    private static let gap: CGFloat = 5
    private static let leading: CGFloat = 2

    let mates: [TicketHolder]
    let compact: Bool
    let displayName: (String) -> String
    let open: (DelegationLink) -> Void
    /// 작은 사진을 누르고 있는지. 누르는 동안 앞자리가 바뀌면 누르던 사진이 없어진다.
    var pressing: (Bool) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.palette) private var palette

    static func limit(compact: Bool) -> Int { compact ? 2 : 3 }
    static func size(compact: Bool) -> CGFloat { compact ? 16 : 20 }

    /// 작은 사진과 `+N`이 차지하는 폭.
    static func width(count: Int, compact: Bool) -> CGFloat {
        count == 0 ? 0 : leading + CGFloat(min(count, limit(compact: compact) + 1)) * (size(compact: compact) + gap)
    }

    var body: some View {
        let size = Self.size(compact: compact)
        let hidden = mates.count - Self.limit(compact: compact)
        HStack(spacing: Self.gap) {
            ForEach(mates.prefix(Self.limit(compact: compact))) { mate in
                Button { open(mate.link) } label: {
                    TicketFace(
                        profile: mate.link.profile, name: displayName(mate.link.profile), size: size, phase: mate.phase)
                        .background { if let phase = mate.phase { ring(TicketTone.color(phase, scheme: scheme)) } }
                        .contentShape(Circle())
                }
                .buttonStyle(TicketPressStyle(shrinks: true, pressing: pressing))
                .onDisappear { pressing(false) }
            }
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(.mono(compact ? 8 : 9, .bold))
                    .foregroundStyle(palette.cardInk)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: size, height: size)
                    .background(palette.cardInk.opacity(0.12), in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .padding(.leading, Self.leading + Self.gap)
    }

    private func ring(_ color: Color) -> some View {
        ZStack {
            Circle().fill(color).padding(-2.5)
            Circle().fill(TicketTone.card(scheme: scheme)).padding(-1.5)
        }
    }
}
