// 관제실 칸(첫 화면 GATES 맨 위)의 펫 동작 결정·컷 타임라인·시선 계산. AppKit 없는 순수 값이라 화면 없이 시험한다.
// 작업 head-control-room. 결정 원본: docs/changes/head-control-room/brainstorm.md(5·6번), 시안 hejo-chat-office-v6-1.html.
import CoreGraphics
import Foundation

/// 관제실 그림의 동작 여덟 가지(그림 200장). 그림 이름은 `<rawValue>-NN`(NN은 01부터).
enum OfficeMotion: String, CaseIterable, Sendable {
    /// 쉬기. 그림은 32방향 고개 컷이지만 타임라인을 그대로 돌리지 않는다. 평소에는 `OfficeIdle`이 고른 컷
    /// (기본은 `phone` 그림 20컷 반복, 그 사이에 음표·하트 스크롤·졸기·휴대폰 놓치기)을 보이고, 포인터가 칸 근처(사방 24pt)에서
    /// 움직일 때만 방향 컷으로 포인터를 본다. 휴대폰·스크롤 그림을 써도 논리 동작은 `look`이라 글자는 '쉬는 중'이다.
    case look
    /// 작업 중(직원이 BOARDING).
    case work
    /// 답 기다리기(안경 쓰고 화면 보기).
    case glasses
    /// 허락·질문 대기(전화 받기).
    case phone
    /// 졸기(쉬기 상태로 180초 조용하면).
    case sleep
    /// 두 손으로 든 휴대폰을 스크롤하고 머리 위로 음표가 뜬다(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    case scrollMusic = "scroll-music"
    /// 두 손으로 든 휴대폰을 스크롤하고 머리 위로 하트가 뜬다(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    case scrollHeart = "scroll-heart"
    /// 졸다가 휴대폰을 얼굴에 떨어뜨리고 다시 기대어 휴대폰을 보는 72컷(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    /// 첫 컷은 sleep 22번, 마지막 컷은 phone 01번과 같은 자세다.
    case phoneDrop = "phone-drop"

    /// 컷별 표시 시간(밀리초). 원본 `timing-ms.json`.
    var durationsMilliseconds: [Int] {
        switch self {
        case .scrollMusic, .scrollHeart: [320, 120, 100, 80, 90, 170, 120, 130, 130, 180]
        case .work: [100, 70, 60, 60, 70, 90, 70, 60, 60, 60, 90, 60, 70, 60, 60, 110]
        case .glasses: [120, 80, 70, 60, 80, 100, 80, 70, 70, 60, 100, 60, 80, 70, 70, 130]
        case .phone:
            [620, 320, 220, 130, 90, 80, 140, 100, 80, 100, 110, 490, 180, 110, 90, 160, 120, 110, 180, 530]
        case .sleep:
            [740, 290, 270, 410, 220, 150, 360, 210, 200, 410, 220, 150,
             360, 210, 200, 410, 220, 150, 360, 210, 200, 290, 210, 130]
        case .look:
            [440, 90, 80, 80, 90, 80, 70, 80, 370, 90, 80, 80, 90, 80, 70, 80,
             540, 90, 80, 80, 90, 80, 70, 80, 360, 90, 80, 80, 90, 80, 70, 80]
        case .phoneDrop:
            [210, 130, 130, 130, 90, 90, 90, 90, 90, 90, 90, 90, 150, 40, 40, 40, 40, 40, 100, 60, 60, 40, 40, 40,
             40, 40, 120, 120, 120, 120, 100, 100, 100, 100, 100, 100, 100, 100, 100, 100, 90, 90, 90, 90, 280, 90,
             90, 90, 90, 90, 90, 90, 90, 90, 90, 90, 100, 100, 100, 150, 150, 150, 150, 150, 150, 150, 150, 150,
             150, 150, 150, 220]
        }
    }

    var frameCount: Int { durationsMilliseconds.count }

    /// 한 바퀴 길이(밀리초).
    var cycleMilliseconds: Int { durationsMilliseconds.reduce(0, +) }

    /// 칸 왼쪽 위 글자판 옆에 쓰는 상태 글.
    var statusText: String {
        switch self {
        case .look, .scrollMusic, .scrollHeart, .phoneDrop: "쉬는 중"
        case .work: "작업 중"
        case .glasses: "답 기다리는 중"
        case .phone: "허락 대기"
        case .sleep: "조는 중"
        }
    }

