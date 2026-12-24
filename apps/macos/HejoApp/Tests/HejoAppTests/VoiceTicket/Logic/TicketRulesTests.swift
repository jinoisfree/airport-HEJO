import HejoCore
import Testing
@testable import HejoApp

private func entry(_ state: WaitingState, delivery: String? = "dlv_1", stopped: Bool = false) -> WaitingOn {
    WaitingOn(delegationID: "hdg_1", profile: "bob", topicID: "top_bob", state: state, deliveryID: delivery, stopped: stopped)
}

private func approval(_ delivery: String = "dlv_1") -> Pending {
    .approval(ApprovalPending(
        id: "pnd_a_\(delivery)", projectID: "prj_1", topicID: "top_bob", flightCode: "HJ001", profile: "bob",
        deliveryID: delivery, command: "", description: "", createdAt: "2026-01-01T00:00:00Z"))
}

private func question(_ delivery: String = "dlv_1") -> Pending {
    .question(QuestionPending(
        id: "pnd_q_\(delivery)", projectID: "prj_1", topicID: "top_bob", flightCode: "HJ001", profile: "bob",
        deliveryID: delivery, questions: [], createdAt: "2026-01-01T00:00:00Z"))
}

@Suite struct TicketPhaseRuleTests {
    @Test func noEntryMeansNoTicket() {
        #expect(TicketRules.phase(entry: nil, pending: []) == nil)
        #expect(TicketRules.phase(entry: nil, pending: [approval()]) == nil)
    }

    @Test(arguments: [
        (WaitingState.working, false, TicketPhase.working), (.reporting, false, .arrived),
        (.reporting, true, .stopped), (.failed, false, .failed),
    ])
    func stateDecidesWhenNothingIsPending(state: WaitingState, stopped: Bool, expected: TicketPhase) {
        #expect(TicketRules.phase(entry: entry(state, stopped: stopped), pending: []) == expected)
        // 예전 서버의 항목에는 전달 번호가 없다. 같은 직원의 대기가 있어도 짝짓지 않는다.
        #expect(TicketRules.phase(entry: entry(state, delivery: nil, stopped: stopped), pending: [approval(), question()]) == expected)
        // 같은 직원이 하는 다른 일의 대기다.
        #expect(TicketRules.phase(entry: entry(state, stopped: stopped), pending: [approval("dlv_2")]) == expected)
    }

    @Test(arguments: [(WaitingState.working, false), (.reporting, false), (.reporting, true)])
    func pendingWinsOverEverythingButFailure(state: WaitingState, stopped: Bool) {
        let entry = entry(state, stopped: stopped)
        #expect(TicketRules.phase(entry: entry, pending: [approval()]) == .asking(question: false))
        #expect(TicketRules.phase(entry: entry, pending: [question()]) == .asking(question: true))
    }

    @Test func failureWinsOverPending() {
        #expect(TicketRules.phase(entry: entry(.failed), pending: [approval()]) == .failed)
    }

    @Test func theFirstPendingOfTheSameDeliveryDecidesTheWords() {
        let working = entry(.working)
        #expect(TicketRules.phase(entry: working, pending: [question("dlv_2"), approval(), question()]) == .asking(question: false))
        #expect(TicketRules.phase(entry: working, pending: [approval("dlv_2"), question(), approval()]) == .asking(question: true))
    }
}

@Suite struct TicketFrontTests {
    private func front(_ phases: [TicketPhase?], turn: Int = 0) -> Int? {
        let holders = phases.enumerated().map { index, phase in
            TicketHolder(
                link: DelegationLink(
                    id: "hdg_\(index)", role: "sent", profile: "p\(index)", projectID: "prj_1", topicID: "top_\(index)",
                    flightCode: "HJ00\(index)", title: ""),
                phase: phase)
        }
        return TicketRules.front(holders, turn: turn)
    }

