import AppKit

/// 가려짐을 시험이 정하는 창. 화면이 없는 실행 환경은 모든 창을 가려진 것으로 알려 준다.
final class CoverableWindow: NSWindow {
    var isCovered = false {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var occlusionState: NSWindow.OcclusionState { isCovered ? [] : .visible }
}
