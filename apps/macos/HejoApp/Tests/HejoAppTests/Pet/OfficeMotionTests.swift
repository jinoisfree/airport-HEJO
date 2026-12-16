// 관제실 칸 펫의 동작 결정·졸기·타임라인·시선 방향 컷·동작 줄이기(순수 값, 화면 없음). 작업 head-control-room.
import CoreGraphics
import Foundation
import Testing
@testable import HejoApp

@Suite struct OfficeMotionTests {
    private func signals(asked: Bool = false, failed: Bool = false, working: Bool = false, awaiting: Bool = false) -> PetSignals {
        var value = PetSignals()
        value.asked = asked
        value.failed = failed
        value.working = working
        value.awaitingReply = awaiting
        return value
    }

    /// 칸 216×138(화면 좌표, y 위로 +). 그림 높이는 216 / (1482/1062).
    private let box = CGRect(x: 100, y: 200, width: 216, height: 138)

    // 규칙: 컷 수·한 바퀴 길이가 원본 timing-ms.json과 같다(49장).
    @Test func framesAndTimingMatchSource() {
        #expect(OfficeMotion.allCases.map(\.frameCount).reduce(0, +) == 49)
        #expect(OfficeMotion.work.frameCount == 6 && OfficeMotion.work.cycleMilliseconds == 820)
        #expect(OfficeMotion.glasses.cycleMilliseconds == 1030)
        #expect(OfficeMotion.phone.cycleMilliseconds == 6600)
        #expect(OfficeMotion.sleep.frameCount == 15)
        #expect(OfficeMotion.look.frameCount == 16)
        #expect(OfficeMotion.sleep.resourceName(frame: 0) == "sleep-01")
        #expect(OfficeMotion.look.resourceName(frame: 15) == "look-16")
        #expect(OfficeMotion.look.resourceName(frame: 16) == "look-01")
    }

    // 규칙: 바탕화면 펫과 같은 우선순위(허락 대기 → 답 대기 → 작업 중 → 쉬기). 오류는 무시한다.
    @Test func priority() {
        #expect(OfficeMotion.base(for: signals()) == .look)
        #expect(OfficeMotion.base(for: signals(failed: true)) == .look)
        #expect(OfficeMotion.base(for: signals(working: true)) == .work)
        #expect(OfficeMotion.base(for: signals(failed: true, working: true)) == .work)
        #expect(OfficeMotion.base(for: signals(working: true, awaiting: true)) == .glasses)
        #expect(OfficeMotion.base(for: signals(asked: true, working: true, awaiting: true)) == .phone)
        #expect(OfficeMotion.base(for: signals(asked: true, failed: true)) == .phone)
    }

    // 규칙: 흐른 시간 → 컷. 각 컷 경계에서 다음 컷으로 넘어가고, 마지막 컷 뒤에는 처음으로 돌아간다.
    @Test func timelineLoops() {
        let work = OfficeMotion.work
        #expect(work.frame(at: 0) == 0)
        #expect(work.frame(at: 0.119) == 0)
        #expect(work.frame(at: 0.120) == 1)
        #expect(work.frame(at: 0.599) == 4)
        #expect(work.frame(at: 0.600) == 5)
        #expect(work.frame(at: 0.819) == 5)
        #expect(work.frame(at: 0.820) == 0)
        #expect(work.frame(at: 0.820 * 3 + 0.13) == 1)
        #expect(work.frame(at: -1) == 0)
        let phone = OfficeMotion.phone
        #expect(phone.frame(at: 1.679) == 0)
        #expect(phone.frame(at: 1.680) == 1)
        #expect(phone.frame(at: 6.599) == 5)
        #expect(phone.frame(at: 6.600) == 0)
    }

