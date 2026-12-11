// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 setExpanded·stepTransition 단계 순서).
// 변경: 대화창 대신 터미널 창 전체를 펼치고 접는다. 그림은 터미널 창의 `captureImage()`, 끝나면 `show`/`hide`.
// 원본 순서는 그대로다: 닫을 때는 접기 전에 그림을 먼저 찍고, 열 때는 변형이 끝난 뒤에 실제 창을 보인다.
// 도중에 반대로 누르면 지금 모양에서 방향만 바꾼다(`continuing`). 동작 줄이기에서는 변형 없이 바로 보이거나 숨긴다.
// 10단계 추가 2(갈래 E): 단계 순서는 그대로다. 열기가 새로 시작될 때만 `onWillOpen`을 먼저 불러 목표 프레임(펫 기준 배치)을 창에 정해 둔다.
// 그래서 그림 찍기·변형·실제 보이기가 모두 같은 목표 프레임에서 일어난다.
import AppKit

/// 여닫기 한 번이 거치는 단계.
enum PetTransitionStep: Equatable {
    /// 터미널 창 그림을 찍는다.
    case capture
    /// 실제 터미널 창을 숨긴다(그림이 대신 보인다).
    case hideTerminal
    /// 변형 그림을 띄운다.
    case showGenie
    /// 변형을 돌린다(0.30초).
    case animate
    /// 실제 터미널 창을 보인다.
    case showTerminal
    /// 변형 그림을 걷는다.
    case hideGenie
}

enum PetTransitionPlan {
    /// - Parameters:
    ///   - continuing: 변형이 도는 중에 반대로 눌렀다(그림이 이미 있다).
    static func steps(opening: Bool, reducedMotion: Bool, continuing: Bool = false) -> [PetTransitionStep] {
        if reducedMotion { return opening ? [.showTerminal] : [.hideTerminal] }
        switch (opening, continuing) {
        case (true, false): return [.capture, .showGenie, .animate, .showTerminal, .hideGenie]
        case (true, true): return [.animate, .showTerminal, .hideGenie]
        case (false, false): return [.capture, .hideTerminal, .showGenie, .animate, .hideGenie]
        case (false, true): return [.animate, .hideGenie]
        }
    }
}

/// 변형 그림을 그리는 쪽(AppKit 창). 시험에서는 가짜로 바꾼다.
@MainActor
protocol PetGenieStage: AnyObject {
    /// 그림과 터미널 창 프레임을 받아 준비하고 보인다.
    func begin(image: NSImage, terminalFrame: CGRect)
    /// 0(펫에 빨려 든 모양) ... 1(펼쳐진 모양).
    func render(progress: CGFloat)
    func end()
}

/// 펫과 터미널 창을 잇는 여닫기 흐름. 세 손가락 탭이 꺼져 있어도 클릭·메뉴로 그대로 동작한다.
@MainActor
final class PetTerminalFlow {
    private let host: PetTerminalHost
    private let stage: PetGenieStage
    private let clock: () -> TimeInterval
    private let reducedMotion: () -> Bool
    /// 변형이 도는 동안만 시계(디스플레이 링크)를 켜고 끈다.
    var onClockNeeded: ((Bool) -> Void)?
    /// 단계가 실행될 때마다(시험·진단용).
    var onStep: ((PetTransitionStep) -> Void)?
    /// 열기가 새로 시작되기 직전(첫 단계 전). 펫 기준 목표 프레임을 창에 정한다. 변형이 도는 중에 되돌려 여는 경우에는 부르지 않는다.
    var onWillOpen: (() -> Void)?
    /// 여닫기가 끝났다(열림 여부).
    var onSettled: ((Bool) -> Void)?

    private var running: (opening: Bool, start: TimeInterval, from: CGFloat)?
    /// 변형이 끝난 뒤 이어서 실행할 단계.
    private var tail: [PetTransitionStep] = []
    private(set) var progress: CGFloat = 0
    private var hasImage = false

    init(host: PetTerminalHost, stage: PetGenieStage, clock: @escaping () -> TimeInterval, reducedMotion: @escaping () -> Bool) {
        self.host = host
        self.stage = stage
        self.clock = clock
        self.reducedMotion = reducedMotion
    }

    /// 변형이 도는 중인가.
    var isAnimating: Bool { running != nil }
    /// 열려 있거나 열리는 중이다.
    var isOpenOrOpening: Bool { running?.opening ?? host.isVisible }

    func toggle() { isOpenOrOpening ? close() : open() }
    func open() { go(opening: true) }
    func close() { go(opening: false) }

    private func go(opening: Bool) {
        if let running, running.opening == opening { return }
        if running == nil, host.isVisible == opening { return }
        let continuing = running != nil && hasImage
        if opening, !continuing { onWillOpen?() }
        let from: CGFloat = continuing ? progress : (opening ? 0 : 1)
        var steps = PetTransitionPlan.steps(opening: opening, reducedMotion: reducedMotion(), continuing: continuing)[...]
        running = nil
        var image: NSImage?
        while let step = steps.first {
            steps = steps.dropFirst()
            onStep?(step)
            switch step {
            case .capture:
                image = host.captureImage()
                // 그림을 못 찍으면(창 크기 0 등) 변형 없이 바로 보이거나 숨긴다.
                if image == nil { steps = PetTransitionPlan.steps(opening: opening, reducedMotion: true)[...] }
            case .showGenie:
                guard let image else { continue }
                stage.begin(image: image, terminalFrame: host.frame)
                hasImage = true
                progress = from
                stage.render(progress: from)
            case .animate:
                running = (opening, clock(), from)
                tail = Array(steps)
                onClockNeeded?(true)
                return
            case .hideTerminal, .showTerminal, .hideGenie:
                perform(step)
            }
        }
        onSettled?(opening)
    }

    private func perform(_ step: PetTransitionStep) {
        switch step {
        case .hideTerminal: host.hide()
        case .showTerminal: host.show(makeKey: true)
        case .hideGenie: stage.end(); hasImage = false
        default: break
        }
    }

    /// 시계가 부른다. 시간으로 진행도를 구해 그리고, 끝나면 남은 단계를 실행한다.
    func tick() {
        guard let current = running else { return }
        let fraction = CGFloat(min(1, max(0, (clock() - current.start) / GenieMotion.genieDuration)))
        progress = GenieMotion.genieProgress(from: current.from, opening: current.opening, fraction: fraction)
        stage.render(progress: progress)
        guard fraction >= 1 else { return }
        running = nil
        onClockNeeded?(false)
        let rest = tail
        tail = []
        for step in rest {
            onStep?(step)
            perform(step)
        }
        onSettled?(current.opening)
    }
}
