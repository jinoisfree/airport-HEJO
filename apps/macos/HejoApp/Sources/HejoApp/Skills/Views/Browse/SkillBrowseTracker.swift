// 둘러보기 목록이 줄 수만큼 훑는 셈을 한 번만 하게 하고, 스크롤을 보고 모델에 알릴 때를 정한다.
// 화면 값이 아니라 기억이라 바뀌어도 화면을 다시 그리지 않는다.
import AppKit
import SwiftUI

@MainActor
final class SkillBrowseTracker {
    /// 끝에서 이만큼 앞의 줄이 보이면 다음 쪽을 읽는다.
    static let ahead = 30

    /// 목록을 새로 보거나 다시 물어야 하는지 가르는 값.
    struct Moment: Equatable {
        var version = 0
        var section = SkillSection.all
        var query = ""
        var wording = SkillSearchWording.none
        var searching = false
        var tail = SkillListTail.none
    }

    struct Reaction: Equatable {
        var scrollsToTop = false
        var loadsMore = false
    }

    /// 빈 묶음을 뺀 묶음과 그 줄 전부.
    private(set) var groups: [SkillGroup] = []
    private(set) var items: [SkillItem] = []
    private var source: [SkillGroup] = []
    private var positions: [String: Int] = [:]
    private var moment = Moment()

    private var visible: Set<String> = []
    private var asked = false
    private var told = false
    /// 지난 `changed` 뒤로 줄이 이어 붙은 것이 아니라 바뀌었다.
    private var replaced = false
    /// 새 결과를 기다린다. 오면 맨 위로 옮긴다.
    private var awaitsResult = false
    private var movedWhileAwaiting = false

    /// 그리기 전에 부른다. 줄이 그대로면 배열이 같은 것인지만 보고 끝난다.
    func update(_ state: SkillBrowseState) -> Moment {
        if state.groups != source {
            source = state.groups
            let next = source.flatMap(\.items)
            if next.count < items.count || !zip(items, next).allSatisfy({ $0.id == $1.id }) { replaced = true }
            groups = source.filter { !$0.items.isEmpty }
            items = next
            positions = Dictionary(next.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            moment.version += 1
        }
        moment.section = state.section
        moment.query = state.query
        moment.wording = state.wording
        moment.searching = state.searching
        moment.tail = state.tail
        return moment
    }

    // MARK: 줄 옮기기

    /// 화살표 키로 옮길 다음 줄. 고른 줄이 없으면 첫 줄(위로 가면 마지막 줄)이다.
    func neighbor(of selectedID: String?, step: Int) -> String? {
        guard !items.isEmpty else { return nil }
        guard let index = selectedID.flatMap({ positions[$0] }) else { return (step < 0 ? items.last : items.first)?.id }
        return items[min(max(index + step, 0), items.count - 1)].id
    }

    /// Return 키로 설치할 줄. 고른 줄에 설치 버튼이 있을 때만이다.
    func installTarget(_ selectedID: String?) -> String? {
        guard let index = selectedID.flatMap({ positions[$0] }), items[index].mark == .none else { return nil }
        return items[index].id
    }

    // MARK: 알릴 때

    /// 줄이 보였다. 다음 쪽을 읽을 때면 참.
    func appeared(_ id: String) -> Bool {
        visible.insert(id)
        return nearsEnd(id) && takeAsk()
    }

    func disappeared(_ id: String) { visible.remove(id) }

    /// 사용자가 목록을 스크롤했다. 모델에 알릴 때면 참. 한 결과에 한 번만이고, 찾는 중에 보이는 것은 앞의 결과라 알리지 않는다.
    func userScrolled() -> Bool {
        movedWhileAwaiting = true
        guard !told, !moment.searching else { return false }
        told = true
        return true
    }

    /// 다음에 바뀌는 줄은 새 결과다(`더 알맞은 결과 보기`).
    func expectResult() {
        awaitsResult = true
        movedWhileAwaiting = false
    }

    func changed(from old: Moment, to new: Moment) -> Reaction {
        var reaction = Reaction()
        let newSearch = old.query != new.query || old.section != new.section
        if newSearch { expectResult() }
        if newSearch || replaced || old.wording != new.wording || old.searching != new.searching { told = false }

        let arrived = old.version != new.version
        if awaitsResult, arrived || (old.searching && !new.searching) {
            // 기다리는 동안 스크롤했어도 다른 줄이 왔으면 맨 위부터 본다. 뒤에 이어 붙기만 했으면 보던 곳에 둔다.
            reaction.scrollsToTop = !items.isEmpty && (replaced || !movedWhileAwaiting)
            awaitsResult = false
        }
        replaced = false

        if arrived || old.searching != new.searching || (old.tail != new.tail && new.tail == .none) {
            asked = false
            visible = visible.filter { positions[$0] != nil }
        }
        // 이미 보이는 줄은 다시 나타나지 않으므로 여기서도 본다(쪽이 짧거나 겹쳐 줄이 거의 늘지 않았을 때).
        reaction.loadsMore = !asked && visible.contains(where: nearsEnd) && takeAsk()
        return reaction
    }

    private func nearsEnd(_ id: String) -> Bool { positions[id].map { $0 >= items.count - Self.ahead } ?? false }

    private func takeAsk() -> Bool {
        guard !asked, !moment.searching, moment.tail == .none || moment.tail == .loading else { return false }
        asked = true
        return true
    }
}

/// 사용자가 손으로 스크롤한 것만 알린다. 프로그램이 옮긴 것(`scrollTo`)에는 AppKit이 이 알림을 보내지 않는다.
struct SkillUserScrollProbe: NSViewRepresentable {
    let onScroll: @MainActor () -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) { view.onScroll = onScroll }

    final class ProbeView: NSView {
        var onScroll: @MainActor () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolled), name: NSScrollView.didLiveScrollNotification, object: scroll)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @objc private func scrolled() { onScroll() }
    }
}

private struct SkillSelectedRowKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// 고른 줄. 목록에 인자로 넘기면 고를 때마다 만 줄을 다시 견주므로, 보이는 줄만 직접 읽게 한다.
    var skillSelectedRow: String? {
        get { self[SkillSelectedRowKey.self] }
        set { self[SkillSelectedRowKey.self] = newValue }
    }
}
