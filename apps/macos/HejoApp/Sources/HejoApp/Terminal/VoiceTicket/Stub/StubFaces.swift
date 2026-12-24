import SwiftUI

/// 조각의 앞면: 편명과 바코드, 내 답이 필요하면 바코드 대신 `PAGING`. 왼쪽 점선과 바탕까지 그린다.
struct StubFront: View {
    let phase: TicketPhase
    let flightCode: String
    let width: CGFloat
    var barsMove = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.palette) private var palette

    var body: some View {
        let tone = TicketTone.color(phase, scheme: scheme)
        let ink = TicketTone.ink(phase, scheme: scheme)
        let card = TicketTone.card(scheme: scheme)
        VStack(spacing: 4) {
            // 좁은 조각(여러 명)에는 편명을 넣을 자리가 없다.
            if !TicketStub.isCompact(width) {
                // 높이는 제 크기로 두어야 폭이 모자랄 때만 글자가 준다.
                Text(flightCode).font(.mono(10, .bold)).lineLimit(1).minimumScaleFactor(0.5)
                    .fixedSize(horizontal: false, vertical: true).frame(height: 10)
                    .foregroundStyle(palette.cardInk)
            }
            if case .asking = phase {
                StubWord(text: "PAGING", width: width)
            } else if barsMove {
                TimelineView(.animation(minimumInterval: StubMotion.step)) { timeline in
                    StubBars(count: barCount, time: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                StubBars(count: barCount, time: nil)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 4)
        .frame(width: width, height: TicketStub.height)
        .background {
            card.overlay(tone.opacity(0.15)).overlay(alignment: .leading) {
                ZStack {
                    StubPerforation().stroke(card, style: StubPerforation.style)
                    StubPerforation().stroke(tone.opacity(0.42), style: StubPerforation.style)
                }
                .frame(width: 2)
            }
        }
    }

    private var barCount: Int { TicketStub.isCompact(width) ? 8 : 14 }
}

/// 뒤집힌 조각의 뒷면: 상태색으로 꽉 찬 바탕에 그림과 상태 단어. 실패는 위아래에 빗금 띠가 있다.
struct StubBack: View {
    let phase: TicketPhase
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme

    private static let hazard = Color(hex: 0x2B0A07)

    var body: some View {
        let failed = phase == .failed
        let tone = TicketTone.color(phase, scheme: scheme)
        VStack(spacing: failed ? 1.5 : 3) {
            Group {
                if failed { StubWarning(mark: tone) } else { StubCheck() }
            }
            .frame(width: 17, height: 14)
            StubWord(text: failed ? "ERROR" : "ARRIVED", width: width)
        }
        .foregroundStyle(scheme != .dark ? .white : failed ? Self.hazard : Color(hex: 0x0B1420))
        .frame(width: width, height: TicketStub.height)
        .background(tone)
        .overlay {
            if failed {
                VStack {
                    StubStripes().fill(Self.hazard).frame(height: 4).clipped()
                    Spacer()
                    StubStripes().fill(Self.hazard).frame(height: 4).clipped()
                }
                .opacity(0.8)
            }
        }
    }
}

struct StubBars: View {
    let count: Int
    let time: TimeInterval?

    private static let gap: CGFloat = 1.5

    var body: some View {
        let widths = (0..<count).map(StubMotion.barWidth)
        Canvas { context, size in
            var x: CGFloat = 0
            for (index, width) in widths.enumerated() {
                let height = size.height * StubMotion.barScale(index, at: time)
                let bar = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .foreground)
                x += width + Self.gap
            }
        }
        .frame(width: widths.reduce(0, +) + Self.gap * CGFloat(count - 1), height: StubMotion.barHeight)
    }
}

private struct StubWord: View {
    let text: String
    let width: CGFloat

    var body: some View {
        let size: CGFloat = TicketStub.isCompact(width) ? 7.5 : 9
        Text(text).font(.mono(size, .heavy)).tracking(TicketStub.isCompact(width) ? 0 : 0.5)
            .lineLimit(1).fixedSize().frame(height: size)
    }
}

/// 왼쪽 점선. 점 네 개가 조각의 위아래 끝에 맞는다.
private struct StubPerforation: Shape {
    static let style = StrokeStyle(lineWidth: 2, dash: [6, 16.0 / 3])

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}

/// 너비 4의 빗금을 4씩 띄워 55도로 세운다. 오른쪽 아래 모서리부터 시작한다.
private struct StubStripes: Shape {
    func path(in rect: CGRect) -> Path {
        let angle = 55 * Double.pi / 180
        let stripe = 4 / sin(angle)
        let lean = rect.height / tan(angle)
        return Path { path in
            for right in stride(from: rect.maxX, to: rect.minX - lean, by: -2 * stripe) {
                path.addLines([
                    CGPoint(x: right, y: rect.maxY), CGPoint(x: right + lean, y: rect.minY),
                    CGPoint(x: right + lean - stripe, y: rect.minY), CGPoint(x: right - stripe, y: rect.maxY),
                ])
                path.closeSubpath()
            }
        }
    }
}

/// 17×15 눈금으로 적은 그림을 놓인 칸에 맞춰 그린다.
private struct StubGlyph: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(width: 17, height: 15).scaleEffect(14.0 / 15).frame(width: 17, height: 14)
    }
}

private struct StubCheck: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 2.5, y: 8))
            path.addLine(to: CGPoint(x: 6.5, y: 12))
            path.addLine(to: CGPoint(x: 14.5, y: 2.5))
        }
        .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        .modifier(StubGlyph())
    }
}

private struct StubWarning: View {
    /// 세모 안의 느낌표는 바탕색으로 뚫린 것처럼 보인다.
    let mark: Color

    var body: some View {
        let triangle = Path { path in
            path.addLines([CGPoint(x: 8.5, y: 0.8), CGPoint(x: 16, y: 14), CGPoint(x: 1, y: 14)])
            path.closeSubpath()
        }
        ZStack {
            triangle.fill()
            triangle.stroke(style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
            Path { path in
                path.move(to: CGPoint(x: 8.5, y: 5.2))
                path.addLine(to: CGPoint(x: 8.5, y: 9.2))
                path.move(to: CGPoint(x: 8.5, y: 11.4))
                path.addLine(to: CGPoint(x: 8.5, y: 11.6))
            }
            .stroke(mark, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
        }
        .modifier(StubGlyph())
    }
}
