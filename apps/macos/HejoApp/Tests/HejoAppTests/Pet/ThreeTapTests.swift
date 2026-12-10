// 원본 ThreeTapTests(AT-HF-86)의 제스처·프레임 검사 기대값을 옮기고, 비공개 프레임워크 실패 때 '조용히 꺼짐'을 확인한다.
// 실제 트랙패드·MultitouchSupport는 열지 않는다(리더는 주입한 가짜이거나 로더가 실패하도록 주입한다).
import AppKit
import Foundation
import Testing
@testable import HejoApp

private final class FakeReader: ThreeTapReading, @unchecked Sendable {
    var onHealth: ((ThreeTapHealth) -> Void)?
    var onTap: (() -> Void)?
    var starts = 0, stops = 0, reconnects = 0
    /// start() 때 보낼 상태(없으면 보내지 않는다).
    var healthOnStart: ThreeTapHealth?
    func start() { starts += 1; if let healthOnStart { onHealth?(healthOnStart) } }
    func stop() { stops += 1 }
    func reconnect() { reconnects += 1 }
}

@Suite struct ThreeTapGestureTests {
    private func contacts(_ count: Int, drift: Double = 0) -> [TapContact] {
        (0..<count).map { TapContact(id: $0, x: 0.2 + Double($0) * 0.1 + drift, y: 0.5) }
    }
    private func gesture(_ samples: [(Double, Int, Double)]) -> [Bool] {
        var state = ThreeTapGesture()
        return samples.map { state.receive(contacts($0.1, drift: $0.2), at: $0.0) }
    }

