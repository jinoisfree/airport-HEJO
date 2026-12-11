// 벨트 화면의 시계 쪽(`BeltRuntime`) 시험: 보일 때만 계산이 진행되고, 2배 확대가 0.2초에 걸쳐(동작 줄이기에서는 바로) 이뤄지며
// 그동안 장면이 끊기지 않고, 구성 값(프로젝트·날짜·오늘 토큰)이 바뀔 때만 장면을 새로 만든다.
import CoreGraphics
import Foundation
import Testing

@testable import HejoApp

@MainActor struct BeltRuntimeTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let key = BeltRuntime.Key(seed: 42, count: 11)

    /// 18.AC-07: 멈춤(창이 안 보이거나 벨트가 화면에 없음)에서는 계산 걸음이 늘지 않고, 다시 돌 때 시간이 크게 뛰지 않는다.
    @Test func stepsOnlyWhileRunning() throws {
        let runtime = BeltRuntime()
        var date = start
        for _ in 0..<30 {
            _ = runtime.frame(at: date, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .running)
            date += 1.0 / 60
        }
        let simulation = try #require(runtime.simulation)
        let steps = simulation.steps
        let frames = runtime.steppedFrames
        #expect(frames == 29)
        for _ in 0..<120 {
            _ = runtime.frame(at: date, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .paused)
            date += 1.0 / 60
        }
        #expect(runtime.simulation?.steps == steps)
        #expect(runtime.steppedFrames == frames)
        // 다시 돌기 시작한 첫 그림은 멈춘 동안의 시간을 따라잡지 않는다.
        date += 60
        _ = runtime.frame(at: date, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .running)
        #expect(runtime.simulation?.steps == steps)
        _ = runtime.frame(at: date + 1.0 / 60, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .running)
        #expect(runtime.simulation?.steps == steps + 1)
    }

    /// 18.AC-06: 동작 줄이기에서는 시간이 흘러도 같은 한 장면이고 계산(추격)이 돌지 않는다.
    @Test func reducedMotionShowsTheSameStillScene() {
        let runtime = BeltRuntime()
        let first = runtime.frame(at: start, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .still)
        let later = runtime.frame(at: start + 30, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .still)
        #expect(first.scene == later.scene)
        #expect(first.scene.time == nil)
        #expect(runtime.simulation == nil)
        #expect(runtime.steppedFrames == 0)
        #expect(!later.scene.people.contains { if case .swat = $0.look.role { true } else { false } })
        // 확대도 바로 끝난다.
        let zoomed = runtime.frame(at: start + 31, key: key, columnWidth: 28, height: 480, zoomed: true, mode: .still)
        #expect(zoomed.width == 56 && zoomed.zoom == 1)
        #expect(zoomed.scene.length == 240)
    }

    /// 20.AC-01·03: 확대는 0.2초에 걸쳐 폭 28 → 56, 그동안 사람 수와 사람이 그대로이고 장면을 새로 만들지 않으며,
    /// 보이는 길이가 절반이 되는 만큼 세로 위치가 같은 비율로 옮겨진다.
    @Test func zoomTransitionKeepsTheSceneGoing() throws {
        let runtime = BeltRuntime()
        var date = start
        var frame = runtime.frame(at: date, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .running)
        let ids = Set(frame.scene.people.filter { $0.id < 10_000 }.map(\.id))
        #expect(ids.count == 11)
        var widths: [CGFloat] = []
        var reachedAt: Double?
        for index in 1...30 {
            date += 1.0 / 60
            let before = try #require(runtime.simulation)
            frame = runtime.frame(at: date, key: key, columnWidth: 28, height: 480, zoomed: true, mode: .running)
            let after = try #require(runtime.simulation)
            widths.append(frame.width)
            #expect(abs(frame.scene.length - 480 / frame.scale) < 1e-3)
            #expect(Set(frame.scene.people.filter { $0.id < 10_000 }.map(\.id)) == ids)
            #expect(after.steps == before.steps + 1)   // 새로 만들지 않고 이어 간다
            if frame.zoom == 1, reachedAt == nil { reachedAt = Double(index) / 60 }
        }
        #expect(widths == widths.sorted())
        #expect(widths.first! > 28 && widths.first! < 56)
        #expect(widths.last == 56)
        let reached = try #require(reachedAt)
        #expect(reached >= 0.2 - 1e-9 && reached < 0.2 + 2.0 / 60)

        // 멈춘 상태에서 바로 줄이면 위치가 정확히 2배가 된다(같은 사람·같은 차례).
        let zoomedRiders = try #require(runtime.simulation).riders
        frame = runtime.frame(at: date, key: key, columnWidth: 28, height: 480, zoomed: false, mode: .paused)
        let restored = try #require(runtime.simulation).riders
        #expect(frame.width == 28)
        #expect(restored.map(\.id) == zoomedRiders.map(\.id))
        for (a, b) in zip(zoomedRiders, restored) { #expect(abs(b.y - a.y * 2) < 1e-9) }
    }

    /// 18.AC-04·05: 사람 수는 오늘 토큰으로, 구성 씨앗은 프로젝트와 그날 날짜로 정한다. 구성 값이 바뀔 때만 새로 만든다.
    @Test func keyFollowsProjectDayAndTokens() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let runtime = BeltRuntime(calendar: calendar)
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 23, minute: 59, second: 59))!
        let a = runtime.key(at: evening, projectID: "proj_a", tokens: nil)
        #expect(a.count == 11 && a.seed == BeltSeed.make(projectID: "proj_a", date: evening, calendar: calendar))
        #expect(runtime.key(at: evening, projectID: "proj_a", tokens: 300_000).count == 15)
        #expect(runtime.key(at: evening, projectID: "proj_a", tokens: 1_000_000).count == 20)
        let midnight = evening + 1
        #expect(runtime.key(at: midnight, projectID: "proj_a", tokens: nil).seed != a.seed)
        #expect(runtime.key(at: evening, projectID: "proj_b", tokens: nil).seed != a.seed)

        _ = runtime.frame(at: evening, key: a, columnWidth: 28, height: 480, zoomed: false, mode: .running)
        let first = try #require(runtime.simulation)
        _ = runtime.frame(at: evening + 0.5, key: a, columnWidth: 28, height: 600, zoomed: false, mode: .running)
        #expect(runtime.simulation?.riders.map(\.id) == first.riders.map(\.id))
        #expect((runtime.simulation?.steps ?? 0) > first.steps)
        let busier = BeltRuntime.Key(seed: a.seed, count: 15)
        _ = runtime.frame(at: evening + 0.6, key: busier, columnWidth: 28, height: 480, zoomed: false, mode: .running)
        #expect(runtime.simulation?.riders.count == 15)
    }
}
