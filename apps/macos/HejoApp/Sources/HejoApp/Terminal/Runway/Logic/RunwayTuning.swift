// 활주로 장면 계산의 상수 한 곳: 자리·속도·시간·확률·대사. 값은 시안(runway-mock.html)과 같다.
// 왼쪽 기준 요소(기체·계단·버스 정류장·발사탑·경찰이 서는 자리)는 칸 너비와 상관없이 고정이고,
// 오른쪽으로 가는 것(이륙 활주·화성·편명 빛)은 칸 너비(`width`)를 받아 계산한다.
import CoreGraphics

enum RunwayTuning {
    // MARK: 자리(점, 활주로 칸 왼쪽 위가 원점, y는 아래로)

    static let height = Double(RunwayMetrics.height)
    /// 땅(발이 닿는 높이). 시안의 `G`.
    static let ground = Double(RunwayMetrics.ground)
    /// 시작점 기체의 주 바퀴 x. 시안의 `PX`.
    static let planeX = Double(RunwayMetrics.planeX)
    /// 무빙워크가 끝나는 가로 자리(활주로 칸 왼쪽에서). 시안의 `WALK_X`(약 238)를 `TerminalColumnLayout`에서 계산한다.
    static let walkEndX = Double(
        TerminalColumnLayout.gatesWidth + TerminalColumnLayout.columnGap + TerminalColumnLayout.movingWalkWidth / 2)

    /// 계단: 문 아래(위 끝)에서 오른쪽 아래(아래 끝)로.
    static let stairTop = (x: planeX + 62, y: ground - 22)
    static let stairBottom = (x: planeX + 100, y: ground)
    static let stairSteps = 8
    /// 버스가 서는 자리(계단 오른쪽).
    static let busStop = (x: stairBottom.x + 92, y: ground + 2)
    /// 버스 문 → 계단 아래.
    static let walkPath: [(x: Double, y: Double)] = [(busStop.x - 24, ground + 5), (stairBottom.x + 5, ground + 3)]
    /// 버스 길: 무빙워크 끝(위쪽 가장자리) → 오른쪽으로 돌아 → 비행기 앞.
    static let busPath: [(x: Double, y: Double)] = [
        (walkEndX + 4, 15), (busStop.x + 40, 17), (busStop.x + 58, 60), (busStop.x, busStop.y),
    ]
    /// 버스가 이 높이보다 위(작은 y)에 있으면 기체 뒤에 그린다(시안의 `G - 24`).
    static let busBehindPlaneY = ground - 24

    /// 정비사 셋: 엔진, 꼬리날개(작업대 위), 앞바퀴. `away`는 물러날 때 가는 거리.
    static let mechanicHomes: [(x: Double, y: Double, flip: Bool, lift: Bool, away: Double)] = [
        (planeX - 14, ground + 1, false, false, -190),
        (planeX - 126, ground - 30, false, true, -190),
        (planeX + 84, ground + 2, true, false, 170),
    ]
    /// 작업대가 올라가는 높이.
    static let liftHeight = 30.0
    /// 발사탑 x(우주선).
    static let towerX = planeX + 2
    /// 외계인 넷의 처음 x.
    static let alienHomes: [Double] = [planeX + 24, planeX + 40, planeX + 112, planeX + 128]
    /// 지상 유도원의 자리.
    static let marshal = (x: planeX + 300, y: ground + 5)
    /// 문(기내로 들어가는 사람을 자르는 자리, 시안의 clipPath).
    static let doorClip = CGRect(x: planeX + 57.5, y: ground - 36.5, width: 8, height: 14.5)

    // MARK: 버스와 승객

    static let busFadeIn = 2.5, busFadeOut = 2.0
    static let busFirstWait = 0.3
    static let busBaseSpeed = 55.0, busExtraSpeed = 85.0
    static let busPassengers = 3...9
    static let busLoadTime = (base: 1.0, spread: 1.4)
    static let busGap = (base: 0.8, spread: 3.5)
    static let firstAlightDelay = 0.5
    static let pairChance = 0.25
    static let quickAlightChance = 0.35
    static let quickAlight = (base: 0.3, spread: 0.4)
    static let slowAlight = (base: 0.8, spread: 1.5)
    /// 아직 버스 근처(길 위 이 거리 안)에 있는 승객이 있으면 버스가 떠나지 않는다.
    static let busWaitsWhileNear = 26.0

