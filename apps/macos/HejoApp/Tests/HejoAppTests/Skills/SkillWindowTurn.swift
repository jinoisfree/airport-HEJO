// 실제 창에 띄운 스킬 화면을 마우스로 누르는 도우미. 창 시험의 차례는 `.oneWindow`가 지킨다.
import AppKit

@testable import HejoApp

@MainActor
enum SkillClick {
    /// 누름과 뗌을 끊지 않고 보낸다. 둘 사이에 다른 시험이 메인 실행 루프를 오래 붙들면 버튼이 누름을 버린다.
    static func click(_ window: NSWindow, _ node: AXNode) async {
        let frame = node.frame
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            window.sendEvent(event)
        }
        try? await Task.sleep(for: .milliseconds(30))
    }
}