    // 규칙: 동작이 바뀌면 그 동작의 타임라인을 처음부터 시작한다.
    @Test func motionChangeRestartsTimeline() {
        var playback = OfficePlayback()
        _ = playback.update(now: 10, signals: signals(), pointer: nil, box: nil, reduceMotion: false)
        let started = playback.update(now: 10.5, signals: signals(working: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(started == OfficeFrame(motion: .work, index: 0))
        let later = playback.update(now: 10.5 + 0.25, signals: signals(working: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(later == OfficeFrame(motion: .work, index: 2))
        let asked = playback.update(now: 11, signals: signals(asked: true, working: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(asked == OfficeFrame(motion: .phone, index: 0))
    }

    // 규칙: 쉬기 상태로 180초 조용하면 졸고, 졸기 타임라인은 졸기 시작부터 센다.
    @Test func dozesAfterQuietDelay() {
        var playback = OfficePlayback()
        let pointer = CGPoint(x: 500, y: 500)
        _ = playback.update(now: 0, signals: signals(), pointer: pointer, box: box, reduceMotion: false)
        #expect(playback.update(now: 179.9, signals: signals(), pointer: pointer, box: box, reduceMotion: false).motion == .look)
        #expect(playback.update(now: 180, signals: signals(), pointer: pointer, box: box, reduceMotion: false)
                == OfficeFrame(motion: .sleep, index: 0))
        #expect(playback.update(now: 180.95, signals: signals(), pointer: pointer, box: box, reduceMotion: false)
                == OfficeFrame(motion: .sleep, index: 1))
    }

    // 규칙: 포인터가 움직이면 졸기에서 깨어 쉬기로 돌아가고(멀리서 깨우면 따라보지는 않는다), 다시 180초를 센다.
    @Test func pointerMoveWakesFromSleep() {
        var playback = OfficePlayback()
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false)
        #expect(playback.update(now: 200, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false).motion == .sleep)
        let woke = playback.update(now: 201, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        #expect(woke.motion == .look)
        #expect(!woke.gazing)
        #expect(playback.update(now: 380, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false).motion == .look)
        #expect(playback.update(now: 381, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false).motion == .sleep)
        // 칸 근처 범위 안에서 움직여 깨우면 깨면서 포인터 쪽을 본다.
        var near = OfficePlayback()
        let start = CGPoint(x: box.maxX + 10, y: box.midY + 30)
        let moved = CGPoint(x: box.maxX + 10, y: box.midY - 30)
        _ = near.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(near.update(now: 200, signals: signals(), pointer: start, box: box, reduceMotion: false).motion == .sleep)
        let nearWoke = near.update(now: 201, signals: signals(), pointer: moved, box: box, reduceMotion: false)
        #expect(nearWoke.motion == .look && nearWoke.gazing)
        #expect(nearWoke.index == OfficeLayout.gazeFrame(pointer: moved, box: box))
    }

    // 규칙: 따라보기 범위는 칸보다 사방 24pt 넓다. 경계선 위는 범위 안, 24.5pt는 범위 밖이다.
    @Test func gazeRegionIncludesMargin() {
        let region = OfficeLayout.gazeRegion(inBox: box)
        #expect(region == CGRect(x: 76, y: 176, width: 264, height: 186))
        // 칸 안.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX, y: box.minY), box: box))
        // 사방 24pt 경계.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 24, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.minY - 24), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.maxY + 24), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24, y: box.maxY + 24), box: box))
        // 24.5pt는 범위 밖.
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 24.5, y: box.midY), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24.5, y: box.midY), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.minY - 24.5), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.maxY + 24.5), box: box))
    }

    // 규칙: 칸 밖이어도 범위 안에서 움직이면 따라보고, 범위 밖에서 움직이면 따라보지 않는다.
    @Test func gazeFollowsNearBox() {
        var near = OfficePlayback()
        let start = CGPoint(x: box.maxX + 10, y: box.midY + 30)
        let moved = CGPoint(x: box.maxX + 10, y: box.midY - 30)
        _ = near.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        let following = near.update(now: 1, signals: signals(), pointer: moved, box: box, reduceMotion: false)
        #expect(following.gazing && following.motion == .look)
        #expect(following.index == OfficeLayout.gazeFrame(pointer: moved, box: box))

        var far = OfficePlayback()
        _ = far.update(now: 0, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false)
        let ignored = far.update(now: 1, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        #expect(!ignored.gazing && ignored.index == OfficeMotion.look.frame(at: 1))
    }

    // 규칙: 따라보던 중 포인터가 범위 밖으로 나가면 2.5초를 기다리지 않고 같은 갱신에서 바로 타임라인 컷으로 돌아간다.
    @Test func gazeStopsWhenPointerLeaves() {
        var playback = OfficePlayback()
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        #expect(playback.update(now: 1, signals: signals(), pointer: CGPoint(x: anchor.x + 80, y: anchor.y), box: box, reduceMotion: false).gazing)
        let left = playback.update(now: 1.5, signals: signals(), pointer: CGPoint(x: box.maxX + 30, y: anchor.y), box: box, reduceMotion: false)
        #expect(!left.gazing)
        #expect(left == OfficeFrame(motion: .look, index: OfficeMotion.look.frame(at: 1.5)))
        // 범위 밖에 머무는 동안에도 따라보지 않는다.
        #expect(!playback.update(now: 2, signals: signals(), pointer: CGPoint(x: box.maxX + 30, y: anchor.y), box: box, reduceMotion: false).gazing)
    }

    // 규칙: 신호가 바뀌면(쉬기로 남더라도) 조용함이 깨진다. 작업 중에는 졸지 않는다.
    @Test func signalChangeResetsQuietAndBusyNeverDozes() {
        var playback = OfficePlayback()
        _ = playback.update(now: 0, signals: signals(), pointer: nil, box: nil, reduceMotion: false)
        _ = playback.update(now: 100, signals: signals(failed: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(playback.update(now: 250, signals: signals(failed: true), pointer: nil, box: nil, reduceMotion: false).motion == .look)
        #expect(playback.update(now: 280, signals: signals(failed: true), pointer: nil, box: nil, reduceMotion: false).motion == .sleep)
        // 졸다가 일이 생기면 바로 그 동작으로.
        #expect(playback.update(now: 281, signals: signals(working: true), pointer: nil, box: nil, reduceMotion: false).motion == .work)
        #expect(playback.update(now: 1000, signals: signals(working: true), pointer: nil, box: nil, reduceMotion: false).motion == .work)
        // 일이 끝나면 다시 180초를 센다.
        #expect(playback.update(now: 1001, signals: signals(), pointer: nil, box: nil, reduceMotion: false).motion == .look)
        #expect(playback.update(now: 1180, signals: signals(), pointer: nil, box: nil, reduceMotion: false).motion == .look)
        #expect(playback.update(now: 1181, signals: signals(), pointer: nil, box: nil, reduceMotion: false).motion == .sleep)
    }

    // 규칙: 방향 컷은 0이 위쪽, 시계 방향 22.5도씩(dy는 화면 아래 +). 6pt 안은 무시한다.
    @Test func gazeDirectionBoundaries() {
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: -10) == 0)
        #expect(OfficeLayout.gazeFrame(dx: 10, dy: 0) == 4)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 10) == 8)
        #expect(OfficeLayout.gazeFrame(dx: -10, dy: 0) == 12)
        #expect(OfficeLayout.gazeFrame(dx: 10, dy: -10) == 2)
        // 11.25도(반 칸) 양쪽.
        func at(_ degrees: Double) -> Int? {
            let radians = degrees * .pi / 180
            return OfficeLayout.gazeFrame(dx: CGFloat(sin(radians) * 100), dy: CGFloat(-cos(radians) * 100))
        }
        #expect(at(11.0) == 0)
        #expect(at(11.5) == 1)
        #expect(at(348.5) == 15)
        #expect(at(349.0) == 0)
        #expect(at(354.0) == 0)
        // 6pt 안은 무시, 6pt부터 쓴다.
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 0) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 3, dy: 4) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 5.9, dy: 0) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 6, dy: 0) == 4)
    }

    // 규칙: 기준점은 위쪽이 잘리기 전 원본 그림의 (폭 30%, 높이 62%) 지점이다. 그림은 폭에 맞추고 아래쪽에 붙는다.
    @Test func gazeAnchorUsesUncroppedImage() {
        let imageHeight = 216 / (1482.0 / 1062.0)
        let image = OfficeLayout.imageRect(inBox: box)
        #expect(image.minY == box.minY && image.width == 216)
        #expect(abs(image.height - imageHeight) < 0.0001)
        #expect(image.height > ControlRoomBox.height)  // 위쪽만 잘린다
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        #expect(abs(anchor.x - (100 + 216 * 0.3)) < 0.0001)
        #expect(abs(anchor.y - (200 + imageHeight * 0.38)) < 0.0001)
        // 화면 좌표(y 위로 +)에서 기준점 바로 위·아래·오른쪽.
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x, y: anchor.y + 50), box: box) == 0)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x, y: anchor.y - 50), box: box) == 8)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x + 50, y: anchor.y), box: box) == 4)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x + 3, y: anchor.y), box: box) == nil)
    }

    // 규칙: 쉬기에서 포인터가 움직이면 2.5초 동안 방향 컷을 쓰고, 그 뒤 타임라인으로 돌아간다. 다른 동작에서는 따라보지 않는다.
    @Test func gazeHoldsForTwoAndHalfSeconds() {
        var playback = OfficePlayback()
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        #expect(playback.update(now: 1, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 4, gazing: true))
        #expect(playback.update(now: 3.49, signals: signals(), pointer: right, box: box, reduceMotion: false).gazing)
        let after = playback.update(now: 3.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
        #expect(!after.gazing && after.index == OfficeMotion.look.frame(at: 3.5))
        // 작업 중에는 포인터가 움직여도 작업 컷을 쓴다.
        _ = playback.update(now: 4, signals: signals(working: true), pointer: right, box: box, reduceMotion: false)
        let busy = playback.update(now: 4.1, signals: signals(working: true), pointer: CGPoint(x: anchor.x - 80, y: anchor.y), box: box, reduceMotion: false)
        #expect(busy.motion == .work && !busy.gazing)
        // 칸 위치를 모르면 움직임은 세지만 방향 컷은 못 정한다.
        var unknown = OfficePlayback()
        _ = unknown.update(now: 0, signals: signals(), pointer: .zero, box: nil, reduceMotion: false)
        #expect(!unknown.update(now: 1, signals: signals(), pointer: CGPoint(x: 50, y: 50), box: nil, reduceMotion: false).gazing)
    }

    // 규칙: 동작 줄이기면 각 동작의 첫 컷 하나만(방향 컷도 쓰지 않는다). 동작 결정·졸기는 그대로다.
    @Test func reduceMotionUsesFirstFrame() {
        var playback = OfficePlayback()
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(working: true), pointer: anchor, box: box, reduceMotion: true)
        #expect(playback.update(now: 0.5, signals: signals(working: true), pointer: anchor, box: box, reduceMotion: true)
                == OfficeFrame(motion: .work, index: 0))
        #expect(playback.update(now: 1, signals: signals(), pointer: CGPoint(x: anchor.x + 80, y: anchor.y), box: box, reduceMotion: true)
                == OfficeFrame(motion: .look, index: 0))
        #expect(playback.update(now: 5, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .phone, index: 0))
        _ = playback.update(now: 6, signals: signals(), pointer: nil, box: box, reduceMotion: true)
        #expect(playback.update(now: 190, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .sleep, index: 0))
    }
}
