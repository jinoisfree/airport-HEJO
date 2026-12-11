// 10단계 추가 3(갈래 E) L1 보강: 터미널 창이 최소 크기(`TerminalWindowPolicy.minimumContentSize()`) 아래로 줄지 않는다.
// 실측: 내용 뷰 `NSHostingView`가 첫 배치 때 창의 `contentMinSize`를 0×0으로 덮어써, 접근성 크기 설정(AXSize 600×400)에 창이 600×400이 됐다.
// 진짜 `TerminalWindowController`로 배치 뒤에도 최소가 남는지, 최소보다 작은 프레임 설정이 최소로 맞춰지는지, 정상 크기는 그대로인지 단정한다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor private struct MinimumRig {
    let suite = "hejo.test.terminal-minimum.\(UUID().uuidString)"
    let settings: PetSettings
    let controller: TerminalWindowController

    init(frame: CGRect) {
        settings = PetSettings(defaults: UserDefaults(suiteName: suite)!)
        let dependencies = TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") })
        controller = TerminalWindowController(dependencies: dependencies, frame: frame, sizeSettings: settings, startsModel: false)
    }

    func cleanUp() {
        controller.hide()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    /// 내용 뷰가 배치·제약 갱신을 한 번 돌게 한다(여기서 `NSHostingView`가 창 크기 한계를 덮어쓴다).
    func layOut() {
        controller.panel.contentView?.needsUpdateConstraints = true
        controller.panel.contentView?.updateConstraintsForSubtreeIfNeeded()
        controller.panel.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))   // 미뤄진 배치·표시 주기(60Hz 3프레임)까지 돈다
    }

    static var minimum: CGSize { TerminalWindowPolicy.minimumContentSize() }
    static var visible: CGRect? { NSScreen.main?.visibleFrame }
    static func startFrame(in visible: CGRect) -> CGRect {
        CGRect(x: visible.minX + 10, y: visible.maxY - minimum.height - 50, width: minimum.width + 40, height: minimum.height + 30)
    }
}

@Suite(.serialized) @MainActor struct TerminalWindowMinimumTests {
    // 규칙(순수): 최소보다 작으면 최소로 키우되 윗변·왼쪽 변은 그대로, 최소 이상이면 그대로.
    @Test func l1_clampedToMinimumKeepsTopLeftAndLeavesLargeFramesAlone() {
        let minimum = CGSize(width: 1228, height: 680)
        let small = CGRect(x: 100, y: 500, width: 600, height: 400)
        let clamped = TerminalWindowSizing.clampedToMinimum(small, minimum: minimum)
        #expect(clamped.size == minimum)
        #expect(clamped.minX == small.minX && clamped.maxY == small.maxY)
        let narrow = CGRect(x: 0, y: 0, width: 900, height: 900)
        #expect(TerminalWindowSizing.clampedToMinimum(narrow, minimum: minimum) == CGRect(x: 0, y: 0, width: 1228, height: 900))
        let normal = CGRect(x: 10, y: 20, width: 1300, height: 700)
        #expect(TerminalWindowSizing.clampedToMinimum(normal, minimum: minimum) == normal)
    }

