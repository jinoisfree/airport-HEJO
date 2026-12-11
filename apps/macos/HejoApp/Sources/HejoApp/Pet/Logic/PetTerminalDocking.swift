// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 placePet·beginChatDrag·moveChatDrag·endPetDrag·resize 흐름과 PetLayout.swift의 PetPlacement).
// 변경: 원본은 펫 패널 하나가 대화창을 품어 펫·대화창이 한 창이었다. 새 HEJO의 터미널은 별도 창(`PetTerminalHost`)이라 같은 계산
// (`PetPlacement(expanded:)`·`dragged(by:)`)을 두 창의 프레임으로 나눠 적용한다. 원본에 없던 것: 창을 끌면 펫이 따라오고(창 이동 알림),
// 창 크기를 바꾸면 펫이 머리 위 같은 가로 비율 자리에 다시 앉으며(원본은 펫 기준으로만 창을 바꿨다), 이동 알림이 서로를 되부르지 않게
// 막고, 전체 화면 창은 따라가지 않는다. 창 위치는 저장하지 않고 펫 위치만 저장한다(창 크기는 `PetSettings.terminalSize`).
import AppKit

/// 창 프레임과 펫 자리 사이의 순수 계산.
enum PetDockGeometry {
    /// 펫 발 중심이 창 가로에서 차지하는 비율(0이 왼쪽 끝, 1이 오른쪽 끝). 창 너비가 0이면 0.5.
    static func ratio(sprite: CGRect, frame: CGRect) -> CGFloat {
        guard frame.width > 0 else { return 0.5 }
        return (PetLayout.visibleSprite(in: sprite).midX - frame.minX) / frame.width
    }

    /// 창 프레임이 바뀐 뒤 펫이 앉을 스프라이트 원점: 발 중심은 창 가로 `ratio` 자리, 세로는 창 머리(아래에 둔 창)나 창 밑변 바로 아래(위에 둔 창).
    static func seatedOrigin(frame: CGRect, ratio: CGFloat, scale: CGFloat, below: Bool) -> CGPoint {
        let cell = CGRect(origin: .zero, size: PetLayout(scale: scale).spriteSize)
        let foot = PetLayout.visibleSprite(in: cell)
        let body = PetLayout.placementSprite(in: cell)
        let x = frame.minX + ratio * frame.width - foot.midX
        let y = below ? frame.maxY - PetLayout.headerPerch - body.minY : frame.minY - 8 - cell.height
        return CGPoint(x: x, y: y)
    }

    /// 창이 펫 아래에 있다(펫이 창 머리에 앉았다).
    static func isBelow(frame: CGRect, sprite: CGRect) -> Bool { frame.midY < sprite.midY }

    /// 줄어든 프레임을 선호 크기로 되돌려 시작점을 만든다. 펫과 맞닿은 변(아래 창은 윗변, 위 창은 밑변)과 왼쪽 변은 그대로 둔다.
    static func restored(_ frame: CGRect, preferred: CGSize, below: Bool) -> CGRect {
        CGRect(x: frame.minX, y: below ? frame.maxY - preferred.height : frame.minY, width: preferred.width, height: preferred.height)
    }

