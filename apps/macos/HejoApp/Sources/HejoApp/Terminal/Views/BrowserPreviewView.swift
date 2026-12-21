import HejoCore
import ImageIO
import SwiftUI

@MainActor @Observable
final class BrowserPreview {
    private(set) var frame: CGImage?
    /// 통신이 끊긴 첫 조회에 한해 표시만 유지한다. 입력과 보관에는 쓰지 않는다.
    private var frozenImage: CGImage?
    @ObservationIgnored private var freezeTimer: Task<Void, Never>?
    var displayedImage: CGImage? { frame ?? frozenImage }
    var reconnecting: Bool { frozenImage != nil }

    func pollDelay(enlarged: Bool) -> Duration {
        if reconnecting { return .milliseconds(300) }
        guard !paused, frame != nil else { return .milliseconds(1500) }
        return enlarged ? .milliseconds(300) : .milliseconds(650)
    }
    /// 지금 보이는 화면의 주인 프로필(헤드 또는 위임받은 직원). 서버가 알려 주지 않으면 nil.
    private(set) var profile: String?
    /// 지금 보이는 화면의 식별자와 페이지 보이는 영역 크기(73차). 구 서버면 nil이고 그때는 누르기·숫자 입력을 숨긴다.
    private(set) var frameID: String?
    private(set) var viewport: CGSize?
    private(set) var collapsed = false
    private(set) var finished = false
    @ObservationIgnored private var lastValid: (image: CGImage, profile: String?)?
    @ObservationIgnored var onAccessLost: ((HejoError) -> Void)?
    var polling: Bool { !finished && !collapsed }
    /// 이 전달에서 화면을 한 번이라도 받았다(74차). 받은 뒤로는 화면이 없어도 상자를 "화면 없음"으로 남기고,
    /// 받기 전에는 상자를 숨긴다(브라우저를 쓰지 않는 헤드 답마다 빈 상자가 생기지 않게).
    private(set) var hasShownFrame = false
    /// 권한 변경이나 단발성 입력 중에는 새 요청을 받지 않고 주기 읽기도 쉰다.
    private(set) var busy = false
    /// 누르기·숫자 입력 결과 안내. 숫자 값은 담지 않는다.
    private(set) var notice: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private(set) var interactionGeneration = 0
    @ObservationIgnored private let decode: @Sendable (Data) -> CGImage?
    var paused = false
    /// 큰 화면에서 이미지를 누르면 브라우저의 같은 자리를 누른다.
    var directTouch = false {
        didSet {
            if !directTouch { discardKeys() }
        }
    }
    @ObservationIgnored private var privateInteraction = false
    private(set) var control: BrowserPreviewControl?
    private static let controlLifetime: Duration = .seconds(15)
    private static let reconnectNotice = "화면 연결을 다시 확인하고 있습니다."
    @ObservationIgnored private var validUntil: ContinuousClock.Instant?
    @ObservationIgnored private var pending: [SecureInputCenter.ScreenInput] = []
    @ObservationIgnored private var inputTask: Task<Void, Never>?
    @ObservationIgnored private var consumedFrameID: String?
    @ObservationIgnored private var wheel: ScreenWheel?
    @ObservationIgnored private var waitingForFrame: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var reader: Task<Void, Never>?
    private(set) var readVersion = 0
    private(set) var draining = false

    var documentID: String? {
        guard let frameID else { return nil }
        return String(frameID.prefix(while: { $0 != "." }))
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
        if frame == nil { return "작업 탭의 화면을 기다리고 있습니다." }
        if !canInteract { return "이 화면에서는 작업 탭을 확인할 수 없습니다." }
        return nil
    }

