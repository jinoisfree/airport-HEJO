// 헤드 채팅에서 개발하기: 짝인 AI 개발실 작업이 있는 헤드 주제의 채팅 머리(DEV PASS, 확정 시안의 머리 카드 A).
// 기본 탑승권(`BoardingPassHeader`)과 같은 뼈대·높이이고, 앞면과 뒷면이 같은 카드를 쓴다. 모델은 모르고 값과 콜백만 받는다.
import Foundation
import HejoCore
import SwiftUI

// MARK: 치수

/// 세 줄의 치수. 표 높이·바깥 여백·오른쪽 칸 너비는 `BoardingPassMetrics`를 그대로 쓴다.
/// 위아래 여백 7×2 + 줄 12·18·12 + 간격 3·5 = 표 높이 64.
enum DevPassMetrics {
    static let bodyVerticalPadding: CGFloat = 7
    static let codeLineHeight: CGFloat = 12
    static let titleLineHeight: CGFloat = 18
    static let progressLineHeight: CGFloat = 12
    static let codeToTitle: CGFloat = 3
    static let titleToProgress: CGFloat = 5
    /// 제목과 상태판 사이.
    static let titleSpacing: CGFloat = 12
    /// 진행 선과 단계 이름 사이.
    static let progressSpacing: CGFloat = 10
    static let segmentHeight: CGFloat = 2
    static let segmentSpacing: CGFloat = 3
    static let stageFontSize: CGFloat = 10.5
    static let dotSize: CGFloat = 5

    /// 세 줄과 여백을 더한 높이(표 높이와 같아야 한다).
    static var contentHeight: CGFloat {
        bodyVerticalPadding * 2 + codeLineHeight + codeToTitle + titleLineHeight + titleToProgress + progressLineHeight
    }
}

// MARK: 표시 규칙

/// DEV PASS가 그리는 글자·색·깜빡임 규칙(순수 값). 뷰와 시험이 같은 값을 본다.
enum DevPassPresentation {
    /// 진행 선 한 칸의 모양.
    enum Segment: Equatable {
        case done, now, todo, unknown, skipped
    }

    static let flipHelp = "눌러서 뒤집기"
    static let flipIdentifier = "chat.devPass.flip"
    static let waitingText = "결정 대기"

    /// 깜빡임 한 주기(초)와 가장 어두울 때의 밝기.
    static let breathPeriod: Double = 2.2
    static let breathLow: Double = 0.38

    static func codeLine(flight: String) -> String { "DEV PASS · \(flight)" }

    /// 상태판 단어: 상태 값의 대문자.
    static func statusWord(_ status: DevStatus) -> String { status.rawValue.uppercased() }

    static func stageName(_ stage: DevStage) -> String {
        switch stage {
        case .intake: return "접수"
        case .plan: return "계획"
        case .build: return "구현"
        case .review: return "검토"
        case .push: return "푸시"
        case .landed: return "반영"
        case .done: return "완료"
        }
    }

    /// 진행 선 여섯 칸: 지나온 칸, 지금 칸 하나, 남은 칸. 여섯 칸에 없는 `done`은 모두 지나온 칸이다.
    static func segments(_ stage: DevStage) -> [Segment] {
        let stages = DevStage.allCases
        let current = stages.firstIndex(of: stage) ?? stages.endIndex
        return stages.indices.map { $0 < current ? .done : $0 == current ? .now : .todo }
    }

    /// 지금 칸이 깜빡이는지: 진행 중·결정 대기에서만. 반영 완료·멈춤과 '동작 줄이기'에서는 켜진 채 가만히 있다.
    static func breathes(status: DevStatus, reduceMotion: Bool) -> Bool {
        guard !reduceMotion else { return false }
        switch status {
        case .boarding, .paging: return true
        case .departed, .delayed: return false
        }
    }

    /// 시각(초)에서 지금 칸의 밝기: 주기 처음에 1, 절반에서 `breathLow`.
    static func breathOpacity(at seconds: Double) -> Double {
        let phase = seconds.truncatingRemainder(dividingBy: breathPeriod) / breathPeriod
        let wave = (1 + cos(phase * 2 * .pi)) / 2
        return breathLow + (1 - breathLow) * wave
    }

    /// 상태색(카드의 유일한 강조색). 밝은 테마는 흰 표 위에서 읽히도록 같은 계열의 짙은 색을 쓴다.
    static func tintHex(_ status: DevStatus, isDark: Bool) -> UInt32 {
        switch status {
        case .paging: return isDark ? 0xFFC53D : 0x8A5C00
        case .boarding: return isDark ? 0x5FE0A0 : 0x1F8A5B
        case .departed: return isDark ? 0x75BAFF : 0x2F6FB5
        case .delayed: return isDark ? 0xFF7B72 : 0xC0392B
        }
    }

    static func tint(_ status: DevStatus, isDark: Bool) -> Color { Color(hex: tintHex(status, isDark: isDark)) }

