// 무빙워크 사람들·오늘 토큰 값·벨트 확대와 활주로가 함께 쓰는 값 타입. 갈래끼리는 이 파일로만 만난다.
// 좌표 단위는 시안(docs/changes/hejo-v1-1/people-mock.html)과 같다: 벨트 폭 28, 어른 키 약 15.
// 사람 한 명의 기준점은 발밑 가운데이고 y는 아래로 늘어난다.
import CoreGraphics
import SwiftUI

// MARK: 난수

/// 씨앗을 받는 작은 난수 생성기(시안의 `rng`와 같은 선형 합동식). 벨트와 활주로가 모두 이것 하나만 쓴다.
struct SeededRandom: Equatable, Sendable {
    private var state: UInt32

    init(seed: UInt32) { state = seed }

    /// 0 이상 1 미만.
    mutating func next() -> Double {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Double(state) / 4_294_967_296
    }

    /// `0..<count` 가운데 하나.
    mutating func index(_ count: Int) -> Int { min(count - 1, Int(next() * Double(count))) }

    mutating func pick<T>(_ items: [T]) -> T { items[index(items.count)] }

    /// 문자열과 날짜 같은 값에서 씨앗을 만든다(FNV-1a 32비트). 같은 입력이면 실행마다 같다.
    static func seed(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return hash
    }
}

// MARK: 사람의 생김새

/// 하는 일(자세): 서서 타기, 걷기, 뛰기, 휴대폰 보기, 옆 사람과 이야기.
enum PersonAct: String, CaseIterable, Sendable { case stand, walk, run, phone, chat }

/// 든 것.
enum PersonBag: String, CaseIterable, Sendable { case none, carrier, backpack, handbag }

/// 공항 직원 8종(시안의 `JOBS`).
enum StaffJob: String, CaseIterable, Sendable { case pilot, crew, marshal, security, handler, mechanic, info, cleaner }

/// 경찰특공대 체형(시안의 `swat`와 `BUILDS`). `classic`은 굽은 어깨형이고 `classicShield`는 같은 체형에 방패를 든다.
enum SwatBuild: String, CaseIterable, Sendable { case classic, classicShield, round, slim, buff }

/// 재미있는 캐릭터 5종. 순서는 시안의 `FUN_KEYS`(나오는 차례)와 같다.
enum FunCharacter: String, CaseIterable, Sendable { case astronaut, nightHero, blueHero, fighter, dino }

/// 사람의 무리.
enum PersonRole: Equatable, Sendable {
    case passenger
    case staff(StaffJob)
    case swat(SwatBuild)
    case fun(FunCharacter)
}

/// 사람 한 명의 생김새(장면이 바뀌어도 그대로인 값). 색은 `0xRRGGBB`.
struct PersonLook: Equatable, Sendable {
    var role: PersonRole = .passenger
    var shirt: UInt32 = 0x2F80ED
    var pants: UInt32 = 0x2D3A5A
    var skin: UInt32 = 0xF6C9A8
    var hair: UInt32 = 0x23262E
    var bag: PersonBag = .none
    var bagColor: UInt32 = 0xF2B01E
    var capColor: UInt32 = 0xFF7B72
    var longHair = false
    var skirt = false
    var cap = false
    var suit = false
    /// 시안의 `phase`(0..<1). 걸음·빛의 위상을 사람마다 다르게 한다.
    var phase: Double = 0
}

/// 그 순간의 자세(장면 계산이 매 걸음 정한다).
struct PersonPose: Equatable, Sendable {
    var act: PersonAct = .stand
    /// 왼쪽을 보면 참(좌우를 뒤집어 그린다).
    var flip = false
    /// 크기 배율(어른 약 0.92–1.08, 아이는 그 0.68배).
    var size: CGFloat = 1
    /// 포승줄에 묶였다.
    var tied = false
    /// 넘어진 정도(0 = 서 있음, 1 = 다 누움).
    var fallen: Double = 0
}

// MARK: 사람 한 명 그리기의 진입점 (구현: Belt/Draw, 호출: 벨트 화면·활주로 그림)

/// 사람 한 명을 그리라는 요청.
struct PersonDrawRequest: Sendable {
    var look: PersonLook
    var pose: PersonPose
    /// 발밑 가운데의 화면 좌표(점).
    var foot: CGPoint
    /// 시안 단위 1이 몇 점인지(벨트 실제 크기는 `폭 ÷ 28`).
    var scale: CGFloat
    /// 애니메이션 시각(초). `nil`이면 멈춘 한 장면(동작 줄이기).
    var time: Double?
    var opacity: Double = 1
}

