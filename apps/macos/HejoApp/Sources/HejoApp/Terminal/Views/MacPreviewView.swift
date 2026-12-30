import HejoCore
import SwiftUI

private struct MacPreviewVisibleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var macPreviewVisible: Bool {
        get { self[MacPreviewVisibleKey.self] }
        set { self[MacPreviewVisibleKey.self] = newValue }
    }
}

/// 보이는 헤드 답 하나가 조회를 맡는다. 확대해도 새 요청이나 입력 경로를 만들지 않는다.
struct MacPreviewRow: View {
    let terminal: TerminalModel
    let client: PluginClient
    let target: MacPreviewMonitor.Target
    let activity: String?
    @Environment(\.isRowVisible) private var rowVisible
    @Environment(\.macPreviewVisible) private var windowVisible
    @Environment(\.isEnabled) private var enabled
    @Local private var inViewport = false

    private struct Watch: Equatable {
        let target: MacPreviewMonitor.Target
        let activity: String?
    }

    private var watch: Watch? {
        guard enabled, windowVisible, rowVisible, inViewport,
              !terminal.vault.protected, terminal.overlay == nil else { return nil }
        return Watch(target: target, activity: activity)
    }

    var body: some View {
        let monitor = terminal.macMonitor
        VStack(spacing: 0) {
            if watch != nil, monitor.target == target, monitor.showing {
                MacPreviewPanel(terminal: terminal, client: client, target: target, large: false)
                    .padding(.bottom, 4)
            }
        }
        .frame(minWidth: 1, minHeight: 1)
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
            return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { inViewport = $0 }
        .onChange(of: watch, initial: true) { old, new in
            guard let new else {
                if let old { monitor.stopReading(for: old.target) }
                return
            }
            monitor.watch(new.target, active: new.activity != nil) { [client, target] in
                try await client.macPreview(topicID: target.topic, deliveryID: target.delivery)
            }
        }
        .onDisappear { monitor.stopReading(for: target) }
        .transaction { $0.animation = nil }
    }
}

struct MacPreviewPanel: View {
    let terminal: TerminalModel
    let client: PluginClient
    let target: MacPreviewMonitor.Target
    let large: Bool
    private var monitor: MacPreviewMonitor { terminal.macMonitor }
    private var blocked: Bool { monitor.state == .blocked || monitor.state == .hidden }

