import Foundation

enum DeviceActivity {
    static let size = CGSize(width: 196, height: 36)

    static func title(for location: String?) -> String {
        switch location {
        case "isolated": "서버 전용 창"
        case "desktop": "내 데스크톱"
        default: "내 Mac"
        }
    }

    // 말풍선이 나타나도 중단 버튼과 겹치지 않도록 그 자리를 비워 둔다.
    static func frame(for placement: PetPlacement, screen: CGRect) -> CGRect {
        let sprite = placement.globalSprite
        let body = PetLayout.placementSprite(in: sprite)
        let top = max(body.maxY, placement.globalBubble.maxY)
        let bottom = min(body.minY, placement.globalBubble.minY)
        let gap: CGFloat = 6
        let y = top + gap + size.height <= screen.maxY - 12 ? top + gap : bottom - gap - size.height
        let target = CGRect(x: body.midX - size.width / 2, y: y, width: size.width, height: size.height)
        return PetLayout.constrainedBubble(target, screen: screen, avoiding: sprite, minimumSize: size)
    }
}
