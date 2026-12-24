// 측정 시험. 펫에서 터미널 창을 열고 닫을 때의 지연(first·shown·ready)과 버벅임(gap)을 잰다.
// 환경 변수 `HEJO_PET_TIMING=1`일 때만 돈다(평소 C6에서는 건너뛴다):
//   HEJO_PET_TIMING=1 swift test --package-path apps/macos/HejoApp --filter PetOpenTimingTests
// 환경: 실제 키체인·서버·트랙패드를 쓰지 않는다. `PetDockRealWindowTests`처럼 진짜 `TerminalWindowController`(NSPanel)와 진짜 `PetController`를 띄우고,
// 인증 정보는 메모리 대역, 서버는 `MockHejoServer`(프로젝트 3개, 주제 1개, 메시지 30개)다. 설정은 임시 `UserDefaults`다.
// 입력 경로 4개(시작점 t0 = 처리 함수에 들어간 시각): ① 펫 클릭 = `PetView.mouseUp`, ② 세 손가락 탭 = `ThreeTapController.tapped`,
// ③ 메뉴 막대 = `AppDelegate.menuCommand`(→ `AppDelegate.toggleTerminal`), ④ 전역 단축키 = 단축키 처리 함수(`GeneralSettingsModel`이 등록한 처리 함수).
// 경로마다 열기 10회 + 닫기 10회. 회차 사이에는 전환이 끝나기를 기다린다. 측정 전에 판정에 넣지 않는 예열 열기·닫기를 한 번 한다(값은 참고로 찍는다).
// 판정(시험이 스스로 한다, 하나라도 미달이면 `#expect` 실패): 경로 4개 × 열기·닫기 = 8묶음 각각에서
//   (가) 표본 10회가 모두 있고 first·gap(열기는 ready도)이 빠진 회차 0 — 빠진 값을 걸러 내고 중앙값을 내지 않는다(빠지면 그 묶음은 미달),
//   (나) 시간 초과 0회, (다) first 중앙값 ≤34ms, (라) 열기 ready 중앙값 ≤180ms, (마) gap ≤34ms인 회차 9회 이상.
// 진단용 환경 변수: `HEJO_PET_TIMING_DEBUG=1`(회차마다 프레임 간격), `HEJO_PET_TIMING_PATHS=menu,click`(경로 고르기), `HEJO_PET_TIMING_RUNS=n`(회차 수).
// 경로나 회차를 줄이면 8묶음 × 10회가 채워지지 않으므로 판정은 실패한다(진단 전용).
// 기록:
//   first = t0 뒤 전환 덮개(펫·터미널 패널이 아닌 보이는 창)나 실제 창의 변화가 처음 화면에 그려진 프레임(디스플레이 링크 틱)의 시각.
//   shown = 열기: 실제 터미널 패널이 화면에 나온 틱. 닫기: 실제 터미널 패널이 화면에서 빠진 틱.
//   ready(열기만) = 터미널 패널이 보이고 키 창인 틱에서 앱 이벤트 대기열로 넣은 시험용 키 입력(왼쪽 화살표, 글자를 바꾸지 않음)을 앱 이벤트 고리가
//     꺼내 키 창의 첫 응답자(보통 제품 입력창 `ComposerNSTextView`)에게 보내고(`NSApp.sendEvent`) 처리를 마친 시각. 첫 응답자가 입력 뷰가 아니면
//     시험용 탐침 뷰를 첫 응답자로 둔다. 처리한 첫 응답자 종류를 끝에 찍는다.
//   gap = t0 직전 틱부터 전환이 끝난 프레임의 틱(흐름의 마지막 단계와 펫 뒤처리 `onSettled`가 끝난 틱, 열기는 ready 처리 틱도 포함)까지
//     연속 틱 사이 간격의 최댓값(메인 스레드가 막히면 커진다). 끝난 틱 바로 다음 간격은 `post(참고)`로 따로 찍는다(판정에 넣지 않는다).
import AppKit
import Foundation
import HejoCore
import QuartzCore
import Testing
@testable import HejoApp

private let timingEnabled = ProcessInfo.processInfo.environment["HEJO_PET_TIMING"] == "1"


/// 세 손가락 탭 리더 대역(트랙패드를 열지 않는다).
private final class TimingTapReader: ThreeTapReading {
    var onHealth: ((ThreeTapHealth) -> Void)?
    var onTap: (() -> Void)?
    func start() {}
    func stop() {}
    func reconnect() {}
}

