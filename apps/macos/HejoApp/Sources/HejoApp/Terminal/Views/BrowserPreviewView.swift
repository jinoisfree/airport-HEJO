import HejoCore
import SwiftUI

/// 헤드 브라우저 화면 한 전달의 상태. 그림은 `pipeline`이 SwiftUI 관측 밖에서 그리고(계획 5.6),
/// 이 모델의 관측 속성은 그림 유무·크기, 주인, 권한, 안내, 입력 가능 여부가 **바뀔 때만** 다시 쓴다.
/// 프레임마다 바뀌는 값(`frameID`·스크롤 순번)은 관측하지 않고 입력 순간에 읽는다.
@MainActor @Observable
final class BrowserPreview {
    /// 작은 화면과 확대 창이 함께 보는 그림. 연결은 하나이고 그림 교체는 SwiftUI 갱신을 일으키지 않는다.
    let pipeline: BrowserFramePipeline
    /// 보이는 그림의 픽셀 크기. 그림이 생기거나 사라지거나 크기가 바뀔 때만 바뀐다.
    private(set) var imageSize: CGSize?
    var hasImage: Bool { imageSize != nil }
    /// 통신이 끊긴 첫 조회에 한해 표시만 유지하는 중이다. 입력과 보관에는 쓰지 않는다.
    private(set) var reconnecting = false
    @ObservationIgnored private var freezeTimer: Task<Void, Never>?
    /// 지금 보이는 그림(유지 중인 그림 포함). 관측하지 않는다.
    var displayedImage: CGImage? { pipeline.image }
    /// 입력에 쓸 수 있는 연결의 그림. 연결을 다시 확인하는 동안 유지만 하는 그림은 nil이다.
    var frame: CGImage? { reconnecting ? nil : pipeline.image }

    func pollDelay(enlarged: Bool) -> Duration {
        if reconnecting { return .milliseconds(300) }
        guard !paused, hasImage else { return .milliseconds(1500) }
        return enlarged ? .milliseconds(300) : .milliseconds(650)
    }
    /// 지금 보이는 화면의 주인 프로필(헤드 또는 위임받은 직원). 서버가 알려 주지 않으면 nil.
    private(set) var profile: String?
    /// 마지막으로 받은 입력 가능한 그림(`verified`)의 일회 식별자. 표시 전용 그림이 오면 nil이다.
    /// 매 그림마다 바뀌므로 관측하지 않고 입력 순간에 읽는다.
    @ObservationIgnored private(set) var frameID: String?
    /// 입력 가능한 그림을 지금 가졌는가. 표시 전용 그림과 입력 가능한 그림이 번갈아 올 때만 바뀐다.
    private(set) var verified = false
    /// 마지막 입력 가능한 그림의 문서 표식과 페이지 보이는 영역 크기. 같은 문서의 표시 전용 그림에서는 유지한다.
    private(set) var documentID: String?
    private(set) var viewport: CGSize?
    private(set) var collapsed = false
    private(set) var finished = false
    @ObservationIgnored private var lastValid: (image: CGImage, profile: String?)?
    @ObservationIgnored var onAccessLost: ((HejoError) -> Void)?
    var polling: Bool { !finished && !collapsed }
    /// 화면 연결을 열어 둘 때. 일시정지 중에는 마지막 그림만 보이고 연결을 닫는다.
    var streaming: Bool { polling && !paused }
    /// 이 전달에서 화면을 한 번이라도 받았다(74차). 받은 뒤로는 화면이 없어도 상자를 "화면 없음"으로 남기고,
    /// 받기 전에는 상자를 숨긴다(브라우저를 쓰지 않는 헤드 답마다 빈 상자가 생기지 않게).
    private(set) var hasShownFrame = false
    /// 권한 변경이나 단발성 입력 중에는 새 요청을 받지 않고 화면 연결도 쉰다.
    private(set) var busy = false
    /// 누르기·숫자 입력 결과 안내. 숫자 값은 담지 않는다.
    private(set) var notice: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var interactionGeneration = 0
    @ObservationIgnored private let decode: @Sendable (Data) -> CGImage?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var archiveSink: ArchiveSink?
    var paused = false {
        didSet {
            // 일시정지하면 화면 연결을 바로 닫는다(화면을 떠나는 것과 같다). 재개하면 화면이 새 연결을 연다.
            if paused && !oldValue { reader?.cancel() }
        }
    }
    /// 큰 화면에서 이미지를 누르면 브라우저의 같은 자리를 누른다.
    var directTouch = false {
        didSet {
            if !directTouch { discardKeys() }
        }
    }
    @ObservationIgnored private var privateInteraction = false
    private(set) var control: BrowserPreviewControl?
    /// 확대 창이 열려 있는가. 목록 행이 사라져도 창은 남으므로 뷰가 아니라 여기에 둔다.
    var enlarged = false
    /// 확대 창에서 화면에 표시하거나 넘길 때 한마디를 쓰는 중인가.
    var drafting = false
    /// 새 답의 화면이 나와도 아직 거두면 안 되는가.
    var holding: Bool { control != nil || (enlarged && drafting) }
    private static let controlLifetime: Duration = .seconds(15)
    private static let reconnectNotice = "화면 연결을 다시 확인하고 있습니다."
    /// AI 포인터를 새 이벤트 없이 보여 두는 시간. 요구 "AI가 동작하지 않을 때 불필요하게 … 움직이지 않는다"에 대한
    /// 제안값이다(계획 5.5에는 수치가 없다). 도구 구간이 끝나면 서버가 포인터를 보내지 않으므로 이 시간 뒤에 숨는다.
    static let pointerLifetime: Duration = .seconds(3)
    @ObservationIgnored private var validUntil: ContinuousClock.Instant?
    @ObservationIgnored private var pending: [SecureInputCenter.ScreenInput] = []
    @ObservationIgnored private var inputTask: Task<Void, Never>?
    @ObservationIgnored private var consumedFrameID: String?
    @ObservationIgnored private var wheel: ScreenWheel?
    @ObservationIgnored private var waitingForFrame: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var pointerTimer: Task<Void, Never>?
    /// 다시 연결하기 전 쉬는 시간(시험에서 바꾼다).
    @ObservationIgnored var wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// 포인터를 숨기기 전 기다리는 시간(시험에서 바꾼다).
    @ObservationIgnored var pointerWait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private(set) var readVersion = 0
    private(set) var draining = false