    /// 번들 그림 이름(확장자 없음). `index`는 0부터이며 컷 수로 나눈 나머지를 쓴다.
    func resourceName(frame index: Int) -> String {
        let count = frameCount
        let wrapped = ((index % count) + count) % count
        return rawValue + "-" + String(format: "%02d", wrapped + 1)
    }

    /// 동작이 시작된 뒤 흐른 시간 → 컷 번호(0부터). 마지막 컷 뒤에는 처음으로 돌아간다.
    func frame(at elapsed: TimeInterval) -> Int {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        // 가장 가까운 밀리초로 센다(0.12초가 119.999…ms로 읽혀 컷 경계가 어긋나지 않게).
        var remaining = Int((elapsed * 1000).rounded()) % cycleMilliseconds
        for (index, duration) in durationsMilliseconds.enumerated() {
            if remaining < duration { return index }
            remaining -= duration
        }
        return frameCount - 1
    }

    /// 신호로 정하는 기본 동작(졸기 전). 바탕화면 펫과 같은 신호·우선순위: 허락 대기 → 답 대기 → 작업 중 → 쉬기.
    /// 오류(`failed`)는 관제실 그림이 아직 없어 무시한다(그림을 받은 뒤 추가, brainstorm 6번).
    static func base(asked: Bool, awaitingReply: Bool, working: Bool) -> OfficeMotion {
        if asked { return .phone }
        if awaitingReply { return .glasses }
        if working { return .work }
        return .look
    }

    static func base(for signals: PetSignals) -> OfficeMotion {
        base(asked: signals.asked, awaitingReply: signals.awaitingReply, working: signals.working)
    }
}

/// 지금 그릴 한 컷.
/// - `motion`은 논리 동작(상태 글·강조 테두리·접근성), `picture`는 실제로 그릴 그림 동작이다. 보통 둘은 같고,
///   쉬기의 휴대폰 구간은 `motion: .look, picture: .phone`, 스크롤 구간은 `motion: .look, picture: .scrollMusic`·`.scrollHeart`,
///   휴대폰 놓치기의 떨어뜨리는 컷은 `motion: .look, picture: .phoneDrop`이다(글자 '쉬는 중', 강조 테두리 없음).
struct OfficeFrame: Equatable, Sendable {
    var motion: OfficeMotion
    /// 0부터인 컷 번호(`picture` 그림의 컷).
    var index: Int
    /// 포인터를 따라보는 방향 컷이면 참(look 그림의 방향 컷).
    var gazing: Bool
    /// 그릴 그림 동작.
    var picture: OfficeMotion

    /// - Parameter picture: 그릴 그림 동작. `nil`이면 `motion`과 같다.
    init(motion: OfficeMotion, index: Int, gazing: Bool = false, picture: OfficeMotion? = nil) {
        self.motion = motion
        self.index = index
        self.gazing = gazing
        self.picture = picture ?? motion
    }

    /// 번들 그림 이름. `picture` 기준이다.
    var resourceName: String { picture.resourceName(frame: index) }
}

/// 관제실 그림의 배치와 시선 기준점. 그림은 칸 폭에 맞춰 늘리고 아래쪽에 붙여 위쪽(하늘)만 잘린다.
enum OfficeLayout {
    /// 원본 그림 크기(1482×1062). 자원 그림(432×309)도 같은 비율로 줄인 것이다.
    static let sourceSize = CGSize(width: 1482, height: 1062)
    static var aspectRatio: CGFloat { sourceSize.width / sourceSize.height }
    /// 시선 기준점(그림 폭 30%, 그림 높이 62% — 위에서부터). 시안 HTML과 같다.
    static let gazeAnchorUnit = CGPoint(x: 0.30, y: 0.62)
    /// 기준점에서 이 거리 안의 포인터는 무시한다.
    static let gazeDeadZone: CGFloat = 6
    /// 방향 컷 수(0이 위쪽, 시계 방향으로 11.25도씩. 8이 오른쪽, 16이 아래, 24가 왼쪽).
    static let gazeDirections = 32
    /// 따라보기 범위의 여백. 칸보다 사방 이만큼 넓은 범위 안의 포인터만 따라본다.
    static let gazeMargin: CGFloat = 24

    /// 따라보기 범위(칸을 사방 `gazeMargin`만큼 넓힌 사각형). 칸이 216×138이면 264×186이다.
    static func gazeRegion(inBox box: CGRect) -> CGRect {
        box.insetBy(dx: -gazeMargin, dy: -gazeMargin)
    }

