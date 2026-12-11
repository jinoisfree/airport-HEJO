// 활주로 화면 쪽(REQ-HV11-24): 보이지 않으면 걸음이 늘지 않음, 동작 줄이기, 너비 맞춤(600·860·1200), 옛 코드 정리, 접근성 이름.
import CoreGraphics
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct RunwayViewTests {
    // 24.AC-05 접근성 이름은 "활주로. 오늘 이륙 N" 그대로다.
    @Test func accessibilityLabelKeepsTheTodayCount() {
        #expect(RunwayView.accessibilityLabel(todayCount: 0) == "활주로. 오늘 이륙 0")
        #expect(RunwayView.accessibilityLabel(todayCount: 12) == "활주로. 오늘 이륙 12")
    }

    // 24.AC-02 창이 보이지 않으면 계산하지 않는다(걸음 수가 늘지 않음). 다시 보이면 밀린 시간을 한꺼번에 돌리지 않는다.
    @Test func hiddenWindowDoesNotStep() {
        let script = FakeRunwayScript()
        let stage = RunwayStage.fake(script)
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        for index in 0..<30 {
            _ = RunwaySceneView.frame(stage: stage, date: start + Double(index) / 60, width: 860, visible: false, reduceMotion: false)
        }
        #expect(stage.stepCount == 0)
        #expect(stage.scene.time == 0)
        _ = RunwaySceneView.frame(stage: stage, date: start + 1, width: 860, visible: true, reduceMotion: false)
        _ = RunwaySceneView.frame(stage: stage, date: start + 1 + 1.0 / 60, width: 860, visible: true, reduceMotion: false)
        #expect(stage.stepCount == 2)
        #expect(abs(stage.scene.time - 1.0 / 60) < 1e-9)
        // 가려졌다 10초 뒤 다시 보임 → 첫 프레임은 0초, 다음 프레임도 한 걸음 상한(0.1초) 안.
        _ = RunwaySceneView.frame(stage: stage, date: start + 2, width: 860, visible: false, reduceMotion: false)
        _ = RunwaySceneView.frame(stage: stage, date: start + 12, width: 860, visible: true, reduceMotion: false)
        _ = RunwaySceneView.frame(stage: stage, date: start + 13, width: 860, visible: true, reduceMotion: false)
        #expect(stage.stepCount == 4)
        #expect(abs(stage.scene.time - (1.0 / 60 + RunwayStage.maximumStep)) < 1e-9)
    }

    // 화면의 너비가 장면 계산에 그대로 전해진다.
    @Test func frameWidthResizesTheScene() {
        let stage = RunwayStage(engine: RunwayEngine(seed: 3, width: 860))
        _ = RunwaySceneView.frame(stage: stage, date: Date(), width: 600, visible: true, reduceMotion: false)
        #expect(stage.scene.width == 600)
        _ = RunwaySceneView.frame(stage: stage, date: Date(), width: 1200, visible: true, reduceMotion: false)
        #expect(stage.scene.width == 1200)
    }

    // 24.AC-01 동작 줄이기: 기체가 시작점에 서 있는 동안 시간이 흘러도 장면이 같다. 일이 진행 중이면 깃발과 편명 빛이 보인다.
    // 끝나면 움직임 없이 다음 기체로 바뀐다.
    @Test func reduceMotionFreezesTheScene() {
        let stage = RunwayStage(engine: RunwayEngine(seed: 5, width: 860))
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = RunwaySceneView.frame(stage: stage, date: start, width: 860, visible: true, reduceMotion: true)
        let still = stage.scene
        for index in 1...20 {
            _ = RunwaySceneView.frame(stage: stage, date: start + Double(index) * 0.5, width: 860, visible: true, reduceMotion: true)
        }
        #expect(stage.scene == still)
        let topic = HejoAppTestTopic.make("rm_1", status: .boarding)
        stage.topicUpdated(topic, takeoff: false)
        _ = RunwaySceneView.frame(stage: stage, date: start + 11, width: 860, visible: true, reduceMotion: true)
        #expect(stage.scene.flag?.title == topic.title)
        #expect(stage.scene.flightCode == topic.flightCode)
        #expect(stage.scene.flightGlow > 0)
        let working = stage.scene
        _ = RunwaySceneView.frame(stage: stage, date: start + 12, width: 860, visible: true, reduceMotion: true)
        #expect(stage.scene == working)
        let craft = stage.scene.plane.craft
        stage.topicUpdated(HejoAppTestTopic.make("rm_1", status: .departed), takeoff: true)
        _ = RunwaySceneView.frame(stage: stage, date: start + 13, width: 860, visible: true, reduceMotion: true)
        #expect(stage.scene.phase == .idle)
        #expect(stage.scene.plane.craft == craft.next)
        #expect(stage.scene.plane.x == still.plane.x && stage.scene.plane.y == still.plane.y)
        #expect(stage.director.claim == nil)
    }

    // 24.AC-03 너비 600·860·1200: 왼쪽 기준 요소(기체, 버스 길)는 같은 자리, 오른쪽으로 가는 것(이륙 끝점·화성·편명 빛)은 너비를 따른다.
    // 무빙워크 끝 자리는 `TerminalColumnLayout`에서 계산한 값과 같다.
    @Test func widthKeepsLeftAnchorsAndStretchesRightward() {
        let widths: [CGFloat] = [600, 860, 1200]
        #expect(RunwayEngine.walkEndX == RunwayLayout.walkEndX)
        #expect(RunwayLayout.walkEndX == TerminalColumnLayout.gatesWidth + TerminalColumnLayout.columnGap + TerminalColumnLayout.movingWalkWidth / 2)

        var idlePlanes: [RunwayPlane] = []
        var busPaths: [[CGPoint]] = []
        var farthest: [CGFloat] = []
        for width in widths {
            let stage = RunwayStage(engine: RunwayEngine(seed: 11, width: width))
            var buses: [CGPoint] = []
            for _ in 0..<300 {
                stage.step(dt: 1.0 / 30, reduceMotion: false)
                if let bus = stage.scene.bus { buses.append(bus.position) }
            }
            idlePlanes.append(stage.scene.plane)
            busPaths.append(buses)
            // 비행기(첫 기체)의 이륙: 달린 끝점이 너비를 따른다.
            stage.topicUpdated(HejoAppTestTopic.make("w_\(Int(width))", status: .departed), takeoff: true)
            var maxX: CGFloat = 0
            for _ in 0..<(30 * 40) {
                stage.step(dt: 1.0 / 30, reduceMotion: false)
                if stage.scene.phase == .takeoff, stage.scene.plane.far == nil { maxX = max(maxX, stage.scene.plane.x) }
                if stage.scene.phase == .idle { break }
            }
            farthest.append(maxX)
        }
        #expect(idlePlanes.allSatisfy { $0 == idlePlanes[0] })
        #expect(busPaths.allSatisfy { $0 == busPaths[0] })
        #expect(farthest[0] > 0 && farthest[0] < farthest[1] && farthest[1] < farthest[2])
        let mars = widths.map { RunwayEngine.mars(width: $0).center.x }
        #expect(mars[0] < mars[1] && mars[1] < mars[2])
        #expect(zip(widths, mars).allSatisfy { $0.1 < $0.0 })
        let glow = widths.map { RunwayEngine.flightGlowCenter(width: $0).x }
        #expect(glow[0] < glow[1] && glow[1] < glow[2])
    }

    // 24.AC-04 옛 이름이 앱 소스에 없고, 활주로 화면을 쓰는 곳은 한 곳뿐이다.
    @Test func oldRunwayCodeIsGone() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/HejoApp")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        var texts: [(String, String)] = []
        for file in files { texts.append((file.lastPathComponent, try String(contentsOf: file, encoding: .utf8))) }
        for name in ["HoldingPlane", "TakeoffPlane", "TakeoffMotion", "takeoffFinished", "takeoff.active", "takeoff.waiting"] {
            let hits = texts.filter { $0.1.contains(name) }.map(\.0)
            #expect(hits.isEmpty, "옛 이름 \(name): \(hits)")
        }
        let tracker = try #require(texts.first { $0.0 == "TakeoffTracker.swift" }?.1)
        // 이륙 대기열(활주로에 한 번에 하나만 보이고 나머지가 기다리던 것)은 관측기에서 없어졌다. "대기열"은 입력창 전송 방식에도 쓰는 말이라 관측기만 본다.
        #expect(!tracker.contains("대기열") && !tracker.contains("waiting") && !tracker.contains("active"))
        let uses = texts.flatMap { file in
            file.1.components(separatedBy: "\n").filter { $0.contains("RunwayView(model:") }.map { _ in file.0 }
        }
        #expect(uses == ["TerminalRootView.swift"])
    }
}

