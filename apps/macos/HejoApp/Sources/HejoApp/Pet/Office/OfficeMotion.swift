// 관제실 칸(첫 화면 GATES 맨 위)의 펫 동작 결정·컷 타임라인·시선 계산. AppKit 없는 순수 값이라 화면 없이 시험한다.
// 작업 head-control-room. 결정 원본: docs/changes/head-control-room/brainstorm.md(5·6번), 시안 hejo-chat-office-v6-1.html.
import CoreGraphics
import Foundation

/// 관제실 그림의 동작 아홉 가지(바탕 그림 413장). 그림 이름은 `<rawValue>-NN`(NN은 01부터, 컷이 100개 이상이면
/// `NNN` 세 자리). 날파리 사냥(`phoneHunt`)은 창 영역 위 펫 행동만 담은 앞 층 그림 213장(`<rawValue>-fx-NNN`)이 더 있다.
enum OfficeMotion: String, CaseIterable, Sendable {
    /// 쉬기. 그림은 32방향 고개 컷이지만 타임라인을 그대로 돌리지 않는다. 평소에는 `OfficeIdle`이 고른 컷
    /// (기본은 `phone` 그림 20컷 반복, 그 사이에 음표·하트 스크롤·날파리 사냥·졸기·휴대폰 놓치기)을 보이고, 포인터가 칸 근처(사방 24pt)에서
    /// 움직일 때만 방향 컷으로 포인터를 본다. 휴대폰·스크롤 그림을 써도 논리 동작은 `look`이라 글자는 '쉬는 중'이다.
    case look
    /// 작업 중(직원이 BOARDING).
    case work
    /// 답 기다리기(안경 쓰고 화면 보기).
    case glasses
    /// 허락·질문 대기(논리 동작). 따로 그림을 쓰지 않고 평소 모습(`OfficeIdle`)·따라보기 그림을 그대로 보이며,
    /// 글자 '허락 대기'와 강조 테두리로 쉬기와 구분한다. `phone` 그림 20컷은 쉬기의 휴대폰 구간 그림이다.
    case phone
    /// 졸기(쉬기 무작위 행동의 보통 졸기와 휴대폰 놓치기 앞부분, 글자 '조는 중'). 조용한 시간이 길어도 계속 졸지는 않는다.
    case sleep
    /// 두 손으로 든 휴대폰을 스크롤하고 머리 위로 음표가 뜬다(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    case scrollMusic = "scroll-music"
    /// 두 손으로 든 휴대폰을 스크롤하고 머리 위로 하트가 뜬다(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    case scrollHeart = "scroll-heart"
    /// 졸다가 휴대폰을 얼굴에 떨어뜨리고 다시 기대어 휴대폰을 보는 72컷(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    /// 첫 컷은 sleep 22번, 마지막 컷은 phone 01번과 같은 자세다.
    case phoneDrop = "phone-drop"
    /// 휴대폰을 보다 코에 앉은 날파리를 고개를 흔들어 쫓는 213컷(쉬기 무작위 행동의 그림 전용, 신호로는 나오지 않는다).
    /// 첫 컷과 마지막 컷은 phone 01번과 같은 자세다. 날파리·짜증 풍선은 앞 층 그림(`hasForeground`)에도 있다.
    case phoneHunt = "phone-hunt"

