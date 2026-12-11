// 장면 하나를 시안(`sceneSvg`)과 같은 순서로 그릴 것 목록에 담는다.
// 순서: 바닥(편명 빛·등) → 화성과 별 → 기체 뒤(작업대·발사탑·뒤쪽 사람·먼 버스) → 기체 → 문 안으로 드는 사람(문 안쪽만)
// → 계단 뒤판 → 계단 위 사람 → 난간 → 땅(공구·외계인·스쿨버스·강도·경찰차·그 밖의 사람·승객과 버스는 높이 순) → 말풍선.
import SwiftUI

/// 그릴 부분(시험에서 한 부분만 따로 그려 보는 데 쓴다).
struct RunwayDrawParts: OptionSet {
    let rawValue: Int
    /// 바닥·중앙선·번호·편명 빛·가장자리 등.
    static let floor = RunwayDrawParts(rawValue: 1 << 0)
    /// 화성과 별.
    static let sky = RunwayDrawParts(rawValue: 1 << 1)
    /// 기체(깃발·불꽃·빛기둥·연기·전조등 포함).
    static let craft = RunwayDrawParts(rawValue: 1 << 2)
    /// 땅의 장비(계단차·작업대·공구·발사대와 탑).
    static let equipment = RunwayDrawParts(rawValue: 1 << 3)
    /// 버스.
    static let bus = RunwayDrawParts(rawValue: 1 << 4)
    /// 경찰차·스쿨버스.
    static let vehicles = RunwayDrawParts(rawValue: 1 << 5)
    /// 외계인.
    static let aliens = RunwayDrawParts(rawValue: 1 << 6)
    /// 사람(강도 덧그림 포함).
    static let figures = RunwayDrawParts(rawValue: 1 << 7)
    /// 말풍선.
    static let bubbles = RunwayDrawParts(rawValue: 1 << 8)
    static let all = RunwayDrawParts(rawValue: (1 << 9) - 1)
}

enum RunwaySceneArt {
    /// 버스가 이 높이보다 위(멀리)에 있으면 기체 뒤에 그린다.
    private static let farBusY = RunwayMetrics.ground - 24

    static func record(
        _ scene: RunwayScene, night: Bool, parts: RunwayDrawParts = .all, into r: inout RunwayRecorder
    ) {
        if parts.contains(.floor) { RunwayFloorArt.record(scene, night: night, into: &r) }
        if parts.contains(.sky) {
            RunwaySkyArt.record(width: scene.width, visibility: scene.mars, time: scene.time, into: &r)
        }

        // 기체 뒤
        if parts.contains(.equipment) {
            RunwayCrewGearArt.liftBase(scene, into: &r)
            RunwayCrewGearArt.launchPad(scene, into: &r)
        }
        if parts.contains(.figures) {
            for figure in scene.figures where figure.layer == .behind { person(figure, scene: scene, into: &r) }
        }
        if parts.contains(.equipment) { RunwayCrewGearArt.liftRail(scene, into: &r) }
        if parts.contains(.bus), let bus = scene.bus, bus.position.y < farBusY {
            RunwayBusArt.record(bus, night: night, time: scene.time, into: &r)
        }

        if parts.contains(.craft) { RunwayCraftLayer.record(scene, night: night, into: &r) }

        if parts.contains(.figures) {
            let entering = scene.figures.filter { $0.layer == .enteringDoor }
            if !entering.isEmpty {
                r.group(clip: RunwayStairsArt.doorClip) { r in
                    for figure in entering { person(figure, scene: scene, into: &r) }
                }
            }
        }
        if parts.contains(.equipment) { RunwayStairsArt.back(scene, into: &r) }
        if parts.contains(.figures) {
            for figure in scene.figures where figure.layer == .stairs { person(figure, scene: scene, into: &r) }
        }
        if parts.contains(.equipment) {
            RunwayStairsArt.front(scene, into: &r)
            RunwayCrewGearArt.props(scene, into: &r)
        }

        // 땅
        if parts.contains(.aliens) {
            for alien in scene.aliens { RunwayAlienArt.record(alien, time: scene.time, into: &r) }
        }
        if parts.contains(.vehicles) {
            for vehicle in scene.vehicles where vehicle.kind == .schoolBus {
                RunwayVehicleArt.record(vehicle, night: night, time: scene.time, into: &r)
            }
        }
        let ground = parts.contains(.figures) ? scene.figures.filter { $0.layer == .ground } : []
        for figure in ground where figure.robber != nil { person(figure, scene: scene, into: &r) }
        if parts.contains(.vehicles) {
            for vehicle in scene.vehicles where vehicle.kind != .schoolBus {
                RunwayVehicleArt.record(vehicle, night: night, time: scene.time, into: &r)
            }
        }
        for figure in ground where figure.robber == nil && !isPassenger(figure) { person(figure, scene: scene, into: &r) }

        // 승객과 버스는 땅 위 높이 순(시안의 `ground.sort`)
        var sorted: [(y: CGFloat, figure: RunwayFigure?)] = ground.filter { $0.robber == nil && isPassenger($0) }
            .map { ($0.foot.y, $0) }
        if parts.contains(.bus), let bus = scene.bus, bus.position.y >= farBusY {
            sorted.append((bus.position.y - 1.5, nil))
        }
        sorted.sort { $0.y < $1.y }
        for item in sorted {
            if let figure = item.figure {
                person(figure, scene: scene, into: &r)
            } else if let bus = scene.bus {
                RunwayBusArt.record(bus, night: night, time: scene.time, into: &r)
            }
        }

        if parts.contains(.bubbles) {
            for bubble in scene.bubbles { RunwayBubbleArt.record(bubble, into: &r) }
        }
    }

    private static func isPassenger(_ figure: RunwayFigure) -> Bool {
        switch figure.look.role {
        case .passenger, .fun: return true
        case .staff, .swat: return false
        }
    }

    /// 사람 한 명(기울기, 강도 덧그림, 빛기둥 속 빛 포함).
    static func person(_ figure: RunwayFigure, scene: RunwayScene, into r: inout RunwayRecorder) {
        guard figure.opacity > 0 else { return }
        let request = PersonDrawRequest(
            look: figure.look, pose: figure.pose, foot: figure.foot, scale: 1, time: scene.time,
            opacity: figure.robber == nil ? figure.opacity : 1)
        let size = figure.pose.size
        let pivotHeight: CGFloat
        if case .swat = figure.look.role { pivotHeight = 6 } else { pivotHeight = 7 * size }
        let tilt =
            figure.tilt == 0
            ? CGAffineTransform.identity
            : RunwayRecorder.rotate(figure.tilt, figure.foot.x, figure.foot.y - pivotHeight)
        r.with(tilt) { r in
            if let gear = figure.robber {
                r.group(opacity: figure.opacity) { r in
                    RunwayRobberArt.behind(gear, figure: figure, into: &r)
                    r.person(request)
                    RunwayRobberArt.front(gear, figure: figure, into: &r)
                }
            } else {
                r.person(request)
            }
        }
        if figure.levitationGlow > 0 {
            r.fill(
                .runwayEllipse(figure.foot.x, figure.foot.y - 7 * size, 4.5 * size, 8.5 * size), 0xC6FFF3,
                0.22 * figure.levitationGlow)
        }
    }
}
