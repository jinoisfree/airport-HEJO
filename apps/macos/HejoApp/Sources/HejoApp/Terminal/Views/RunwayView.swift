// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 아래 활주로: 주제가 DEPARTED로 바뀔 때마다 그 편명을 단 비행기가 한 번 이륙하고,
/// 유도로에는 대기 비행기, 왼쪽 위에는 TODAY 이륙 수가 있다. '동작 줄이기'에서는 이륙 그림이 움직이지 않는다.
struct RunwayView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 유도로에서 기다리는 비행기: 아직 끝나지 않은 주제 중 답이 필요한 것을 먼저, 최대 둘.
    private var waitingTopics: [Topic] {
        let active = model.topics.items.filter { $0.status != .departed }
        let waiting = active.filter { StatusTone($0.status) == .waiting }
        let others = active.filter { StatusTone($0.status) != .waiting }
        return Array((waiting + others).prefix(2))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                today
                taxiway
                ForEach(Array(waitingTopics.enumerated()), id: \.element.id) { index, topic in
                    HoldingPlane(topic: topic).offset(x: index == 0 ? 150 : 350, y: 18)
                }
                Rectangle().fill(.clear).frame(width: 3, height: 24)
                    .overlay(Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 0, y: 24)) }
                        .stroke(palette.accent, style: StrokeStyle(lineWidth: 3, dash: [4, 3])))
                    .offset(x: 330, y: 26)
                strip(width: proxy.size.width)
                if let event = model.takeoff.active {
                    TakeoffPlane(event: event, runwayWidth: proxy.size.width) { model.takeoffFinished(id: event.id) }
                        .id(event.id)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .roomBox(radius: 14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("활주로. 오늘 이륙 \(model.takeoff.todayCount)")
    }

    private var today: some View {
        HStack(spacing: 8) {
            Text("TODAY").font(.mono(10, .medium)).tracking(1.2).foregroundStyle(palette.dim)
            FlapTiles(cells: Array(String(format: "%02d", model.takeoff.todayCount)), ink: TerminalPalette.boardAmber)
        }
        .padding(.leading, 16).padding(.top, 14)
    }

    private var taxiway: some View {
        Path { p in p.move(to: CGPoint(x: 0, y: 1)); p.addLine(to: CGPoint(x: 360, y: 1)) }
            .stroke(palette.accent.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [10, 8]))
            .frame(width: 360, height: 2)
            .offset(x: 120, y: 38)
    }

    /// 활주로 바닥(09·27 번호, 중앙선, 가장자리 등).
    private func strip(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4).fill(palette.ink.opacity(0.09))
                .frame(width: width - 32, height: 30)
            Path { p in p.move(to: CGPoint(x: 44, y: 15)); p.addLine(to: CGPoint(x: width - 76, y: 15)) }
                .stroke(palette.ink.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [18, 16]))
            Text("09").font(.mono(12, .bold)).foregroundStyle(palette.ink.opacity(0.55))
                .rotationEffect(.degrees(90)).offset(x: 12, y: 6)
            Text("27").font(.mono(12, .bold)).foregroundStyle(palette.ink.opacity(0.55))
                .rotationEffect(.degrees(-90)).offset(x: width - 32 - 30, y: 6)
        }
        .offset(x: 16, y: 86)
        .overlay(alignment: .topLeading) { edgeLights(width: width).offset(y: 81) }
        .overlay(alignment: .topLeading) { edgeLights(width: width).offset(y: 119) }
        .accessibilityHidden(true)
    }

    private func edgeLights(width: CGFloat) -> some View {
        Path { p in
            var x: CGFloat = 24
            while x < width - 24 { p.addEllipse(in: CGRect(x: x, y: 0, width: 3, height: 3)); x += 24 }
        }
        .fill(palette.accent.opacity(0.75))
        .frame(width: width, height: 3, alignment: .topLeading)
        .offset(x: -16)
    }
}

/// 유도로 대기 비행기(편명 표시).
private struct HoldingPlane: View {
    let topic: Topic
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            AirplaneView().frame(width: 66, height: 21)
            Text(topic.flightCode)
                .font(.mono(10, .semibold)).tracking(0.8)
                .foregroundStyle(StatusTone(topic.status) == .waiting ? palette.accent : palette.dim)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("대기 중 \(topic.flightCode) \(topic.status.rawValue)")
    }
}

/// 이륙 한 번. 편명표를 단 비행기가 달려 오르고 사라지면 `onFinished`를 한 번 부른다.
/// '동작 줄이기'에서는 그리지 않고 곧바로 끝낸다(TODAY 숫자는 이미 올라가 있다).
private struct TakeoffPlane: View {
    let event: TakeoffEvent
    let runwayWidth: CGFloat
    let onFinished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @Local private var start = Date()

    var body: some View {
        Group {
            if reduceMotion {
                Color.clear
            } else {
                TimelineView(.animation) { timeline in
                    let progress = timeline.date.timeIntervalSince(start) / TakeoffMotion.duration
                    plane(TakeoffMotion.pose(progress: progress, distance: max(0, runwayWidth - 150)))
                }
            }
        }
        .task {
            if !reduceMotion { try? await Task.sleep(for: .seconds(TakeoffMotion.duration)) }
            if !Task.isCancelled { onFinished() }
        }
        .allowsHitTesting(false)
    }

    private func plane(_ pose: TakeoffMotion.Pose) -> some View {
        let anchor = UnitPoint(x: 0.62, y: 0.78)
        return ZStack(alignment: .topLeading) {
            Ellipse().fill(Color.black.opacity(0.38)).frame(width: 116, height: 7).blur(radius: 2.5)
                .scaleEffect(pose.shadowScale).opacity(pose.shadowOpacity).offset(x: 24, y: 44)
            Text(event.flightCode)
                .font(.mono(10, .semibold)).tracking(1).foregroundStyle(palette.accent).opacity(pose.tagOpacity)
                .fixedSize().offset(x: -64, y: 20)
            Rectangle()
                .fill(LinearGradient(colors: [.clear, palette.ink.opacity(0.35)], startPoint: .leading, endPoint: .trailing))
                .frame(width: 220, height: 1.5)
                .scaleEffect(x: pose.trailScale, anchor: .trailing).opacity(pose.trailOpacity)
                .offset(x: 87 - 220, y: 31)
            AirplaneView(gearOpacity: pose.gear)
                .frame(width: 150, height: 48)
                .scaleEffect(pose.scale, anchor: anchor)
                .rotationEffect(.degrees(pose.rotation), anchor: anchor)
                .offset(y: pose.dy)
        }
        .frame(width: 150, height: 48, alignment: .topLeading)
        .opacity(pose.opacity)
        .offset(x: 12 + pose.dx, y: 58)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
