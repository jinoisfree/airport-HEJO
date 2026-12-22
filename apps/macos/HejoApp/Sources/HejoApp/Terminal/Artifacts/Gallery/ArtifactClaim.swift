import HejoCore
import SwiftUI

/// 수하물 벨트. 두 테마 모두 검은 판이다.
struct ArtifactClaim: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    /// 새 짐이 도착할 때마다 올라간다. 벨트가 다시 미끄러져 들어온다.
    var run = 0

    var body: some View {
        let belt = model.belt
        let clearable = !belt.unread.isEmpty || belt.requests.contains { $0.state != .working }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("BAGGAGE CLAIM").font(.mono(13, .semibold)).tracking(2).foregroundStyle(TerminalPalette.boardAmber)
                    .lineLimit(1).fixedSize()
                Text(ArtifactGalleryRules.summary(belt)).font(.system(size: 12)).foregroundStyle(Color(hex: 0x9AA1AD)).lineLimit(1)
                Spacer(minLength: 0)
                if clearable {
                    headerButton("모두 확인함", "artifact.belt.acknowledge") { Task { await model.acknowledgeAll() } }
                        .disabled(model.phase == .offline)
                }
                headerButton(state.beltExpanded ? "접기" : "펼치기", "artifact.belt.toggle") { state.beltExpanded.toggle() }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, state.beltExpanded ? 10 : 12)
            if state.beltExpanded {
                ArtifactBeltStrip(model: model, state: state, now: now, plays: !state.beltPlayed).id(run)
            }
        }
        .background(TerminalPalette.boardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: 0x8CAAD2, opacity: 0.15), lineWidth: 1))
    }

    private func headerButton(_ title: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12)).foregroundStyle(TerminalPalette.boardFlightInk).padding(.horizontal, 6).padding(.vertical, 2)
        }
        .buttonStyle(.hejo).fixedSize().accessibilityIdentifier(identifier)
    }
}

/// 움직이는 판과 그 위의 가방. 새로 만들어질 때 한 번만 미끄러져 들어온다.
private struct ArtifactBeltStrip: View {
    @EffectiveReduceMotion private var reduceMotion
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    /// 0이면 왼쪽 밖, 1이면 제자리.
    @Local private var ride: CGFloat

    init(model: any ArtifactScreenModel, state: ArtifactScreenState, now: Date, plays: Bool) {
        self.model = model
        self.state = state
        self.now = now
        _ride = Local(wrappedValue: plays ? 0 : 1)
    }

    var body: some View {
        let belt = model.belt
        let working = belt.requests.filter { $0.state == .working }
        let ride = reduceMotion ? 1 : self.ride
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(working) { ArtifactRequestBag(request: $0, model: model) }
                    ForEach(belt.unread) { ArtifactBag(artifact: $0, model: model, state: state, now: now) }
                    ForEach(belt.requests.filter { $0.state != .working }) { ArtifactRequestBag(request: $0, model: model) }
                }
                // 만드는 중인 첫 가방은 고무막 뒤에서 나오는 중이다.
                .padding(.leading, working.isEmpty ? 60 : -2).padding(.trailing, 12)
            }
            .offset(x: (ride - 1) * proxy.size.width * 1.15)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background {
                ArtifactBeltSlats().frame(width: proxy.size.width + 160).offset(x: (ride - 1) * 76)
            }
            .overlay(alignment: .leading) { ArtifactBeltFlaps() }
            .clipped()
        }
        .frame(height: 114)
        .background(Color(hex: 0x161B23))
        .padding(.top, 2).padding(.bottom, 6)
        .background(Color(hex: 0x2B323D))
        .onAppear {
            guard self.ride < 1 else { return }
            state.beltPlayed = true
            withAnimation(.timingCurve(0.2, 0.7, 0.25, 1, duration: 1.5)) { self.ride = 1 }
        }
    }
}

private struct ArtifactBeltSlats: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x1A2029)))
            let lean = size.height * 0.176
            var lines = Path()
            var x: CGFloat = -lean
            while x < size.width {
                lines.move(to: CGPoint(x: x + lean, y: 0))
                lines.addLine(to: CGPoint(x: x, y: size.height))
                x += 48
            }
            context.stroke(lines, with: .color(Color(hex: 0x0E1217)), lineWidth: 2)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 짐이 나오는 곳의 고무막.
private struct ArtifactBeltFlaps: View {
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { _ in Rectangle().fill(Color(hex: 0x07090C)).frame(width: 9) }
        }
        .padding(.trailing, 2)
        .background(Color(hex: 0x222935))
        .shadow(color: .black.opacity(0.55), radius: 7, x: 8, y: 0)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: 가방

