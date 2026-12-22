import AppKit
import SwiftUI

// 창들의 부품: 어두운 막, 키보드로도 누르는 단추, 글 상자, 줄바꿈 배치.
// Tab은 시스템의 '키보드 탐색' 설정이나 SwiftUI의 순서에 기대지 않고 `ArtifactDialogStop`을 번호 순서로 돈다.

/// 창 안에서 Tab이 멈추는 곳.
@MainActor
protocol ArtifactDialogStop: NSView {
    /// 창 밖에 쓰인 것은 `nil`.
    var dialogOrder: Int? { get }
    var isDialogStopEnabled: Bool { get }
}

/// 창 뒤의 어두운 막. 뒤쪽 누르기·스크롤을 막고, 창이 떠 있는 동안 Tab과 Esc를 받는다.
struct ArtifactDialogBackdrop: NSViewRepresentable {
    let onClick: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> ArtifactDialogBackdropView { ArtifactDialogBackdropView() }
    func updateNSView(_ view: ArtifactDialogBackdropView, context: Context) {
        view.onClick = onClick
        view.onEscape = onEscape
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ArtifactDialogBackdropView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class ArtifactDialogBackdropView: NSView {
    var onClick: () -> Void = {}
    var onEscape: () -> Void = {}
    private var monitor: Any?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(Color(hex: 0x060A12, opacity: 0.62)).cgColor
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, number = event.windowNumber, flags = event.modifierFlags, again = event.isARepeat
            let taken = MainActor.assumeIsolated { self?.take(code, flags, window: number, repeated: again) ?? false }
            return taken ? nil : event
        }
    }

    private func take(_ code: UInt16, _ flags: NSEvent.ModifierFlags, window number: Int, repeated: Bool) -> Bool {
        guard let window, window.windowNumber == number, flags.isDisjoint(with: [.command, .control, .option]),
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        switch code {
        case 53:
            if !repeated { onEscape() }
            return true
        case 48:
            move(in: window, back: flags.contains(.shift))
            return true
        default: return false
        }
    }

    private func move(in window: NSWindow, back: Bool) {
        func stops(_ view: NSView) -> [any ArtifactDialogStop] {
            let own = (view as? any ArtifactDialogStop).map { [$0] } ?? []
            return own + view.subviews.flatMap(stops)
        }
        let all = (window.contentView.map(stops) ?? [])
            .filter { $0.dialogOrder != nil && $0.isDialogStopEnabled && !$0.isHiddenOrHasHiddenAncestor }
            .sorted { $0.dialogOrder! < $1.dialogOrder! }
        guard !all.isEmpty else { return }
        let now = all.firstIndex { $0 === window.firstResponder }
        let next = now.map { ($0 + (back ? all.count - 1 : 1)) % all.count } ?? (back ? all.count - 1 : 0)
        window.makeFirstResponder(all[next])
    }
}

/// 창 안의 단추. 누르기와 모양은 SwiftUI가, 커서·Space·VoiceOver는 뒤에 깔린 `ArtifactDialogKey`가 맡는다.
struct ArtifactDialogButton<Label: View>: View {
    @Environment(\.palette) private var palette
    let order: Int
    let identifier: String
    let name: String
    var enabled = true
    /// 여럿 중 하나를 고르는 단추면 지금 골랐는지.
    var selected: Bool?
    var focusOnAppear = false
    /// 창 폭을 채우는 목록의 줄.
    var isRow = false
    let action: () -> Void
    @ViewBuilder let label: Label
    @Local private var focused = false

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(.hejo(isRow ? .row : .standard))
            .clipShape(RoundedRectangle(cornerRadius: isRow ? 9 : 0))
            .opacity(enabled ? 1 : 0.4)
            .accessibilityHidden(true)
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 10).stroke(palette.accent, lineWidth: 2).padding(-2).allowsHitTesting(false)
                }
            }
            .background {
                ArtifactDialogKey(
                    order: order, identifier: identifier, name: name, selected: selected,
                    focusOnAppear: focusOnAppear, action: action, onFocus: { focused = $0 })
                    .allowsHitTesting(false)
            }
            // 뒤에 깔린 AppKit 단추도 SwiftUI의 환경을 따라 켜지고 꺼지므로 둘을 함께 감싼다.
            .disabled(!enabled)
    }
}

private struct ArtifactDialogKey: NSViewRepresentable {
    let order: Int
    let identifier: String
    let name: String
    let selected: Bool?
    let focusOnAppear: Bool
    let action: () -> Void
    let onFocus: (Bool) -> Void

