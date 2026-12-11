// 무빙워크 계산의 상수(확률·속도·거리·시간)를 한곳에 모은다. 값은 시안(people-mock.html)과 같다. 단위는 시안 단위·초.
import CoreGraphics

enum BeltTuning {
    // MARK: 움직임

    /// 벨트가 흐르는 속도(초당). 서 있는 사람·휴대폰 보는 사람·이야기하는 사람은 벨트와 같이 간다.
    static let beltSpeed: CGFloat = 10
    static let walkSpeed: CGFloat = 21
    static let runSpeed: CGFloat = 40

    static func speed(_ act: PersonAct) -> CGFloat {
        switch act {
        case .stand, .phone, .chat: beltSpeed
        case .walk: walkSpeed
        case .run: runSpeed
        }
    }

    /// 사람이 도는 길이 = 보이는 길이 + 이 여유(벨트 아래 끝을 지나 위로 다시 나온다).
    static let spanMargin: CGFloat = 26
    /// 걷는 사람·뛰는 사람이 앞을 보고 미리 비키는 거리.
    static let walkReach: CGFloat = 11
    static let runReach: CGFloat = 20
    /// 앞사람과 이만큼 옆으로 떨어져 있지 않으면 비킨다.
    static let avoidWidth: CGFloat = 7.5
    /// 벨트 안에서 비킬 수 있는 왼쪽·오른쪽 한계(x).
    static let laneMin: CGFloat = 5
    static let laneMax: CGFloat = 23
    /// 비키는 움직임의 빠르기(걷기·뛰기).
    static let walkSteer: Double = 5
    static let runSteer: Double = 9
    /// 뛰는 사람이 다 못 피하고 스치는 거리(앞·옆), 그때 밀리는 거리와 느낌표가 떠 있는 시간.
    static let brushAhead: CGFloat = 3.2
    static let brushSide: CGFloat = 5.2
    static let brushPush: CGFloat = 2.6
    static let brushWow: Double = 1.1
    /// 몸이 겹친다고 보는 옆 거리와 앞뒤 거리. 걷는 사람·뛰는 사람은 이보다 가까이 앞사람을 지나가지 않는다
    /// (걷는 사람은 뒤에서 기다리고, 뛰는 사람은 앞사람을 옆으로 밀어 낸다).
    static let bodyWidth: CGFloat = 3.5
    static let bodyDepth: CGFloat = 2.5
    /// 밀려난 사람이 벗어나지 않는 벨트 안쪽 범위(x).
    static let shoveMin: CGFloat = 3
    static let shoveMax: CGFloat = 25
    /// 밀림·느낌표가 줄어드는 정도(1초 뒤 남는 비율).
    static let pushDecay: Double = 0.04

    // MARK: 구성

    /// 사람마다 고르는 하는 일(시안의 `ACTS`, 같은 확률을 위해 겹친 항목 포함).
    static let acts: [PersonAct] = [.stand, .walk, .phone, .chat, .run, .stand, .walk, .phone]
    /// 이야기 중·뛰는 사람을 뺀 승객 가운데 공항 직원의 비율.
    static let staffShare = 0.36
    static let kidShare = 0.16
    static let elderShare = 0.30
    static let suitShare = 0.44
    static let capShare = 0.58
    static let kidScale: CGFloat = 0.68
    static let longHairShare = 0.4
    static let skirtShare = 0.25
    /// 어른 크기 범위(0.92…1.08).
    static let sizeBase: CGFloat = 0.92
    static let sizeRange: CGFloat = 0.16
    /// 재미있는 캐릭터의 최소 크기.
    static let funMinimumSize: CGFloat = 0.95
    /// 이야기하는 두 사람의 자리(x)와 앞뒤 간격.
    static let chatLeftX: CGFloat = 10.5
    static let chatRightX: CGFloat = 17.5
    static let chatGap: CGFloat = 0.6

    // MARK: 추격과 검거

