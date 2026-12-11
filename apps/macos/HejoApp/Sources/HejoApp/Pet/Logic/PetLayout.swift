// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetLayout.swift, PetController.swift의 PetDisplay).
// 변경: 대화창 펼침·크기 조절·웹 칸·서랍 배치를 뺐다(터미널은 별도 창). 펫 몸통 좌표와 접힌 말풍선 배치만 남겼다.
// 좌표 계산 값(몸통 경계, 여백, 말풍선 크기)은 원본과 같다.
// 10단계 추가 2(갈래 E): 원본 PetPlacement의 펼친 배치(expanded, preferredSize, headerPerch, headerOverlap 인자의 constrainedBubble, dragged)를
// 되살렸다. 펼친 상자(원본의 대화창)는 이 앱에서 별도 터미널 창이므로 `globalBubble`이 곧 터미널 창 프레임이다.
// 원본의 minimumChatSize(360×180) 대신 호출자가 최소 크기를 넘긴다(터미널 창은 `TerminalWindowPolicy.minimumContentSize()`). 서랍·웹 칸(drawer·trailing)은 이식하지 않았다.
// 10단계 보완 2(갈래 E): 터미널이 열려 있는 동안의 배치 `PetPlacement(dockedSprite:)`를 더했다. 접힌 말풍선이 숨어 있으므로 펫 패널은 펫 칸만
// 감싼다(말풍선 자리를 화면 안으로 따로 제한하면 패널 원점이 펫과 다르게 움직였다).
import AppKit
import CoreGraphics

/// 화면 한 대의 전체 영역과 메뉴 막대·Dock을 뺀 영역.
struct PetDisplay: Equatable {
    let frame: CGRect
    let visible: CGRect
    @MainActor static var current: [PetDisplay] { NSScreen.screens.map { PetDisplay(frame: $0.frame, visible: $0.visibleFrame) } }
    static func nearest(to point: CGPoint, in displays: [PetDisplay]) -> PetDisplay {
        displays.min { distance(point, $0.frame) < distance(point, $1.frame) }
            ?? PetDisplay(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), visible: CGRect(x: 0, y: 0, width: 1000, height: 780))
    }
    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        pow(max(r.minX - p.x, 0, p.x - r.maxX), 2) + pow(max(r.minY - p.y, 0, p.y - r.maxY), 2)
    }
}

/// 말풍선은 스프라이트 크기와 상관없이 화면 점 단위로 잰다.
struct PetLayout {
    /// 기준 자세의 몸통(스프라이트 시트 좌표, 왼쪽 위 원점).
    static let visibleSpriteBounds = CGRect(x: 54, y: 60, width: 118, height: 134)
    /// 배치는 폰과 시계의 흐린 가장자리까지 화면 안에 둔다. 몸통의 반응 영역과 발 위치는 바뀌지 않는다.
    static let placementSpriteBounds = CGRect(x: 40, y: 39, width: 146, height: 156)
    static let petMargin: CGFloat = 4
    /// 펼친 창의 머리에 펫이 걸터앉는 높이(원본 headerPerch).
    static let headerPerch: CGFloat = 20
    /// 접힌 말풍선이 줄어들 수 있는 최소 크기(원본 값). 펼친 창은 호출자가 최소 크기를 넘긴다.
    static let minimumBubbleSize = CGSize(width: 360, height: 180)
    static let bubbleSize = CGSize(width: 231, height: 56)
    static let cornerRadius: CGFloat = 20