// MARK: 말풍선

/// 머리 위 말풍선.
struct BeltBubble: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        /// 흰 말풍선 느낌표(뛰는 사람이 스쳤을 때).
        case exclamation
        /// 흰 말풍선 글(놀람·넘어짐·검거). `alert`이면 글이 빨갛다(재미있는 캐릭터의 "으악!").
        case text(String, alert: Bool)
        /// 둘이 이야기하는 점 세 개.
        case dots
    }
    var style: Style
    /// 나타나고 사라질 때의 크기(0…1).
    var scale: Double
}

// MARK: 벨트 장면 (계산: Belt/Logic, 그림: Belt/Draw)

/// 벨트 위의 사람 한 명(승객·직원·재미있는 캐릭터·특공대).
struct BeltPerson: Equatable, Identifiable, Sendable {
    let id: Int
    var look: PersonLook
    var pose: PersonPose
    /// 발밑 가운데(시안 단위. x는 벨트 폭 0…28 안, y는 벨트 위쪽에서의 거리).
    var position: CGPoint
    /// 놀라 폴짝 뛴 높이(시안 단위, 위쪽이 양수).
    var hop: CGFloat = 0
    var bubble: BeltBubble?
    /// 넘어질 때의 먼지(0…1, 진행 정도). `nil`이면 없음.
    var dust: Double?
}

/// 그릴 장면 하나. 그리기는 이 값만 읽는다.
struct BeltScene: Equatable, Sendable {
    /// 벨트 폭(시안 단위, 언제나 28).
    var width: CGFloat = BeltMetrics.width
    /// 보이는 벨트 길이(시안 단위).
    var length: CGFloat
    /// 장면 시각(초). 줄무늬와 걸음 위상에 쓴다. `nil`이면 멈춘 장면.
    var time: Double?
    /// 앞뒤 순서대로 정렬된 사람들(특공대 포함).
    var people: [BeltPerson]
    /// 포승줄: 묶인 캐릭터 쪽 끝과 첫 대원이 잡은 끝(시안 단위). 없으면 `nil`.
    var rope: (from: CGPoint, to: CGPoint)?

    static func == (a: BeltScene, b: BeltScene) -> Bool {
        a.width == b.width && a.length == b.length && a.time == b.time && a.people == b.people
            && a.rope?.from == b.rope?.from && a.rope?.to == b.rope?.to
    }
}

/// 벨트 크기 상수.
enum BeltMetrics {
    /// 벨트 폭(시안 단위).
    static let width: CGFloat = 28
    /// 2배 확대 배율.
    static let zoomFactor: CGFloat = 2
}

/// 사람 수 단계. 특공대는 이 수에 넣지 않는다.
enum BeltCrowd {
    static let base = 11
    static let busy = 15
    static let veryBusy = 20
    static let busyTokens = 300_000
    static let veryBusyTokens = 1_000_000

    /// 오늘 토큰 사용량 → 사람 수. 값을 못 읽으면(`nil`) 기본 수.
    static func count(forTokens tokens: Int?) -> Int {
        guard let tokens else { return base }
        if tokens >= veryBusyTokens { return veryBusy }
        if tokens >= busyTokens { return busy }
        return base
    }
}

/// 벨트 그림의 색(다크·라이트). 그리기 진입점에 넘긴다.
struct BeltPalette: Sendable {
    var ink: Color
    var background: Color
    var isDark: Bool
}

// MARK: 오늘 토큰 값 (구현: Terminal/Logic/BeltUsageStore, 보관: TerminalModel, 읽기: 벨트 화면)

/// 선택한 프로젝트의 오늘 토큰 사용량을 읽어 주는 것.
@MainActor
protocol BeltUsageProviding: AnyObject {
    /// 오늘 토큰 사용량. 아직 읽지 않았으면 `nil`, 읽기에 실패하면 0(둘 다 사람 수는 기본).
    var todayTokens: Int? { get }
    /// 프로젝트를 골랐다(`nil`은 선택 없음). 고를 때 한 번 읽는다.
    func selectProject(_ projectID: String?)
    /// 그 프로젝트의 전달이 끝났다는 이벤트를 받았다. 10초 안에 다시 읽지 않고 모아서 한 번 읽는다.
    func deliveryFinished(projectID: String)
}

/// 토큰 값을 읽지 않는 자리 표시(시험·연결 전). 늘 `nil`.
@MainActor
final class NoBeltUsage: BeltUsageProviding {
    init() {}
    var todayTokens: Int? { nil }
    func selectProject(_ projectID: String?) {}
    func deliveryFinished(projectID: String) {}
}
