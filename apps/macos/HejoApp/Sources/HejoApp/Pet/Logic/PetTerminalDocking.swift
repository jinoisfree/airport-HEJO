// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 placePet·beginChatDrag·moveChatDrag·endPetDrag·resize 흐름과 PetLayout.swift의 PetPlacement).
// 변경: 원본은 펫 패널 하나가 대화창을 품어 펫·대화창이 한 창이었다. 새 HEJO의 터미널은 별도 창(`PetTerminalHost`)이라 같은 계산
// (`PetPlacement(expanded:)`)을 두 창의 프레임으로 나눠 적용한다. 원본에 없던 것: 창을 끌면 펫이 따라오고(창 이동 알림),
// 창 크기를 바꾸면 펫이 머리 위 같은 가로 비율 자리에 다시 앉으며(원본은 펫 기준으로만 창을 바꿨다), 이동 알림이 서로를 되부르지 않게
// 막고, 전체 화면 창은 따라가지 않는다. 창 위치·크기는 창이 저장한다. 붙은 펫을 끌고 놓으면 창에 한 번 알린다.
// 창은 언제나 펫 발이 있는 화면의 보이는 영역(메뉴 막대·Dock 제외) 안에 있다(`PetDockGeometry.contained` 한 곳). 펫을 끌면 창 자리는
// `끌기 시작 때의 창 + 펫 이동량`을 그 영역 안으로 밀어 넣은 값이라, 벽에 막힌 방향만 멈추고 나머지는 1:1로 따라오며 오차가 쌓이지 않는다.
// 끌기를 놓으면 펫이 창 머리(창이 위에 있었으면 창 밑) 가장 가까운 자리로 돌아가 앉는다. 창 이동 알림은 알림에 실린 프레임 대신
// 지금 창 프레임을 읽어, 늦게 도착한 옛 알림이 펫을 되돌리지 않는다.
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

    /// 끌기를 놓았을 때 펫이 돌아가 앉을 가장 가까운 스프라이트 원점. 가로는 발 중심을 창 가로 범위 안으로 넣는다.
    /// 세로는 창이 펫 아래(`below`)면 창 머리에 `headerPerch`만큼 걸터앉는 높이, 창이 펫 위면 열 때 규칙(`PetPlacement`)이 허용하는 범위
    /// (창 밑변이 펫 몸통 위끝과 스프라이트 위끝 + 8 사이) 안에서 지금 높이에 가장 가까운 높이다. 이미 그 자리면 지금 원점을 그대로 돌려준다.
    static func nearestSeat(sprite: CGRect, frame: CGRect, below: Bool) -> CGPoint {
        let foot = PetLayout.visibleSprite(in: sprite)
        let x = sprite.minX + min(max(foot.midX, frame.minX), frame.maxX) - foot.midX
        let body = PetLayout.placementSprite(in: sprite)
        let y: CGFloat
        if below {
            y = sprite.minY + (frame.maxY - PetLayout.headerPerch) - body.minY
        } else {
            let lowest = frame.minY - 8 - sprite.height                    // 창 밑변 = 스프라이트 위끝 + 8
            let highest = sprite.minY + frame.minY - body.maxY             // 창 밑변 = 몸통 위끝
            y = min(max(sprite.minY, lowest), max(lowest, highest))
        }
        return CGPoint(x: x, y: y)
    }

    /// 창이 펫 아래에 있다(펫이 창 머리에 앉았다).
    static func isBelow(frame: CGRect, sprite: CGRect) -> Bool { frame.midY < sprite.midY }

    /// 창 프레임을 보이는 영역(메뉴 막대·Dock 제외) 안으로 밀어 넣는다. 창의 모든 경로(펫 끌기·열기·화면 구성 변경·크기 조절·직접 이동)가 이 하나를 쓴다.
    /// - 크기: 최소 크기 이상. 보이는 영역보다 크면 영역 크기로 줄이되 최소보다 작게는 줄이지 않는다(크기를 바꿀 때 왼쪽 변·윗변을 둔다).
    /// - 위치: 가로·세로를 따로 벽에서 멈춘다(막히지 않은 축은 그대로). 최소 크기 때문에 영역보다 큰 축은 왼쪽 변·윗변을 영역에 맞춘다.
    static func contained(_ frame: CGRect, minimum: CGSize, in visible: CGRect) -> CGRect {
        let width = min(max(frame.width, minimum.width), max(visible.width, minimum.width))
        let height = min(max(frame.height, minimum.height), max(visible.height, minimum.height))
        let x = width > visible.width ? visible.minX : min(max(frame.minX, visible.minX), visible.maxX - width)
        let wantedY = height == frame.height ? frame.minY : frame.maxY - height
        let y = height > visible.height ? visible.maxY - height : min(max(wantedY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 펫과 터미널 창을 붙여 다니게 하는 쪽. 펫 쪽 동작(위치 놓기)은 클로저로 받고, 창 쪽은 `PetTerminalHost`로 다룬다.
///
/// 이동은 항상 한 방향이다. 펫을 끌면 이쪽이 창 프레임을 쓰고(`applying` 동안 창 알림은 무시), 창을 끌면 알림 한 번에 펫만 옮긴다.
/// 창이 보이는 영역을 벗어난 경우에만 그 알림 안에서 창을 영역 안으로 한 번 되돌려 쓴다(그 쓰기의 알림은 무시하므로 되먹임 고리가 없다).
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
    /// 사용자가 창을 보고 있거나 열리는 중이다(`PetTerminalFlow.isSeen`). 가려졌거나 최소화된 창과는 붙어 다니지 않는다.
    var isOpen: () -> Bool = { false }

    /// 라이트·관제실 표시·전환 중에는 창과 펫이 서로를 옮기지 않는다.
    var canDock: () -> Bool = { true }
    var commitPetDrag: () -> Void = {}
    private let initialSize: CGSize
    var preferredSize: CGSize { settings.terminalSize ?? initialSize }
    private var lastFrame: CGRect
    private var applying = false
    private var ratio: CGFloat = 0.5
    private var offset: CGPoint = .zero
    /// 끌기를 시작할 때의 펫 칸·창 프레임과, 그때 창이 펫 아래에 있었는지. 이동마다 시작 프레임에 펫 이동량을 더해 다시 계산한다(오차가 쌓이지 않는다).
    private var dragStart: (sprite: CGRect, frame: CGRect, below: Bool)?

    init(host: PetTerminalHost, settings: PetSettings) {
        self.host = host
        self.settings = settings
        initialSize = host.frame.size
        lastFrame = host.frame
    }

    /// 펫과 붙어 다니는 중이다(사용자가 창을 보고 있거나 열리는 중이고 전체 화면이 아니다).
    var isDocked: Bool { isOpen() && !host.isFullScreen && canDock() }

    /// 펫 발이 있는 화면(`PetDisplay.nearest`)의 보이는 영역. 창을 넣는 기준이다.
    func visibleArea(forPet sprite: CGRect) -> CGRect {
        let foot = PetLayout.visibleSprite(in: sprite)
        return PetDisplay.nearest(to: CGPoint(x: foot.midX, y: foot.minY), in: displays()).visible
    }

    private func contained(_ frame: CGRect, pet sprite: CGRect) -> CGRect {
        PetDockGeometry.contained(frame, minimum: host.minimumSize, in: visibleArea(forPet: sprite))
    }

    // MARK: 열 때

    /// 저장 위치 없는 전체 창의 배치 후보만 계산한다. 실제 적용은 창이 담당한다.
    func openingFrame(preferred: CGSize, minimum: CGSize, below: Bool? = nil) -> CGRect? {
        guard !host.isFullScreen, let sprite = petSprite() else { return nil }
        let foot = PetLayout.visibleSprite(in: sprite)
        let display = PetDisplay.nearest(to: CGPoint(x: foot.midX, y: foot.minY), in: displays())
        let size = CGSize(width: max(preferred.width, minimum.width), height: max(preferred.height, minimum.height))
        let placement = PetPlacement(spriteOrigin: sprite.origin, scale: scale(), visibleFrame: display.visible, screenFrame: display.frame,
                                     expanded: true, preferredSize: size, below: below, minimumSize: minimum)
        return PetDockGeometry.contained(placement.globalBubble, minimum: minimum, in: display.visible)
    }

    /// 저장된 창이 다른 화면에 있어도 펫만 옮긴다. 숨기거나 전환하면 진행 중이던 끌기도 끊는다.
    func attachToWindow() {
        dragStart = nil
        lastFrame = host.frame
        guard isDocked, let sprite = petSprite() else { return }
        let frame = host.frame
        let screen = PetDisplay.nearest(to: CGPoint(x: frame.midX, y: frame.midY), in: displays())
        let seat = PetDockGeometry.nearestSeat(sprite: sprite, frame: frame, below: PetDockGeometry.isBelow(frame: frame, sprite: sprite))
        let target = PetLayout.constrainedSprite(CGRect(origin: seat, size: sprite.size), screen: screen.visible, screenFrame: screen.frame)
        let seated = target.origin == sprite.origin ? sprite : placePet(target.origin) ?? target
        remember(sprite: seated, frame: frame, updateRatio: true)
    }

    /// 위치 초기화·크기 조절·화면 변경 때 사용자 창이 있으면 펫만 붙인다.
    func refit() {
        guard isDocked, dragStart == nil, let sprite = petSprite() else { return }
        placeForOpening(below: PetDockGeometry.isBelow(frame: host.frame, sprite: sprite))
    }

    /// 펫 기준의 초기 프레임을 직접 요청하거나 표시 중 위치를 다시 맞출 때 사용한다.
    func placeForOpening(below: Bool? = nil) {
        guard canDock() else { return }
        if settings.terminalFrame(for: .full) == nil,
           let target = openingFrame(preferred: preferredSize, minimum: host.minimumSize, below: below) {
            write(target)
        }
        attachToWindow()
    }

    // MARK: 펫을 끌 때

    /// 펫을 끄는 중 매 이동마다 부른다. `origin`은 끌기 시작 자리에 지금까지의 이동량을 더한 펫 스프라이트 원점이다.
    /// 붙어 다니는 중이면 펫을 놓고(펫만 화면 안으로 제한된다) 창을 `시작 프레임 + 펫이 실제로 움직인 양`을 펫 발이 있는 화면의 보이는 영역 안으로
    /// 밀어 넣은 자리에 둔 뒤 `true`, 아니면 아무것도 하지 않고 `false`. 창이 벽에 닿은 방향은 멈추고 펫만 계속 움직이며, 되돌아오면 다시 1:1이다.
    func drag(to origin: CGPoint) -> Bool {
        guard isDocked else { dragStart = nil; return false }
        if dragStart == nil, let sprite = petSprite() {
            dragStart = (sprite, host.frame, PetDockGeometry.isBelow(frame: host.frame, sprite: sprite))
        }
        guard let start = dragStart else { return false }
        let seated = placePet(origin) ?? CGRect(origin: origin, size: start.sprite.size)
        let wanted = start.frame.offsetBy(dx: seated.minX - start.sprite.minX, dy: seated.minY - start.sprite.minY)
        let target = contained(wanted, pet: seated)
        if target != host.frame { write(target) }
        remember(sprite: seated, frame: host.frame, updateRatio: false)
        return true
    }

    /// 끌기를 놓았다. 창은 움직이지 않고, 펫이 창 머리 위(끌기 시작 때 창이 펫 위에 있었으면 창 밑)의 가장 가까운 자리로 돌아가 앉는다.
    /// 벽에 막히지 않은 끌기였다면 펫은 이미 그 자리라 움직이지 않는다.
    func endDrag() {
        guard let start = dragStart else { return }
        dragStart = nil
        guard isDocked, let sprite = petSprite() else { return }
        let frame = host.frame
        let seat = PetDockGeometry.nearestSeat(sprite: sprite, frame: frame, below: start.below)
        var seated = sprite
        if abs(seat.x - sprite.minX) > 0.01 || abs(seat.y - sprite.minY) > 0.01 {
            seated = placePet(seat) ?? CGRect(origin: seat, size: sprite.size)
        }
        remember(sprite: seated, frame: frame, updateRatio: true)
        if frame != start.frame { commitPetDrag() }
    }

    // MARK: 창을 끌 때

    /// 창 이동·크기 변경 알림. 직접 쓴 프레임(`applying`)과 이미 반영한 프레임은 무시한다.
    /// 알림에 실린 프레임이 아니라 지금 창 프레임을 읽는다(늦게 온 옛 알림이 펫을 옛 자리로 되돌리지 않게).
    /// 창이 펫 발이 있는 화면의 보이는 영역을 벗어났으면 영역 안으로 되돌려 쓴 뒤 펫을 맞춘다.
    func hostFrameChanged(_ reported: CGRect) {
        guard !applying else { return }
        let new = host.frame
        guard new != lastFrame else { return }
        let old = lastFrame
        lastFrame = new
        guard host.isVisible, isDocked, let sprite = petSprite() else { return }
        if new.size != old.size {
            // 창 크기 변경 시 같은 가로 비율로 따라간다. 사용자 프레임 여부는 창만 판정한다.
            let below = PetDockGeometry.isBelow(frame: new, sprite: sprite)
            let follow = CGRect(origin: PetDockGeometry.seatedOrigin(frame: new, ratio: ratio, scale: scale(), below: below),
                                size: sprite.size)
            let target = contained(new, pet: follow)
            if target != new { write(target) }
            let frame = host.frame
            let origin = PetDockGeometry.seatedOrigin(frame: frame, ratio: ratio, scale: scale(), below: below)
            let seated = placePet(origin) ?? CGRect(origin: origin, size: sprite.size)
            remember(sprite: seated, frame: frame, updateRatio: false)
        } else {
            // 창 이동: 붙은 상대 위치(offset)를 그대로 지켜 펫이 창과 정확히 같은 만큼 움직인다. 기준 화면은 펫이 따라갈 자리의 발 밑 화면이다.
            let follow = CGRect(origin: CGPoint(x: new.minX + offset.x, y: new.minY + offset.y), size: sprite.size)
            let target = contained(new, pet: follow)
            if target != new { write(target) }
            let frame = host.frame
            _ = placePet(CGPoint(x: frame.minX + offset.x, y: frame.minY + offset.y))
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