    /// 컷별 표시 시간(밀리초). 원본 `timing-ms.json`(phone-hunt는 원본 렌더의 연속 동일 컷을 합친 값).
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
        case .phoneHunt:
            // 1번 컷 400ms(원본 1–10), 144번 컷 440ms(원본 153–163), 213번 컷 440ms(원본 232–242), 나머지 40ms. 합 9680ms.
            [400] + Array(repeating: 40, count: 142) + [440] + Array(repeating: 40, count: 68) + [440]
        }
    }

    var frameCount: Int { durationsMilliseconds.count }

    /// 한 바퀴 길이(밀리초).
    var cycleMilliseconds: Int { durationsMilliseconds.reduce(0, +) }

    /// 칸 왼쪽 위 글자판 옆에 쓰는 상태 글.
    var statusText: String {
        switch self {
        case .look, .scrollMusic, .scrollHeart, .phoneDrop, .phoneHunt: "쉬는 중"
        case .work: "작업 중"
        case .glasses: "답 기다리는 중"
        case .phone: "허락 대기"
        case .sleep: "조는 중"
        }
    }

    /// 번들 그림 이름(확장자 없음). `index`는 0부터이며 컷 수로 나눈 나머지를 쓴다.
    /// 번호는 컷이 100개 미만이면 두 자리(`phone-drop-01`), 이상이면 세 자리(`phone-hunt-001`)다.
    func resourceName(frame index: Int) -> String {
        rawValue + "-" + frameNumber(index)
    }

    /// 창 영역 위 펫 행동(날파리·짜증 풍선)을 배경 효과 뒤에 그리는 앞 층 그림 `<rawValue>-fx-NNN.png`이 있는 동작.
    var hasForeground: Bool { self == .phoneHunt }

    /// 앞 층 그림 이름(확장자 없음, 예 `phone-hunt-fx-001`). 번호는 `resourceName(frame:)`과 같다(컷 수로 나눈 나머지).
    /// 앞 층이 있는지는 `hasForeground`로 따로 확인한다.
    func foregroundResourceName(frame index: Int) -> String {
        rawValue + "-fx-" + frameNumber(index)
    }

    /// 컷 번호(0부터, 컷 수로 나눈 나머지) → 1부터인 그림 번호 글자. 컷이 100개 이상이면 세 자리다.
    private func frameNumber(_ index: Int) -> String {
        let count = frameCount
        let wrapped = ((index % count) + count) % count
        return String(format: count >= 100 ? "%03d" : "%02d", wrapped + 1)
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

    /// 신호로 정하는 기본 동작. 바탕화면 펫과 같은 신호·우선순위: 허락 대기 → 답 대기 → 작업 중 → 쉬기.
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
///   휴대폰 놓치기의 떨어뜨리는 컷은 `motion: .look, picture: .phoneDrop`, 날파리 사냥 컷은 `motion: .look, picture: .phoneHunt`이다
///   (글자 '쉬는 중', 강조 테두리 없음).
///   허락 대기는 평소 모습·따라보기의 `picture`를 그대로 두고 `motion`만 `.phone`이다(글자 '허락 대기', 강조 테두리).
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
    /// 기준점에서 이 거리 안의 포인터는 무시한다(방향 경계에서 컷이 떨리지 않게 넉넉히 둔다).
    static let gazeDeadZone: CGFloat = 16
    /// 방향 컷 수(0이 위쪽, 시계 방향으로 11.25도씩. 8이 오른쪽, 16이 아래, 24가 왼쪽).
    static let gazeDirections = 32
    /// 따라보기 범위의 여백. 칸을 사방 이만큼 넓힌 사각형이 범위의 바탕이다.
    static let gazeMargin: CGFloat = 24
    /// 따라보기 범위의 배율. 여백을 더한 사각형을 칸 중심 기준으로 이만큼 키운다.
    static let gazeRegionScale: CGFloat = 1.5
    /// 고양이가 등을 돌린 방향 컷(0부터 센 8~13번, `look-09`~`look-14`). 따라보기에서는 보이지 않는다.
    static let hiddenGazeDirections: ClosedRange<Int> = 8...13

    /// 따라보기 범위. 칸을 사방 `gazeMargin`만큼 넓힌 사각형을 칸 중심 기준으로 `gazeRegionScale`배 키운다.
    /// 칸이 216×138이면 264×186의 1.5배인 396×279다(칸에서 가로 사방 90pt, 세로 사방 70.5pt).
    static func gazeRegion(inBox box: CGRect) -> CGRect {
        let base = box.insetBy(dx: -gazeMargin, dy: -gazeMargin)
        return base.insetBy(dx: -base.width * (gazeRegionScale - 1) / 2,
                            dy: -base.height * (gazeRegionScale - 1) / 2)
    }

    /// 실제로 보일 방향 컷. 등 돌린 컷(8~13)은 가까운 옆 컷으로 바꾼다(8·9·10 → 7, 11·12·13 → 14). 나머지는 그대로다.
    static func visibleGazeDirection(_ direction: Int) -> Int {
        switch direction {
        case 8...10: return 7
        case 11...13: return 14
        default: return direction
        }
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

    /// 포인터 쪽 각도(도, 0 이상 360 미만). 0이 위쪽이고 시계 방향이다. `dx`는 오른쪽 +, `dy`는 화면 아래쪽 +
    /// (시안 HTML의 좌표). 기준점에서 `gazeDeadZone`(16pt) 안이면 `nil`.
    static func gazeAngle(dx: CGFloat, dy: CGFloat) -> Double? {
        guard dx.isFinite, dy.isFinite, hypot(dx, dy) >= gazeDeadZone else { return nil }
        let degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// 원래 방향 컷(32방향, 등 돌린 8~13번도 그대로 나온다). `gazeAngle`과 같은 좌표이고 무시 범위 안이면 `nil`.
    static func gazeFrame(dx: CGFloat, dy: CGFloat) -> Int? {
        guard let degrees = gazeAngle(dx: dx, dy: dy) else { return nil }
        let step = 360 / Double(gazeDirections)
        return Int((degrees / step).rounded(.toNearestOrAwayFromZero)) % gazeDirections
    }

    /// 화면 좌표(y 위로 +)의 포인터와 칸 사각형으로 기준점에서 본 포인터 각도를 구한다.
    static func gazeAngle(pointer: CGPoint, box: CGRect) -> Double? {
        let anchor = gazeAnchor(inBox: box)
        return gazeAngle(dx: pointer.x - anchor.x, dy: anchor.y - pointer.y)
    }

    /// 화면 좌표(y 위로 +)의 포인터와 칸 사각형으로 원래 방향 컷을 구한다.
    static func gazeFrame(pointer: CGPoint, box: CGRect) -> Int? {
        let anchor = gazeAnchor(inBox: box)
        return gazeFrame(dx: pointer.x - anchor.x, dy: anchor.y - pointer.y)
    }
}

/// 쉬기(`look`) 동안 보일 컷을 고르는 무작위 행동. 시각만 넣으면 되는 순수 값이라 무작위 수를 넣어 시험한다.
/// - 휴대폰 구간(쉬기의 기본): 기대어 휴대폰을 보는 `phone` 그림 20컷(한 바퀴 3.96초)을 1바퀴 또는 2바퀴 돌린다
///   (무작위 수 0.5 미만이면 1바퀴). 컷은 `motion: .look, picture: .phone`이라 글자는 '쉬는 중'이고
///   허락 대기 강조 테두리는 생기지 않는다.
/// - 휴대폰 구간이 끝나면 무작위 수 하나로 스크롤 → 날파리 사냥 → 보통 졸기 → 놓치기 순서의 누적 구간에서 하나를 고른다.
///   비율은 고르는 그 시각의 조용한 시간(포인터 움직임·신호 변화가 없는 시간, `quietSince`부터)으로 정한다(사용자 확정).
///   - 60초 미만: 스크롤 0.20, 날파리 0.10, 보통 졸기 0.55, 놓치기 0.15(경계 0.20·0.30·0.85).
///   - 60초 이상: 스크롤 0.10, 날파리 0.08, 보통 졸기 0.57, 놓치기 0.25(경계 0.10·0.18·0.75). 더 오래 조용해도 같다(계속 졸기 없음).
///   - 스크롤: 음표(`scrollMusic`) 또는 하트(`scrollHeart`) 그림 3바퀴(4.32초)만 보인다(앞뒤 고개 숙인 컷 없음).
///     첫 스크롤은 다음 무작위 수가 0.5 미만이면 음표, 아니면 하트다. 그 뒤로는 다음 무작위 수가 0.75 미만이면
///     직전 스크롤과 다른 쪽, 아니면 같은 쪽이다. 컷은 모두 `motion: .look`('쉬는 중', 강조 테두리 없음)이다.
///   - 날파리 사냥: `phoneHunt` 그림 213컷 한 바퀴(9.68초) 뒤 휴대폰 구간. 컷은 `motion: .look, picture: .phoneHunt`
///     ('쉬는 중', 강조 테두리 없음)다. phone-hunt의 마지막 컷이 phone 01과 같은 자세라 뒤 휴대폰 구간은 phone 02번부터다
///     (놓치기와 같다). 직전 날파리 구간의 예정 끝 시각에서 180초 안(고르는 시각 − 끝 시각 < 180, 정확히 180초는 허용)에는
///     날파리를 고르지 않고 그 몫을 스크롤로 돌린다(스크롤이므로 종류 고르기 수 하나를 꺼낸다). 180초는 사용자 결정이 아닌
///     계획 결정(반복 줄이기)이고, 위 비율은 날파리를 고를 수 있을 때의 확률이다. 금지 중에는 실제로 날파리 0,
///     스크롤 0.30(60초 미만)·0.18(60초 이상)이다.
///   - 보통 졸기: `sleep` 그림 한 바퀴(6.58초) 뒤 휴대폰 구간.
///   - 휴대폰 놓치기: `sleep` 01~21(5.95초) → `phoneDrop` 01~72(7.52초) → 휴대폰 구간.
///     이 휴대폰 구간은 phone 02번부터 시작한다(phone 01 시간 0.62초만큼 앞당겨 시작, 바퀴 수 고르기는 같다).
///     phone-drop의 첫 컷이 sleep 22, 마지막 컷이 phone 01과 같은 자세라 이어 붙인다.
///     직전 놓치기가 끝난 뒤 120초 안에는 놓치기를 고르지 않고 그 몫을 보통 졸기로 돌린다(무작위 수를 더 꺼내지 않는다).
///   졸기 컷은 `motion: .sleep`('조는 중'), phone-drop 컷은 `motion: .look, picture: .phoneDrop`('쉬는 중')이다.
///   끝나면 다시 휴대폰 구간으로 돌아간다. 따라보기 없이는 look 그림이 나오지 않는다(phone·스크롤·phone-hunt·sleep·phone-drop 그림만).
/// - 무작위 수(0..<1)는 필요할 때마다 `random`에서 하나씩 꺼낸다. 순서: 휴대폰 바퀴 수 → 구간 끝의 행동 고르기(하나)
///   → (스크롤이거나 날파리 금지로 스크롤이 될 때만) 음표·하트 고르기 → 다음 휴대폰 바퀴 수 → …
///   날파리·졸기·놓치기는 수를 더 꺼내지 않는다. 범위 밖·NaN 수는 0..<1로 맞춘다(NaN은 0).
/// - 반복 줄이기의 기억(직전 스크롤 종류, 직전 놓치기 끝 시각, 직전 날파리 끝 시각)은 `restart(at:random:)`로
///   휴대폰 구간부터 다시 시작해도 남는다. 새 값을 만들 때만 처음으로 돌아간다(저장하지 않는다).
struct OfficeIdle {
    enum Activity: Equatable, Sendable {
        case phone
        /// 스크롤 구간. 값은 스크롤 그림(`scrollMusic`·`scrollHeart`).
        case scroll(OfficeMotion)
        /// 날파리 사냥(phone-hunt 한 바퀴).
        case hunt
        /// 보통 졸기(sleep 한 바퀴).
        case doze
        /// 휴대폰 놓치기(sleep 01~21 → phone-drop 01~72).
        case drop
    }

    /// 휴대폰 그림 한 바퀴 길이(초, 3.96초).
    static var phoneCycle: TimeInterval { TimeInterval(OfficeMotion.phone.cycleMilliseconds) / 1000 }
    /// 이 값 미만이면 휴대폰 1바퀴, 이상이면 2바퀴.
    static let singlePhoneChance = 0.5
    /// 조용한 시간이 이 값 이상이면 '오래 조용함' 비율을 쓴다.
    static let longQuiet: TimeInterval = 60
    /// 행동 고르기의 누적 경계(`scroll` < `hunt` < `doze`). 무작위 수가 `scroll` 미만이면 스크롤, `hunt` 미만이면 날파리 사냥,
    /// `doze` 미만이면 보통 졸기, 나머지는 놓치기.
    struct ChoiceEdges: Equatable, Sendable {
        var scroll: Double
        var hunt: Double
        var doze: Double
    }
    /// 조용한 시간 60초 미만: 스크롤 0.20, 날파리 0.10, 보통 졸기 0.55, 놓치기 0.15(사용자 확정).
    static let shortQuietEdges = ChoiceEdges(scroll: 0.20, hunt: 0.30, doze: 0.85)
    /// 조용한 시간 60초 이상: 스크롤 0.10, 날파리 0.08, 보통 졸기 0.57, 놓치기 0.25(사용자 확정).
    static let longQuietEdges = ChoiceEdges(scroll: 0.10, hunt: 0.18, doze: 0.75)
    /// 조용한 시간(초) → 누적 경계.
    static func choiceEdges(quiet: TimeInterval) -> ChoiceEdges {
        quiet >= longQuiet ? longQuietEdges : shortQuietEdges
    }
    /// 직전 놓치기가 끝난 뒤 이 시간 안에는 놓치기 대신 보통 졸기다.
    static let dropCooldown: TimeInterval = 120
    /// 직전 날파리 사냥의 예정 끝 시각 뒤 이 시간 안에는 날파리 대신 스크롤이다(계획 결정, 반복 줄이기).
    static let huntCooldown: TimeInterval = 180
    /// 날파리 사냥 길이(초, phone-hunt 한 바퀴 9.68초).
    static var huntDuration: TimeInterval { TimeInterval(OfficeMotion.phoneHunt.cycleMilliseconds) / 1000 }
    /// 첫 스크롤: 이 값 미만이면 음표, 이상이면 하트.
    static let firstMusicChance = 0.5
    /// 둘째 스크롤부터: 이 값 미만이면 직전과 다른 쪽, 이상이면 같은 쪽.
    static let scrollSwitchChance = 0.75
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
    /// 직전 스크롤 그림(반복 줄이기). 아직 없으면 `nil`.
    private(set) var lastScroll: OfficeMotion?
    /// 직전 놓치기가 끝나는 시각(반복 줄이기). 아직 없으면 `nil`.
    private(set) var lastDropEnd: TimeInterval?
    /// 직전 날파리 사냥의 예정 끝 시각(시작 + 9.68초, 반복 줄이기). 도중에 끊겨도 예정 끝 시각을 쓴다. 아직 없으면 `nil`.
    private(set) var lastHuntEnd: TimeInterval?

    /// `start` 시각부터 휴대폰 구간으로 시작한다.
    init(start: TimeInterval, random: () -> Double) {
        activityStart = start
        activityEnd = start
        beginPhone(at: start, random: random)
    }

    /// `start` 시각부터 휴대폰 구간으로 다시 시작한다(phone 01부터). 반복 줄이기의 기억은 남긴다.
    mutating func restart(at start: TimeInterval, random: () -> Double) {
        beginPhone(at: start, random: random)
    }

    /// `now`까지 행동을 진행하고 그 시각에 그릴 컷을 돌려준다. 휴대폰 구간은 `phone` 그림 컷, 스크롤 구간은 스크롤 그림 컷
    /// (논리 동작 `look`), 날파리 사냥은 `phoneHunt` 그림 컷(논리 동작 `look`), 졸기는 `sleep` 그림 컷,
    /// 놓치기는 `sleep` 컷 뒤 `phoneDrop` 그림 컷(논리 동작 `look`)이다.
    /// - Parameter quietSince: 조용함이 시작된 시각. 행동을 고르는 시각과의 차(음수면 0)가 조용한 시간이다.
    mutating func frame(at now: TimeInterval, quietSince: TimeInterval, random: () -> Double) -> OfficeFrame {
        advance(to: now, quietSince: quietSince, random: random)
        let elapsed = now - activityStart
        switch activity {
        case .phone:
            return OfficeFrame(motion: .look, index: OfficeMotion.phone.frame(at: elapsed), picture: .phone)
        case .scroll(let picture):
            return OfficeFrame(motion: .look, index: picture.frame(at: elapsed), picture: picture)
        case .hunt:
            return OfficeFrame(motion: .look, index: OfficeMotion.phoneHunt.frame(at: elapsed), picture: .phoneHunt)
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

    private mutating func advance(to now: TimeInterval, quietSince: TimeInterval, random: () -> Double) {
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
                let quiet = quietSince.isFinite ? max(0, start - quietSince) : 0
                let edges = Self.choiceEdges(quiet: quiet)
                let choice = Self.unit(random)
                // 날파리 금지 중이면 날파리 몫도 스크롤이다(종류 고르기 수를 꺼낸다).
                if choice < edges.scroll || (choice < edges.hunt && huntCoolingDown(at: start)) {
                    let picture = chooseScroll(random: random)
                    begin(.scroll(picture), at: start, duration: TimeInterval(Self.scrollTotalMilliseconds) / 1000)
                } else if choice < edges.hunt {
                    let duration = Self.huntDuration
                    begin(.hunt, at: start, duration: duration)
                    lastHuntEnd = start + duration
                } else if choice < edges.doze || dropCoolingDown(at: start) {
                    begin(.doze, at: start, duration: Self.dozeDuration)
                } else {
                    let duration = TimeInterval(Self.dropTotalMilliseconds) / 1000
                    begin(.drop, at: start, duration: duration)
                    lastDropEnd = start + duration
                }
            case .scroll, .doze:
                beginPhone(at: start, random: random)
            case .drop, .hunt:
                // phone-drop·phone-hunt 마지막 컷이 phone 01과 같으므로 phone 02부터 잇는다.
                beginPhone(at: start, random: random, skipFirstFrame: true)
            }
        }
    }

    /// 스크롤 종류를 고른다(무작위 수 하나). 첫 스크롤은 반반, 그 뒤로는 직전과 다른 쪽 0.75.
    private mutating func chooseScroll(random: () -> Double) -> OfficeMotion {
        let draw = Self.unit(random)
        let picture: OfficeMotion
        if let last = lastScroll {
            let other: OfficeMotion = last == .scrollMusic ? .scrollHeart : .scrollMusic
            picture = draw < Self.scrollSwitchChance ? other : last
        } else {
            picture = draw < Self.firstMusicChance ? .scrollMusic : .scrollHeart
        }
        lastScroll = picture
        return picture
    }

    /// 직전 놓치기가 끝난 뒤 120초가 아직 안 지났으면 참.
    private func dropCoolingDown(at time: TimeInterval) -> Bool {
        guard let lastDropEnd else { return false }
        return time - lastDropEnd < Self.dropCooldown
    }

    /// 직전 날파리 사냥의 예정 끝 시각 뒤 180초가 아직 안 지났으면 참(정확히 180초면 거짓).
    private func huntCoolingDown(at time: TimeInterval) -> Bool {
        guard let lastHuntEnd else { return false }
        return time - lastHuntEnd < Self.huntCooldown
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
/// - 기본 동작은 `OfficeMotion.base(for:)`(허락 대기 → 답 대기 → 작업 중 → 쉬기)이고 재생 상태 `motion`은 늘 그 값이다
///   (`look`·`phone`·`glasses`·`work`, `sleep`은 없다).
/// - 작업 중(`work`)·답 기다림(`glasses`)은 그 그림 타임라인을 처음부터 반복한다.
/// - 쉬기(`look`)와 허락 대기(`phone`)는 `look` 타임라인(32방향 고개 컷)을 돌리지 않고 `OfficeIdle`의 평소 모습
///   (휴대폰 그림 20컷 반복이 기본, 그 사이에 음표·하트 스크롤·날파리 사냥·보통 졸기·휴대폰 놓치기)과 따라보기를 보인다.
///   - 쉬기 컷은 `OfficeIdle`이 준 그대로다(휴대폰·스크롤·날파리·놓치기 컷은 `motion: .look`, 졸기 컷은 `motion: .sleep`).
///   - 허락 대기 컷은 `picture`·`index`·`gazing`은 같고 `motion`만 `.phone`이다(칸이 글자 '허락 대기'와 강조 테두리를 그린다).
///     날파리 컷도 같다(`picture: .phoneHunt` 그대로).
///   - 쉬기와 허락 대기 사이를 오가면 `OfficeIdle`을 이어 간다. 처음이거나 작업·안경에서 돌아오면 휴대폰 구간(phone 01)부터
///     다시 시작한다(하던 날파리·놓치기는 끊긴다. 반복 줄이기 기억은 남는다).
/// - 조용한 시간: 포인터 움직임(화면 어디든)·신호 변화가 없는 시간(`quietSince`부터). 작업·안경 동안에도 매번 새로 센다.
///   평소 모습의 행동 비율에만 쓴다(오래 조용해도 계속 졸지 않는다).
/// - 따라보기: 쉬기·허락 대기에서 포인터가 최근 2.5초 안에 칸 근처 범위 안에서 움직였으면 평소 모습 대신 look 그림의
///   방향 컷을 쓴다. 등 돌린 컷(8~13)은 보이지 않고 옆 컷(7·14)으로 바꿔 보인다(`OfficeLayout.visibleGazeDirection`).
///   - 따라보기를 시작하면 바로 포인터 쪽 표시 방향 컷을 보인다(중간 컷을 거쳐 돌지 않는다).
///   - 따라보는 중 포인터가 움직이면 각도가 원래 목표 방향(`rawTarget`)에서 0.75칸(8.4375도)을 넘게 벗어날 때만
///     목표를 바꾼다(방향 경계에서 컷이 떨리지 않게). 기준점 16pt 안의 움직임은 시선을 건드리지 않는다.
///   - 목표가 바뀌면 지금 표시 방향에서 0.025초마다 한 칸씩 돈다. 등 돌린 컷을 뺀 26칸 원(0…7, 14…31, 7과 14가 이웃)에서
///     가까운 쪽으로 돌고, 정반대(13칸)면 시계 방향(번호가 커지는 쪽)이다. 표시 방향은 8~13이 되지 않는다.
///   - 따라보기가 끝나면 평소 모습을 바로 이어 간다(따라보는 동안에도 시간은 흐른다).
/// - 포인터가 칸 근처 범위(`OfficeLayout.gazeRegion`)를 벗어나면 2.5초를 기다리지 않고 따라보기를 즉시 해제한다.
/// - 동작 줄이기면 쉬기·허락 대기는 휴대폰 그림 첫 컷 하나(`picture: .phone`, index 0, `motion`은 `.look`·`.phone`),
///   작업·안경은 첫 컷만 쓴다(방향 컷도 쓰지 않는다).
struct OfficePlayback {
    static let gazeHold: TimeInterval = 2.5
    /// 따라보기에서 고개를 한 칸 돌리는 간격(초).
    /// 포인터를 늦게 따라오지 않게 짧게 둔다(반 바퀴 13칸이 약 0.33초). 화면은 초당 20번 그리므로 한 번에 두 칸쯤 돈다.
    static let gazeStep: TimeInterval = 0.025
    /// 따라보는 중 목표를 바꾸는 여유(칸 단위). 각도가 원래 목표 방향에서 이만큼을 넘게 벗어나야 목표를 바꾼다.
    static let gazeHysteresis: Double = 0.75

    /// 따라보기 상태. `rawTarget`은 포인터 쪽 원래 방향 컷(32방향), `target`은 그 표시 방향 컷,
    /// `shown`은 지금 보이는 방향 컷이다(`target`·`shown`은 8~13이 되지 않는다).
    private struct Gaze {
        var rawTarget: Int
        /// 마지막으로 범위 안에서 포인터가 움직인 시각(2.5초 유지 기준).
        var movedAt: TimeInterval
        var shown: Int
        /// 다음 한 칸을 세기 시작하는 시각(목표에 닿아 있으면 마지막으로 확인한 시각).
        var clock: TimeInterval

        var target: Int { OfficeLayout.visibleGazeDirection(rawTarget) }

        /// 새로 따라보기 시작. 바로 표시 목표 방향을 보인다.
        init(rawTarget: Int, now: TimeInterval) {
            self.rawTarget = rawTarget
            movedAt = now
            shown = OfficeLayout.visibleGazeDirection(rawTarget)
            clock = now
        }

        /// 등 돌린 컷을 뺀 26칸 원의 칸 수.
        private static var ringCount: Int {
            OfficeLayout.gazeDirections - OfficeLayout.hiddenGazeDirections.count
        }

        /// 표시 방향 컷 → 26칸 원의 자리(0…7은 그대로, 14…31은 8…25).
        private static func ringPosition(_ direction: Int) -> Int {
            let hidden = OfficeLayout.hiddenGazeDirections
            return direction < hidden.lowerBound ? direction : direction - hidden.count
        }

        /// 26칸 원의 자리 → 표시 방향 컷.
        private static func direction(atRing position: Int) -> Int {
            let hidden = OfficeLayout.hiddenGazeDirections
            return position < hidden.lowerBound ? position : position + hidden.count
        }

        /// `now`까지 `gazeStep`(0.025초)마다 한 칸씩 26칸 원에서 목표 쪽으로 돈다.
        mutating func turn(to now: TimeInterval) {
            guard now.isFinite, now > clock else { return }
            let count = Self.ringCount
            let from = Self.ringPosition(shown)
            let clockwise = ((Self.ringPosition(target) - from) % count + count) % count
            guard clockwise != 0 else {
                clock = now
                return
            }
            // 정반대(13칸)면 시계 방향(번호가 커지는 쪽)이다.
            let forward = clockwise <= count / 2
            let distance = forward ? clockwise : count - clockwise
            // 0.075초가 2.999…칸으로 읽혀 한 칸 덜 돌지 않게 아주 작은 여유를 둔다.
            let steps = Int(((now - clock) / OfficePlayback.gazeStep + 1e-6).rounded(.down))
            guard steps > 0 else { return }
            if steps >= distance {
                shown = target
                clock = now
            } else {
                let position = ((from + (forward ? steps : -steps)) % count + count) % count
                shown = Self.direction(atRing: position)
                clock += TimeInterval(steps) * OfficePlayback.gazeStep
            }
        }

        /// 포인터 각도가 원래 목표 방향에서 `gazeHysteresis`칸을 넘게 벗어났는지(원형 차이).
        func isBeyondHysteresis(angle: Double) -> Bool {
            let step = 360 / Double(OfficeLayout.gazeDirections)
            var difference = abs(angle - Double(rawTarget) * step).truncatingRemainder(dividingBy: 360)
            difference = min(difference, 360 - difference)
            return difference > OfficePlayback.gazeHysteresis * step
        }
    }

    private(set) var motion: OfficeMotion = .look
    private var motionStart: TimeInterval?
    private var quietSince: TimeInterval?
    private var signals: PetSignals?
    private var pointer: CGPoint?
    private var gaze: Gaze?
    private var idle: OfficeIdle?
    private let random: () -> Double

    /// 평소 모습(OfficeIdle)과 따라보기를 보이는 동작인지(쉬기·허락 대기).
    private static func showsIdle(_ motion: OfficeMotion) -> Bool { motion == .look || motion == .phone }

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
            // 칸 근처 범위 밖이면 시선을 바로 해제한다(조용함 판정은 화면 전체 기준이라 멀리서 움직이면 조용함만 깬다).
            // 범위 안이라도 기준점 16pt 안의 움직임은 조용함만 깨고 시선은 그대로 둔다.
            if let box, !OfficeLayout.isInGazeRegion(pointer: newPointer, box: box) {
                gaze = nil
            } else if pointerMoved, let box,
                      let angle = OfficeLayout.gazeAngle(pointer: newPointer, box: box),
                      let rawTarget = OfficeLayout.gazeFrame(pointer: newPointer, box: box) {
                if var current = gaze, now - current.movedAt < Self.gazeHold {
                    // 따라보는 중이면 지금 표시 방향까지 돌린 뒤, 여유를 넘게 벗어났을 때만 새 목표로 이어서 돈다.
                    current.turn(to: now)
                    current.movedAt = now
                    if current.isBeyondHysteresis(angle: angle) { current.rawTarget = rawTarget }
                    gaze = current
                } else {
                    gaze = Gaze(rawTarget: rawTarget, now: now)
                }
            }
        }

        let next = OfficeMotion.base(for: newSignals)
        let nextShowsIdle = Self.showsIdle(next)
        if !nextShowsIdle || signalsChanged || pointerMoved || quietSince == nil { quietSince = now }
        if next != motion || motionStart == nil {
            let wasShowingIdle = motionStart != nil && Self.showsIdle(motion)
            motion = next
            motionStart = now
            // 처음이거나 작업·안경에서 돌아오면 휴대폰 구간부터 다시 시작한다. 쉬기↔허락 대기는 이어 간다.
            if nextShowsIdle && !wasShowingIdle {
                if var routine = idle {
                    routine.restart(at: now, random: random)
                    idle = routine
                } else {
                    idle = OfficeIdle(start: now, random: random)
                }
            }
        }
        if !nextShowsIdle { gaze = nil }

        if reduceMotion {
            // 쉬기·허락 대기는 휴대폰 그림 첫 컷(motion은 그대로), 나머지는 그 동작의 첫 컷.
            return OfficeFrame(motion: motion, index: 0, picture: nextShowsIdle ? .phone : motion)
        }
        guard nextShowsIdle else {
            return OfficeFrame(motion: motion, index: motion.frame(at: now - (motionStart ?? now)))
        }
        if var current = gaze {
            if now - current.movedAt < Self.gazeHold {
                current.turn(to: now)
                gaze = current
                return OfficeFrame(motion: motion, index: current.shown, gazing: true, picture: .look)
            }
            gaze = nil
        }
        var routine = idle ?? OfficeIdle(start: now, random: random)
        var frame = routine.frame(at: now, quietSince: quietSince ?? now, random: random)
        idle = routine
        // 허락 대기는 그림을 그대로 두고 논리 동작만 바꾼다(글자 '허락 대기'·강조 테두리).
        if motion == .phone { frame.motion = .phone }
        return frame
    }
}
