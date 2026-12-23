// 터미널 창이 "열려 있음"과 사용자가 "보고 있음"을 나누는 기준. 창이 다른 앱처럼 가려지고 최소화되므로 `isVisible`만으로는 알 수 없다.
import AppKit

/// 터미널 창이 사용자에게 어떻게 놓여 있는가. 토글·펫·말풍선·알림이 모두 이 값을 쓴다.
enum TerminalWindowState: Equatable, Sendable {
    /// 화면에 없다.
    case closed
    /// Dock에 최소화돼 있다.
    case minimized
    /// 화면에 있지만 다른 앱의 창이 위에서 겹친다.
    case covered
    /// 화면에 있고 위에 겹친 다른 앱 창이 없다.
    case front

    /// 최소화를 먼저 본다(최소화된 창은 `isVisible`이 거짓이다). 가림은 화면에 있을 때만 조회한다.
    static func of(isVisible: Bool, isMiniaturized: Bool, isCovered: @autoclosure () -> Bool) -> TerminalWindowState {
        if isMiniaturized { return .minimized }
        if !isVisible { return .closed }
        return isCovered() ? .covered : .front
    }
}

/// 다른 앱의 창이 우리 창을 가리는지 본다. `occlusionState`는 창이 전부 가려졌을 때만 바뀌어, 큰 창이 대부분 가려진 경우를 놓친다.
enum WindowCoverage {
    /// 창 목록의 한 줄에서 판정에 쓰는 값.
    struct Window: Equatable {
        var ownerPID: pid_t
        var layer: Int
        var alpha: Double
        var bounds: CGRect
    }

    /// 가로·세로 모두 이보다 넓게 겹쳐야 가린 것으로 본다(나란히 붙인 창의 맞닿은 가장자리는 가림이 아니다).
    static let minimumOverlap: CGFloat = 8

    /// `above`(우리 창보다 위의 창) 가운데 같은 높이에서 `frame`과 겹치는 다른 앱 창이 있는가. 두 좌표는 같은 좌표계여야 한다.
    /// 높이가 다른 창(메뉴 막대·Dock·늘 위에 뜨는 도구)은 창 순서로 가린 것이 아니라 세지 않는다.
    static func covers(_ above: [Window], frame: CGRect, layer: Int, ownPID: pid_t) -> Bool {
        above.contains { window in
            guard window.ownerPID != ownPID, window.layer == layer, window.alpha > 0 else { return false }
            let overlap = window.bounds.intersection(frame)
            return !overlap.isNull && overlap.width > minimumOverlap && overlap.height > minimumOverlap
        }
    }

    /// 창 목록 좌표(주 화면 왼쪽 위가 원점, 아래로 커짐)를 AppKit 좌표(왼쪽 아래가 원점)로 바꾼다. `primaryHeight`는 주 화면의 높이다.
    static func appKitRect(_ listed: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: listed.minX, y: primaryHeight - listed.maxY, width: listed.width, height: listed.height)
    }

    /// 창 목록 한 줄을 AppKit 좌표의 `Window`로 읽는다. 필요한 값이 없으면 `nil`.
    static func window(from entry: [String: Any], primaryHeight: CGFloat) -> Window? {
        guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
              let layer = entry[kCGWindowLayer as String] as? Int,
              let raw = entry[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: raw) else { return nil }
        return Window(ownerPID: pid, layer: layer, alpha: entry[kCGWindowAlpha as String] as? Double ?? 1,
                      bounds: appKitRect(bounds, primaryHeight: primaryHeight))
    }

    /// 지금 화면의 창 순서로 판정한다. 목록을 얻지 못하면 가리지 않은 것으로 본다.
    /// 창을 앞으로 올린 직후에는 목록이 잠깐(실측 최대 26ms) 이전 순서다. 그동안의 처리는 부르는 쪽(창 컨트롤러)이 맡는다.
    /// - Parameter ownPID: 시험이 자기 창 두 개로 실제 조회를 확인할 때만 바꾼다.
    @MainActor static func isCovered(_ window: NSWindow, ownPID: pid_t = getpid()) -> Bool {
        guard window.windowNumber > 0, let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                                    CGWindowID(window.windowNumber)) as? [[String: Any]] else { return false }
        let above = list.compactMap { self.window(from: $0, primaryHeight: primary.frame.maxY) }
        return covers(above, frame: window.frame, layer: window.level.rawValue, ownPID: ownPID)
    }
}