    // 규칙: 0.3초 안에 손가락 셋이 닿았다 떨어지면 탭이다.
    @Test func threeFingerTap() { #expect(gesture([(0, 3, 0), (0.2, 0, 0)]).last == true) }
    // 규칙: 오래 누르면(0.4초) 탭이 아니다.
    @Test func longHoldRejected() { #expect(gesture([(0, 3, 0), (0.4, 0, 0)]).last == false) }
    // 규칙: 손가락이 넷이면 탭이 아니다.
    @Test func fourthFingerRejected() { #expect(gesture([(0, 3, 0), (0.1, 4, 0), (0.2, 0, 0)]).last == false) }
    // 규칙: 손가락이 둘이면 탭이 아니다.
    @Test func twoFingersRejected() { #expect(gesture([(0, 2, 0), (0.2, 0, 0)]).last == false) }
    // 규칙: 손가락이 0.04 넘게 움직이면 탭이 아니다.
    @Test func movingFingerRejected() { #expect(gesture([(0, 3, 0), (0.1, 3, 0.05), (0.2, 0, 0)]).last == false) }
    // 규칙: 탭 사이 최소 간격은 0.4초다(0.3초 간격의 둘째 탭은 버린다).
    @Test func cooldown() {
        let taps = gesture([(0, 3, 0), (0.1, 0, 0), (0.2, 3, 0), (0.3, 0, 0), (0.6, 3, 0), (0.7, 0, 0)])
        #expect(taps.filter { $0 }.count == 2)
        #expect(ThreeTapGesture.duration == 0.3 && ThreeTapGesture.movement == 0.04 && ThreeTapGesture.cooldown == 0.4)
    }
    // 규칙: 손가락이 시차를 두고 닿아도 최대 셋이면 탭이다.
    @Test func staggeredLanding() {
        var state = ThreeTapGesture()
        _ = state.receive(contacts(1), at: 0)
        _ = state.receive(contacts(2), at: 0.02)
        _ = state.receive(contacts(3), at: 0.04)
        _ = state.receive(contacts(2), at: 0.08)
        let tapped = state.receive([], at: 0.12)
        #expect(tapped)
    }
}

@Suite struct ThreeTapFrameTests {
    // 규칙: 잘못된 프레임이 30번 이어지면 실패로 본다(29번까지는 무시).
    @Test func thirtyInvalidFramesFail() {
        var frames = ThreeTapFrames()
        for n in 0..<29 { #expect(frames.receive(nil, count: -1, at: Double(n)) == .ignored) }
        #expect(frames.receive(nil, count: -1, at: 29) == .failed("접촉 프레임 검사: 개수"))
    }
    // 규칙: 올바른 프레임이 하나라도 오면 잘못된 프레임 연속이 끊긴다.
    @Test func validFrameResetsStreak() {
        var frames = ThreeTapFrames()
        for n in 0..<29 { _ = frames.receive(nil, count: -1, at: Double(n)) }
        _ = frames.receive([], count: 0, at: 29)
        #expect(frames.receive(nil, count: -1, at: 30) == .ignored)
    }
    // 규칙: 상태·좌표·중복 id 오류는 이유를 구별해 실패로 알린다.
    @Test func invalidFrameReasons() {
        let raw = (0..<3).map { ThreeTapContact(id: $0, state: 4, x: 0.2 + Double($0) * 0.1, y: 0.5) }
        let cases: [([ThreeTapContact], String)] = [
            ([ThreeTapContact(id: 0, state: 8, x: 0, y: 0)], "상태"),
            ([ThreeTapContact(id: 0, state: 4, x: 1.06, y: 0)], "좌표"),
            ([raw[0], raw[0]], "ID 중복"),
        ]
        for (bad, reason) in cases {
            var frames = ThreeTapFrames()
            for _ in 0..<29 { _ = frames.receive(bad, count: bad.count, at: 0) }
            #expect(frames.receive(bad, count: bad.count, at: 0) == .failed("접촉 프레임 검사: " + reason))
        }
    }
    // 규칙: 시계가 거꾸로 가면 탭을 취소하고 손을 뗄 때까지 기다린다.
    @Test func backwardsClockWaitsForRelease() {
        let raw = (0..<3).map { ThreeTapContact(id: $0, state: 4, x: 0.2 + Double($0) * 0.1, y: 0.5) }
        var frames = ThreeTapFrames()
        _ = frames.receive(raw, count: 3, at: 1)
        #expect(frames.receive(raw, count: 3, at: 0.1) == .ignored)
        #expect(frames.receive([], count: 0, at: 0.2) == .valid(tapped: false))
    }
    // 규칙: 터치 바(행이 10 미만)는 트랙패드가 아니다.
    @Test func touchBarIsNotATrackpad() {
        #expect(!ThreeTapReader.isTrackpad(rows: 9, columns: 20) && ThreeTapReader.isTrackpad(rows: 10, columns: 20))
        #expect(!ThreeTapReader.isTrackpad(rows: 20, columns: 0))
    }
    // 규칙: 같은 기기(같은 id)면 등록을 유지하고, 다른 기기로 바뀌면 다시 연결한다.
    @Test func deviceIdentityKeep() {
        let identity = [ThreeTapDeviceIdentity(pointer: 1, id: 10)]
        #expect(ThreeTapDeviceIdentity.keep(identity, [.init(pointer: 2, id: 10)], allRunning: true, cfEqual: false))
        #expect(!ThreeTapDeviceIdentity.keep(identity, [.init(pointer: 2, id: 20)], allRunning: true, cfEqual: false))
    }
}

@Suite @MainActor struct ThreeTapSilentFailureTests {
    private func settings() -> (PetSettings, () -> Void) {
        let name = "hejo.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        return (PetSettings(defaults: defaults), { defaults.removePersistentDomain(forName: name) })
    }

    // 규칙: 비공개 프레임워크를 못 열면(로더 실패) 상태가 실패가 되고 조용히 꺼진다. 알림 콜백은 아예 없다.
    @Test func missingFrameworkTurnsOffSilently() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = ThreeTapReader(loadLibrary: { nil })
        let controller = ThreeTapController(settings: settings, live: true, reader: reader)
        var taps = 0
        controller.onTap = { taps += 1 }
        controller.start()
        #expect(controller.health == .failed("dlopen"))
        #expect(controller.unavailable && !controller.isActive)
        controller.tapped()
        #expect(taps == 0)
        #expect(controller.enabled)                                   // 사용자 설정은 건드리지 않는다
        #expect(controller.statusText.contains("쓸 수 없어서 꺼져"))
    }

    // 규칙: 심볼을 못 찾으면(OS가 바뀌어 이름이 사라짐) 한 번만 실패로 알리고 꺼진다.
    @Test func missingSymbolTurnsOffSilently() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = ThreeTapReader(loadLibrary: { UnsafeMutableRawPointer(bitPattern: 1) }, resolveSymbol: { _, _ in nil })
        var reports: [ThreeTapHealth] = []
        let controller = ThreeTapController(settings: settings, live: true, reader: reader)
        controller.onChange = { reports.append(controller.health) }
        controller.start()
        #expect(controller.health == .failed("기호 없음: MTDeviceCreateList"))
        #expect(reports == [.failed("기호 없음: MTDeviceCreateList")])
        #expect(!controller.isActive)
    }

    // 규칙: 한 번 실패하면 다시 켜도 리더를 시작하지 않고(래치), 설정을 바꿔도 아무 일도 없다.
    @Test func failureLatchesAndSettingIsIgnored() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = FakeReader()
        reader.healthOnStart = .failed("접촉 프레임 검사: 개수")
        let controller = ThreeTapController(settings: settings, live: true, reader: reader)
        controller.start()
        #expect(controller.unavailable && reader.starts == 1 && reader.stops >= 1)
        controller.start()
        controller.setEnabled(false)
        controller.setEnabled(true)
        #expect(reader.starts == 1)
        #expect(settings.threeTapEnabled)                             // 실패 상태에서는 저장값을 바꾸지 않는다
        controller.receive(.ready)
        #expect(controller.unavailable)                               // 실패는 되돌아오지 않는다
    }

    // 규칙: 세 손가락 탭이 꺼져(실패) 있어도 펫 클릭·메뉴가 쓰는 터미널 여닫기(`PetTerminalFlow`)는 그대로 동작한다.
    @Test func failedThreeTapDoesNotAffectOpeningTheTerminal() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let controller = ThreeTapController(settings: settings, live: true, reader: ThreeTapReader(loadLibrary: { nil }))
        controller.start()
        #expect(controller.unavailable)
        let host = StubHost(), stage = StubStage()
        let flow = PetTerminalFlow(host: host, stage: stage, clock: { 0 }, reducedMotion: { true })
        flow.toggle()                                                 // 펫 클릭과 같은 길
        #expect(host.isVisible)
        flow.toggle()
        #expect(!host.isVisible)
    }

    // 규칙: 준비된(ready) 트랙패드에서만 탭을 인정하고, 탭 사이는 0.4초 이상 띄운다.
    @Test func tapRequiresReadyAndCooldown() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = FakeReader()
        var now = 10.0
        let controller = ThreeTapController(settings: settings, live: true, reader: reader, now: { now })
        var taps = 0
        controller.onTap = { taps += 1 }
        controller.start()
        controller.tapped()
        #expect(taps == 0)                                            // 아직 준비 전
        reader.onHealth?(.ready)
        controller.tapped(); #expect(taps == 1)
        now = 10.3; controller.tapped(); #expect(taps == 1)           // 쿨다운 안
        now = 10.4; controller.tapped(); #expect(taps == 2)
    }

    // 규칙: 설정에서 끄면 리더를 멈추고 탭을 무시하며, 켜면 다시 시작한다. 값은 UserDefaults에 남는다.
    @Test func settingTogglesReader() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = FakeReader()
        let controller = ThreeTapController(settings: settings, live: true, reader: reader)
        controller.start()
        reader.onHealth?(.ready)
        var taps = 0
        controller.onTap = { taps += 1 }
        controller.setEnabled(false)
        #expect(!settings.threeTapEnabled && reader.stops >= 1)
        controller.tapped(); #expect(taps == 0)
        controller.setEnabled(true)
        #expect(settings.threeTapEnabled && reader.starts == 2)
    }

    // 규칙: live가 꺼져 있으면(시험·미리보기) 리더를 시작하지 않는다.
    @Test func notLiveNeverStartsReader() {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = FakeReader()
        ThreeTapController(settings: settings, live: false, reader: reader).start()
        #expect(reader.starts == 0)
    }

    // 규칙: 깨어난 뒤에는 리더를 다시 연결한다.
    @Test func wakeReconnects() async {
        let (settings, cleanup) = settings(); defer { cleanup() }
        let reader = FakeReader()
        let controller = ThreeTapController(settings: settings, live: true, reader: reader)
        controller.start()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        controller.stop()
        #expect(reader.reconnects == 1)
    }
}

@MainActor private final class StubHost: PetTerminalHost {
    var isVisible = false
    var frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { isVisible = true }
    func hide() { isVisible = false }
    func captureImage() -> NSImage? { nil }
}
@MainActor private final class StubStage: PetGenieStage {
    func begin(image: NSImage, terminalFrame: CGRect) {}
    func render(progress: CGFloat) {}
    func end() {}
}