    /// 화면이 좁아 최소 크기보다 줄어든 창을 최소 크기로 키우고 보이는 영역 안으로 넣는다(영역이 최소보다 작으면 영역 크기).
    static func enforcingMinimum(_ frame: CGRect, minimum: CGSize, in visible: CGRect) -> CGRect {
        let width = min(max(frame.width, minimum.width), visible.width)
        let height = min(max(frame.height, minimum.height), visible.height)
        guard width != frame.width || height != frame.height else { return frame }
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 펫과 터미널 창을 붙여 다니게 하는 쪽. 펫 쪽 동작(위치 놓기)은 클로저로 받고, 창 쪽은 `PetTerminalHost`로 다룬다.
///
/// 이동은 항상 한 방향이다. 펫을 끌면 이쪽이 창 프레임을 쓰고(`applying` 동안 창 알림은 무시), 창을 끌면 알림 한 번에 펫만 옮긴다.
/// 어느 쪽도 상대를 다시 쓰지 않으므로 되먹임 고리가 없다.
@MainActor
final class PetTerminalDocking {
    private let host: PetTerminalHost
    private let settings: PetSettings
    var displays: () -> [PetDisplay] = { PetDisplay.current }
    /// 펫 스프라이트 칸(화면 좌표). 아직 놓이지 않았으면 `nil`.
    var petSprite: () -> CGRect? = { nil }
    var scale: () -> CGFloat = { 1 }
    /// 펫을 `origin`에 놓고 실제로 놓인(화면 제한을 거친) 스프라이트 칸을 돌려준다.
    var placePet: (CGPoint) -> CGRect? = { _ in nil }
    /// 펫 위치를 저장한다(창을 끌어 펫이 따라온 뒤).
    var persistPetPosition: () -> Void = {}
    /// 터미널이 열려 있거나 열리는 중이다(`PetTerminalFlow.isOpenOrOpening`).
    var isOpen: () -> Bool = { false }

    /// 사용자가 맞춘 창 크기. 화면에 맞추려고 줄어든 크기는 여기에 들어가지 않는다.
    private(set) var preferredSize: CGSize
    private var lastFrame: CGRect
    private var applying = false
    private var ratio: CGFloat = 0.5
    private var offset: CGPoint = .zero
    private var dragStart: PetPlacement?

    init(host: PetTerminalHost, settings: PetSettings) {
        self.host = host
        self.settings = settings
        preferredSize = settings.terminalSize ?? host.frame.size
        lastFrame = host.frame
    }

    /// 펫과 붙어 다니는 중이다(열려 있거나 열리는 중이고 전체 화면이 아니다).
    var isDocked: Bool { isOpen() && !host.isFullScreen }

    // MARK: 열 때

    /// 터미널 창을 열기 직전에 불러 목표 프레임을 정한다(`PetPlacement(expanded: true)` 규칙).
    func placeForOpening() {
        guard !host.isFullScreen else { return }
        layOut(below: nil)
    }

    /// 펫이 움직였거나 화면이 바뀌었을 때(펫 위치 초기화·크기 조절·화면 구성 변경) 붙은 모양을 다시 맞춘다. 창이 펫 아래·위에 있던 쪽을 유지한다.
    func refit() {
        guard isDocked, dragStart == nil, let sprite = petSprite() else { return }
        layOut(below: PetDockGeometry.isBelow(frame: host.frame, sprite: sprite))
    }

    private func layOut(below: Bool?) {
        guard let sprite = petSprite() else { return }
        let foot = PetLayout.visibleSprite(in: sprite)
        let display = PetDisplay.nearest(to: CGPoint(x: foot.midX, y: foot.minY), in: displays())
        let size = CGSize(width: max(preferredSize.width, host.minimumSize.width), height: max(preferredSize.height, host.minimumSize.height))
        let placement = PetPlacement(spriteOrigin: sprite.origin, scale: scale(), visibleFrame: display.visible, screenFrame: display.frame,
                                     expanded: true, preferredSize: size, below: below, minimumSize: host.minimumSize)
        write(PetDockGeometry.enforcingMinimum(placement.globalBubble, minimum: host.minimumSize, in: display.visible))
        var seated = placement.globalSprite
        if seated.origin != sprite.origin { seated = placePet(seated.origin) ?? seated }
        remember(sprite: seated, frame: host.frame, updateRatio: true)
    }

    // MARK: 펫을 끌 때

    /// 펫을 끄는 중 매 이동마다 부른다. `origin`은 끌기 시작 자리에 지금까지의 이동량을 더한 펫 스프라이트 원점이다.
    /// 붙어 다니는 중이면 `dragged(by:)`로 펫과 창 프레임을 함께 계산해 둘 다 옮기고 `true`, 아니면 아무것도 하지 않고 `false`.
    func drag(to origin: CGPoint) -> Bool {
        guard isDocked else { dragStart = nil; return false }
        if dragStart == nil { dragStart = beginDrag() }
        guard let start = dragStart else { return false }
        let delta = CGPoint(x: origin.x - start.globalSprite.minX, y: origin.y - start.globalSprite.minY)
        let requested = PetLayout.visibleSprite(in: start.globalSprite.offsetBy(dx: delta.x, dy: delta.y))
        let display = PetDisplay.nearest(to: CGPoint(x: requested.midX, y: requested.minY), in: displays())
        let moved = start.dragged(by: delta, visibleFrame: display.visible, screenFrame: display.frame)
        write(PetDockGeometry.enforcingMinimum(moved.globalBubble, minimum: host.minimumSize, in: display.visible))
        let seated = placePet(moved.globalSprite.origin) ?? moved.globalSprite
        remember(sprite: seated, frame: host.frame, updateRatio: true)
        return true
    }

    func endDrag() { dragStart = nil }

    private func beginDrag() -> PetPlacement? {
        guard let sprite = petSprite() else { return nil }
        // 화면 가장자리 때문에 줄어든 창은 끌기를 시작할 때 선호 크기로 되돌려 시작한다(가장자리에서 벗어나면 다시 커진다).
        let below = PetDockGeometry.isBelow(frame: host.frame, sprite: sprite)
        let start = host.frame.size == preferredSize ? host.frame : PetDockGeometry.restored(host.frame, preferred: preferredSize, below: below)
        return PetPlacement(globalSprite: sprite, globalBubble: start, below: below, expanded: true, minimumSize: host.minimumSize)
    }

    // MARK: 창을 끌 때

    /// 창 이동·크기 변경 알림. 직접 쓴 프레임(`applying`)과 이미 반영한 프레임은 무시한다.
    func hostFrameChanged(_ new: CGRect) {
        guard !applying, new != lastFrame else { return }
        let old = lastFrame
        lastFrame = new
        guard host.isVisible, !host.isFullScreen, let sprite = petSprite() else { return }
        if new.size != old.size {
            // 창 크기 변경: 펫은 머리 위 같은 가로 비율 자리에 다시 앉는다. 사용자가 맞춘 크기로 저장한다.
            preferredSize = new.size
            settings.terminalSize = new.size
            let below = PetDockGeometry.isBelow(frame: new, sprite: sprite)
            let origin = PetDockGeometry.seatedOrigin(frame: new, ratio: ratio, scale: scale(), below: below)
            let seated = placePet(origin) ?? CGRect(origin: origin, size: sprite.size)
            remember(sprite: seated, frame: new, updateRatio: false)
        } else {
            // 창 이동: 붙은 상대 위치(offset)를 그대로 지켜 펫이 같은 만큼 움직인다. 펫이 화면 가장자리에 제한돼도 상대 위치는 잃지 않는다.
            _ = placePet(CGPoint(x: new.minX + offset.x, y: new.minY + offset.y))
        }
        persistPetPosition()
    }

    // MARK: 내부

    /// 창 프레임을 쓴다. 이 동안 창이 보내는 알림은 우리가 한 일이므로 무시한다.
    private func write(_ frame: CGRect) {
        applying = true
        host.frame = frame
        applying = false
        lastFrame = host.frame
    }

    private func remember(sprite: CGRect, frame: CGRect, updateRatio: Bool) {
        offset = CGPoint(x: sprite.minX - frame.minX, y: sprite.minY - frame.minY)
        if updateRatio { ratio = PetDockGeometry.ratio(sprite: sprite, frame: frame) }
    }
}
