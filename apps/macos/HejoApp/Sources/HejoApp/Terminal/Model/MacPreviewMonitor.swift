import CoreGraphics
import Foundation
import HejoCore
import Observation

/// 화면이 준비된 시각부터 그리는 동작 한 건. 창을 확대해도 처음부터 재생하지 않는다.
struct MacPointerMotion {
    let step: Int
    let start, end: CGPoint
    let drag: Bool
    let began: Date
    let duration: TimeInterval = 0.55

    init?(snapshot: MacPreview, previous: CGPoint?, began: Date) {
        guard let pointer = snapshot.pointer, let step = snapshot.step else { return nil }
        self.step = step
        self.began = began
        end = CGPoint(x: pointer.x, y: pointer.y)
        if let x = pointer.fromX, let y = pointer.fromY {
            start = CGPoint(x: x, y: y)
            drag = true
        } else {
            start = previous ?? end
            drag = false
        }
    }

    func sample(at date: Date, reduceMotion: Bool) -> (point: CGPoint, ripple: Double?) {
        guard !reduceMotion else { return (end, nil) }
        let elapsed = max(0, date.timeIntervalSince(began))
        let travel = drag ? duration : (start == end ? 0 : 0.23)
        let t = travel > 0 ? min(1, elapsed / travel) : 1
        let fraction = t * t * (3 - 2 * t)
        let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
        let ripple = (elapsed - travel) / 0.32
        return (point, !drag && (0..<1).contains(ripple) ? ripple : nil)
    }
}

/// 채팅과 확대 화면이 같은 한 장만 본다. 브라우저 보관함·클릭 권한과는 이어지지 않는다.
@MainActor @Observable
final class MacPreviewMonitor {
    struct Target: Equatable {
        let connection: UUID
        let topic, delivery: String
    }

    private(set) var target: Target?
    private(set) var image: CGImage?
    private(set) var pointer: MacPointerMotion?
    private(set) var motion: MacPreview.Motion?
    private(set) var state: MacPreview.State = .idle
    private(set) var manual = false
    /// 자동 감지가 막는 중. 사용자가 풀면 이 답에서만 풀린다.
    private(set) var auto = false
    var held: Bool { manual || auto }
    private(set) var shield: MacPreview.Shield = .clear
    private(set) var requestingShield = false
    private(set) var shieldFailed = false
    var enlarged = false { didSet { if !enlarged { gapExpiry?.cancel(); gapExpiry = nil } } }
    var showing: Bool { state != .idle && state != .off || held || requestingShield || shieldFailed }

    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var lastRead: ContinuousClock.Instant?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var lastStep = 0
    /// 같은 답에서 도구가 끝난 뒤 다음 클릭의 출발점 하나만 잠깐 기억한다.
    @ObservationIgnored private var lastPoint: (point: CGPoint, size: CGSize, until: ContinuousClock.Instant)?
    @ObservationIgnored private var pointExpiry: Task<Void, Never>?
    @ObservationIgnored private var shieldRevision = 0
    /// 사용자가 끈 답. 저장이 확인되기 전이거나 저장하지 못했으면 다시 읽지 않는다.
    @ObservationIgnored private var stopped: Target?
    /// 서버에 도우미가 없다고 답한 전달.
    @ObservationIgnored private var unavailable: Target?
    /// 서버의 설정이 꺼진 동안에는 남은 보호를 풀 단추를 보이려고 상태만 드물게 확인한다.
    @ObservationIgnored private var dormant = false
    @ObservationIgnored private var resume: (@MainActor () -> Void)?
    /// 도구 호출 사이의 짧은 빈틈에는 확대 화면을 닫지 않는다.
    @ObservationIgnored private var gapExpiry: Task<Void, Never>?

    static func activeTool(in activities: [HejoCore.Activity]) -> String? {
        activities.last {
            $0.state == .running && $0.kind == .tool && ($0.name == "computer_use" || $0.name == "terminal")
        }?.id
    }