    static func sprite(foot: CGPoint, scale: CGFloat) -> CGRect {
        CGRect(x: foot.x - visibleSpriteBounds.midX * scale, y: foot.y - 14 * scale, width: 192 * scale, height: 208 * scale)
    }
    static func resizedSprite(_ cell: CGRect, scale: CGFloat) -> CGRect {
        let visible = visibleSprite(in: cell)
        return sprite(foot: CGPoint(x: visible.midX, y: visible.minY), scale: scale)
    }
    static func visibleSprite(in cell: CGRect) -> CGRect { spriteBounds(visibleSpriteBounds, in: cell) }
    static func placementSprite(in cell: CGRect) -> CGRect { spriteBounds(placementSpriteBounds, in: cell) }
    private static func spriteBounds(_ bounds: CGRect, in cell: CGRect) -> CGRect {
        CGRect(x: cell.minX + bounds.minX * cell.width / 192,
               y: cell.minY + (208 - bounds.maxY) * cell.height / 208,
               width: bounds.width * cell.width / 192, height: bounds.height * cell.height / 208)
    }
    static func constrainedSprite(_ sprite: CGRect, screen: CGRect, screenFrame: CGRect? = nil) -> CGRect {
        let safe = screen.insetBy(dx: petMargin, dy: petMargin)
        let visible = placementSprite(in: sprite)
        return sprite.offsetBy(
            dx: min(max(visible.minX, safe.minX), max(safe.minX, safe.maxX - visible.width)) - visible.minX,
            dy: min(max(visible.minY, safe.minY), max(safe.minY, (screenFrame ?? screen).maxY - visible.height)) - visible.minY)
    }
    /// 말풍선을 펫 위나 아래에 둔다(옆에는 두지 않는다). 공간이 모자라면 말풍선이 양보한다.
    /// `headerOverlap`은 펼친 창의 머리가 펫 몸통 아래쪽을 덮을 수 있는 높이(최대 `headerPerch`).
    static func constrainedBubble(_ bubble: CGRect, screen: CGRect, avoiding sprite: CGRect, headerOverlap: CGFloat = 0,
                                  minimumSize: CGSize = minimumBubbleSize) -> CGRect {
        let safe = screen.insetBy(dx: min(12, screen.width / 2), dy: min(12, screen.height / 2))
        let obstacle = placementSprite(in: sprite)
        let lowerEdge = obstacle.minY + min(headerPerch, max(0, headerOverlap))
        func fit(_ region: CGRect) -> CGRect {
            let size = CGSize(width: min(max(0, bubble.width), region.width), height: min(max(0, bubble.height), region.height))
            // 화면에 맞춰 잘려도 펫이 말풍선 가로 범위 안에 있게 한다.
            let center = min(max(obstacle.midX, region.minX), region.maxX)
            let minX = max(region.minX, center - size.width)
            let maxX = min(region.maxX - size.width, center)
            return CGRect(x: min(max(bubble.minX, minX), maxX),
                          y: min(max(bubble.minY, region.minY), region.maxY - size.height), width: size.width, height: size.height)
        }
        let clamped = fit(safe)
        if clamped.maxY <= lowerEdge || clamped.minY >= obstacle.maxY { return clamped }
        let bottom = min(safe.maxY, max(safe.minY, lowerEdge))
        let top = min(safe.maxY, max(safe.minY, obstacle.maxY))
        let regions = [
            CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: bottom - safe.minY),
            CGRect(x: safe.minX, y: top, width: safe.width, height: safe.maxY - top),
        ]
        func rank(_ rect: CGRect) -> Int {
            if rect.width >= bubble.width && rect.height >= bubble.height { return 2 }
            return rect.width >= min(bubble.width, minimumSize.width) && rect.height >= min(bubble.height, minimumSize.height) ? 1 : 0
        }
        func distance(_ rect: CGRect) -> CGFloat { pow(rect.minX - bubble.minX, 2) + pow(rect.minY - bubble.minY, 2) }
        var best: CGRect?
        for region in regions where region.width > 0 && region.height > 0 {
            let candidate = fit(region)
            guard let previous = best else { best = candidate; continue }
            let a = rank(candidate), b = rank(previous)
            let area = candidate.width * candidate.height, oldArea = previous.width * previous.height
            if a > b || (a == b && ((a < 2 && area > oldArea) || ((a == 2 || area == oldArea) && distance(candidate) < distance(previous)))) {
                best = candidate
            }
        }
        return best ?? CGRect(origin: safe.origin, size: .zero)
    }

    let scale: CGFloat
    var spriteSize: CGSize { CGSize(width: 192 * scale, height: 208 * scale) }

    /// 저장된 위치가 없을 때의 기본 자리: 화면 보이는 영역의 오른쪽 아래(오른쪽 30, 아래 25 띄움).
    static func defaultOrigin(visible: CGRect, scale: CGFloat) -> CGPoint {
        CGPoint(x: visible.maxX - PetLayout(scale: scale).spriteSize.width - 30, y: visible.minY + 25)
    }
}

