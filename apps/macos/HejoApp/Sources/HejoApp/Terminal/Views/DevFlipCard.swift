// 관제실과 개발실의 작업 영역 전환과 AppKit 입력 관측.
import AppKit
import Observation
import SwiftUI

/// 뒤집기 상태를 채팅 카드·머리 카드·개발실 창이 함께 보는 상자.
@MainActor @Observable
final class DevFlipModel {
    private(set) var state = DevFlipState()
    /// 뒤집기가 끝나거나 뒷면 채팅이 뒤늦게 열릴 때마다 하나씩 는다. 카드가 이 값을 보고 보이는 쪽 입력창에 초점을 준다.
    private(set) var focusRequest = 0
    private(set) var focusScope = 0
    @ObservationIgnored fileprivate var appliedFocus = 0
    private var focusAfterGap: String?
    private var restoredFocusOnDev = false
    private var focusOnReveal = false
    /// 사용자가 카드 밖의 글 칸(프로젝트 찾기 등)에 쓰고 있는가. 카드가 창에 올라가면 `DevFlipAnchorView`가 잇는다.
    @ObservationIgnored fileprivate(set) var typingElsewhere: () -> Bool = { false }

    // 조합 중인 글이 아직 초안 모델에 반영되지 않은 순간도 지킨다.
    @ObservationIgnored fileprivate(set) var composingInCard: () -> Bool = { false }
    @ObservationIgnored fileprivate(set) var finishComposerTransition: () -> Void = {}
    @ObservationIgnored fileprivate(set) var captureInput: () -> [DevFlipInputImage] = { [] }
    @ObservationIgnored fileprivate(set) var restoreInput: () -> Void = {}

    /// `paired`가 `nil`이면 고른 주제의 내용이 아직 없다(`DevFlipState.sync`).
    func sync(topicID: String?, paired: Bool?) {
        if topicID != state.topicID || paired == false {
            if topicID != state.topicID || state.paired {
                focusScope += 1
                appliedFocus = focusRequest
            }
            focusAfterGap = nil
            restoredFocusOnDev = false
            focusOnReveal = false
        }
        if paired == nil, state.topicID == topicID, state.blocksInput { focusAfterGap = topicID }
        var next = state
        next.sync(topicID: topicID, paired: paired)
        if next != state { state = next }
        if paired == true, focusAfterGap == topicID, focusAfterGap != nil {
            focusAfterGap = nil
            restoreFocus()
        }
    }

    /// 뒤집기를 시작한다. 숨은 입력창으로 글쇠가 가지 않게 초점을 먼저 뗀다(조합 중인 글자도 이때 초안에 확정된다).
    func flip(reduceMotion: Bool, clearFocus: () -> Void) {
        guard state.canFlip else { return }
        restoredFocusOnDev = false
        clearFocus()
        state.flip(reduceMotion: reduceMotion)
        if !state.blocksInput { focusRequest += 1 }
    }

    func markSeen(_ requests: Set<String>) {
        state.markSeen(requests)
    }

    /// 앞면 요청을 보고 필요하면 스스로 뒤집는다(`DevFlipState.follow`). 초점을 떼는 것은 보통 뒤집기와 같지만,
    /// 사용자가 누른 것이 아니므로 카드 밖에서 쓰던 글 칸의 초점은 빼앗지 않는다.
    func follow(requests: Set<String>, held: Bool, reduceMotion: Bool, clearFocus: () -> Void) {
        var next = state
        let turned = next.follow(requests: requests, held: held || composingInCard(), reduceMotion: reduceMotion)
        if turned { restoredFocusOnDev = false }
        if turned, !typingElsewhere() { clearFocus() }
        if next != state { state = next }
        if turned, !state.blocksInput { focusRequest += 1 }
    }

    /// 뒷면 채팅이 준비됐다. 이미 뒤집어 '여는 중' 글을 보고 있었으면 그때는 입력창이 없었으므로 초점을 다시 준다.
    /// 도는 중이면 끝날 때 어차피 준다.
    func backReady() {
        guard state.side == .dev, !state.blocksInput, focusAfterGap == nil, !focusOnReveal else { return }
        if restoredFocusOnDev {
            restoredFocusOnDev = false
            return
        }
        focusRequest += 1
    }

    func setVisible(_ visible: Bool) {
        if !visible, state.cancel() {
            focusOnReveal = true
        } else if visible, focusOnReveal {
            focusOnReveal = false
            restoreFocus()
        }
    }

