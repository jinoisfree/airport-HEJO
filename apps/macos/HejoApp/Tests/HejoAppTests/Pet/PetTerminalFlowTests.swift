// 펫 클릭·세 손가락 탭이 터미널 창 전체를 펫에서 펼치고 펫으로 접는 여닫기 단계 시험(원본 setExpanded·stepTransition 순서).
import AppKit
import Foundation
import Testing
@testable import HejoApp

@MainActor private final class FakeHost: PetTerminalHost {
    var isVisible = false
    var frame = CGRect(x: 100, y: 100, width: 1280, height: 800)
    var image: NSImage? = NSImage(size: NSSize(width: 4, height: 4))
    var log: [String] = []
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { isVisible = true; log.append("show") }
    func hide() { isVisible = false; log.append("hide") }
    func captureImage() -> NSImage? { log.append("capture"); return image }
}

@MainActor private final class FakeStage: PetGenieStage {
    var log: [String] = []
    var progresses: [CGFloat] = []
    func begin(image: NSImage, terminalFrame: CGRect) { log.append("begin") }
    func render(progress: CGFloat) { progresses.append(progress); log.append("render") }
    func end() { log.append("end") }
}

/// 시계와 동작 줄이기 스위치를 시험이 쥔다.
@MainActor private final class Controls {
    var now: TimeInterval = 1000
    var reduced = false
}

@MainActor private struct Rig {
    let host = FakeHost(), stage = FakeStage(), controls = Controls()
    let flow: PetTerminalFlow
    let recorder = Recorder()

    @MainActor final class Recorder {
        var steps: [PetTransitionStep] = []
        var clock: [Bool] = []
        var settled: [Bool] = []
    }

    init() {
        let controls = self.controls
        flow = PetTerminalFlow(host: host, stage: stage, clock: { MainActor.assumeIsolated { controls.now } },
                               reducedMotion: { MainActor.assumeIsolated { controls.reduced } })
        let recorder = self.recorder
        flow.onStep = { recorder.steps.append($0) }
        flow.onClockNeeded = { recorder.clock.append($0) }
        flow.onSettled = { recorder.settled.append($0) }
    }
    /// 시간을 흘리며 시계를 돌린다.
    func run(_ seconds: TimeInterval) {
        controls.now += seconds
        flow.tick()
    }
}

@Suite @MainActor struct PetTerminalFlowTests {
    // 규칙: 열 때 단계 순서는 그림 찍기 → 변형 그림 띄우기 → 변형 → 실제 창 보이기 → 변형 걷기다(창은 변형이 끝난 뒤에야 보인다).
    @Test func openingStepOrder() {
        let rig = Rig()
        rig.flow.open()
        #expect(rig.recorder.steps == [.capture, .showGenie, .animate])
        #expect(!rig.host.isVisible)                                 // 변형 중에는 실제 창이 없다
        #expect(rig.host.log == ["capture"])
        rig.run(GenieMotion.genieDuration + 0.01)
        #expect(rig.recorder.steps == [.capture, .showGenie, .animate, .showTerminal, .hideGenie])
        #expect(rig.host.isVisible)
        #expect(rig.stage.log.first == "begin" && rig.stage.log.last == "end")
        #expect(rig.recorder.settled == [true])
        #expect(rig.recorder.clock == [true, false])                  // 변형이 도는 동안만 시계가 켜진다
    }

    // 규칙: 닫을 때는 접기 전에 그림을 먼저 찍고, 실제 창을 숨긴 뒤 변형을 돌려 펫으로 빨려 들어가게 한다.
    @Test func closingStepOrder() {
        let rig = Rig()
        rig.host.isVisible = true
        rig.flow.close()
        #expect(rig.recorder.steps == [.capture, .hideTerminal, .showGenie, .animate])
        #expect(rig.host.log == ["capture", "hide"])                  // 그림을 찍은 다음에 숨긴다
        #expect(!rig.host.isVisible)
        rig.run(GenieMotion.genieDuration + 0.01)
        #expect(rig.recorder.steps.last == .hideGenie)
        #expect(rig.stage.progresses.first == 1 && rig.stage.progresses.last == 0)
        #expect(rig.recorder.settled == [false])
    }