    /// 화면 연결 하나를 연다. `small`이면 작은 화면용 해상도·빈도를 요청한다.
    typealias OpenStream = @MainActor (BrowserPreviewControl?, _ small: Bool) async throws
        -> AsyncThrowingStream<BrowserPreviewEvent, Error>

    nonisolated static func document(of frameID: String) -> String {
        String(frameID.prefix(while: { $0 != "." }))
    }

    func discardKeys() {
        pending.removeAll()
        wakeInput()
    }

    private func wakeInput() {
        waitingForFrame?.resume()
        waitingForFrame = nil
    }

    var takeUnavailableReason: String? {
        if finished { return "보관된 화면은 조작할 수 없습니다." }
        if paused { return "미리보기를 재개한 뒤 권한을 가져오세요." }
        if busy || draining { return "요청을 처리하고 있습니다." }
        if !hasImage || reconnecting { return "작업 탭의 화면을 기다리고 있습니다." }
        if !canInteract { return "이 화면에서는 작업 탭을 확인할 수 없습니다." }
        if !verified { return "작업 탭의 화면을 기다리고 있습니다." }
        return nil
    }

    /// 증명은 서버가 인계를 확인한 뒤에만 사용한다. 인계 전의 화면은 입력에 쓰지 않는다.
    func takeControl(_ proof: BrowserPreviewControl,
                     send: (String, BrowserPreviewControl) async throws -> Void) async {
        guard takeUnavailableReason == nil, control == nil, let frameID else { return }
        // 권한을 가져오는 순간 AI 포인터를 숨긴다(사용자 조작 중에는 표시하지 않는다).
        hidePointer()
        let started = interactionGeneration
        busy = true
        defer { busy = false; readVersion += 1 }
        reader?.cancel()
        await reader?.value
        guard started == interactionGeneration else { return }
        do {
            try await send(frameID, proof)
            guard started == interactionGeneration else { return }
            privateInteraction = true
            lastValid = nil
            control = proof
            validUntil = .now + Self.controlLifetime
            if notice != nil { notice = nil }
            invalidateFrame(freeze: true)
        } catch {
            guard started == interactionGeneration, !lostAccess(error) else { return }
            invalidateFrame()
            notice = "권한을 가져오지 못했습니다. 새 화면을 확인하세요."
        }
    }

    func releaseControl(_ send: (BrowserPreviewControl) async throws -> Void) async {
        guard let control, !busy else { return }
        let started = interactionGeneration
        busy = true
        defer { busy = false; readVersion += 1 }
        discardKeys()
        await inputTask?.value
        guard started == interactionGeneration else { return }
        reader?.cancel()
        await reader?.value
        guard started == interactionGeneration else { return }
        guard controlValid else { handleReadFailure(); return }
        invalidateFrame()
        do {
            try await send(control)
            guard started == interactionGeneration else { return }
            endInteraction()
        } catch {
            guard started == interactionGeneration, !lostAccess(error) else { return }
            handleReadFailure(error)
            if self.control != nil { notice = "권한 반환을 확인할 수 없습니다. 현재 조작 상태를 확인하세요." }
        }
    }

