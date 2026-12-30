// 활주로 장면 하나: 명령을 정하는 `RunwayDirector`와 장면을 계산하는 엔진을 함께 들고, 화면의 시계로 한 걸음씩 돌린다.
// 모델이 들고 있으므로(관찰하지 않음) 화면이 다시 만들어져도 장면이 이어진다.
// 창이 보이지 않으면 걸음이 멈추므로, 연달아 오래 보이지 않으면 화면 갱신과 무관한 시계로 쉬는 상태에 들어간다.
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
    /// 장면을 곧바로 평소 상태로 둔다(이륙을 만들지 않는다).
    mutating func rest()
}

extension RunwayEngine: RunwaySceneEngine {}

/// 쉬는 상태로 넘어갈 때를 재는 시계. 화면 갱신(걸음)과 무관하게 시간만으로 울린다. 시험은 손으로 돌리는 시계를 넣는다.
@MainActor
protocol RunwayRestClock {
    /// `seconds`초 뒤에 `fire`를 한 번 부른다. 돌려준 동작을 부르면 취소된다.
    func schedule(after seconds: Double, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void
}

/// 실제 시계(`Task.sleep`).
struct TaskRestClock: RunwayRestClock {
    func schedule(after seconds: Double, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            fire()
        }
        return { task.cancel() }
    }
}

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
    private let restClock: any RunwayRestClock
    /// 창이 보이는지(화면이 알려 준다). 알려 주기 전에는 보이지 않는 것으로 본다.
    private(set) var windowVisible = false
    /// 걸어 둔 쉬기 시계의 취소 동작(창이 보이면 `nil`).
    private var cancelRest: (@MainActor () -> Void)?

    init(engine: any RunwaySceneEngine, restClock: any RunwayRestClock = TaskRestClock()) {
        built = engine
        makeEngine = { engine }
        self.restClock = restClock
        scheduleRest()
    }

    /// 실제 장면 계산(씨앗은 실행마다 다르다).
    init(restClock: any RunwayRestClock = TaskRestClock()) {
        let seed = UInt32.random(in: 1...UInt32.max)
        makeEngine = { RunwayEngine(seed: seed, width: RunwayMetrics.referenceWidth) }
        self.restClock = restClock
        scheduleRest()
    }

    var scene: RunwayScene { engine.scene }
    /// 엔진이 맡은 주제.
    var engineTopicID: String? { engine.topicID }
    /// 장면이 평소 상태이고 맡은 주제가 없다(새 주제를 맡을 수 있다).
    var sceneIdle: Bool { engine.topicID == nil && engine.scene.phase == .idle }
    /// 쉬는 상태다.
    var resting: Bool { director.resting }

    // MARK: 입력(모델이 부른다)

    func topicUpdated(_ topic: Topic, takeoff: Bool) {
        send(director.topicUpdated(topic, takeoff: takeoff, sceneIdle: sceneIdle))
    }

    func topicDeleted(_ id: String) {
        send(director.topicDeleted(id))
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

    func beginVerification(_ topics: [String]) -> Int {
        director.beginVerification(topics)
    }

    func isCurrentVerification(_ round: Int) -> Bool {
        director.isCurrentVerification(round)
    }

    func verified(topicID: String, round: Int, _ result: RunwayDirector.Lookup) {
        send(director.verified(topicID: topicID, round: round, result))
    }

    // MARK: 창(화면이 부른다)

    /// 창이 보이는지가 바뀌었다. 보이지 않게 되면 쉬기 시계를 걸고, 보이면 시계를 거두고 쉬는 상태에서 나온다.
    func windowVisibilityChanged(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        if visible {
            cancelRest?()
            cancelRest = nil
            director.wake()
        } else {
            lastFrame = nil
            scheduleRest()
        }
    }

    private func scheduleRest() {
        cancelRest?()
        cancelRest = restClock.schedule(after: RunwayTuning.restAfterHidden) { [weak self] in
            guard let self, !self.windowVisible else { return }
            self.cancelRest = nil
            self.rest()
        }
    }

    /// 쉬는 상태로 들어간다: 맡은 장면을 놓고(이륙 신호를 받은 장면도 그 자리에서 끝낸다) 장면을 곧바로 평소로 둔다.
    private func rest() {
        director.rest()
        if built != nil { mutateEngine { $0.rest() } }
        lastFrame = nil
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