/// 디스플레이 링크 틱마다 시각을 남기고 관찰 함수를 부른다.
@MainActor private final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private(set) var ticks: [CFTimeInterval] = []
    var onTick: ((CFTimeInterval) -> Void)?

    func start(on screen: NSScreen) {
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc nonisolated func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        MainActor.assumeIsolated {
            ticks.append(now)
            onTick?(now)
        }
    }
}

/// 창에 첫 응답자로 쓸 입력 뷰가 없을 때만 쓰는 시험용 첫 응답자(보통은 제품의 입력창이 첫 응답자다).
private final class KeyProbe: NSView {
    var handled: CFTimeInterval?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { handled = CACurrentMediaTime() }
}

/// 시험용 키 입력: 왼쪽 화살표(글자를 바꾸지 않는다). 입력창이 첫 응답자면 커서 이동으로 처리된다.
private let probeKeyCode: UInt16 = 123

private struct Sample {
    var first: Double?
    var shown: Double?
    var ready: Double?
    /// 연속 틱 간격이 하나도 없으면 `nil`(빠진 값).
    var gap: Double?
    /// 전환이 끝난 틱 바로 다음 간격(참고용. gap에는 넣지 않는다).
    var post: Double?
    var timedOut = false
}

private enum Path: String, CaseIterable { case click, threeTap, menu, hotKey }

@MainActor private final class TimingRig {
    let suite = TestDefaults.name("pet-timing")
    let defaults: UserDefaults
    let settings: PetSettings
    let server = MockHejoServer()
    let terminal: TerminalWindowController
    let pet: PetController
    let threeTap: ThreeTapController
    let app = AppDelegate()
    let settingsDefaults: (UserDefaults, () -> Void)
    let settingsRig: SettingsRig
    let general: GeneralSettingsModel
    let meter = FrameMeter()
    let probe = KeyProbe(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    /// 앱 이벤트 고리가 시험용 키 입력을 첫 응답자에게 보내고(`NSApp.sendEvent`) 돌아온 시각과 그때의 첫 응답자 종류.
    private(set) var keyHandled: CFTimeInterval?
    private(set) var responders: [String: Int] = [:]

    init?() throws {
        guard let screen = NSScreen.main, screen.visibleFrame.width >= 1400, screen.visibleFrame.height >= 900 else { return nil }
        _ = NSApplication.shared
        defaults = UserDefaults(suiteName: suite)!
        settings = PetSettings(defaults: defaults)
        settings.terminalSize = CGSize(width: 1280, height: 768)
        Self.install(server)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let dependencies = TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: { "http://127.0.0.1:9119" })
        terminal = TerminalWindowController(dependencies: dependencies.memoryPhotos(), sizeSettings: settings, startsModel: true)
        terminal.coverage = { _ in false }               // 다른 앱 창이 덮고 있으면 닫기 회차가 '앞으로 가져오기'로 바뀐다
        let reader = TimingTapReader()
        var clock: TimeInterval = 1000
        threeTap = ThreeTapController(settings: settings, live: false, reader: reader, now: {
            clock += 1                                   // 탭 사이 최소 간격(0.4초)에 걸리지 않게 호출마다 1초씩 흐른다
            return clock
        })
        threeTap.receive(.ready)
        pet = try PetController(host: terminal, source: terminal.model, actions: TerminalModelPetActions(model: terminal.model),
                                settings: settings, atlas: sharedPetAtlas, threeTap: threeTap)
        terminal.onCloseRequested = { [weak pet] in pet?.closeTerminal() }
        pet.pet.animationsAllowed = false
        pet.show()
        pet.placePet(at: PetLayout.defaultOrigin(visible: screen.visibleFrame, scale: pet.pet.petScale))
        app.attachForTesting(terminal: terminal, pet: pet)
        settingsDefaults = makeDefaults()
        settingsRig = SettingsRig(defaults: settingsDefaults.0)
        let app = self.app
        general = settingsRig.general(toggle: { app.toggleTerminal() })
        general.setHotKeyEnabled(true)
        terminal.panel.contentView?.addSubview(probe)
        meter.start(on: screen)
    }