/// 스프라이트가 위치 기준점이다. 말풍선(펼치면 터미널 창)은 화면 안에 머물도록 따로 움직인다.
struct PetPlacement: Equatable {
    let windowFrame: CGRect
    let spriteRect: CGRect
    let bubbleRect: CGRect
    let bubbleBelow: Bool
    /// 펼친 배치다(`globalBubble`이 터미널 창 프레임). 펫이 창 머리에 `headerPerch`만큼 걸친다.
    let expanded: Bool
    /// 펼친 창이 줄어들 수 있는 최소 크기.
    let minimumSize: CGSize
    var globalSprite: CGRect { spriteRect.offsetBy(dx: windowFrame.minX, dy: windowFrame.minY) }
    var globalBubble: CGRect { bubbleRect.offsetBy(dx: windowFrame.minX, dy: windowFrame.minY) }
    var anchorOrigin: CGPoint { globalSprite.origin }
    private var headerOverlap: CGFloat { expanded ? PetLayout.headerPerch : 0 }

    init(globalSprite: CGRect, globalBubble: CGRect, below: Bool? = nil, expanded: Bool = false,
         minimumSize: CGSize = PetLayout.minimumBubbleSize) {
        // NSWindow는 프레임을 화면 픽셀로 반올림한다. 합집합을 정수 점으로 감싼 뒤 지역 좌표를 구해 펫이 밀리지 않게 한다.
        windowFrame = globalSprite.union(globalBubble).insetBy(dx: -12, dy: -12).integral
        spriteRect = globalSprite.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
        bubbleRect = globalBubble.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
        bubbleBelow = below ?? (globalBubble.midY < globalSprite.midY)
        self.expanded = expanded
        self.minimumSize = minimumSize
    }

    /// 터미널이 열려 있는 동안의 배치. 접힌 말풍선은 숨어 있으므로 패널은 펫 칸(+여백)만 감싸고, 펫이 움직인 만큼 패널도 정확히 같이 움직인다.
    /// 화면 제한은 하지 않는다(호출자가 정한다).
    init(dockedSprite sprite: CGRect) {
        self.init(globalSprite: sprite, globalBubble: CGRect(x: sprite.midX, y: sprite.midY, width: 0, height: 0), below: false)
    }

    /// - Parameters:
    ///   - expanded: 펼친 배치(터미널 창). `preferredSize`가 창 크기이고, 아래에 자리가 있으면 아래, 없으면 위에 펫 발 중심으로 둔다.
    ///   - below: 펼친 창을 아래(`true`)나 위(`false`)로 강제한다. `nil`이면 자리에 따라 고른다.
    init(spriteOrigin: CGPoint, scale: CGFloat, visibleFrame: CGRect, screenFrame: CGRect? = nil,
         bubbleSize: CGSize = PetLayout.bubbleSize, expanded: Bool = false, preferredSize: CGSize = PetLayout.bubbleSize,
         below: Bool? = nil, minimumSize: CGSize = PetLayout.minimumBubbleSize) {
        let full = screenFrame ?? visibleFrame
        let safe = visibleFrame.insetBy(dx: 12, dy: 12)
        let requested = CGRect(origin: spriteOrigin, size: PetLayout(scale: scale).spriteSize)
        let sprite = PetLayout.constrainedSprite(requested, screen: visibleFrame, screenFrame: full)
        let foot = PetLayout.visibleSprite(in: sprite)
        let body = PetLayout.placementSprite(in: sprite)
        let roomBelow = max(0, body.minY - safe.minY)
        let above = max(0, safe.maxY - sprite.maxY - 8)
        let isBelow = expanded
            ? below ?? (roomBelow >= preferredSize.height || (above < preferredSize.height && roomBelow > above))
            : sprite.maxY + 8 + bubbleSize.height > safe.maxY
        let size = expanded ? preferredSize : bubbleSize
        let center = expanded && isBelow ? foot.midX : sprite.midX
        let top = body.minY + (expanded ? PetLayout.headerPerch : -8)
        let candidate = CGRect(x: center - size.width / 2, y: isBelow ? top - size.height : sprite.maxY + 8,
                               width: size.width, height: size.height)
        let bubble = PetLayout.constrainedBubble(candidate, screen: visibleFrame, avoiding: sprite,
                                                 headerOverlap: expanded ? PetLayout.headerPerch : 0, minimumSize: minimumSize)
        self = PetPlacement(globalSprite: sprite, globalBubble: bubble, expanded: expanded, minimumSize: minimumSize)
    }