    @Test(arguments: [[], [nil], [nil, nil, nil]] as [[TicketPhase?]])
    func nobodyToShow(phases: [TicketPhase?]) {
        #expect(front(phases) == nil)
    }

    @Test(arguments: [1, 2, 3, 5])
    func workersTakeTurnsInOrder(count: Int) {
        let phases = [TicketPhase?](repeating: .working, count: count)
        #expect((0..<count * 2).map { front(phases, turn: $0) } == (0..<count * 2).map { $0 % count })
        #expect(front(phases, turn: -1) == count - 1)
    }

    @Test func finishedMembersAreSkippedInTurns() {
        let phases: [TicketPhase?] = [nil, .working, nil, .working, .working]
        #expect((0..<4).map { front(phases, turn: $0) } == [1, 3, 4, 1])
    }

    @Test(arguments: [
        ([.stopped, .arrived, .failed, .asking(question: false), .working], 3),
        ([.working, .stopped, .arrived, .failed], 3),
        ([.working, .stopped, .arrived], 2),
        ([.working, .stopped], 1),
        ([nil, .working, .arrived], 2),
        ([nil, .stopped, nil], 1),
        // 급한 정도가 같으면 맡긴 순서다. 허락과 질문은 같다.
        ([.working, .asking(question: true), .asking(question: false)], 1),
        ([.working, .failed, .arrived, .failed, nil], 1),
    ] as [([TicketPhase?], Int)])
    func theMostUrgentStaysInFront(phases: [TicketPhase?], expected: Int) {
        for turn in 0..<5 { #expect(front(phases, turn: turn) == expected) }
    }
}

@Suite struct TicketSpeechTests {
    private func line(_ name: String, _ kind: ActivityKind = .tool, showsTools: Bool = true) -> String {
        let activity = Activity(
            id: "act_1", kind: kind, name: name, label: name, context: "비밀 검색어", state: .running, startedAt: "2026-01-01T00:00:00Z")
        return TicketSpeech.line(phase: .working, activity: activity, showsTools: showsTools)
    }

    @Test(arguments: [
        ("web_search", ActivityKind.tool, "웹에서 찾고 있어요"), ("web_extract", .tool, "웹페이지 읽고 있어요"),
        ("read_file", .tool, "파일 살펴보고 있어요"), ("search_files", .tool, "파일 찾고 있어요"),
        ("write_file", .tool, "파일 쓰고 있어요"), ("patch", .tool, "파일 고치고 있어요"),
        ("terminal", .tool, "명령 실행하고 있어요"), ("execute_code", .tool, "코드 돌려 보고 있어요"),
        ("delegate_task", .tool, "일을 나눠 맡기고 있어요"), ("skill_view", .skill, "스킬 읽고 있어요"),
        ("skills_list", .skill, "스킬 확인하고 있어요"), ("skill_manage", .skill, "스킬 확인하고 있어요"),
        ("browser_navigate", .tool, "도구 쓰고 있어요"), ("", .tool, "도구 쓰고 있어요"),
        ("thinking", .thinking, "일하고 있어요"),
    ])
    func everyStepHasItsWords(name: String, kind: ActivityKind, expected: String) {
        #expect(line(name, kind) == expected)
        #expect(line(name, kind, showsTools: false) == "일하고 있어요")
    }

    @Test(arguments: [
        (TicketPhase.working, "일하고 있어요"), (.asking(question: false), "이거 해도 될까요?"),
        (.asking(question: true), "여쭤볼 게 있어요"), (.arrived, "다 했어요, 결과 보세요"),
        (.failed, "앗, 여기서 막혔어요"), (.stopped, "여기서 멈췄어요"),
    ])
    func everyPhaseHasItsWords(phase: TicketPhase, expected: String) {
        for showsTools in [true, false] {
            #expect(TicketSpeech.line(phase: phase, activity: nil, showsTools: showsTools) == expected)
        }
    }
}