/// 시험용 주제 값.
enum HejoAppTestTopic {
    static func make(_ id: String, project: String = "proj_1", status: TopicStatus) -> Topic {
        Topic(
            id: id, projectID: project, title: "주제 \(id)", flightNo: 7, flightCode: "HJ007", status: status,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
    }
}

// 실제 장면 계산 + 실제 그림(사람 그림은 PEOPLE의 구현)으로 그린 활주로 칸이 비어 있지 않고, 저녁과 낮이 다르다.
@Suite @MainActor struct RunwayRenderTests {
    private func render(_ scene: RunwayScene, night: Bool) -> [UInt8] {
        let width = Int(scene.width), height = Int(RunwayMetrics.height)
        let renderer = ImageRenderer(content: Canvas { context, size in
            RunwaySceneView.paint(scene: scene, in: &context, size: size, night: night)
        }.frame(width: CGFloat(width), height: CGFloat(height)))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return [] }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// 서로 다른 색(알파 포함 RGBA) 수.
    private func colorCount(_ pixels: [UInt8]) -> Int {
        var seen = Set<UInt32>()
        var index = 0
        while index + 3 < pixels.count {
            seen.insert(UInt32(pixels[index]) << 24 | UInt32(pixels[index + 1]) << 16 | UInt32(pixels[index + 2]) << 8 | UInt32(pixels[index + 3]))
            index += 4
        }
        return seen.count
    }

