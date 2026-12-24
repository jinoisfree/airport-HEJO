import Foundation

/// 주제 줄의 비행기가 보는 값. HejoCore와 앱 모델을 모른다(만드는 곳은 `TopicWaiting`).
struct WaitingInput: Equatable, Sendable {
    /// 누가 하는 일인가. 직접, 헤드가 맡긴 일, 개발실에 맡긴 일.
    enum Kind: Equatable, Sendable { case direct, delegation, development }
    /// `reporting`은 맡은 직원의 일이 끝나 헤드가 정리하는 중이다(모습은 `working`과 같다).
    enum Phase: Equatable, Sendable { case none, working, asking, reporting, failed }

    /// 비행기를 고르는 값(위임 id, 개발 작업 id, 직접 하는 일은 주제 id와 마지막 글 시각). `phase`가 `.none`이면 빈 글자다.
    var key: String
    var kind: Kind
    var phase: Phase
    /// 일이 제대로 끝난 상태인가(직접·맡긴 일은 보관되지 않은 DEPARTED, 개발은 반영됨).
    var settled: Bool
    /// 그 주제에서 끝난 답의 마지막 순번(없으면 0). 답이 실제로 왔는지를 가린다.
    var answerSeq: Int
    /// 그 주제에서 가장 나중에 끝난 직원 글이 답인가. 중단·실패한 글이면 거짓이다.
    var endedWithAnswer: Bool

    init(
        key: String = "", kind: Kind = .direct, phase: Phase = .none, settled: Bool = false, answerSeq: Int = 0,
        endedWithAnswer: Bool = true
    ) {
        self.key = key
        self.kind = kind
        self.phase = phase
        self.settled = settled
        self.answerSeq = answerSeq
        self.endedWithAnswer = endedWithAnswer
    }
}

/// 비행기 종류. 순서가 고르는 값의 나머지(0·1·2)와 같다.
enum FlightCraft: Int, CaseIterable, Sendable { case liner, jet, sst }

/// 그릴 장면. 색도 이 값으로 정한다: 초록, 호박, 파랑, 빨강.
enum WaitingScene: Equatable, CaseIterable, Sendable { case working, asking, landing, failed }

/// 지금 그릴 비행. `startedAt`은 그 장면이 시작된 때(`Date.timeIntervalSinceReferenceDate`)다.
struct WaitingFlightPlaying: Equatable, Sendable {
    var scene: WaitingScene
    var craft: FlightCraft
    var startedAt: TimeInterval
}

/// 장면 길이(초). 그림과 전환이 같은 값을 쓴다.
enum WaitingFlightTiming {
    /// 착륙이 시작되고 글자판을 넘기는 때.
    static let landingFlip: TimeInterval = 1.5
    /// 착륙한 비행기가 사라지고 장면이 끝나는 때.
    static let landingEnd: TimeInterval = 3.2
    /// 실패 장면에서 고장 나는 때.
    static let failureBreak: TimeInterval = 1.2
    /// 실패 장면에서 글자판을 넘기는 때(돌아서는 때).
    static let failureFlip: TimeInterval = 1.9
    /// 되돌아와 멈추고 경고등이 켜지는 때.
    static let failureParked: TimeInterval = 4.5
    /// 한 번만 보이는 실패 장면이 끝나는 때.
    static let failureEnd: TimeInterval = 7.5
    /// 기다림이 사라졌다가 이 안에 돌아오면 끝난 것으로 보지 않는다.
    static let reappearGrace: TimeInterval = 0.3
}