    static let walkSpeed = (base: 15.0, spread: 14.0)
    static let walkOffset = 14.0
    static let pauseChance = 0.2
    static let pauseAt = (base: 8.0, spread: 30.0)
    static let pauseTime = (base: 0.8, spread: 1.4)
    static let runChance = 0.1
    static let runSpeed = 44.0
    static let stairSpeed = 13.0, doorSpeed = 9.0
    /// 앞사람과의 최소 거리(길 위, 계단 위).
    static let gapOnGround = 8.5, gapOnStairs = 6.5
    static let backSpeed = 26.0
    /// 문턱을 넘은 뒤 사라지기 시작하는 거리와 빠르기.
    static let enterDepth = 9.0, enterFade = 5.0

    // MARK: 단계

    static let glowRate = 1.4
    static let doorCloseRate = 1.6, stairsAwayRate = 0.55, crewAwayRate = 0.5
    static let flagRate = 0.9
    static let returnRate = 0.6, doorOpenRate = 2.0
    static let takeoffTime = 5.2, oddTakeoffTime = 9.0
    static let arriveTime = 3.0
    static let arriveFromX = -160.0
    static let marshalFade = 1.6
    /// 창이 이 시간(초)보다 오래 연달아 보이지 않으면 활주로가 쉬는 상태가 된다(맡은 장면을 놓고 제외 목록을 비운다).
    static let restAfterHidden = 30.0

    // MARK: 경찰과 강도

    static let heistChance = 0.3
    static let robberCount = 3...7
    /// 스쿨버스가 서는 x.
    static let schoolBusStop = planeX - 66
    static let schoolBusFrom = -70.0
    static let schoolBusSpeed = 85.0
    static let robberBusChance = 0.6
    static let robberSpeed = 42.0, robberBackSpeed = 52.0, robberFleeSpeed = 47.0
    /// 강도가 한 명씩 내리는 때: `alightFirst + i * alightEach`.
    static let alightFirst = 0.25, alightEach = 0.2
    /// 마지막 강도가 내린 뒤 이륙까지 기다리는 여유(시안의 `heistReady`).
    static let heistSettle = 1.3
    /// 이륙 시작 뒤 강도가 경찰을 보는 때.
    static let fleeAt = 2.4
    static let busLeavesAfter = 1.7
    /// 경찰 차량 셋: 맨 앞 특공대 SUV, 뒤로 순찰차 둘. `stop`은 서는 x, `at`은 이륙 시작 뒤 들어오는 때.
    static let copCars: [(kind: RunwayVehicle.Kind, stop: Double, at: Double)] = [
        (.swatSUV, planeX - 76, 0.7), (.patrolCar, planeX - 122, 1.0), (.patrolCar, planeX - 164, 1.35),
    ]
    /// 소동이 있으면 경찰이 서는 자리를 이만큼 왼쪽으로 옮긴다.
    static let heistCopShift = -58.0
    static let copsAppearAfter = 0.7
    static let swatBuilds: [SwatBuild] = [.classic, .round, .buff, .slim, .classic]

    // MARK: 대사

    static let robberArrivalLines = ["저거다!", "빨리 타!", "우리도 데려가!", "잠깐만요!"]
    static let robberTakeoffLines = ["어? 간다…", "늦었네…", "아깝다!"]
    static let robberFleeLines = ["경찰이다!", "튀어!", "으악!"]
    static let robberDriveLine = "밟아!"
    static let robberLeftBehindLine = "나도 태워 줘!"
    static let copHeistLines = ["거기 서!", "꼼짝 마!", "멈춰라!", "지원 요청!", "헉헉…"]
    static let sighs = ["놓쳤다!", "아…", "하아…", "에휴…", "또야…"]
    static let alienLines = ["어서 와요!", "환영!", "출발이다!"]
    static let padCrewLines = ["연료 주입 중", "모두 물러나!"]

    // MARK: 너비를 따르는 것

    /// 화성의 가운데와 반지름.
    static func mars(width: Double) -> (x: Double, y: Double, r: Double) { (width - 74, 36, 15) }
    /// 편명 빛 글자의 가운데.
    static func flightGlowCenter(width: Double) -> CGPoint { CGPoint(x: width / 2 + 150, y: 112.5) }
    /// 비행기 이륙 활주 길이.
    static func takeoffRun(width: Double) -> Double { width + 260 }

    // MARK: 계산 도움

    static func ease(_ k: Double) -> Double { k < 0 ? 0 : k > 1 ? 1 : k * k * (3 - 2 * k) }
}
