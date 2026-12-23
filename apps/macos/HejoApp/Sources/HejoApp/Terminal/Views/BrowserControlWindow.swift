import AppKit
import SwiftUI

extension View {
    func browserControlWindow<Content: View>(
        isPresented: Binding<Bool>, title: String, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        background {
            if isPresented.wrappedValue {
                BrowserControlAnchor(isPresented: isPresented, title: title, content: content())
                    .frame(width: 0, height: 0)
            }
        }
        .onDisappear {
            if isPresented.wrappedValue { isPresented.wrappedValue = false }
        }
    }
}

private struct BrowserControlAnchor<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let title: String
    let content: Content

    func makeCoordinator() -> BrowserControlWindow { BrowserControlWindow() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard isPresented else { return }
        // 새 창에서 초점과 닫기 동작은 독립적으로 관리하고 터미널의 색 설정만 이어받는다.
        let root = content
            .environment(\.palette, context.environment.palette)
            .environment(\.colorScheme, context.environment.colorScheme)
        let controller = context.coordinator
        let opening = controller.window == nil
        controller.update(title: title, isPresented: $isPresented, content: root)
        if opening, let window = controller.window {
            // 뒤로 숨으면 다시 꺼낼 단추가 없는 잠깐 쓰는 창이라, 메인 창이 보통 높이여도 늘 떠 있게 연다.
            window.level = .floating
            window.center()
            // HEJO가 활성 앱이 아니어도 맨 앞에 오게 먼저 올린다. 보통 창이라 키 입력은 HEJO가 활성일 때 받는다.
            window.orderFrontRegardless()
            window.makeKey()
            // 메뉴 막대에 닿은 고정 라이트처럼 메인 창이 더 높으면 뒤에 깔리지 않게 맞춘다. 지금은 `view`가 아직 창에 붙기 전이라 다음 차례에 본다.
            Task { @MainActor [weak view, weak window] in
                if let window, let parent = view?.window, parent.level > window.level { window.level = parent.level }
            }
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: BrowserControlWindow) {
        coordinator.dismiss()
    }
}

@MainActor
final class BrowserControlWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var presentation: Binding<Bool>?

    func update<Content: View>(title: String, isPresented: Binding<Bool>, content: Content) {
        presentation = isPresented
        if let window {
            window.title = title
            if let hosting = window.contentView as? NSHostingView<Content> {
                hosting.rootView = content
            } else {
                window.contentView = makeHost(content)
            }
            return
        }

        let screenSize = NSSize(width: 850, height: 480)
        let controlsHeight: CGFloat = 110
        let size = NSSize(width: screenSize.width, height: screenSize.height + controlsHeight)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.title = title
        window.delegate = self
        window.contentView = makeHost(content)
        window.contentMinSize = NSSize(width: 560, height: 420)
        self.window = window
    }

    private func makeHost<Content: View>(_ content: Content) -> NSHostingView<Content> {
        let hosting = NSHostingView(rootView: content)
        // 화면 갱신마다 SwiftUI의 이상적인 크기가 달라져도 사용자가 정한 창 크기를 유지한다.
        hosting.sizingOptions = []
        return hosting
    }

    func dismiss() {
        window?.delegate = nil
        window?.close()
        window?.contentView = nil
        window = nil
        presentation = nil
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        presentation?.wrappedValue = false
        presentation = nil
    }
}
