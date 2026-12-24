// 10단계 추가 2(갈래 E): 펫에 붙어 다니는 터미널 창 시험. 원본 PetPositionTests의 T2(끌기 이동량이 같다)·T3(화면 경계·두 화면)·T4(창 머리 끌기는
// 펫도 같은 만큼 옮긴다)·T6(머리 걸치기 20pt, 펫과 겹치지 않는다) 단정을 새 구조(펫 패널 + 별도 터미널 창)에 맞춰 옮겼다.
// 순수 계산(`PetPlacement`·`PetDockGeometry`)은 값만, 붙어 다니기는 가짜 창(`PetTerminalHost`)과 가짜 펫 자리로 단정한다.
// 창은 펫 발이 있는 화면의 보이는 영역 밖으로 나가지 않는다: 벽에 막힌 방향은 창이 멈추고 펫만 움직이며, 벽에 닿지 않는 동안은 정확히 1:1이다.
// 가짜 창은 실제 NSWindow처럼 `frame`을 설정하면 이동 알림을 바로 보낸다(되먹임 고리가 있으면 쓰기 횟수가 늘어난다).
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

// MARK: 가짜 부품

@MainActor private final class DockHost: PetTerminalHost {
    var isVisible = false
    /// 다른 앱 창이 덮고 있다(창은 그대로 화면에 있다).
    var covered = false
    var windowState: TerminalWindowState { isVisible ? (covered ? .covered : .front) : .closed }
    private var stored = CGRect(x: 0, y: 0, width: 1000, height: 600)
    /// 펫 쪽이 쓴 프레임들(알림이 되돌아와 다시 쓰면 여기에 쌓인다).
    var writes: [CGRect] = []
    var notifications = 0
    var minimumSize = CGSize(width: 400, height: 300)
    var windowLevel = NSWindow.Level.floating
    var isFullScreen = false
    var isWindowCommandResize = false
    var onFrameChanged: ((CGRect) -> Void)?
    var onCloseRequested: (() -> Void)?
    var settings: PetSettings?
    var frame: CGRect {
        get { stored }
        set { stored = newValue; writes.append(newValue); notifications += 1; onFrameChanged?(newValue) }
    }
    /// 사용자가 창을 끌거나 크기를 바꾼다(펫 쪽이 쓴 것이 아니다).
    func userSetFrame(_ frame: CGRect) {
        stored = frame
        notifications += 1
        onFrameChanged?(frame)
        // 실제 창과 같이 창 쪽이 사용자 프레임을 기록한다.
        if isVisible && !isFullScreen && !isWindowCommandResize {
            settings?.setTerminalFrame(stored, for: .full)
        }
    }
    func prepare(docking: PetTerminalDocking) {
        if let target = settings?.terminalFrame(for: .full) {
            frame = target
        } else {
            docking.placeForOpening()
        }
    }
    func show(makeKey: Bool) { isVisible = true }
    func hide() { isVisible = false }
    /// 창에 입힌 나타남 모양과 그때의 창 프레임(나타남이 목표 프레임에서 일어나는지 본다).
    var appearanceFrames: [CGRect] = []
    func applyAppearance(_ appearance: PetWindowAppearance) { appearanceFrames.append(stored) }
}

/// 펫 컨트롤러 없이 `PetTerminalDocking`만 시험하는 틀. 가짜 펫 자리는 컨트롤러의 `placePet`처럼 화면 안으로 제한한다.
@MainActor private final class DockRig {
    let host = DockHost()
    let defaults: UserDefaults
    let suite: String
    let settings: PetSettings
    let docking: PetTerminalDocking
    private(set) var flow: PetTerminalFlow!
    var screens: [PetDisplay]
    var sprite: CGRect
    var placeCalls: [CGPoint] = []
    var persisted = 0
    var reduced = false
    var now: TimeInterval = 100

    static let standard = [PetDisplay(frame: CGRect(x: 0, y: 0, width: 1800, height: 1200), visible: CGRect(x: 0, y: 30, width: 1800, height: 1140))]

    init(pet origin: CGPoint, size: CGSize = CGSize(width: 800, height: 500), screens: [PetDisplay] = DockRig.standard, reduced: Bool = false) {
        let suite = TestDefaults.name("dock")
        self.suite = suite
        defaults = UserDefaults(suiteName: suite)!
        settings = PetSettings(defaults: defaults)
        self.screens = screens
        self.reduced = reduced
        sprite = CGRect(origin: origin, size: CGSize(width: 192, height: 208))
        host.frame = CGRect(origin: .zero, size: size)
        host.settings = settings
        host.writes = []; host.notifications = 0
        docking = PetTerminalDocking(host: host, settings: settings)
        flow = PetTerminalFlow(host: host, clock: { [unowned self] in self.now }, reducedMotion: { [unowned self] in self.reduced })
        docking.displays = { [unowned self] in self.screens }
        docking.petSprite = { [unowned self] in self.sprite }
        docking.scale = { 1 }
        docking.placePet = { [unowned self] origin in
            self.placeCalls.append(origin)
            let foot = PetLayout.visibleSprite(in: CGRect(origin: origin, size: self.sprite.size))
            let screen = PetDisplay.nearest(to: CGPoint(x: foot.midX, y: foot.minY), in: self.screens)
            self.sprite = PetLayout.constrainedSprite(CGRect(origin: origin, size: self.sprite.size), screen: screen.visible, screenFrame: screen.frame)
            return self.sprite
        }
        docking.persistPetPosition = { [unowned self] in self.persisted += 1 }
        docking.isOpen = { [unowned self] in self.flow.isSeen }
        flow.onWillOpen = { [unowned self] in self.host.prepare(docking: self.docking) }
        flow.onShown = { [unowned self] in self.docking.attachToWindow() }
        host.onFrameChanged = { [unowned self] in self.docking.hostFrameChanged($0) }
    }
    deinit { TestDefaults.remove(suite) }

    /// 터미널을 열어 끝까지 간다(변형이 있으면 시간을 흘린다).
    func open() {
        flow.open()
        if flow.isAnimating { now += 1; flow.tick() }
    }
    var body: CGRect { PetLayout.placementSprite(in: sprite) }
    /// 펫 발이 있는 화면의 보이는 영역.
    var visible: CGRect { PetDisplay.nearest(to: CGPoint(x: foot.midX, y: foot.minY), in: screens).visible }
    var foot: CGRect { PetLayout.visibleSprite(in: sprite) }
}

private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1e-6) -> Bool { abs(a - b) <= tolerance }
private func same(_ a: CGRect, _ b: CGRect) -> Bool {
    close(a.minX, b.minX) && close(a.minY, b.minY) && close(a.width, b.width) && close(a.height, b.height)
}

/// 창 내용이 펫 몸통과 겹치는 넓이가 없다(머리 걸치기 20pt는 겹침으로 세지 않는다).
private func contentClear(of frame: CGRect, body: CGRect) -> Bool {
    let content = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, frame.height - PetLayout.headerPerch))
    let overlap = content.intersection(body)
    return overlap.isNull || overlap.width <= 0.01 || overlap.height <= 0.01
}

// MARK: 순수 계산

@Suite struct PetTerminalPlacementTests {
    static let visible = CGRect(x: 0, y: 30, width: 1800, height: 1140)