    /// 넘어지는 추격의 비율(넘어지면 잡힌다).
    static let fallChance = 0.3
    /// 넘어지지 않는 추격 가운데 특공대가 더 빨라 잡히는 비율(0.3 + 0.7 × 4/7 = 0.7).
    static let fastSquadChance = 4.0 / 7.0
    /// 특공대 기준 달리기 속도와 빠를 때·느릴 때의 차이, 뒤 대원일수록 줄어드는 속도.
    static let squadRun: CGFloat = 46
    static let squadFaster: CGFloat = 15
    static let squadSlower: CGFloat = 9
    static let squadStagger: CGFloat = 1.2
    /// 대원이 처음 나타나는 거리(캐릭터 뒤)와 대원마다 더 뒤로 물러서는 거리.
    static let squadStartGap: CGFloat = 16
    static let squadStartStep: CGFloat = 3
    /// 맨 앞 대원이 캐릭터의 이만큼 뒤에 오면 잡는다.
    static let catchReach: CGFloat = 4.5
    /// 대원 자리(캐릭터 기준 옆·앞뒤), 나오는 차례대로.
    static let squadSlots: [CGPoint] = [CGPoint(x: -6.6, y: 0.8), CGPoint(x: 6.6, y: 0.8), CGPoint(x: -5, y: -6), CGPoint(x: 5, y: -6), CGPoint(x: 0, y: -10)]
    static let squadMinimum = 2
    static let squadExtra = 4
    /// 넘어지는 시각(추격 시작부터 0.12~0.52초).
    static let fallAtBase = 0.12
    static let fallAtRange = 0.4
    /// 누워 있는 시간, 다 눕기까지의 시간, 일어나기 시작하는 시각.
    static let fallDuration = 2.0
    static let fallDown = 0.22
    static let fallRise = 1.7
    /// 잡히는 추격의 검거 목표 지점(길이의 10~95%), 거기까지 달리는 거리, 앞이 모자랄 때의 시작 지점(5%).
    static let catchTargetLow = 0.10
    static let catchTargetRange = 0.85
    static let fallRunDistance: CGFloat = 36
    static let catchRunDistance: CGFloat = 50
    static let earliestStart = 0.05
    /// 놓치는 추격의 시작 지점(길이의 5~85%).
    static let escapeStartLow = 0.05
    static let escapeStartRange = 0.8
    /// 시작 지점에서 이만큼 안에 있을 때 추격을 시작한다.
    static let triggerWindow: CGFloat = 14
    /// 잡힌 뒤 서 있는 시간(그 뒤 끌려간다).
    static let holdDuration = 1.0
    /// 놓친 대원이 걸어 나가는 속도와 벨트 밖으로 나간 것으로 보는 여유.
    static let leaveSpeed: CGFloat = 21
    static let leaveMargin: CGFloat = 8
    /// 특공대 가까이에서 비키는 거리(앞뒤·옆)와 비키는 폭.
    static let sideStepRange: CGFloat = 9
    static let sideStepWidth: CGFloat = 7
    static let sideStepPush: CGFloat = 4.5

    // MARK: 둘레 반응·말풍선

    /// 캐릭터가 이만큼 가까이 지나가면 놀란다. 검거 때는 이 범위 안 사람들이 놀란다.
    static let passReaction: CGFloat = 15
    static let arrestReaction: CGFloat = 32
    static let reactionTime = 1.3
    static let passCooldownBase = 5.0
    static let passCooldownRange = 3.0
    static let arrestCooldown = 5.0
    static let fallCryTime = 1.5
    static let passWords = ["헉!", "와!", "뭐야?", "!?", "우와!"]
    static let arrestWords = ["잡혔다!", "헉!", "어머!", "우와!"]
    static let fallWord = "으악!"
    /// 놀라 폴짝 뛰는 높이와 오르는 시간.
    static let hopHeight: CGFloat = 1.7
    static let hopRise = 0.32
    /// 넘어질 때 먼지가 보이는 시간.
    static let dustTime = 0.5
    /// 그릴 때 발밑 기준점을 위로 올리는 양(시안의 `y - 4`).
    static let footLift: CGFloat = 4

    // MARK: 시간

    /// 처음 장면을 자연스럽게 만들려고 미리 돌리는 시간.
    static let warmUp = 12.0
    static let warmUpStep = 1.0 / 30
    /// 한 번에 받는 시간의 상한(멈췄다 다시 돌 때 크게 뛰지 않게)과 계산 한 걸음의 최대 길이.
    static let maximumFrame = 0.1
    static let maximumStep = 1.0 / 30
}
