// 관제실 칸 다시 그리기 줄이기(작업 449b53df 인계서 11.3절 T-6·T-8).
// T-8: 다시 그리는 시각 격자 위의 시각에서 그린 장면(`OfficeScenery`, 432×309)은 변경 전과 화소가 같다.
// T-6: 실제 창에 칸을 띄워 두면 틀·펫 그림·낮밤 효과가 입력이 바뀔 때만 다시 만들어진다.
import AppKit
import CryptoKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("관제실 칸 다시 그리기", .serialized, .oneWindow)
struct ControlRoomRenderTests {
    // 1970-01-02 00:00 KST(정각 시각은 1/4·1/10·1/20초 격자 모두의 위에 있다).
    private static let midnight = Date(timeIntervalSince1970: 15 * 3600)

    private static func kst(_ hour: Double, plus seconds: Double = 0) -> Date {
        midnight.addingTimeInterval(hour * 3600 + seconds)
    }

    // MARK: T-8 화소 보존

    /// 그릴 장면 하나. 비행체는 프로세스마다 무작위 씨앗(`OfficeDaylight.seed`)으로 정해지므로,
    /// 상수 해시를 쓰는 장면은 20초 간격의 후보 두 시각 중 비행체가 없는 첫 시각을 쓴다
    /// (비행체 구간은 75초에 한 번 12초뿐이라 20초 떨어진 두 시각이 함께 걸리지 않는다).
    private struct Scene {
        let name: String
        let hour: Double
        let reduced: Bool
        let hunt: Bool
    }

    private static let scenes = [
        Scene(name: "day", hour: 12, reduced: false, hunt: false),
        Scene(name: "dusk", hour: 18, reduced: false, hunt: false),
        Scene(name: "night", hour: 19.5, reduced: false, hunt: true),
        Scene(name: "snack", hour: 22, reduced: false, hunt: false),
        Scene(name: "reduced", hour: 21, reduced: true, hunt: false),
    ]

    /// 변경 전 코드(기준 커밋 86a573a)에서 그린 그림의 해시(sRGB 8비트 RGBA 화소의 SHA-256 앞 16자리). 키는 `장면@후보초`.
    /// 여러 프로세스(씨앗이 다른)에서 같은 값이 나온 것을 확인해 적었다.
    private static let recorded: [String: String] = [
        "day@0": "037c7204a90441f5", "day@20": "78ca886293feca73",
        "dusk@0": "724f54aba591a0bd", "dusk@20": "b3d761a900821081",
        "night@0": "32bfdf6671605b6b", "night@20": "0d1ef4692380ad37",
        "snack@0": "c0ccc265585a3ed1", "snack@20": "6cbf0ccdbd26c8e4",
        "reduced@0": "2e38024c886dc891",
    ]

    /// 그리기 결과를 sRGB 판(CPU)에 직접 받는다. `ImageRenderer.cgImage`는 같은 입력에서도 몇 화소가 1단계씩 흔들려
    /// 해시 비교에 쓸 수 없다(확인함). 이 경로는 반복해 그려도 같다.
    private static func render(_ scenery: OfficeScenery) throws -> CGImage {
        let renderer = ImageRenderer(content: scenery.frame(width: 432, height: 309).environment(\.colorScheme, .light))
        renderer.scale = 1
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 432, height: 309, bitsPerComponent: 8, bytesPerRow: 432 * 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        renderer.render { _, draw in draw(context) }
        let image = try #require(context.makeImage())
        #expect(image.width == 432 && image.height == 309)
        return image
    }

    private static func scenery(at date: Date, reduced: Bool, hunt: Bool) throws -> OfficeScenery {
        let atlas = try #require(OfficeAtlas.shared)
        let frame = hunt ? OfficeFrame(motion: .look, index: 29, picture: .phoneHunt) : OfficeFrame(motion: .work, index: 0)
        // 칸(216×138)을 2배로 본 것과 같은 보이는 높이(위쪽 하늘이 조금 잘린다).
        return OfficeScenery(image: atlas.image(frame), pose: frame.picture, date: date, reduced: reduced,
                             visibleHeight: 276, foreground: atlas.foreground(frame))
    }

