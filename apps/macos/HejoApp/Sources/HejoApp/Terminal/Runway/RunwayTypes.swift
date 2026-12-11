// 활주로 장면의 갈래가 함께 쓰는 값 타입. 계산(Runway/Logic)은 그리기를 모르고,
// 그리기(Runway/Draw)는 이 장면 값만 읽으며, 화면(Runway/Views)은 명령을 주고 장면을 받는다.
// 좌표는 시안(docs/changes/hejo-v1-1/runway-mock.html)과 같은 점 단위다: 활주로 칸 높이 128, 땅(발이 닿는 높이) 110,
// 시작점 기체의 주 바퀴 x 195. 가로 너비는 칸 너비를 따른다(시안 기준 860).
import CoreGraphics

// MARK: 단계와 명령

/// 장면의 단계. 평소(탑승·정비) → 물러남 → 출발 대기 → 이륙 → 새 기체 도착 → 평소. `cancel`은 이륙 없이 평소로 돌아가는 중.
enum RunwayPhase: String, CaseIterable, Sendable { case idle, closing, ready, takeoff, arrive, cancel }

/// 기체 다섯. 새 기체가 들어올 때마다 이 순서로 바뀐다.
enum RunwayCraft: Int, CaseIterable, Sendable {
    case jet, jumbo, prop, rocket, ufo

    /// 다음 차례.
    var next: RunwayCraft { RunwayCraft(rawValue: (rawValue + 1) % RunwayCraft.allCases.count)! }
    /// 우주선·UFO(뒤늦은 경찰과 강도 소동이 있는 기체).
    var isOdd: Bool { self == .rocket || self == .ufo }
}

/// 화면이 장면에 주는 명령. 상태를 명령으로 바꾸는 일은 `RunwayDirector`가 한다.
enum RunwayCommand: Equatable, Sendable {
    /// 주제의 일이 시작됐다: 그 주제를 맡는다(평소일 때만 받는다).
    case start(topicID: String, title: String, flightCode: String)
    /// 맡은 주제의 이륙 신호. 물러남 중이거나 강도들이 아직 다 내리지 않았으면 기억해 두었다가 한 번만 쓴다.
    case finish(topicID: String)
    /// 평소 상태에서 시작을 보지 못한 주제의 이륙: 그 주제를 맡아 물러남을 건너뛰고 곧바로 이륙한다.
    case startAndFinish(topicID: String, title: String, flightCode: String)
    /// 맡은 주제가 이륙 없이 끝났다: 깃발을 내리고 평소로 돌아간다(이륙하지 않는다).
    case cancel(topicID: String)
}

// MARK: 장면 값

/// 기체의 모습.
struct RunwayPlane: Equatable, Sendable {
    var craft: RunwayCraft = .jet
    /// 기준점(시작점에서 주 바퀴 x, 땅 y)에서의 위치.
    var x: CGFloat = 0
    var y: CGFloat = 0
    /// 기울기(도, 기수를 드는 쪽이 음수).
    var rotation: Double = 0
    /// 문이 열린 정도(1 = 열림).
    var door: Double = 1
    /// 바퀴를 접은 정도(1 = 다 접음).
    var gearUp: Double = 0
    /// 엔진이 돈다(출발 대기·이륙).
    var engines = false
    /// 표시등이 켜진 순간.
    var beacon = false
    /// 우주선 불꽃의 세기(0…1).
    var fire: Double = 0
    /// UFO 빛기둥의 세기(0…1).
    var beam: Double = 0
    /// UFO가 둥실 떠 있는 높이 변화.
    var hover: CGFloat = 0
    /// 멀리 간 모습으로 화성까지 가는 진행(0…1). `nil`이면 가까운 모습.
    var far: Double?
}

/// 꼬리날개의 깃발.
struct RunwayFlag: Equatable, Sendable {
    var title: String
    /// 펴진 정도(0…1).
    var unfurl: Double
    /// 이륙 중이라 꼬리 뒤로 길게 펄럭인다.
    var flying: Bool
}

/// 버스(무빙워크 끝 ↔ 비행기 앞).
struct RunwayBus: Equatable, Sendable {
    var position: CGPoint
    /// 오른쪽을 보면 1, 왼쪽이면 -1.
    var facing: CGFloat
    var opacity: Double
    var doorOpen: Bool
    var moving: Bool
}

