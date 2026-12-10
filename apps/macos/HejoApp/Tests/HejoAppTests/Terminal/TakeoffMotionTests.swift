// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import CoreGraphics
import Testing
@testable import HejoApp

/// 이륙 움직임(시안 v20 키프레임)의 모양.
@Suite struct TakeoffMotionTests {
    // 규칙: 시작은 활주로 왼쪽 끝에서 보이지 않는 상태, 끝은 하늘로 사라진 상태다.
    @Test func startsInvisibleAndEndsGone() {
        let start = TakeoffMotion.pose(progress: 0, distance: 600)
        #expect(start.dx == 0)
        #expect(start.opacity == 0)
        let end = TakeoffMotion.pose(progress: 1, distance: 600)
        #expect(end.dx == 600)
        #expect(end.opacity == 0)
        #expect(end.dy == -92)
    }

    // 규칙: 달린 거리는 줄어들지 않고(가속), 86%에서 끝까지 도달한다.
    @Test func distanceNeverDecreasesAndReachesTheEnd() {
        var previous: CGFloat = -1
        for step in 0...100 {
            let pose = TakeoffMotion.pose(progress: Double(step) / 100, distance: 600)
            #expect(pose.dx >= previous)
            previous = pose.dx
        }
        #expect(TakeoffMotion.pose(progress: 0.86, distance: 600).dx == 600)
    }

    // 규칙: 47%까지는 지면을 달리고(들리지 않음), 그 뒤에 코가 들리며 바퀴가 접힌다.
    @Test func liftsOffAfterFortySevenPercent() {
        let rolling = TakeoffMotion.pose(progress: 0.4, distance: 600)
        #expect(rolling.dy == 0 && rolling.rotation == 0 && rolling.gear == 1)
        let airborne = TakeoffMotion.pose(progress: 0.56, distance: 600)
        #expect(airborne.dy == -5 && airborne.rotation == -8)
        #expect(TakeoffMotion.pose(progress: 0.7, distance: 600).gear == 0)
    }

    // 규칙: 범위 밖 진행도는 0…1로 자른다.
    @Test func progressIsClamped() {
        #expect(TakeoffMotion.pose(progress: -3, distance: 600) == TakeoffMotion.pose(progress: 0, distance: 600))
        #expect(TakeoffMotion.pose(progress: 9, distance: 600) == TakeoffMotion.pose(progress: 1, distance: 600))
    }
}
