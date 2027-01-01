import HejoCore
import SwiftUI

/// 한 조회에서 다섯 표시를 정한다. 이전 실행의 pushed만으로는 이번 실행이 끝났는지 알 수 없다.
@MainActor
struct StudioFlightStatus {
    enum Action: Equatable {
        case unavailable, checking, questions, tab(StudioDevTab), decision(String), none
    }

    let action: Action
    let board: DevStatus?
    let title: String
    let now: String
    let stage: DevStage?
    let report: StudioReportContext
    var held: Bool { board == .delayed }

    private init(_ action: Action, _ board: DevStatus?, _ title: String, _ now: String,
                 stage: DevStage? = nil, report: StudioReportContext = .record) {
        self.action = action
        self.board = board
        self.title = title
        self.now = now
        self.stage = stage
        self.report = report
    }

    init(job: StudioDevJob, link: DevLink?, loaded: Bool, failed: Bool) {
        self = Self.resolve(job, ticket: link?.jobID == job.jobID ? link : nil, loaded: loaded, failed: failed)
    }

    private static func resolve(_ job: StudioDevJob, ticket: DevLink?, loaded: Bool, failed: Bool) -> Self {
        guard loaded, !failed else {
            return Self(.unavailable, nil, "확인 중", failed ? "진행 상황을 확인할 수 없어요" : "일지를 읽는 중이에요")
        }
        let flow = job.flow
        let oldEnd = flow?.status == "completed" || ["done", "pushed", "no_push"].contains(flow?.progress ?? "")
        let phase: DevStage?
        if oldEnd || (job.session != nil && flow == nil && job.flowNote == nil) || (flow != nil && flow?.status != "active") {
            phase = nil
        } else if let flow, flow.mode == "federated" {
            phase = ["plan": DevStage.plan, "execute": .build, "review": .review][flow.phase]
        } else if let reported = ticket?.reportedStage, reported != .done, reported != .landed,
                  reported != .intake || job.session == nil {
            phase = reported
        } else {
            phase = nil
        }

        // 질문과 탭의 실제 요청을 우선한다. 주기 감시가 저장한 탑승권으로 요청을 만들지 않는다.
        let decisionStage = job.finished ? nil : phase
        let title = decisionStage.map(DevPassPresentation.stageName) ?? "답 대기"
        if !job.questions.isEmpty {
            return Self(.questions, .paging, title, "답 기다림", stage: decisionStage)
        }
        if let tab = job.tabs?.first(where: { $0.pending > 0 }) {
            return Self(.tab(tab), .paging, title, "답 기다림", stage: decisionStage)
        }
        if let attention = job.attention {
            return Self(.decision(attention), .paging, title, StudioLeadNames.attention(attention) ?? "확인 필요",
                        stage: decisionStage, report: attention == "review" ? .standard : .record)
        }

        let checking = Self(.checking, nil, "확인 중", "진행 상황 확인 중")
        // 완료·취소만 서버가 대기 요청 관찰을 끝낸다. 일시정지·실패는 흐름을 다시 읽을 수 있다.
        // 질문 조회만 실패해도 서버는 정상 흐름과 빈 질문 목록을 함께 보낸다.
        let unresolved = ticket?.attention == .question ||
            (ticket?.attention != nil && flow == nil && job.flowNote == nil)
        let action: Action = unresolved ? .checking : .none
        let paused = Self(action, .delayed, "일시정지", "일시정지된 작업이에요.", report: .historical)
        let failure = Self(action, .delayed, "실패", "작업이 실패했어요.", report: .historical)
        switch job.state {
        case "cancelled":
            return Self(.none, .delayed, "취소", "취소된 작업이에요.", report: .historical)
        case "paused": return paused
        case "failed": return failure
        case "completed":
            // 계약 6절. 완료한 작업의 원격 확인과 손으로 완료한 작업을 구분한다.
            if job.pushed {
                return Self(.none, .departed, "반영", "원격 저장소에 반영됐어요", stage: .landed, report: .historical)
            }
            return Self(.none, .departed, "완료", "완료", stage: .done, report: .historical)
        case "running", "queued", "waiting": break
        default: return checking
        }

        let running = job.state == "running" || job.state == "queued" || job.busy
        if !running && job.finished {
            return Self(.none, .departed, "완료", "푸시 없이 완료됐어요", stage: .done, report: .historical)
        }
        if let ticket, ticket.hold != nil || ticket.status == .delayed {
            let reason = ticket.hold.flatMap { DevRoomWindow.holdText[$0] } ?? DevRoomWindow.unknownHold
            return Self(action, .delayed, phase.map(DevPassPresentation.stageName) ?? "멈춤", reason, stage: phase)
        }
        // 흐름과 대기 질문은 따로 읽는다. 누락을 해소하는 것은 기존 주기 조회뿐이다.
        if unresolved || (!running && (flow?.status == "needs_input" || flow?.awaitsStart == true)) {
            return checking
        }
        if running {
            let name = phase.map(DevPassPresentation.stageName) ?? "진행 중"
            let unclear = flow?.status == "needs_input" || (flow == nil && job.session != nil && job.flowNote == nil)
            return Self(unclear ? .checking : .none, .boarding, name, name, stage: phase)
        }
        if flow?.status == "paused" { return paused }
        if flow?.status == "error" { return failure }
        if job.isCheckingPush || (flow?.progress == "pushed" && !job.pushed) {
            return Self(.checking, nil, "확인 중", "푸시 결과 확인 중")
        }
        if oldEnd || (job.session != nil && flow == nil && job.flowNote == nil) { return checking }
        guard let phase else { return checking }
        let name = DevPassPresentation.stageName(phase)
        return Self(.none, .boarding, name, name, stage: phase)
    }

