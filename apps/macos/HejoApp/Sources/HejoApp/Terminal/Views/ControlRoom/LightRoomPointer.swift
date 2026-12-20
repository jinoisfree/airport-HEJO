import AppKit
import SwiftUI

/// 그림의 왼쪽 누름만 받아 클릭과 창 이동을 구별한다. 키보드·접근성·보조 메뉴는 관제실 버튼이 맡는다.
struct LightRoomPointer: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }
    func updateNSView(_ view: PointerView, context: Context) {
        view.click = context.environment.isEnabled ? onClick : nil
    }

    final class PointerView: NSView {
        var click: (() -> Void)?
        private var down: NSEvent?
        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard click != nil, let event = NSApp.currentEvent,
                  event.type == .leftMouseDown, !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) { down = event }

        override func mouseDragged(with event: NSEvent) {
            guard let down, isDrag(from: down, to: event) else { return }
            self.down = nil
            window?.performDrag(with: down)
        }

        override func mouseUp(with event: NSEvent) {
            guard let down else { return }
            self.down = nil
            guard !isDrag(from: down, to: event), bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            click?()
        }

        private func isDrag(from start: NSEvent, to current: NSEvent) -> Bool {
            let a = start.locationInWindow, b = current.locationInWindow
            return hypot(b.x - a.x, b.y - a.y) > 4  // PetView의 누름·끌기 경계와 같다.
        }
    }
}
