import Foundation
import Testing
@testable import HejoApp

struct DeviceActivityTests {
    private let screen = CGRect(x: -1200, y: 30, width: 1200, height: 740)

    @Test func aboveBubble() {
        let placement = PetPlacement(globalSprite: CGRect(x: -600, y: 90, width: 192, height: 208),
                                     globalBubble: CGRect(x: -620, y: 300, width: 231, height: 90))
        let badge = DeviceActivity.frame(for: placement, screen: screen)
        #expect(badge.minY > placement.globalBubble.maxY)
        #expect(screen.contains(badge))
    }

    @Test func topRightCornerKeepsStopVisible() {
        let placement = PetPlacement(dockedSprite: CGRect(x: -190, y: 600, width: 192, height: 208))
        let badge = DeviceActivity.frame(for: placement, screen: screen)
        #expect(badge.maxY < 613)
        #expect(badge.size == DeviceActivity.size)
        #expect(screen.contains(badge))
    }
}
