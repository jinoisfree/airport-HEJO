// 시안과 나란히 놓은 비교 그림(사람이 본다). 환경 변수 HV11_RUNWAY_COMPARE에 시안에서 뽑은 장면 값(JSON)과
// 시안 그림(PNG)이 든 폴더를 주었을 때만 돈다. 결과는 /tmp/hv11-runway-<이름>.png(위: 시안, 아래: 앱)이고 저장소에 넣지 않는다.
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite struct RunwayMockComparison {
    private struct MockScene: Decodable {
        struct Plane: Decodable {
            var craft: Int
            var x: Double
            var y: Double
            var rotation: Double
            var beacon: Bool
            var hover: Double
            var far: Double?
            var door: Double
            var gearUp: Double
            var fire: Double
            var beam: Double
            var engines: Bool
        }
        struct Flag: Decodable {
            var title: String
            var unfurl: Double
            var flying: Bool
        }
        struct Ground: Decodable {
            var stairsAway: Double
            var crewAway: Double
            var launchPad: Bool
            var fueling: Double
            var smoke: Double
        }
        struct Bus: Decodable {
            var x: Double
            var y: Double
            var facing: Double
            var opacity: Double
            var doorOpen: Bool
            var moving: Bool
        }
        struct Vehicle: Decodable {
            var kind: String
            var x: Double
            var opacity: Double
            var moving: Bool
            var siren: Bool
        }
        struct Robber: Decodable {
            var x: Double
            var y: Double
            var flip: Bool
            var opacity: Double
            var sack: Bool
            var cap: Bool
            var armUp: Bool
            var size: Double
        }
        struct Bubble: Decodable {
            var text: String
            var x: Double
            var y: Double
            var k: Double
        }
        struct Alien: Decodable {
            var index: Int
            var x: Double
            var y: Double
            var opacity: Double
            var scale: Double
        }
        var name: String
        var width: Double
        var time: Double
        var phase: String
        var night: Bool
        var plane: Plane
        var flag: Flag?
        var flightCode: String
        var flightGlow: Double
        var ground: Ground
        var bus: Bus?
        var vehicles: [Vehicle]
        var robbers: [Robber]
        var bubbles: [Bubble]
        var aliens: [Alien]
        var mars: Double

        var scene: RunwayScene {
            var s = RunwayScene(width: width, time: time)
            s.phase = RunwayPhase(rawValue: phase) ?? .idle
            s.plane = RunwayPlane(
                craft: RunwayCraft(rawValue: plane.craft) ?? .jet, x: plane.x, y: plane.y, rotation: plane.rotation,
                door: plane.door, gearUp: plane.gearUp, engines: plane.engines, beacon: plane.beacon, fire: plane.fire,
                beam: plane.beam, hover: plane.hover, far: plane.far)
            s.flag = flag.map { RunwayFlag(title: $0.title, unfurl: $0.unfurl, flying: $0.flying) }
            s.flightCode = flightCode
            s.flightGlow = flightGlow
            s.ground = RunwayGround(
                stairsAway: ground.stairsAway, crewAway: ground.crewAway, launchPad: ground.launchPad,
                fueling: ground.fueling, smoke: ground.smoke)
            s.bus = bus.map {
                RunwayBus(
                    position: CGPoint(x: $0.x, y: $0.y), facing: $0.facing, opacity: $0.opacity, doorOpen: $0.doorOpen,
                    moving: $0.moving)
            }
            s.vehicles = vehicles.map {
                RunwayVehicle(
                    kind: $0.kind == "swatSUV" ? .swatSUV : $0.kind == "patrolCar" ? .patrolCar : .schoolBus, x: $0.x,
                    opacity: $0.opacity, moving: $0.moving, sirenPhase: $0.siren)
            }
            s.figures = robbers.map {
                RunwayFigure(
                    look: PersonLook(shirt: 0x2B3E9A, pants: 0x15181F, hair: 0x15181F),
                    pose: PersonPose(act: $0.armUp ? .chat : .run, flip: $0.flip, size: $0.size),
                    foot: CGPoint(x: $0.x, y: $0.y), opacity: $0.opacity,
                    robber: RobberGear(sack: $0.sack, cap: $0.cap, armUp: $0.armUp))
            }
            s.bubbles = bubbles.map { RunwayBubble(text: $0.text, anchor: CGPoint(x: $0.x, y: $0.y), scale: $0.k) }
            s.aliens = aliens.map {
                RunwayAlien(
                    index: $0.index, position: CGPoint(x: $0.x, y: $0.y), opacity: $0.opacity, scale: $0.scale,
                    boardingGlow: 0)
            }
            s.mars = mars
            return s
        }
    }

    nonisolated private static let folder = ProcessInfo.processInfo.environment["HV11_RUNWAY_COMPARE"]

    @Test(.enabled(if: folder != nil)) func sideBySide() throws {
        let folder = try #require(Self.folder)
        let data = try Data(contentsOf: URL(fileURLWithPath: folder + "/scenes.json"))
        let scenes = try JSONDecoder().decode([MockScene].self, from: data)
        for mock in scenes {
            let scene = mock.scene
            let app = try #require(RunwayDrawRender.scene(scene, night: mock.night, scale: 2, background: true))
            var images: [CGImage] = []
            let mockPath = folder + "/hv11-runway-mock-\(mock.name).svg.png"
            if let source = NSImage(contentsOfFile: mockPath)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                let top = source.cropping(to: CGRect(x: 0, y: 0, width: source.width, height: 256))
            {
                images.append(top)
            }
            images.append(app.image)
            RunwayDrawRender.save(images, to: "/tmp/hv11-runway-\(mock.name).png")
        }
    }
}