    /// sRGB 8비트 RGBA 판에 다시 그린 화소.
    private static func pixels(_ image: CGImage) throws -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        return data
    }

    private static func hash(_ image: CGImage) throws -> String {
        SHA256.hash(data: try pixels(image)).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    private static func hasFlight(_ date: Date) -> Bool {
        OfficeDaylight(date: ServerDisplayClock.adjusted(date), reduced: false).flight != nil
    }

    @Test("T-8: 격자 위 시각(낮·노을·밤·야식·동작 줄이기)의 그림은 변경 전 해시와 같다")
    func pixelsMatchRecordedHashes() throws {
        var seen = Set<String>()
        for scene in Self.scenes {
            let offsets: [Double] = scene.reduced ? [0] : [0, 20]
            let free = offsets.filter { scene.reduced || !Self.hasFlight(Self.kst(scene.hour, plus: $0)) }
            #expect(!free.isEmpty, "\(scene.name): 20초 떨어진 두 후보가 모두 비행체 구간이다")
            for offset in free {
                let date = Self.kst(scene.hour, plus: offset)
                let image = try Self.render(Self.scenery(at: date, reduced: scene.reduced, hunt: scene.hunt))
                let actual = try Self.hash(image)
                // 같은 입력을 두 번 그려도 같다(해시 비교가 그리기의 흔들림에 걸리지 않는다).
                #expect(try Self.hash(Self.render(Self.scenery(at: date, reduced: scene.reduced, hunt: scene.hunt))) == actual)
                // 장면마다 그림이 달라야 한다(빈 그림이면 모두 같아진다).
                #expect(seen.insert(actual).inserted, "\(scene.name)@\(Int(offset)) 그림이 다른 장면과 같다")
                let key = "\(scene.name)@\(Int(offset))"
                guard let expected = Self.recorded[key] else {
                    Issue.record("기록된 해시가 없다: \"\(key)\": \"\(actual)\"")
                    continue
                }
                #expect(actual == expected, "\(key) 그림이 변경 전과 다르다")
            }
        }
    }

    /// 낮 12시 이후 비행체가 지나가는 구간 안의 격자 시각(1/20초 위). 씨앗이 프로세스마다 달라 상수로 둘 수 없어 찾는다.
    private static func flightDate() throws -> Date {
        let start = kst(12)
        let second = try #require((0..<150).first { hasFlight(start.addingTimeInterval(Double($0))) })
        // 구간 첫 초에서 3초 들어간 곳(구간은 12초).
        let date = start.addingTimeInterval(Double(second) + 3)
        try #require(hasFlight(date))
        return date
    }

    @Test("T-8: 비행체 구간 — 같은 격자 칸 안의 두 시각은 같은 그림이고, 다음 칸은 다른 그림이다")
    func flightSameGridCell() throws {
        // 비행체의 모양·위치는 프로세스마다 다른 씨앗에 걸려 변경 전 해시를 상수로 박을 수 없다.
        // 대신 격자(1/20초) 칸 안에서는 그림이 같고, 다음 칸에서는 비행체·구름이 움직여 다르다는 것을 본다.
        let date = try Self.flightDate()
        let base = try Self.hash(Self.render(Self.scenery(at: date, reduced: false, hunt: false)))
        let inside = try Self.hash(Self.render(Self.scenery(at: date.addingTimeInterval(0.04), reduced: false, hunt: false)))
        // 0.05는 부동소수 반올림으로 같은 칸에 떨어질 수 있어 칸 안쪽(0.06)을 쓴다.
        let next = try Self.hash(Self.render(Self.scenery(at: date.addingTimeInterval(0.06), reduced: false, hunt: false)))
        #expect(base == inside, "1/20초 칸 안에서 그림이 바뀌었다")
        #expect(base != next, "다음 1/20초 칸에서 비행체가 움직이지 않았다")
    }

    // MARK: T-6 다시 그리기 횟수

    /// `hour`시 정각 이후, 그 뒤 `length`초 동안 비행체가 지나가지 않는 첫 정수 초.
    private static func flightFreeStart(_ hour: Double, length: Double = 8) throws -> Date {
        let base = kst(hour)
        let second = try #require((0..<300).first { start in
            stride(from: 0.0, through: length, by: 0.05).allSatisfy {
                !hasFlight(base.addingTimeInterval(Double(start) + $0))
            }
        })
        return base.addingTimeInterval(Double(second))
    }

    private struct Counts: CustomStringConvertible {
        let tick, chrome, picture, effects: Int
        var description: String { "시계 \(tick), 틀 \(chrome), 펫 그림 \(picture), 낮밤 효과 \(effects)" }
    }

    /// 실제 창에 관제실 칸을 띄우고 `seconds`초 둔 뒤 센 횟수. 장면 시각은 `start`부터 실제 시간만큼 흐른다.
    private static func measure(_ model: TerminalModel, start: Date, seconds: Double = 4) async throws -> Counts {
        let probe = OfficeRenderProbe()
        let opened = Date()
        let clock = OfficeSceneClock { start.addingTimeInterval($0.timeIntervalSince(opened)) }
        let view = ControlRoomBox(model: model)
            .frame(width: TerminalColumnLayout.gatesWidth)
            .environment(\.officeRenderProbe, probe)
            .environment(\.officeSceneClock, clock)
            .environment(\.hejoReduceMotion, false)
            .environment(\.palette, TerminalPalette.make(isDark: true))
        // 시험 프로세스의 이벤트 루프를 시작·중지하면 뒤따르는 다른 창의 시계도 멈춘다.
        NSApplication.shared.finishLaunching()
        let window = CoverableWindow(
            contentRect: CGRect(x: 80, y: 80, width: TerminalColumnLayout.gatesWidth, height: ControlRoomBox.height),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { RowInteraction.close(window) }
        try await Task.sleep(for: .seconds(seconds))
        return Counts(tick: probe.count(.tick), chrome: probe.count(.chrome), picture: probe.count(.picture),
                      effects: probe.count(.effects))
    }

    @Test("T-6: 4초 동안 틀은 2회 이하, 낮밤 효과는 낮 20회·야식 시간 46회 이하로 다시 만들어진다")
    func redrawCounts() async throws {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.head?.isAssigned == true && model.headProject != nil })

        let noon = try await Self.measure(model, start: Self.flightFreeStart(12))
        print("T-6 낮(비행체·김 없음) 4초: \(noon)")
        #expect(noon.tick >= 40, "시계가 뛰지 않았다: \(noon)")
        #expect(noon.chrome <= 2, "틀이 시계마다 다시 만들어졌다: \(noon)")
        #expect(noon.picture >= 1 && noon.picture < noon.tick, "펫 그림이 시계마다 다시 만들어졌다: \(noon)")
        #expect(noon.effects >= 8 && noon.effects <= 20, "낮밤 효과(초당 4회 격자): \(noon)")

        let snack = try await Self.measure(model, start: Self.flightFreeStart(22))
        print("T-6 야식(김 있음) 4초: \(snack)")
        #expect(snack.tick >= 40, "시계가 뛰지 않았다: \(snack)")
        #expect(snack.chrome <= 2, "틀이 시계마다 다시 만들어졌다: \(snack)")
        #expect(snack.picture >= 1 && snack.picture < snack.tick, "펫 그림이 시계마다 다시 만들어졌다: \(snack)")
        #expect(snack.effects >= 20 && snack.effects <= 46, "낮밤 효과(초당 10회 격자): \(snack)")
    }

    @Test("T-8: 비행체가 없을 때 같은 격자 칸(낮 1/4초, 야식 1/10초, 동작 줄이기 1초) 안의 시각은 같은 그림이다")
    func sameGridCellSamePixels() throws {
        for scene in Self.scenes {
            let offsets: [Double] = scene.reduced ? [0] : [0, 20]
            let offset = try #require(offsets.first { scene.reduced || !Self.hasFlight(Self.kst(scene.hour, plus: $0)) })
            let date = Self.kst(scene.hour, plus: offset)
            let step = scene.reduced ? 1 : (OfficeDaylight(date: date, reduced: false).snack ? 0.1 : 0.25)
            let base = try Self.hash(Self.render(Self.scenery(at: date, reduced: scene.reduced, hunt: scene.hunt)))
            let inside = try Self.hash(Self.render(Self.scenery(at: date.addingTimeInterval(step * 0.8),
                                                                reduced: scene.reduced, hunt: scene.hunt)))
            #expect(base == inside, "\(scene.name): 격자 칸(\(step)초) 안에서 그림이 바뀌었다")
        }
    }

    // 같은 입력, 같은 시각의 연속 장면을 두 빌드에서 PNG로 비교한다. 실제 창이나 화면을 캡처하지 않는다.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_FRAMES"] != nil))
    func motionFrames() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HEJO_FRAMES"])
        func save(_ image: CGImage?, _ name: String) throws {
            let bitmap = NSBitmapImageRep(cgImage: try #require(image))
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        func renderCanvas(size: CGSize, paint: @escaping (inout GraphicsContext, CGSize) -> Void) -> CGImage? {
            SceneCanvas.image(Canvas { context, size in paint(&context, size) }, size: size, scale: 1)
        }
        let stage = RunwayStage(engine: RunwayEngine(seed: 3, width: 860))
        let belt = BeltRuntime()
        let atlas = try #require(OfficeAtlas.shared)
        let start = Self.kst(12)
        let tracker = ControlRoomTracker()
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 432, height: 309)
        for index in 0...12 {
            let time = Double(index) / 20
            let date = start.addingTimeInterval(time)
            let scene = RunwaySceneView.frame(stage: stage, date: date, width: 860, visible: true, reduceMotion: false)
            try save(renderCanvas(size: CGSize(width: 860, height: 120)) { context, size in
                RunwaySceneView.paint(scene: scene, in: &context, size: size, night: false)
            }, "runway-\(index)")
            let people = belt.frame(at: date, key: .init(seed: 3, count: 8), columnWidth: 28, height: 540, zoomed: false, mode: .running)
            try save(renderCanvas(size: CGSize(width: 28, height: 540)) { context, size in
                BeltPainter.draw(scene: people.scene, in: &context, size: size, scale: people.scale, palette: BeltDrawProbe.darkPalette)
            }, "belt-\(index)")
            let frame = OfficeFrame(motion: .work, index: OfficeMotion.work.frame(at: time))
            for offset in [0, 20, 40] where !Self.hasFlight(date.addingTimeInterval(Double(offset))) {
                let office = OfficeScenery(image: atlas.image(frame), pose: frame.picture, date: date.addingTimeInterval(Double(offset)),
                                            reduced: false, visibleHeight: 276, foreground: atlas.foreground(frame))
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                tracker.paint(office, on: layer, size: layer.bounds.size, scale: 1, probe: nil)
                CATransaction.commit()
                let context = try #require(CGContext(data: nil, width: 432, height: 309, bitsPerComponent: 8, bytesPerRow: 432 * 4,
                                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                layer.render(in: context)
                try save(context.makeImage(), "office-\(offset)-\(index)")
            }
        }
    }
}
