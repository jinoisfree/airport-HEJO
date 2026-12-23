import HejoCore
import Testing
@testable import HejoApp

@Suite struct TopicWaitingTests {
    private func topic(
        _ status: TopicStatus = .departed, waiting: [WaitingOn] = [], link: DevLink? = nil,
        archived: Bool = false, pendingCount: Int = 0, lastMessageAt: String? = "2026-01-02T00:00:00Z"
    ) -> Topic {
        Topic(
            id: "topic_a", projectID: "p1", title: "주제", flightNo: 1, flightCode: "HJ001", status: status,
            archived: archived, pendingCount: pendingCount, createdAt: "2026-01-01T00:00:00Z",
            updatedAt: "2026-01-03T00:00:00Z", lastMessageAt: lastMessageAt, devLink: link, waitingOn: waiting)
    }

    private func waiting(_ states: WaitingState...) -> [WaitingOn] {
        states.enumerated().map { index, state in
            WaitingOn(delegationID: "hdg_\(index + 1)", profile: "crew\(index + 1)", topicID: "topic_\(index + 1)", state: state)
        }
    }

    private func link(_ status: DevStatus = .boarding, attention: DevAttention? = nil, lead: String = "lead") -> DevLink {
        DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ042", title: "개발", lead: lead,
                attention: attention, stage: .build, status: status)
    }

    private func phase(_ topic: Topic, hasPending: Bool = false) -> WaitingInput.Phase {
        TopicWaiting.input(for: topic, hasPending: hasPending, answerSeq: 0).phase
    }

    // MARK: 직접 하는 일

    @Test func directWorkFollowsTheTopicStatus() {
        #expect(phase(topic(.boarding)) == .working)
        #expect(phase(topic(.delayed)) == .failed)
        #expect(phase(topic(.departed)) == .none)
    }

    /// 대기 항목이 주제 상태보다 먼저 와도 글자판이 넘어갈 때까지 비행기 색은 그대로다.
    @Test func aPendingItemMeansAskingOnceTheWordSaysSo() {
        for status in [TopicStatus.holding, .paging] { #expect(phase(topic(status), hasPending: true) == .asking) }
        for status in [TopicStatus.boarding, .delayed, .departed] {
            #expect(phase(topic(status), hasPending: true) == phase(topic(status)))
        }
    }

    /// 고객 카드만 기다리는 줄은 여러 날 남으므로 비행기가 없다.
    @Test func aCustomerCardWaitHasNoFlight() {
        let input = TopicWaiting.input(for: topic(.holding), hasPending: false, answerSeq: 3)
        #expect(input.phase == .none)
        #expect(input.key.isEmpty)
        #expect(!input.settled)
        #expect(TopicWaiting.status(for: topic(.holding), hasPending: false) == .holding)
    }

    /// 답하면 대기 항목이 먼저 사라지고 주제 상태는 조금 뒤에 온다. 그 사이에도 같은 비행이다.
    @Test func answeringDoesNotInterruptTheFlight() {
        var tracker = WaitingFlightTracker()
        func feed(_ topic: Topic, hasPending: Bool, at now: Double) {
            tracker.update(TopicWaiting.input(for: topic, hasPending: hasPending, answerSeq: 0), visible: true, now: now)
        }
        feed(topic(.boarding), hasPending: false, at: 100)
        let craft = tracker.playing?.craft
        // 일하는 중에 글이 더 오면 새로 시작하는 비행의 값은 달라진다. 하던 비행은 그대로여야 한다.
        for second in 10..<20 {
            let at = "2026-01-02T00:00:\(second)Z"
            feed(topic(.paging, pendingCount: 1, lastMessageAt: at), hasPending: true, at: 110)
            feed(topic(.paging, pendingCount: 1, lastMessageAt: at), hasPending: false, at: 111)
            #expect(tracker.playing?.scene == .asking)
            feed(topic(.boarding, lastMessageAt: at), hasPending: false, at: 111.1)
            #expect(tracker.playing?.scene == .working)
            #expect(tracker.playing?.craft == craft)
        }
    }

    // MARK: 맡긴 일

    @Test func delegatedPhaseIsTheWorstStateFirst() {
        let cases: [([WaitingState], WaitingInput.Phase)] = [
            ([.working], .working), ([.reporting], .reporting), ([.failed], .failed),
            ([.reporting, .working], .working), ([.reporting, .reporting], .reporting),
            ([.working, .failed], .failed), ([.reporting, .failed], .failed),
        ]
        for (states, expected) in cases {
            let waiting = states.enumerated().map {
                WaitingOn(delegationID: "hdg_\($0.offset)", profile: "crew", topicID: "t", state: $0.element)
            }
            // 보고가 도는 동안의 BOARDING과 헤드 자신의 옛 DELAYED는 장면을 바꾸지 않는다.
            for status in [TopicStatus.departed, .boarding, .delayed] {
                #expect(phase(topic(status, waiting: waiting)) == expected, "\(states) \(status)")
            }
            for status in [TopicStatus.holding, .paging] {
                #expect(phase(topic(status, waiting: waiting)) == .asking, "\(states) \(status)")
            }
            #expect(phase(topic(waiting: waiting), hasPending: true) == .asking)
        }
    }

    @Test func developmentPhases() {
        #expect(phase(topic(link: link())) == .working)
        #expect(phase(topic(link: link(.delayed))) == .failed)
        #expect(phase(topic(link: link(.paging, attention: .start))) == .asking)
        #expect(phase(topic(link: link(.delayed, attention: .question))) == .asking)
        #expect(phase(topic(link: link()), hasPending: true) == .asking)
        #expect(phase(topic(link: link(.departed))) == .none)
    }

    // MARK: 종류와 비행기를 고르는 값

    @Test func kindAndKeyFollowTheOrder() {
        func input(_ topic: Topic) -> WaitingInput { TopicWaiting.input(for: topic, hasPending: false, answerSeq: 9) }

        let both = input(topic(.boarding, waiting: waiting(.working, .reporting), link: link()))
        #expect(both.kind == .delegation)
        #expect(both.key == "hdg_1")
        #expect(both.answerSeq == 9)

        let development = input(topic(.boarding, link: link()))
        #expect(development.kind == .development)
        #expect(development.key == "job_1")

        // 반영된 짝은 더 이상 맡긴 일이 아니다.
        let direct = input(topic(.boarding, link: link(.departed)))
        #expect(direct.kind == .direct)
        #expect(direct.key == "topic_a#2026-01-02T00:00:00Z")
        #expect(input(topic(.boarding, lastMessageAt: nil)).key == "topic_a#2026-01-01T00:00:00Z")
    }

    @Test func settledMeansTheWorkReallyEnded() {
        func input(_ topic: Topic) -> WaitingInput { TopicWaiting.input(for: topic, hasPending: false, answerSeq: 0) }

        #expect(input(topic(.departed)).settled)
        #expect(!input(topic(.boarding)).settled)
        #expect(!input(topic(.delayed)).settled)
        #expect(!input(topic(.departed, archived: true)).settled)
        // 개발이 도는 동안은 주제 자신이 DEPARTED여도 끝난 것이 아니다.
        #expect(!input(topic(.departed, link: link())).settled)
        let applied = input(topic(.departed, link: link(.departed)))
        #expect(applied.settled)
        #expect(applied.kind == .development)
        #expect(applied.key.isEmpty)
    }

    @Test func onlyAnAppliedDevelopmentLands() {
        for (end, lands) in [(topic(link: link(.departed)), true), (topic(), false)] {
            var tracker = WaitingFlightTracker()
            tracker.update(TopicWaiting.input(for: topic(link: link()), hasPending: false, answerSeq: 0), visible: true, now: 100)
            tracker.update(TopicWaiting.input(for: end, hasPending: false, answerSeq: 0), visible: true, now: 110)
            #expect((tracker.playing?.scene == .landing) == lands)
        }
    }

    // MARK: 상태 단어

    @Test func pendingItemsOverrideTheWordOnlyForDelegatedWork() {
        #expect(TopicWaiting.status(for: topic(waiting: waiting(.working)), hasPending: true) == .paging)
        #expect(TopicWaiting.status(for: topic(waiting: waiting(.failed)), hasPending: true) == .paging)
        #expect(TopicWaiting.status(for: topic(link: link()), hasPending: true) == .paging)
        #expect(TopicWaiting.status(for: topic(waiting: waiting(.working)), hasPending: false) == .boarding)
        #expect(TopicWaiting.status(for: topic(waiting: waiting(.failed)), hasPending: false) == .delayed)
        for status in TopicStatus.allCases {
            #expect(TopicWaiting.status(for: topic(status), hasPending: true) == status)
            #expect(TopicWaiting.status(for: topic(status, waiting: waiting(.working), archived: true), hasPending: true) == status)
        }
    }

    /// 모든 조합에서 장면의 색과 글자판의 색이 같다.
    @Test func sceneAndWordNeverDisagree() {
        let waitings = [
            [], waiting(.working), waiting(.reporting), waiting(.failed),
            waiting(.working, .failed), waiting(.reporting, .working), waiting(.reporting, .reporting),
        ]
        let links: [DevLink?] = [
            nil, link(), link(.paging), link(.delayed), link(.departed), link(.boarding, attention: .review),
            link(.delayed, attention: .push), link(.departed, attention: .other),
        ]
        for status in TopicStatus.allCases {
            for waiting in waitings {
                for link in links {
                    for hasPending in [false, true] {
                        let topic = topic(status, waiting: waiting, link: link)
                        let word = TopicWaiting.status(for: topic, hasPending: hasPending)
                        let phase = phase(topic, hasPending: hasPending)
                        switch phase {
                        case .working, .reporting: #expect(word == .boarding, "\(topic)")
                        case .asking: #expect(word.needsUserAnswer, "\(topic)")
                        case .failed: #expect(word == .delayed, "\(topic)")
                        // 비행기가 없는 줄은 끝났거나 고객 카드만 기다린다.
                        case .none: #expect(word == .departed || word == .holding || word == .paging, "\(topic)")
                        }
                    }
                }
            }
        }
    }

    @Test func archivedTopicsNeverFly() {
        for status in TopicStatus.allCases {
            let archived = topic(status, waiting: waiting(.working, .failed), link: link(attention: .start), archived: true)
            let input = TopicWaiting.input(for: archived, hasPending: true, answerSeq: 2)
            #expect(input.phase == .none)
            #expect(input.key.isEmpty)
            #expect(TopicWaiting.profiles(for: archived).isEmpty)
        }
    }

    // MARK: 맡은 직원

    @Test func profilesKeepTheOrderWithoutRepeats() {
        let items = ["sora", "atlas", "sora"].enumerated().map {
            WaitingOn(delegationID: "hdg_\($0.offset)", profile: $0.element, topicID: "t", state: .working)
        }
        #expect(TopicWaiting.profiles(for: topic(waiting: items)) == ["sora", "atlas"])
        #expect(TopicWaiting.profiles(for: topic(waiting: items, link: link(lead: "mina"))) == ["sora", "atlas", "mina"])
        #expect(TopicWaiting.profiles(for: topic(waiting: items, link: link(lead: "atlas"))) == ["sora", "atlas"])
        #expect(TopicWaiting.profiles(for: topic(waiting: items, link: link(.departed, lead: "mina"))) == ["sora", "atlas"])
        #expect(TopicWaiting.profiles(for: topic(link: link(.delayed, lead: "mina"))) == ["mina"])
        #expect(TopicWaiting.profiles(for: topic(link: link(.departed, lead: "mina"))).isEmpty)
        #expect(TopicWaiting.profiles(for: topic(.boarding)).isEmpty)
    }
}
