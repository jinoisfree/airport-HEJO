// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 setExpanded·stepTransition 단계 순서).
// 변경: 대화창 대신 터미널 창 전체를 펼치고 접는다.
// 10단계 추가 2(갈래 E): 열기가 새로 시작될 때만 `onWillOpen`을 먼저 불러 목표 프레임(펫 기준 배치)을 창에 정해 둔다.
// 창 그림을 찍지 않는다(찍기가 메인 스레드를 300ms 넘게 막아 입력 뒤 첫 화면과 실제 창이 늦었다, 측정: `PetOpenTimingTests`). 실제 창 자체가 바로 나타나며, 0.16초 동안 투명에서 불투명으로,
// 펫 쪽을 중심으로 살짝 작은 크기에서 제 크기로 바뀐다(`PetWindowMotion`). 닫을 때는 거꾸로 사라진 뒤 창을 숨긴다.
// 열 때는 입력을 받은 프레임에 창을 먼저 보이고 키 창 만들기(입력기 켜기)는 다음 프레임으로 미뤄 첫 프레임이 늦지 않게 한다.
// 도중에 반대로 누르면 지금 모양에서 방향만 바꾼다(`continuing`). 동작 줄이기에서는 움직임 없이 바로 보이거나(키 창으로) 숨긴다.
// 가려졌거나 최소화된 창은 새로 여는 것이 아니라 그 자리 그대로 앞으로 가져온다(효과도 자리 계산도 없다).
import AppKit

/// 여닫기 한 번이 거치는 단계.
enum PetTransitionStep: Equatable {
    /// 창을 보이기 전에 시작 모양(투명, 펫 쪽으로 살짝 작음)을 입힌다.
    case prepare
    /// 실제 터미널 창을 보인다(키 창으로).
    case showTerminal
    /// 나타남·사라짐을 돌린다(0.16초).
    case animate
    /// 실제 터미널 창을 숨긴다.
    case hideTerminal
    /// 창 모양을 제 모양(불투명, 원래 크기)으로 되돌린다.
    case finish
}

enum PetTransitionPlan {
    /// - Parameters:
    ///   - continuing: 나타남·사라짐이 도는 중에 반대로 눌렀다(창이 이미 보이고 모양이 중간이다).
    static func steps(opening: Bool, reducedMotion: Bool, continuing: Bool = false) -> [PetTransitionStep] {
        if reducedMotion {
            let step: PetTransitionStep = opening ? .showTerminal : .hideTerminal
            return continuing ? [step, .finish] : [step]
        }
        switch (opening, continuing) {
        case (true, false): return [.prepare, .showTerminal, .animate, .finish]
        case (true, true): return [.animate, .finish]
        case (false, _): return [.animate, .hideTerminal, .finish]
        }
    }
}

/// 펫과 터미널 창을 잇는 여닫기 흐름. 세 손가락 탭이 꺼져 있어도 클릭·메뉴로 그대로 동작한다.
@MainActor
final class PetTerminalFlow {
    private let host: PetTerminalHost
    private let clock: () -> TimeInterval
    /// 동작 줄이기(켜져 있으면 움직임 없이 바로 보이거나 숨긴다). 컨트롤러가 자기 설정 읽기로 바꿔 끼운다.
    var reducedMotion: () -> Bool
    /// 창이 커져 나오고 줄어 들어가는 기준점(화면 좌표, 보통 펫 몸통 가운데). 없으면 창 가운데.
    var anchor: () -> CGPoint? = { nil }
    /// 나타남·사라짐이 도는 동안만 시계(디스플레이 링크)를 켜고 끈다.
    var onClockNeeded: ((Bool) -> Void)?
    /// 단계가 실행될 때마다(시험·진단용).
    var onStep: ((PetTransitionStep) -> Void)?
    /// 열기가 새로 시작되기 직전(첫 단계 전). 펫 기준 목표 프레임을 창에 정한다. 도는 중에 되돌려 열거나 있던 창을 앞으로 가져올 때는 부르지 않는다.
    var onWillOpen: (() -> Void)?
    /// 닫기 시작과 동시에 표시 전환을 취소한다. 실제 창이 사라지는 시점까지 미루지 않는다.
    var onWillClose: (() -> Void)?
    /// 실제 창이 막 보였다(펫이 창보다 위에 뜨도록 높이를 다시 정한다).
    var onShown: (() -> Void)?
    /// 여닫기가 끝났다(열림 여부). 앞으로 가져온 뒤에도 부른다.
    var onSettled: ((Bool) -> Void)?

    private var running: (opening: Bool, start: TimeInterval, from: CGFloat)?
    /// 지금 `host.show`·`host.hide` 안에 있다(참이면 보이는 중). 이때 `running`은 비어 있을 수 있고 창 상태는 아직 옛 값이다.
    private var stepping: Bool?
    /// 창을 먼저 보이고 키 창 만들기는 다음 프레임으로 미뤘다(키 창이 되며 입력기를 켜는 일이 첫 프레임을 늦추지 않게).
    private var pendingKey = false
    /// 나타남·사라짐이 끝난 뒤 이어서 실행할 단계.
    private var tail: [PetTransitionStep] = []
    private(set) var progress: CGFloat = 0

    init(host: PetTerminalHost, clock: @escaping () -> TimeInterval, reducedMotion: @escaping () -> Bool) {
        self.host = host
        self.clock = clock
        self.reducedMotion = reducedMotion
    }