    /// 상태판 글자색. 글자판 바탕은 두 테마 모두 검어서 늘 밝은 쪽 상태색이다.
    static func tileInk(_ status: DevStatus) -> Color { tint(status, isDark: true) }

    /// 카드 테두리: 가라앉힌 상태색.
    static func border(_ status: DevStatus, isDark: Bool) -> Color {
        guard isDark else { return Color(hex: tintHex(status, isDark: false), opacity: 0.45) }
        switch status {
        case .paging: return Color(hex: 0x6A5A2C)
        case .boarding: return Color(hex: 0x2F6A52)
        case .departed: return Color(hex: 0x35547A)
        case .delayed: return Color(hex: 0x7A3D3A)
        }
    }

    /// 오른쪽 칸의 큰 글자: 지금 면.
    static func sideCode(_ side: DevSide) -> String {
        switch side {
        case .tower: return "TWR"
        case .dev: return "DEV"
        }
    }

    /// 오른쪽 칸의 작은 글자: 뒤집으면 나올 면.
    static func flipText(_ side: DevSide) -> String {
        switch side {
        case .tower: return "⇄ DEV"
        case .dev: return "⇄ TWR"
        }
    }

    static func flipLabel(_ side: DevSide) -> String {
        switch side {
        case .tower: return "개발 화면으로 뒤집기"
        case .dev: return "관제실 대화로 뒤집기"
        }
    }

    /// 결정 대기 점: 앞면에서만 보인다(뒷면에는 결정 카드가 그대로 있다).
    static func showsDot(side: DevSide, attention: DevAttention?) -> Bool {
        switch side {
        case .tower: return attention != nil
        case .dev: return false
        }
    }

    /// `개발 탑승권 HJ042, 제목, PAGING, 계획 단계`, 결정 대기면 뒤에 `, 결정 대기`. 끝난 작업은 `단계` 없이 `완료`다.
    static func accessibilityLabel(_ link: DevLink) -> String {
        let stage = link.stage == .done ? stageName(link.stage) : "\(stageName(link.stage)) 단계"
        let base = "개발 탑승권 \(link.flight), \(link.title), \(statusWord(link.status)), \(stage)"
        return link.attention == nil ? base : base + ", " + waitingText
    }
}

// MARK: 머리

