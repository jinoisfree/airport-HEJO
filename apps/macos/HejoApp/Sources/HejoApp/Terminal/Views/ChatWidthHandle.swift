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
    var body: some View {
        let chat = model.columns(windowWidth: windowWidth).chat
        ChatWidthControl(
            accessibility: ChatWidthAccessibility(
                label: Self.accessibilityName, chat: chat,
                range: TerminalColumnLayout.chatMinimum...TerminalColumnLayout.maximumChat(windowWidth: windowWidth),
                adjust: { [model] steps in model.adjustChatWidth(steps: steps) }),
            drag: { start, translation in
                model.setChatWidth(TerminalColumnLayout.dragged(startChat: start, translation: translation, windowWidth: windowWidth))
            },
            reset: { model.resetChatWidth() })
    }

    static func accessibilityValue(_ chat: CGFloat) -> String { "\(Int(chat.rounded()))pt" }
}

struct FinanceChatWidthHandle: View {
    @Binding var width: CGFloat
    let windowWidth: CGFloat

    var body: some View {
        ChatWidthControl(
            accessibility: ChatWidthAccessibility(
                label: "금융 채팅 너비 조절", chat: FinanceChatLayout.clamped(width, windowWidth: windowWidth),
                range: FinanceChatLayout.range(windowWidth: windowWidth),
                adjust: { steps in
                    let current = FinanceChatLayout.clamped(width, windowWidth: windowWidth)
                    width = FinanceChatLayout.clamped(current + CGFloat(steps) * TerminalColumnLayout.adjustStep, windowWidth: windowWidth)
                }),
            drag: { start, translation in
                width = FinanceChatLayout.clamped(start - translation, windowWidth: windowWidth)
            },
            reset: { width = FinanceChatLayout.defaultWidth })
    }
}

private struct ChatWidthControl: View {
    let accessibility: ChatWidthAccessibility
    let drag: (CGFloat, CGFloat) -> Void
    let reset: () -> Void
    @Environment(\.palette) private var palette
    @Local private var dragStart: CGFloat?
    @Local private var hovering = false

    var body: some View {
        ZStack(alignment: .top) {
            Capsule().fill(palette.accent.opacity(dragStart != nil ? 0.9 : 0.55))
                .frame(width: 4, height: 56)
                .opacity(hovering || dragStart != nil ? 1 : 0)
                .frame(maxHeight: .infinity)
            ConnectorWire().padding(.top, ChatWidthHandle.wireTopInset)
        }
        .frame(width: TerminalColumnLayout.connectorWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        // 손잡이 모양(ZStack·제스처)은 SwiftUI 가 값 없는 AXUnknown 으로만 내보내 AX 값이 비었다(10단계 보완 2, L2).
        // 그래서 SwiftUI 쪽은 접근성에서 숨기고, 아래 AppKit 뷰 하나가 커서와 접근성(슬라이더·값·증가·감소)을 함께 맡는다.
        .accessibilityHidden(true)
        .onHover { hovering = $0 }
        // 창 좌표로 재서, 손잡이가 움직여도(채팅이 넓어져도) 끌기 양이 흔들리지 않는다.
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStart ?? accessibility.chat
                    if dragStart == nil { dragStart = start }
                    drag(start, value.translation.width)
                }
                .onEnded { _ in dragStart = nil }
        )
        .onTapGesture(count: 2) { reset() }
        .help("끌어서 가운데·채팅 너비 조절, 두 번 누르면 기본 너비")
        .background(ResizeCursorArea(cursor: ChatWidthHandle.cursor, accessibility: accessibility))
    }
}

/// 손잡이의 접근성 내용: 이름, 지금 채팅 너비, 범위, 증가(+1)·감소(-1) 동작(모델의 24pt 조절, 끌기와 같은 저장 경로).
struct ChatWidthAccessibility {
    var label: String
    var chat: CGFloat
    var range: ClosedRange<CGFloat>
    var adjust: @MainActor (Int) -> Void
}

/// 이 영역 위에서 마우스 커서를 바꾸는 투명 뷰(클릭은 아래 SwiftUI 손잡이로 통과시킨다).
/// `accessibility`가 있으면 이 뷰가 접근성 슬라이더(AXSlider: 이름·값·최소·최대·AXIncrement/AXDecrement)가 된다.
struct ResizeCursorArea: NSViewRepresentable {
    let cursor: NSCursor
    var accessibility: ChatWidthAccessibility? = nil
    func makeNSView(context: Context) -> ResizeCursorView {
        let view = ResizeCursorView(cursor: cursor)
        view.handleAccessibility = accessibility
        return view
    }
    func updateNSView(_ nsView: ResizeCursorView, context: Context) { nsView.handleAccessibility = accessibility }
}

final class ResizeCursorView: NSView {
    let cursor: NSCursor
    /// 손잡이 접근성 내용(없으면 접근성에 나타나지 않는다).
    var handleAccessibility: ChatWidthAccessibility?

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

    // MARK: 접근성(L2): 값은 지금 채팅 너비 정수(pt), 증가·감소는 24pt씩(최소·최대에서 멈춤은 모델이 지킨다).

    override func isAccessibilityElement() -> Bool { handleAccessibility != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { handleAccessibility == nil ? nil : .slider }
    override func accessibilityLabel() -> String? { handleAccessibility?.label }
    override func accessibilityValue() -> Any? { handleAccessibility.map { NSNumber(value: Int($0.chat.rounded())) } }
    override func accessibilityValueDescription() -> String? { handleAccessibility.map { ChatWidthHandle.accessibilityValue($0.chat) } }
    override func accessibilityMinValue() -> Any? { handleAccessibility.map { NSNumber(value: Int($0.range.lowerBound.rounded())) } }
    override func accessibilityMaxValue() -> Any? { handleAccessibility.map { NSNumber(value: Int($0.range.upperBound.rounded())) } }
    override func accessibilityOrientation() -> NSAccessibilityOrientation { .horizontal }
    override func isAccessibilityEnabled() -> Bool { true }

    override func accessibilityPerformIncrement() -> Bool { adjust(1) }
    override func accessibilityPerformDecrement() -> Bool { adjust(-1) }

    private func adjust(_ steps: Int) -> Bool {
        guard let handleAccessibility else { return false }
        handleAccessibility.adjust(steps)
        // SwiftUI 가 다시 그려 `updateNSView`로 새 값을 넣기 전에 읽혀도 맞도록, 바로 반영된 값을 미리 적어 둔다.
        let step = TerminalColumnLayout.adjustStep * CGFloat(steps)
        let range = handleAccessibility.range
        self.handleAccessibility?.chat = min(max(handleAccessibility.chat + step, range.lowerBound), range.upperBound)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}