    // 규칙(원본 T6): 아래에 자리가 있으면 창을 아래에 펫 발 중심으로 두고, 펫이 창 머리에 정확히 20pt 걸친다.
    @Test func opensBelowWhenThereIsRoomAndPetPerchesTwentyPoints() {
        #expect(PetLayout.headerPerch == 20)
        let p = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 650), scale: 1, visibleFrame: Self.visible, expanded: true,
                             preferredSize: CGSize(width: 800, height: 500), minimumSize: CGSize(width: 400, height: 300))
        let body = PetLayout.placementSprite(in: p.globalSprite)
        let foot = PetLayout.visibleSprite(in: p.globalSprite)
        #expect(p.expanded && p.bubbleBelow)
        #expect(close(p.globalBubble.maxY, body.minY + 20))
        #expect(close(p.globalBubble.midX, foot.midX))
        #expect(p.globalBubble.size == CGSize(width: 800, height: 500))
        #expect(p.globalSprite.origin == CGPoint(x: 700, y: 650))        // 열어도 펫은 움직이지 않는다
        #expect(contentClear(of: p.globalBubble, body: body))
    }

    // 규칙(원본 T6): 아래에 자리가 없으면 창을 펫 위에 둔다. 펫 몸통과 겹치지 않는다.
    @Test func opensAboveWhenThereIsNoRoomBelow() {
        let p = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 100), scale: 1, visibleFrame: Self.visible, expanded: true,
                             preferredSize: CGSize(width: 800, height: 500), minimumSize: CGSize(width: 400, height: 300))
        let body = PetLayout.placementSprite(in: p.globalSprite)
        #expect(!p.bubbleBelow)
        #expect(p.globalBubble.minY >= body.maxY - 0.001)
        #expect(close(p.globalBubble.minY, p.globalSprite.maxY + 8))
        #expect(p.globalBubble.size == CGSize(width: 800, height: 500))
    }

    // 규칙(원본 T6): `below`를 주면 그쪽으로 강제한다.
    @Test func belowCanBeForced() {
        let p = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 650), scale: 1, visibleFrame: Self.visible, expanded: true,
                             preferredSize: CGSize(width: 800, height: 300), below: false, minimumSize: CGSize(width: 400, height: 300))
        #expect(!p.bubbleBelow)
        #expect(p.globalBubble.minY >= PetLayout.placementSprite(in: p.globalSprite).maxY - 0.001)
    }

    // 규칙: 창이 화면보다 크면 보이는 영역 안으로 줄이되, 자리가 있으면 최소 크기(예: 1080×680)는 지킨다. 펫과 겹치지 않는다.
    @Test func oversizedWindowShrinksToScreenButKeepsMinimum() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 945)
        let minimum = CGSize(width: 1080, height: 680)
        let origin = PetLayout.defaultOrigin(visible: screen, scale: 1)
        let p = PetPlacement(spriteOrigin: origin, scale: 1, visibleFrame: screen, expanded: true,
                             preferredSize: CGSize(width: 3000, height: 2000), minimumSize: minimum)
        let body = PetLayout.placementSprite(in: p.globalSprite)
        #expect(screen.contains(p.globalBubble))
        #expect(p.globalBubble.width >= minimum.width && p.globalBubble.height >= minimum.height)
        #expect(contentClear(of: p.globalBubble, body: body))
    }

    // 규칙: 펼친 창은 펫 몸통 위(또는 아래)에만 놓인다. 옆에는 두지 않는다(원본 T6 격자).
    @Test func gridNeverOverlapsPetBeyondPerch() {
        for origin in [CGPoint.zero, CGPoint(x: -1600, y: -400)] {
            let screen = CGRect(origin: origin, size: CGSize(width: 1400, height: 900))
            for x in stride(from: CGFloat(0), through: 1200, by: 200) {
                for y in stride(from: CGFloat(0), through: 700, by: 175) {
                    for size in [CGSize(width: 500, height: 400), CGSize(width: 3000, height: 2000)] {
                        let p = PetPlacement(spriteOrigin: CGPoint(x: origin.x + x, y: origin.y + y), scale: 1, visibleFrame: screen, expanded: true,
                                             preferredSize: size, minimumSize: CGSize(width: 400, height: 300))
                        let body = PetLayout.placementSprite(in: p.globalSprite)
                        #expect(screen.contains(p.globalBubble))
                        #expect(contentClear(of: p.globalBubble, body: body))
                        #expect(p.globalBubble.maxY <= body.minY + 20 + 0.01 || p.globalBubble.minY >= body.maxY - 0.01)
                    }
                }
            }
        }
    }

    // 규칙(원본 T2): 가장자리가 아니면 펫과 창이 정확히 같은 만큼 움직인다.
    @Test func draggedMovesBothByTheSameAmount() {
        let start = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 650), scale: 1, visibleFrame: Self.visible, expanded: true,
                                 preferredSize: CGSize(width: 800, height: 500), minimumSize: CGSize(width: 400, height: 300))
        for delta in [CGPoint(x: 60, y: 40), CGPoint(x: -30, y: -50), CGPoint(x: 0, y: 80), CGPoint(x: 90, y: 0), .zero] {
            let moved = start.dragged(by: delta, visibleFrame: Self.visible)
            #expect(same(moved.globalSprite, start.globalSprite.offsetBy(dx: delta.x, dy: delta.y)))
            #expect(same(moved.globalBubble, start.globalBubble.offsetBy(dx: delta.x, dy: delta.y)))
            #expect(moved.expanded)
        }
    }

    // 규칙(원본 T3): 화면 가장자리에서는 펫도 창도 보이는 영역 안에 머물고, 창은 펫 몸통과 겹치지 않는다.
    @Test func draggedStaysOnScreen() {
        let start = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 650), scale: 1, visibleFrame: Self.visible, expanded: true,
                                 preferredSize: CGSize(width: 800, height: 500), minimumSize: CGSize(width: 400, height: 300))
        for delta in [CGPoint(x: -5000, y: -5000), CGPoint(x: 5000, y: 5000), CGPoint(x: 5000, y: -5000), CGPoint(x: -5000, y: 5000)] {
            let moved = start.dragged(by: delta, visibleFrame: Self.visible, screenFrame: CGRect(x: 0, y: 0, width: 1800, height: 1200))
            let body = PetLayout.placementSprite(in: moved.globalSprite)
            #expect(body.minX >= 4 - 0.01 && body.maxX <= 1796 + 0.01 && body.minY >= 34 - 0.01 && body.maxY <= 1200 + 0.01)
            #expect(Self.visible.contains(moved.globalBubble))
            #expect(contentClear(of: moved.globalBubble, body: body))
        }
    }

    // 규칙: 펫 발 중심의 가로 비율과 머리 걸치기 높이로 앉을 자리를 되구한다(창 크기 변경 뒤 펫 자리).
    @Test func seatedOriginInvertsPlacement() {
        for y in [CGFloat(650), 100] {
            let p = PetPlacement(spriteOrigin: CGPoint(x: 700, y: y), scale: 1, visibleFrame: Self.visible, expanded: true,
                                 preferredSize: CGSize(width: 800, height: 500), minimumSize: CGSize(width: 400, height: 300))
            let ratio = PetDockGeometry.ratio(sprite: p.globalSprite, frame: p.globalBubble)
            let origin = PetDockGeometry.seatedOrigin(frame: p.globalBubble, ratio: ratio, scale: 1, below: p.bubbleBelow)
            #expect(close(origin.x, p.globalSprite.minX) && close(origin.y, p.globalSprite.minY))
        }
        // 창 가로 비율이 같으면 너비가 달라져도 발 중심은 같은 비율 자리다.
        let frame = CGRect(x: 100, y: 100, width: 1000, height: 600)
        let wider = CGRect(x: 80, y: 100, width: 1400, height: 600)
        let sprite = CGRect(origin: PetDockGeometry.seatedOrigin(frame: frame, ratio: 0.3, scale: 1, below: true), size: CGSize(width: 192, height: 208))
        #expect(close(PetDockGeometry.ratio(sprite: sprite, frame: frame), 0.3))
        let resat = CGRect(origin: PetDockGeometry.seatedOrigin(frame: wider, ratio: 0.3, scale: 1, below: true), size: sprite.size)
        #expect(close(PetDockGeometry.ratio(sprite: resat, frame: wider), 0.3))
        #expect(close(PetLayout.placementSprite(in: resat).minY, wider.maxY - 20))
    }

    // 규칙(창 제한 계산): 안에 있는 창은 그대로, 벽 밖은 축마다 따로 벽에서 멈춘다(크기는 그대로).
    @Test func containedStopsEachAxisAtTheWall() {
        let visible = CGRect(x: 0, y: 30, width: 1800, height: 1140)
        let minimum = CGSize(width: 400, height: 300)
        let inside = CGRect(x: 100.5, y: 200.25, width: 800, height: 500)
        #expect(PetDockGeometry.contained(inside, minimum: minimum, in: visible) == inside)
        #expect(PetDockGeometry.contained(inside.offsetBy(dx: 5000, dy: 0), minimum: minimum, in: visible) == CGRect(x: 1000, y: 200.25, width: 800, height: 500))
        #expect(PetDockGeometry.contained(inside.offsetBy(dx: -5000, dy: 0), minimum: minimum, in: visible) == CGRect(x: 0, y: 200.25, width: 800, height: 500))
        #expect(PetDockGeometry.contained(inside.offsetBy(dx: 0, dy: 5000), minimum: minimum, in: visible) == CGRect(x: 100.5, y: 670, width: 800, height: 500))
        #expect(PetDockGeometry.contained(inside.offsetBy(dx: 0, dy: -5000), minimum: minimum, in: visible) == CGRect(x: 100.5, y: 30, width: 800, height: 500))
        #expect(PetDockGeometry.contained(inside.offsetBy(dx: 5000, dy: -5000), minimum: minimum, in: visible) == CGRect(x: 1000, y: 30, width: 800, height: 500))
    }

    // 규칙(창 제한 계산): 보이는 영역보다 큰 창은 영역 크기로 줄인다. 최소 크기보다 작게는 줄이지 않고, 그때는 왼쪽 위를 영역에 맞춘다.
    // 최소보다 작은 창은 최소로 키운다.
    @Test func containedShrinksOversizedWindowsButNotBelowMinimum() {
        let visible = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let oversized = PetDockGeometry.contained(CGRect(x: -200, y: -100, width: 3000, height: 2000), minimum: CGSize(width: 1080, height: 680), in: visible)
        #expect(oversized == visible)
        let grown = PetDockGeometry.contained(CGRect(x: 1200, y: 700, width: 300, height: 200), minimum: CGSize(width: 1080, height: 680), in: visible)
        #expect(grown.size == CGSize(width: 1080, height: 680) && visible.contains(grown))
        // 영역(900×600)이 최소(1080×680)보다 작다: 최소 크기를 지키고 왼쪽 위를 영역 왼쪽 위에 맞춘다.
        let small = CGRect(x: 0, y: 0, width: 900, height: 600)
        let tight = PetDockGeometry.contained(CGRect(x: 300, y: -50, width: 300, height: 200), minimum: CGSize(width: 1080, height: 680), in: small)
        #expect(tight == CGRect(x: 0, y: 600 - 680, width: 1080, height: 680))
        // 한 축만 넘칠 때는 그 축만 줄이고 다른 축은 그대로 벽에서 멈춘다.
        let wide = PetDockGeometry.contained(CGRect(x: 100, y: 100, width: 2000, height: 500), minimum: CGSize(width: 400, height: 300), in: visible)
        #expect(wide == CGRect(x: 0, y: 100, width: 1500, height: 500))
    }
}