    /// 포인터가 따라보기 범위 안인지. 경계선 위도 범위 안으로 친다.
    static func isInGazeRegion(pointer: CGPoint, box: CGRect) -> Bool {
        let region = gazeRegion(inBox: box)
        return pointer.x >= region.minX && pointer.x <= region.maxX
            && pointer.y >= region.minY && pointer.y <= region.maxY
    }

    /// 칸 안에서 그림이 놓이는 사각형(y가 위로 커지는 좌표: 화면 좌표·AppKit). 아래쪽이 칸 아래쪽에 붙는다.
    static func imageRect(inBox box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: box.minY, width: box.width, height: box.width / aspectRatio)
    }

    /// 그림 높이(칸 폭에 맞췄을 때). 칸 높이보다 크면 그 차이만큼 위쪽이 잘린다.
    static func imageHeight(forWidth width: CGFloat) -> CGFloat { width / aspectRatio }

    /// 시선 기준점(y가 위로 커지는 좌표). 잘리기 전 원본 그림 기준이다.
    static func gazeAnchor(inBox box: CGRect) -> CGPoint {
        let image = imageRect(inBox: box)
        return CGPoint(x: image.minX + image.width * gazeAnchorUnit.x,
                       y: image.maxY - image.height * gazeAnchorUnit.y)
    }

    /// 방향 컷. `dx`는 오른쪽 +, `dy`는 화면 아래쪽 +(시안 HTML의 좌표). 기준점에서 6pt 안이면 `nil`.
    static func gazeFrame(dx: CGFloat, dy: CGFloat) -> Int? {
        guard dx.isFinite, dy.isFinite, hypot(dx, dy) >= gazeDeadZone else { return nil }
        var degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        degrees = (degrees + 360).truncatingRemainder(dividingBy: 360)
        let step = 360 / Double(gazeDirections)
        return Int((degrees / step).rounded(.toNearestOrAwayFromZero)) % gazeDirections
    }

    /// 화면 좌표(y 위로 +)의 포인터와 칸 사각형으로 방향 컷을 구한다.
    static func gazeFrame(pointer: CGPoint, box: CGRect) -> Int? {
        let anchor = gazeAnchor(inBox: box)
        return gazeFrame(dx: pointer.x - anchor.x, dy: anchor.y - pointer.y)
    }
}

/// 쉬기(`look`) 동안 보일 컷을 고르는 무작위 행동. 시각만 넣으면 되는 순수 값이라 무작위 수를 넣어 시험한다.
/// - 휴대폰 구간(쉬기의 기본): 기대어 휴대폰을 보는 `phone` 그림 20컷(한 바퀴 3.96초)을 1바퀴 또는 2바퀴 돌린다
///   (무작위 수 0.5 미만이면 1바퀴). 컷은 `motion: .look, picture: .phone`이라 글자는 '쉬는 중'이고
///   허락 대기 강조 테두리는 생기지 않는다.
/// - 휴대폰 구간이 끝나면 무작위로 하나를 고른다.
///   - 0.5 미만: 스크롤. 다음 무작위 수가 0.5 미만이면 음표(`scrollMusic`), 아니면 하트(`scrollHeart`)다.
///     스크롤 그림 3바퀴(4.32초)만 보인다(앞뒤 고개 숙인 컷 없음).
///     컷은 모두 `motion: .look`이라 글자는 '쉬는 중'이고 강조 테두리가 없다.
///   - 0.5 이상: 졸기. 다음 무작위 수로 둘 중 하나를 고른다.
///     - 0.5 미만: 보통 졸기(`sleep` 그림 한 바퀴 6.58초) 뒤 휴대폰 구간.
///     - 0.5 이상: 휴대폰 놓치기. `sleep` 01~21(5.95초) → `phoneDrop` 01~72(7.52초) → 휴대폰 구간.
///       이 휴대폰 구간은 phone 02번부터 시작한다(phone 01 시간 0.62초만큼 앞당겨 시작, 바퀴 수 고르기는 같다).
///       phone-drop의 첫 컷이 sleep 22, 마지막 컷이 phone 01과 같은 자세라 이어 붙인다.
///     졸기 컷은 `motion: .sleep`('조는 중'), phone-drop 컷은 `motion: .look, picture: .phoneDrop`('쉬는 중')이다.
///   전체 비율은 스크롤 50%, 보통 졸기 25%, 놓치기 25%다.
///   끝나면 다시 휴대폰 구간으로 돌아간다. 따라보기 없이는 look 그림이 나오지 않는다(phone·스크롤·sleep·phone-drop 그림만).
/// - 무작위 수(0..<1)는 필요할 때마다 `random`에서 하나씩 꺼낸다. 순서: 휴대폰 바퀴 수 → 구간 끝의 행동 고르기
///   → (스크롤일 때) 음표·하트 고르기 / (졸기일 때) 보통 졸기·놓치기 고르기 → 다음 휴대폰 바퀴 수 → …
struct OfficeIdle {
    enum Activity: Equatable, Sendable {
        case phone
        /// 스크롤 구간. 값은 스크롤 그림(`scrollMusic`·`scrollHeart`).
        case scroll(OfficeMotion)
        /// 보통 졸기(sleep 한 바퀴).
        case doze
        /// 휴대폰 놓치기(sleep 01~21 → phone-drop 01~72).
        case drop
    }

