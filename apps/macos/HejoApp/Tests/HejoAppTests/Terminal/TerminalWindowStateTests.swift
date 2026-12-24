import AppKit
import Testing
@testable import HejoApp

/// 창 상태와 가림 판정. 순수 계산과, 실제 창 목록의 좌표·순서를 읽는 길을 함께 본다.
@Suite struct TerminalWindowStateTests {
    private let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    private func other(_ bounds: CGRect, pid: pid_t = 2, layer: Int = 0, alpha: Double = 1) -> WindowCoverage.Window {
        WindowCoverage.Window(ownerPID: pid, layer: layer, alpha: alpha, bounds: bounds)
    }
    private func covers(_ windows: WindowCoverage.Window...) -> Bool {
        WindowCoverage.covers(windows, frame: frame, layer: 0, ownPID: 1)
    }

    // 규칙: 최소화 → 닫힘 → 가려짐 → 맨 앞 차례로 정하고, 화면에 없으면 가림을 조회하지 않는다.
    @Test func stateOrder() {
        func state(_ visible: Bool, _ mini: Bool, _ covered: Bool) -> TerminalWindowState {
            .of(isVisible: visible, isMiniaturized: mini, isCovered: covered)
        }
        #expect(state(false, false, false) == .closed)
        #expect(state(false, true, false) == .minimized && state(true, true, true) == .minimized)
        #expect(state(true, false, true) == .covered)
        #expect(state(true, false, false) == .front)
        var asked = 0
        func ask() -> Bool { asked += 1; return true }
        _ = TerminalWindowState.of(isVisible: false, isMiniaturized: false, isCovered: ask())
        _ = TerminalWindowState.of(isVisible: false, isMiniaturized: true, isCovered: ask())
        #expect(asked == 0)
    }

    // 규칙: 맨 앞이면 숨기고 나머지는 보인다. 올려도 가려지는 창만 예외로 숨긴다.
    @Test func toggleRule() {
        #expect(TerminalToggle.next(.front) == .hide)
        for state in [TerminalWindowState.closed, .minimized, .covered] { #expect(TerminalToggle.next(state) == .show) }
        #expect(TerminalToggle.next(.covered, raiseFailed: true) == .hide)
        #expect(TerminalToggle.next(.closed, raiseFailed: true) == .show && TerminalToggle.next(.minimized, raiseFailed: true) == .show)
    }

    // 규칙: 가로와 세로가 모두 8pt를 넘게 겹쳐야 가림이다.
    @Test func overlapBoundary() {
        #expect(!covers())
        #expect(covers(other(CGRect(x: 891, y: 300, width: 500, height: 200))))      // 9pt
        #expect(!covers(other(CGRect(x: 892, y: 300, width: 500, height: 200))))     // 8pt
        #expect(!covers(other(CGRect(x: 900, y: 300, width: 500, height: 200))))     // 맞닿음
        #expect(!covers(other(CGRect(x: 300, y: 692, width: 200, height: 300))))     // 세로 8pt
        #expect(covers(other(CGRect(x: 300, y: 691, width: 200, height: 300))))
    }

    // 규칙: 우리 앱 창·높이가 다른 창·투명한 창은 세지 않는다. 하나라도 가리면 가림이다.
    @Test func ignoredWindows() {
        #expect(!covers(other(frame, pid: 1), other(frame, layer: 3), other(frame, layer: -1), other(frame, alpha: 0)))
        #expect(covers(other(frame, pid: 1), other(frame)))
    }

    // 규칙: 창 목록의 y는 위에서 아래로 센다. 필요한 값이 없는 줄은 버린다.
    @Test func listedCoordinatesFlipVertically() {
        #expect(WindowCoverage.appKitRect(CGRect(x: 30, y: 70, width: 310, height: 200), primaryHeight: 1080)
                == CGRect(x: 30, y: 810, width: 310, height: 200))
        #expect(WindowCoverage.window(from: [:], primaryHeight: 1080) == nil)
    }
}

/// 실제 패널로 창 목록을 읽는다. 다른 앱이 쓰지 않는 높이에 두어 화면의 다른 창에 흔들리지 않는다.
@Suite(.serialized, .oneWindow) @MainActor struct WindowCoverageRealWindowTests {
    private static let level = NSWindow.Level(rawValue: 7)

    private func panel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = Self.level
        return panel
    }

    /// 조건이 참이 될 때까지 최대 2초 기다린다(창을 올린 직후의 목록은 잠깐 이전 순서다).
    private func becomes(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func listed(_ window: NSWindow) -> CGRect? {
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber)) as? [[String: Any]],
              let entry = list.first else { return nil }
        return WindowCoverage.window(from: entry, primaryHeight: primary.frame.maxY)?.bounds
    }

    // 규칙(AC4): 창 목록에서 찾을 수 없으면 가려졌다고 보지 않는다. 한 번도 띄우지 않은 창은 창 번호가 없다.
    @Test func windowMissingFromTheListIsNotCovered() throws {
        let hidden = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        hidden.isReleasedWhenClosed = false
        try #require(hidden.windowNumber <= 0)
        #expect(!WindowCoverage.isCovered(hidden, ownPID: getpid() + 1))
    }

    // 규칙: 목록 좌표를 바꾼 값이 창 프레임과 같고, 세로로 뒤집힌 자리의 창은 가림으로 보지 않는다.
    @Test func realListMatchesFramesAndOrder() async throws {
        let screen = try #require(NSScreen.screens.first?.frame)
        let size = CGSize(width: 240, height: 120)
        // 화면 위쪽에 치우친 창. 세로축을 잘못 바꾸면 화면 아래쪽 자리로 읽힌다.
        let target = panel(CGRect(origin: CGPoint(x: screen.minX + 60, y: screen.maxY - 260), size: size))
        let upper = panel(target.frame.offsetBy(dx: 40, dy: 20))
        defer { target.orderOut(nil); upper.orderOut(nil) }
        target.orderFrontRegardless()
        upper.orderFrontRegardless()
        #expect(await becomes { listed(target) == target.frame })
        let stranger = getpid() + 1     // 우리 창을 다른 앱 창으로 보게 한다
        #expect(await becomes { WindowCoverage.isCovered(target, ownPID: stranger) })
        #expect(!WindowCoverage.isCovered(target))
        #expect(!WindowCoverage.isCovered(upper, ownPID: stranger))

        let mirrored = CGRect(origin: CGPoint(x: target.frame.minX, y: screen.minY + screen.maxY - target.frame.maxY), size: size)
        try #require(!mirrored.intersects(target.frame))
        upper.setFrame(mirrored, display: true)
        #expect(await becomes { listed(upper) == mirrored })
        #expect(!WindowCoverage.isCovered(target, ownPID: stranger))

        upper.setFrame(target.frame, display: true)
        #expect(await becomes { WindowCoverage.isCovered(target, ownPID: stranger) })
        target.orderFrontRegardless()
        #expect(await becomes { !WindowCoverage.isCovered(target, ownPID: stranger) })
    }
}