    // 규칙: 변형 길이는 0.30초이고, 열 때 진행도는 0에서 1로, 닫을 때는 1에서 0으로 간다.
    @Test func genieDurationAndProgress() {
        #expect(GenieMotion.genieDuration == 0.30)
        let rig = Rig()
        rig.flow.open()
        rig.run(0.15)
        #expect(abs(rig.flow.progress - 0.5) < 1e-9)
        #expect(rig.flow.isAnimating)
        rig.run(0.16)
        #expect(rig.flow.progress == 1 && !rig.flow.isAnimating)
        #expect(GenieMotion.genieProgress(from: 0.4, opening: true, fraction: 0.5) == 0.7)
        #expect(GenieMotion.genieProgress(from: 0.4, opening: false, fraction: 0.5) == 0.2)
    }

    // 규칙: 동작 줄이기에서는 변형 없이 바로 보이고 바로 숨는다(그림도 찍지 않는다).
    @Test func reducedMotionOpensAndClosesImmediately() {
        let rig = Rig()
        rig.controls.reduced = true
        rig.flow.open()
        #expect(rig.recorder.steps == [.showTerminal] && rig.host.isVisible && rig.host.log == ["show"])
        rig.flow.close()
        #expect(rig.recorder.steps == [.showTerminal, .hideTerminal] && !rig.host.isVisible)
        #expect(rig.stage.log.isEmpty && rig.recorder.clock.isEmpty)
    }

    // 규칙: 변형 도중 반대로 누르면 그림을 다시 찍지 않고 지금 모양에서 방향만 바꾼다.
    @Test func reversingMidFlightKeepsCurrentPose() {
        let rig = Rig()
        rig.flow.open()
        rig.run(0.12)
        let before = rig.flow.progress
        #expect(before > 0 && before < 1)
        rig.flow.close()
        #expect(rig.flow.progress == before)
        #expect(rig.host.log == ["capture"])                          // 다시 찍지 않았다
        #expect(rig.recorder.steps.suffix(1) == [.animate])           // 되돌리면 변형 단계부터 다시(.capture 없이)
        #expect(rig.recorder.steps.filter { $0 == .capture }.count == 1)
        rig.run(0.06)
        #expect(rig.flow.progress < before)
        rig.run(GenieMotion.genieDuration + 0.01)
        #expect(rig.flow.progress == 0 && !rig.host.isVisible)        // 열리지 않은 채 끝났다
        #expect(rig.stage.log.last == "end")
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
        #expect(rig.recorder.steps.count == count + 2)                // showTerminal, hideGenie만 늘었다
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

    // 규칙: 창 그림을 못 찍으면(크기 0 등) 변형을 건너뛰고 바로 보이거나 숨긴다.
    @Test func missingImageFallsBackToImmediate() {
        let rig = Rig()
        rig.host.image = nil
        rig.flow.open()
        #expect(rig.host.isVisible && rig.stage.log.isEmpty && !rig.flow.isAnimating)
        rig.flow.close()
        #expect(!rig.host.isVisible)
    }

    // 규칙: 단계표(열기·닫기·되돌리기·동작 줄이기)가 원본 순서와 같다.
    @Test func planTable() {
        #expect(PetTransitionPlan.steps(opening: true, reducedMotion: false) == [.capture, .showGenie, .animate, .showTerminal, .hideGenie])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: false) == [.capture, .hideTerminal, .showGenie, .animate, .hideGenie])
        #expect(PetTransitionPlan.steps(opening: true, reducedMotion: false, continuing: true) == [.animate, .showTerminal, .hideGenie])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: false, continuing: true) == [.animate, .hideGenie])
        #expect(PetTransitionPlan.steps(opening: true, reducedMotion: true) == [.showTerminal])
        #expect(PetTransitionPlan.steps(opening: false, reducedMotion: true) == [.hideTerminal])
    }

    // 규칙: 지니 변형 모양 — 완전히 펼쳐진 모양(progress 1)은 원래 사각형 그대로, 완전히 접힌 모양(0)은 펫 지점으로 모인다.
    @Test func genieStripEndpoints() {
        let rect = CGRect(x: 100, y: 200, width: 400, height: 300)
        let target = CGPoint(x: 700, y: 50)
        let open = GenieMotion.genieStrip(rect, target: target, lower: 0.25, upper: 0.5, progress: 1, below: false)
        #expect(open.minX == rect.minX && open.width == rect.width)
        #expect(abs(open.minY - (rect.minY + 0.25 * rect.height)) < 1e-9 && abs(open.height - 0.25 * rect.height) < 1e-9)
        let closed = GenieMotion.genieStrip(rect, target: target, lower: 0.25, upper: 0.5, progress: 0, below: false)
        #expect(closed.width == 0 && closed.minY == target.y && closed.midX == target.x)
        #expect(GenieMotion.genieBlur(0) == 1 && GenieMotion.genieBlur(1) == 0 && GenieMotion.genieStripHeight == 3)
    }
}