    @Test func realEngineAndPainterDrawAFullScene() {
        let stage = RunwayStage(engine: RunwayEngine(seed: 21, width: 860))
        for _ in 0..<90 { stage.step(dt: 1.0 / 30, reduceMotion: false) }
        let idle = stage.scene
        #expect(!idle.figures.isEmpty || idle.bus != nil)
        let day = render(idle, night: false)
        let night = render(idle, night: true)
        #expect(day.count == 860 * 128 * 4)
        // 바탕 한 색이 아니라 기체·바닥·사람이 그려졌다.
        #expect(colorCount(day) > 40)
        #expect(colorCount(night) > 40)
        #expect(day != night)
        // 바탕은 화면이 칠한다: 모든 픽셀이 불투명하다(빈 칸이 아니다).
        #expect(stride(from: 3, to: day.count, by: 4).allSatisfy { day[$0] == 255 })

        // 일이 진행 중인 장면(깃발·편명 빛)도 그려지고 평소와 다르다.
        stage.topicUpdated(HejoAppTestTopic.make("draw_1", status: .boarding), takeoff: false)
        for _ in 0..<(30 * 12) { stage.step(dt: 1.0 / 30, reduceMotion: false) }
        #expect(stage.scene.flag != nil)
        let working = render(stage.scene, night: false)
        #expect(colorCount(working) > 40)
        #expect(working != day)
    }
}