    /// 입력 상태를 버린다. `freeze`면 마지막 그림을 잠깐(최대 1초) 표시만 하고, 이미 유지 중이면 그것도 버린다.
    private func invalidateFrame(freeze: Bool = false) {
        wheel = nil
        if directTouch { directTouch = false }
        freezeTimer?.cancel()
        freezeTimer = nil
        hidePointer()
        let keep = freeze && !reconnecting && pipeline.image != nil
        pipeline.reset(keepImage: keep)
        if reconnecting != keep { reconnecting = keep }
        if keep {
            let limit = min(Duration.seconds(1), validUntil.map { ContinuousClock.now.duration(to: $0) } ?? .seconds(1))
            freezeTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: max(.zero, limit)) } catch { return }
                guard let self, self.reconnecting else { return }
                self.pipeline.reset(keepImage: false)
                self.reconnecting = false
            }
        }
        frameID = nil
        if verified { verified = false }
        if documentID != nil { documentID = nil }
        if viewport != nil { viewport = nil }
        if !digits.isEmpty { digits = "" }
        if paused { paused = false }
    }

    private func handleReadFailure(_ error: Error? = nil) {
        invalidateFrame(freeze: controlValid && Self.isTransient(error))
        if (error as? HejoError)?.browserPreviewFailure == .stale || !controlValid {
            lastValid = nil
            endInteraction()
            notice = "조작 권한이 종료되었습니다."
        } else if control == nil {
            if !reconnecting { clear() }
        } else if notice != Self.reconnectNotice {
            notice = Self.reconnectNotice
        }
    }

    private static func isTransient(_ error: Error?) -> Bool {
        if let urlError = error as? URLError {
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet].contains(urlError.code)
        }
        switch error as? HejoError {
        case .connectionFailed, .hermesUnavailable, .databaseUnavailable: return true
        case .http(let status, _): return [502, 503, 504].contains(status)
        default: return false
        }
    }

    private var controlValid: Bool { validUntil.map { $0 > .now } ?? (control == nil) }

    typealias SendWheel = @MainActor (String, Int, Int, CGPoint) async throws -> Void

    /// 휠만 연속 전송한다. 나머지는 처리 순번이 반영된 새 일회 식별자(입력 가능한 그림)를 기다린다.
    /// `documentID`는 입력 뷰가 묶인 문서다. 식별자는 보낼 때 모델에서 읽는다.
    func enqueue(_ event: SecureInputCenter.ScreenInput, documentID: String?,
                 sendWheel: SendWheel? = nil,
                 send: @escaping @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void) -> Bool {
        guard directTouch, controlValid, actionsEnabled, let documentID, self.documentID == documentID else { return false }
        // 클릭은 사용자가 본 화면에만 보낸다. 입력 처리 중·이미 쓴 화면·스크롤 반영 전에는 받지 않는다.
        if case .click = event,
           draining || (frameID != nil && frameID == consumedFrameID) || wheel?.awaitingFrame == true {
            notice = "화면을 갱신 중입니다. 새 화면에서 클릭하세요."
            return false
        }
        privateInteraction = true
        lastValid = nil
        switch (pending.last, event) {
        case let (.wheel(old, point), .wheel(delta, next))
            where point == next && old.signum() == delta.signum() && abs(old + delta) <= 800:
            pending[pending.count - 1] = .wheel(old + delta, point)
        case (.text(let old), .text(let new)) where SecureInputRequest.isValidValue(old + new, mode: .text):
            pending[pending.count - 1] = .text(old + new)
        default:
            guard pending.count < 64 else { notice = "입력 처리를 기다려 주세요."; return false }
            pending.append(event)
        }
        guard !draining else { return true }
        draining = true
        let started = interactionGeneration
        // 클릭은 새 묶음의 첫 입력으로만 들어온다. 입력 가능한 그림에서 눌렀으면 그 그림에만 보낸다.
        // 표시 전용 그림에서 눌렀으면(nil) 다음 입력 가능한 그림의 식별자로 한 번 보낸다.
        let clickedFrame: String? = if case .click = event { frameID } else { nil }
        inputTask = Task { @MainActor in
            defer { draining = false; inputTask = nil; discardKeys() }
            while !pending.isEmpty {
                guard started == interactionGeneration, self.documentID == documentID,
                      directTouch, controlValid, actionsEnabled else { return }
                let currentWheel = wheel
                let continuous = pending.first?.isWheel == true && currentWheel != nil
                let identifier = frameID
                let used = identifier != nil && identifier == consumedFrameID
                if used || (!continuous && (identifier == nil || currentWheel?.awaitingFrame == true)) {
                    await withCheckedContinuation { waitingForFrame = $0 }
                    continue
                }
                let next = pending.removeFirst()
                if notice != nil { notice = nil }
                do {
                    if continuous, case .wheel(let distance, let point) = next, let currentWheel {
                        guard let sendWheel, let seq = currentWheel.reserve() else {
                            invalidateFrame()
                            return
                        }
                        try await sendWheel(currentWheel.id, seq, distance, point)
                    } else {
                        guard let identifier else { return }
                        if case .click = next, let clickedFrame, clickedFrame != identifier { return }
                        consumedFrameID = identifier
                        try await send(identifier, next)
                    }
                } catch {
                    guard started == interactionGeneration, !continuous || currentWheel === wheel,
                          !lostAccess(error) else { return }
                    // 입력의 stale은 한 장의 만료일 수 있어 화면만 버리고 조회로 권한을 확인한다.
                    let stale = (error as? HejoError)?.browserPreviewFailure == .stale
                    invalidateFrame(freeze: controlValid && (stale || Self.isTransient(error)))
                    notice = "입력 결과를 확인할 수 없습니다. 새 화면을 확인하세요."
                    return
                }
                guard started == interactionGeneration, !continuous || currentWheel === wheel else { return }
                if control != nil { validUntil = .now + Self.controlLifetime }
            }
        }
        return true
    }
    /// 숨김 칸에 넣은 숫자. 메모리에만 두며 보낼 때·닫을 때·화면이 사라질 때 지운다.
    var digits = ""

    nonisolated static let digitsMaxLength = 12
    static let staleNotice = "화면이 바뀌었습니다. 새 화면을 보고 다시 누르세요."
    static let keypadNotFoundNotice = "숫자 버튼을 찾지 못했습니다. 화면을 직접 눌러 입력하세요."
    static let failedNotice = "보내지 못했습니다. 잠시 뒤 다시 시도하세요."
    static let pressedNotice = "입력했습니다."

    /// 서버가 누르기를 지원하는 문서인가(입력 가능한 그림의 frame_id·width·height가 있었음). 같은 문서의 표시 전용
    /// 그림이 와도 유지한다(입력 뷰가 스크롤 중에 사라지지 않게). 지금 보낼 식별자가 있는지는 `verified`가 알려 준다.
    var canInteract: Bool { polling && hasImage && !reconnecting && documentID != nil && viewport != nil }
    /// 지금 누르기·숫자 입력을 보낼 수 있는가. 일시정지 중에는 보이는 화면이 마지막 화면이 아니므로 막는다.
    var actionsEnabled: Bool { canInteract && !paused && !busy }

    init(decode: @escaping @Sendable (Data) -> CGImage? = BrowserFramePipeline.decodeImage) {
        self.decode = decode
        pipeline = BrowserFramePipeline(decode: decode)
        pipeline.onFirstImage = { [weak self] in self?.syncImageSize() }
        pipeline.onImageSizeChange = { [weak self] in self?.syncImageSize() }
        let sink = ArchiveSink()
        sink.owner = self
        archiveSink = sink
        pipeline.addSink(sink)
    }

    private func syncImageSize() {
        let size = pipeline.imageSize
        if imageSize != size { imageSize = size }
    }

    /// 실제로 표시된 그림만 답변 보관 후보가 된다. 조작 중(권한 보유·직접 누르기) 화면은 보관하지 않는다.
    fileprivate func archive(_ image: CGImage) {
        guard !privateInteraction, !directTouch, control == nil, !finished else { return }
        lastValid = (image, profile)
    }

    func toggleCollapse() {
        collapsed.toggle()
        if collapsed { reader?.cancel() }
        clear()
        if finished && !collapsed, let saved = lastValid {
            sequence += 1
            pipeline.show(saved.image, seq: sequence)
            profile = saved.profile
        }
    }

    /// 저장한 화면은 다시 펼쳐도 입력 대상이 되지 않도록 그림과 주인만 남긴다.
    func finish() -> Int? {
        finished = true
        collapsed = true
        reader?.cancel()
        clear()
        guard let image = lastValid?.image else { return nil }
        let cost = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        return cost.overflow ? nil : cost.partialValue
    }

    /// 주제에 다시 들어오면 최신 전달은 새 화면을 받기 전까지 조작할 수 없다.
    func resume() {
        clear()
        collapsed = false
        finished = false
    }

    func discard() {
        finished = true
        collapsed = false
        lastValid = nil
        hasShownFrame = false
        reader?.cancel()
        clear()
    }

    func clear() {
        generation += 1
        invalidateFrame()
        if profile != nil { profile = nil }
        endInteraction()
    }

    /// 큰 화면을 닫을 때 입력값·직접 누르기·안내를 지운다.
    func endInteraction() {
        if control != nil {
            generation += 1
            invalidateFrame()
            control = nil
            validUntil = nil
        }
        interactionGeneration += 1
        consumedFrameID = nil
        if !digits.isEmpty { digits = "" }
        if directTouch { directTouch = false }
        if notice != nil { notice = nil }
    }

    /// 화면 연결 하나를 유지한다. 창 크기·권한·일시정지가 바뀌면 이전 연결을 닫은 뒤에 새 연결을 연다
    /// (서버는 같은 (주제, 전달)에 연결 하나만 둔다). 그동안 마지막 그림은 그대로 둔다.
    func watch(enlarged: Bool, open: @escaping OpenStream) async {
        guard !busy, !Task.isCancelled else { return }
        let previous = reader
        previous?.cancel()
        let task = Task { @MainActor in
            await previous?.value
            while streaming && !Task.isCancelled && !busy {
                await receive(open, small: !enlarged)
                guard !Task.isCancelled else { return }
                // 오류·종료 뒤 재연결과 구 서버(단건 응답)의 다음 조회는 기존 간격을 쓴다.
                do { try await wait(pollDelay(enlarged: enlarged)) } catch { return }
            }
        }
        reader = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if reader == task { reader = nil }
    }

    private func receive(_ open: OpenStream, small: Bool) async {
        let manual = control != nil
        defer {
            hidePointer()
            if manual, wheel != nil { invalidateFrame(freeze: controlValid) }
        }
        do {
            let stream = try await open(control, small)
            var count = 0
            var single = false
            for try await event in stream {
                guard !Task.isCancelled, streaming, manual == (control != nil) else { return }
                count += 1
                switch event {
                case .frame(let result):
                    single = count == 1
                    await refreshFrame { result }
                case .pointer(let pointer):
                    single = false
                    showPointer(pointer)
                case .alive:
                    single = false
                    keepAlive()
                }
                guard manual == (control != nil) else { return }
            }
            // 구 서버는 한 장의 JSON을 보낸 뒤 정상 종료한다. 그 밖의 종료는 끊김이다.
            if !(count == 1 && single) && !Task.isCancelled { handleReadFailure(URLError(.networkConnectionLost)) }
        } catch {
            guard !Task.isCancelled, polling, !lostAccess(error) else { return }
            handleReadFailure(error)
        }
    }

    /// 내용 없는 연결 확인. 조작 중이면 권한 유효 시간만 늘린다.
    private func keepAlive() {
        guard polling, control != nil else { return }
        if controlValid {
            validUntil = .now + Self.controlLifetime
        } else {
            handleReadFailure()
        }
    }

    /// AI 포인터를 그림 위에 겹친다. 사용자가 권한을 가졌거나 바꾸는 중이거나 그림이 없으면 무시한다.
    /// 좌표는 파이프라인(표시)에만 넘기고 관측 속성·로그에 두지 않는다.
    private func showPointer(_ pointer: ScreenPointer) {
        guard control == nil, !busy, !paused, !reconnecting, hasImage else { return }
        pipeline.setPointer(BrowserPointerMark(kind: pointer.kind == .click ? .click : .move, x: pointer.x, y: pointer.y))
        pointerTimer?.cancel()
        let wait = pointerWait
        pointerTimer = Task { @MainActor [weak self] in
            do { try await wait(Self.pointerLifetime) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.pointerTimer = nil
            self.pipeline.setPointer(nil)
        }
    }

    private func hidePointer() {
        pointerTimer?.cancel()
        pointerTimer = nil
        if pipeline.pointer != nil { pipeline.setPointer(nil) }
    }

    /// 화면 한 장(또는 화면 없음)을 반영한다. 연속 전송의 그림과 구 서버의 단건이 모두 여기를 지난다.
    func refreshFrame(_ fetch: () async throws -> BrowserPreviewFrame?) async {
        guard polling, !Task.isCancelled else { return }
        if !controlValid {
            handleReadFailure()
            return
        }
        generation += 1
        let started = generation
        let fetched: BrowserPreviewFrame?
        do {
            fetched = try await fetch()
        } catch {
            guard started == generation, !Task.isCancelled else { return }
            if !lostAccess(error) { handleReadFailure(error) }
            return
        }
        guard started == generation, !Task.isCancelled else { return }
        // 일시정지 중에도 전용 탭 종료나 권한 상실을 반영한다.
        guard let result = fetched else {
            handleReadFailure()
            return
        }
        // 같은 일회 권한은 동일한 그림의 연결 확인에도 쓰인다(다시 풀지 않는다).
        let same = result.isVerified && frameID != nil && result.frameID == frameID && pipeline.image != nil
        var image: CGImage?
        if result.isVerified && !same && !paused {
            // 입력 가능한 그림은 식별자와 보이는 그림이 같은 장이어야 하므로 직접 풀어 바로 바꾼다(메인 스레드 밖).
            let decode = self.decode, data = result.jpeg
            image = await Task.detached(priority: .userInitiated) { decode(data) }.value
            guard started == generation, !Task.isCancelled else { return }
            guard image != nil else {
                handleReadFailure()
                return
            }
        }
        if control != nil {
            guard controlValid else { handleReadFailure(); return }
            validUntil = .now + Self.controlLifetime
            if result.isVerified && !directTouch { directTouch = true }
            if notice == Self.reconnectNotice { notice = nil }
        }
        // 화면 주인이 바뀌면(헤드 → 직원) 일시정지한 이전 주인의 화면을 계속 보이지 않는다.
        if paused, result.profile != profile {
            paused = false
        }
        if !hasShownFrame { hasShownFrame = true }
        guard !paused else { return }
        freezeTimer?.cancel()
        freezeTimer = nil
        if reconnecting { reconnecting = false }
        if result.profile != profile {
            profile = result.profile
            hidePointer()
        }
        if let image {
            sequence += 1
            pipeline.show(image, seq: sequence)
        } else if !same {
            // 표시 전용 그림은 파이프라인이 메인 밖에서 풀고 최신 한 장만 그린다.
            sequence += 1
            pipeline.submit(result.jpeg, seq: sequence)
        }
        if result.isVerified, let identifier = result.frameID, let width = result.width, let height = result.height {
            // 식별자는 보이는 화면과 늘 같은 장의 것이어야 한다(누른 자리가 그 화면 기준이다).
            let document = Self.document(of: identifier)
            let size = CGSize(width: width, height: height)
            frameID = identifier
            if documentID != document || viewport != size {
                discardKeys()
                wheel = nil
            } else if wheel?.id != result.scrollID {
                dropWheel()
            }
            if documentID != document { documentID = document }
            if viewport != size { viewport = size }
            if !verified { verified = true }
        } else {
            // 표시 전용 그림으로는 클릭·키를 보내지 않는다. 스크롤 증명은 계속 받는다.
            frameID = nil
            if wheel != nil, wheel?.id != result.scrollID { dropWheel() }
            if verified { verified = false }
        }
        if control != nil, let id = result.scrollID, let seq = result.scrollSeq {
            if wheel == nil { wheel = ScreenWheel(id: id, sequence: seq) }
            wheel?.receive(sequence: seq, verified: result.isVerified)
        }
        if let frameID, consumedFrameID != frameID { consumedFrameID = nil }
        wakeInput()
    }

    /// 스크롤 증명이 바뀌었다. 단건 입력 뒤라면 같은 문서에서 기다리던 타자는 남긴다.
    private func dropWheel() {
        if consumedFrameID != nil {
            pending.removeAll { !$0.isTyping }
        } else { discardKeys() }
        wheel = nil
    }

    private func lostAccess(_ error: Error) -> Bool {
        guard let error = error as? HejoError else { return false }
        switch error {
        case .unauthorized, .forbidden, .notFound, .pluginNotEnabled, .notAMember:
            discard()
            onAccessLost?(error)
            return true
        default: return false
        }
    }

    /// 보이는 화면의 비율 위치(0~1)를 누른다. 결과는 `notice`에 남긴다. 부른 쪽이 곧바로 화면을 새로 읽는다.
    func press(at fraction: CGPoint, _ send: (_ frameID: String, _ x: Double, _ y: Double) async throws -> Void) async {
        guard actionsEnabled, let frameID else { return }
        let started = interactionGeneration
        busy = true
        if notice != nil { notice = nil }
        defer { busy = false }
        do {
            try await send(frameID, Double(fraction.x), Double(fraction.y))
        } catch {
            guard started == interactionGeneration, !lostAccess(error), self.frameID == frameID else { return }
            notice = Self.notice(for: error)
        }
    }

    /// 숨김 칸의 숫자를 서버 키패드 찾기로 보낸다. 입력값은 보내기 전에 지운다(성공·실패 모두 남지 않는다).
    func enterDigits(_ send: (_ frameID: String, _ digits: String) async throws -> Int) async {
        let value = Self.sanitizedDigits(digits)
        digits = ""
        guard !value.isEmpty, actionsEnabled, let frameID else { return }
        let started = interactionGeneration
        busy = true
        if notice != nil { notice = nil }
        defer { busy = false }
        do {
            _ = try await send(frameID, value)
            guard started == interactionGeneration, self.frameID == frameID else { return }
            notice = Self.pressedNotice
        } catch {
            guard started == interactionGeneration, !lostAccess(error), self.frameID == frameID else { return }
            notice = Self.notice(for: error)
            // 그림 숫자 키패드면 바로 화면 직접 누르기로 넘어간다.
            if (error as? HejoError)?.browserPreviewFailure == .keypadNotFound { directTouch = true }
        }
    }

    /// 오류를 사용자 안내로 바꾼다. 오류 내용(서버 문구 포함)은 옮기지 않는다.
    static func notice(for error: Error) -> String {
        switch (error as? HejoError)?.browserPreviewFailure {
        case .stale: staleNotice
        case .keypadNotFound: keypadNotFoundNotice
        case nil: failedNotice
        }
    }

    /// 숫자(0~9)만 남기고 최대 12자로 자른다.
    nonisolated static func sanitizedDigits(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { ("0"..."9").contains($0) }).prefix(digitsMaxLength))
    }

    /// 누른 점을 이미지 표시 영역 기준 0~1 비율로 바꾼다. 이미지는 `container` 안에 비율을 지켜 가운데 맞춤(aspect fit)으로 놓인다.
    /// 위아래·좌우 여백을 누르면 nil이고, 표시 영역 가장자리의 소수점 오차는 0·1로 자른다.
    nonisolated static func fraction(of point: CGPoint, in container: CGSize, imageSize: CGSize) -> CGPoint? {
        guard container.width > 0, container.height > 0, imageSize.width > 0, imageSize.height > 0 else { return nil }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let shown = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let origin = CGPoint(x: (container.width - shown.width) / 2, y: (container.height - shown.height) / 2)
        let x = (point.x - origin.x) / shown.width
        let y = (point.y - origin.y) / shown.height
        // 표시 영역 밖 0.5pt까지는 가장자리로 본다.
        let slackX = 0.5 / shown.width, slackY = 0.5 / shown.height
        guard x.isFinite, y.isFinite, x >= -slackX, x <= 1 + slackX, y >= -slackY, y <= 1 + slackY else { return nil }
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// 작은 화면 위 제목. 주인을 모르면 일반 제목을 쓴다.
    static func title(profile: String?, name: @MainActor (String) -> String) -> String {
        guard let profile else { return "브라우저" }
        return "\(name(profile))의 브라우저"
    }
}

