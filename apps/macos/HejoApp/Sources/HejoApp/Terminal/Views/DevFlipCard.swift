// 헤드 채팅에서 개발하기: 채팅 카드의 겉모양과 뒤집기.
// 입력창·끌어 놓기 영역·브라우저 화면은 AppKit 뷰라 `rotation3DEffect`로 함께 돌지 않는다.
// 그래서 도는 것은 카드의 바탕과 테두리뿐이고, 내용은 도는 동안 숨겼다가 절반 지점에서 바꿔 끼운다.
import AppKit
import Observation
import SwiftUI

/// 뒤집기 상태를 채팅 카드·머리 카드·개발실 창이 함께 보는 상자.
@MainActor @Observable
final class DevFlipModel {
    private(set) var state = DevFlipState()
    /// 뒤집기가 끝나거나 뒷면 채팅이 뒤늦게 열릴 때마다 하나씩 는다. 카드가 이 값을 보고 보이는 쪽 입력창에 초점을 준다.
    private(set) var focusRequest = 0
    /// 사용자가 카드 밖의 글 칸(프로젝트 찾기 등)에 쓰고 있는가. 카드가 창에 올라가면 `DevFlipAnchorView`가 잇는다.
    @ObservationIgnored fileprivate(set) var typingElsewhere: () -> Bool = { false }

    // 조합 중인 글이 아직 초안 모델에 반영되지 않은 순간도 지킨다.
    @ObservationIgnored fileprivate(set) var composingInCard: () -> Bool = { false }

    /// `paired`가 `nil`이면 고른 주제의 내용이 아직 없다(`DevFlipState.sync`).
    func sync(topicID: String?, paired: Bool?) {
        var next = state
        next.sync(topicID: topicID, paired: paired)
        if next != state { state = next }
    }

    /// 뒤집기를 시작한다. 숨은 입력창으로 글쇠가 가지 않게 초점을 먼저 뗀다(조합 중인 글자도 이때 초안에 확정된다).
    func flip(reduceMotion: Bool, clearFocus: () -> Void) {
        guard state.canFlip else { return }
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
        if turned, !typingElsewhere() { clearFocus() }
        if next != state { state = next }
        if turned, !state.blocksInput { focusRequest += 1 }
    }

    /// 뒷면 채팅이 준비됐다. 이미 뒤집어 '여는 중' 글을 보고 있었으면 그때는 입력창이 없었으므로 초점을 다시 준다.
    /// 도는 중이면 끝날 때 어차피 준다.
    func backReady() {
        guard state.side == .dev, !state.blocksInput else { return }
        focusRequest += 1
    }

    func reachHalf(turn: Int) -> Bool { state.reachHalf(turn: turn) }

    func finish(turn: Int) {
        if state.finish(turn: turn) { focusRequest += 1 }
    }
}

/// 채팅 카드의 바탕과 테두리. `active`(뒤집을 짝이 있음)가 아니면 돌지 않는 보통 카드다.
struct DevFlipCard<Content: View>: View {
    private let flip: DevFlipModel
    private let active: Bool
    private let onWindowVisible: (Bool) -> Void
    private let onSheet: (Bool) -> Void
    private let content: Content
    @Environment(\.palette) private var palette
    @Local private var angle = 0.0

    /// 일반 채팅에서도 미니 모니터가 창 가림과 시트 표시 여부를 관측한다.
    init(flip: DevFlipModel, active: Bool, onWindowVisible: @escaping (Bool) -> Void = { _ in },
         onSheet: @escaping (Bool) -> Void = { _ in }, @ViewBuilder content: () -> Content) {
        self.flip = flip
        self.active = active
        self.onWindowVisible = onWindowVisible
        self.onSheet = onSheet
        self.content = content()
    }

    var body: some View {
        let turning = active && flip.state.blocksInput
        let shape = RoundedRectangle(cornerRadius: 16)
        content
            // 내용 전체에 `.transaction` 수식을 걸지 않는다: 걸어 두면 뒤집지 않을 때도 대화 목록의 높이 고침이 늦어져
            // 문서 끝까지 내린 자리를 잃는다(`MessageFollowScrollTests`). 면은 회전 완료 알림 안에서 움직임 없이 바뀌므로
            // 두 면이 겹쳐 올라가지 않는다(`DevFlipCardTests`가 입력창 수로 확인한다).
            .opacity(turning ? 0 : 1)
            .disabled(turning)
            .allowsHitTesting(!turning)
            .background { face(shape.fill(palette.cardBackground)) }
            .overlay { face(shape.strokeBorder(palette.cardBorder, lineWidth: 1)) }
            .background {
                DevFlipAnchor(flip: flip, focusRequest: flip.focusRequest, onWindowVisible: onWindowVisible, onSheet: onSheet)
            }
            .onChange(of: flip.state.turn) { _, turn in
                if flip.state.phase == .firstHalf { rotate(turn: turn) } else { stop() }
            }
    }

    @ViewBuilder private func face(_ view: some View) -> some View {
        if active {
            view.rotation3DEffect(
                .degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: DevFlipMetrics.perspective)
        } else {
            view
        }
    }