    // 규칙: 창을 보이고 내용 뷰가 배치된 뒤에도 최소 크기가 남는다(`NSHostingView`가 0×0으로 덮어쓰지 못한다).
    @Test func l1_minimumSurvivesHostingViewLayout() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()
        let panel = rig.controller.panel
        #expect(panel.minSize == MinimumRig.minimum)
        #expect(panel.contentMinSize == MinimumRig.minimum)
        #expect(rig.controller.minimumSize == MinimumRig.minimum)
        #expect(panel.maxSize == rig.controller.maximumSize)
    }

    // 규칙: 누가 창 크기 한계를 바꿔도 최소 아래·최대 위로 넓히지 못한다.
    @Test func l1_limitWritesCannotWidenTheRange() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        rig.controller.show()
        let panel = rig.controller.panel
        let maximum = rig.controller.maximumSize
        panel.contentMinSize = .zero
        panel.minSize = CGSize(width: 10, height: 10)
        #expect(panel.minSize == MinimumRig.minimum && panel.contentMinSize == MinimumRig.minimum)
        panel.contentMaxSize = CGSize(width: 100_000, height: 100_000)
        #expect(panel.maxSize == maximum && panel.contentMaxSize == maximum)
    }

    // 규칙: 최소보다 작은 프레임 설정(접근성 크기 설정·`setFrame`·펫 붙이기의 `frame`)은 최소로 맞춰지고, 윗변·왼쪽 변은 그대로다.
    // 맞춰진 크기가 사용자 크기로 저장될 때도 최소 아래 값은 저장되지 않는다.
    @Test func l1_smallerFrameIsClampedToMinimum() throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 40, visible.height >= minimum.height + 80 else { return }   // 화면이 작은 환경은 건너뛴다
        let start = MinimumRig.startFrame(in: visible)
        let rig = MinimumRig(frame: start)
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()
        let panel = rig.controller.panel

        // 접근성 프레임 설정: 윗변·왼쪽 변은 두고 크기만 600×400으로. 같은 프로세스 안의 `setAccessibilityFrame`은 다른 시험과 동시에 돌 때
        // AppKit이 가끔 아무것도 하지 않는다(실측: 실패 때 프레임이 이전 그대로, 크기 한계는 최소 그대로). 그래서 여기서는 결과 크기 대신
        // '최소 아래로 내려가지 않는다'만 단정하고, 최소로 맞춰지는 것은 아래의 동기 `setFrame` 경로로 정확히 단정한다.
        let before = panel.frame
        panel.setAccessibilityFrame(CGRect(x: before.minX, y: before.maxY - 400, width: 600, height: 400))
        let afterAX = panel.frame
        #expect(afterAX.width >= minimum.width && afterAX.height >= minimum.height,
                "AX 뒤 크기 \(afterAX) 이전 \(before) minSize \(panel.minSize) contentMinSize \(panel.contentMinSize)")
        #expect(afterAX.size == minimum || afterAX == before, "AX 뒤 크기 \(afterAX): 최소로 맞춰지거나 무시돼야 한다(이전 \(before))")
        #expect(rig.settings.terminalSize.map { $0.width >= minimum.width && $0.height >= minimum.height } ?? true)

        let small = CGRect(x: start.minX, y: start.maxY - 400, width: 600, height: 400)
        panel.setFrame(small, display: true)
        #expect(panel.frame.size == minimum)
        #expect(panel.frame.minX == small.minX && panel.frame.maxY == small.maxY)
        #expect(rig.settings.terminalSize == minimum)           // 사용자 쪽 크기 변경이라 저장되지만 최소 아래 값은 아니다

        panel.setFrame(small, display: true, animate: false)
        #expect(panel.frame.size == minimum)
        rig.controller.frame = small                            // 펫 붙이기가 쓰는 길
        #expect(rig.controller.frame.size == minimum)
        rig.controller.setFrame(CGRect(x: start.minX, y: start.minY, width: minimum.width - 1, height: minimum.height + 20))
        #expect(rig.controller.frame.size == CGSize(width: minimum.width, height: minimum.height + 20))
    }

    // 규칙: 최소 이상 정상 크기 설정은 그대로 적용된다.
    @Test func l1_normalFrameIsKept() throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 40, visible.height >= minimum.height + 80 else { return }
        let start = MinimumRig.startFrame(in: visible)
        let rig = MinimumRig(frame: start)
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()
        let normal = CGRect(x: start.minX, y: start.minY, width: minimum.width + 20, height: minimum.height + 10)
        rig.controller.panel.setFrame(normal, display: true)
        #expect(rig.controller.frame == normal)
        let exact = CGRect(origin: start.origin, size: minimum)
        rig.controller.frame = exact
        #expect(rig.controller.frame == exact)
    }
}
