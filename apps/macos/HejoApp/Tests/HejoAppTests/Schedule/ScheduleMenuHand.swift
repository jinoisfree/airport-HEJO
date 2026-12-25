// 화면 시험에서 실제 메뉴를 열어 읽고 고르는 손. 상세, 견본, 다섯 칸 창의 시험이 함께 쓴다.
import AppKit
import Testing

@testable import HejoApp

@MainActor
final class ScheduleMenuHand {
    private(set) var titles: [String] = []
    private(set) var enabled: [String: Bool] = [:]
    private var picked: Bool
    private let path: [String]
    private var root: NSMenu?

    private init(_ path: [String]) {
        self.path = path
        picked = path.isEmpty
    }

    /// `node`를 눌러 뜬 메뉴에서 `path`의 항목을 차례로 고른다. `path`가 비면 맨 위 항목을 읽고 닫기만 한다.
    @discardableResult
    static func open(_ window: NSWindow, _ node: AXNode, choose path: [String] = []) async throws -> ScheduleMenuHand {
        steadyRunLoop
        let hand = ScheduleMenuHand(path)
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            // 메뉴 추적은 메인 스레드에서만 알린다.
            nonisolated(unsafe) let object = note.object
            MainActor.assumeIsolated { if let menu = object as? NSMenu { hand.begin(menu) } }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        await SkillClick.click(window, node)
        try #require(await waitUntil(timeout: .seconds(5)) { !hand.titles.isEmpty }, "메뉴가 떠야 한다")
        try #require(hand.picked, "\(path)가 메뉴에 있어야 한다: \(hand.titles)")
        try? await Task.sleep(for: .milliseconds(80))
        return hand
    }

    /// 메뉴를 한 번 열면 AppKit이 사건을 받을 때마다 메인 실행 루프를 멈춘다. 시험에는 `NSApp.run`이 없어 그대로 두면 남은 시험을 건너뛰고
    /// 통과한 것처럼(0) 끝난다. 멈추면 다시 도는 루프를 안쪽에 하나 둔다. 시험이 모두 끝나면 실행기가 프로세스를 끝낸다.
    private static let steadyRunLoop: Void = RunLoop.main.perform {
        while true { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: .distantFuture) } }
    }

    /// 추적이 시작되기 전에 닫으면 SwiftUI가 메뉴를 열린 것으로 알아 다시 열리지 않는다. 추적 중에 고른다.
    private func begin(_ menu: NSMenu) {
        guard root == nil else { return }
        root = menu
        RunLoop.main.perform(inModes: [.eventTracking]) { MainActor.assumeIsolated { self.pick() } }
    }

    private func pick() {
        guard let root else { return }
        var menu = root
        menu.update()
        let items = menu.items.filter { !$0.isSeparatorItem }
        titles = items.map(\.title)
        enabled = Dictionary(items.map { ($0.title, $0.isEnabled) }) { first, _ in first }
        for (depth, title) in path.enumerated() {
            guard let index = menu.items.firstIndex(where: { $0.title == title }) else { break }
            if depth == path.count - 1 {
                menu.performActionForItem(at: index)
                picked = true
            } else if let next = menu.items[index].submenu {
                menu = next
                menu.update()
            }
        }
        root.cancelTrackingWithoutAnimation()
    }
}
