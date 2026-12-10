// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import CoreGraphics
import Foundation

/// 이륙 한 번의 움직임 계산(시안 v23의 `.px`·`.py` 키프레임 `rollx`·`lift`·`pfade`·`gear2`·`trail2`·`ptag`·`shd`를 옮긴 것).
/// 진행도 0…1만 받아 자세를 돌려주는 순수 함수라서 뷰와 시간에서 분리돼 있다.
enum TakeoffMotion {
    /// 이륙 한 번의 길이(초). 시안 10초.
    static let duration: TimeInterval = 10

    struct Pose: Equatable {
        /// 활주로를 달린 거리(가속).
        var dx: CGFloat
        /// 위로 오른 거리(음수가 위쪽).
        var dy: CGFloat
        /// 기울기(도). 코가 들리면 음수.
        var rotation: Double
        var scale: Double
        var opacity: Double
        /// 바퀴 접힘(1 = 펴짐, 0 = 접힘).
        var gear: Double
        /// 꼬리 궤적 길이 비율과 투명도.
        var trailScale: Double
        var trailOpacity: Double
        /// 편명표 투명도(달리기 시작하면 사라진다).
        var tagOpacity: Double
        /// 그림자 크기 비율과 투명도.
        var shadowScale: Double
        var shadowOpacity: Double
    }

    /// `progress`(0…1)의 자세. 범위 밖 값은 0…1로 자른다. `distance`는 끝까지 달리는 거리(보통 활주로 너비).
    static func pose(progress rawProgress: Double, distance: CGFloat) -> Pose {
        let p = min(1, max(0, rawProgress))
        // rollx: 86%까지 가속(ease-in)하며 distance만큼 달리고 그 뒤로는 멈춘다.
        let roll = min(1, p / 0.86)
        let dx = distance * CGFloat(pow(roll, 2.2))
        // lift: 47%까지 지면, 56%에 살짝 들리고, 86%에 높이 올라간다.
        let dy = interpolate(p, [(0.47, 0), (0.56, -5), (0.86, -92)])
        let rotation = interpolate(p, [(0.47, 0), (0.56, -8), (0.86, -6)])
        let scale = interpolate(p, [(0.47, 1), (0.56, 0.98), (0.86, 0.7)])
        // pfade: 5%까지 나타나고 76%까지 보이다 86%에 사라진다.
        let opacity = interpolate(p, [(0, 0), (0.05, 1), (0.76, 1), (0.86, 0)])
        let gear = interpolate(p, [(0.57, 1), (0.64, 0)])
        let trailScale = interpolate(p, [(0.56, 0), (0.86, 1)])
        let trailOpacity = interpolate(p, [(0.56, 0), (0.64, 0.7), (0.86, 0.35), (1, 0)])
        let tagOpacity = interpolate(p, [(0.30, 1), (0.42, 0)])
        let shadowScale = interpolate(p, [(0.47, 1), (0.58, 0.85), (0.72, 0.4)])
        let shadowOpacity = interpolate(p, [(0.47, 1), (0.58, 0.6), (0.72, 0)])
        return Pose(
            dx: dx, dy: CGFloat(dy), rotation: rotation, scale: scale, opacity: opacity, gear: gear,
            trailScale: trailScale, trailOpacity: trailOpacity, tagOpacity: tagOpacity,
            shadowScale: shadowScale, shadowOpacity: shadowOpacity)
    }

    /// 키프레임 사이를 직선으로 잇는다. 첫 키프레임 앞은 첫 값, 마지막 뒤는 마지막 값.
    private static func interpolate(_ p: Double, _ frames: [(at: Double, value: Double)]) -> Double {
        guard let first = frames.first, let last = frames.last else { return 0 }
        if p <= first.at { return first.value }
        if p >= last.at { return last.value }
        for index in 1..<frames.count where p <= frames[index].at {
            let a = frames[index - 1]
            let b = frames[index]
            return a.value + (b.value - a.value) * (p - a.at) / (b.at - a.at)
        }
        return last.value
    }
}
