// 펫 클릭·세 손가락 탭이 터미널 창을 펫에서 열고 펫 쪽으로 닫는 여닫기 단계 시험(원본 setExpanded·stepTransition 순서).
// 여닫기는 그림을 찍지 않고 창 자체가 0.16초 동안 나타나고 사라진다.
import AppKit
import Foundation
import Testing
@testable import HejoApp

@MainActor private final class FakeHost: PetTerminalHost {
    var isVisible = false
    var canShow = true
    var frame = CGRect(x: 100, y: 100, width: 1280, height: 800)
    var log: [String] = []
    /// 창에 입힌 나타남 모양들(순서대로).
    var appearances: [PetWindowAppearance] = []
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { log.append(makeKey ? (isVisible ? "key" : "show+key") : "show"); isVisible = canShow }
    func hide() { isVisible = false; log.append("hide") }
    func applyAppearance(_ appearance: PetWindowAppearance) { appearances.append(appearance); log.append("appear") }
    var opacity: CGFloat { appearances.last?.opacity ?? 1 }
}

/// 시계와 동작 줄이기 스위치를 시험이 쥔다.
@MainActor private final class Controls {
    var now: TimeInterval = 1000
    var reduced = false
}

@MainActor private struct Rig {
    let host = FakeHost(), controls = Controls()
    let flow: PetTerminalFlow
    let recorder = Recorder()

    @MainActor final class Recorder {
        var steps: [PetTransitionStep] = []
        var clock: [Bool] = []
        var settled: [Bool] = []
    }

    init() {
        let controls = self.controls
        flow = PetTerminalFlow(host: host, clock: { MainActor.assumeIsolated { controls.now } },
                               reducedMotion: { MainActor.assumeIsolated { controls.reduced } })
        let recorder = self.recorder
        flow.onStep = { recorder.steps.append($0) }
        flow.onClockNeeded = { recorder.clock.append($0) }
        flow.onSettled = { recorder.settled.append($0) }
        flow.anchor = { CGPoint(x: 1300, y: 950) }
    }
    /// 시간을 흘리며 시계를 돌린다.
    func run(_ seconds: TimeInterval) {
        controls.now += seconds
        flow.tick()
    }
}

@Suite @MainActor struct PetTerminalFlowTests {
    @Test func closeCancelsModeSwitchBeforeTheFade() {
        let rig = Rig()
        var cancellations = 0
        rig.flow.onWillClose = { cancellations += 1 }
        rig.flow.open()
        rig.flow.toggle()
        rig.flow.close()
        #expect(cancellations == 1 && rig.host.isVisible)
        rig.run(1)
        #expect(!rig.host.isVisible && !rig.host.log.contains("key"))
    }

    @Test func failedOrCancelledOpeningNeverReopensOnTheKeyFrame() {
        for canShow in [false, true] {
            let rig = Rig()
            rig.host.canShow = canShow
            rig.flow.open()
            if canShow { rig.host.hide() }
            rig.host.canShow = true
            rig.run(1)
            #expect(!rig.host.isVisible && !rig.flow.isOpenOrOpening && !rig.flow.isAnimating)
            #expect(rig.recorder.settled == [false])
            #expect(rig.host.appearances.last == .identity)
        }
    }