    /// 휴대폰 그림 한 바퀴 길이(초, 3.96초).
    static var phoneCycle: TimeInterval { TimeInterval(OfficeMotion.phone.cycleMilliseconds) / 1000 }
    /// 이 값 미만이면 휴대폰 1바퀴, 이상이면 2바퀴.
    static let singlePhoneChance = 0.5
    /// 휴대폰 구간 끝의 행동 고르기: 이 값 미만이면 스크롤, 이상이면 졸기.
    static let scrollChance = 0.5
    /// 스크롤일 때 이 값 미만이면 음표, 이상이면 하트.
    static let musicChance = 0.5
    /// 졸기일 때 이 값 미만이면 보통 졸기, 이상이면 휴대폰 놓치기.
    static let normalDozeChance = 0.5
    /// 휴대폰 놓치기에서 보이는 sleep 컷 수(01~21).
    static let dropSleepFrames = 21
    /// 휴대폰 놓치기의 sleep 부분 길이(밀리초, 5950).
    static var dropSleepMilliseconds: Int {
        OfficeMotion.sleep.durationsMilliseconds.prefix(dropSleepFrames).reduce(0, +)
    }
    /// 휴대폰 놓치기 전체 길이(밀리초, sleep 5950 + phone-drop 7520 = 13470).
    static var dropTotalMilliseconds: Int { dropSleepMilliseconds + OfficeMotion.phoneDrop.cycleMilliseconds }
    /// 놓치기 뒤 휴대폰 구간을 앞당기는 시간(초, phone 01 길이 0.62초).
    static var phoneSkipFirst: TimeInterval { TimeInterval(OfficeMotion.phone.durationsMilliseconds[0]) / 1000 }
    /// 스크롤 그림을 도는 바퀴 수(한 바퀴 1.44초).
    static let scrollCycles = 3
    /// 스크롤 구간 전체 길이(밀리초, 3바퀴 4.32초). 음표·하트는 컷 시간이 같다.
    static var scrollTotalMilliseconds: Int {
        OfficeMotion.scrollMusic.cycleMilliseconds * scrollCycles
    }
    /// 졸기 한 바퀴 길이(초).
    static var dozeDuration: TimeInterval { TimeInterval(OfficeMotion.sleep.cycleMilliseconds) / 1000 }
    /// 갱신이 이만큼 넘게 끊겼다가 오면 밀린 행동을 따라 돌리지 않고 휴대폰 구간부터 새로 시작한다.
    static let catchUpLimit: TimeInterval = 60

    private(set) var activity: Activity = .phone
    private var activityStart: TimeInterval
    private var activityEnd: TimeInterval

    /// `start` 시각부터 휴대폰 구간으로 시작한다.
    init(start: TimeInterval, random: () -> Double) {
        activityStart = start
        activityEnd = start
        beginPhone(at: start, random: random)
    }