/// 개발 중 채팅 머리. 바깥 여백을 포함한 높이는 기본 탑승권과 같다(76pt).
/// 안내 부분은 한 접근성 요소이고, 누를 수 있는 것은 오른쪽 칸(뒤집기) 하나다.
struct DevPassHeader: View {
    let link: DevLink
    let side: DevSide
    let onFlip: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.flightDisplay) private var flight

    init(link: DevLink, side: DevSide, onFlip: @escaping () -> Void) {
        self.link = link
        self.side = side
        self.onFlip = onFlip
    }

    var body: some View {
        ticket
            .frame(height: BoardingPassMetrics.ticketHeight)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) { punch.offset(x: -punchInset, y: -BoardingPassMetrics.punchDiameter / 2) }
            .overlay(alignment: .bottomTrailing) { punch.offset(x: -punchInset, y: BoardingPassMetrics.punchDiameter / 2) }
            .padding(BoardingPassMetrics.outerInsets)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var ticket: some View {
        HStack(spacing: 0) {
            DevPassInfo(link: link, flight: flight)
                .padding(.horizontal, BoardingPassMetrics.bodyHorizontalPadding)
                .padding(.vertical, DevPassMetrics.bodyVerticalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .help(link.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(flight?.ticketLabel(link) ?? DevPassPresentation.accessibilityLabel(link))
            DevPassStub(
                side: side, showsDot: DevPassPresentation.showsDot(side: side, attention: link.attention), onFlip: onFlip)
        }
        .background(palette.ticket)
        .clipShape(RoundedRectangle(cornerRadius: BoardingPassMetrics.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: BoardingPassMetrics.cornerRadius)
                .strokeBorder(border, lineWidth: 1)
                .allowsHitTesting(false))
    }

    private var border: Color {
        if let flight, flight.board == nil { return palette.cardBorder }
        return DevPassPresentation.border(flight?.board ?? link.status, isDark: palette.isDark)
    }

    /// 펀치 구멍 중심이 절취선 위에 오도록 오른쪽에서 들인 거리(기본 탑승권과 같다).
    private var punchInset: CGFloat { BoardingPassMetrics.gateWidth - BoardingPassMetrics.punchDiameter / 2 }

    private var punch: some View { BoardingPassPunch().allowsHitTesting(false) }
}

// MARK: 부품

/// 표 본문 세 줄. 상태판과 단계 이름은 줄지 않고 제목만 말줄임된다.
struct DevPassInfo: View {
    let link: DevLink
    var flight: StudioFlightDisplay? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        let status = flight?.board ?? link.status
        let neutral = flight != nil && flight?.board == nil
        let tint = neutral ? palette.cardSubtle : DevPassPresentation.tint(status, isDark: palette.isDark)
        VStack(alignment: .leading, spacing: 0) {
            Text(DevPassPresentation.codeLine(flight: link.flight))
                .font(.mono(BoardingPassMetrics.codeFontSize, .medium))
                .tracking(BoardingPassMetrics.codeTracking)
                .foregroundStyle(palette.cardSubtle)
                .lineLimit(1)
                .frame(height: DevPassMetrics.codeLineHeight)
            HStack(spacing: DevPassMetrics.titleSpacing) {
                Text(link.title)
                    .font(.system(size: BoardingPassMetrics.routeFontSize, weight: .bold))
                    .foregroundStyle(palette.ticketInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                FlapTiles(
                    cells: Array(flight?.word ?? DevPassPresentation.statusWord(status)),
                    ink: neutral ? .white : DevPassPresentation.tileInk(status),
                    size: BoardingPassMetrics.flapCellSize, fontSize: BoardingPassMetrics.flapFontSize)
                    .fixedSize()
                    .layoutPriority(1)
            }
            .frame(height: DevPassMetrics.titleLineHeight)
            .padding(.top, DevPassMetrics.codeToTitle)
            HStack(spacing: DevPassMetrics.progressSpacing) {
                DevPassProgressLine(stage: link.stage, status: status, tint: tint, steps: flight?.steps)
                Text(flight?.title ?? DevPassPresentation.stageName(link.stage))
                    .font(.system(size: DevPassMetrics.stageFontSize, weight: .semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
            }
            .frame(height: DevPassMetrics.progressLineHeight)
            .padding(.top, DevPassMetrics.titleToProgress)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 여섯 칸 진행 선. 시계는 깜빡이는 칸 하나에만 둔다(카드 전체를 다시 그리지 않는다).
struct DevPassProgressLine: View {
    let stage: DevStage
    let status: DevStatus
    let tint: Color
    var steps: [DevPassPresentation.Segment]? = nil
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        HStack(spacing: DevPassMetrics.segmentSpacing) {
            ForEach(Array((steps ?? DevPassPresentation.segments(stage)).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .done: bar(steps == nil ? palette.cardInk.opacity(0.44) : palette.ok.opacity(0.65))
                case .todo, .skipped: bar(palette.cardInk.opacity(0.11))
                case .unknown:
                    FlightUnknownLine().stroke(palette.cardSubtle, style: FlightUnknownLine.dash)
                        .frame(height: DevPassMetrics.segmentHeight)
                case .now:
                    if steps == nil { current } else { bar(tint) }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var current: some View {
        if DevPassPresentation.breathes(status: status, reduceMotion: reduceMotion) {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                bar(tint).opacity(DevPassPresentation.breathOpacity(at: tick.date.timeIntervalSinceReferenceDate))
            }
            .frame(height: DevPassMetrics.segmentHeight)
        } else {
            bar(tint)
        }
    }

    private func bar(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: DevPassMetrics.segmentHeight / 2)
            .fill(color)
            .frame(height: DevPassMetrics.segmentHeight)
    }
}

/// 오른쪽 칸(기본 탑승권의 GATE 자리). 칸 전체가 뒤집기 버튼이다.
struct DevPassStub: View {
    let side: DevSide
    let showsDot: Bool
    let onFlip: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: onFlip) {
            VStack(spacing: 2) {
                Text(DevPassPresentation.sideCode(side))
                    .font(.mono(BoardingPassMetrics.gateCodeFontSize, .bold))
                    .foregroundStyle(palette.ticketNumber)
                HStack(spacing: 4) {
                    Text(DevPassPresentation.flipText(side))
                        .font(.mono(BoardingPassMetrics.gateLabelFontSize, .medium)).tracking(0.7)
                        .foregroundStyle(palette.cardSubtle)
                    if showsDot {
                        Circle().fill(palette.ticketNumber)
                            .frame(width: DevPassMetrics.dotSize, height: DevPassMetrics.dotSize)
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
            .frame(width: BoardingPassMetrics.gateWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo(.row))
        .background(palette.ticketStub)   // 버튼 밖에 둬야 올림 바탕(`.row`)이 가려지지 않는다
        .overlay(alignment: .leading) {
            BoardingPassPerforation()
                .stroke(
                    palette.cardInk.opacity(0.15),
                    style: StrokeStyle(lineWidth: BoardingPassMetrics.perforationWidth, dash: BoardingPassMetrics.perforationDash))
                .frame(width: BoardingPassMetrics.perforationWidth)
                .allowsHitTesting(false)
        }
        .help(DevPassPresentation.flipHelp)
        .accessibilityLabel(DevPassPresentation.flipLabel(side))
        .accessibilityValue(showsDot ? DevPassPresentation.waitingText : "")
        .accessibilityIdentifier(DevPassPresentation.flipIdentifier)
    }
}
