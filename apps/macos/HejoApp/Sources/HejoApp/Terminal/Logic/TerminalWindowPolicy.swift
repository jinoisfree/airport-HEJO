// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit

/// 터미널 창의 높이 판단.
enum TerminalWindowLevel: Equatable {
    /// 보통(전체, 고정하지 않은 라이트): 다른 앱의 일반 창과 같은 높이라 순서대로 가려진다.
    case normal
    /// 고정한 라이트: 다른 앱 창 위(`.floating`).
    case floating
    /// 고정한 라이트가 메뉴 막대 영역에 닿을 때: 메뉴 막대 위.
    case aboveMenuBar

    var nsLevel: NSWindow.Level {
        switch self {
        case .normal: return .normal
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

    /// 평소에는 다른 앱의 전체 화면 위와 모든 데스크톱에서 펫과 함께 열 수 있다.
    static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    /// 터미널이 자기 Space를 쓰는 동안만 보조 창 역할과 모든 공간 참여를 함께 내려놓는다.
    static let fullScreenBehavior: NSWindow.CollectionBehavior = [.fullScreenPrimary, .ignoresCycle]

    /// 메뉴 막대가 내려올 자리를 남기되 노치 등으로 AppKit이 이미 비운 부분은 다시 더하지 않는다.
    static func fullScreenTopInset(frame: CGRect, screen: CGRect, safeTop: CGFloat, menuHeight: CGFloat) -> CGFloat {
        let reserved = max(0, screen.maxY - frame.maxY)
        let menu = menuHeight > 0 ? menuHeight : fallbackMenuBarHeight
        return max(0, max(safeTop, menu) - reserved)
    }

    /// 애플 기본 방식으로 크기를 바꿀 수 있는 패널(10단계 추가 3). 제목 막대는 투명·제목 숨김·신호등 숨김(컨트롤러가 정한다)이라 모양은 그대로이고,
    /// `.fullSizeContentView`라 내용이 제목 막대 자리까지 채운다. 활성화(포커스)를 빼앗지 않는다. `.miniaturizable`이 있어야 Dock으로 최소화된다.
    static let styleMask: NSWindow.StyleMask = [.titled, .fullSizeContentView, .resizable, .miniaturizable, .nonactivatingPanel]

    /// 최소 창 높이(pt).
    static let minimumContentHeight: CGFloat = 680

    /// 창 내용의 최소 크기: 너비 = 왼쪽 GATES·무빙워크·여백 + 가운데 최소 + 연결선 + 채팅 최소(448),
    /// 높이 = 680. 컨트롤러는 이 값을 `minSize`(`contentMinSize`)로 쓴다. `.fullSizeContentView`라 창 프레임 크기와 같다.
    static func minimumContentSize() -> NSSize {
        NSSize(width: TerminalColumnLayout.minimumWindowWidth, height: minimumContentHeight)
    }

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

    /// 고정한 라이트만 높인다: 메뉴 막대 영역과 겹치면 메뉴 막대 위, 아니면 `.floating`. 나머지는 어디에 있든 `.normal`이다.
    /// 메뉴 막대 바로 아래에 딱 붙은(겹치지 않는) 창은 `.floating`이다.
    static func level(windowFrame: CGRect, screens: [ScreenGeometry], mode: TerminalMode, pinned: Bool) -> TerminalWindowLevel {
        guard mode == .light, pinned else { return .normal }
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
