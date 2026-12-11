// 활주로 장면 하나: 명령을 정하는 `RunwayDirector`와 장면을 계산하는 엔진을 함께 들고, 화면의 시계로 한 걸음씩 돌린다.
// 모델이 들고 있으므로(관찰하지 않음) 화면이 다시 만들어져도 장면이 이어진다.
import CoreGraphics
import Foundation
import HejoCore

/// 장면 계산의 모양. 실제는 `RunwayEngine`이고 시험은 단계를 직접 정하는 가짜를 넣는다.
protocol RunwaySceneEngine {
    var scene: RunwayScene { get }
    /// 지금 맡은 주제(평소면 `nil`).
    var topicID: String? { get }
    mutating func apply(_ command: RunwayCommand)
    mutating func resize(width: CGFloat)
    mutating func step(dt: Double, reduceMotion: Bool)
}

extension RunwayEngine: RunwaySceneEngine {}

@MainActor
final class RunwayStage {
    /// 한 걸음의 최대 길이(초). 창이 가려졌다 다시 보이거나 프레임이 밀려도 장면이 한꺼번에 건너뛰지 않는다.
    static let maximumStep: Double = 0.1
    /// 기억하는 명령 수의 상한(시험·진단용 기록).
    static let commandLogLimit = 64

    private(set) var director = RunwayDirector()
    /// 장면 계산. 처음 쓸 때 만든다(실제 엔진은 만들 때 평소 장면을 미리 돌려 두므로, 활주로를 보이지 않는 모델은 그 값을 치르지 않는다).
    private var engine: any RunwaySceneEngine {
        if built == nil { built = makeEngine() }
        return built!
    }
    private var built: (any RunwaySceneEngine)?
    private let makeEngine: () -> any RunwaySceneEngine
    /// 엔진에 준 명령(오래된 것부터, 최근 `commandLogLimit`개).
    private(set) var commandLog: [RunwayCommand] = []
    /// 엔진을 돌린 걸음 수.
    private(set) var stepCount = 0
    private var lastFrame: Date?

    init(engine: any RunwaySceneEngine) {
        built = engine
        makeEngine = { engine }
    }

    /// 실제 장면 계산(씨앗은 실행마다 다르다).
    init() {
        let seed = UInt32.random(in: 1...UInt32.max)
        makeEngine = { RunwayEngine(seed: seed, width: RunwayMetrics.referenceWidth) }
    }

    var scene: RunwayScene { engine.scene }
    /// 엔진이 맡은 주제.
    var engineTopicID: String? { engine.topicID }
    /// 장면이 평소 상태이고 맡은 주제가 없다(새 주제를 맡을 수 있다).
    var sceneIdle: Bool { engine.topicID == nil && engine.scene.phase == .idle }

    // MARK: 입력(모델이 부른다)

    func topicUpdated(_ topic: Topic, takeoff: Bool) {
        send(director.topicUpdated(topic, takeoff: takeoff, sceneIdle: sceneIdle))
    }

    func projectDeleted(_ projectID: String) {
        send(director.projectDeleted(projectID))
    }

    func snapshot(_ topics: [Topic]) {
        send(director.snapshot(topics))
    }

    func topicsToVerify(listed: Set<String>) -> [String] {
        director.topicsToVerify(listed: listed)
    }

    func verified(topicID: String, _ result: RunwayDirector.Lookup) {
        send(director.verified(topicID: topicID, result))
    }

    // MARK: 시계(화면이 부른다)

    /// 화면의 한 프레임. 보이지 않으면 걸음을 세지 않고 시계만 놓는다(다시 보일 때 밀린 시간을 한꺼번에 돌리지 않는다).
    func advance(to date: Date, width: CGFloat, visible: Bool, reduceMotion: Bool) {
        guard visible else {
            lastFrame = nil
            return
        }
        if width > 0, width != engine.scene.width { resize(width: width) }
        let dt = lastFrame.map { min(Self.maximumStep, max(0, date.timeIntervalSince($0))) } ?? 0
        lastFrame = date
        step(dt: dt, reduceMotion: reduceMotion)
    }

    /// 엔진을 한 걸음 돌린다. 장면이 평소로 돌아왔으면 맡은 주제를 내려놓는다.
    func step(dt: Double, reduceMotion: Bool) {
        mutateEngine { $0.step(dt: dt, reduceMotion: reduceMotion) }
        stepCount += 1
        if sceneIdle, director.claim != nil { director.sceneSettled() }
    }

    func resize(width: CGFloat) {
        mutateEngine { $0.resize(width: width) }
    }

    private func send(_ command: RunwayCommand?) {
        guard let command else { return }
        mutateEngine { $0.apply(command) }
        commandLog.append(command)
        if commandLog.count > Self.commandLogLimit { commandLog.removeFirst(commandLog.count - Self.commandLogLimit) }
    }

    /// 엔진을 제자리에서 바꾼다(복사본을 만들지 않는다).
    private func mutateEngine(_ body: (inout any RunwaySceneEngine) -> Void) {
        if built == nil { built = makeEngine() }
        body(&built!)
    }
}
