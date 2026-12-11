// HEJO v1 10단계 추가 3(갈래 D, L2). 가운데 열과 채팅 사이 연결선 자리의 세로 끌기 손잡이.
// 끌면 두 너비가 맞바뀌고(채팅 448…가운데가 최소가 될 때까지), 두 번 누르면 기본 너비, 접근성 증가·감소는 24pt씩이다.
import AppKit
import SwiftUI

/// 가운데 영역과 채팅 카드를 잇는 점선(시안의 `.wire`).
struct ConnectorWire: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .trailing) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 6))
                path.addLine(to: CGPoint(x: TerminalColumnLayout.connectorWidth, y: 6))
            }
            .stroke(palette.accent, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
            Circle().fill(palette.accent).frame(width: 10, height: 10).offset(x: -4)
        }
        .frame(height: 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// 연결선 자리를 덮는 손잡이. 점선 모양은 그대로이고, 위에 올리면 좌우 크기 조절 커서와 얇은 손잡이 표시가 나온다.
struct ChatWidthHandle: View {
    /// 접근성 이름(AX 스모크가 이 이름으로 찾는다).
    static let accessibilityName = "채팅 너비 조절"
    /// 손잡이 위의 커서.
    static let cursor: NSCursor = .resizeLeftRight
    /// 손잡이의 시작점 위 여백(점선이 시안 자리에 놓이도록).
    static let wireTopInset: CGFloat = 236

    let model: TerminalModel
    /// 지금 창 내용 너비(분배 계산용). 모델의 값은 한 박자 늦을 수 있어 화면의 실제 값을 받는다.
    let windowWidth: CGFloat
    @Environment(\.palette) private var palette
    @Local private var dragStart: CGFloat?
    @Local private var hovering = false

    var body: some View {
        let chat = model.columns(windowWidth: windowWidth).chat
        ZStack(alignment: .top) {
            Capsule().fill(palette.accent.opacity(dragStart != nil ? 0.9 : 0.55))
                .frame(width: 4, height: 56)
                .opacity(hovering || dragStart != nil ? 1 : 0)
                .frame(maxHeight: .infinity)
            ConnectorWire().padding(.top, Self.wireTopInset)
        }
        .frame(width: TerminalColumnLayout.connectorWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .background(ResizeCursorArea(cursor: Self.cursor))
        .onHover { hovering = $0 }
        // 창 좌표로 재서, 손잡이가 움직여도(채팅이 넓어져도) 끌기 양이 흔들리지 않는다.
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStart ?? chat
                    if dragStart == nil { dragStart = start }
                    model.setChatWidth(TerminalColumnLayout.dragged(startChat: start, translation: value.translation.width, windowWidth: windowWidth))
                }
                .onEnded { _ in dragStart = nil }
        )
        .onTapGesture(count: 2) { model.resetChatWidth() }
        .help("끌어서 가운데·채팅 너비 조절, 두 번 누르면 기본 너비")
        // 접근성: 손잡이 모양(ZStack·제스처)은 AX 역할이 없어(AXUnknown) 값이 읽히지 않는다.
        // 그래서 접근성에는 같은 값의 슬라이더(AXSlider, 값 `NNNpt`)로 보이게 하고, 증가·감소는 모델의 24pt 조절(최소 448)로 보낸다.
        .accessibilityRepresentation {
            Slider(value: accessibilityWidth(chat), in: accessibilityRange, step: TerminalColumnLayout.adjustStep) {
                Text(Self.accessibilityName)
            }
            .accessibilityLabel(Self.accessibilityName)
            .accessibilityValue(Self.accessibilityValue(chat))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.adjustChatWidth(steps: 1)
                case .decrement: model.adjustChatWidth(steps: -1)
                @unknown default: break
                }
            }
        }
    }

    /// 접근성 값 글(`448pt`).
    static func accessibilityValue(_ chat: CGFloat) -> String { "\(Int(chat.rounded()))pt" }

    /// 접근성 슬라이더 범위: 채팅 최소(448)…지금 창에서의 최대(슬라이더 눈금이 한 칸은 있도록 적어도 448+24).
    private var accessibilityRange: ClosedRange<CGFloat> {
        let low = TerminalColumnLayout.chatMinimum
        return low...max(low + TerminalColumnLayout.adjustStep, TerminalColumnLayout.maximumChat(windowWidth: windowWidth))
    }

    /// 슬라이더 값 연결. 보조 기술이 값을 바꾸면 방향만 보고 한 칸(24pt)씩 조절한다(최소·최대는 모델이 지킨다).
    private func accessibilityWidth(_ chat: CGFloat) -> Binding<CGFloat> {
        Binding(
            get: { chat },
            set: { value in
                if value > chat { model.adjustChatWidth(steps: 1) } else if value < chat { model.adjustChatWidth(steps: -1) }
            })
    }
}

/// 이 영역 위에서 마우스 커서를 바꾸는 투명 뷰(클릭은 아래 SwiftUI 손잡이로 통과시킨다).
struct ResizeCursorArea: NSViewRepresentable {
    let cursor: NSCursor
    func makeNSView(context: Context) -> ResizeCursorView { ResizeCursorView(cursor: cursor) }
    func updateNSView(_ nsView: ResizeCursorView, context: Context) {}
}

final class ResizeCursorView: NSView {
    let cursor: NSCursor
    init(cursor: NSCursor) {
        self.cursor = cursor
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        // 앱이 뒤에 있거나 비활성 패널이어도 커서가 바뀌도록 `.activeAlways`.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
}