    /// `now`까지 행동을 진행하고 그 시각에 그릴 컷을 돌려준다. 휴대폰 구간은 `phone` 그림 컷, 스크롤 구간은 스크롤 그림 컷
    /// (논리 동작 `look`), 졸기는 `sleep` 그림 컷, 놓치기는 `sleep` 컷 뒤 `phoneDrop` 그림 컷(논리 동작 `look`)이다.
    mutating func frame(at now: TimeInterval, random: () -> Double) -> OfficeFrame {
        advance(to: now, random: random)
        let elapsed = now - activityStart
        switch activity {
        case .phone:
            return OfficeFrame(motion: .look, index: OfficeMotion.phone.frame(at: elapsed), picture: .phone)
        case .scroll(let picture):
            return OfficeFrame(motion: .look, index: picture.frame(at: elapsed), picture: picture)
        case .doze: return OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: elapsed))
        case .drop:
            // 밀리초로 맞춰 나눈다(OfficeMotion.frame(at:)과 같은 반올림).
            let milliseconds = Int((elapsed * 1000).rounded())
            if milliseconds < Self.dropSleepMilliseconds {
                return OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: elapsed))
            }
            let inDrop = TimeInterval(milliseconds - Self.dropSleepMilliseconds) / 1000
            return OfficeFrame(motion: .look, index: OfficeMotion.phoneDrop.frame(at: inDrop), picture: .phoneDrop)
        }
    }

    private mutating func advance(to now: TimeInterval, random: () -> Double) {
        guard now.isFinite else { return }
        if now - activityEnd > Self.catchUpLimit {
            beginPhone(at: now, random: random)
            return
        }
        while true {
            guard now >= activityEnd else { return }
            let start = activityEnd
            switch activity {
            case .phone:
                let choice = Self.unit(random)
                if choice < Self.scrollChance {
                    let picture: OfficeMotion = Self.unit(random) < Self.musicChance ? .scrollMusic : .scrollHeart
                    begin(.scroll(picture), at: start, duration: TimeInterval(Self.scrollTotalMilliseconds) / 1000)
                } else if Self.unit(random) < Self.normalDozeChance {
                    begin(.doze, at: start, duration: Self.dozeDuration)
                } else {
                    begin(.drop, at: start, duration: TimeInterval(Self.dropTotalMilliseconds) / 1000)
                }
            case .scroll, .doze:
                beginPhone(at: start, random: random)
            case .drop:
                // phone-drop 마지막 컷이 phone 01과 같으므로 phone 02부터 잇는다.
                beginPhone(at: start, random: random, skipFirstFrame: true)
            }
        }
    }

    /// - Parameter skipFirstFrame: 참이면 phone 01 길이만큼 앞당겨 시작해 phone 02부터 보인다(구간 끝 시각도 그만큼 당겨진다).
    private mutating func beginPhone(at start: TimeInterval, random: () -> Double, skipFirstFrame: Bool = false) {
        let cycles: TimeInterval = Self.unit(random) < Self.singlePhoneChance ? 1 : 2
        let shift = skipFirstFrame ? Self.phoneSkipFirst : 0
        begin(.phone, at: start - shift, duration: Self.phoneCycle * cycles)
    }

    private mutating func begin(_ next: Activity, at start: TimeInterval, duration: TimeInterval) {
        activity = next
        activityStart = start
        activityEnd = start + duration
    }

    /// 무작위 수를 0..<1로 맞춘다(범위 밖·NaN이 와도 멈추지 않게).
    private static func unit(_ random: () -> Double) -> Double {
        let value = random()
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 0.999_999)
    }
}

/// 관제실 펫의 재생 상태. 화면이 그릴 때마다 지금 시각·신호·포인터를 넣으면 그릴 컷을 돌려준다.
/// - 기본 동작은 `OfficeMotion.base(for:)`, 동작이 바뀌면 타임라인을 처음부터 시작한다.
/// - 쉬기는 `look` 타임라인(32방향 고개 컷)을 돌리지 않고 `OfficeIdle`의 무작위 행동(휴대폰 그림 20컷 반복이 기본,
///   그 사이에 음표·하트 스크롤·졸기·휴대폰 놓치기)을 보인다. 쉬기로 들어올 때(처음 포함)마다 휴대폰 구간부터 새로 시작한다.
///   휴대폰·스크롤·놓치기 컷은 `picture: .phone`·`.scrollMusic`·`.scrollHeart`·`.phoneDrop`이지만 컷 `motion`은 `look`이고,
///   무작위 졸기(놓치기 앞부분 포함)는 `sleep` 컷이지만 재생 상태 `motion`은 `look` 그대로다.
/// - 진짜 허락 대기(`asked`)는 컷의 `motion`·`picture` 모두 `.phone`이다(글자 '허락 대기'와 강조 테두리로 쉬기와 구분).
/// - 쉬기 상태가 180초(`PetDoze.delay`) 조용하면(포인터 움직임·신호 변화 없음) 졸고, 포인터가 움직이거나 신호가 바뀌면 깬다.
/// - 쉬기에서 포인터가 최근 2.5초 안에 칸 근처 범위 안에서 움직였으면 무작위 행동 대신 포인터 쪽 방향 컷을 쓴다.
///   따라보기가 끝나면 무작위 행동을 이어 간다(따라보는 동안에도 시간은 흐른다).
/// - 포인터가 칸 근처 범위(`OfficeLayout.gazeRegion`)를 벗어나면 2.5초를 기다리지 않고 따라보기를 즉시 해제한다.
/// - 동작 줄이기면 쉬기는 휴대폰 그림 첫 컷 하나(`motion: .look, picture: .phone`, index 0), 나머지 동작은 첫 컷만 쓴다(방향 컷도 쓰지 않는다).
struct OfficePlayback {
    static let dozeDelay: TimeInterval = PetDoze.delay
    static let gazeHold: TimeInterval = 2.5