// MARK: 붙어 다니기

@Suite @MainActor struct PetTerminalDockingTests {
    // 12. 펫을 다른 화면으로 옮겨도 저장된 창만 기준으로 삼는다. 자동 재배치에는 창 쓰기가 없다.
    @Test func savedFrameOnAnotherDisplayMovesOnlyThePet() {
        let second = PetDisplay(frame: CGRect(x: -1600, y: 0, width: 1600, height: 1000),
                                visible: CGRect(x: -1600, y: 0, width: 1600, height: 970))
        let rig = DockRig(pet: CGPoint(x: 700, y: 650), screens: DockRig.standard + [second])
        let saved = CGRect(x: -1500, y: 70, width: 1200, height: 700)
        rig.settings.setTerminalFrame(saved, for: .full)
        rig.open()
        #expect(rig.host.frame == saved && rig.host.writes == [saved])
        #expect(second.visible.contains(rig.body))
        #expect(close(rig.body.minY + 20, saved.maxY))
        #expect(close(rig.foot.midX, saved.maxX))
        rig.host.writes = []
        rig.docking.refit()
        #expect(rig.host.writes.isEmpty && rig.settings.terminalFrame(for: .full) == saved)
    }

    // 12. 실제로 창이 움직인 끌기만 놓는 순간 한 번 통지한다.
    @Test func petDragCommitsOnlyTheChangedFinalFrame() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        var commits: [CGRect] = []
        rig.docking.commitPetDrag = { [unowned rig] in commits.append(rig.host.frame) }
        let origin = rig.sprite.origin
        let frame = rig.host.frame
        #expect(rig.docking.drag(to: CGPoint(x: origin.x + 30, y: origin.y)))
        #expect(rig.docking.drag(to: CGPoint(x: origin.x + 80, y: origin.y)))
        #expect(commits.isEmpty && rig.settings.terminalSize == nil)
        rig.docking.endDrag()
        rig.docking.endDrag()
        #expect(commits == [frame.offsetBy(dx: 80, dy: 0)])
        #expect(rig.docking.drag(to: rig.sprite.origin))
        rig.docking.endDrag()
        #expect(commits.count == 1)
    }

    // 12·13. 숨은 펫은 창이 이동해도 따라가지 않고, 다시 보이면 그 창에만 붙는다.
    @Test func hiddenPetIgnoresResizeDragAndRefitThenReattaches() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let start = rig.sprite
        rig.docking.canDock = { false }
        rig.host.writes = []
        rig.placeCalls = []
        let moved = CGRect(x: 50, y: 100, width: 1200, height: 680)
        rig.host.frame = moved
        rig.docking.refit()
        #expect(!rig.docking.drag(to: CGPoint(x: 100, y: 200)))
        rig.docking.endDrag()
        #expect(rig.sprite == start && rig.placeCalls.isEmpty && rig.persisted == 0)
        #expect(rig.host.writes == [moved] && rig.settings.terminalSize == nil)
        rig.docking.canDock = { true }
        rig.docking.attachToWindow()
        #expect(close(rig.body.minY + 20, moved.maxY))
        #expect(rig.host.writes == [moved])
    }

    // 규칙(핵심 1): 열면 `PetPlacement(expanded:)` 규칙의 프레임으로 창이 열린다. 나타남과 실제 창 보이기가 같은 목표 프레임에서 일어난다.
    @Test func openingUsesPlacementFrame() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        let expected = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 650), scale: 1, visibleFrame: rig.screens[0].visible, screenFrame: rig.screens[0].frame,
                                    expanded: true, preferredSize: CGSize(width: 800, height: 500), minimumSize: rig.host.minimumSize)
        rig.flow.open()
        #expect(rig.flow.isAnimating)                                    // 나타남이 돌고 있다
        #expect(rig.host.isVisible)                                      // 실제 창은 입력 직후부터 보인다
        #expect(!rig.host.appearanceFrames.isEmpty && rig.host.appearanceFrames.allSatisfy { same($0, expected.globalBubble) })
        #expect(same(rig.host.frame, expected.globalBubble))
        rig.now += 1; rig.flow.tick()
        #expect(rig.host.isVisible && same(rig.host.frame, expected.globalBubble))
        #expect(close(rig.host.frame.maxY, rig.body.minY + 20))          // 머리에 20pt 걸침
        #expect(rig.placeCalls.isEmpty)                                  // 열 때 펫은 움직이지 않는다
    }

    // 규칙(핵심 6): 동작 줄이기에서도 같은 자리에 열리고, 나타남 움직임만 없다.
    @Test func reducedMotionOpensAtTheSameFrameWithoutMotion() {
        let normal = DockRig(pet: CGPoint(x: 700, y: 650))
        normal.open()
        let reduced = DockRig(pet: CGPoint(x: 700, y: 650), reduced: true)
        reduced.flow.open()
        #expect(!reduced.flow.isAnimating && reduced.host.appearanceFrames.isEmpty)
        #expect(reduced.host.isVisible && same(reduced.host.frame, normal.host.frame))
    }

    // 규칙(핵심 1): 위가 더 넓으면 위에 연다.
    @Test func opensAboveNearTheBottomEdge() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 60))
        rig.open()
        #expect(rig.host.frame.minY >= rig.body.maxY - 0.001)
        #expect(contentClear(of: rig.host.frame, body: rig.body))
    }

    // 규칙(원본 T2·핵심 2): 펫을 끌면 창이 정확히 같은 만큼 따라온다. 끌기 한 번에 창 프레임은 한 번만 쓴다.
    @Test func draggingThePetMovesTheWindowByTheSameAmount() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let petStart = rig.sprite.origin, frameStart = rig.host.frame
        rig.host.writes = []; rig.placeCalls = []
        let deltas = [CGPoint(x: 60, y: 40), CGPoint(x: -30, y: -50), CGPoint(x: 0, y: 80), CGPoint(x: 90, y: 0), .zero]
        for delta in deltas {
            #expect(rig.docking.drag(to: CGPoint(x: petStart.x + delta.x, y: petStart.y + delta.y)))
            #expect(same(rig.host.frame, frameStart.offsetBy(dx: delta.x, dy: delta.y)))
            #expect(close(rig.sprite.minX, petStart.x + delta.x) && close(rig.sprite.minY, petStart.y + delta.y))
        }
        rig.docking.endDrag()
        #expect(rig.host.writes.count == deltas.count)                  // 이동마다 창 쓰기 1회: 알림이 되돌아와 다시 쓰지 않는다
        #expect(rig.placeCalls.count == deltas.count)                   // 펫 놓기도 이동마다 1회
    }

    // 규칙(AC-01): 오른쪽·왼쪽·아래·위 벽 각각에서 창은 보이는 영역 안에 머물고 펫만 계속 움직인다.
    // 막힌 축의 창 자리는 벽, 막히지 않은 축은 펫 이동량 그대로다. 위 벽은 창이 펫 위에 열린 경우(펫이 화면 아래쪽)로 본다.
    @Test func eachWallStopsTheWindowAndOnlyThePetKeepsMoving() {
        struct Case { let pet: CGPoint; let delta: CGPoint; let blockedX: Bool; let blockedY: Bool }
        let cases = [
            Case(pet: CGPoint(x: 700, y: 650), delta: CGPoint(x: 700, y: 40), blockedX: true, blockedY: false),    // 오른쪽 벽
            Case(pet: CGPoint(x: 700, y: 650), delta: CGPoint(x: -600, y: -40), blockedX: true, blockedY: false),  // 왼쪽 벽
            Case(pet: CGPoint(x: 700, y: 650), delta: CGPoint(x: 50, y: -300), blockedX: false, blockedY: true),   // 아래 벽
            Case(pet: CGPoint(x: 700, y: 60), delta: CGPoint(x: -50, y: 600), blockedX: false, blockedY: true),    // 위 벽(창이 펫 위)
        ]
        for c in cases {
            let rig = DockRig(pet: c.pet)
            rig.open()
            let petStart = rig.sprite.origin, frameStart = rig.host.frame
            #expect(rig.docking.drag(to: CGPoint(x: petStart.x + c.delta.x, y: petStart.y + c.delta.y)))
            let frame = rig.host.frame, visible = rig.visible
            #expect(visible.contains(frame) && frame.size == frameStart.size, "벽 밖으로 나갔다: \(frame) 영역 \(visible)")
            // 펫은 끈 만큼 그대로 움직였다(펫 자신은 화면 안이라 제한되지 않는 거리다).
            #expect(close(rig.sprite.minX, petStart.x + c.delta.x) && close(rig.sprite.minY, petStart.y + c.delta.y))
            let wanted = frameStart.offsetBy(dx: c.delta.x, dy: c.delta.y)
            if c.blockedX {
                #expect(close(frame.minX, c.delta.x > 0 ? visible.maxX - frame.width : visible.minX))
                #expect(!close(frame.minX, wanted.minX))
            } else {
                #expect(close(frame.minX, wanted.minX))
            }
            if c.blockedY {
                #expect(close(frame.minY, c.delta.y > 0 ? visible.maxY - frame.height : visible.minY))
                #expect(!close(frame.minY, wanted.minY))
            } else {
                #expect(close(frame.minY, wanted.minY))                    // 막히지 않은 축은 1:1
            }
            rig.docking.endDrag()
        }
    }

    // 규칙(AC-01·02): 오른쪽 벽에 닿은 채 위아래로 움직이면 창은 위아래로 1:1 따라온다. 펫을 되돌리면 다시 1:1이고, 시작 자리로 돌아오면 창도
    // 시작 자리다(매번 끌기 시작 자리 기준이라 오차가 쌓이지 않는다). 창 크기는 바뀌지 않는다.
    @Test func unblockedAxisFollowsAndReturningRestoresOneToOne() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let petStart = rig.sprite.origin, frameStart = rig.host.frame
        let wallX = rig.visible.maxX - frameStart.width
        // 벽을 넘어 여러 번 오가며 위아래로 흔든다.
        for (dx, dy) in [(CGFloat(700), CGFloat(0)), (750, 60), (800, -90), (720, 120), (900, 10)] {
            #expect(rig.docking.drag(to: CGPoint(x: petStart.x + dx, y: petStart.y + dy)))
            #expect(close(rig.host.frame.minX, wallX))                                      // 가로는 벽에 멈춤
            #expect(close(rig.host.frame.minY, frameStart.minY + dy))                       // 세로는 1:1
        }
        // 다시 벽 안쪽으로 들어오면 가로도 1:1.
        for (dx, dy) in [(CGFloat(300), CGFloat(30)), (-120, -40), (45.5, 12.25)] {
            #expect(rig.docking.drag(to: CGPoint(x: petStart.x + dx, y: petStart.y + dy)))
            #expect(same(rig.host.frame, frameStart.offsetBy(dx: dx, dy: dy)))
        }
        #expect(rig.docking.drag(to: petStart))
        #expect(rig.host.frame == frameStart)                                               // 시작 자리로 정확히 돌아온다
        rig.docking.endDrag()
        #expect(rig.host.frame == frameStart && rig.sprite.origin == petStart)
        #expect(rig.docking.preferredSize == CGSize(width: 800, height: 500))
    }

    // 규칙(AC-03): 놓으면 창은 움직이지 않고, 펫은 창 머리 위의 가장 가까운 자리로 돌아가 앉는다(창이 펫 위에 있었으면 창 밑). 그 뒤로는 다시 붙어 다닌다.
    @Test func releasingSeatsThePetOnTheNearestSpotWithoutMovingTheWindow() {
        // 아래 벽: 창이 펫 아래. 펫이 창 안쪽으로 내려간 채 놓는다.
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let petStart = rig.sprite.origin
        #expect(rig.docking.drag(to: CGPoint(x: petStart.x + 80, y: petStart.y - 300)))
        let frame = rig.host.frame, footX = rig.foot.midX
        rig.host.writes = []
        rig.docking.endDrag()
        #expect(rig.host.writes.isEmpty && rig.host.frame == frame)                         // 창은 놓는 순간 움직이지 않는다
        #expect(close(rig.body.minY + PetLayout.headerPerch, frame.maxY))                  // 머리에 걸터앉음
        #expect(close(rig.foot.midX, footX))                                                // 가로는 가장 가까운 자리(그대로)
        // 다시 붙어 다닌다: 창을 옮기면 펫이 같은 만큼 따라온다.
        let seated = rig.sprite.origin
        rig.host.userSetFrame(frame.offsetBy(dx: -40, dy: 25))
        #expect(close(rig.sprite.minX, seated.x - 40) && close(rig.sprite.minY, seated.y + 25))

        // 위 벽: 창이 펫 위. 펫이 창 안쪽으로 올라간 채 놓으면 창 밑으로 돌아간다. 가장 가까운 자리는 몸통 위끝이 창 밑변에 닿는 높이다
        // (열 때 규칙이 허용하는 범위: 창 밑변이 몸통 위끝과 스프라이트 위끝 + 8 사이).
        let above = DockRig(pet: CGPoint(x: 700, y: 60))
        above.open()
        let start = above.sprite.origin
        #expect(close(above.sprite.maxY + 8, above.host.frame.minY))
        #expect(above.docking.drag(to: CGPoint(x: start.x, y: start.y + 600)))
        let aboveFrame = above.host.frame
        above.docking.endDrag()
        #expect(above.host.frame == aboveFrame)
        #expect(close(above.body.maxY, aboveFrame.minY))
        #expect(contentClear(of: aboveFrame, body: above.body))
        // 벽에 닿지 않은 끌기를 놓으면 펫은 움직이지 않는다(이미 붙은 자리).
        let plain = DockRig(pet: CGPoint(x: 700, y: 60))
        plain.open()
        #expect(plain.docking.drag(to: CGPoint(x: plain.sprite.minX - 40, y: plain.sprite.minY + 10)))
        let kept = plain.sprite.origin
        plain.placeCalls = []
        plain.docking.endDrag()
        #expect(plain.placeCalls.isEmpty && plain.sprite.origin == kept)

        // 가로: 창 가로 범위 밖의 발은 가장 가까운 창 끝으로 돌아온다(순수 계산).
        let frame2 = CGRect(x: 100, y: 100, width: 800, height: 500)
        let outside = CGRect(origin: CGPoint(x: 1200, y: 700), size: CGSize(width: 192, height: 208))
        let seat = PetDockGeometry.nearestSeat(sprite: outside, frame: frame2, below: true)
        let seatedFoot = PetLayout.visibleSprite(in: CGRect(origin: seat, size: outside.size))
        #expect(close(seatedFoot.midX, frame2.maxX))
        #expect(close(PetLayout.placementSprite(in: CGRect(origin: seat, size: outside.size)).minY + PetLayout.headerPerch, frame2.maxY))
    }

    // 규칙(AC-05): 기준 화면은 펫 발이 있는 화면이다. 펫을 다른 화면으로 끌어 넘기면 창도 그 화면의 보이는 영역 안으로 옮겨 온다.
    @Test func draggingToAnotherDisplayBringsTheWindowIntoThatDisplay() {
        let left = PetDisplay(frame: CGRect(x: -1400, y: 0, width: 1400, height: 900), visible: CGRect(x: -1400, y: 0, width: 1400, height: 880))
        let right = PetDisplay(frame: CGRect(x: 0, y: 0, width: 1800, height: 1200), visible: CGRect(x: 0, y: 30, width: 1800, height: 1140))
        let rig = DockRig(pet: CGPoint(x: -900, y: 300), size: CGSize(width: 800, height: 400), screens: [left, right])
        rig.open()
        #expect(left.visible.contains(rig.host.frame))
        let petStart = rig.sprite.origin, frameStart = rig.host.frame
        // 왼쪽 화면 왼쪽 끝 밖으로: 펫은 왼쪽 화면 안, 창은 왼쪽 화면 보이는 영역 안.
        #expect(rig.docking.drag(to: CGPoint(x: -9000, y: 300)))
        #expect(close(rig.body.minX, -1400 + 4) && left.visible.contains(rig.host.frame))
        // 오른쪽 화면 안으로 끌면 창도 오른쪽 화면 안으로 넘어온다.
        #expect(rig.docking.drag(to: CGPoint(x: 600, y: 300)))
        #expect(right.frame.contains(rig.body) && right.visible.contains(rig.host.frame))
        // 오른쪽 화면 오른쪽 끝 밖으로.
        #expect(rig.docking.drag(to: CGPoint(x: 9000, y: 300)))
        #expect(close(rig.body.maxX, 1800 - 4) && right.visible.contains(rig.host.frame))
        // 오른쪽 화면 한가운데(벽에 닿지 않음)에서는 1:1.
        #expect(rig.docking.drag(to: CGPoint(x: 900, y: 500)))
        #expect(same(rig.host.frame, frameStart.offsetBy(dx: rig.sprite.minX - petStart.x, dy: rig.sprite.minY - petStart.y)))
        // 처음 자리로 되돌리면 창도 처음 자리.
        #expect(rig.docking.drag(to: petStart))
        #expect(rig.host.frame == frameStart)
        rig.docking.endDrag()
    }

    // 규칙(AC-04·05): 넘어간 화면의 보이는 영역보다 큰 창은 그 영역 크기로 줄고(최소보다 작게는 줄지 않는다), 큰 화면으로 돌아오면 원래 크기다.
    // 화면에 맞추려 줄인 크기는 사용자 크기로 저장하지 않는다.
    @Test func oversizedWindowShrinksOnASmallerDisplayAndComesBack() {
        let small = PetDisplay(frame: CGRect(x: -1400, y: 0, width: 1400, height: 900), visible: CGRect(x: -1400, y: 0, width: 1400, height: 880))
        let big = PetDisplay(frame: CGRect(x: 0, y: 0, width: 2400, height: 1500), visible: CGRect(x: 0, y: 30, width: 2400, height: 1440))
        let rig = DockRig(pet: CGPoint(x: 900, y: 1150), size: CGSize(width: 1600, height: 1000), screens: [small, big])
        rig.open()
        let frameStart = rig.host.frame, petStart = rig.sprite.origin
        #expect(frameStart.size == CGSize(width: 1600, height: 1000))
        #expect(rig.docking.drag(to: CGPoint(x: -800, y: 600)))
        #expect(small.visible.contains(rig.host.frame) && rig.host.frame.size == small.visible.size)
        #expect(rig.docking.drag(to: petStart))
        #expect(rig.host.frame == frameStart)
        rig.docking.endDrag()
        #expect(rig.settings.terminalSize == nil && rig.docking.preferredSize == CGSize(width: 1600, height: 1000))

        // 최소 크기가 영역보다 크면 최소를 지키고 왼쪽 위를 맞춘다.
        let tight = DockRig(pet: CGPoint(x: 900, y: 1150), size: CGSize(width: 1600, height: 1000), screens: [small, big])
        tight.host.minimumSize = CGSize(width: 1500, height: 900)
        tight.open()
        #expect(tight.docking.drag(to: CGPoint(x: -800, y: 600)))
        let f = tight.host.frame
        #expect(f.size == CGSize(width: 1500, height: 900) && close(f.minX, small.visible.minX) && close(f.maxY, small.visible.maxY))
        tight.docking.endDrag()
    }

    // 규칙(AC-04): 창을 직접 화면 밖으로 옮기면 보이는 영역 안으로 한 번 되돌려 쓰고, 펫은 붙은 상대 위치 그대로 따라온다.
    @Test func movingTheWindowOffScreenIsPulledBackAndThePetFollows() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let petStart = rig.sprite.origin, frameStart = rig.host.frame
        rig.host.writes = []
        rig.host.userSetFrame(frameStart.offsetBy(dx: 5000, dy: 0))
        let frame = rig.host.frame
        #expect(rig.visible.contains(frame) && close(frame.maxX, rig.visible.maxX) && close(frame.minY, frameStart.minY))
        #expect(rig.host.writes.count == 1)                                                  // 되돌려 쓰기 한 번, 되먹임 없음
        #expect(close(rig.sprite.minX - petStart.x, frame.minX - frameStart.minX) && close(rig.sprite.minY, petStart.y))
        // 되돌리면 붙은 자리로 돌아온다.
        rig.host.userSetFrame(frameStart)
        #expect(close(rig.sprite.minX, petStart.x) && close(rig.sprite.minY, petStart.y))
        // 크기를 바꿔 화면 밖으로 넘치게 해도(아래 변을 Dock 밑으로) 보이는 영역 안으로 들어온다.
        rig.host.userSetFrame(CGRect(x: frameStart.minX, y: -200, width: frameStart.width, height: frameStart.maxY + 200))
        #expect(rig.visible.contains(rig.host.frame))
        #expect(close(rig.body.minY + PetLayout.headerPerch, rig.host.frame.maxY))
    }

    // 규칙(AC-04): 화면 구성이 바뀌면(해상도가 줄었다) 다시 맞출 때 창 전체가 새 보이는 영역 안에 있다.
    @Test func screenChangeRefitsTheWindowInside() {
        let rig = DockRig(pet: CGPoint(x: 1400, y: 900), size: CGSize(width: 1000, height: 700))
        rig.open()
        #expect(rig.visible.contains(rig.host.frame))
        let smaller = PetDisplay(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), visible: CGRect(x: 0, y: 25, width: 1280, height: 720))
        rig.screens = [smaller]
        // 컨트롤러는 화면 변경 알림에서 펫을 다시 놓고(화면 안으로) `refit`한다.
        _ = rig.docking.placePet(rig.sprite.origin)
        rig.docking.refit()
        #expect(smaller.visible.contains(rig.host.frame))
        #expect(rig.host.frame.width <= 1000 && rig.host.frame.height <= 700)
    }

    // 규칙(원본 T4·핵심 3·7): 창을 끌면 펫이 같은 만큼 움직이고, 펫 쪽은 창을 다시 쓰지 않는다(이동 알림 1회).
    @Test func movingTheWindowMovesThePetByTheSameAmountOnce() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let petStart = rig.sprite.origin, frameStart = rig.host.frame
        rig.host.writes = []; rig.placeCalls = []; rig.host.notifications = 0; rig.persisted = 0
        rig.host.userSetFrame(frameStart.offsetBy(dx: 40, dy: -25))
        #expect(rig.host.notifications == 1)                            // 알림은 한 번뿐
        #expect(rig.placeCalls.count == 1)                              // 펫은 한 번 옮겼다
        #expect(rig.host.writes.isEmpty)                                // 펫이 창을 다시 쓰지 않았다
        #expect(close(rig.sprite.minX, petStart.x + 40) && close(rig.sprite.minY, petStart.y - 25))
        #expect(rig.persisted == 1)                                     // 새 펫 위치를 저장한다
        // 계속 끌어도 매번 펫만 같은 만큼 따라간다.
        for step in 1...5 {
            rig.host.userSetFrame(frameStart.offsetBy(dx: 40 + CGFloat(step) * 10, dy: -25))
            #expect(close(rig.sprite.minX, petStart.x + 40 + CGFloat(step) * 10))
        }
        #expect(rig.host.writes.isEmpty && rig.host.notifications == 6)
    }

    // 규칙(10단계 보완 2): 늦게 도착한 옛 창 알림은 지금 창 프레임을 다시 읽어 처리하므로 펫을 옛 자리로 되돌리지 않는다.
    @Test func staleWindowNotificationDoesNotPullThePetBack() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let petStart = rig.sprite.origin, frameStart = rig.host.frame
        rig.host.userSetFrame(frameStart.offsetBy(dx: 30, dy: 0))
        rig.placeCalls = []
        rig.docking.hostFrameChanged(frameStart)                       // 옛 프레임을 실은 늦은 알림
        #expect(rig.placeCalls.isEmpty && close(rig.sprite.minX, petStart.x + 30))
    }

    // 규칙: 창 단추(최대화 ↔ 이전 크기 T6)가 바꾼 크기는 펫은 따라 앉되 사용자 크기로 저장하지 않는다.
    @Test func windowCommandResizeDoesNotPersistSize() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let user = CGRect(x: 200, y: 300, width: 1200, height: 500)
        rig.host.userSetFrame(user)
        #expect(rig.settings.terminalSize == user.size)
        let maximized = CGRect(x: 0, y: 30, width: 1800, height: 900)
        rig.host.isWindowCommandResize = true
        rig.host.userSetFrame(maximized)
        rig.host.isWindowCommandResize = false
        #expect(rig.settings.terminalSize == user.size && rig.docking.preferredSize == user.size)
        #expect(close(rig.body.minY + PetLayout.headerPerch, maximized.maxY))
    }

    // 규칙(핵심 4): 창 크기를 바꾸면 펫이 머리 위 같은 가로 비율 자리에 다시 앉는다. 크기는 저장된다.
    @Test func resizingTheWindowReseatsThePetAtTheSameRatio() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        let ratio = PetDockGeometry.ratio(sprite: rig.sprite, frame: rig.host.frame)
        for resized in [CGRect(x: 200, y: 300, width: 1200, height: 500), CGRect(x: 300, y: 250, width: 600, height: 700), CGRect(x: 150, y: 300, width: 1100, height: 450)] {
            rig.host.writes = []
            rig.host.userSetFrame(resized)
            #expect(close(PetDockGeometry.ratio(sprite: rig.sprite, frame: resized), ratio, 1e-6))
            #expect(close(rig.body.minY + PetLayout.headerPerch, resized.maxY))
            #expect(rig.host.writes.isEmpty)                            // 창 크기는 사용자가 정한 대로 둔다
            #expect(rig.settings.terminalSize == resized.size && rig.docking.preferredSize == resized.size)
        }
        // 다시 열면 그 크기로 열린다.
        rig.flow.close()
        if rig.flow.isAnimating { rig.now += 1; rig.flow.tick() }
        rig.open()
        #expect(rig.host.frame.size == CGSize(width: 1100, height: 450))
    }

    // 규칙(핵심 4): 위에 열린 창의 크기를 바꿔도 펫은 창 바로 아래 같은 비율 자리에 앉는다.
    @Test func resizingAnAboveWindowKeepsThePetBelowIt() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 60))
        rig.open()
        let frame = rig.host.frame
        #expect(frame.minY >= rig.body.maxY - 0.001)
        let ratio = PetDockGeometry.ratio(sprite: rig.sprite, frame: frame)
        let resized = CGRect(x: frame.minX - 50, y: frame.minY, width: frame.width + 200, height: frame.height - 60)
        rig.host.userSetFrame(resized)
        #expect(close(PetDockGeometry.ratio(sprite: rig.sprite, frame: resized), ratio, 1e-6))
        #expect(close(rig.sprite.maxY + 8, resized.minY))
    }

    // 규칙(핵심 6): 전체 화면 창은 붙이지 않는다. 창이 움직여도 펫은 안 따라가고, 펫을 끌어도 창은 안 움직인다.
    @Test func fullScreenWindowIsNotDocked() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        rig.host.isFullScreen = true
        rig.host.writes = []; rig.placeCalls = []
        let petStart = rig.sprite.origin
        rig.host.userSetFrame(rig.host.frame.offsetBy(dx: 100, dy: 0))
        #expect(rig.placeCalls.isEmpty && rig.sprite.origin == petStart)
        let frame = rig.host.frame
        #expect(!rig.docking.drag(to: CGPoint(x: petStart.x + 50, y: petStart.y)))
        #expect(rig.host.writes.isEmpty && rig.host.frame == frame)
        #expect(!rig.docking.isDocked)
    }

    // 규칙(AC11): 다른 앱 창에 가려진 창은 화면에 있어도 붙어 있지 않다. 끄는 도중 가려지면 창은 그 자리에 남고 창 자리를 저장하지 않으며,
    // 다시 앞에 온 뒤의 끌기는 그때 자리에서 새로 시작한다.
    @Test func coveredWindowStaysWhileThePetIsDragged() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        var commits = 0
        rig.docking.commitPetDrag = { commits += 1 }
        let origin = rig.sprite.origin
        #expect(rig.docking.drag(to: CGPoint(x: origin.x + 30, y: origin.y)))
        let frame = rig.host.frame
        rig.host.covered = true
        rig.host.writes = []
        #expect(!rig.docking.isDocked && !rig.docking.drag(to: CGPoint(x: origin.x + 80, y: origin.y)))
        rig.docking.endDrag()
        rig.docking.refit()
        #expect(rig.host.writes.isEmpty && rig.host.frame == frame && commits == 0)

        rig.host.covered = false
        rig.docking.attachToWindow()
        let seated = rig.sprite.origin
        #expect(rig.docking.drag(to: CGPoint(x: seated.x + 20, y: seated.y)))
        #expect(same(rig.host.frame, frame.offsetBy(dx: 20, dy: 0)))
        rig.docking.endDrag()
        #expect(commits == 1)
    }

    // 규칙: 닫힌 터미널은 붙어 있지 않다. 펫을 끌어도 창을 건드리지 않고, 다시 열 때 펫 자리에서 새로 계산한다.
    @Test func closedTerminalIsLeftAloneAndReopensBesideThePet() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        rig.flow.close()
        if rig.flow.isAnimating { rig.now += 1; rig.flow.tick() }
        #expect(!rig.host.isVisible)
        rig.host.writes = []
        #expect(!rig.docking.drag(to: CGPoint(x: 900, y: 500)))
        #expect(rig.host.writes.isEmpty)
        rig.sprite = CGRect(origin: CGPoint(x: 900, y: 500), size: rig.sprite.size)       // 펫 컨트롤러가 놓은 자리
        rig.open()
        #expect(rig.host.isVisible && close(rig.host.frame.maxY, rig.body.minY + 20) && close(rig.host.frame.midX, rig.foot.midX))
    }

    // 규칙: 화면 때문에 줄어든 창 크기는 사용자 선호 크기로 저장되지 않는다.
    @Test func constraintShrinkIsNotSavedAsPreferredSize() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 750), size: CGSize(width: 2000, height: 1000))
        rig.open()
        #expect(rig.host.frame.width < 2000 || rig.host.frame.height < 1000)
        #expect(rig.docking.preferredSize == CGSize(width: 2000, height: 1000) && rig.settings.terminalSize == nil)
    }

    // 규칙: 최소 크기보다 좁은 자리뿐이어도 창은 최소 크기를 지키고 화면 보이는 영역 안에 머문다.
    @Test func minimumSizeIsKeptOnATightScreen() {
        let tight = [PetDisplay(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 875))]
        let rig = DockRig(pet: PetLayout.defaultOrigin(visible: tight[0].visible, scale: 1), size: CGSize(width: 1280, height: 800), screens: tight)
        rig.host.minimumSize = CGSize(width: 1080, height: 680)
        rig.open()
        #expect(rig.host.frame.width >= 1080 && rig.host.frame.height >= 680)
        #expect(tight[0].visible.contains(rig.host.frame))
    }

    // 규칙: 사용자가 맞춘 창 크기는 UserDefaults에 저장되어 다음 실행 때 그 크기로 연다. 값이 이상하면 쓰지 않는다.
    @Test func savedSizeIsUsedNextLaunch() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.settings.terminalSize = CGSize(width: 900, height: 450)
        let next = PetTerminalDocking(host: rig.host, settings: PetSettings(defaults: rig.defaults))
        #expect(next.preferredSize == CGSize(width: 900, height: 450))
        rig.defaults.set(Double.nan, forKey: "hejo.pet.terminalWidth")
        #expect(PetSettings(defaults: rig.defaults).terminalSize == nil)
        rig.defaults.set(50.0, forKey: "hejo.pet.terminalWidth")
        #expect(PetSettings(defaults: rig.defaults).terminalSize == nil)
    }

    // 규칙: 화면 구성이 바뀌거나 펫 위치를 되돌리면 붙은 모양을 다시 맞춘다(창이 있던 쪽 유지).
    @Test func refitKeepsTheWindowAttachedAfterThePetMoves() {
        let rig = DockRig(pet: CGPoint(x: 700, y: 650))
        rig.open()
        rig.sprite = CGRect(origin: CGPoint(x: 300, y: 700), size: rig.sprite.size)    // 컨트롤러가 펫을 따로 옮겼다(예: 위치 초기화)
        rig.docking.refit()
        #expect(close(rig.host.frame.maxY, rig.body.minY + 20) && close(rig.host.frame.midX, rig.foot.midX))
        // 닫혀 있으면 아무것도 하지 않는다.
        let closed = DockRig(pet: CGPoint(x: 700, y: 650))
        closed.docking.refit()
        #expect(closed.host.writes.isEmpty)
    }
}

