// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import HejoCore
import SwiftUI

// MARK: 뷰 지역 상태

/// 뷰 안에서만 쓰는 값(`@State`와 같은 동작).
/// Command Line Tools의 macOS 27 SDK에서는 `@State`가 매크로(`SwiftUIMacros`, Xcode에만 있는 플러그인)로 풀려 빌드가 안 되므로
/// `State` 구조체를 직접 감싼 이 래퍼를 쓴다. Xcode가 있는 환경에서도 같게 동작한다.
@propertyWrapper
struct Local<Value>: DynamicProperty {
    private var storage: State<Value>

    init(wrappedValue: Value) {
        storage = State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}

// MARK: 바탕

/// 설계도 격자 바탕(32pt 간격).
struct GridBackground: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += 32 }
            var y: CGFloat = 0
            while y <= size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += 32 }
            context.stroke(path, with: .color(palette.line2), lineWidth: 1)
        }
        .background(palette.background)
    }
}

/// 둥근 상자(시안의 `.room`·`.g2` 테두리 상자).
struct RoomBox: ViewModifier {
    @Environment(\.palette) private var palette
    var radius: CGFloat = 12
    var highlighted = false

    func body(content: Content) -> some View {
        content
            .background(palette.room, in: RoundedRectangle(cornerRadius: radius))
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(highlighted ? palette.accent : palette.line, lineWidth: 1.5))
    }
}

extension View {
    func roomBox(radius: CGFloat = 12, highlighted: Bool = false) -> some View {
        modifier(RoomBox(radius: radius, highlighted: highlighted))
    }
}

/// 점선 테두리 단추(`+ New Project`·`+ New Topic`). 두 단추가 같은 높이·모서리·글자 크기를 쓰도록 값은 여기 한 곳에만 둔다.
struct DashedButton: View {
    static let newProjectTitle = "+ New Project"
    static let newTopicTitle = "+ New Topic"
    static let height: CGFloat = 40
    static let radius: CGFloat = 12
    static let fontSize: CGFloat = 12

    @Environment(\.palette) private var palette
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: Self.fontSize))
                .foregroundStyle(palette.dim)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
                .overlay(
                    RoundedRectangle(cornerRadius: Self.radius)
                        .strokeBorder(palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                .contentShape(RoundedRectangle(cornerRadius: Self.radius))
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: Self.radius))
        .background(GeometryReader { proxy in
            Color.clear.preference(key: DashedButtonFrames.self, value: [title: proxy.frame(in: .global)])
        })
    }
}

/// 점선 단추의 화면 위치(제목 → 틀). 두 단추의 세로 위치가 맞는지 시험이 실제 화면 전체를 그려 읽는다.
struct DashedButtonFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// MARK: 아바타

/// 직원 아바타: 이 기기에서 올린 사진(설정의 직원 사진, 기기 전용 암호화) → 그 직원 Hermes 프로필의 사진
/// (`assets/avatar.png`, 환경의 `AgentAvatarStore`) → 색 동그라미와 첫 글자 순으로 같은 크기·같은 원 모양으로 그린다.
struct AvatarView: View {
    @Environment(\.agentPhotoClient) private var client
    @Environment(\.agentPhotoStore) private var store
    @Environment(\.agentAvatars) private var avatars
    @Environment(\.isRowVisible) private var isRowVisible
    let profile: String
    let name: String
    var size: CGFloat = 22
    var dimmed = false

    var body: some View {
        Group {
            if let client {
                let scope = AgentPhotoScope(serverID: client.studioServerID, profile: profile)
                let photos = store ?? .shared
                let session = photos.session(for: scope)
                AvatarPhoto(session: session, fallback: serverOrInitial)
                    // 읽지 못한 사진은 행이 다시 보일 때 다시 읽는다.
                    .task(id: isRowVisible ? scope.account : nil) {
                        guard isRowVisible else { return }
                        // 먼저 나타난 행이 사라져도 다른 행이 공유하는 조회는 끝까지 유지한다.
                        await Task { await session.loadAvatar(profile: profile, keys: photos.keys, client: client) }.value
                    }
            } else {
                serverOrInitial
            }
        }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .background(TerminalPalette.avatar(profile), in: Circle())
            .opacity(dimmed ? 0.5 : 1)
            .accessibilityHidden(true)
            .task(id: avatars?.loadID(for: profile)) { await avatars?.load(profile) }
    }

