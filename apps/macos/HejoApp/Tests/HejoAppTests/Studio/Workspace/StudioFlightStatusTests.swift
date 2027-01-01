import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioFlightStatusTests {
    typealias F = StudioFixture

    private func job(attention: String? = nil, question: Bool = false, finished: Bool = false,
                     phase: String = "execute", progress: String = "active", busy: Bool = false) throws -> StudioDevJob {
        let seed = F.leadJob("flight", attention: attention)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(seed)) as? [String: Any])
        fields["finished"] = finished
        fields["questions"] = question ? [F.question()] : []
        fields["busy"] = busy
        fields["state"] = busy ? "running" : "waiting"
        var flow = F.flowObject(status: progress == "no_push" ? "completed" : "active", detail: "지난 작업 완료")
        flow["mode"] = "federated"
        flow["phase"] = phase
        flow["progress"] = progress
        fields["flow"] = flow
        return try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test func statusMatrix() throws {
        // 서버의 단계와 대기 코드별 기대값. 화면의 이름표·막대 계산기를 재사용하지 않는다.
        typealias Step = StudioFlightDisplay.Step
        let stages: [String: (String, [Step])] = [
            "plan": ("계획", [.done, .now, .todo, .todo, .todo, .todo]),
            "execute": ("구현", [.done, .unknown, .now, .todo, .todo, .todo]),
            "review": ("검토", [.done, .unknown, .unknown, .now, .todo, .todo])
        ]
        let decisions = ["question": "질문 답변 필요", "start": "시작 선택 필요",
                         "review": "검토 선택 필요", "push": "푸시 승인 대기"]
        let unknown: [Step] = [.unknown, .unknown, .unknown, .unknown, .unknown, .unknown]
        let ended: [Step] = [.done, .unknown, .unknown, .unknown, .skipped, .skipped]
        let reviewed: [Step] = [.done, .unknown, .unknown, .done, .skipped, .skipped]
        let stale = DevLink(jobID: "flight", topicID: "topic", flight: "HJ042", title: "예시", lead: "dev",
                            stage: .done, status: .boarding)
        var cases = 0
        for attention in [nil, "question", "start", "review", "push"] as [String?] {
            for question in [false, true] {
                for finished in [false, true] {
                    for phase in ["plan", "execute", "review"] {
                        for progress in ["active", "no_push", "pushed", "done"] {
                            let job = try job(attention: attention, question: question, finished: finished,
                                              phase: phase, progress: progress)
                            for failed in [false, true] {
                                let display = StudioFlightDisplay(job: job, link: stale, loaded: true,
                                                                  failed: failed, timeline: [])
                                let status = display.status
                                let expected: (board: String, title: String, steps: [Step], now: String)
                                let phaseRow = try #require(stages[phase])
                                if failed {
                                    expected = ("—", "확인 중", unknown, "진행 상황을 확인할 수 없어요")
                                } else if let task = question ? "답 기다림" : attention.flatMap({ decisions[$0] }) {
                                    let active = !finished && progress == "active"
                                    expected = ("PAGING", active ? phaseRow.0 : "답 대기",
                                                active ? phaseRow.1 : unknown, task)
                                } else if finished {
                                    let steps = phase == "review" && progress == "no_push" ? reviewed : ended
                                    expected = ("DEPARTED", "완료", steps, "푸시 없이 완료됐어요")
                                } else if progress == "active" {
                                    expected = ("BOARDING", phaseRow.0, phaseRow.1, phaseRow.0)
                                } else {
                                    expected = ("—", "확인 중", unknown,
                                                progress == "pushed" ? "푸시 결과 확인 중" : "진행 상황 확인 중")
                                }
                                #expect(display.word == expected.board)
                                #expect(display.title == expected.title)
                                #expect(display.steps == expected.steps)
                                #expect(status.now == expected.now)
                                cases += 1
                                if failed {
                                    #expect(status.action == .unavailable && status.stage == nil)
                                } else if question {
                                    #expect(status.action == .questions)
                                } else if let attention {
                                    #expect(status.action == .decision(attention))
                                } else {
                                    #expect(status.action == (finished || progress == "active" ? .none : .checking))
                                    #expect(!status.now.contains("답변") && !status.now.contains("질문"))
                                }
                                if failed || !finished || question || attention != nil {
                                    #expect(!status.now.contains("완료") && !status.now.contains("반영됐"))
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(cases == 480)
    }

    @Test func staleTicketWaitsForResolution() throws {
        for attention in [DevAttention.start, .question, .review, .push] {
            let ticket = DevLink(jobID: "flight", topicID: "topic", flight: "HJ042", title: "예시",
                                 lead: "dev", attention: attention, stage: .build, status: .paging)
            let latest = F.leadJob("flight")
            let initial = StudioFlightStatus(job: latest, link: ticket, loaded: true, failed: false)
            #expect(initial.action == .checking)
            let repeated = StudioFlightStatus(job: latest, link: ticket, loaded: true, failed: false)
            #expect(repeated.action == .checking)
            let resolved = StudioFlightStatus(job: try job(), link: ticket, loaded: true, failed: false)
            #expect(resolved.action == (attention == .question ? .checking : .none))
            let pending = StudioFlightStatus(job: try job(question: true), link: ticket, loaded: true, failed: false)
            #expect(pending.action == .questions)
        }
    }

    @Test func resumedUntilNewAnswer() throws {
        // test_development_finish의 추가 지시 직후, 옛 waiting 반복, 새 답 도착 순서.
        let ended = try job(finished: true, progress: "no_push")
        let working = try job(progress: "no_push", busy: true)
        let waiting = try job(progress: "no_push")
        for job in [ended, working, waiting, waiting, waiting, ended] {
            let status = StudioFlightStatus(job: job, link: nil, loaded: true, failed: false)
            #expect(status.now.contains("완료") == job.finished)
            #expect((status.stage == .done) == job.finished)
            #expect(!status.now.contains("지난 작업"))
            let flow = try #require(job.flow)
            #expect(StudioFlowNames.stateLabel(flow, push: .none) == "완료 · 푸시 불필요")
        }
    }

    @Test func sessionOutranksOldIntake() throws {
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job())) as? [String: Any])
        fields["session"] = "example"
        fields["flow"] = nil
        fields["flow_note"] = "일반 채팅"
        fields["state"] = "running"
        fields["busy"] = true
        let current = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
        let ticket = DevLink(jobID: "flight", topicID: "topic", flight: "HJ042", title: "예시", lead: "dev", stage: .intake)
        let display = StudioFlightDisplay(job: current, link: ticket, loaded: true, failed: false, timeline: [])
        #expect(display.steps.first == .done)
        #expect(display.title == "진행 중")
    }

    @Test func probe() throws {
        for state in ["cancelled","failed","paused","waiting","running"] {
            var obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job())) as? [String:Any])
            obj["state"] = state
            obj["busy"] = state == "running"
            for flow in ["active","paused","error","missing"] {
                var f = obj["flow"] as? [String:Any]
                f?["status"] = flow
                obj["flow"] = flow == "missing" ? nil : f
                let j = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject:obj))
                let ticket = DevLink(jobID:"flight",topicID:"topic",flight:"HJ042",title:"예시",lead:"dev",stage:.build,status:state == "failed" ? .delayed : .boarding)
                let d = StudioFlightDisplay(job:j,link:ticket,loaded:true,failed:false,timeline:[])
                print("PROBE",state,flow,d.word,d.title,d.status.now)
            }
        }
        let j = try job(progress:"no_push",busy:true)
        for st in [DevStatus.boarding,.delayed,.boarding] {
            let ticket = DevLink(jobID:"flight",topicID:"topic",flight:"HJ042",title:"예시",lead:"dev",stage:.done,status:st)
            let d = StudioFlightDisplay(job:j,link:ticket,loaded:true,failed:false,timeline:[])
            print("PROBE resume",d.word,d.title,d.status.now,d.steps)
            #expect(d.status.held == (st == .delayed))
        }
    }
    @Test func boundaryProbe() throws {
        for name in ["reopened","pendingReview","lostReview","manual","old","failure","pushCheck","pause","cancel"] {
            var o = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job())) as? [String:Any])
            o["session"] = "example"
            o["state"] = ["reopened":"running","manual":"completed","failure":"failed","pause":"paused","cancel":"cancelled"][name] ?? "waiting"
            o["busy"] = name == "reopened"
            o["completed"] = name == "manual"
            o["capabilities"] = ["status","archive"]
            o["archived"] = false
            o["pushed"] = ["reopened","pendingReview"].contains(name)
            if name == "pendingReview" { o["attention"] = "review" }
            if ["lostReview","manual","old","cancel"].contains(name) { o["flow"] = nil }
            if ["reopened","pushCheck"].contains(name) {
                var f = o["flow"] as? [String:Any]
                f?["progress"] = "pushed"
                o["flow"] = f
            }
            let j = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject:o))
            let t = DevLink(jobID:"flight",topicID:"topic",flight:"HJ042",title:"예시",lead:"dev",attention:name == "lostReview" ? .review : nil,stage:name == "old" ? nil : .build,status:name == "lostReview" ? .paging : .boarding)
            let d = StudioFlightDisplay(job:j,link:t,loaded:true,failed:false,timeline:[])
            print("BOUNDARY", name, j.state, d.word, d.title, d.status.now, d.status.action)
            switch name {
            case "reopened": #expect(d.word == "BOARDING" && d.status.now == "진행 중")
            case "pendingReview": #expect(d.word == "PAGING" && d.status.action == .decision("review"))
            case "lostReview": #expect(d.status.action == .checking)
            case "manual": #expect(d.word == "DEPARTED" && d.title == "완료")
            case "failure", "pause", "cancel": #expect(d.word == "DELAYED" && d.status.stage == nil)
            case "pushCheck": #expect(d.status.now == "푸시 결과 확인 중")
            default: #expect(d.status.stage == nil)
            }
        }
    }

    @Test(arguments: ["question","review"]) func inFlightProbe(_ mode: String) async throws {
        let fake = FakeStudioSessionClient()
        var data = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(F.leadJob("flight", revision:1, session:"example", attention:mode))) as? [String:Any])
        if mode == "question" { data["questions"] = [F.question()] }
        let old = try JSONDecoder().decode(StudioDevJob.self,from: JSONSerialization.data(withJSONObject:data))
        let new = F.leadJob("flight", revision: 2, session:"example")
        await fake.setJobs([old])
        let w = StudioWorkspaceModel(client:fake)
        await w.configure(developer:"dev",server:"server-1")
        await w.select("flight")
        await fake.delayOne()
        let task = Task { await w.refreshStatus() }
        let started = await waitFor { await fake.reading() }
        try #require(started)
        await fake.scriptStatus("flight", .success(F.status(new)))
        await w.refreshStatus()
        print("RACE newer",mode,w.selectedJob?.revision as Any)
        await fake.releaseOne(old)
        await task.value
        let final = try #require(w.selectedJob)
        #expect(final == new)
        print("RACE after",mode,final.revision,StudioFlightStatus(job:final,link:nil,loaded:true,failed:false).action)
    }
}