    private(set) var motion: OfficeMotion = .look
    private var motionStart: TimeInterval?
    private var quietSince: TimeInterval?
    private var signals: PetSignals?
    private var pointer: CGPoint?
    private var gaze: (frame: Int, at: TimeInterval)?
    private var idle: OfficeIdle?
    private let random: () -> Double

    /// - Parameter random: 쉬기 무작위 행동에 쓰는 0..<1 수. 시험은 정해진 수열을 넣는다.
    init(random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.random = random
    }

    /// - Parameters:
    ///   - now: 단조 증가 시각(초).
    ///   - pointer: 화면 좌표(y 위로 +)의 포인터. 모르면 `nil`.
    ///   - box: 이 칸의 화면 좌표 사각형. 모르면 `nil`(움직임은 세지만 방향 컷은 못 정한다).
    mutating func update(now: TimeInterval, signals newSignals: PetSignals, pointer newPointer: CGPoint?,
                         box: CGRect?, reduceMotion: Bool) -> OfficeFrame {
        // 신호 변화·포인터 움직임은 '조용함'을 깬다. 처음 받은 값은 변화로 세지 않는다.
        let signalsChanged = signals != nil && signals != newSignals
        signals = newSignals
        var pointerMoved = false
        if let newPointer {
            pointerMoved = pointer != nil && pointer != newPointer
            pointer = newPointer
            // 칸 근처 범위 밖이면 시선을 바로 해제한다(깨우기 판정은 화면 전체 기준이라 멀리서 움직이면 깨기만 한다).
            // 범위 안이라도 기준점 6pt 안의 움직임은 깨우기만 하고 시선은 그대로 둔다(시안과 같다).
            if let box, !OfficeLayout.isInGazeRegion(pointer: newPointer, box: box) {
                gaze = nil
            } else if pointerMoved, let box, let frame = OfficeLayout.gazeFrame(pointer: newPointer, box: box) {
                gaze = (frame, now)
            }
        }

        let base = OfficeMotion.base(for: newSignals)
        if base != .look || signalsChanged || pointerMoved || quietSince == nil { quietSince = now }
        var next = base
        if base == .look, let quietSince, now - quietSince >= Self.dozeDelay { next = .sleep }
        if next != motion || motionStart == nil {
            motion = next
            motionStart = next == .sleep ? (quietSince ?? now) + Self.dozeDelay : now
            // 쉬기로 들어올 때마다 휴대폰 구간부터 새로 시작한다.
            idle = next == .look ? OfficeIdle(start: now, random: random) : nil
        }
        if next != .look { gaze = nil }

        if reduceMotion {
            // 쉬기는 휴대폰 그림 첫 컷(논리 동작은 look), 나머지는 그 동작의 첫 컷.
            return OfficeFrame(motion: motion, index: 0, picture: motion == .look ? .phone : motion)
        }
        if motion == .look, let gaze, now - gaze.at < Self.gazeHold {
            return OfficeFrame(motion: .look, index: gaze.frame, gazing: true)
        }
        if motion == .look {
            var routine = idle ?? OfficeIdle(start: now, random: random)
            let frame = routine.frame(at: now, random: random)
            idle = routine
            return frame
        }
        return OfficeFrame(motion: motion, index: motion.frame(at: now - (motionStart ?? now)))
    }
}