    func passed(job: StudioDevJob, timeline: [StudioDevTimelineItem]) -> Set<DevStage> {
        guard action != .unavailable else { return [] }
        var passed = Set<DevStage>()
        if job.session != nil || (stage != nil && stage != .intake) { passed.insert(.intake) }
        if job.flow?.planReview?.outcome == "passed" { passed.insert(.plan) }
        for item in timeline where item.kind == "card" && item.card?.kind == "report" {
            switch item.card?.data["status"]?.stringValue {
            case "plan": passed.insert(.plan)
            case "result": passed.insert(.build)
            default: break
            }
        }
        if board == .departed, job.flow?.phase == "review", job.flow?.status == "completed" {
            passed.insert(.review)
        }
        if stage == .landed { passed.insert(.push) }
        if let stage { passed.remove(stage) }
        return passed
    }
}

/// 개발 대화 뒷면의 탑승권과 일지에 같은 조회 결과를 전달한다.
struct StudioFlightScope: ViewModifier {
    let workspace: StudioWorkspaceModel?
    let link: DevLink?

    func body(content: Content) -> some View {
        content.environment(\.flightDisplay, display)
    }

    private var display: StudioFlightDisplay? {
        guard let workspace, let link, let job = workspace.flightJob(for: link) else { return nil }
        return StudioFlightDisplay(job: job, link: link, loaded: workspace.hasReadTimeline,
                                   failed: workspace.statusError != nil, timeline: workspace.timeline)
    }
}

private struct FlightDisplayKey: EnvironmentKey {
    static let defaultValue: StudioFlightDisplay? = nil
}

extension EnvironmentValues {
    var flightDisplay: StudioFlightDisplay? {
        get { self[FlightDisplayKey.self] }
        set { self[FlightDisplayKey.self] = newValue }
    }
}

@MainActor
struct StudioFlightDisplay {
    typealias Step = DevPassPresentation.Segment
    let status: StudioFlightStatus
    var board: DevStatus? { status.board }
    var title: String { status.title }
    let steps: [Step]
    var word: String { board.map(DevPassPresentation.statusWord) ?? "—" }

    init(job: StudioDevJob, link: DevLink?, loaded: Bool, failed: Bool, timeline: [StudioDevTimelineItem]) {
        let state = StudioFlightStatus(job: job, link: link, loaded: loaded, failed: failed)
        status = state
        let stages = DevStage.allCases
        let passed = state.passed(job: job, timeline: timeline)
        let current = state.stage.flatMap { stages.firstIndex(of: $0) }
        steps = stages.enumerated().map { index, step in
            if index == current { return .now }
            if passed.contains(step) { return .done }
            if state.stage == .done && (step == .push || step == .landed) { return .skipped }
            if let current, index > current { return .todo }
            return .unknown
        }
    }

    func stepLabel(_ index: Int) -> String {
        let name = DevPassPresentation.stageName(DevStage.allCases[index])
        switch steps[index] {
        case .now: return "현재 단계 " + name
        case .done: return "지난 단계 " + name
        case .unknown: return name + " 모름"
        case .skipped: return name + " 해당 없음"
        case .todo: return name
        }
    }

    func ticketLabel(_ link: DevLink) -> String {
        let labels = steps.indices.map { stepLabel($0) }.joined(separator: ", ")
        return "개발 탑승권 \(link.flight), \(link.title), \(word), \(title), \(labels)"
    }
}

/// 근거 없는 칸은 두 줄 모두 같은 점선으로 표시한다.
struct FlightUnknownLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }

    static var dash: StrokeStyle { StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1, 4]) }
}
