import AppKit
import HejoCore
import SwiftUI

/// 표시와 클릭에 같은 사각형을 쓴다. 원점은 좌상단이고 오른쪽·아래 경계는 포함하지 않는다.
enum SecureScreenLayout {
    static func fitted(_ pixels: CGSize, in container: CGSize) -> CGRect {
        let scale = min(container.width / pixels.width, container.height / pixels.height)
        let width = pixels.width * scale, height = pixels.height * scale
        return CGRect(x: (container.width - width) / 2, y: (container.height - height) / 2,
                      width: width, height: height)
    }

    static func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint? {
        guard rect.width > 0, rect.height > 0,
              point.x >= rect.minX, point.x < rect.maxX,
              point.y >= rect.minY, point.y < rect.maxY else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }
}

struct SecureScreenView: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    @Binding var enlarged: Bool
    let expanded: Bool
    let refresh: () -> Void

    var body: some View {
        let sending = center.sending.contains(item.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("현재 탭 직접 조작", systemImage: "lock.shield").font(.headline)
                Spacer()
                if expanded {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        Text(SecureInputCenter.remainingText(expires: item.expires, now: tick.date))
                            .monospacedDigit()
                    }
                }
                Button(expanded ? "카드로 돌아가기" : "확대") {
                    enlarged = !expanded
                }
                .accessibilityIdentifier("chat.secureInput.screen.zoom")
            }
            Group {
                if sending && !center.controlling.contains(item.id) {
                    ProgressView("보내는 중")
                } else {
                    switch center.screens[item.id] {
                    case .confirm(let origin, let confirmationID):
                        VStack(spacing: 12) {
                            Label("사이트 주소가 바뀌었습니다", systemImage: "lock.fill").font(.headline)
                            SecureScreenOrigin(origin: origin)
                            Text("확인할 때까지 화면과 입력이 잠깁니다. 모르는 주소라면 요청을 취소하세요.")
                            Button("이 주소에서 계속") {
                                Task { await center.approveScreen(item, origin: origin, confirmationID: confirmationID) }
                            }
                            .accessibilityIdentifier("chat.secureInput.screen.approve")
                            .disabled(loading)
                        }
                    case .ready(let frame, _):
                        SecureScreenContent(center: center, item: item, frame: frame,
                                            expanded: expanded, loading: loading)
                            .id(frame.origin)
                    case .loading:
                        ProgressView("인증 화면을 불러오는 중")
                    case .message(let message):
                        Text(message).accessibilityIdentifier("chat.secureInput.screen.status")
                    case nil:
                        Text(center.notice ?? "새 화면을 받아 주세요.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil)
            if expanded { Text(SecureInputCenter.screenPrivacyNote).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("새 화면", systemImage: "arrow.clockwise", action: refresh)
                .disabled(loading)
                .accessibilityIdentifier("chat.secureInput.screen.refresh")
                Spacer()
                Button("요청 취소", role: .destructive) { Task { await center.cancel(item) } }
                    .accessibilityIdentifier("chat.secureInput.screen.cancel")
                Button("완료") { Task { await center.finish(item) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasFrame || loading)
                    .accessibilityIdentifier("chat.secureInput.screen.done")
            }
            .disabled(sending)
        }
        .controlSize(expanded ? .regular : .small)
        .privacySensitive()
    }

    private var loading: Bool {
        center.refreshingScreens.contains(item.id) || center.controlling.contains(item.id)
    }

    private var hasFrame: Bool {
        if case .ready = center.screens[item.id] { return true }
        return false
    }
}

private struct SecureScreenOrigin: View {
    let origin: String

    var body: some View {
        Text(verbatim: origin).font(.body.monospaced().bold())
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("chat.secureInput.screen.origin")
    }
}

private struct SecureScreenContent: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let frame: SecureScreenFrame
    let expanded: Bool
    let loading: Bool

    var body: some View {
        VStack(spacing: 8) {
            SecureScreenOrigin(origin: frame.origin)
            Text("주소를 확인한 뒤 화면을 클릭하고 키보드와 스크롤로 조작하세요.")
            if let image = NSImage(data: frame.png) {
                GeometryReader { proxy in
                    let pixels = CGSize(width: frame.width, height: frame.height)
                    let rect = SecureScreenLayout.fitted(pixels, in: proxy.size)
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: rect.width, height: rect.height)
                        .overlay {
                            SecureScreenReceiver(center: center, item: item, frameID: frame.frameID)
                        }
                        .position(x: rect.midX, y: rect.midY)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .background(.black.opacity(0.08))
                        .accessibilityLabel("사이트 인증 화면")
                        .accessibilityHint("클릭한 뒤 직접 입력할 수 있습니다.")
                        .accessibilityIdentifier("chat.secureInput.screen.image")
                }
                .frame(height: expanded ? nil : 170)
                Text(loading ? "갱신 중" : "자동 갱신").font(.caption)
            } else {
                Text(SecureInputCenter.screenUnavailable)
            }
        }
    }
}