    /// 프로젝트 3개, 주제 1개, 메시지 30개.
    static func install(_ server: MockHejoServer) {
        Fixture.installStandard(server)
        let projects = [Fixture.project("proj_a", "랜딩 페이지", topics: 1), Fixture.project("proj_b", "가계부 자동화", topics: 0),
                        Fixture.project("proj_c", "블로그 연재", topics: 0)]
        server.plugin("GET", "/projects", .ok(Fixture.page(projects)))
        server.plugin("GET", "/projects/proj_a/topics",
                      .ok(Fixture.page([Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING")], counts: #"{"all":1,"active":1,"done":0}"#)))
        server.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page([], counts: #"{"all":0,"active":0,"done":0}"#)))
        server.plugin("GET", "/projects/proj_c/topics", .ok(Fixture.page([], counts: #"{"all":0,"active":0,"done":0}"#)))
        let line = "랜딩 페이지 헤드라인 후보를 비교하고 표로 정리했습니다. 각 후보의 길이와 어조, 핵심 단어를 함께 적어 두었어요."
        let messages = (1...30).map { seq in
            seq % 2 == 1
                ? Fixture.message("msg_\(seq)", seq: seq, user: true, text: "질문 \(seq): 헤드라인 후보를 더 보여 주세요.")
                : Fixture.message("msg_\(seq)", seq: seq, text: "답 \(seq): \(line) \(line)", activities: [
                    Fixture.activity("act_\(seq)", name: "web_search", context: "경쟁 사이트 비교"),
                ])
        }
        server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page(messages)))
    }

    func waitReady() async -> Bool {
        let model = terminal.model
        return await waitUntil {
            model.selectedTopicID != nil && model.messages.hasLoadedInitialPage && model.topics.hasLoadedInitialPage && model.eventStream == .live
        }
    }

    func cleanUp() {
        meter.stop()
        general.setHotKeyEnabled(false)
        pet.tearDown()
        terminal.hide()
        probe.removeFromSuperview()
        TestDefaults.remove(suite)
        settingsDefaults.1()
    }

    /// 앱 이벤트 대기열을 돌린다(실제 앱의 이벤트 고리와 같이 타이머·디스플레이 링크·메인 큐·게시한 이벤트가 처리된다).
    func pump(seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < deadline, !done() {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.002), inMode: .default, dequeue: true) {
                let isProbeKey = event.type == .keyDown && event.keyCode == probeKeyCode && event.windowNumber == terminal.panel.windowNumber
                let responder = isProbeKey ? terminal.panel.firstResponder : nil
                NSApp.sendEvent(event)
                if isProbeKey, keyHandled == nil, NSApp.keyWindow === terminal.panel {
                    keyHandled = probe.handled ?? CACurrentMediaTime()
                    let name = responder.map { String(describing: type(of: $0)) } ?? "nil"
                    responders[name, default: 0] += 1
                }
            }
        }
    }

    /// 펫·터미널 패널이 아닌 보이는 창(전환 덮개).
    var overlayVisible: Bool {
        NSApp.windows.contains { $0.isVisible && $0 !== pet.panel && $0 !== terminal.panel && $0.alphaValue > 0 }
    }

    var settled: Bool { !pet.flow.isAnimating && !overlayVisible }

    private func petClickEvent(_ type: NSEvent.EventType) -> NSEvent? {
        let center = PetLayout.visibleSprite(in: pet.pet.spriteRect)
        let candidates = [CGPoint(x: center.midX, y: center.midY), CGPoint(x: center.midX, y: center.midY + 20), CGPoint(x: center.midX, y: center.midY - 20),
                          CGPoint(x: center.midX - 20, y: center.midY), CGPoint(x: center.midX + 20, y: center.midY)]
        guard let point = candidates.first(where: { pet.pet.spriteContains($0) }) else { return nil }
        let screenPoint = pet.panel.convertPoint(toScreen: point)
        pet.pet.pointerLocation = { screenPoint }
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: pet.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    }

    /// 경로의 처리 함수를 직접 부르는 동작을 만든다(준비 동작은 여기서 미리 한다. 반환한 동작만 t0 뒤에 부른다).
    func trigger(_ path: Path) -> () -> Void {
        switch path {
        case .click:
            guard let down = petClickEvent(.leftMouseDown), let up = petClickEvent(.leftMouseUp) else {
                Issue.record("펫 몸통의 누를 자리를 찾지 못했다"); return {}
            }
            pet.pet.mouseDown(with: down)
            return { [pet] in pet.pet.mouseUp(with: up) }
        case .threeTap:
            return { [threeTap] in threeTap.tapped() }
        case .menu:
            let item = NSMenuItem(title: MenuBarCommand.toggleTerminal.title, action: nil, keyEquivalent: "")
            item.representedObject = MenuBarCommand.toggleTerminal.rawValue
            return { [app] in app.menuCommand(item) }
        case .hotKey:
            return { [settingsRig] in settingsRig.hotKey.press() }
        }
    }

    /// 한 번 열거나 닫고 시각을 잰다.
    func measure(opening: Bool, path: Path) -> Sample {
        // 준비 동작(펫 클릭의 누름 등)은 t0 전에 하고, 그 뒤 틱이 고르게 돌게 기다린 다음 시작한다(준비 비용이 gap에 섞이지 않게).
        let action = trigger(path)
        pump(seconds: 0.15)
        let before = meter.ticks.last ?? CACurrentMediaTime()
        let startIndex = meter.ticks.count
        var first: CFTimeInterval?, shown: CFTimeInterval?, keyPosted = false, ended: CFTimeInterval?
        probe.handled = nil
        keyHandled = nil
        let panel = terminal.panel
        // 전환이 끝난 시각: 흐름이 마지막 단계와 펫 뒤처리(`onSettled`)를 마친 때.
        var settledAt: CFTimeInterval?
        let priorSettled = pet.flow.onSettled
        pet.flow.onSettled = { opened in priorSettled?(opened); settledAt = CACurrentMediaTime() }
        defer { pet.flow.onSettled = priorSettled }
        meter.onTick = { [unowned self] now in
            if first == nil {
                let changed = opening
                    ? panel.isVisible || overlayVisible
                    : !panel.isVisible || overlayVisible || panel.alphaValue < 0.999
                if changed { first = now }
            }
            if shown == nil, panel.isVisible == opening { shown = now }
            if opening, !keyPosted, panel.isVisible, panel.isKeyWindow {
                // 제품의 첫 응답자(입력창)를 그대로 둔다. 키 입력을 받을 뷰가 없을 때만 시험용 탐침을 첫 응답자로 둔다.
                if panel.firstResponder == nil || panel.firstResponder === panel || panel.firstResponder === panel.contentView {
                    panel.makeFirstResponder(probe)
                }
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil, characters: "\u{F702}",
                                           charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: probeKeyCode)
                if let key { NSApp.postEvent(key, atStart: false); keyPosted = true }
            }
            if ended == nil, settled, panel.isVisible == opening, !opening || keyHandled != nil { ended = now }
        }
        let t0 = CACurrentMediaTime()
        action()
        let handlerEnd = CACurrentMediaTime()
        pump(seconds: 3) { ended != nil }
        pump(seconds: 0.05)
        meter.onTick = nil
        // gap 구간: t0 직전 틱부터 전환이 끝난 프레임의 틱까지(같은 디스플레이 링크 묶음에서 끝난 단계와 같은 틱, 4ms 허용).
        // 그 뒤 프레임(창이 이미 사라진 뒤 입력기 비활성화 등)은 `post`로 따로 찍는다.
        let endTime = max(settledAt ?? .infinity, opening ? (keyHandled ?? .infinity) : -.infinity)
        let endIndex = endTime.isFinite ? (meter.ticks.lastIndex { $0 <= endTime + 0.004 } ?? (meter.ticks.count - 1)) : (meter.ticks.count - 1)
        var series = [before]
        if startIndex <= endIndex { series += meter.ticks[startIndex...endIndex] }
        let intervals = zip(series.dropFirst(), series).map { $0 - $1 }
        let gap = intervals.max()
        let post = endIndex + 1 < meter.ticks.count ? (meter.ticks[endIndex + 1] - meter.ticks[endIndex]) * 1000 : nil
        if ProcessInfo.processInfo.environment["HEJO_PET_TIMING_DEBUG"] == "1" {
            print("[pet-timing-debug] \(path.rawValue) \(opening ? "open" : "close") handler_ms: " + String(format: "%.1f", (handlerEnd - t0) * 1000) + " intervals_ms: " + intervals.map { String(format: "%.1f", $0 * 1000) }.joined(separator: " "))
        }
        func ms(_ t: CFTimeInterval?) -> Double? { t.map { ($0 - t0) * 1000 } }
        return Sample(first: ms(first), shown: ms(shown), ready: opening ? ms(keyHandled) : nil, gap: gap.map { $0 * 1000 }, post: post, timedOut: ended == nil || settledAt == nil)
    }

    /// 다음 회차 전에 전환과 뒤처리가 끝나기를 기다린다.
    func rest() {
        pump(seconds: 3) { settled }
        pump(seconds: 0.25)
    }
}

private func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

private func format(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "-" }

/// 판정 기준(고정값).
private enum TimingLimit {
    static let runs = 10
    static let firstMedian = 34.0
    static let readyMedian = 180.0
    static let gap = 34.0
    static let gapPassRuns = 9
}

/// 한 묶음(경로 × 열기/닫기)의 판정. 미달 항목마다 '항목: 값' 한 줄을 돌려준다(빈 배열이면 통과).
/// 빠진 값이 있으면 그 항목의 중앙값을 내지 않고 미달로 센다.
private func judge(opening: Bool, samples: [Sample]) -> [String] {
    var failures: [String] = []
    if samples.count != TimingLimit.runs { failures.append("표본 수: \(samples.count)/\(TimingLimit.runs)") }
    let timeouts = samples.filter(\.timedOut).count
    if timeouts > 0 { failures.append("시간 초과: \(timeouts)회") }
    func complete(_ name: String, _ values: [Double?]) -> [Double]? {
        let missing = values.filter { $0 == nil }.count
        if missing > 0 { failures.append("\(name) 빠진 회차: \(missing)회"); return nil }
        return values.compactMap { $0 }
    }
    if let first = complete("first", samples.map(\.first)), let m = median(first), m > TimingLimit.firstMedian {
        failures.append("first 중앙값: \(format(m))ms > \(Int(TimingLimit.firstMedian))ms")
    }
    if opening, let ready = complete("ready", samples.map(\.ready)), let m = median(ready), m > TimingLimit.readyMedian {
        failures.append("ready 중앙값: \(format(m))ms > \(Int(TimingLimit.readyMedian))ms")
    }
    if let gaps = complete("gap", samples.map(\.gap)) {
        let passing = gaps.filter { $0 <= TimingLimit.gap }.count
        if passing < TimingLimit.gapPassRuns {
            failures.append("gap≤\(Int(TimingLimit.gap))ms 회차: \(passing)/\(samples.count) (값 \(gaps.map { format($0) }.joined(separator: " ")))")
        }
    }
    return failures
}

@Suite(.serialized) @MainActor struct PetOpenTimingTests {
    static let runs = TimingLimit.runs

    @Test(.enabled(if: timingEnabled, "HEJO_PET_TIMING=1일 때만 잰다"))
    func pet_openCloseTiming() async throws {
        guard let rig = try TimingRig() else {
            // 측정을 켰는데 잴 수 없으면 통과로 세지 않는다.
            Issue.record("화면이 없거나 보이는 영역이 1400×900보다 작아 잴 수 없다")
            return
        }
        defer { rig.cleanUp() }
        let ready = await rig.waitReady()
        #expect(ready, "모의 서버 연결과 첫 목록이 준비되지 않았다")
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let refresh = NSScreen.main.map { $0.maximumFramesPerSecond } ?? 0
        print("[pet-timing] reduceMotion=\(reduced) screenMaxFPS=\(refresh) runs=\(Self.runs) messages=\(rig.terminal.model.messages.items.count)")

        // 예열(판정에 넣지 않는다): 앱을 켠 뒤 첫 열기의 첫 배치·첫 그리기 비용을 한 번 치른다. 값은 참고로 찍는다.
        let warmOpen = rig.measure(opening: true, path: .menu); rig.rest()
        let warmClose = rig.measure(opening: false, path: .menu); rig.rest()
        print("[pet-timing] warmup(판정 제외) menu open first/shown/ready/gap_ms: \(format(warmOpen.first)) \(format(warmOpen.shown)) \(format(warmOpen.ready)) \(format(warmOpen.gap))"
              + " | close first/shown/gap_ms: \(format(warmClose.first)) \(format(warmClose.shown)) \(format(warmClose.gap))")

        var verdicts: [String] = []
        var groups = 0
        let only = ProcessInfo.processInfo.environment["HEJO_PET_TIMING_PATHS"].map { $0.split(separator: ",").map(String.init) }
        for path in Path.allCases where only?.contains(path.rawValue) ?? true {
            var opens: [Sample] = [], closes: [Sample] = []
            let runs = ProcessInfo.processInfo.environment["HEJO_PET_TIMING_RUNS"].flatMap(Int.init) ?? Self.runs
            for _ in 0..<runs {
                #expect(!rig.terminal.isVisible)
                opens.append(rig.measure(opening: true, path: path)); rig.rest()
                #expect(rig.terminal.isVisible)
                closes.append(rig.measure(opening: false, path: path)); rig.rest()
            }
            for (direction, samples) in [("open", opens), ("close", closes)] {
                groups += 1
                var metrics: [(String, [Double?])] = [("first", samples.map(\.first)), ("shown", samples.map(\.shown))]
                if direction == "open" { metrics.append(("ready", samples.map(\.ready))) }
                metrics.append(("gap", samples.map(\.gap)))
                metrics.append(("post(참고)", samples.map(\.post)))
                for (name, values) in metrics {
                    // 중앙값은 값이 모두 있을 때만 낸다(빠진 값을 걸러 내지 않는다).
                    let complete = values.allSatisfy { $0 != nil } ? median(values.compactMap { $0 }) : nil
                    let line = values.map(format).joined(separator: " ")
                    print("[pet-timing] \(path.rawValue) \(direction) \(name)_ms: \(line) | median \(complete.map { format($0) } ?? "- (빠진 값 있음)")")
                }
                let failures = judge(opening: direction == "open", samples: samples)
                let timeouts = samples.filter(\.timedOut).count
                let gapPass = samples.compactMap(\.gap).filter { $0 <= TimingLimit.gap }.count
                verdicts.append("[pet-timing] VERDICT \(path.rawValue) \(direction): \(failures.isEmpty ? "PASS" : "FAIL") "
                                + "(gap≤34 \(gapPass)/\(samples.count), timeouts \(timeouts))"
                                + (failures.isEmpty ? "" : " — " + failures.joined(separator: "; ")))
                #expect(failures.isEmpty, "묶음 \(path.rawValue) \(direction) 미달 — \(failures.joined(separator: "; "))")
            }
        }
        #expect(groups == Path.allCases.count * 2, "판정 묶음이 8개가 아니다: \(groups)개(경로를 골라 돌린 진단 실행)")
        print("[pet-timing] ready 키 입력을 처리한 첫 응답자: " + rig.responders.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", "))
        for verdict in verdicts { print(verdict) }
        print("[pet-timing] OVERALL \(verdicts.allSatisfy { $0.contains(": PASS ") } && groups == 8 ? "PASS" : "FAIL")")
    }
}

/// 판정 함수 자체의 시험(측정 없이 평소 C6에서도 돈다).
@Suite struct PetOpenTimingJudgeTests {
    private func samples(first: Double? = 10, ready: Double? = 100, gap: Double? = 17, count: Int = 10) -> [Sample] {
        (0..<count).map { _ in Sample(first: first, shown: first, ready: ready, gap: gap, post: nil) }
    }

    @Test func completeGoodGroupPasses() {
        #expect(judge(opening: true, samples: samples()).isEmpty)
        #expect(judge(opening: false, samples: samples(ready: nil)).isEmpty)       // 닫기는 ready를 보지 않는다
    }

    // 규칙: 빠진 값은 걸러 내지 않는다. 한 회차라도 first·gap(열기는 ready)이 없으면 그 묶음은 미달이다.
    @Test func missingValuesFailTheGroup() {
        for (field, opening) in [("first", true), ("ready", true), ("gap", false)] {
            var list = samples()
            switch field {
            case "first": list[3].first = nil
            case "ready": list[3].ready = nil
            default: list[3].gap = nil
            }
            #expect(judge(opening: opening, samples: list).contains { $0.hasPrefix("\(field) 빠진 회차") })
        }
    }

    @Test func thresholdsAndCountsAreEnforced() {
        #expect(!judge(opening: true, samples: samples(count: 9)).isEmpty)                 // 표본 9회
        var timed = samples(); timed[0].timedOut = true
        #expect(!judge(opening: true, samples: timed).isEmpty)                             // 시간 초과 1회
        #expect(!judge(opening: false, samples: samples(first: 34.5)).isEmpty)              // first 중앙값 34 초과
        #expect(judge(opening: false, samples: samples(first: 34)).isEmpty)                 // 34 이하는 통과
        #expect(!judge(opening: true, samples: samples(ready: 181)).isEmpty)                // ready 중앙값 180 초과
        var gaps = samples(); gaps[0].gap = 50; gaps[1].gap = 40
        #expect(!judge(opening: true, samples: gaps).isEmpty)                               // gap 8/10
        gaps[1].gap = 34
        #expect(judge(opening: true, samples: gaps).isEmpty)                                // gap 9/10
    }
}