    var body: some View {
        VStack(spacing: 0) {
            if monitor.image != nil || blocked {
                HStack(spacing: 10) {
                    Text(blocked ? "화면 전송 중단" : "● 화면 전체를 보여 주는 중")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(hex: 0xFFD16A))
                    Spacer(minLength: 4)
                    stop
                }.padding(.horizontal, 12).padding(.vertical, 10)
            }
            if let image = monitor.image {
                Button { monitor.enlarged.toggle() } label: {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            if let pointer = monitor.pointer {
                                MacPointerOverlay(motion: pointer)
                                    .id(pointer.step)
                                    .allowsHitTesting(false)
                            }
                        }
                        .clipped()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(large ? "미니 모니터 축소" : "미니 모니터 확대")
            } else if blocked || large {
                Color(hex: 0x0E192A)
                    .aspectRatio(1.6, contentMode: .fit)
                    .overlay {
                        Text(monitor.state == .blocked ? "macOS가 화면 촬영을 차단했어요"
                            : blocked ? "화면을 불러오지 못했어요" : "다음 화면을 기다리는 중")
                            .multilineTextAlignment(.center)
                            .padding()
                    }
            }
            VStack(alignment: .leading, spacing: 16) {
                if monitor.state != .terminal || monitor.held {
                    HStack(spacing: 10) {
                        shieldButton
                        if let shieldText { Text(shieldText).fontWeight(.semibold) }
                    }
                }
                if monitor.shieldFailed {
                    Text("요청을 확인하지 못했어요. 다시 시도해 주세요.").foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    Text(action).fontWeight(.semibold)
                    if monitor.image != nil || blocked {
                        Text("보기 전용").foregroundStyle(Color(hex: 0xA7B8CE))
                    }
                    Spacer(minLength: 4)
                    if monitor.image != nil || large {
                        Button(large ? "작게 보기" : "크게 보기") { monitor.enlarged.toggle() }
                            .keyboardShortcut(large ? .cancelAction : nil)
                    } else if monitor.state == .terminal {
                        stop
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .font(.system(size: 13))
        .buttonStyle(MonitorButton())
        .foregroundStyle(Color(hex: 0xEDF2FB))
        .frame(maxWidth: large ? 1160 : .infinity)
        .background(Color(hex: 0x17273C))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(hex: 0x334862)))
        .transaction { $0.animation = nil }
    }

    private var shieldButton: some View {
        Button(monitor.held ? "이어서 하기" : "AI 눈 가리기") {
            Task {
                guard monitor.target == target else { return }
                await monitor.toggleShield { enabled in
                    try await client.setMacPreviewShield(topicID: target.topic, deliveryID: target.delivery, enabled: enabled)
                }
            }
        }
        .disabled(monitor.requestingShield)
        .accessibilityIdentifier("chat.macPreview.shield")
    }

    private var stop: some View {
        Button("바로 끄기") {
            if monitor.target == target { terminal.turnOffMacPreview(using: client) }
        }
            .buttonStyle(MonitorButton(stop: true))
            .help("모든 기기의 미니 모니터를 끕니다. 관제실 설정에서 다시 켤 수 있습니다.")
            .accessibilityIdentifier("chat.macPreview.stop")
    }

    private var action: String {
        switch monitor.state {
        case .hidden: "화면 확인 불가"
        case .blocked: "시스템 차단"
        case .terminal: "터미널에서 맥 조작 중"
        case .idle, .off: "서버 맥"
        case .visible:
            switch monitor.motion {
            case .click: "누르는 중"
            case .drag: "드래그 중"
            case .type: "입력 중"
            case .up: "↑ 위로 스크롤 중"
            case .down: "↓ 아래로 스크롤 중"
            case .left: "← 왼쪽으로 스크롤 중"
            case .right: "→ 오른쪽으로 스크롤 중"
            case .watch, nil: "화면 확인 중"
            }
        }
    }

    private var shieldText: String? {
        switch monitor.shield {
        case .clear: nil
        case .pending: "차단 확인 중"
        case .protected: "나만 보는 중 · AI는 볼 수 없음"
        case .limited: "AI 차단 미확인"
        }
    }
}

private struct MonitorButton: ButtonStyle {
    var stop = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(Color(hex: stop ? 0xFFB4AB : 0xEDF2FB))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(Color(hex: configuration.isPressed ? 0x314762 : 0x1B2F47), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: stop ? 0x805356 : 0x526680)))
    }
}

private struct MacPointerOverlay: View {
    let motion: MacPointerMotion
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        let dates = reduceMotion ? [Date.distantPast] : (0...35).map { motion.began.addingTimeInterval(Double($0) / 60) }
        TimelineView(.explicit(dates)) { timeline in
            let sample = motion.sample(at: timeline.date, reduceMotion: reduceMotion)
            Canvas { context, size in
                let point = CGPoint(x: sample.point.x * size.width, y: sample.point.y * size.height)
                let gold = Color(hex: 0xFFCF5A)
                if motion.drag {
                    var line = Path()
                    line.move(to: CGPoint(x: motion.start.x * size.width, y: motion.start.y * size.height))
                    line.addLine(to: point)
                    context.stroke(line, with: .color(gold), style: .init(lineWidth: 3, lineCap: .round))
                }
                context.translateBy(x: point.x, y: point.y)
                if let ripple = sample.ripple {
                    let radius = 5 + 21 * ripple
                    let bounds = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
                    context.stroke(Path(ellipseIn: bounds), with: .color(gold.opacity(1 - ripple)), lineWidth: 2.5)
                }
                // 가장자리에서 화살촉을 옮기지 않고 꼬리가 향하는 쪽만 바꾼다.
                let dx: CGFloat = size.width - point.x < 40 ? -1 : 1
                let dy: CGFloat = size.height - point.y < 36 ? -1 : 1
                var arrow = Path()
                arrow.move(to: .zero)
                arrow.addLine(to: CGPoint(x: 2 * dx, y: 18 * dy))
                arrow.addLine(to: CGPoint(x: 7 * dx, y: 12 * dy))
                arrow.addLine(to: CGPoint(x: 17 * dx, y: 12 * dy))
                arrow.closeSubpath()
                context.fill(arrow, with: .color(gold))
                context.stroke(arrow, with: .color(.black), style: .init(lineWidth: 1.2, lineJoin: .round))
                let label = CGPoint(x: 22 * dx, y: 21 * dy)
                let rect = CGRect(x: label.x - 10, y: label.y - 7, width: 20, height: 14)
                context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(gold))
                context.draw(Text("AI").font(.mono(10, .bold)).foregroundColor(.black), at: label)
            }
        }
        .accessibilityHidden(true)
    }
}