    /// 입력창이 뒤늦게 준비돼도 이미 낸 복귀 요청으로 초점을 맞춘다.
    private func restoreFocus() {
        restoredFocusOnDev = state.side == .dev
        focusRequest += 1
    }

    func reachHalf(turn: Int) -> Bool { state.reachHalf(turn: turn) }

    func finish(turn: Int) {
        if state.finish(turn: turn) { focusRequest += 1 }
    }
}

/// 일반 대화·금융·라이트가 함께 쓰는 채팅 카드의 바탕과 창 관측.
struct DevFlipCard<Content: View>: View {
    let onWindowVisible: (Bool) -> Void
    let onSheet: (Bool) -> Void
    let content: Content
    @Environment(\.palette) private var palette

    init(onWindowVisible: @escaping (Bool) -> Void = { _ in }, onSheet: @escaping (Bool) -> Void = { _ in },
         @ViewBuilder content: () -> Content) {
        self.onWindowVisible = onWindowVisible
        self.onSheet = onSheet
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        content
            .background(shape.fill(palette.cardBackground))
            .overlay(shape.strokeBorder(palette.cardBorder, lineWidth: 1))
            .background(DevFlipAnchor(flip: nil, focusRequest: 0, onWindowVisible: onWindowVisible, onSheet: onSheet))
    }
}

/// 회전은 작업 영역에 한 번만 적용한다. AppKit 입력은 회전 중 메모리 그림으로 나타낸다.
struct DevFlipSurface: ViewModifier {
    let flip: DevFlipModel
    var onWindowVisible: (Bool) -> Void = { _ in }
    var onSheet: (Bool) -> Void = { _ in }
    var onInput: ((DevFlipInputState) -> Void)?
    var focusReady = true
    @Local private var angle = 0.0
    @Local private var scale = 1.0
    @Local private var images: [DevFlipInputImage] = []

    init(flip: DevFlipModel, onWindowVisible: @escaping (Bool) -> Void = { _ in },
         onSheet: @escaping (Bool) -> Void = { _ in }, onInput: ((DevFlipInputState) -> Void)? = nil,
         focusReady: Bool = true) {
        self.flip = flip
        self.onWindowVisible = onWindowVisible
        self.onSheet = onSheet
        self.onInput = onInput
        self.focusReady = focusReady
    }

    func body(content: Content) -> some View {
        let turning = flip.state.blocksInput
        content
            .disabled(turning)
            .allowsHitTesting(!turning)
            .accessibilityHidden(turning)
            .overlay(alignment: .topLeading) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, picture in
                    Image(nsImage: picture.image)
                        .resizable()
                        .frame(width: picture.frame.width, height: picture.frame.height)
                        .offset(x: picture.frame.minX, y: picture.frame.minY)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: DevFlipMetrics.perspective)
            .scaleEffect(scale)
            .background(DevFlipAnchor(flip: flip, focusRequest: flip.focusRequest, onWindowVisible: onWindowVisible,
                                      onSheet: onSheet, onInput: onInput, focusReady: focusReady))
            .onChange(of: flip.state.turn) { _, turn in
                if flip.state.phase == .firstHalf { rotate(turn: turn) } else { stop() }
            }
            .onDisappear { flip.setVisible(false); stop() }
    }

    private func rotate(turn: Int) {
        let direction = flip.state.side == .tower ? 1.0 : -1.0
        images = flip.captureInput()
        withAnimation(DevFlipMetrics.depart) {
            angle = direction * 90
            scale = DevFlipMetrics.scale
        } completion: {
            guard flip.reachHalf(turn: turn) else { return }
            flip.restoreInput()
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                angle = -direction * 90
                images = []
            }
            // 면을 바꾼 다음 AppKit이 새 입력을 배치할 기회를 준다.
            DispatchQueue.main.async {
                guard flip.state.turn == turn, flip.state.phase == .secondHalf else { return }
                images = flip.captureInput()
                withAnimation(DevFlipMetrics.arrive) {
                    angle = 0
                    scale = 1
                } completion: {
                    guard flip.state.turn == turn, flip.state.phase == .secondHalf else { return }
                    stop()
                    flip.finish(turn: turn)
                }
            }
        }
    }

    private func stop() {
        flip.restoreInput()
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            angle = 0
            scale = 1
            images = []
        }
    }
}

enum DevFlipMetrics {
    static let firstHalf = 0.180
    static let secondHalf = 0.225
    static let scale = 0.82
    static let perspective: CGFloat = 0.45
    static var depart: Animation { .timingCurve(0.45, 0, 0.85, 0.62, duration: firstHalf) }
    static var arrive: Animation { .timingCurve(0.15, 0.48, 0.25, 1, duration: secondHalf) }
}

