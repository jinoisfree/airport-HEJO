// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetTransitionClock.swift).
// 변경: 진단용 계측 호출을 뺐고, macOS 14 미만용 CVDisplayLink 경로를 없앴다(앱 최소 버전이 14). 화면 디스플레이 링크가 없으면 60Hz 타이머로 대신한다.
import AppKit
import QuartzCore

/// 여닫기 나타남·사라짐 한 번을 구동한다(hejo-v1-1: 지니 변형 대신 창 자체의 0.16초 움직임). 소유자가 되돌릴 때나 끝날 때 시계를 바꾼다.
@MainActor
final class PetTransitionClock {
    private var tick: (PetTransitionClock) -> Void
    private var displayLink: CADisplayLink?
    private var screenObserver: NSObjectProtocol?
    private var fallback: Timer?
    private var active = false
    private(set) var route = ""

    init(tick: @escaping (PetTransitionClock) -> Void) {
        self.tick = tick
    }

    /// 틱 동작을 나중에 연결한다(소유자가 자기 자신을 먼저 만든 뒤 잇는다).
    func replaceTick(_ tick: @escaping (PetTransitionClock) -> Void) { self.tick = tick }

    func start(for panel: NSWindow) {
        guard !active else { return }
        active = true
        if let screen = panel.screen { startDisplayLink(on: screen) } else { startFallback() }
        screenObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification,
                                                                object: panel, queue: .main) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, self.active, self.fallback == nil else { return }
                self.stopDisplay()
                if let screen = panel.screen { self.startDisplayLink(on: screen) } else { self.startFallback() }
            }
        }
    }

    func fire() {
        guard active else { return }
        tick(self)
    }

    func stop() {
        active = false
        stopDisplay()
        fallback?.invalidate()
        fallback = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    private func stopDisplay() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func startFallback() {
        stopDisplay()
        route = "timer_fallback"
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        fallback = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func startDisplayLink(on screen: NSScreen) {
        // 펫 창이 잠깐 숨겨져도 화면이 계속 틱을 준다.
        let target = DisplayTarget(self)
        let link = screen.displayLink(target: target, selector: #selector(DisplayTarget.update(_:)))
        displayLink = link
        route = "screen_display_link"
        link.add(to: .main, forMode: .common)
    }

    private final class DisplayTarget: NSObject {
        weak var clock: PetTransitionClock?
        init(_ clock: PetTransitionClock) { self.clock = clock }
        @MainActor @objc func update(_ link: CADisplayLink) {
            guard let clock, clock.route == "screen_display_link" else { return }
            clock.fire()
        }
    }
}
