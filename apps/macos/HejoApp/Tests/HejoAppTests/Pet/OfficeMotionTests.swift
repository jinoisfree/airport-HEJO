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

    // 규칙(K1): 컷 수·한 바퀴 길이가 원본 timing-ms.json과 같다(69장). 두 스크롤 동작은 10컷·1.44초다.
    @Test func framesAndTimingMatchSource() {
        #expect(OfficeMotion.allCases.map(\.frameCount).reduce(0, +) == 69)
        for scroll in [OfficeMotion.scrollMusic, .scrollHeart] {
            #expect(scroll.frameCount == 10 && scroll.cycleMilliseconds == 1440, "\(scroll)")
            #expect(scroll.durationsMilliseconds == [320, 120, 100, 80, 90, 170, 120, 130, 130, 180])
            #expect(scroll.statusText == "쉬는 중")
        }
        #expect(OfficeMotion.scrollMusic.rawValue == "scroll-music" && OfficeMotion.scrollHeart.rawValue == "scroll-heart")
        #expect(OfficeMotion.scrollMusic.resourceName(frame: 0) == "scroll-music-01")
        #expect(OfficeMotion.scrollHeart.resourceName(frame: 9) == "scroll-heart-10")
        #expect(OfficeMotion.scrollHeart.resourceName(frame: 10) == "scroll-heart-01")
        #expect(OfficeIdle.scrollTotalMilliseconds == 4920)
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

        // 범위 밖 움직임은 따라보지 않고 쉬기 무작위 행동(휴대폰 그림 첫 컷)을 그대로 보인다.
        var far = OfficePlayback(random: { 0.5 })
        _ = far.update(now: 0, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false)
        let ignored = far.update(now: 1, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        #expect(ignored == idlePhone(0))
    }

    // 규칙: 따라보던 중 포인터가 범위 밖으로 나가면 2.5초를 기다리지 않고 같은 갱신에서 바로 쉬기 무작위 행동으로 돌아간다.
    @Test func gazeStopsWhenPointerLeaves() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(13.2초).
        var playback = OfficePlayback(random: { 0.5 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        #expect(playback.update(now: 1, signals: signals(), pointer: CGPoint(x: anchor.x + 80, y: anchor.y), box: box, reduceMotion: false).gazing)
        let left = playback.update(now: 1.5, signals: signals(), pointer: CGPoint(x: box.maxX + 30, y: anchor.y), box: box, reduceMotion: false)
        #expect(!left.gazing)
        #expect(left == idlePhone(0))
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

    // 규칙: 쉬기에서 포인터가 움직이면 2.5초 동안 방향 컷을 쓰고, 그 뒤 쉬기 무작위 행동으로 돌아간다. 다른 동작에서는 따라보지 않는다.
    @Test func gazeHoldsForTwoAndHalfSeconds() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(13.2초). 3.5초는 휴대폰 컷 3(3.0~3.84초)이다.
        var playback = OfficePlayback(random: { 0.5 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        #expect(playback.update(now: 1, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 4, gazing: true))
        #expect(playback.update(now: 3.49, signals: signals(), pointer: right, box: box, reduceMotion: false).gazing)
        let after = playback.update(now: 3.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
        #expect(after == idlePhone(3))
        // 작업 중에는 포인터가 움직여도 작업 컷을 쓴다.
        _ = playback.update(now: 4, signals: signals(working: true), pointer: right, box: box, reduceMotion: false)
        let busy = playback.update(now: 4.1, signals: signals(working: true), pointer: CGPoint(x: anchor.x - 80, y: anchor.y), box: box, reduceMotion: false)
        #expect(busy.motion == .work && !busy.gazing)
        // 칸 위치를 모르면 움직임은 세지만 방향 컷은 못 정한다.
        var unknown = OfficePlayback()
        _ = unknown.update(now: 0, signals: signals(), pointer: .zero, box: nil, reduceMotion: false)
        #expect(!unknown.update(now: 1, signals: signals(), pointer: CGPoint(x: 50, y: 50), box: nil, reduceMotion: false).gazing)
    }

    // 규칙(I6·J6): 동작 줄이기면 쉬기는 휴대폰 그림 첫 컷 하나(motion .look, picture .phone, index 0),
    // 나머지 동작은 첫 컷 하나만(방향 컷도 쓰지 않는다). 동작 결정·졸기는 그대로다.
    @Test func reduceMotionUsesFirstFrame() {
        var playback = OfficePlayback(random: { 0 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(working: true), pointer: anchor, box: box, reduceMotion: true)
        #expect(playback.update(now: 0.5, signals: signals(working: true), pointer: anchor, box: box, reduceMotion: true)
                == OfficeFrame(motion: .work, index: 0))
        let resting = playback.update(now: 1, signals: signals(), pointer: CGPoint(x: anchor.x + 80, y: anchor.y), box: box, reduceMotion: true)
        #expect(resting == OfficeFrame(motion: .look, index: 0, picture: .phone))
        #expect(resting.motion.statusText == "쉬는 중")
        #expect(resting.resourceName == "phone-01")
        // 쉬기 무작위 행동이 휴대폰 컷을 넘기거나 스크롤로 넘어갈 시각(무작위 수 0: 7.6초부터 고개 숙인 컷·음표 스크롤)에도 첫 컷 그대로다.
        for now in stride(from: 1.0, through: 9.9, by: 0.1) {
            #expect(playback.update(now: now, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                    == OfficeFrame(motion: .look, index: 0, picture: .phone))
        }
        #expect(playback.update(now: 10, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .phone, index: 0))
        _ = playback.update(now: 11, signals: signals(), pointer: nil, box: box, reduceMotion: true)
        #expect(playback.update(now: 30, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .look, index: 0, picture: .phone))
        #expect(playback.update(now: 195, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .sleep, index: 0))
    }

    // MARK: 쉬기 무작위 행동(OfficeIdle)

    /// 정해진 수열을 차례로 돌려주는 무작위 수(끝나면 처음부터).
    private final class ScriptedRandom {
        private let values: [Double]
        private var position = 0
        init(_ values: [Double]) { self.values = values }
        func next() -> Double {
            defer { position += 1 }
            return values[position % values.count]
        }
    }

    /// 씨앗이 같으면 같은 수열을 내는 무작위 수(선형 합동). 긴 구간 훑기에 쓴다.
    private final class SeededRandom {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    private func idleFrame(_ playback: inout OfficePlayback, _ now: TimeInterval) -> OfficeFrame {
        playback.update(now: now, signals: signals(), pointer: nil, box: box, reduceMotion: false)
    }

    // 규칙(I1·J1): 쉬기 시작 직후는 motion .look, picture .phone, index 0이고, 휴대폰 구간 동안 index가
    // `OfficeMotion.phone.frame(at:)`을 따른다(글자 '쉬는 중').
    @Test func idleStartsWithPhone() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(0~13.2초).
        var playback = OfficePlayback(random: { 0.5 })
        let first = idleFrame(&playback, 0)
        #expect(first == idlePhone(0))
        #expect(first.motion == .look && first.picture == .phone && !first.gazing)
        #expect(first.motion.statusText == "쉬는 중")
        #expect(idleFrame(&playback, 1.679) == idlePhone(0))
        #expect(idleFrame(&playback, 1.7) == idlePhone(1))
        #expect(idleFrame(&playback, 2.4) == idlePhone(2))
        #expect(idleFrame(&playback, 3.1) == idlePhone(3))
        #expect(idleFrame(&playback, 3.9) == idlePhone(4))
        #expect(idleFrame(&playback, 4.7) == idlePhone(5))
        #expect(idleFrame(&playback, 6.7) == idlePhone(0))   // 둘째 바퀴
        // 휴대폰 구간(0~13.2초) 전체에서 컷은 phone 타임라인 그대로이고 여섯 컷이 모두 나온다.
        var other = OfficePlayback(random: { 0.5 })
        var seen = Set<Int>()
        for step in 0..<1310 {
            let now = Double(step) * 0.01
            let frame = idleFrame(&other, now)
            #expect(frame == idlePhone(OfficeMotion.phone.frame(at: now)), "\(now)초")
            seen.insert(frame.index)
        }
        #expect(seen == Set(0..<6))
    }

    // 규칙(J2): 휴대폰 구간 길이는 phone 한 바퀴(6.6초)의 1배 또는 2배다. 무작위 수 0.5 미만이면 1바퀴.
    @Test func idlePhoneLastsOneOrTwoCycles() {
        #expect(OfficeIdle.phoneCycle == 6.6)
        // 0 → 1바퀴: 6.6초에 노트북(둘째 수 0.6).
        var one = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
        #expect(idleFrame(&one, 0) == idlePhone(0))
        #expect(idleFrame(&one, 6.59) == idlePhone(5))
        #expect(idleFrame(&one, 6.61) == OfficeFrame(motion: .look, index: 7))
        // 0.49 → 1바퀴.
        var almost = OfficePlayback(random: ScriptedRandom([0.49, 0.6]).next)
        _ = idleFrame(&almost, 0)
        #expect(idleFrame(&almost, 6.61) == OfficeFrame(motion: .look, index: 7))
        // 0.5 정확히 → 2바퀴: 6.6초는 둘째 바퀴 첫 컷, 13.2초에 노트북.
        var two = OfficePlayback(random: ScriptedRandom([0.5, 0.6]).next)
        _ = idleFrame(&two, 0)
        #expect(idleFrame(&two, 6.61) == idlePhone(0))
        #expect(idleFrame(&two, 13.19) == idlePhone(5))
        #expect(idleFrame(&two, 13.21) == OfficeFrame(motion: .look, index: 7))
        // 범위 밖·NaN 무작위 수도 멈추지 않는다(NaN·음수 → 1바퀴 뒤 스크롤, 1 이상 → 2바퀴 뒤 졸기).
        for (value, end) in [(Double.nan, 6.6), (-3, 6.6), (5, 13.2)] {
            var odd = OfficePlayback(random: { value })
            _ = idleFrame(&odd, 0)
            #expect(idleFrame(&odd, end - 0.01).picture == .phone, "\(value)")
            #expect(idleFrame(&odd, end + 0.01).picture != .phone, "\(value)")
        }
    }

    // 규칙(I2·K4): 휴대폰 구간이 끝나고 무작위 수가 0.5 이상 0.8 미만이면 노트북 컷 7이 정확히 1초 나오고
    // 다시 휴대폰 구간(첫 컷)으로 돌아간다.
    @Test func idleLaptopLastsOneSecond() {
        // 수열 0, 0.6: 휴대폰 1바퀴 0~6.6초, 노트북 6.6~7.6초, 휴대폰 7.6~14.2초.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
        _ = idleFrame(&playback, 0)
        #expect(idleFrame(&playback, 6.599) == idlePhone(5))
        #expect(idleFrame(&playback, 6.6) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&playback, 7.1) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&playback, 7.599) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&playback, 7.6) == idlePhone(0))
        #expect(idleFrame(&playback, 9.3) == idlePhone(1))
        // 0.5 정확히와 0.79도 노트북이다(수열: 1바퀴, 둘째 수가 고르기).
        for choice in [0.5, 0.79] {
            var almost = OfficePlayback(random: ScriptedRandom([0, choice]).next)
            _ = idleFrame(&almost, 0)
            #expect(idleFrame(&almost, 6.7) == OfficeFrame(motion: .look, index: 7), "\(choice)")
            #expect(idleFrame(&almost, 7.7) == idlePhone(0), "\(choice)")
        }
        // 따로 띄엄띄엄 갱신해도(한 번에 건너뛰어도) 같은 결과다.
        var sparse = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
        _ = idleFrame(&sparse, 0)
        #expect(idleFrame(&sparse, 7.1) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&sparse, 7.7) == idlePhone(0))
    }

    // 규칙(I3·K4): 무작위 수가 0.8 이상이면 sleep 한 바퀴(motion .sleep, '조는 중')를 보이고 다시 휴대폰으로 돌아간다.
    // 재생 상태 motion은 look 그대로다.
    @Test func idleDozeShowsOneSleepCycle() {
        // 무작위 수 0.9: 휴대폰 2바퀴 13.2초, 구간 끝은 졸기(0.9 ≥ 0.8). 졸기 한 바퀴 5.82초(13.2~19.02초).
        #expect(OfficeMotion.sleep.cycleMilliseconds == 5820)
        var playback = OfficePlayback(random: { 0.9 })
        _ = idleFrame(&playback, 0)
        #expect(idleFrame(&playback, 13.15) == idlePhone(5))
        let dozing = idleFrame(&playback, 13.25)
        #expect(dozing == OfficeFrame(motion: .sleep, index: 0))
        #expect(dozing.picture == .sleep)
        #expect(dozing.motion.statusText == "조는 중")
        #expect(playback.motion == .look)
        #expect(idleFrame(&playback, 13.2 + 0.95) == OfficeFrame(motion: .sleep, index: 1))
        #expect(idleFrame(&playback, 18.95) == OfficeFrame(motion: .sleep, index: 14))
        #expect(playback.motion == .look)
        #expect(idleFrame(&playback, 19.1) == idlePhone(0))
        // 0.8 정확히도 졸기다.
        var edge = OfficePlayback(random: ScriptedRandom([0, 0.8]).next)
        _ = idleFrame(&edge, 0)
        #expect(idleFrame(&edge, 6.7).motion == .sleep)
        // 180초 동안 조용하면 계속 조는 기존 규칙은 그대로다.
        _ = idleFrame(&playback, 179.9)
        #expect(playback.motion == .look)
        _ = idleFrame(&playback, 180)
        #expect(playback.motion == .sleep)
    }

    // 규칙(J3): 휴대폰 구간 뒤에 노트북 1초(look 7) 또는 sleep 한 바퀴가 나오고, 다시 휴대폰 구간으로 돌아간다.
    @Test func idleCyclesPhoneThenLaptopOrDoze() {
        // 수열: 1바퀴(0) → 졸기(0.9) → 2바퀴(0.5) → 노트북(0.6) → 1바퀴(0) → 졸기(0.9) …
        // 휴대폰 0~6.6, 졸기 6.6~12.42, 휴대폰 12.42~25.62, 노트북 25.62~26.62, 휴대폰 26.62~33.22, 졸기 33.22~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.9, 0.5, 0.6]).next)
        #expect(idleFrame(&playback, 0) == idlePhone(0))
        #expect(idleFrame(&playback, 6.5) == idlePhone(5))
        #expect(idleFrame(&playback, 6.7) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&playback, 12.3).motion == .sleep)
        #expect(idleFrame(&playback, 12.5) == idlePhone(0))
        #expect(idleFrame(&playback, 19.1) == idlePhone(0))   // 둘째 바퀴(12.42 + 6.6 = 19.02)
        #expect(idleFrame(&playback, 25.5) == idlePhone(5))
        #expect(idleFrame(&playback, 25.7) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&playback, 26.5) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&playback, 26.7) == idlePhone(0))
        #expect(idleFrame(&playback, 33.1) == idlePhone(5))
        #expect(idleFrame(&playback, 33.3).motion == .sleep)
        #expect(playback.motion == .look)
    }

    // 규칙(I4·J4·K6): 쉬기 중 따라보기 없이는 look 그림은 노트북 컷 7과 고개 숙인 컷 8만 나오고(고개 돌리기 컷 없음),
    // picture .phone·스크롤인 컷의 motion은 늘 .look이다. 휴대폰·음표·하트 스크롤·노트북·졸기가 모두 나온다.
    @Test func idleNeverTurnsHeadWithoutGaze() {
        for seed: UInt64 in [1, 42, 2026] {
            var playback = OfficePlayback(random: SeededRandom(seed: seed).next)
            var sawPhone = false
            var sawLaptop = false
            var sawBowed = false
            var sawMusic = false
            var sawHeart = false
            var sawDoze = false
            // 칸에서 먼 포인터를 계속 움직여 180초 자동 졸기 없이 쉬기를 유지한다(따라보지는 않는다).
            for step in 0..<12_000 {
                let now = Double(step) * 0.05
                let pointer = CGPoint(x: step.isMultiple(of: 2) ? 500 : 520, y: 500)
                let frame = playback.update(now: now, signals: signals(), pointer: pointer, box: box, reduceMotion: false)
                #expect(playback.motion == .look)
                #expect(!frame.gazing)
                switch frame.picture {
                case .look:
                    #expect(frame.motion == .look && [OfficeIdle.laptopFrame, OfficeIdle.scrollLookFrame].contains(frame.index),
                            "seed \(seed), \(now)초: look 컷 \(frame.index)")
                    if frame.index == OfficeIdle.laptopFrame { sawLaptop = true } else { sawBowed = true }
                case .phone:
                    #expect(frame.motion == .look, "seed \(seed), \(now)초: 휴대폰 컷의 motion \(frame.motion)")
                    #expect((0..<6).contains(frame.index))
                    sawPhone = true
                case .scrollMusic, .scrollHeart:
                    #expect(frame.motion == .look, "seed \(seed), \(now)초: 스크롤 컷의 motion \(frame.motion)")
                    #expect((0..<10).contains(frame.index))
                    if frame.picture == .scrollMusic { sawMusic = true } else { sawHeart = true }
                case .sleep:
                    #expect(frame.motion == .sleep)
                    sawDoze = true
                case .work, .glasses:
                    Issue.record("seed \(seed), \(now)초: 쉬기에 \(frame.picture) 그림")
                }
            }
            #expect(sawPhone && sawLaptop && sawBowed && sawMusic && sawHeart && sawDoze, "seed \(seed)")
        }
    }

    // 규칙(I5): 따라보기는 무작위 행동보다 우선하고, 끝나면 휴대폰·스크롤·노트북·졸기 중 하나로 돌아간다(따라보는 동안에도 시간은 흐른다).
    @Test func gazeOverridesIdleThenResumes() {
        // 수열 0, 0.6: 휴대폰 0~6.6초, 노트북 6.6~7.6초, 휴대폰 7.6~14.2초.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        let start = CGPoint(x: anchor.x, y: anchor.y + 40)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        _ = playback.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(playback.update(now: 5.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 4, gazing: true))
        // 노트북 시각(6.6~7.6초)이라도 따라보기가 우선한다.
        #expect(playback.update(now: 7, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 4, gazing: true))
        // 따라보기가 끝나면(8초) 그 시각의 무작위 행동(7.6초에 시작한 휴대폰 구간의 첫 컷)이다.
        #expect(playback.update(now: 8, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == idlePhone(0))
        // 졸기 중에 따라보면 방향 컷, 끝나면 남은 졸기 컷.
        var dozing = OfficePlayback(random: { 0.9 })
        _ = dozing.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(dozing.update(now: 14, signals: signals(), pointer: start, box: box, reduceMotion: false).motion == .sleep)
        #expect(dozing.update(now: 14.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 4, gazing: true))
        let resumed = dozing.update(now: 17, signals: signals(), pointer: right, box: box, reduceMotion: false)
        #expect(resumed == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: 17 - 13.2)))
        // 스크롤 중에 따라보면 방향 컷, 끝나면 그 시각의 스크롤 컷(수열 0: 휴대폰 0~6.6, 고개 숙인 컷 6.6~6.9, 음표 6.9~11.22).
        var scrolling = OfficePlayback(random: { 0 })
        _ = scrolling.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(scrolling.update(now: 7, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 4, gazing: true))
        #expect(scrolling.update(now: 9.6, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: 9.6 - 6.9), picture: .scrollMusic))
    }

    // 규칙(I7): 작업·답 대기·허락 대기에서 쉬기로 돌아오면 휴대폰 구간부터 다시 시작한다.
    @Test func returningToIdleRestartsPhone() {
        for busy in [signals(working: true), signals(awaiting: true), signals(asked: true)] {
            // 수열 0, 0.6: 휴대폰 1바퀴 6.6초 → 노트북 1초.
            var playback = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
            _ = idleFrame(&playback, 0)
            #expect(idleFrame(&playback, 7) == OfficeFrame(motion: .look, index: 7))
            #expect(playback.update(now: 7.1, signals: busy, pointer: nil, box: box, reduceMotion: false).motion != .look)
            // 10초에 쉬기로 돌아오면 휴대폰 첫 컷부터 phone 타임라인을 따르고, 6.6초 뒤 노트북.
            #expect(idleFrame(&playback, 10) == idlePhone(0))
            #expect(idleFrame(&playback, 11.6) == idlePhone(0))
            #expect(idleFrame(&playback, 11.7) == idlePhone(1))
            #expect(idleFrame(&playback, 16.5) == idlePhone(5))
            #expect(idleFrame(&playback, 16.7) == OfficeFrame(motion: .look, index: 7))
        }
        // 무작위 졸기 중에 일이 생겼다가 돌아와도 휴대폰부터다.
        var dozing = OfficePlayback(random: { 0.9 })
        _ = idleFrame(&dozing, 0)
        #expect(idleFrame(&dozing, 14).motion == .sleep)
        #expect(dozing.update(now: 14.5, signals: signals(working: true), pointer: nil, box: box, reduceMotion: false).motion == .work)
        #expect(idleFrame(&dozing, 15) == idlePhone(0))
    }

    // 규칙: 갱신이 60초 넘게 끊겼다가 오면 밀린 행동을 따라 돌리지 않고 휴대폰 구간부터 새로 시작한다.
    @Test func idleRestartsPhoneAfterLongGap() {
        // 수열 0, 0.6: 휴대폰 0~6.6, 노트북 6.6~7.6. 끝난 지 60초 넘은 70초에 오면 70초부터 휴대폰.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
        _ = idleFrame(&playback, 0)
        #expect(idleFrame(&playback, 7) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&playback, 70) == idlePhone(0))
        #expect(idleFrame(&playback, 71.7) == idlePhone(1))
        // 스크롤 중에 끊겨도 같다(수열 0: 스크롤 6.6~11.52. 끝난 지 60초 넘은 80초에 오면 80초부터 휴대폰).
        var scrolling = OfficePlayback(random: { 0 })
        _ = idleFrame(&scrolling, 0)
        #expect(idleFrame(&scrolling, 8).picture == .scrollMusic)
        #expect(idleFrame(&scrolling, 80) == idlePhone(0))
        #expect(idleFrame(&scrolling, 81.7) == idlePhone(1))
    }

    // 규칙(K3·K5): 휴대폰 뒤 무작위 수가 0.5 미만이면 고개 숙인 컷(look 8) 0.3초 → 스크롤 3바퀴(4.32초) → look 8 0.3초
    // → 휴대폰이다. 음표·하트는 다음 무작위 수로 고른다(0.5 미만 음표). 모든 컷의 motion은 .look('쉬는 중', 강조 없음)이다.
    @Test func idleScrollBetweenBowedFrames() {
        // 수열: 1바퀴(0) → 스크롤(0.2) → 음표(0.3) → 1바퀴(0) → 스크롤(0.4) → 하트(0.6) → (처음부터) 1바퀴(0) …
        // 휴대폰 0~6.6, 숙임 6.6~6.9, 음표 6.9~11.22, 숙임 11.22~11.52, 휴대폰 11.52~18.12,
        // 숙임 18.12~18.42, 하트 18.42~22.74, 숙임 22.74~23.04, 휴대폰 23.04~.
        let bowed = OfficeFrame(motion: .look, index: OfficeIdle.scrollLookFrame)
        #expect(OfficeIdle.scrollLookFrame == 8 && bowed.resourceName == "look-09")
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.2, 0.3, 0, 0.4, 0.6]).next)
        #expect(idleFrame(&playback, 0) == idlePhone(0))
        #expect(idleFrame(&playback, 6.59) == idlePhone(5))
        #expect(idleFrame(&playback, 6.61) == bowed)
        #expect(idleFrame(&playback, 6.89) == bowed)
        // 음표 스크롤 3바퀴(6.9~11.22초) 동안 컷은 scroll-music 타임라인 그대로이고 열 컷이 모두 나온다.
        var seen = Set<Int>()
        var firstFrames = 0
        var previous = -1
        for step in 0..<432 {
            let now = 6.9 + Double(step) * 0.01
            let frame = idleFrame(&playback, now)
            let inScroll = Double(step) * 0.01
            #expect(frame == OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: inScroll), picture: .scrollMusic),
                    "\(now)초")
            #expect(!frame.gazing && frame.motion.statusText == "쉬는 중")
            #expect(playback.motion == .look)
            if frame.index == 0 && previous != 0 { firstFrames += 1 }
            previous = frame.index
            seen.insert(frame.index)
        }
        #expect(seen == Set(0..<10))
        #expect(firstFrames == 3)   // 3바퀴
        #expect(idleFrame(&playback, 11.215).picture == .scrollMusic)
        #expect(idleFrame(&playback, 11.23) == bowed)
        #expect(idleFrame(&playback, 11.51) == bowed)
        #expect(idleFrame(&playback, 11.53) == idlePhone(0))
        #expect(idleFrame(&playback, 18.11) == idlePhone(5))
        // 둘째 스크롤은 하트.
        #expect(idleFrame(&playback, 18.13) == bowed)
        let heart = idleFrame(&playback, 18.5)
        #expect(heart == OfficeFrame(motion: .look, index: 0, picture: .scrollHeart))
        #expect(heart.resourceName == "scroll-heart-01" && heart.motion.statusText == "쉬는 중")
        #expect(idleFrame(&playback, 22.7) == OfficeFrame(motion: .look, index: 9, picture: .scrollHeart))
        #expect(idleFrame(&playback, 22.8) == bowed)
        #expect(idleFrame(&playback, 23.1) == idlePhone(0))
        #expect(playback.motion == .look)
    }

    // 규칙(K3·K4): 구간 끝 고르기 경계. 0.5 미만 스크롤, 0.5 이상 0.8 미만 노트북, 0.8 이상 졸기.
    // 스크롤일 때만 다음 수를 꺼내 0.5 미만이면 음표, 아니면 하트다.
    @Test func idleChoiceBoundaries() {
        func picture(_ values: [Double]) -> OfficeMotion {
            var playback = OfficePlayback(random: ScriptedRandom(values).next)
            _ = idleFrame(&playback, 0)
            return idleFrame(&playback, 7).picture   // 휴대폰 1바퀴(6.6초) 뒤 0.4초
        }
        #expect(picture([0, 0, 0]) == .scrollMusic)
        #expect(picture([0, 0.49, 0.49]) == .scrollMusic)
        #expect(picture([0, 0.49, 0.5]) == .scrollHeart)
        #expect(picture([0, 0.2, 0.99]) == .scrollHeart)
        #expect(picture([0, 0.5]) == .look)    // 노트북
        #expect(picture([0, 0.79]) == .look)
        #expect(picture([0, 0.8]) == .sleep)
        #expect(picture([0, 0.99]) == .sleep)
        // 스크롤이 아니면 음표·하트 수를 꺼내지 않는다: 노트북(0.6) 뒤 다음 수(0.5)는 휴대폰 2바퀴다.
        var laptop = OfficePlayback(random: ScriptedRandom([0, 0.6, 0.5, 0.9]).next)
        _ = idleFrame(&laptop, 0)
        #expect(idleFrame(&laptop, 7) == OfficeFrame(motion: .look, index: 7))
        #expect(idleFrame(&laptop, 7.7) == idlePhone(0))
        #expect(idleFrame(&laptop, 14.3) == idlePhone(0))   // 둘째 바퀴(7.6 + 6.6 = 14.2)
        #expect(idleFrame(&laptop, 20.9).motion == .sleep)   // 20.8부터 졸기(0.9)
    }

    // 규칙(J5): 진짜 허락 대기는 motion·picture 모두 .phone이다(글자 '허락 대기'). 쉬기 휴대폰 컷과는 motion으로 구분된다.
    @Test func askedUsesPhoneMotionAndPicture() {
        var playback = OfficePlayback(random: { 0.5 })
        let resting = idleFrame(&playback, 0)
        for now in stride(from: 1.0, through: 15.0, by: 0.25) {
            let frame = playback.update(now: now, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
            #expect(frame.motion == .phone && frame.picture == .phone && !frame.gazing)
            #expect(frame.index == OfficeMotion.phone.frame(at: now - 1))
        }
        let asked = playback.update(now: 16, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
        #expect(asked.motion.statusText == "허락 대기")
        #expect(resting.motion.statusText == "쉬는 중")
        // 같은 그림·같은 컷이라도 논리 동작이 다르면 다른 컷이다.
        #expect(OfficeFrame(motion: .phone, index: 0) != idlePhone(0))
        #expect(OfficeFrame(motion: .phone, index: 0).resourceName == idlePhone(0).resourceName)
    }

    // 규칙(J7): `resourceName`은 picture 기준이다(쉬기 휴대폰 컷 → `phone-0N`). picture를 주지 않으면 motion과 같다.
    @Test func resourceNameUsesPicture() {
        #expect(idlePhone(0).resourceName == "phone-01")
        #expect(idlePhone(5).resourceName == "phone-06")
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.6]).next)
        #expect(idleFrame(&playback, 0).resourceName == "phone-01")
        #expect(idleFrame(&playback, 1.7).resourceName == "phone-02")
        #expect(idleFrame(&playback, 7).resourceName == "look-08")   // 노트북
        // 스크롤(수열 0): 고개 숙인 컷 → 음표 스크롤 그림.
        var scrolling = OfficePlayback(random: { 0 })
        #expect(idleFrame(&scrolling, 0).resourceName == "phone-01")
        #expect(idleFrame(&scrolling, 6.7).resourceName == "look-09")
        #expect(idleFrame(&scrolling, 7).resourceName == "scroll-music-01")
        #expect(idleFrame(&scrolling, 7.3).resourceName == "scroll-music-02")
        // picture 기본값.
        let work = OfficeFrame(motion: .work, index: 1)
        #expect(work.picture == .work && work.resourceName == "work-02")
        #expect(work == OfficeFrame(motion: .work, index: 1, picture: .work))
        #expect(OfficeFrame(motion: .look, index: 3, gazing: true).resourceName == "look-04")
    }

    /// 쉬기의 휴대폰 컷(논리 동작 look, 그림 phone).
    private func idlePhone(_ index: Int) -> OfficeFrame {
        OfficeFrame(motion: .look, index: index, picture: .phone)
    }
}