/// 파이프라인이 실제로 표시한 그림을 답변 보관 후보로 넘긴다. 그림을 따로 그리지 않는다.
@MainActor
private final class ArchiveSink: BrowserFrameSink {
    weak var owner: BrowserPreview?
    func present(_ image: CGImage) { owner?.archive(image) }
    func setPointer(_ mark: BrowserPointerMark?) {}
    func clear() {}
}

/// 사용자가 닫은 미리보기(74차). 주제마다 닫은 헤드 전달 id 하나를 메모리에만 둔다.
/// 그 주제의 가장 최근 헤드 전달이 바뀌면 id가 달라 다시 보인다.
@MainActor @Observable
final class BrowserPreviewDismissals {
    static let shared = BrowserPreviewDismissals()
    private var dismissed: [String: String] = [:]

    func isDismissed(topicID: String, deliveryID: String) -> Bool {
        dismissed[topicID] == deliveryID
    }

    func dismiss(topicID: String, deliveryID: String) {
        dismissed[topicID] = deliveryID
    }
}

struct BrowserPreviewView: View {
    let client: PluginClient
    let topicID: String
    let deliveryID: String
    let preview: BrowserPreview
    /// 프로필을 표시 이름으로 바꾼다. 호출하는 쪽이 넘기지 않으면 프로필 그대로 보인다.
    var displayName: @MainActor (String) -> String = { $0 }
    var dismissals: BrowserPreviewDismissals = .shared
    @Environment(\.palette) private var palette
    @Local private var enlarged = false
    private struct ReadID: Equatable {
        let streaming: Bool
        let enlarged: Bool
        let version: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            if !dismissed, preview.collapsed || preview.hasShownFrame {
                VStack(spacing: 0) {
                    if preview.finished && preview.collapsed {
                        Button { preview.toggleCollapse() } label: {
                            Label("브라우저 작업 완료 · 마지막 화면 보기", systemImage: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(palette.cardSubtle)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        toolbar(expanded: false)
                    }
                    if preview.control != nil {
                        Text("확대 창에서 직접 조작 중입니다.").font(.caption).padding()
                    } else if let size = preview.imageSize {
                        // 그림은 레이어가 직접 바꾼다. 이 뷰는 그림 유무·크기가 바뀔 때만 다시 그려진다.
                        BrowserFrameLayerView(pipeline: preview.pipeline)
                            .aspectRatio(size, contentMode: .fit)
                            .frame(maxHeight: 230)
                            .allowsHitTesting(false)
                    } else if !preview.collapsed {
                        // 화면이 잠시 없어도 상자는 남긴다(사용자가 닫을 때까지). 이전 화면으로 대신하지 않는다.
                        Text("화면 없음")
                            .font(.caption)
                            .foregroundStyle(palette.cardSubtle)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .accessibilityIdentifier("chat.browserPreview.empty")
                    }
                }
                .frame(maxWidth: 408)
                .background(palette.agentBubble)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.agentBubbleBorder))
                .padding(.bottom, 4)
                .browserControlWindow(isPresented: $enlarged, title: "브라우저 직접 조작") {
                    VStack(spacing: 0) {
                        toolbar(expanded: true)
                        if let size = preview.imageSize {
                            largeImage(size)
                        } else {
                            Text("화면 없음").frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        interactionBar
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.agentBubble)
                    .privacySensitive()
                }
            }
        }
        // 작은 화면과 확대 창은 연결 하나를 같이 쓴다. 크기 전환 때는 이전 연결을 닫고 새로 연다.
        .task(id: ReadID(streaming: streaming, enlarged: enlarged, version: preview.readVersion)) {
            guard streaming else { return }
            await preview.watch(enlarged: enlarged) { proof, small in
                try await client.browserPreviewEvents(topicID: topicID, deliveryID: deliveryID,
                                                      control: proof, small: small)
            }
        }
        .onChange(of: enlarged) { _, open in
            if !open { preview.endInteraction() }
        }
        .onChange(of: preview.collapsed) { _, collapsed in
            if collapsed { enlarged = false }
        }
        .onDisappear {
            enlarged = false
            if !preview.finished { preview.clear() }
        }
    }