/// 장면 속 사람 한 명(승객·정비사·발사 요원·지상 유도원·경찰·강도).
struct RunwayFigure: Equatable, Sendable {
    enum Layer: Equatable, Sendable {
        /// 기체 뒤(작업대 위 정비사, 발사탑 위 요원 등).
        case behind
        /// 계단을 오르는 중.
        case stairs
        /// 문턱을 넘어 기내로(문 안쪽만 보이게 잘라 그린다).
        case enteringDoor
        /// 땅 위(기체 앞).
        case ground
    }
    var look: PersonLook
    var pose: PersonPose
    /// 발밑 가운데.
    var foot: CGPoint
    var opacity: Double = 1
    var layer: Layer = .ground
    /// 몸 전체의 기울기(도, 탄식·공중부양).
    var tilt: Double = 0
    /// 강도의 덧그림(복면·총·자루·모자). 강도가 아니면 `nil`.
    var robber: RobberGear?
    /// UFO 빛기둥 속에서 떠오르는 빛(0…1).
    var levitationGlow: Double = 0
}

/// 강도의 덧그림.
struct RobberGear: Equatable, Sendable {
    var sack: Bool
    var cap: Bool
    /// 총을 든 팔을 올렸다(서 있을 때).
    var armUp: Bool
}

/// 외계인(UFO의 손님 맞이).
struct RunwayAlien: Equatable, Sendable {
    var index: Int
    var position: CGPoint
    var opacity: Double
    var scale: CGFloat
    /// 빛기둥으로 올라타는 빛(0…1).
    var boardingGlow: Double
}

/// 땅의 장비 상태(계단차·정비 작업대·발사대·지상 유도원 소품).
struct RunwayGround: Equatable, Sendable {
    /// 계단차가 물러난 정도(0 = 붙음, 1 = 사라짐). UFO는 계단이 없다.
    var stairsAway: Double = 0
    /// 정비 무리(정비사·작업대·발사 요원·외계인)가 물러난 정도.
    var crewAway: Double = 0
    /// 발사대와 발사탑(우주선일 때).
    var launchPad = false
    /// 연료 호스와 김(우주선 발사 준비 중).
    var fueling: Double = 0
    /// 이륙 연기(우주선, 0…1).
    var smoke: Double = 0
}

/// 경찰 차량·스쿨버스.
struct RunwayVehicle: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case swatSUV, patrolCar, schoolBus }
    var kind: Kind
    var x: CGFloat
    var opacity: Double
    var moving: Bool
    /// 경광등이 켜진 쪽(깜박임).
    var sirenPhase: Bool
}

/// 장면의 말풍선(시안의 `sayBubble`).
struct RunwayBubble: Equatable, Sendable {
    var text: String
    /// 말풍선 꼬리가 가리키는 자리(위쪽 가운데).
    var anchor: CGPoint
    var scale: Double
}

/// 그릴 장면 하나.
struct RunwayScene: Equatable, Sendable {
    /// 활주로 칸 너비(점).
    var width: CGFloat
    /// 장면 시각(초). 점멸등·깃발 물결·춤에 쓴다.
    var time: Double
    var phase: RunwayPhase = .idle
    var plane = RunwayPlane()
    var flag: RunwayFlag?
    /// 맡은 주제의 편명. 바닥에 빛으로 떠 있다.
    var flightCode: String?
    /// 편명 빛의 밝기(0…1, 서서히 켜지고 꺼진다).
    var flightGlow: Double = 0
    var ground = RunwayGround()
    var bus: RunwayBus?
    var figures: [RunwayFigure] = []
    var aliens: [RunwayAlien] = []
    var vehicles: [RunwayVehicle] = []
    var bubbles: [RunwayBubble] = []
    /// 화성과 별이 보이는 정도(0…1).
    var mars: Double = 0
    /// 소동이 뽑혔고 강도들이 아직 다 내리지 않았다. 참인 동안에는 기억해 둔 끝 신호로 이륙하지 않는다.
    var heistHoldsTakeoff = false
}

/// 활주로 칸의 기준 수치(시안 값).
enum RunwayMetrics {
    /// 칸 높이.
    static let height: CGFloat = 128
    /// 땅(발이 닿는 높이).
    static let ground: CGFloat = 110
    /// 시작점에 선 기체의 주 바퀴 x.
    static let planeX: CGFloat = 195
    /// 시안의 기준 너비.
    static let referenceWidth: CGFloat = 860
}
