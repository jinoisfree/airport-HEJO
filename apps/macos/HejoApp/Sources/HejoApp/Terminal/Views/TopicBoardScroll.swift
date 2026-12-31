import AppKit
import SwiftUI

/// 스크롤 안에서 줄의 원래 위치를 읽고, 위쪽 줄의 높이 차이만 클립에 반영한다.
@MainActor
final class TopicBoardScroll {
    weak var marker: NSView?

    var topInList: CGFloat? {
        guard let marker, let scroll = marker.enclosingScrollView, let document = scroll.documentView else { return nil }
        return scroll.documentVisibleRect.minY - marker.convert(.zero, to: document).y
    }

    struct Title: Equatable {
        var y: CGFloat
        var visible: Bool
    }

    let space = UUID()
    private var positions: [String: Title] = [:]
    private var anchor: (rows: [String: CGFloat], expires: ContinuousClock.Instant)?
    private var pending = false

    // 화면 밖의 높이는 아직 목록에 반영되지 않았을 수 있어 누적 높이로 줄을 찾지 않는다.
    var firstTitle: String? {
        guard let top = topInList, top > 1 else { return nil }
        return positions.filter { $0.value.visible && $0.value.y >= top }
            .min { $0.value.y < $1.value.y }?.key
    }

    func remove(_ id: String) { positions[id] = nil }

    func record(_ id: String, title: Title) {
        let previous = positions.updateValue(title, forKey: id)
        if previous?.y != title.y, let anchor, anchor.rows[id] != nil, ContinuousClock.now < anchor.expires {
            scheduleAdjustment()
        }
    }

    // 여러 이벤트가 연달아 오면 같은 위치를 기준으로 삼는다. 위쪽을 접는 순간
    // 첫 제목이 화면 밖으로 밀려 사라질 수 있어 그 아래 보이던 제목도 함께 기억한다.
    func preserve(_ id: String) {
        guard let scroll = marker?.enclosingScrollView, let first = positions[id] else { return }
        let now = ContinuousClock.now
        if let anchor, now < anchor.expires {
            self.anchor?.expires = now + .milliseconds(100)
        } else {
            let origin = scroll.contentView.bounds.minY
            let rows = positions.filter { $0.value.visible && $0.value.y >= first.y }
            anchor = (rows.mapValues { $0.y - origin }, now + .milliseconds(100))
        }
        scheduleAdjustment()
    }

    private func scheduleAdjustment() {
        guard !pending, let scroll = marker?.enclosingScrollView else { return }
        pending = true
        DispatchQueue.main.async { [weak self, weak scroll] in
            guard let self else { return }
            defer { self.pending = false }
            guard let scroll, self.marker?.enclosingScrollView === scroll else { return }
            scroll.layoutSubtreeIfNeeded()
            guard let anchor = self.anchor,
                  let row = anchor.rows.filter({ self.positions[$0.key]?.visible == true })
                    .min(by: { $0.value < $1.value }),
                  let moved = self.positions[row.key]?.y else { return }
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y = moved - row.value
            let target = clip.constrainBoundsRect(bounds).origin
            guard abs(target.y - clip.bounds.minY) > 0.5 else { return }
            clip.scroll(to: target)
            scroll.reflectScrolledClipView(clip)
        }
    }

    struct Marker: NSViewRepresentable {
        let position: TopicBoardScroll

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            position.marker = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { position.marker = view }
    }
}