private struct SecureScreenReceiver: NSViewRepresentable {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let frameID: String

    func makeNSView(context: Context) -> SecureScreenEventView { SecureScreenEventView() }

    func updateNSView(_ view: SecureScreenEventView, context: Context) {
        view.send = { [center, item, frameID] input in
            center.directInput(input, item: item, frameID: frameID)
        }
        view.onBlur = { [center, id = item.id] in center.discardPending(id) }
    }

    static func dismantleNSView(_ view: SecureScreenEventView, coordinator: ()) {
        view.resetInput()
        view.send = nil
        view.onBlur = nil
    }
}

/// 현재 화면을 클릭한 동안만 키보드를 받는다. 편집기나 실행 취소 기록 없이 조합 중인 글자만 둔다.
final class SecureScreenEventView: NSView, @MainActor NSTextInputClient {
    var send: ((SecureInputCenter.ScreenInput) -> Bool)?
    var onBlur: (() -> Void)?
    private var marked = ""
    private var selection = NSRange()
    private var anchor = CGPoint.zero
    private var keyboardActive = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let point = SecureScreenLayout.normalized(local, in: bounds),
              window?.makeFirstResponder(self) == true else { return }
        anchor = local
        discardComposition()
        keyboardActive = send?(.click(point)) == true
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Self.scrollPixels(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
        if delta != 0 { _ = send?(.scroll(delta)) }
    }

    static func scrollPixels(_ delta: CGFloat, precise: Bool) -> Int {
        guard delta.isFinite else { return 0 }
        let pixelsPerLine: CGFloat = 40
        return Int(min(800, max(-800, -delta * (precise ? 1 : pixelsPerLine))).rounded())
    }

    override func resignFirstResponder() -> Bool {
        resetInput()
        return super.resignFirstResponder()
    }

    func resetInput() {
        keyboardActive = false
        onBlur?()
        discardComposition()
    }

    private func discardComposition() {
        marked = ""
        selection = NSRange()
        inputContext?.discardMarkedText()
    }

    override func keyDown(with event: NSEvent) {
        guard keyboardActive, event.modifierFlags.intersection([.command, .control]).isEmpty else { return }
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        let key: String
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)): key = "Enter"
        case #selector(deleteBackward(_:)): key = "Backspace"
        case #selector(deleteForward(_:)): key = "Delete"
        case #selector(insertTab(_:)): key = "Tab"
        case #selector(cancelOperation(_:)): key = "Escape"
        case #selector(moveLeft(_:)): key = "ArrowLeft"
        case #selector(moveRight(_:)): key = "ArrowRight"
        case #selector(moveUp(_:)): key = "ArrowUp"
        case #selector(moveDown(_:)): key = "ArrowDown"
        default: return
        }
        _ = send?(.key(key))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        selection = NSRange()
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if SecureInputRequest.isValidValue(text, mode: .text) { _ = send?(.text(text)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        selection = selectedRange
    }

    func unmarkText() {
        if hasMarkedText() { insertText(marked, replacementRange: markedRange()) }
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { selection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let part = Range(range, in: marked) else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: String(marked[part]))
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = NSRect(origin: anchor, size: CGSize(width: 1, height: 16))
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
}
