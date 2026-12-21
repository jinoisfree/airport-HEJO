// 첫 화면 GATES 열 맨 위의 관제실 칸(펫이 일하는 장면). 작업 head-control-room, 시안 hejo-chat-office-v6-1.html(높이 138, 위쪽만 자름).
// 동작 결정·타임라인·시선은 `OfficePlayback`(순수 값), 그림은 `OfficeAtlas`가 맡는다. 이 뷰는 그리기와 누름만 한다.
import AppKit
import HejoCore
import SwiftUI

/// 관제실 칸. 폭은 부모(GATES 열)에 맞추고 높이는 `ControlRoomBox.height`로 고정한다.
struct ControlRoomBox: View {
    static let height: CGFloat = 138
    static let cornerRadius: CGFloat = 12
    static let accessibilityIdentifier = "controlRoom.box"
    static let unassignedText = "헤드를 지정하세요"
    /// 그리는 간격(초). 동작 줄이기면 첫 컷만 쓰므로 1초마다 신호·졸기만 확인한다.
    static let frameInterval: TimeInterval = 1.0 / 20
    static let reducedFrameInterval: TimeInterval = 1

    let model: TerminalModel
    var collapsible = false
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion
    @Local private var tracker = ControlRoomTracker()

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? Self.reducedFrameInterval : Self.frameInterval)) { tick in
            let frame = tracker.frame(signals: PetSignals(model.petSnapshot), reduceMotion: reduceMotion)
            content(frame, date: tick.date)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
    }

    private var isAssigned: Bool { collapsible ? model.lightReady : model.head?.isAssigned == true }

    /// 컷에 그릴 바탕 그림과 앞 층 그림(날파리 사냥 컷만, 다른 그림이면 `nil`). 저장소가 없으면 `nil`(칸은 바탕만).
    /// 뷰(`scene`)가 이 함수를 그대로 쓴다.
    @MainActor
    static func sceneryLayers(for frame: OfficeFrame, atlas: OfficeAtlas?) -> (image: NSImage, foreground: NSImage?)? {
        guard let atlas else { return nil }
        return (atlas.image(frame), atlas.foreground(frame))
    }

    @ViewBuilder
    private func content(_ frame: OfficeFrame, date: Date) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        let phone = frame.motion == .phone
        Button(action: open) { scene(frame, date: date) }
            .buttonStyle(.hejo(.row))
            .clipShape(shape)
            .roomBox(radius: Self.cornerRadius, highlighted: model.isHeadSelected || phone)
            // 허락 대기면 강조색 테두리 바깥에 옅은 띠를 하나 더 두른다(시안 `.petbox.office[data-state=phone]`).
            .overlay {
                if phone {
                    RoundedRectangle(cornerRadius: Self.cornerRadius + 3)
                        .strokeBorder(palette.accent.opacity(0.18), lineWidth: 3)
                        .padding(-3)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if collapsible {
                    LightRoomPointer(onClick: open).accessibilityHidden(true)
                }
            }
            .contextMenu {
                if collapsible {
                    Button("펫으로 접기", action: open)
                    Button("전체에서 관제실 설정 열기") { model.openFullControlSettings() }
                } else {
                    ForEach(ControlRoomMenuItem.allCases, id: \.self) { item in
                        if item == .settings { Divider() }
                        Button(item.title) { Task { await model.perform(item) } }
                    }
                }
            }
            .help(helpText)
            // `Button`이라 접근성 `AXPress`로 눌린다. 라벨이 안쪽 글(TWR·상태 글)을 대신한다.
            .accessibilityLabel("관제실, \(frame.motion.statusText)")
            .accessibilityHint(collapsible ? helpText : (isAssigned ? "" : Self.unassignedText))
            .accessibilityIdentifier(Self.accessibilityIdentifier)
    }

    private func scene(_ frame: OfficeFrame, date: Date) -> some View {
        GeometryReader { proxy in
            // 좁은 라이트에서는 그림 양옆을 잘라 높이를 채운다. 시선도 자르기 전의 실제 그림 폭으로 계산한다.
            let width = collapsible ? max(proxy.size.width, proxy.size.height * OfficeLayout.aspectRatio) : proxy.size.width
            ZStack(alignment: .bottom) {
                if let layers = Self.sceneryLayers(for: frame, atlas: OfficeAtlas.shared) {
                    // 폭에 맞춰 늘리고 아래쪽에 붙인다. 칸보다 높은 만큼 위쪽(하늘)만 잘린다.
                    // 채도·투명도·흐림은 앞 층까지 포함한 장면 전체에 건다.
                    OfficeScenery(image: layers.image, pose: frame.picture, date: date,
                                  reduced: reduceMotion, visibleHeight: proxy.size.height,
                                  foreground: layers.foreground)
                        .frame(width: width, height: OfficeLayout.imageHeight(forWidth: width))
                        .saturation(isAssigned ? 1 : 0.2)
                        .opacity(isAssigned ? 1 : 0.45)
                        .blur(radius: isAssigned ? 0 : 1.5)
                }
            }
            .frame(width: width, height: proxy.size.height, alignment: .bottom)
            .background(ControlRoomScreenRectReader(tracker: tracker))
            .frame(width: proxy.size.width)
            .clipped()
            .overlay(alignment: .topLeading) { chip(frame.motion).padding(6) }
            .overlay {
                if collapsible ? model.lightHeadUnassigned : !isAssigned {
                    Text(Self.unassignedText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(chipBackground, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .contentShape(Rectangle())
    }

    /// 왼쪽 위 표시: 노란 `TWR` 글자판 + 상태 글(시안 `.chip`).
    private func chip(_ motion: OfficeMotion) -> some View {
        HStack(spacing: 5) {
            Text("TWR")
                .font(.mono(9, .bold))
                .foregroundStyle(TerminalPalette.amberInk)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color(hex: 0xF2B01E), in: RoundedRectangle(cornerRadius: 4))
            Text(motion.statusText)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.leading, 2)
        .padding(.trailing, 7)
        .padding(.vertical, 2)
        .background(chipBackground, in: RoundedRectangle(cornerRadius: 6))
    }

    private var chipBackground: Color {
        palette.isDark ? Color(hex: 0x0C1522, opacity: 0.72) : Color(hex: 0x24324A, opacity: 0.78)
    }

    private var helpText: String {
        if collapsible { return "누르면 펫으로 접고, 끌면 창을 옮겨요" }
        guard isAssigned else { return "누르면 관제실 설정에서 헤드를 지정해요" }
        switch model.controlRoomClickTarget {
        case .chat: return "누르면 관제탑(헤드)과 대화"
        case .memory: return "누르면 관제 기록부를 열어요"
        }
    }

    /// 누르면: 헤드 미지정이면 관제실 설정, 아니면 설정(펫 탭)의 '누르면 갈 곳'(`TerminalModel.openControlRoom`).
    private func open() {
        if collapsible { model.submit(.closeTerminal); return }
        Task { await model.openControlRoom() }
    }
}

/// 칸의 재생 상태와 화면 위치를 그리기 사이에 들고 있는 참조. 바꿔도 다시 그리기를 부르지 않는다(관찰 대상 아님).
@MainActor
final class ControlRoomTracker {
    weak var view: NSView?
    private var playback = OfficePlayback()

    /// 칸의 화면 좌표 사각형(y 위로 +). 창에 아직 붙지 않았으면 `nil`.
    var screenRect: CGRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    func frame(signals: PetSignals, reduceMotion: Bool) -> OfficeFrame {
        playback.update(now: ProcessInfo.processInfo.systemUptime, signals: signals, pointer: NSEvent.mouseLocation,
                        box: screenRect, reduceMotion: reduceMotion)
    }
}

/// 칸 뒤에 깔려 화면 위치만 알려 주는 빈 뷰. 누름은 통과시킨다.
private struct ControlRoomScreenRectReader: NSViewRepresentable {
    let tracker: ControlRoomTracker

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        tracker.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { tracker.view = nsView }

    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
