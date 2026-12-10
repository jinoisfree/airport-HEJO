// 원본 PetPositionTests의 좌표 규칙(펫 몸통 경계, 화면 안 유지, 말풍선이 펫을 가리지 않음)을 literal 값으로 옮긴 시험.
import CoreGraphics
import Foundation
import Testing
@testable import HejoApp

@Suite struct PetLayoutTests {
    // 규칙: 스프라이트 칸은 192×208, 몸통·배치 경계는 원본 표와 같다.
    @Test func spriteGeometry() {
        #expect(PetLayout(scale: 1).spriteSize == CGSize(width: 192, height: 208))
        #expect(PetLayout(scale: 0.5).spriteSize == CGSize(width: 96, height: 104))
        #expect(PetLayout.visibleSpriteBounds == CGRect(x: 54, y: 60, width: 118, height: 134))
        #expect(PetLayout.placementSpriteBounds == CGRect(x: 40, y: 39, width: 146, height: 156))
        #expect(PetLayout.bubbleSize == CGSize(width: 231, height: 56))
        let cell = CGRect(x: 1000, y: 500, width: 192, height: 208)
        #expect(PetLayout.visibleSprite(in: cell) == CGRect(x: 1054, y: 514, width: 118, height: 134))
        #expect(PetLayout.placementSprite(in: cell) == CGRect(x: 1040, y: 513, width: 146, height: 156))
    }

    // 규칙: 발 위치(foot)로 칸을 만들고 크기를 바꿔도 발이 그대로다.
    @Test func resizeKeepsFoot() {
        let cell = CGRect(x: 300, y: 200, width: 192, height: 208)
        let foot = PetLayout.visibleSprite(in: cell)
        let smaller = PetLayout.resizedSprite(cell, scale: 0.5)
        let smallFoot = PetLayout.visibleSprite(in: smaller)
        #expect(abs(smallFoot.midX - foot.midX) < 1e-9 && abs(smallFoot.minY - foot.minY) < 1e-9)
    }

    // 규칙: 몸통(배치 경계)은 화면 보이는 영역에서 4pt 여백 안에 머문다. 왼쪽 아래 밖으로 끌어도 모서리에 붙는다.
    @Test func spriteStaysOnScreen() {
        let visible = CGRect(x: 0, y: 30, width: 1800, height: 1140)
        let out = PetLayout.constrainedSprite(CGRect(x: -500, y: -500, width: 192, height: 208), screen: visible, screenFrame: CGRect(x: 0, y: 0, width: 1800, height: 1200))
        let body = PetLayout.placementSprite(in: out)
        #expect(abs(body.minX - 4) < 1e-9 && abs(body.minY - 34) < 1e-9)
        let far = PetLayout.constrainedSprite(CGRect(x: 9000, y: 9000, width: 192, height: 208), screen: visible, screenFrame: CGRect(x: 0, y: 0, width: 1800, height: 1200))
        let farBody = PetLayout.placementSprite(in: far)
        #expect(abs(farBody.maxX - 1796) < 1e-9 && abs(farBody.maxY - 1200) < 1e-9)
    }

    // 규칙: 말풍선은 펫 위에 놓인다. 위에 자리가 없으면 아래에 놓인다. 옆에는 두지 않고 펫과 겹치지 않는다.
    @Test func bubbleAboveOrBelowNeverBeside() {
        let visible = CGRect(x: 0, y: 30, width: 1800, height: 1140)
        let low = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 100), scale: 1, visibleFrame: visible)
        #expect(!low.bubbleBelow)
        #expect(low.globalBubble.minY >= PetLayout.placementSprite(in: low.globalSprite).maxY)
        let high = PetPlacement(spriteOrigin: CGPoint(x: 700, y: 1000), scale: 1, visibleFrame: visible)
        #expect(high.bubbleBelow)
        #expect(high.globalBubble.maxY <= PetLayout.placementSprite(in: high.globalSprite).minY)
    }

    // 규칙: 어느 자리·크기에서도 말풍선은 화면 안에 있고 펫 몸통과 겹치지 않으며 한 번 더 맞춰도 같다.
    @Test func bubbleGridNeverOverlapsPet() {
        for origin in [CGPoint.zero, CGPoint(x: -1600, y: -400)] {
            let screen = CGRect(origin: origin, size: CGSize(width: 1200, height: 800))
            for x in stride(from: CGFloat(0), through: 1000, by: 200) {
                for y in stride(from: CGFloat(0), through: 600, by: 150) {
                    let sprite = CGRect(x: origin.x + x, y: origin.y + y, width: 192, height: 208)
                    let body = PetLayout.placementSprite(in: sprite)
                    for size in [CGSize(width: 231, height: 56), CGSize(width: 231, height: 140)] {
                        let result = PetLayout.constrainedBubble(CGRect(origin: origin, size: size), screen: screen, avoiding: sprite)
                        #expect(screen.contains(result) && !result.intersects(body))
                        #expect(result.maxY <= body.minY || result.minY >= body.maxY)
                        #expect(PetLayout.constrainedBubble(result, screen: screen, avoiding: sprite) == result)
                    }
                }
            }
        }
    }

    // 규칙: 창 프레임은 정수 점으로 감싸서 펫이 반올림으로 밀리지 않는다.
    @Test func windowFrameIsIntegral() {
        let placement = PetPlacement(globalSprite: CGRect(x: 10.4, y: 20.6, width: 192, height: 208), globalBubble: CGRect(x: 0.3, y: 240.2, width: 231, height: 56))
        #expect(placement.windowFrame == placement.windowFrame.integral)
        #expect(abs(placement.globalSprite.minX - 10.4) < 1e-9 && abs(placement.globalSprite.minY - 20.6) < 1e-9)
    }

    // 규칙: 화면 여러 대 중 가장 가까운 화면을 고른다(빈 목록이면 기본 화면).
    @Test func nearestDisplay() {
        let left = PetDisplay(frame: CGRect(x: -1400, y: 0, width: 1400, height: 900), visible: CGRect(x: -1400, y: 0, width: 1400, height: 880))
        let right = PetDisplay(frame: CGRect(x: 0, y: 0, width: 1800, height: 1200), visible: CGRect(x: 0, y: 0, width: 1800, height: 1170))
        #expect(PetDisplay.nearest(to: CGPoint(x: -700, y: 100), in: [left, right]) == left)
        #expect(PetDisplay.nearest(to: CGPoint(x: 100, y: 100), in: [left, right]) == right)
        #expect(PetDisplay.nearest(to: .zero, in: []).frame == CGRect(x: 0, y: 0, width: 1000, height: 800))
    }
}