struct DevFlipInputImage {
    let frame: CGRect
    let image: NSImage
}

struct DevFlipInputState: Equatable {
    var composing = false
    var typingElsewhere = false
}

/// 카드 뒤에 깔린 빈 뷰. 뒤집기가 끝나면 카드 위의 입력칸에 초점을 주고, 창이 가려졌는지와 시트가 떴는지 알린다.
/// 앞면과 뒷면의 입력창이 모두 `ComposerNSTextView`이고 한 번에 하나만 올라가 있어 면을 가리지 않고 찾는다.
private struct DevFlipAnchor: NSViewRepresentable {
    let flip: DevFlipModel?
    let focusRequest: Int
    let onWindowVisible: (Bool) -> Void
    let onSheet: (Bool) -> Void
    var onInput: ((DevFlipInputState) -> Void)?
    var focusReady = true
    /// 채팅 카드가 막혔는가(설정·금융 화면에 가려짐). 카드가 도는 동안의 막힘은 안쪽에만 걸려 여기에 오지 않는다.
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> DevFlipAnchorView {
        let view = DevFlipAnchorView(frame: .zero)
        view.setAccessibilityElement(false)
        view.focusRequest = focusRequest
        view.appliedFocus = flip?.appliedFocus ?? 0
        view.focusScope = flip?.focusScope ?? 0
        view.flip = flip
        flip?.composingInCard = { [weak view] in view?.hasMarkedText ?? false }
        flip?.finishComposerTransition = { [weak view] in view?.finishComposerTransition() }
        flip?.typingElsewhere = { [weak view] in view?.typingElsewhere ?? false }
        flip?.captureInput = { [weak view] in view?.captureInput() ?? [] }
        flip?.restoreInput = { [weak view] in view?.restoreInput() }
        return view
    }

    func updateNSView(_ view: DevFlipAnchorView, context: Context) {
        view.onWindowVisible = onWindowVisible
        view.onSheet = onSheet
        view.onInput = onInput
        view.allowsFocus = enabled && focusReady
        let scope = flip?.focusScope ?? 0
        if view.focusScope != scope, view.focusRequest == focusRequest { view.finishFocusRequest() }
        view.focusScope = scope
        view.focusRequest = focusRequest
        guard view.appliedFocus != focusRequest, view.allowsFocus else { return }
        // SwiftUI가 바뀐 면을 다 올린 뒤에 초점을 준다.
        DispatchQueue.main.async { [weak view] in
            guard let view, view.focusRequest == focusRequest, view.focusScope == scope else { return }
            view.focusComposer()
        }
    }
}