    /// 나타남·사라짐이 도는 중인가.
    var isAnimating: Bool { running != nil }
    /// 흐름이 창을 움직이는 중이라 곧 `onSettled`를 부른다. 그동안 바뀐 창 상태는 따로 정리하지 않는다.
    var isBusy: Bool { running != nil || stepping != nil }
    /// 화면에 열려 있거나 열리는 중이다(다른 앱 창에 가려져 있어도 참). 창의 수명을 볼 때 쓴다.
    var isOpenOrOpening: Bool { running?.opening ?? host.isVisible }
    /// 사용자가 창을 보고 있거나 곧 본다(맨 앞에 있거나 열리는 중). 가려졌거나 최소화돼 있으면 거짓이다. 펫·말풍선·붙이기가 쓴다.
    var isSeen: Bool { running?.opening ?? stepping ?? (host.windowState == .front) }

    /// 여닫는 중이면 방향만 바꾼다. 아니면 지금 창 상태를 새로 보고, 앞에 있는 창만 닫고 나머지는 앞에 보인다.
    func toggle() {
        guard stepping == nil else { return }
        if let running {
            running.opening ? close() : open()
            return
        }
        host.refreshWindowState()
        switch TerminalToggle.next(host.windowState, raiseFailed: host.raiseFailed) {
        case .show: present()
        case .hide: close()
        }
    }

    /// 창을 앞에 보인다. 이미 앞에 있거나 열리는 중이면 아무 일도 없다.
    func open() {
        guard stepping == nil else { return }
        if running == nil { host.refreshWindowState() }
        present()
    }

    func close() { go(opening: false) }

    private func present() {
        if running == nil, host.windowState == .covered || host.windowState == .minimized { raise() } else { go(opening: true) }
    }

    /// 가려졌거나 최소화된 창을 그 자리 그대로 앞으로 가져온다. 이미 있던 창이라 여는 효과와 `onWillOpen`(자리 정하기)을 거치지 않는다.
    private func raise() {
        host.applyAppearance(.identity)
        drive(opening: true) { host.show(makeKey: true) }
        guard host.isVisible else { finishHidden(); return }
        onShown?()
        onSettled?(true)
    }

    /// 창을 보이거나 숨기는 호출을 감싼다. 창 상태 알림이 이 안에서 바로 올 수 있어, 그동안의 방향을 `isSeen`·`isBusy`가 알게 한다.
    private func drive(opening: Bool, _ body: () -> Void) {
        stepping = opening
        defer { stepping = nil }
        body()
    }

    private func go(opening: Bool) {
        if let running, running.opening == opening { return }
        if running == nil, host.isVisible == opening { return }
        let continuing = running != nil
        if opening, !continuing { onWillOpen?() }
        if !opening { onWillClose?() }
        // 사라지는 중에 되돌려 열면 같은 창을 다음 프레임에 다시 키 창으로 만든다.
        pendingKey = opening && continuing && !reducedMotion()
        let from: CGFloat = continuing ? progress : (opening ? 0 : 1)
        if running != nil { onClockNeeded?(false) }
        running = nil
        tail = []
        var steps = PetTransitionPlan.steps(opening: opening, reducedMotion: reducedMotion(), continuing: continuing)[...]
        while let step = steps.first {
            steps = steps.dropFirst()
            onStep?(step)
            if step == .animate {
                // 입력 직후의 첫 프레임부터 변화가 보이도록 한 프레임만큼 앞서 시작해 지금 바로 그린다.
                let start = clock() - PetWindowMotion.leadIn
                running = (opening, start, from)
                tail = Array(steps)
                progress = from
                render(PetWindowMotion.progress(from: from, opening: opening, fraction: PetWindowMotion.fraction(elapsed: PetWindowMotion.leadIn)))
                onClockNeeded?(true)
                return
            }
            perform(step, from: from)
            if step == .showTerminal, !host.isVisible {
                // 화면이 사라져 열 수 없었다. 다음 프레임의 키 창 요청이 다시 열지 않게 한다.
                finishHidden()
                return
            }
        }
        onSettled?(opening)
    }

    private func perform(_ step: PetTransitionStep, from: CGFloat) {
        switch step {
        case .prepare: render(from)
        case .showTerminal:
            // 움직임이 있으면 이번 프레임에는 창만 보이고, 키 창은 다음 프레임(`tick`)에 만든다.
            let deferKey = !reducedMotion()
            drive(opening: true) { host.show(makeKey: !deferKey) }
            guard host.isVisible else { return }
            pendingKey = deferKey
            onShown?()
        case .hideTerminal: drive(opening: false) { host.hide() }
        case .finish: host.applyAppearance(.identity)
        case .animate: break
        }
    }

    private func render(_ value: CGFloat) {
        progress = value
        host.applyAppearance(PetWindowMotion.appearance(progress: value, anchor: anchor()))
    }

    private func finishHidden() {
        if running != nil { onClockNeeded?(false) }
        running = nil
        pendingKey = false
        progress = 0
        tail = []
        host.applyAppearance(.identity)
        onSettled?(false)
    }

    /// 시계가 부른다. 시간으로 진행도를 구해 그리고, 끝나면 남은 단계를 실행한다.
    func tick() {
        guard let current = running else { return }
        guard host.isVisible else { finishHidden(); return }
        if pendingKey {
            pendingKey = false
            if current.opening { host.show(makeKey: true) }
        }
        let fraction = PetWindowMotion.fraction(elapsed: clock() - current.start)
        render(PetWindowMotion.progress(from: current.from, opening: current.opening, fraction: fraction))
        guard fraction >= 1 else { return }
        running = nil
        onClockNeeded?(false)
        let rest = tail
        tail = []
        for step in rest {
            onStep?(step)
            perform(step, from: progress)
        }
        onSettled?(current.opening)
    }
}
