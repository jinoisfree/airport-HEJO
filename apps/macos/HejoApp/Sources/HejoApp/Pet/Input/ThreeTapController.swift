// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: ThreeTapController.swift).
// 변경: 실패 때 알림 창·수정 요청문·실패 기록 저장을 없앴다. 비공개 프레임워크를 열지 못하거나 심볼을 못 찾으면
// 상태가 `.failed`가 되어 리더가 멈추고(조용히 꺼짐) 다른 기능은 그대로 동작한다. 설정은 `PetSettings`(UserDefaults)에 둔다.
// 탭 사이 최소 간격(0.4초)과 '준비됨일 때만 탭 인정' 규칙은 원본과 같다.
import AppKit

@MainActor
final class ThreeTapController {
    static let title = "세 손가락 탭으로 터미널 여닫기"
    static let lookupText = "시스템 설정 > 트랙패드에서 찾아보기를 세게 클릭으로 바꾸면 겹치지 않아요."
    private let settings: PetSettings
    private let live: Bool
    private let reader: ThreeTapReading
    private let now: () -> TimeInterval
    private var wake: NSObjectProtocol?
    private var lastTap = -TimeInterval.infinity
    private(set) var health: ThreeTapHealth = .absent
    /// 설정이나 상태가 바뀌었다(설정 창이 다시 그린다).
    var onChange: (() -> Void)?
    /// 세 손가락 탭이 인정됐다.
    var onTap: (() -> Void)?

    /// - Parameters:
    ///   - live: `false`면 `start()`가 리더를 시작하지 않는다(시험·미리보기).
    init(settings: PetSettings = PetSettings(), live: Bool = true, reader: ThreeTapReading = ThreeTapReader(),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.settings = settings
        self.live = live
        self.reader = reader
        self.now = now
    }

    /// 사용자가 켠 설정(기본 켬).
    var enabled: Bool { settings.threeTapEnabled }
    /// 이 Mac에서 쓸 수 없다(비공개 프레임워크 로드·심볼·프레임 검사 실패). 알리지 않고 꺼 둔다.
    var unavailable: Bool { health.failure != nil }
    /// 지금 탭이 동작하는가(켜져 있고 트랙패드가 준비됨).
    var isActive: Bool { enabled && health == .ready }

    func start() {
        guard live, enabled, health.failure == nil else { return }
        reader.onHealth = { [weak self] state in
            MainActor.assumeIsolated { self?.receive(state) }
        }
        reader.onTap = { [weak self] in
            MainActor.assumeIsolated { self?.tapped() }
        }
        reader.start()
        if wake == nil {
            wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reader.reconnect() }
            }
        }
    }

    func stop() {
        reader.stop()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake); self.wake = nil }
    }

    /// 설정 창의 체크 상자. 쓸 수 없는 상태에서는 아무것도 바꾸지 않는다.
    func setEnabled(_ value: Bool) {
        guard health.failure == nil, value != enabled else { return }
        settings.threeTapEnabled = value
        if value { start() } else { stop() }
        onChange?()
    }

    func tapped() {
        let time = now()
        guard enabled, health == .ready, time - lastTap >= ThreeTapGesture.cooldown else { return }
        lastTap = time
        onTap?()
    }

    func receive(_ state: ThreeTapHealth) {
        guard health.failure == nil else { return }
        health = state
        // 실패는 조용히 처리한다: 리더를 멈추고 설정 창만 '쓸 수 없음'으로 바뀐다.
        if case .failed = state { stop() }
        onChange?()
    }

    /// 설정 창 설명 줄.
    var statusText: String {
        if unavailable { return "이 Mac에서는 쓸 수 없어서 꺼져 있어요. 클릭과 메뉴로 열 수 있어요." }
        if health == .absent { return "트랙패드가 연결되면 사용할 수 있어요." }
        return Self.lookupText
    }
}