    private var dismissed: Bool { dismissals.isDismissed(topicID: topicID, deliveryID: deliveryID) }
    /// 접거나 닫거나 일시정지하면 화면 연결을 닫는다.
    private var streaming: Bool { preview.streaming && !dismissed }

    /// 닫기: 이 전달의 미리보기를 숨기고 화면 연결을 닫는다. 새 헤드 전달이 시작되면 그 답 아래에 다시 보인다.
    private func close() {
        enlarged = false
        preview.discard()
        dismissals.dismiss(topicID: topicID, deliveryID: deliveryID)
    }

    private func largeImage(_ size: CGSize) -> some View {
        let document = preview.documentID
        return BrowserPreviewCanvas(pipeline: preview.pipeline, imageSize: size, documentID: document,
            enabled: preview.control != nil && preview.directTouch && preview.actionsEnabled,
            send: { event in
                guard preview.control != nil else { return false }
                return preview.enqueue(event, documentID: document, sendWheel: { proof, seq, distance, point in
                    guard let control = preview.control else { throw CancellationError() }
                    try await client.inputBrowserPreview(topicID: topicID, deliveryID: deliveryID,
                        scrollID: proof, scrollSeq: seq, scroll: distance, x: point.x, y: point.y, control: control)
                }, send: sendInput)
            }, onBlur: { preview.discardKeys() })
    }

