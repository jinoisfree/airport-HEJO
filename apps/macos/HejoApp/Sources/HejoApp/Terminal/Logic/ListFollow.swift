// 대화 목록의 실제 스크롤 뷰를 보고, 사용자가 맨 아래를 떠났는지 알며 맨 아래로 내린다.
//
// SwiftUI가 알려 주는 위치는 다음 배치 때에야 온다. 앱이 바쁘면 사용자가 올린 뒤 그 소식이 오기 전에 예약해 둔 내리기가 먼저 돌아
// 목록을 맨 아래로 끌어내린다. 스크롤 뷰는 움직인 그 자리에서 알리므로, 떠났는지는 여기서만 정하고 내리기는 움직이기 직전에 본다.
import AppKit
import SwiftUI

@MainActor final class ListFollow: NSObject {
    /// 목록의 하단 여백. 맨 아래는 여백을 뺀 문서 끝이다.
    static let bottomPadding: CGFloat = 12

    /// 목록 안에 둔 보이지 않는 뷰(`ListFollowAnchor`). 이것을 담은 스크롤 뷰가 그 목록이다.
    weak var anchor: NSView?
    /// 맨 아래를 떠나 있다. 켜진 동안에는 내리지 않는다. 위로 올리면 켜지고 맨 아래로 돌아오면 꺼지며, 목록이 고정을 바꿀 때도 함께 바꾼다.
    /// 내용이 줄거나 창이 커져 움직이지 않고 맨 아래에 닿았으면 떠난 것이 아니다.
    var isAway: Bool {
        get { left && distance > MessageScrollPolicy.bottomTolerance }
        set { left = newValue }
    }
    private var left = true
    /// 마지막으로 본 보이는 영역의 위쪽.
    private var top: CGFloat = 0
    private var placement: CGSize?
    private var placedHeight: CGFloat = 0
    private var adjusting = false
    var onManualScroll: (() -> Void)? {
        didSet { placement = nil }
    }

    var atBottom: Bool { distance <= MessageScrollPolicy.alreadyAtBottomEpsilon }

    @objc private func beganScrolling(_ note: Notification) { onManualScroll?() }

    /// scrollTo는 요청한 뒤 다음 배치에서 움직일 수도 있다. 행이 실제로 놓인 뒤부터 직접 이동과 구별한다.
    func placed() {
        guard let clip = anchor?.enclosingScrollView?.contentView else { return }
        placement = clip.bounds.size
        placedHeight = clip.documentView?.frame.height ?? 0
    }

    func locating() { placement = nil }

    /// 행 안의 지점과 화면 위 끝의 차이만 옮긴다. 화면 쪽 기준점도 같이 옮기는 scrollTo(anchor:)와 다르다.
    func keepReading(offset: CGFloat) {
        // 글 뒤가 화면보다 짧으면 위 끝까지 올릴 수 없다. 문서 밖으로 나가거나 최신 고정이 켜지지 않게 한다.
        let room = distance - MessageScrollPolicy.bottomTolerance - 1
        adjust(by: min(offset, room))
        placed()
    }

    private func adjust(by delta: CGFloat) {
        guard abs(delta) > 0.5, let scroll = anchor?.enclosingScrollView else { return }
        let clip = scroll.contentView
        adjusting = true
        defer { adjusting = false }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
        scroll.reflectScrolledClipView(clip)
    }

    /// 첫 정착 중에는 목록의 높이 추정도 좌표를 바꾼다. 실제로 끝에 닿은 배치에서
    /// 문서와 화면의 크기가 그대로인데 위로 이동했을 때만 사용자가 떠난 것으로 본다.
    private var openingBottom: (bounds: CGRect, height: CGFloat)?

    func observeOpeningBottom() {
        guard let clip = anchor?.enclosingScrollView?.contentView, let document = clip.documentView,
              distance <= MessageScrollPolicy.bottomTolerance else { return }
        openingBottom = (clip.bounds, document.frame.height)
    }

    var leftOpeningBottom: Bool {
        guard let bottom = openingBottom, let clip = anchor?.enclosingScrollView?.contentView,
              clip.bounds.size == bottom.bounds.size, clip.documentView?.frame.height == bottom.height else { return false }
        return clip.bounds.minY < bottom.bounds.minY && distance > MessageScrollPolicy.bottomTolerance
    }

    /// 처음 여는 정착이 끝난 뒤 부른다. 정착하는 동안에는 목록이 높이를 어림하며 스스로 위아래로 움직인다.
    func start() {
        openingBottom = nil
        guard let clip = anchor?.enclosingScrollView?.contentView else { return }
        top = clip.bounds.minY
        if let scroll = anchor?.enclosingScrollView {
            NotificationCenter.default.addObserver(self, selector: #selector(beganScrolling),
                name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: clip)
    }

    /// 앱이 목록을 위로 옮기기 직전에 부른다. 견줄 자리를 지워 그 이동을 사용자가 올린 것으로 보지 않는다.
    func ignoreNextMove() { top = 0 }

    /// 떠나지 않았고 아직 맨 아래가 아니면 바로 내린다.
    func scrollToBottom() {
        guard !isAway, let scroll = anchor?.enclosingScrollView else { return }
        // 방금 늘어난 높이까지 재고 내린다.
        scroll.layoutSubtreeIfNeeded()
        let distance = self.distance
        guard !isAway, distance > MessageScrollPolicy.alreadyAtBottomEpsilon else { return }
        adjust(by: distance)
    }

    /// 휠과 스크롤 막대, 쪽 넘기기가 모두 이 알림을 낸다. 화면을 배치하는 도중에도 오므로 SwiftUI 상태는 바꾸지 않는다.
    /// 내용이 줄어 위로 당겨진 때는 문서 끝에 붙어 있으므로 떠난 것이 아니다.
    @objc private func moved(_ note: Notification) {
        guard let clip = note.object as? NSClipView else { return }
        let old = top
        top = clip.bounds.minY
        if !adjusting, let onManualScroll, old != top {
            let event = NSApp.currentEvent?.type
            if event == .scrollWheel || event == .keyDown ||
                (placement == clip.bounds.size && placedHeight == clip.documentView?.frame.height) {
                onManualScroll()
            }
        }
        if distance <= MessageScrollPolicy.bottomTolerance {
            left = false
        } else if top < old {
            left = true
        }
    }

    /// 맨 아래까지 남은 거리. 문서 끝이나 그 너머로 튕기는 동안에는 음수다.
    private var distance: CGFloat {
        guard let clip = anchor?.enclosingScrollView?.contentView, let document = clip.documentView else { return .infinity }
        return document.frame.height - Self.bottomPadding - clip.bounds.maxY
    }
}

/// `ListFollow`가 목록의 스크롤 뷰를 찾게 목록 안에 두는 보이지 않는 뷰.
struct ListFollowAnchor: NSViewRepresentable {
    let follow: ListFollow

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityElement(false)
        follow.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