    // 규칙: 열기는 입력을 받은 그 자리에서 실제 창을 보인다(그림 찍기 없음). 시작 모양(투명·살짝 작음)을 먼저 입히고 창을 보인 뒤,
    // 한 프레임만큼 진행한 모양을 바로 그린다. 0.16초가 지나면 제 모양으로 돌아간다.
    @Test func openingShowsTheRealWindowImmediately() {
        let rig = Rig()
        rig.flow.open()
        #expect(rig.recorder.steps == [.prepare, .showTerminal, .animate])
        #expect(rig.host.isVisible)                                      // 입력 직후 실제 창이 있다
        #expect(rig.host.log == ["appear", "show", "appear"])            // 보이기 전에 시작 모양을 입혔다(키 창은 아직)
        #expect(rig.host.appearances[0].opacity == 0 && rig.host.appearances[0].scale == PetWindowMotion.startScale)
        #expect(rig.host.appearances[1].opacity > 0 && rig.host.appearances[1].opacity < 1)   // 첫 프레임부터 보인다
        #expect(rig.host.appearances.allSatisfy { $0.anchor == CGPoint(x: 1300, y: 950) || $0 == .identity })
        #expect(rig.recorder.clock == [true])
        rig.run(0.016)
        #expect(rig.host.log.suffix(2) == ["key", "appear"])              // 다음 프레임에 키 창이 된다(입력기 켜기가 첫 프레임을 늦추지 않게)
        rig.run(PetWindowMotion.duration)
        #expect(rig.host.log.filter { $0 == "key" }.count == 1)
        #expect(rig.recorder.steps == [.prepare, .showTerminal, .animate, .finish])
        #expect(rig.host.appearances.last == .identity)
        #expect(rig.recorder.settled == [true])
        #expect(rig.recorder.clock == [true, false])                      // 도는 동안만 시계가 켜진다
    }

    // 규칙: 닫기는 입력 직후부터 창이 흐려지며 펫 쪽으로 줄어들고, 끝나면 창을 숨긴 다음 모양을 되돌린다(숨긴 뒤라 깜박이지 않는다).
    @Test func closingFadesThenHides() {
        let rig = Rig()
        rig.host.isVisible = true
        rig.flow.close()
        #expect(rig.recorder.steps == [.animate])
        #expect(rig.host.isVisible && rig.host.opacity < 1)               // 첫 프레임부터 흐려진다
        rig.run(PetWindowMotion.duration / 2)
        #expect(rig.host.isVisible && rig.flow.progress > 0 && rig.flow.progress < 1)
        rig.run(PetWindowMotion.duration)
        #expect(rig.recorder.steps == [.animate, .hideTerminal, .finish])
        #expect(Array(rig.host.log.suffix(2)) == ["hide", "appear"])
        #expect(rig.host.appearances.last == .identity && !rig.host.isVisible)
        #expect(rig.recorder.settled == [false])
    }

    // 규칙: 길이는 0.16초 이하이고, 진행도는 열 때 0→1, 닫을 때 1→0이다. 모양은 진행도로만 정해진다(투명도·배율이 함께 커진다).
    @Test func motionDurationAndShape() {
        #expect(PetWindowMotion.duration <= 0.16)
        #expect(PetWindowMotion.startScale > 0.9 && PetWindowMotion.startScale < 1)
        let rig = Rig()
        rig.flow.open()
        rig.run(PetWindowMotion.duration / 2 - PetWindowMotion.leadIn)
        #expect(abs(rig.flow.progress - 0.5) < 1e-6)
        #expect(rig.flow.isAnimating)
        rig.run(PetWindowMotion.duration / 2 + 0.001)
        #expect(rig.flow.progress == 1 && !rig.flow.isAnimating)
        #expect(PetWindowMotion.progress(from: 0.4, opening: true, fraction: 0.5) == 0.7)
        #expect(PetWindowMotion.progress(from: 0.4, opening: false, fraction: 0.5) == 0.2)
        let hidden = PetWindowMotion.appearance(progress: 0, anchor: nil), shown = PetWindowMotion.appearance(progress: 1, anchor: nil)
        #expect(hidden.opacity == 0 && hidden.scale == PetWindowMotion.startScale)
        #expect(shown.opacity == 1 && shown.scale == 1)
        let half = PetWindowMotion.appearance(progress: 0.5, anchor: nil)
        #expect(half.opacity > 0.5 && half.scale > PetWindowMotion.startScale && half.scale < 1)
    }

    // 규칙: 동작 줄이기에서는 움직임 없이 바로 보이고 바로 숨는다(모양도 바꾸지 않는다).
    @Test func reducedMotionOpensAndClosesImmediately() {
        let rig = Rig()
        rig.controls.reduced = true
        rig.flow.open()
        #expect(rig.recorder.steps == [.showTerminal] && rig.host.isVisible && rig.host.log == ["show+key"])   // 바로 키 창
        rig.flow.close()
        #expect(rig.recorder.steps == [.showTerminal, .hideTerminal] && !rig.host.isVisible)
        #expect(rig.host.appearances.isEmpty && rig.recorder.clock.isEmpty)
    }