private struct ArtifactBagShape: ViewModifier {
    var fill: UInt32

    func body(content: Content) -> some View {
        content
            .padding(8).frame(width: 236, height: 88, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10).fill(Color(hex: fill)).shadow(color: .black.opacity(0.45), radius: 5, x: 0, y: 5)
            }
    }
}

/// 안 열어 본 결과물.
private struct ArtifactBag: View {
    @EffectiveReduceMotion private var reduceMotion
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    @Local private var hovered = false

    var body: some View {
        let picked = model.selection?.contains(artifact.id)
        let person = "\(model.personName(artifact.profile)), \(ArtifactDate.text(artifact.updatedAt, now: now))"
        Button { ArtifactGalleryPress.press(artifact.id, model: model) } label: {
            HStack(spacing: 10) {
                ArtifactThumbnail(artifact: artifact, model: model)
                    .frame(width: 84, height: 70).clipShape(RoundedRectangle(cornerRadius: 5))
                ArtifactBagText(flight: artifact.flightCode, title: artifact.title) {
                    Text(person).font(.system(size: 12)).foregroundStyle(Color(hex: 0xA7AFBB)).lineLimit(1)
                }
            }
            .modifier(ArtifactBagShape(fill: hovered ? 0x2A3340 : 0x222A35))
            .overlay(alignment: .topTrailing) { if let picked { ArtifactTick(picked: picked).padding(6) } }
        }
        .buttonStyle(.hejo)
        .offset(y: hovered && !reduceMotion ? -3 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
        .contextMenu { ArtifactItemMenu(artifact: artifact, model: model, state: state) }
        .accessibilityLabel("새 결과물 \(artifact.title), \(artifact.kindName), \(artifact.flightCode), \(person)")
        .accessibilityAddTraits(picked == true ? .isSelected : [])
        .accessibilityIdentifier("artifact.bag.open.\(artifact.id)")
    }
}

/// 만드는 중이거나 멈춘 부탁.
private struct ArtifactRequestBag: View {
    let request: ArtifactRequest
    let model: any ArtifactScreenModel

    var body: some View {
        HStack(spacing: 10) {
            blueprint
            ArtifactBagText(flight: request.flightCode, title: request.title, titleLines: request.state == .working ? 2 : 1) {
                switch request.state {
                case .working:
                    status("\(model.personName(request.profile)), \(request.mode == .revise ? "고치는 중" : "만드는 중")", 0xFFC53D)
                case .failed:
                    status(request.mode == .revise ? "고치다 멈췄어요" : "만들다 멈췄어요", 0xFF8F87)
                    action("다시 시도", "artifact.bag.retry.\(request.messageID)") { Task { await model.retry(request) } }
                        .disabled(model.phase == .offline)
                case .empty:
                    status("결과물이 없어요", 0xA7AFBB)
                    action("대화 열기", "artifact.bag.topic.\(request.messageID)") { Task { await model.goToTopic(request.topicID) } }
                }
            }
        }
        .modifier(ArtifactBagShape(fill: request.state == .working ? 0x1B2430 : 0x222A35))
        .accessibilityElement(children: .contain)
    }

    private var blueprint: some View {
        Canvas { context, size in
            var lines = Path()
            for x in stride(from: 0, through: size.width, by: 12) { lines.move(to: CGPoint(x: x, y: 0)); lines.addLine(to: CGPoint(x: x, y: size.height)) }
            for y in stride(from: 0, through: size.height, by: 12) { lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: size.width, y: y)) }
            context.stroke(lines, with: .color(Color(hex: 0x8CAAD2, opacity: 0.15)), lineWidth: 1)
        }
        .frame(width: 84, height: 70)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(
            Color(hex: request.state == .failed ? 0xFF7B72 : 0x5F7391), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
        .accessibilityHidden(true)
    }

    private func status(_ text: String, _ color: UInt32) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color(hex: color)).lineLimit(1)
    }

    private func action(_ title: String, _ identifier: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.system(size: 12, weight: .semibold)).underline().foregroundStyle(.white)
        }
        .buttonStyle(.hejo)
        .accessibilityLabel("\(request.title) \(title)").accessibilityIdentifier(identifier)
    }
}

private struct ArtifactBagText<Bottom: View>: View {
    let flight: String
    let title: String
    var titleLines = 2
    @ViewBuilder let bottom: () -> Bottom

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(flight).font(.mono(11, .semibold)).foregroundStyle(TerminalPalette.boardBlue).lineLimit(1)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: 0xF3F0E6))
                .lineLimit(titleLines).multilineTextAlignment(.leading)
            bottom()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
