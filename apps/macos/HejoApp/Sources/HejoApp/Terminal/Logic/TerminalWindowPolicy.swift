// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit

/// 터미널 창의 높이 판단.
enum TerminalWindowLevel: Equatable {
    /// 보통: 다른 앱 창 위(`.floating`).
    case floating
    /// 창이 메뉴 막대 영역에 닿을 때: 메뉴 막대 위.
    case aboveMenuBar

    var nsLevel: NSWindow.Level {
        switch self {
        case .floating: return .floating
        case .aboveMenuBar: return NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        }
    }
}

/// 화면 하나의 전체 영역과 메뉴 막대·Dock을 뺀 영역(`NSScreen.frame`, `NSScreen.visibleFrame`).
struct ScreenGeometry: Equatable {
    var frame: CGRect
    var visibleFrame: CGRect
}

/// 터미널 `NSPanel`의 창 설정 계산(AC12). AppKit 객체 없이 시험할 수 있는 순수 함수만 둔다.
enum TerminalWindowPolicy {
    /// 메뉴 막대가 자동으로 숨겨져 `visibleFrame`이 화면 위 끝까지 올라온 경우에 쓰는 가정 높이.
    static let fallbackMenuBarHeight: CGFloat = 24

    /// 다른 앱의 전체화면 위에도 뜨고(`fullScreenAuxiliary`), 모든 Spaces에 나타난다(`canJoinAllSpaces`).
    /// `moveToActiveSpace`·`fullScreenPrimary`·`fullScreenNone`은 이 둘과 함께 쓸 수 없어 넣지 않는다.
    static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

    /// 테두리 없는 패널. 활성화(포커스)를 빼앗지 않는다.
    static let styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .resizable]

    /// 화면 위쪽의 메뉴 막대 영역(AppKit 좌표: 위가 큰 y). `visibleFrame`이 위 끝까지 올라온 경우(자동 숨김·전체화면 Space)는
    /// `fallbackMenuBarHeight` 높이로 본다.
    static func menuBarRegion(screen: ScreenGeometry) -> CGRect {
        let measured = screen.frame.maxY - screen.visibleFrame.maxY
        let height = measured >= 1 ? measured : fallbackMenuBarHeight
        return CGRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height)
    }

    /// 창 프레임이 있는 화면(가장 많이 겹치는 화면, 겹치는 화면이 없으면 `nil`).
    static func screen(for frame: CGRect, in screens: [ScreenGeometry]) -> ScreenGeometry? {
        var best: (screen: ScreenGeometry, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (screen, area) }
        }
        return best?.screen
    }

    /// 창 높이: 메뉴 막대 영역과 겹치면 메뉴 막대 위, 아니면 `.floating`.
    /// 메뉴 막대 바로 아래에 딱 붙은(겹치지 않는) 창은 `.floating`이다.
    static func level(windowFrame: CGRect, screens: [ScreenGeometry]) -> TerminalWindowLevel {
        guard let screen = screen(for: windowFrame, in: screens) else { return .floating }
        let overlap = menuBarRegion(screen: screen).intersection(windowFrame)
        return !overlap.isNull && overlap.width > 0 && overlap.height > 0 ? .aboveMenuBar : .floating
    }

    /// 처음 보일 프레임: 보이는 영역 가운데, 선호 크기가 영역보다 크면 영역 크기로 줄인다.
    static func defaultFrame(visibleFrame: CGRect, preferred: CGSize) -> CGRect {
        let width = min(preferred.width, visibleFrame.width)
        let height = min(preferred.height, visibleFrame.height)
        // 크기는 그대로 두고 위치만 정수 좌표로 맞춘다(`integral`은 크기를 키울 수 있다).
        return CGRect(
            x: (visibleFrame.midX - width / 2).rounded(), y: (visibleFrame.midY - height / 2).rounded(),
            width: width, height: height)
    }
}