    private func sendInput(_ id: String, _ event: SecureInputCenter.ScreenInput) async throws {
        guard let control = preview.control else { throw CancellationError() }
        let input: BrowserPreviewInput
        switch event {
        case .click(let p):
            return try await client.clickBrowserPreview(
                topicID: topicID, deliveryID: deliveryID, frameID: id, x: Double(p.x), y: Double(p.y), control: control)
        case let .wheel(delta, p): input = .scroll(delta, x: Double(p.x), y: Double(p.y))
        case .scroll(let delta): input = .scroll(delta, x: 0.5, y: 0.5)
        case .text(let text): input = .text(text)
        case .key(let key): input = .key(key)
        }
        try await client.inputBrowserPreview(topicID: topicID, deliveryID: deliveryID, frameID: id,
                                             input: input, control: control)
    }

    private var interactionBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if preview.control != nil {
                    Text("입력칸을 클릭하고 키보드로 입력하세요.").font(.caption)
                }
                Spacer(minLength: 8)
                if preview.control != nil {
                    Button("AI에게 권한 넘기기") {
                        Task {
                            await preview.releaseControl { proof in
                                try await client.releaseBrowserPreviewControl(
                                    topicID: topicID, deliveryID: deliveryID, control: proof)
                            }
                        }
                    }
                    .accessibilityIdentifier("chat.browserPreview.release")
                } else {
                    Button("권한 가져오기") {
                        let document = preview.documentID
                        Task {
                            guard enlarged, let document, preview.documentID == document else { return }
                            let proof = BrowserPreviewControl(topicID: topicID, deliveryID: deliveryID)
                            await preview.takeControl(proof) { frame, proof in
                                try await client.takeBrowserPreviewControl(
                                    topicID: topicID, deliveryID: deliveryID, frameID: frame, control: proof)
                            }
                        }
                    }
                    .disabled(preview.takeUnavailableReason != nil)
                    .accessibilityIdentifier("chat.browserPreview.take")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
            .controlSize(.regular)
            .frame(minHeight: 32)
            .disabled(preview.busy)
            Text((preview.control == nil ? preview.takeUnavailableReason : nil) ?? preview.notice ?? " ")
                .font(.caption)
                .lineLimit(1)
                .accessibilityIdentifier("chat.browserPreview.notice")
        }
        .foregroundStyle(palette.cardInk)
        .padding(8)
    }

    private var statusText: String {
        if preview.finished { return "마지막 화면" }
        if preview.reconnecting { return "화면 갱신 중" }
        if preview.paused { return "일시정지" }
        return preview.control != nil ? "사용자 조작 중" : "읽기 전용"
    }

    private func toolbar(expanded: Bool) -> some View {
        HStack(spacing: 6) {
            if !expanded {
                control(preview.collapsed ? "펼치기" : "접기", preview.collapsed ? "chevron.right" : "chevron.down") {
                    enlarged = false
                    preview.toggleCollapse()
                }
            }
            Text(BrowserPreview.title(profile: preview.profile, name: displayName))
                .font(.mono(12, .semibold))
                .truncationMode(.tail)
                .accessibilityIdentifier("chat.browserPreview.owner")
            BrowserOwnerBadge(text: statusText, active: preview.control != nil && preview.directTouch)
            Spacer(minLength: 0)
            if !preview.collapsed {
                if !preview.finished && preview.control == nil && !preview.busy && !preview.reconnecting {
                    control(preview.paused ? "미리보기 재개" : "미리보기 일시정지",
                            preview.paused ? "play.fill" : "pause.fill") {
                        preview.discardKeys()
                        preview.paused.toggle()
                    }
                }
                if expanded {
                    control("작게 보기", "arrow.down.right.and.arrow.up.left") { enlarged = false }
                } else {
                    Button { enlarged = true } label: {
                        Label("크게 보기", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("크게 보기")
                    .accessibilityIdentifier("chat.browserPreview.enlarge")
                }
            }
            if !expanded && !preview.finished {
                control("미리보기 닫기", "xmark", action: close)
                    .accessibilityIdentifier("chat.browserPreview.close")
            }
        }
        .lineLimit(1)
        .foregroundStyle(palette.cardInk)
        .frame(minHeight: 26)
        .padding(6)
    }

    private func control(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
