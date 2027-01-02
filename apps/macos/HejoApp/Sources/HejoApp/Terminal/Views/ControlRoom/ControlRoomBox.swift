// 첫 화면 GATES 열 맨 위의 관제실 칸(펫이 일하는 장면). 작업 head-control-room, 시안 hejo-chat-office-v6-1.html(높이 138, 위쪽만 자름).
// 동작 결정·타임라인·시선은 `OfficePlayback`(순수 값), 그림은 `OfficeAtlas`가 맡는다. 이 뷰는 그리기와 누름만 한다.
// 다시 그리기(작업 449b53df 11.2절): 시계는 장면(`ControlRoomLiveScene`) 안에만 있다. 칸의 틀(단추·메뉴·도움말·
// 접근성·테두리·표시 칩·안내 글)은 시계 밖에 있어, 장면이 올려 주는 논리 동작(`motion`)이나 모델 값이 바뀔 때만 다시 만들어진다.
// 장면 안의 펫 그림과 낮밤 효과는 `OfficeScenery`가 입력이 같으면 다시 만들지 않는다.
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
    @Environment(\.officeRenderProbe) private var probe
    @Local private var tracker = ControlRoomTracker()
    /// 장면이 올려 준 논리 동작. 장면의 동작이 보이는 동작(`shownMotion`)과 다를 때만 쓴다.
    @Local private var motion: OfficeMotion?

    /// 틀에 보이는 논리 동작(상태 글·강조 테두리·접근성 라벨). 장면이 아직 다른 동작을 올려 주지 않았으면
    /// 신호로 정한 기본 동작(`OfficeMotion.base`)이다. 그래서 처음 띄울 때 장면의 동작이 기본 동작과 같으면 틀을 한 번만 만든다.
    private var shownMotion: OfficeMotion {
        motion ?? OfficeMotion.base(for: PetSignals(model.petSnapshot))
    }

    var body: some View {
        let _ = probe?.record(.chrome)
        let motion = shownMotion
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        let phone = motion == .phone
        Button(action: open) {
            ControlRoomLiveScene(model: model, tracker: tracker, collapsible: collapsible, isAssigned: isAssigned) { next in
                // 보이는 동작과 같으면 상태를 쓰지 않는다(틀을 다시 만들지 않는다).
                if next != shownMotion { self.motion = next }
            }
            .overlay(alignment: .topLeading) { chip(motion).padding(6) }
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
            .contentShape(Rectangle())
        }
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
        .accessibilityLabel("관제실, \(motion.statusText)")
        .accessibilityHint(collapsible ? helpText : (isAssigned ? "" : Self.unassignedText))
        .accessibilityIdentifier(Self.accessibilityIdentifier)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
    }

    private var isAssigned: Bool { collapsible ? model.lightReady : model.head?.isAssigned == true }

    /// 컷에 그릴 바탕 그림과 앞 층 그림(날파리 사냥 컷만, 다른 그림이면 `nil`). 저장소가 없으면 `nil`(칸은 바탕만).
    /// 장면(`ControlRoomLiveScene`)이 이 함수를 그대로 쓴다.
    @MainActor
    static func sceneryLayers(for frame: OfficeFrame, atlas: OfficeAtlas?) -> (image: NSImage, foreground: NSImage?)? {
        guard let atlas else { return nil }
        return (atlas.image(frame), atlas.foreground(frame))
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

/// 칸 안의 움직이는 장면(펫 그림 + 낮밤 효과). 시계는 여기에만 있다. 시계가 뛸 때마다 컷을 계산해 `OfficeScenery`에 넘기고,
/// 논리 동작이 바뀔 때만 `onMotion`으로 틀에 올려 준다(매 틱 상태를 바꾸지 않는다).
private struct ControlRoomLiveScene: View {
    let model: TerminalModel
    let tracker: ControlRoomTracker
    let collapsible: Bool
    let isAssigned: Bool
    let onMotion: (OfficeMotion) -> Void
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Environment(\.officeRenderProbe) private var probe
    @Environment(\.officeSceneClock) private var clock
    @Local private var visible = false

    var body: some View {
        GeometryReader { proxy in
            // 좁은 라이트에서는 그림 양옆을 잘라 높이를 채운다. 시선도 자르기 전의 실제 그림 폭으로 계산한다.
            let width = collapsible ? max(proxy.size.width, proxy.size.height * OfficeLayout.aspectRatio) : proxy.size.width
            let reduced = reduceMotion
            let interval = reduced ? ControlRoomBox.reducedFrameInterval : ControlRoomBox.frameInterval
            let signals = PetSignals(model.petSnapshot)
            let height = proxy.size.height
            SceneCanvas(running: visible && enabled, interval: interval) { layer, date, size, scale in
                let frame = tracker.frame(signals: signals, reduceMotion: reduced)
                probe?.record(.tick)
                tracker.report(frame.motion, to: onMotion)
                guard let layers = ControlRoomBox.sceneryLayers(for: frame, atlas: OfficeAtlas.shared) else { return }
                let scenery = OfficeScenery(image: layers.image, pose: frame.picture, date: clock.date(date),
                                            reduced: reduced, visibleHeight: height, foreground: layers.foreground)
                tracker.paint(scenery, on: layer, size: size, scale: scale, probe: probe)
            }
            .frame(width: width, height: OfficeLayout.imageHeight(forWidth: width))
            .saturation(isAssigned ? 1 : 0.2)
            .opacity(isAssigned ? 1 : 0.45)
            .blur(radius: isAssigned ? 0 : 1.5)
            .frame(width: width, height: height, alignment: .bottom)
            .background(ControlRoomScreenRectReader(tracker: tracker))
            .background(WindowVisibilityReader { visible = $0 })
            .frame(width: proxy.size.width)
            .clipped()
        }
    }
}

/// 칸의 재생 상태와 화면 위치를 그리기 사이에 들고 있는 참조. 바꿔도 다시 그리기를 부르지 않는다(관찰 대상 아님).
@MainActor
final class ControlRoomTracker {
    weak var view: NSView?
    private var playback = OfficePlayback()

    private var lastMotion: OfficeMotion?
    private var picture: OfficeSceneryPicture?
    private var effects: OfficeSceneryEffects?
    private var foreground: NSImage?
    private let overlay = CALayer()

    func report(_ motion: OfficeMotion, to onMotion: @escaping (OfficeMotion) -> Void) {
        guard lastMotion != motion else { return }
        lastMotion = motion
        DispatchQueue.main.async { onMotion(motion) }
    }

    /// 바탕 컷과 낮밤 효과는 서로 다른 때에 바뀐다. 각 층의 마지막 한 장만 보관한다.
    func paint(_ scenery: OfficeScenery, on layer: CALayer, size: CGSize, scale: CGFloat, probe: OfficeRenderProbe?) {
        let resize = overlay.superlayer !== layer || overlay.bounds.size != size || overlay.contentsScale != scale
        if resize {
            if overlay.superlayer !== layer {
                overlay.removeFromSuperlayer()
                layer.addSublayer(overlay)
            }
            overlay.frame = CGRect(origin: .zero, size: size)
            overlay.contentsScale = scale
        }
        let nextPicture = scenery.picture
        if resize || picture != nextPicture {
            picture = nextPicture
            layer.contents = SceneCanvas.image(nextPicture.environment(\.officeRenderProbe, probe), size: size, scale: scale)
        }
        let nextEffects = scenery.effects
        if resize || effects != nextEffects || foreground !== scenery.foreground {
            effects = nextEffects
            foreground = scenery.foreground
            overlay.contents = SceneCanvas.image(scenery.overlay(nextEffects).environment(\.officeRenderProbe, probe),
                                                 size: size, scale: scale)
        }
    }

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

/// 장면의 낮밤을 정하는 시계. 기본은 실제 시계(시계가 뛴 시각 그대로)이고, 시험만 낮·야식 시간대를 골라 넣는다.
struct OfficeSceneClock: Sendable {
    let date: @Sendable (Date) -> Date

    static let system = OfficeSceneClock { $0 }
}

private struct OfficeSceneClockKey: EnvironmentKey {
    static let defaultValue = OfficeSceneClock.system
}

extension EnvironmentValues {
    var officeSceneClock: OfficeSceneClock {
        get { self[OfficeSceneClockKey.self] }
        set { self[OfficeSceneClockKey.self] = newValue }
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