// MARK: 펫 컨트롤러 연결

@MainActor private final class DockSource: PetStateSource { var petSnapshot = PetSnapshot() }
@MainActor private final class DockActions: PetActions {
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
}


@Suite @MainActor struct PetControllerDockingTests {
    private func makeController(host: DockHost, screens: [PetDisplay], defaults: UserDefaults) throws -> PetController {
        let settings = PetSettings(defaults: defaults)
        let controller = try PetController(host: host, source: DockSource(), actions: DockActions(), settings: settings,
                                           atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        controller.displays = { screens }
        host.settings = settings
        controller.flow.onWillOpen = { [weak controller] in
            guard let controller else { return }
            host.prepare(docking: controller.docking)
        }
        controller.show()
        controller.placePet(at: CGPoint(x: 700, y: 650))
        return controller
    }

    // 규칙(핵심 1·2·3·5): 컨트롤러로 열기 → 펫 끌기 → 창 끌기. 펫 패널이 창보다 한 단계 위에 떠서 머리에 걸터앉는다.
    @Test func controllerOpensDragsAndFollows() throws {
        let (defaults, _, cleanup) = TestDefaults.make("dock-controller")
        defer { cleanup() }
        let host = DockHost()
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 500)
        let screens = DockRig.standard
        let controller = try makeController(host: host, screens: screens, defaults: defaults)
        defer { controller.tearDown() }
        host.writes = []

        // 열기: 움직임 없이(동작 줄이기) 목표 프레임으로 열린다.
        controller.reducedMotion = { true }
        controller.openTerminal()
        #expect(host.isVisible)
        let body = PetLayout.placementSprite(in: controller.placementTarget!.globalSprite)
        #expect(close(host.frame.maxY, body.minY + 20) && host.frame.size == CGSize(width: 800, height: 500))
        #expect(controller.panel.level.rawValue == host.windowLevel.rawValue + 1)        // 펫이 창 머리 위에 뜬다

        // 펫 끌기(PetView의 끌기 알림 경로): 창이 같은 만큼 움직이고 펫 위치가 저장된다.
        let petStart = controller.placementTarget!.anchorOrigin, frameStart = host.frame
        host.writes = []
        controller.pet.onDragMove?(CGPoint(x: petStart.x + 70, y: petStart.y - 30))
        controller.pet.onDragMove?(CGPoint(x: petStart.x + 120, y: petStart.y - 45))
        controller.pet.onDragEnded?()
        #expect(same(host.frame, frameStart.offsetBy(dx: 120, dy: -45)))
        #expect(host.writes.count == 2)
        let moved = controller.placementTarget!.anchorOrigin
        #expect(close(moved.x, petStart.x + 120) && close(moved.y, petStart.y - 45))
        #expect(controller.settings.position == moved)
        #expect(same(controller.panel.frame, controller.placementTarget!.windowFrame))

        // 창 끌기: 펫 패널이 같은 만큼 따라오고 창은 다시 쓰이지 않는다.
        host.writes = []
        host.userSetFrame(host.frame.offsetBy(dx: -35, dy: 20))
        let followed = controller.placementTarget!.anchorOrigin
        #expect(close(followed.x, moved.x - 35) && close(followed.y, moved.y + 20))
        #expect(host.writes.isEmpty)
        #expect(controller.settings.position == followed)
        #expect(same(controller.panel.frame, controller.placementTarget!.windowFrame))

        // 닫으면 펫 패널 높이가 원래대로 돌아가고, 닫힌 창은 펫을 끌어도 그대로다.
        controller.closeTerminal()
        #expect(!host.isVisible && controller.panel.level == PetWindowPolicy.baseLevel)
        let frameAfterClose = host.frame
        controller.pet.onDragMove?(CGPoint(x: followed.x + 10, y: followed.y))
        #expect(host.frame == frameAfterClose)
    }