    /// 펫과 상자(터미널 창)를 같은 만큼 옮긴다. 화면 가장자리에서는 각각 제한된다.
    func dragged(by delta: CGPoint, visibleFrame: CGRect, screenFrame: CGRect? = nil) -> PetPlacement {
        let sprite = PetLayout.constrainedSprite(globalSprite.offsetBy(dx: delta.x, dy: delta.y), screen: visibleFrame, screenFrame: screenFrame)
        let bubble = PetLayout.constrainedBubble(globalBubble.offsetBy(dx: delta.x, dy: delta.y), screen: visibleFrame, avoiding: sprite,
                                                 headerOverlap: headerOverlap, minimumSize: minimumSize)
        return PetPlacement(globalSprite: sprite, globalBubble: bubble, expanded: expanded, minimumSize: minimumSize)
    }
}

/// 터미널이 펫에서 펼쳐지고 펫으로 빨려 들어가는 모양(원본 `ChatMorph`의 지니 부분).
enum GenieMotion {
    static let genieDuration: TimeInterval = 0.30
    static let genieStripHeight: CGFloat = 3

    static func genieBlur(_ progress: CGFloat) -> CGFloat {
        let p = min(1, max(0, progress))
        return 1 - p * p * (3 - 2 * p)
    }
    /// `start`에서 열면 1로, 닫으면 0으로 간다. `fraction`은 시간 진행(0...1).
    static func genieProgress(from start: CGFloat, opening: Bool, fraction: CGFloat) -> CGFloat {
        let p = min(1, max(0, fraction))
        return opening ? start + (1 - start) * p : start * (1 - p)
    }
    /// 먼저 입구를 펫 쪽으로 휘고, 그다음 몸통을 깔때기를 따라 끌어당긴다.
    static func genieStrip(_ rect: CGRect, target: CGPoint, lower: CGFloat, upper: CGFloat,
                           progress: CGFloat, below: Bool = true) -> CGRect {
        let p = min(1, max(0, progress))
        func smooth(_ x: CGFloat) -> CGFloat { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
        let bend = smooth((1 - p) / 0.42)
        let pull = smooth((1 - p - 0.32) / 0.68)
        let mouth = min(28, rect.width) / rect.width
        func edge(_ u: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            let near = below ? u : 1 - u
            let curve = near * near * (3 - 2 * near)
            let amount = bend * curve
            let width = rect.width * (1 - amount * (1 - mouth)) * (1 - pull)
            let center = rect.midX + (target.x - rect.midX) * (amount + (1 - amount) * pull)
            let y = (rect.minY + u * rect.height) * (1 - pull) + target.y * pull
            return (center, width, y)
        }
        let a = edge(lower), b = edge(upper), m = edge((lower + upper) / 2)
        return CGRect(x: m.0 - m.1 / 2, y: a.2, width: m.1, height: max(0, b.2 - a.2))
    }
}
