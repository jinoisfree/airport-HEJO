import HejoCore
import SwiftUI

/// 맡은 직원이 지금 하는 일을 말하는 탑승권 한 줄(높이 44). 값만 받는다.
struct VoiceTicketCard: View {
    let holders: [TicketHolder]
    /// 설정의 도구·스킬 표시가 켜져 있는가.
    let showsTools: Bool
    let displayName: (String) -> String
    let open: (DelegationLink) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Local private var windowVisible = false
    @Local private var inScrollView = true

    static let height: CGFloat = 44
    static let maximumWidth: CGFloat = 470

    var body: some View {
        GeometryReader { proxy in
            // 다른 화면이 덮으면 채팅은 내려가지 않고 `disabled`만 된다.
            TicketRow(
                holders: holders, showsTools: showsTools, displayName: displayName, open: open,
                width: proxy.size.width, visible: windowVisible && isEnabled && inScrollView)
        }
        .frame(height: Self.height)
        .frame(idealWidth: Self.maximumWidth, maxWidth: Self.maximumWidth)
        .onScrollOverlap { inScrollView = $0 }
        .background(WindowVisibilityReader { windowVisible = $0 })
    }

    /// 화면 읽기가 읽는 문구. 앞자리가 돌아가도 바뀌지 않도록 직원마다 자기 말을 붙인다.
    static func label(for holder: TicketHolder, displayName: String, showsTools: Bool) -> String {
        let label = DelegationLinksView.label(for: holder.link, displayName: displayName)
        guard let phase = holder.phase else { return label }
        return label + ", " + TicketSpeech.line(phase: phase, activity: holder.activity, showsTools: showsTools)
    }
}

extension View {
    /// 스크롤 영역의 보이는 부분과 겹치는지가 바뀌면 알린다. 스크롤 영역 밖에 놓이면 늘 겹친 것으로 본다.
    func onScrollOverlap(_ action: @escaping (Bool) -> Void) -> some View {
        onGeometryChange(for: Bool.self) { proxy in
            proxy.bounds(of: .scrollView)?.intersects(CGRect(origin: .zero, size: proxy.size)) ?? true
        } action: { action($0) }
    }
}

/// 탑승권의 그림. 보이는지와 쓸 수 있는 폭을 밖에서 받는다.
struct TicketRow: View {
    let holders: [TicketHolder]
    let showsTools: Bool
    let displayName: (String) -> String
    let open: (DelegationLink) -> Void
    let width: CGFloat
    let visible: Bool
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.palette) private var palette
    @Environment(\.ticketFlipMemory) private var injectedMemory
    @Environment(\.ticketNow) private var fixedNow
    @Local private var tracker = TicketTracker()
    @Local private var pressedID: String? = nil

    /// 가장 긴 말, 작은 사진 셋과 `+N`, 조각 72가 다 들어가는 폭. 이보다 좁으면 좁은 모양이다.
    static let roomyWidth: CGFloat = 370
    private static let overlap: CGFloat = 20
    private static let trailing: CGFloat = 13

    var body: some View {
        let clock = TicketClock(
            takesTurns: visible && !reduceMotion && TicketTracker.takesTurns(holders), wake: visible ? tracker.wake : nil)
        TimelineView(clock) { tick in
            let memory = injectedMemory ?? .shared
            // 값이 바뀌어 다시 그릴 때 `tick.date`는 지난 시각이다.
            let state = tracker.updated(
                holders: holders, showsTools: showsTools, visible: visible, reduceMotion: reduceMotion,
                pressedID: pressedID, seen: memory.seen, now: fixedNow ?? max(tick.date, .now))
            ZStack {
                if let front = state.front, let phase = front.phase { ticket(front, phase: phase, state: state) }
            }
            .onChange(of: state, initial: true) { _, state in
                tracker = state
                memory.remember(state.shown)
            }
        }
        .accessibilityRepresentation {
            HStack(spacing: 0) {
                ForEach(holders) { holder in
                    Button(VoiceTicketCard.label(
                        for: holder, displayName: displayName(holder.link.profile), showsTools: showsTools)) { open(holder.link) }
                        .accessibilityIdentifier(DelegationLinksView.accessibilityID)
                }
            }
        }
    }

    private func ticket(_ front: TicketHolder, phase: TicketPhase, state: TicketTracker) -> some View {
        let mates = holders.filter { $0.id != front.id }
        let compact = !mates.isEmpty && width < Self.roomyWidth
        let stubWidth: CGFloat = compact ? 40 : width < Self.roomyWidth ? 62 : 72
        let moves = visible && !reduceMotion
        let name = displayName(front.link.profile)
        return Button { open(front.link) } label: {
            HStack(spacing: -Self.overlap) {
                TicketPortrait(
                    profile: front.link.profile, name: name, phase: phase, flippedAt: state.flippedAt,
                    swappedAt: state.swappedAt, moves: moves)
                    .zIndex(1)
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            TicketSpeechText(text: state.speech, spokeAt: state.spokeAt, moves: moves)
                                .foregroundStyle(TicketTone.ink(phase, scheme: scheme))
                            if !compact {
                                DelegationLinksView.target(of: front.link, name: name, ink: palette.cardInk)
                                    .font(.system(size: 11)).foregroundStyle(palette.cardSubtle).lineLimit(1)
                            }
                        }
                        if !mates.isEmpty { Color.clear.frame(width: TicketMates.width(count: mates.count, compact: compact), height: 1) }
                    }
                    .padding(.leading, 29).padding(.trailing, Self.trailing)
                    .frame(height: TicketStub.height)
                    .background(TicketTone.color(phase, scheme: scheme).opacity(0.08))
                    .background(TicketTone.card(scheme: scheme))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10))
                    .overlay {
                        TicketEdge(
                            shape: UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10), phase: phase, openSide: .trailing)
                    }
                    TicketStub(
                        phase: phase, flightCode: front.link.flightCode, width: stubWidth, flippedAt: state.flippedAt,
                        visible: visible, reduceMotion: reduceMotion)
                        .modifier(TicketStubFrame(phase: phase, flippedAt: moves ? state.flippedAt : nil))
                }
            }
            .padding(.leading, 2)
            .frame(height: VoiceTicketCard.height)
            // 단추의 쉬는 불투명도 때문에 사진 뒤의 표 가장자리가 비치지 않게 한 장으로 합친다.
            .compositingGroup()
        }
        .buttonStyle(TicketPressStyle { pressedID = $0 ? front.id : nil })
        .overlay(alignment: .trailing) {
            if !mates.isEmpty {
                TicketMates(mates: mates, compact: compact, displayName: displayName, open: open) { pressedID = $0 ? front.id : nil }
                    .padding(.trailing, stubWidth + Self.trailing)
            }
        }
    }
}