    func watch(_ target: Target, active: Bool, read: @escaping @Sendable () async throws -> MacPreview) {
        guard unavailable != target else { return }
        if stopped == target {
            resume = { [weak self] in self?.watch(target, active: active, read: read) }
            return
        }
        if self.target != target { clear() }
        stopReading(keepPoint: true)
        self.target = target
        resume = { [weak self] in self?.watch(target, active: active, read: read) }
        reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    guard let self else { return }
                    // 이전 요청이 취소를 처리하는 동안에도 겹쳐 보내지 않는다.
                    if reading || requestingShield {
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    if let lastRead {
                        // 공개 시작 이벤트보다 먼저 차단된 호출은 보이는 답에서만 초당 한 번 확인한다.
                        let delay: Duration = dormant ? .seconds(5) : active ? .milliseconds(334) : .seconds(1)
                        try await Task.sleep(until: lastRead + delay, clock: .continuous)
                    }
                    try Task.checkCancellation()
                    guard !requestingShield else { continue }
                    let revision = shieldRevision
                    lastRead = .now
                    reading = true
                    defer { self.reading = false }
                    let frame: MacPreview
                    do {
                        frame = try await read()
                    } catch let error as HejoError where Self.transient(error) {
                        try Task.checkCancellation()
                        guard revision == shieldRevision else { continue }
                        expire()
                        // 현재 보이는 호출의 읽기만 재시도한다. 가리기·해제와 설정 변경은 재전송하지 않는다.
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    try Task.checkCancellation()
                    guard revision == shieldRevision else { continue }
                    let decoded = try await Self.decode(frame.frame)
                    try Task.checkCancellation()
                    guard revision == shieldRevision else { continue }
                    guard frame.available else {
                        clear()
                        unavailable = target
                        return
                    }
                    present(frame, decoded: decoded)
                }
            } catch {
                if !Task.isCancelled { self?.stopReading() }
            }
        }
    }

    private static func transient(_ error: HejoError) -> Bool {
        switch error {
        case .connectionFailed, .hermesUnavailable, .databaseUnavailable, .internalError: true
        case .http(let status, _): status == 408 || (500...599).contains(status)
        default: false
        }
    }

    /// 실패한 그림의 동작을 이전 화면 위에 얹지 않는다.
    nonisolated private static func decode(_ jpeg: Data?) async throws -> CGImage? {
        guard let jpeg else { return nil }
        guard let image = BrowserFramePipeline.decodeImage(jpeg, limit: 960)
        else { throw HejoError.decoding("미니 모니터 그림 오류") }
        return image
    }

    private func present(_ frame: MacPreview, decoded: CGImage?) {
        defer { scheduleExpiry() }
        manual = frame.manual
        auto = frame.auto
        dormant = frame.state == .off
        shield = held && frame.shield == .clear ? .limited : frame.shield
        state = frame.state
        if state == .idle || state == .off { shieldFailed = false }
        let clear = !held && shield == .clear && !shieldFailed
        guard let decoded, let step = frame.step, step >= lastStep else {
            if !clear || frame.state != .idle { forgetPoint() }
            discardImage()
            return
        }
        image = decoded
        gapExpiry?.cancel()
        gapExpiry = nil
        motion = frame.motion
        let size = CGSize(width: decoded.width, height: decoded.height)
        if !clear || frame.motion == .type || lastPoint.map({ $0.size != size }) == true { forgetPoint() }
        if clear, let point = frame.pointer {
            let end = CGPoint(x: point.x, y: point.y)
            if step > lastStep {
                let origin = lastPoint.flatMap { $0.until > .now ? $0.point : nil }
                pointer = MacPointerMotion(snapshot: frame, previous: origin, began: .now)
                remember(end, size: size)
            } else if pointer?.end != end {
                // 같은 동작의 좌표가 뒤늦게 확인되면 현재 위치만 보이고 물결을 다시 만들지 않는다.
                pointer = MacPointerMotion(snapshot: frame, previous: nil, began: Date.now.addingTimeInterval(-1))
                remember(end, size: size)
            }
        } else {
            pointer = nil
            if frame.motion == .click || frame.motion == .drag { forgetPoint() }
        }
        lastStep = step
    }

    /// 그림이 없어도 AI 차단 확인에는 새 응답이 필요하다.
    private func scheduleExpiry() {
        expiry?.cancel()
        guard image != nil || shield == .protected else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            self?.expire()
        }
    }

    private func expire() {
        forgetPoint()
        discardImage()
        state = .idle
        shield = .limited
    }

    private func remember(_ point: CGPoint, size: CGSize) {
        let until = ContinuousClock.now + .seconds(10)
        lastPoint = (point, size, until)
        pointExpiry?.cancel()
        pointExpiry = Task { [weak self] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            self?.forgetPoint()
        }
    }

    private func forgetPoint() {
        pointExpiry?.cancel()
        pointExpiry = nil
        lastPoint = nil
        pointer = nil
    }

    private func discardImage() {
        expiry?.cancel()
        expiry = nil
        image = nil
        pointer = nil
        motion = nil
        if state == .visible { state = .idle }
        if !enlarged || state == .blocked || state == .off {
            enlarged = false
        } else if gapExpiry == nil {
            gapExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.enlarged = false
            }
        }
    }

    /// 도구가 끝나도 수동 가림 해제는 같은 답이 진행 중인 동안 계속 할 수 있다.
    func stopReading(for target: Target? = nil, keepPoint: Bool = false) {
        guard target == nil || self.target == target else { return }
        reader?.cancel()
        reader = nil
        resume = nil
        if !keepPoint {
            forgetPoint()
            enlarged = false
        }
        discardImage()
        state = .idle
        shield = requestingShield || held ? .pending : .clear
    }

    func clear() {
        stopReading()
        target = nil
        lastStep = 0
        manual = false
        auto = false
        dormant = false
        requestingShield = false
        shieldFailed = false
        shield = .clear
        shieldRevision += 1
    }

    /// 응답을 기다리는 사이 도착한 이전 차단 상태를 무시한다. 확인 전에는 차단됐다고 알리지 않는다.
    func toggleShield(_ update: @MainActor (Bool) async throws -> Bool) async {
        guard target != nil, !requestingShield else { return }
        forgetPoint()
        requestingShield = true
        shieldFailed = false
        shield = .pending
        shieldRevision += 1
        let revision = shieldRevision
        let desired = !held
        do {
            let actual = try await update(desired)
            guard revision == shieldRevision else { return }
            manual = actual
            if !actual { auto = false }
            shieldFailed = actual != desired
        } catch {
            guard revision == shieldRevision else { return }
            shieldFailed = true
        }
        shieldRevision += 1
        requestingShield = false
        if shieldFailed {
            shield = .limited
            discardImage()
        }
    }

    /// 네트워크를 기다리기 전에 닫는다. 설정 저장 실패 때도 이 전달의 그림은 다시 열지 않는다.
    /// 직접 가렸거나 자동으로 막힌 답이면 풀 단추는 남는다.
    func turnOff() {
        let resume = resume
        stopped = target
        shieldFailed = false
        stopReading()
        self.resume = resume
    }

    /// 끄기가 저장됐다. 화면은 받지 않고 보호 상태만 다시 확인한다.
    func confirmOff(for target: Target?) {
        guard let target, stopped == target else { return }
        stopped = nil
        guard self.target == target else { return }
        dormant = true
        resume?()
    }

    func allowAfterSettingChange() {
        stopped = nil
        dormant = false
    }
}
