// 활주로 칸의 화면 쪽 자리: 높이, `TODAY` 배율, 무빙워크 끝의 가로 자리. 장면 안의 자리는 장면 계산이 정한다.
import CoreGraphics
import Testing

@testable import HejoApp

@Suite struct RunwayLayoutTests {
    /// 최소·기본·넓은 활주로 너비(= 260 + 가운데 너비).
    static let widths: [CGFloat] = [
        TerminalColumnLayout.centerMinimum + 260, RunwayLayout.baseWidth, 1400,
    ]

    // `TODAY` 배율 = 너비 ÷ 기준 너비를 0.75–1.25로 자른다. 기준 너비에서는 1.
    @Test func scaleIsRatioClampedToTheAllowedRange() {
        #expect(RunwayLayout(width: RunwayLayout.baseWidth).scale == 1)
        #expect(RunwayLayout(width: 100).scale == 0.75)
        #expect(RunwayLayout(width: 5000).scale == 1.25)
        let between = RunwayLayout(width: RunwayLayout.baseWidth * 1.1)
        #expect(abs(between.scale - 1.1) < 0.0001 && between.scale == between.ratio)
        let scales = Self.widths.map { RunwayLayout(width: $0).scale }
        #expect(scales == scales.sorted() && scales[0] < 1 && scales[2] == 1.25)
    }

    // 칸 높이는 장면 기준 높이(128)이고 `TODAY` 자리는 그대로다.
    @Test func heightAndTodayOriginStay() {
        #expect(RunwayLayout.height == 128)
        #expect(RunwayLayout.height == RunwayMetrics.height)
        #expect(RunwayLayout(width: 600).todayOrigin == CGPoint(x: 16, y: 14))
        #expect(RunwayLayout(width: 600).bounds == CGRect(x: 0, y: 0, width: 600, height: 128))
    }

    // 무빙워크 끝의 가로 자리는 `TerminalColumnLayout`의 GATES·간격·무빙워크 폭에서 계산하고(기준 238) 칸 너비와 무관하다.
    @Test func walkEndComesFromTheColumnLayout() {
        let expected = TerminalColumnLayout.gatesWidth + TerminalColumnLayout.columnGap + TerminalColumnLayout.movingWalkWidth / 2
        #expect(RunwayLayout.walkEndX == expected)
        #expect(RunwayLayout.walkEndX == 238)
    }
}