/// 표 본체와 조각이 맞닿는 쪽이 열린 테두리.
private struct TicketEdge: View {
    let shape: UnevenRoundedRectangle
    let phase: TicketPhase
    let openSide: Edge.Set
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        shape.strokeBorder(TicketTone.color(phase, scheme: scheme).opacity(0.42), lineWidth: 1).padding(openSide, -1).clipped()
    }
}

/// 네모난 조각의 바깥 모서리를 자르고 테두리를 그린다. 뒷면에는 테두리가 없다.
/// 조각이 서 있는 동안에는 원근으로 커진 만큼 잘리거나 빈 틀이 남지 않게 둘 다 치운다.
struct TicketStubFrame: ViewModifier {
    /// 상태가 바뀐 뒤 조각이 눈에 띄게 기울어 있는 초. 이 앞뒤로는 거의 누워 있어 모서리를 잘라도 티가 나지 않는다.
    static let standing = 0.32..<0.57

    let phase: TicketPhase
    /// `nil`이면 멈춘 모습이다.
    let flippedAt: Date?
    @Environment(\.ticketNow) private var fixedNow

    private static let outline = UnevenRoundedRectangle(bottomTrailingRadius: 10, topTrailingRadius: 10)

    func body(content: Content) -> some View {
        let dates = Self.dates(flippedAt)
        TimelineView(.explicit(dates)) { timeline in
            let now = fixedNow ?? timeline.date
            let stands = flippedAt != nil && now >= dates[1] && now < dates[2]
            let front = !phase.turnsOver || flippedAt != nil && now < dates[1]
            content
                .mask {
                    Self.outline.opacity(stands ? 0 : 1)
                        .overlay { Rectangle().padding(-20).opacity(stands ? 1 : 0) }
                }
                .overlay { TicketEdge(shape: Self.outline, phase: phase, openSide: .leading).opacity(front ? 1 : 0) }
        }
    }

    /// `TimelineView`는 맨 끝 시각을 그리지 않으므로 하나를 더 낸다.
    static func dates(_ flippedAt: Date?) -> [Date] {
        guard let flippedAt else { return [.distantPast] }
        return [0, standing.lowerBound, standing.upperBound, standing.upperBound + 1].map(flippedAt.addingTimeInterval)
    }
}

/// 새 말은 아래에서 올라온다. 말은 자르지 않는다.
private struct TicketSpeechText: View {
    let text: String
    let spokeAt: Date?
    let moves: Bool
    @Environment(\.ticketNow) private var fixedNow

    var body: some View {
        let moving = moves && spokeAt != nil
        TimelineView(.animation(minimumInterval: TicketMotion.step, paused: !moving)) { timeline in
            let risen = TicketMotion.rise(at: moving ? spokeAt.map((fixedNow ?? timeline.date).timeIntervalSince) : nil)
            Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                .offset(y: 7 * (1 - risen)).opacity(risen)
        }
    }
}

/// 공용 단추 반응에 누르고 있는지를 알리는 일을 더한다.
struct TicketPressStyle: ButtonStyle {
    /// 누를 때 줄어드는가. 앞자리는 작은 사진이 단추 밖에 있어 함께 줄지 않으므로 끈다.
    var shrinks = false
    let pressing: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        HejoButtonStyle().makeBody(configuration: configuration)
            .transformEnvironment(\.hejoReduceMotion) { if !shrinks { $0 = true } }
            .onChange(of: configuration.isPressed) { _, pressed in pressing(pressed) }
    }
}
