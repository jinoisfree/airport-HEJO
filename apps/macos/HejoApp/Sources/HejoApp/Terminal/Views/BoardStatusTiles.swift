import SwiftUI

extension BoardDisplayKind {
    /// 주제 행 STATUS 글자판의 색. 작업 중(BOARDING)은 초록, 새 답 도착(ARRIVED)은 파랑이다.
    var boardInk: Color {
        switch self {
        case .paging: TerminalPalette.boardAmber
        case .arrived: TerminalPalette.boardBlue
        case .boarding: TerminalPalette.boardGreen
        case .error: Color(hex: 0xFF716E)
        case .departed: Color(hex: 0x959FAD)
        }
    }

    func animates(reduceMotion: Bool) -> Bool {
        !reduceMotion && self != .departed
    }

    func flipPhase(at seconds: Double) -> Double {
        let slot: Double = switch self {
        case .paging: 0
        case .arrived: 1
        case .boarding: 2
        case .error: 3
        case .departed: 0
        }
        let shifted = seconds.truncatingRemainder(dividingBy: BoardFlip.period) - slot * BoardFlip.period / 4
        return shifted < 0 ? shifted + BoardFlip.period : shifted
    }
}

enum BoardFlip: Equatable {
    case still
    case upper(Double)
    case lower(Double)

    static let period = 7.6
    private static let stagger = 0.118
    private static let halfTurn = 0.4
    private static let rebound = 0.12
    static let activeDuration = Double(BoardText.statusCellCount - 1) * stagger + 2 * halfTurn + rebound

    static func frame(at phase: Double, index: Int, character: Character) -> Self {
        let t = phase - Double(index) * stagger
        guard character != " ", t >= 0 else { return .still }
        if t < halfTurn {
            let progress = t / halfTurn
            return .upper(-90 * progress * progress)
        }
        if t < 2 * halfTurn {
            let remaining = 2 - t / halfTurn
            return .lower(90 * remaining * remaining)
        }
        if t < 2 * halfTurn + rebound {
            return .lower(8 * sin(.pi * (t - 2 * halfTurn) / rebound))
        }
        return .still
    }
}

/// 마지막 글자가 내려앉으면 다음 주기까지 프레임 갱신을 건너뛴다.
private struct BoardFlipSchedule: TimelineSchedule {
    let kind: BoardDisplayKind

    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        sequence(first: startDate) { date in
            let phase = kind.flipPhase(at: date.timeIntervalSinceReferenceDate)
            let step = 1.0 / 60
            let delay = phase < BoardFlip.activeDuration ? step : max(step, BoardFlip.period - phase)
            return date.addingTimeInterval(delay)
        }
    }
}

struct BoardStatusTiles: View {
    let presentation: BoardPresentation
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        let kind = presentation.kind
        let cells = BoardText.statusCells(kind.rawValue)
        Group {
            if kind.animates(reduceMotion: reduceMotion) {
                TimelineView(BoardFlipSchedule(kind: kind)) { context in
                    let phase = kind.flipPhase(at: context.date.timeIntervalSinceReferenceDate)
                    HStack(spacing: 1) {
                        ForEach(cells.indices, id: \.self) { index in
                            BoardStatusCell(
                                character: cells[index], ink: kind.boardInk,
                                flip: .frame(at: phase, index: index, character: cells[index]))
                        }
                    }
                }
            } else {
                FlapTiles(cells: cells, ink: kind.boardInk)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.rawValue)
    }
}

private struct BoardStatusCell: View {
    let character: Character
    let ink: Color
    let flip: BoardFlip

    var body: some View {
        face.overlay {
            switch flip {
            case .still: EmptyView()
            case let .upper(angle): flap(top: true, angle: angle)
            case let .lower(angle): flap(top: false, angle: angle)
            }
        }
        .overlay(Rectangle().fill(.black.opacity(0.65)).frame(height: 1))
    }

    private var face: some View {
        Text(String(character))
            .font(.mono(11, .semibold))
            .foregroundStyle(ink)
            .frame(width: 12, height: 20)
            .background(TerminalPalette.boardTile, in: RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.06), lineWidth: 1))
    }

    // 고정된 다음 판 위에서 같은 글자를 인쇄한 반쪽만 중앙 축을 따라 넘어간다.
    private func flap(top: Bool, angle: Double) -> some View {
        face.frame(height: 10, alignment: top ? .top : .bottom)
            .clipped()
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0),
                              anchor: top ? .bottom : .top, perspective: 0.24)
            .shadow(color: .black.opacity(0.6 * abs(angle) / 90), radius: 1, y: 1)
            .frame(height: 20, alignment: top ? .top : .bottom)
    }
}