    // 규칙(원본 T2): 실제 PetView 입력(마우스 누름·끌기·뗌)으로 끌어도 창이 포인터 이동량만큼 따라온다. 끌고 놓아도 터미널은 닫히지 않는다(클릭이 아니다).
    @Test func realPetViewDragMovesTheWindow() throws {
        let (defaults, _, cleanup) = TestDefaults.make("dock-controller")
        defer { cleanup() }
        let host = DockHost()
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 500)
        let controller = try makeController(host: host, screens: DockRig.standard, defaults: defaults)
        defer { controller.tearDown() }
        controller.reducedMotion = { true }
        controller.pet.animationsAllowed = false
        controller.openTerminal()
        // 몸통 가운데에서 시작해 불투명한 점을 찾는다(전체를 훑으면 느리다).
        let center = PetLayout.visibleSprite(in: controller.pet.spriteRect)
        let candidates = [CGPoint(x: center.midX, y: center.midY), CGPoint(x: center.midX, y: center.midY + 20), CGPoint(x: center.midX, y: center.midY - 20),
                          CGPoint(x: center.midX - 20, y: center.midY), CGPoint(x: center.midX + 20, y: center.midY)]
        let grip = candidates.first { controller.pet.spriteContains($0) }
        let point = try #require(grip)
        let press = controller.panel.convertPoint(toScreen: point)
        var pointer = press
        controller.pet.pointerLocation = { pointer }
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: controller.panel.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let petStart = controller.placementTarget!.anchorOrigin, frameStart = host.frame
        controller.pet.mouseDown(with: event(.leftMouseDown))
        for delta in [CGPoint(x: 60, y: 40), CGPoint(x: -30, y: -50), CGPoint(x: 0, y: 80), CGPoint(x: 90, y: 0)] {
            pointer = CGPoint(x: press.x + delta.x, y: press.y + delta.y)
            controller.pet.mouseDragged(with: event(.leftMouseDragged))
            #expect(same(host.frame, frameStart.offsetBy(dx: delta.x, dy: delta.y)))
            let origin = controller.placementTarget!.anchorOrigin
            #expect(close(origin.x, petStart.x + delta.x) && close(origin.y, petStart.y + delta.y))
        }
        controller.pet.mouseUp(with: event(.leftMouseUp))
        #expect(host.isVisible)
    }

    // 규칙(핵심 6): 컨트롤러 경로에서도 전체 화면 창은 따라가지 않는다.
    @Test func controllerDoesNotDockFullScreen() throws {
        let (defaults, _, cleanup) = TestDefaults.make("dock-controller")
        defer { cleanup() }
        let host = DockHost()
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 500)
        let controller = try makeController(host: host, screens: DockRig.standard, defaults: defaults)
        defer { controller.tearDown() }
        controller.reducedMotion = { true }
        controller.openTerminal()
        host.isFullScreen = true
        host.writes = []
        let origin = controller.placementTarget!.anchorOrigin
        host.userSetFrame(host.frame.offsetBy(dx: 60, dy: 0))
        #expect(controller.placementTarget!.anchorOrigin == origin)
        controller.pet.onDragMove?(CGPoint(x: origin.x + 40, y: origin.y))
        controller.pet.onDragEnded?()
        #expect(host.writes.isEmpty && close(controller.placementTarget!.anchorOrigin.x, origin.x + 40))
    }
}