    // 규칙: 도중에 반대로 누르면 지금 모양에서 방향만 바꾼다(창을 다시 보이거나 숨기지 않는다).
    @Test func reversingMidFlightKeepsCurrentPose() {
        let rig = Rig()
        rig.flow.open()
        rig.run(0.06)
        let before = rig.flow.progress
        #expect(before > 0 && before < 1)
        rig.flow.close()
        #expect(rig.host.log.filter { $0 == "show" || $0 == "show+key" }.count == 1)   // 다시 보이지 않았다
        #expect(rig.recorder.steps.suffix(1) == [.animate])
        #expect(rig.flow.progress < before && rig.flow.progress > 0)          // 지금 모양에서 한 프레임만큼 되돌아갔다
        #expect(rig.host.isVisible)                                           // 다 사라지기 전에는 창이 그대로 있다
        rig.run(0.03)
        #expect(rig.flow.progress < before)
        rig.run(PetWindowMotion.duration)
        #expect(rig.flow.progress == 0 && !rig.host.isVisible)              // 열리지 않은 채 끝났다
        #expect(rig.host.appearances.last == .identity)
        #expect(rig.recorder.settled == [false])
        // 닫히는 중에 다시 열면 같은 창이 지금 모양에서 다시 커진다.
        rig.host.isVisible = true
        rig.flow.close()
        rig.run(0.05)
        let closing = rig.flow.progress
        let keys = rig.host.log.filter { $0 == "key" }.count
        rig.flow.open()
        #expect(rig.flow.progress > closing && rig.host.isVisible)
        rig.run(0.016)
        #expect(rig.host.log.filter { $0 == "key" }.count == keys + 1)       // 되돌려 열어도 다시 키 창이 된다
        rig.run(PetWindowMotion.duration)
        #expect(rig.flow.progress == 1 && rig.host.isVisible && rig.host.appearances.last == .identity)
    }

    // 규칙: 열리는 중에 같은 방향으로 또 눌러도 아무 일도 없고, 이미 열린 창에 열기·닫힌 창에 닫기는 무시한다.
    @Test func redundantRequestsAreIgnored() {
        let rig = Rig()
        rig.flow.close()                                              // 이미 닫힘
        #expect(rig.recorder.steps.isEmpty)
        rig.flow.open()
        let count = rig.recorder.steps.count
        rig.flow.open()                                               // 열리는 중
        #expect(rig.recorder.steps.count == count)
        rig.run(1)
        rig.flow.open()                                               // 이미 열림
        #expect(rig.recorder.steps.count == count + 1)                // finish만 늘었다
    }

    // 규칙: 토글은 열려 있으면(또는 열리는 중이면) 닫고, 닫혀 있으면 연다. 클릭·세 손가락 탭이 같은 길을 쓴다.
    @Test func toggleFollowsCurrentState() {
        let rig = Rig()
        rig.flow.toggle()
        #expect(rig.flow.isOpenOrOpening)
        rig.run(1)
        rig.flow.toggle()
        #expect(!rig.flow.isOpenOrOpening)
        rig.run(1)
        #expect(!rig.host.isVisible && rig.recorder.settled == [true, false])
    }

    // 규칙: 단계표(열기·닫기·되돌리기·동작 줄이기). 그림 찍기 단계는 없다.
    @Test func planTable() {
        #expect(PetTransitionPlan.steps(opening: true, reducedMotion: false) == [.prepare, .showTerminal, .animate, .finish])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: false) == [.animate, .hideTerminal, .finish])
        #expect(PetTransitionPlan.steps(opening: true, reducedMotion: false, continuing: true) == [.animate, .finish])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: false, continuing: true) == [.animate, .hideTerminal, .finish])
        #expect(PetTransitionPlan.steps(opening: true, reducedMotion: true) == [.showTerminal])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: true) == [.hideTerminal])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: true, continuing: true) == [.hideTerminal, .finish])
    }
}