    func makeNSView(context: Context) -> ArtifactDialogKeyView {
        let view = ArtifactDialogKeyView()
        view.title = ""
        view.isBordered = false
        view.isTransparent = true
        view.focusRingType = .none
        view.target = view
        view.action = #selector(ArtifactDialogKeyView.choose)
        view.setAccessibilityIdentifier(identifier)
        view.focusOnWindowEntry = focusOnAppear
        return view
    }

    func updateNSView(_ view: ArtifactDialogKeyView, context: Context) {
        view.dialogOrder = order
        // 커서를 받기 전에 다른 곳이 받기로 바뀌었으면 가로채지 않는다.
        if !focusOnAppear { view.focusOnWindowEntry = false }
        view.isEnabled = context.environment.isEnabled
        view.activate = action
        view.onFocus = onFocus
        view.setAccessibilityLabel(name)
        if let selected {
            view.setAccessibilityRole(.radioButton)
            view.setAccessibilityValue(selected ? 1 : 0)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ArtifactDialogKeyView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class ArtifactDialogKeyView: NSButton, ArtifactDialogStop {
    var dialogOrder: Int?
    var activate: () -> Void = {}
    var onFocus: (Bool) -> Void = { _ in }
    var focusOnWindowEntry = false

    var isDialogStopEnabled: Bool { isEnabled }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @objc func choose() { if isEnabled { activate() } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusOnWindowEntry, window != nil else { return }
        // 배치하는 동안 창에서 잠깐 떨어질 수 있어, 커서를 실제로 받은 뒤에만 끝낸다.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusOnWindowEntry, let window = self.window else { return }
            if window.makeFirstResponder(self) { self.focusOnWindowEntry = false }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            scrollToVisible(bounds)
            report(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { report(false) }
        return accepted
    }

    /// 뷰가 사라지는 도중에도 불리므로 화면 상태는 다음 차례에 바꾼다.
    private func report(_ focused: Bool) {
        DispatchQueue.main.async { [weak self] in self?.onFocus(focused) }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.isDisjoint(with: [.command, .control, .option]), [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat { choose() }
        } else {
            super.keyDown(with: event)
        }
    }
}

/// 창 안의 글 상자. 한도를 넘어도 글은 두고 넘은 수를 보인다.
struct ArtifactDialogTextBox: View {
    @Environment(\.palette) private var palette
    let text: String
    let placeholder: String
    let label: String
    let identifier: String
    let limit: Int
    var multiline = false
    var isEditable = true
    var focusRequest = 0
    let onChange: (String) -> Void
    var onSubmit: () -> Void = {}
    @Local private var focused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtifactPickInput(
                text: text, placeholder: placeholder, label: label, identifier: identifier, multiline: multiline, fontSize: 14,
                isEditable: isEditable, focusOnAppear: true, focusRequest: focusRequest, order: 0,
                onChange: onChange, onFocus: { focused = $0 }, onSubmit: onSubmit)
                .frame(height: multiline ? 66 : nil)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? palette.accent : palette.line, lineWidth: 1))
            let over = ArtifactPickText.over(text, limit: limit)
            if over > 0 {
                Text("\(over.formatted())자 넘었어요. \(limit.formatted())자까지 쓸 수 있어요.")
                    .font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                    .accessibilityIdentifier(identifier + ".over")
            }
        }
    }
}

enum ArtifactPickText {
    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 앞뒤 공백을 뗀 글이 한도를 넘은 수.
    static func over(_ text: String, limit: Int) -> Int { max(0, ArtifactLimits.count(trimmed(text)) - limit) }
}

/// 이 폴더만 쓰는 색(시안의 `--solid`와 `.new`).
enum ArtifactPickColor {
    static func solid(_ palette: TerminalPalette) -> Color { Color(hex: palette.isDark ? 0x132034 : 0xFFFDF8) }
    static let action = Color(hex: 0xF2B01E)
}

/// 왼쪽부터 놓고 폭이 차면 다음 줄로 넘긴다.
struct ArtifactPickFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = place(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: placed.map(\.maxX).max() ?? 0, height: placed.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + size.width > width + 0.5 {
                x = 0
                y += row + spacing
                row = 0
            }
            defer { x += size.width + spacing; row = max(row, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// 내용이 `height`보다 길 때만 그 안에서 스크롤한다.
struct ArtifactPickCapped<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ArtifactPickCap(height: height) {
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
        }
    }
}

/// 내용의 높이만큼만, 길어도 `height`까지만 차지한다(`frame(maxHeight:)`는 짧은 내용에도 빈 자리를 남긴다).
private struct ArtifactPickCap: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