    /// 기기 사진이 없을 때: 프로필 사진이 있으면 그것, 없으면 첫 글자.
    @ViewBuilder private var serverOrInitial: some View {
        if let picture = avatars?.image(for: profile) {
            Image(decorative: picture, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            initial
        }
    }

    private var initial: some View {
        Text(AvatarPalette.initial(for: name))
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
    }
}

private struct AgentAvatarsKey: EnvironmentKey {
    static let defaultValue: AgentAvatarStore? = nil
}

extension EnvironmentValues {
    /// 직원 프로필 사진 저장소(터미널 화면이 넣는다). `nil`이면 프로필 사진 없이 기기 사진·첫 글자만 그린다.
    var agentAvatars: AgentAvatarStore? {
        get { self[AgentAvatarsKey.self] }
        set { self[AgentAvatarsKey.self] = newValue }
    }
}

private struct AvatarPhoto<Fallback: View>: View {
    @ObservedObject var session: AgentPhotoSession
    let fallback: Fallback

    var body: some View {
        if let image = session.preview {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            fallback
        }
    }
}

// MARK: 글자판

/// 고정 칸 수 글자판(시안의 `.tiles`). 글자가 바뀔 때 칸이 한 번 뒤집힌다('동작 줄이기'에서는 뒤집히지 않는다).
struct FlapTiles: View {
    @EffectiveReduceMotion private var reduceMotion
    let cells: [Character]
    let ink: Color
    var size: CGSize = CGSize(width: 12, height: 20)
    var fontSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, character in
                FlapCell(character: character, ink: ink, size: size, fontSize: fontSize, animates: !reduceMotion)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(cells).trimmingCharacters(in: .whitespaces))
    }
}

private struct FlapCell: View {
    let character: Character
    let ink: Color
    let size: CGSize
    let fontSize: CGFloat
    let animates: Bool
    @Local private var angle = 0.0

    var body: some View {
        Text(String(character))
            .font(.mono(fontSize, .semibold))
            .foregroundStyle(ink)
            .frame(width: size.width, height: size.height)
            .background(TerminalPalette.boardTile, in: RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
            .overlay(Rectangle().fill(Color.black.opacity(0.65)).frame(height: 1))
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0))
            .onChange(of: character) { _, _ in
                guard animates else { return }
                withAnimation(.easeIn(duration: 0.08)) { angle = 90 } completion: {
                    angle = -90
                    withAnimation(.easeOut(duration: 0.08)) { angle = 0 }
                }
            }
    }
}

// MARK: 직원 카드의 회전 빛

/// 작업 중인 직원 카드의 테두리를 도는 초록 빛(시안 `.cm.run:before`, 2.6초에 한 바퀴).
/// '동작 줄이기'에서는 돌지 않고 고정 초록 테두리가 된다.
struct OrbitBorder: View {
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.palette) private var palette
    var radius: CGFloat = 12

    var body: some View {
        if reduceMotion {
            RoundedRectangle(cornerRadius: radius).strokeBorder(palette.ok, lineWidth: 1.5)
        } else {
            TimelineView(.animation) { timeline in
                let seconds = timeline.date.timeIntervalSinceReferenceDate
                let angle = (seconds.truncatingRemainder(dividingBy: 2.6) / 2.6) * 360
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(
                        AngularGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .clear, location: 0.62),
                                .init(color: palette.ok.opacity(0.4), location: 0.75),
                                .init(color: palette.ok, location: 0.88),
                                .init(color: .clear, location: 1),
                            ],
                            center: .center, angle: .degrees(angle)),
                        lineWidth: 1.5)
            }
        }
    }
}

