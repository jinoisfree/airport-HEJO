// HEJO v1 10단계 추가 3(갈래 D). 활주로를 가운데 너비에 맞춘 계산: 배율 0.75–1.25, 길이 비례, 눈금 칸 수, 요소가 상자 안에 있음.
import CoreGraphics
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct RunwayLayoutTests {
    /// 최소·기본·넓은 활주로 너비(= 260 + 가운데 너비).
    static let widths: [CGFloat] = [
        TerminalColumnLayout.centerMinimum + 260, RunwayLayout.baseWidth, 1400,
    ]

    // 배율 = 너비 ÷ 기준 너비를 0.75–1.25로 자른다. 기준 너비에서는 1.
    @Test func scaleIsRatioClampedToTheAllowedRange() {
        #expect(RunwayLayout(width: RunwayLayout.baseWidth).scale == 1)
        #expect(RunwayLayout(width: 100).scale == 0.75)
        #expect(RunwayLayout(width: 5000).scale == 1.25)
        let between = RunwayLayout(width: RunwayLayout.baseWidth * 1.1)
        #expect(abs(between.scale - 1.1) < 0.0001 && between.scale == between.ratio)
        // 최소·기본·넓은 너비의 배율은 단조 증가.
        let scales = Self.widths.map { RunwayLayout(width: $0).scale }
        #expect(scales == scales.sorted() && scales[0] < 1 && scales[2] == 1.25)
    }

    // 기준 너비에서는 지금 그림과 같은 자리(유도로 120…480, 비행기 150·350, 표시 330, 활주로 바닥 16…W-16).
    @Test func baseWidthKeepsTheCurrentPlacement() {
        let layout = RunwayLayout(width: RunwayLayout.baseWidth)
        #expect(layout.taxiway == CGRect(x: 120, y: 38, width: 360, height: 2))
        #expect(layout.holdingPlanes.map(\.minX) == [150, 350])
        #expect(layout.holdingPlanes.allSatisfy { $0.maxY == 39 && $0.height == 21 })
        #expect(layout.marker.minX == 330)
        #expect(layout.strip == CGRect(x: 16, y: 86, width: 736 - 32, height: 30))
        #expect(layout.takeoffStart == CGRect(x: 12, y: 58, width: 150, height: 48))
        #expect(layout.takeoffDistance == CGFloat(736 - 162))
    }

    // 길이는 너비에 비례하고 눈금 칸 수는 너비에 맞춰 늘고 준다.
    @Test func lengthsFollowTheWidthAndLightCountGrowsWithIt() {
        let narrow = RunwayLayout(width: 684), base = RunwayLayout(width: 736), wide = RunwayLayout(width: 1400)
        #expect(narrow.taxiway.width < base.taxiway.width && base.taxiway.width < wide.taxiway.width)
        #expect(abs(wide.taxiway.width - 360 * 1400 / 736) < 0.0001)
        #expect(narrow.lightCount < base.lightCount && base.lightCount < wide.lightCount)
        #expect(base.lightCount == 29 && base.lightXs.first == 24 && base.lightXs.last == 736 - 27)
        // 간격은 24pt 안팎으로 고르다.
        for layout in [narrow, base, wide] {
            let xs = layout.lightXs
            #expect(xs.first == 24 && abs(xs.last! - (layout.width - 27)) < 0.001)
            let gaps = zip(xs.dropFirst(), xs).map { $0 - $1 }
            #expect(gaps.allSatisfy { $0 >= 24 && $0 < 25 }, "\(layout.width): \(gaps.first ?? 0)")
        }
        #expect(narrow.takeoffDistance < base.takeoffDistance && base.takeoffDistance < wide.takeoffDistance)
    }

    // 세 너비 모두에서 활주로 요소(오늘 줄·유도로·대기 비행기·표시·바닥·번호·눈금·이륙 비행기)가 활주로 상자 안에 있다.
    // 대기 비행기는 실제 그림(`HoldingPlane`)의 자연 크기를 재어 틀이 그보다 크게 잡혔는지 함께 확인한다.
    @Test func everyRunwayElementStaysInsideTheBox() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let topic = try #require(h.model.selectedTopic)
        for width in Self.widths {
            let layout = RunwayLayout(width: width)
            let box = layout.bounds
            let measuredPlane = HoldingPlane(topic: topic, scale: layout.scale)
            let natural = ViewProbe.naturalWidth(of: measuredPlane)
            var frames: [(String, CGRect)] = [
                ("유도로", layout.taxiway), ("표시", layout.marker), ("활주로 바닥", layout.strip),
                ("09", layout.leftNumber), ("27", layout.rightNumber), ("이륙 시작", layout.takeoffStart), ("이륙 끝", layout.takeoffEnd),
            ]
            for (index, plane) in layout.holdingPlanes.enumerated() {
                #expect(plane.width >= natural, "\(width): 대기 비행기 \(index) 틀 \(plane.width) < 실제 \(natural)")
                frames.append(("대기 비행기 \(index)", plane))
            }
            for x in layout.lightXs { for y in RunwayLayout.lightRows { frames.append(("눈금", CGRect(x: x, y: y, width: 3, height: 3))) } }
            for (name, frame) in frames {
                #expect(box.contains(frame), "\(width): \(name) \(frame)가 상자 \(box) 밖이다")
            }
            // 대기 비행기 둘은 겹치지 않고 유도로 끝 표시 앞에서 끝난다.
            let planes = layout.holdingPlanes
            #expect(planes[0].maxX <= planes[1].minX, "\(width): 대기 비행기가 겹친다")
            #expect(planes[1].maxX <= layout.taxiway.maxX + 0.5)
            // 이륙 비행기는 지면(활주로 바닥 위)에 앉아 시작한다.
            #expect(layout.takeoffStart.maxY > layout.strip.minY && layout.takeoffStart.maxY < layout.strip.maxY + 4)
        }
    }
}