    /// 증명은 서버가 인계를 확인한 뒤에만 사용한다. 인계 전의 화면은 입력에 쓰지 않는다.
    func takeControl(_ proof: BrowserPreviewControl,
                     send: (String, BrowserPreviewControl) async throws -> Void) async {
        guard takeUnavailableReason == nil, control == nil, let frameID else { return }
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
            notice = nil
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

    private func invalidateFrame(freeze: Bool = false) {
        wheel = nil
        directTouch = false
        freezeTimer?.cancel()
        frozenImage = freeze ? frame : nil
        if frozenImage != nil {
            let limit = min(Duration.seconds(1), validUntil.map { ContinuousClock.now.duration(to: $0) } ?? .seconds(1))
            freezeTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: max(.zero, limit)) } catch { return }
                self?.frozenImage = nil
            }
        }
        frame = nil
        frameID = nil
        viewport = nil
        digits = ""
        paused = false
    }

    private func handleReadFailure(_ error: Error? = nil) {
        invalidateFrame(freeze: controlValid && Self.isTransient(error))
        if (error as? HejoError)?.browserPreviewFailure == .stale || !controlValid {
            lastValid = nil
            endInteraction()
            notice = "조작 권한이 종료되었습니다."
        } else if control == nil {
            if !reconnecting { clear() }
        } else {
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

    /// 휠만 연속 전송한다. 나머지는 처리 순번이 반영된 새 일회 식별자를 기다린다.
    func enqueue(_ event: SecureInputCenter.ScreenInput, frameID: String,
                 sendWheel: SendWheel? = nil,
                 send: @escaping @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void) -> Bool {
        guard directTouch, controlValid, actionsEnabled, self.frameID == frameID, let documentID else { return false }
        if case .click = event, draining || frameID == consumedFrameID || wheel?.awaitingFrame == true {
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
        inputTask = Task { @MainActor in
            defer { draining = false; inputTask = nil; discardKeys() }
            while !pending.isEmpty {
                guard started == interactionGeneration, self.documentID == documentID,
                      directTouch, controlValid, actionsEnabled, let identifier = self.frameID else { return }
                let currentWheel = wheel
                let continuous = pending.first?.isWheel == true && currentWheel != nil
                if identifier == consumedFrameID || (!continuous && currentWheel?.awaitingFrame == true) {
                    await withCheckedContinuation { waitingForFrame = $0 }
                    continue
                }
                let next = pending.removeFirst()
                notice = nil
                do {
                    if case .wheel(let distance, let point) = next, let currentWheel {
                        guard let sendWheel, let seq = currentWheel.reserve(frameID: identifier) else {
                            invalidateFrame()
                            return
                        }
                        try await sendWheel(currentWheel.id, seq, distance, point)
                    } else {
                        if case .click = next, frameID != identifier { return }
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

    /// 서버가 누르기를 지원하는 화면인가(frame_id·width·height가 모두 있음).
    var canInteract: Bool { polling && frame != nil && frameID != nil && viewport != nil }
    /// 지금 누르기·숫자 입력을 보낼 수 있는가. 일시정지 중에는 보이는 화면이 마지막 화면이 아니므로 막는다.
    var actionsEnabled: Bool { canInteract && !paused && !busy }

    init(decode: @escaping @Sendable (Data) -> CGImage? = BrowserPreview.decodeThumbnail) {
        self.decode = decode
    }

    func toggleCollapse() {
        collapsed.toggle()
        clear()
        if finished && !collapsed {
            frame = lastValid?.image
            profile = lastValid?.profile
        }
    }

    /// 저장한 화면은 다시 펼쳐도 입력 대상이 되지 않도록 그림과 주인만 남긴다.
    func finish() -> Int? {
        finished = true
        collapsed = true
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
        clear()
    }

    func clear() {
        generation += 1
        invalidateFrame()
        profile = nil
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
        digits = ""
        directTouch = false
        notice = nil
    }

    func refresh(_ fetch: () async throws -> Data?) async {
        await refreshFrame { try await fetch().map { BrowserPreviewFrame(jpeg: $0) } }
    }

    /// 창 크기·권한이 바뀌면 이전 GET의 소비가 끝난 뒤 다음 GET을 시작한다.
    func watch(enlarged: Bool,
               fetch: @escaping @MainActor () async throws -> BrowserPreviewFrame?,
               open: @escaping @MainActor (BrowserPreviewControl?) async throws
                   -> AsyncThrowingStream<BrowserPreviewFrame?, Error>) async {
        guard !busy, !Task.isCancelled else { return }
        let previous = reader
        previous?.cancel()
        let task = Task { @MainActor in
            await previous?.value
            while polling && !Task.isCancelled && !busy {
                if enlarged {
                    await receive(open)
                } else {
                    await refreshFrame(fetch)
                }
                do { try await Task.sleep(for: pollDelay(enlarged: enlarged)) }
                catch { return }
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

    private func receive(_ open: @MainActor (BrowserPreviewControl?) async throws
                         -> AsyncThrowingStream<BrowserPreviewFrame?, Error>) async {
        let manual = control != nil
        defer {
            if manual, wheel != nil { invalidateFrame(freeze: controlValid) }
        }
        do {
            let stream = try await open(control)
            var count = 0
            for try await result in stream {
                guard !Task.isCancelled, polling, manual == (control != nil) else { return }
                count += 1
                await refreshFrame { result }
                guard manual == (control != nil) else { return }
            }
            // 구 서버는 한 장의 JSON을 보낸 뒤 정상 종료한다.
            if count != 1 && !Task.isCancelled { handleReadFailure(URLError(.networkConnectionLost)) }
        } catch {
            guard !Task.isCancelled, polling, !lostAccess(error) else { return }
            handleReadFailure(error)
        }
    }

    func refreshFrame(_ fetch: () async throws -> BrowserPreviewFrame?) async {
        guard polling, !Task.isCancelled else { return }
        if !controlValid {
            handleReadFailure()
            return
        }
        generation += 1
        let started = generation
        let result: BrowserPreviewFrame?
        do {
            result = try await fetch()
        } catch {
            guard started == generation, !Task.isCancelled else { return }
            if !lostAccess(error) { handleReadFailure(error) }
            return
        }
        guard started == generation, !Task.isCancelled else { return }
        // 그림 풀기는 메인 스레드 밖에서 하고, 그동안 사라짐·접기·취소가 있었으면 결과를 버린다.
        var image: CGImage?
        if let id = result?.frameID, id == frameID, let frame {
            // 같은 일회 권한은 동일한 그림의 연결 확인에도 쓰인다.
            image = frame
        } else if let data = result?.jpeg {
            let decode = self.decode
            image = await Task.detached(priority: .userInitiated) { decode(data) }.value
            guard started == generation, !Task.isCancelled else { return }
        }
        // 일시정지 중에도 전용 탭 종료나 권한 상실을 반영한다.
        guard let result, let image else {
            handleReadFailure()
            return
        }
        if control != nil {
            guard controlValid, result.isInteractive else { handleReadFailure(); return }
            validUntil = .now + Self.controlLifetime
            directTouch = true
            if notice == Self.reconnectNotice { notice = nil }
        }
        // 화면 주인이 바뀌면(헤드 → 직원) 일시정지한 이전 주인의 화면을 계속 보이지 않는다.
        if paused, result.profile != profile {
            paused = false
        }
        hasShownFrame = true
        if !paused {
            freezeTimer?.cancel()
            frozenImage = nil
            frame = image
            profile = result.profile
            if !privateInteraction && !directTouch { lastValid = (image, result.profile) }
            // 식별자는 보이는 화면과 늘 같은 장의 것이어야 한다(누른 자리가 그 화면 기준이다).
            let previousDocument = documentID
            frameID = result.frameID
            let size = result.width.flatMap { w in result.height.map { CGSize(width: w, height: $0) } }
            if previousDocument != documentID || viewport != size {
                discardKeys()
                wheel = nil
            } else if wheel?.id != result.scrollID {
                if consumedFrameID != nil {
                    pending.removeAll { !$0.isTyping }
                } else { discardKeys() }
                wheel = nil
            }
            if control != nil, let id = result.scrollID, let sequence = result.scrollSeq, let frameID {
                if wheel == nil { wheel = ScreenWheel(id: id, sequence: sequence) }
                wheel?.receive(sequence: sequence, frameID: frameID)
            }
            if consumedFrameID != frameID {
                consumedFrameID = nil
                wakeInput()
            }
            viewport = size
        }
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
        notice = nil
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
        notice = nil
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

    nonisolated static func decodeThumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // 압축 파일 크기와 별도로 표시용 비트맵도 제한한다.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1700,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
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
        let polling: Bool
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
                    } else if let frame = preview.displayedImage {
                        Image(decorative: frame, scale: 1)
                            .resizable().scaledToFit()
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
                        if let image = preview.displayedImage {
                            largeImage(image)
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
        .task(id: ReadID(polling: polling, enlarged: enlarged, version: preview.readVersion)) {
            guard polling else { return }
            await preview.watch(enlarged: enlarged) {
                try await client.browserPreviewFrame(topicID: topicID, deliveryID: deliveryID)
            } open: { proof in
                try await client.browserPreviewStream(topicID: topicID, deliveryID: deliveryID, control: proof)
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
    /// 접거나 닫으면 화면 요청을 멈춘다.
    private var polling: Bool { preview.polling && !dismissed }

    /// 닫기: 이 전달의 미리보기를 숨기고 폴링을 멈춘다. 새 헤드 전달이 시작되면 그 답 아래에 다시 보인다.
    private func close() {
        enlarged = false
        preview.discard()
        dismissals.dismiss(topicID: topicID, deliveryID: deliveryID)
    }

    private func largeImage(_ image: CGImage) -> some View {
        let id = preview.frameID
        return BrowserPreviewCanvas(image: image, documentID: preview.documentID, frameID: id,
            enabled: preview.control != nil && preview.directTouch && preview.actionsEnabled,
            send: { event in
                guard let id, preview.control != nil else { return false }
                return preview.enqueue(event, frameID: id, sendWheel: { proof, seq, distance, point in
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
