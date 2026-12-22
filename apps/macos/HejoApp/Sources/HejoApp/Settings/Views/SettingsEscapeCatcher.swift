import AppKit
import SwiftUI

/// 응답 사슬의 맨 끝(창)에서 남은 ESC를 설정 화면에 넘기는 창. 터미널 패널이 따른다.
@MainActor
protocol SettingsEscapeHost: NSWindow {
    /// 지금 창에 보이는 설정 화면. 설정이 화면에서 사라지면 `nil`이 된다.
    var settingsEscape: SettingsEscapeView? { get set }
}

/// 설정 화면의 바탕에 놓여 창이 넘긴 ESC를 처리한다(`SettingsEscape.decide`). 단축키를 걸지 않으므로 입력칸보다 먼저 받지 않는다.
final class SettingsEscapeView: NSView {
    var blocked = false
    var searching = false
    var query = ""
    var clearSearch: () -> Void = {}
    /// 왼쪽 메뉴의 채팅 버튼과 같은 동작.
    var close: () -> Void = {}

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let host = window as? SettingsEscapeHost, host.settingsEscape === self { host.settingsEscape = nil }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? SettingsEscapeHost)?.settingsEscape = self
    }

    /// 창까지 내려온 ESC. `false`면 창의 원래 동작으로 보낸다. `composing`은 키를 누른 순간 입력칸이 글자를 조합 중이었는가.
    func handle(_ event: NSEvent?, composing: Bool) -> Bool {
        let popover = window.flatMap(Self.popover)
        var context = SettingsEscape.Context(
            blocked: blocked, inputHandled: composing || event?.isARepeat == true,
            presented: popover != nil || window?.attachedSheet != nil, searching: searching, query: query)
        // 화면 안에 겹쳐 뜬 것(정리 시간 미리 보기)은 자기 취소 버튼으로 닫힌다. 입력칸에 커서가 있으면 창이 아직 그 버튼을 부르지 않았다.
        if let event, !context.blocked, !context.inputHandled, !context.presented {
            context.presented = window?.performKeyEquivalent(with: event) == true
        }
        switch SettingsEscape.decide(context) {
        case .passOn: return false
        case .keep: break
        case .dismissPresented: popover?.performClose(nil)
        case .clearSearch: clearSearch()
        case .closeSettings: close()
        }
        return true
    }

    /// 이 창에 뜬 팝오버(팝오버 위의 팝오버가 있으면 맨 위).
    private static func popover(in window: NSWindow) -> NSPopover? {
        for child in (window.childWindows ?? []).reversed() where child.isVisible {
            if let inner = popover(in: child) { return inner }
            var responder: NSResponder? = child.contentView
            while let current = responder, current !== child {
                if let popover = current as? NSPopover { return popover.isShown ? popover : nil }
                responder = current.nextResponder
            }
        }
        return nil
    }
}

struct SettingsEscapeCatcher: NSViewRepresentable {
    let blocked: Bool
    let searching: Bool
    let query: String
    let clearSearch: () -> Void
    let close: () -> Void

    func makeNSView(context: Context) -> SettingsEscapeView { SettingsEscapeView() }

    func updateNSView(_ view: SettingsEscapeView, context: Context) {
        view.blocked = blocked
        view.searching = searching
        view.query = query
        view.clearSearch = clearSearch
        view.close = close
    }
}