/// 진행선(BOARDING 줄 아래를 흐르는 초록 선, 시안 `.runline`). '동작 줄이기'에서는 고정 선.
struct RunLine: View {
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            if reduceMotion {
                Rectangle().fill(TerminalPalette.boardGreen.opacity(0.6))
            } else {
                TimelineView(.animation) { timeline in
                    let t = (timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4)) / 2.4
                    let width = proxy.size.width * 0.35
                    Rectangle()
                        .fill(LinearGradient(colors: [.clear, TerminalPalette.boardGreen, .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(width: width)
                        .offset(x: -width + (proxy.size.width + width * 2) * t)
                }
            }
        }
        .frame(height: 2)
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: 창 끌기

/// 위쪽 막대를 잡고 창을 끌 수 있게 하는 투명 뷰(테두리 없는 패널은 제목 막대가 없다).
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

// MARK: 입국 도장

/// 허락한 일의 말풍선 위에 반투명으로 겹쳐 찍는 원형 CLEARED 도장(시안 v23 `.pstamp`).
/// 시안의 잉크 번짐 필터는 쓰지 않고 선 굵기·투명도로 비슷한 질감을 낸다.
struct ClearedStamp: View {
    @Environment(\.palette) private var palette
    let gate: String
    /// `10 DEC · 10:21` 같은 날짜·시각 줄.
    let dateText: String

    private let ring = "CLEARED · HEJO TERMINAL · GATE G1 ·"

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 100
            context.scaleBy(x: scale, y: scale)
            let ink = palette.stamp
            let center = CGPoint(x: 50, y: 50)
            context.stroke(Path(ellipseIn: CGRect(x: 3, y: 3, width: 94, height: 94)), with: .color(ink), lineWidth: 2.6)
            context.stroke(Path(ellipseIn: CGRect(x: 7, y: 7, width: 86, height: 86)), with: .color(ink), lineWidth: 1)
            context.stroke(Path(ellipseIn: CGRect(x: 21.5, y: 21.5, width: 57, height: 57)), with: .color(ink), lineWidth: 1.3)

            let text = ring.replacingOccurrences(of: "G1", with: gate)
            let characters = Array(text)
            let radius = 37.0
            let step = 2 * Double.pi / Double(characters.count)
            for (offset, character) in characters.enumerated() {
                let angle = -Double.pi / 2 + step * (Double(offset) + 0.5)
                var glyph = context
                glyph.translateBy(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                glyph.rotate(by: .radians(angle + Double.pi / 2))
                glyph.draw(Text(String(character)).font(.mono(7.4, .bold)).foregroundColor(ink), at: .zero)
            }
            context.draw(Text("CLEARED").font(.mono(10.5, .heavy)).foregroundColor(ink), at: CGPoint(x: 50, y: 52))
            context.draw(Text(dateText).font(.mono(7, .semibold)).foregroundColor(ink), at: CGPoint(x: 50, y: 62))
            var line = Path()
            line.move(to: CGPoint(x: 31, y: 68.5)); line.addLine(to: CGPoint(x: 69, y: 68.5))
            context.stroke(line, with: .color(ink), lineWidth: 0.8)
            context.draw(Text("허락함").font(.system(size: 6, weight: .semibold)).foregroundColor(ink), at: CGPoint(x: 50, y: 74.5))
            if let airplane = context.resolveSymbol(id: 0) { context.draw(airplane, at: CGPoint(x: 50, y: 38)) }
        } symbols: {
            Image(systemName: "airplane").font(.system(size: 14)).foregroundStyle(palette.stamp).tag(0)
        }
        .frame(width: 104, height: 104)
        .opacity(palette.stampOpacity)
        .blendMode(palette.isDark ? .screen : .multiply)
        .rotationEffect(.degrees(-14))
        .allowsHitTesting(false)
        .accessibilityLabel("CLEARED 도장")
    }
}

/// 자식이 원하는 글 폭(제안 없이 물은 이상적 폭)까지만 차지하고, 제안 폭보다 넓으면 제안 폭에서 줄바꿈하게 한다.
/// `FormattedMessageText`는 폭을 끝까지 채우는 보기라서(`maxWidth: .infinity`), 짧은 말풍선이 늘어나지 않도록 감싼다.
struct ShrinkWrapLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        let width = min(ideal.width, proposal.width ?? ideal.width)
        let fitted = child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: width, height: fitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }

    // 안의 글까지 다시 재지 않게 한다. 둘러싼 배치는 앞·위 가장자리만 맞추므로 따로 정한 기준선이 없다.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}
