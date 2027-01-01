import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// docs/changes/dev-log/status-cases.md의 기대표. 서버 응답과 화면을 만드는 코드를 기대값에 쓰지 않는다.
@MainActor
struct StudioFlightStateTableTests {
    private struct Expected {
        let word: String
        let title: String
        let now: String
        let stage: DevStage?
        let action: StudioFlightStatus.Action
        let report: StudioReportContext

        init(_ word: String, _ title: String, _ now: String, _ stage: DevStage? = nil,
             action: StudioFlightStatus.Action = .none, report: StudioReportContext = .historical) {
            self.word = word
            self.title = title
            self.now = now
            self.stage = stage
            self.action = action
            self.report = report
        }
    }

    @Test func ticketReviewWithoutFlow() throws {
        let seed = StudioFixture.leadJob("table", session: "example")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(seed)) as? [String: Any])
        let ticket = DevLink(jobID: "table", topicID: "topic", flight: "HJ042", title: "예시",
                             lead: "dev", attention: .review, stage: .review, status: .paging)
        let checking = Expected("—", "확인 중", "진행 상황 확인 중", action: .checking, report: .record)
        let cases = [
            "queued": checking, "running": checking, "waiting": checking, "unknown": checking,
            "paused": Expected("DELAYED", "일시정지", "일시정지된 작업이에요.", action: .checking),
            "failed": Expected("DELAYED", "실패", "작업이 실패했어요.", action: .checking),
            "completed": Expected("DEPARTED", "완료", "완료", .done),
            "cancelled": Expected("DELAYED", "취소", "취소된 작업이에요.")
        ]
        for (state, expected) in cases {
            fields["state"] = state
            fields["flow"] = nil
            fields["completed"] = state == "completed"
            let job = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
            let display = StudioFlightDisplay(job: job, link: ticket, loaded: true, failed: false, timeline: [])
            #expect(display.status.action == expected.action, "state=\(state)")
            #expect(display.word == expected.word && display.title == expected.title)
            #expect(display.status.now == expected.now && display.status.stage == expected.stage)
            #expect(display.status.report == expected.report)
            if state == "paused" || state == "failed" {
                fields["flow"] = StudioFixture.flowObject()
                let resolved = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
                #expect(StudioFlightStatus(job: resolved, link: ticket, loaded: true, failed: false).action == .none)
            }
        }
    }

    @Test func serverCombinations() throws {
        let base = StudioFixture.leadJob("table", session: "example")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        let stopped = [
            "cancelled": Expected("DELAYED", "취소", "취소된 작업이에요."),
            "paused": Expected("DELAYED", "일시정지", "일시정지된 작업이에요."),
            "failed": Expected("DELAYED", "실패", "작업이 실패했어요.")
        ]
        let complete = Expected("DEPARTED", "완료", "완료", .done)
        let finished = Expected("DEPARTED", "완료", "푸시 없이 완료됐어요", .done)
        let landed = Expected("DEPARTED", "반영", "원격 저장소에 반영됐어요", .landed)
        let checking = Expected("—", "확인 중", "진행 상황 확인 중", action: .checking, report: .record)
        let ongoing = Expected("BOARDING", "진행 중", "진행 중", report: .record)
        let building = Expected("BOARDING", "구현", "구현", .build, report: .record)
        let waiting = [
            "active": building, "paused": stopped["paused"]!, "error": stopped["failed"]!,
            "needs_input": checking, "missing": checking, "completed": checking
        ]
        var count = 0
        for state in ["queued", "running", "waiting", "paused", "completed", "cancelled", "failed", "unknown"] {
            let working = state == "queued" || state == "running"
            fields["state"] = state
            fields["busy"] = working
            fields["completed"] = state == "completed"
            for flow in ["active", "paused", "error", "needs_input", "completed", "missing"] {
                for noPush in (flow == "missing" ? [false] : [false, true]) {
                    var raw = StudioFixture.flowObject(status: flow)
                    raw["mode"] = "federated"
                    raw["phase"] = "execute"
                    raw["progress"] = noPush ? "no_push" : "active"
                    fields["flow"] = flow == "missing" ? nil : raw
                    for pushed in [false, true] {
                        fields["pushed"] = pushed
                        for ended in [false, true] {
                            fields["finished"] = ended
                            for request in ["none", "question", "review"] {
                                fields["questions"] = request == "question" ? [StudioFixture.question()] : []
                                fields["attention"] = request == "review" ? "review" : nil
                                let job = try JSONDecoder().decode(StudioDevJob.self,
                                    from: JSONSerialization.data(withJSONObject: fields))
                                let expected: Expected
                                if request != "none" {
                                    let stage: DevStage? = !ended && !noPush && flow == "active" ? .build : nil
                                    let title = stage == nil ? "답 대기" : "구현"
                                    expected = request == "question"
                                        ? Expected("PAGING", title, "답 기다림", stage, action: .questions, report: .record)
                                        : Expected("PAGING", title, "검토 선택 필요", stage,
                                                   action: .decision("review"), report: .standard)
                                } else if let stop = stopped[state] { expected = stop }
                                else if state == "completed" { expected = pushed ? landed : complete }
                                else if working && (flow == "missing" || flow == "needs_input") {
                                    expected = Expected("BOARDING", "진행 중", "진행 중", action: .checking, report: .record)
                                } else if working { expected = flow == "active" && !noPush ? building : ongoing }
                                else if state == "unknown" { expected = checking }
                                else if ended { expected = finished }
                                else if noPush && flow == "active" { expected = checking }
                                else { expected = try #require(waiting[flow]) }

                                let display = StudioFlightDisplay(job: job, link: nil, loaded: true, failed: false, timeline: [])
                                let status = display.status
                                let match = display.word == expected.word && display.title == expected.title &&
                                    status.action == expected.action && status.now == expected.now &&
                                    status.stage == expected.stage && status.report == expected.report &&
                                    display.steps[0] == .done && display.steps.filter { $0 == .now }.count ==
                                    (expected.stage == .build || expected.stage == .landed ? 1 : 0)
                                #expect(match, "\(state) \(flow) pushed=\(pushed) finished=\(ended) noPush=\(noPush) \(request) → \(status)")
                                count += 1
                            }
                        }
                    }
                }
            }
        }
        #expect(count == 1056)
    }
}