    /// 90도까지 돌고, 내용을 바꾼 뒤 반대쪽 -90도에서 돌아 들어온다(글자판 `FlapCell`과 같은 방식).
    private func rotate(turn: Int) {
        withAnimation(.easeIn(duration: DevFlipMetrics.firstHalf)) { angle = 90 } completion: {
            guard flip.reachHalf(turn: turn) else { return }
            angle = -90
            withAnimation(.easeOut(duration: DevFlipMetrics.secondHalf)) { angle = 0 } completion: {
                flip.finish(turn: turn)
            }
        }
    }

    /// 도는 중에 짝이 사라지거나 주제가 바뀌었다: 움직임 없이 제자리로 둔다.
    private func stop() {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { angle = 0 }
    }
}

/// 확정 시안의 회전 시간(0.22초·0.24초)과 원근(1600px).
enum DevFlipMetrics {
    static let firstHalf = 0.22
    static let secondHalf = 0.24
    static let perspective: CGFloat = 0.45
}

/// 카드 뒤에 깔린 빈 뷰. 뒤집기가 끝나면 카드 위의 입력칸에 초점을 주고, 창이 가려졌는지와 시트가 떴는지 알린다.
/// 앞면과 뒷면의 입력창이 모두 `ComposerNSTextView`이고 한 번에 하나만 올라가 있어 면을 가리지 않고 찾는다.
private struct DevFlipAnchor: NSViewRepresentable {
    let flip: DevFlipModel
    let focusRequest: Int
    let onWindowVisible: (Bool) -> Void
    let onSheet: (Bool) -> Void
    /// 채팅 카드가 막혔는가(설정·금융 화면에 가려짐). 카드가 도는 동안의 막힘은 안쪽에만 걸려 여기에 오지 않는다.
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> DevFlipAnchorView {
        let view = DevFlipAnchorView(frame: .zero)
        view.setAccessibilityElement(false)
        view.focusRequest = focusRequest
        view.flip = flip
        flip.composingInCard = { [weak view] in
            guard let view, let text = view.window?.firstResponder as? NSTextView,
                  !view.typingElsewhere else { return false }
            return text.hasMarkedText()
        }
        flip.typingElsewhere = { [weak view] in view?.typingElsewhere ?? false }
        return view
    }

    func updateNSView(_ view: DevFlipAnchorView, context: Context) {
        view.onWindowVisible = onWindowVisible
        view.onSheet = onSheet
        view.allowsFocus = enabled
        guard view.focusRequest != focusRequest else { return }
        view.focusRequest = focusRequest
        // SwiftUI가 바뀐 면을 다 올린 뒤에 초점을 준다.
        DispatchQueue.main.async { [weak view] in view?.focusComposer() }
    }
}

final class DevFlipAnchorView: NSView {
    var focusRequest = 0
    /// 거짓이면 초점 요청을 흘려보낸다(가려진 입력창이 글쇠를 받지 않게).
    var allowsFocus = true
    var onWindowVisible: ((Bool) -> Void)?
    var onSheet: ((Bool) -> Void)?
    fileprivate var flip: DevFlipModel?
    private var reportedVisible: Bool?
    private var reportedSheet: Bool?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        let changes: [(NSNotification.Name, Selector)] = [
            (NSWindow.didChangeOcclusionStateNotification, #selector(occlusionChanged)),
            (NSWindow.willBeginSheetNotification, #selector(sheetChanged)),
            (NSWindow.didEndSheetNotification, #selector(sheetChanged)),
        ]
        for (name, _) in changes { center.removeObserver(self, name: name, object: nil) }
        guard let window else { return }
        for (name, action) in changes { center.addObserver(self, selector: action, name: name, object: window) }
        // 올리는 도중에 SwiftUI 상태를 바꾸지 않게 한 박자 늦춘다.
        DispatchQueue.main.async { [weak self] in
            self?.reportVisible()
            self?.reportSheet()
        }
    }

    @objc private func occlusionChanged() { reportVisible() }

    /// 붙기 직전에 오는 알림이라 `attachedSheet`는 다음 런루프에서 읽는다.
    @objc private func sheetChanged() {
        DispatchQueue.main.async { [weak self] in self?.reportSheet() }
    }

    private func reportVisible() {
        guard let window else { return }
        let visible = window.occlusionState.contains(.visible)
        guard visible != reportedVisible else { return }
        reportedVisible = visible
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
        guard let text = window?.firstResponder as? NSText else { return false }
        return !convert(bounds, to: nil).intersects(text.convert(text.bounds, to: nil))
    }

    func focusComposer() {
        // 끝나자마자 다시 도는 중이면(자동 뒤집기) 그 회전이 끝날 때 준다.
        guard allowsFocus, flip?.state.blocksInput != true, !typingElsewhere else { return }
        guard let window, let root = window.contentView else { return }
        let area = convert(bounds, to: nil)
        func search(_ view: NSView) -> ComposerNSTextView? {
            if let text = view as? ComposerNSTextView, text.isEditable, !text.isHiddenOrHasHiddenAncestor,
               area.intersects(text.convert(text.bounds, to: nil)) { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        if let composer = search(root) { window.makeFirstResponder(composer) }
    }
}