final class DevFlipAnchorView: NSView {
    var focusRequest = 0
    var appliedFocus = 0
    var focusScope = 0
    /// 거짓이면 초점 요청을 흘려보낸다(가려진 입력창이 글쇠를 받지 않게).
    var allowsFocus = true
    var onWindowVisible: ((Bool) -> Void)?
    var onSheet: ((Bool) -> Void)?
    var onInput: ((DevFlipInputState) -> Void)? {
        didSet {
            if (oldValue == nil) != (onInput == nil) {
                reportedInput = DevFlipInputState()
                updateInputMonitor()
                responderChanged()
            }
        }
    }
    fileprivate var flip: DevFlipModel?
    private var reportedVisible: Bool?
    private var reportedSheet: Bool?
    private var reportedInput = DevFlipInputState()
    private var eventMonitor: Any?
    private var hiddenEditors: [NSView] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateInputMonitor()
        let center = NotificationCenter.default
        let changes: [(NSNotification.Name, Selector)] = [
            (NSWindow.didChangeOcclusionStateNotification, #selector(occlusionChanged)),
            (NSWindow.willBeginSheetNotification, #selector(sheetChanged)),
            (NSWindow.didEndSheetNotification, #selector(sheetChanged)),
            (NSWindow.didResignKeyNotification, #selector(responderChanged)),
        ]
        for (name, _) in changes { center.removeObserver(self, name: name, object: nil) }
        guard let window else {
            restoreInput()
            responderChanged()
            return
        }
        for (name, action) in changes { center.addObserver(self, selector: action, name: name, object: window) }
        // 올리는 도중에 SwiftUI 상태를 바꾸지 않게 한 박자 늦춘다.
        DispatchQueue.main.async { [weak self] in
            self?.reportVisible()
            self?.reportSheet()
            self?.focusComposer()
        }
    }

    @objc private func occlusionChanged() { reportVisible() }

    private func updateInputMonitor() {
        guard onInput != nil, window != nil else {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
            return
        }
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown]) { [weak self] event in
            if let self, event.window === self.window { self.responderChanged() }
            return event
        }
    }

    @objc private func responderChanged() {
        DispatchQueue.main.async { [weak self] in self?.reportInput() }
    }

    /// 붙기 직전에 오는 알림이라 `attachedSheet`는 다음 런루프에서 읽는다.
    @objc private func sheetChanged() {
        DispatchQueue.main.async { [weak self] in self?.reportSheet() }
    }

    private func reportVisible() {
        guard let window else { return }
        let visible = window.occlusionState.contains(.visible)
        guard visible != reportedVisible else { return }
        reportedVisible = visible
        if !visible, flip != nil { finishComposerTransition() }
        onWindowVisible?(visible)
    }

    private func reportSheet() {
        guard let window else { return }
        let open = window.attachedSheet != nil
        guard open != reportedSheet else { return }
        reportedSheet = open
        onSheet?(open)
    }

    /// 카드 밖의 글 칸이 초점을 갖고 있는가.
    fileprivate var typingElsewhere: Bool {
        guard let window, let text = window.firstResponder as? NSText, text.window === window else { return false }
        return !(text is ComposerNSTextView) || !containsInput(text)
    }

    fileprivate var hasMarkedText: Bool {
        guard let editor = window?.firstResponder as? NSTextView, containsInput(editor) else { return false }
        return editor.hasMarkedText()
    }

    fileprivate func finishComposerTransition() {
        guard let editor = window?.firstResponder as? ComposerNSTextView, containsInput(editor) else { return }
        editor.finishMarkedTextForTransition()
    }

    private func containsInput(_ view: NSView) -> Bool {
        convert(bounds, to: nil).intersects(view.convert(view.bounds, to: nil))
    }

    private func reportInput() {
        guard let onInput else { return }
        let input = DevFlipInputState(composing: hasMarkedText, typingElsewhere: typingElsewhere)
        guard input != reportedInput else { return }
        reportedInput = input
        onInput(input)
    }

    fileprivate func captureInput() -> [DevFlipInputImage] {
        restoreInput()
        guard let root = window?.contentView else { return [] }
        let area = convert(bounds, to: nil)
        var images: [DevFlipInputImage] = []
        func capture(_ view: NSView) {
            guard !view.isHidden else { return }
            if view is ComposerNSTextView || view is NSTextField && (view as? NSTextField)?.isEditable == true {
                let visible = view.visibleRect
                let frame = view.convert(visible, to: nil).intersection(area)
                guard !frame.isEmpty, !frame.isNull else { return }
                let rect = view.convert(frame, from: nil)
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) {
                    view.cacheDisplay(in: rect, to: bitmap)
                    let image = NSImage(size: frame.size)
                    image.addRepresentation(bitmap)
                    images.append(DevFlipInputImage(frame: CGRect(x: frame.minX - area.minX, y: area.maxY - frame.maxY,
                                                                  width: frame.width, height: frame.height), image: image))
                }
                hiddenEditors.append(view)
                view.isHidden = true
                return
            }
            for child in view.subviews { capture(child) }
        }
        capture(root)
        return images
    }

    fileprivate func restoreInput() {
        for editor in hiddenEditors { editor.isHidden = false }
        hiddenEditors.removeAll()
    }

    fileprivate func finishFocusRequest() {
        appliedFocus = focusRequest
        if let flip, flip.focusRequest == focusRequest, flip.focusScope == focusScope {
            flip.appliedFocus = focusRequest
        }
    }

    func focusComposer() {
        // 끝나자마자 다시 도는 중이면(자동 뒤집기) 그 회전이 끝날 때 준다.
        guard focusRequest != appliedFocus, allowsFocus, window?.isVisible == true,
              let flip, flip.focusRequest == focusRequest, flip.focusScope == focusScope,
              !flip.state.blocksInput else { return }
        if typingElsewhere { finishFocusRequest(); return }
        guard let window, let root = window.contentView else { return }
        let area = convert(bounds, to: nil)
        func search(_ view: NSView) -> ComposerNSTextView? {
            if let text = view as? ComposerNSTextView, text.isEditable, !text.isHiddenOrHasHiddenAncestor,
               area.intersects(text.convert(text.bounds, to: nil)) { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        if let composer = search(root), window.makeFirstResponder(composer) { finishFocusRequest() }
    }
}
