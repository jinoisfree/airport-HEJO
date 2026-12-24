// 헤드가 맡기고 기다리는 직원(`Topic.waiting_on`): 읽기·다시 내보내기, 상태 단어, 목록 필터(계약 5절 WaitingOn, 6절 `filter`, 8절).
import Foundation
import Testing
@testable import HejoCore

@Suite("기다리는 직원(waiting_on)")
struct WaitingOnTests {
    private func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }

    /// `waitingOn`은 `waiting_on` 값의 JSON 글자. `nil`이면 키가 없다(기다림 없음, 예전 서버).
    private func decodeTopic(waitingOn: String?) throws -> Topic {
        let json = """
        {"id":"topic_1","project_id":"proj_1","title":"주제","flight_no":7,"flight_code":"HJ007","status":"DEPARTED",
         "archived":false,"agents":["default"],"default_recipient":null,"pending_count":0,
         "created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","last_message_at":null,
         "origin":null,"dev_link":null\(waitingOn.map { ",\"waiting_on\":" + $0 } ?? "")}
        """
        return try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
    }

    private func itemJSON(_ id: String, state: String) -> String {
        #"{"delegation_id":"\#(id)","profile":"mira","topic_id":"topic_2","state":"\#(state)"}"#
    }

    private func waiting(_ states: WaitingState...) -> [WaitingOn] {
        states.enumerated().map { WaitingOn(delegationID: "dlg_\($0)", profile: "mira", topicID: "topic_2", state: $1) }
    }

    private func link(_ status: DevStatus, _ attention: DevAttention? = nil) -> DevLink {
        DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead", attention: attention, status: status)
    }

    private func topic(_ status: TopicStatus, archived: Bool = false, devLink: DevLink? = nil, waitingOn: [WaitingOn] = []) -> Topic {
        Topic(id: "topic_1", projectID: "proj_1", title: "주제", flightNo: 7, flightCode: "HJ007", status: status, archived: archived,
              createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z", devLink: devLink, waitingOn: waitingOn)
    }

    // MARK: - 읽기와 다시 내보내기

    @Test("키가 없거나 null·빈 배열이면 빈 목록이고, 다시 내보낼 때 키를 생략한다", arguments: [nil, "null", "[]"])
    func emptyWaiting(_ json: String?) throws {
        let topic = try decodeTopic(waitingOn: json)
        #expect(topic.waitingOn.isEmpty && !topic.hasOpenWork && !topic.isDelegating)
        guard case .object(let object) = try encodedJSON(topic) else { Issue.record("객체가 아니다"); return }
        #expect(object["waiting_on"] == nil)
        #expect(object["dev_link"] == .null, "다른 빈 값은 null로 남는다")
    }

    @Test("받은 순서와 네 값을 그대로 읽고, 다시 내보내면 같은 JSON이다")
    func roundTrip() throws {
        let json = "[\(itemJSON("dlg_b", state: "working")),\(itemJSON("dlg_a", state: "reporting")),\(itemJSON("dlg_c", state: "failed"))]"
        let topic = try decodeTopic(waitingOn: json)
        #expect(topic.waitingOn == [
            WaitingOn(delegationID: "dlg_b", profile: "mira", topicID: "topic_2", state: .working),
            WaitingOn(delegationID: "dlg_a", profile: "mira", topicID: "topic_2", state: .reporting),
            WaitingOn(delegationID: "dlg_c", profile: "mira", topicID: "topic_2", state: .failed),
        ])
        let encoded = try encodedJSON(topic)
        #expect(try encoded["waiting_on"] == JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
        #expect(try decode(Topic.self, encoded) == topic)
    }

    @Test("모르는 state는 working으로 읽는다")
    func unknownState() throws {
        let topic = try decodeTopic(waitingOn: "[\(itemJSON("dlg_0", state: "future"))]")
        #expect(topic.waitingOn == waiting(.working))
    }

    @Test("읽지 못한 항목만 버리고 나머지는 순서대로 남긴다", arguments: [
        #"{"delegation_id":"dlg_x","topic_id":"topic_2","state":"working"}"#,  // profile 없음
        #"{"delegation_id":1,"profile":"mira","topic_id":"topic_2","state":"working"}"#,
        #"{"delegation_id":"dlg_x","profile":"mira","topic_id":"topic_2"}"#,  // state 없음
        "null", "3", #""dlg_x""#, "[]", "{}",
    ])
    func brokenItemIsDropped(_ broken: String) throws {
        let topic = try decodeTopic(waitingOn: "[\(itemJSON("dlg_1", state: "working")),\(broken),\(itemJSON("dlg_2", state: "failed"))]")
        #expect(topic.waitingOn.map(\.delegationID) == ["dlg_1", "dlg_2"])
        #expect(topic.waitingOn.map(\.state) == [.working, .failed])
    }

    @Test("배열이 아니어도 주제 읽기는 성공하고 빈 목록이다", arguments: ["{}", "3", #""working""#, "true"])
    func notAnArray(_ json: String) throws {
        let topic = try decodeTopic(waitingOn: json)
        #expect(topic.id == "topic_1" && topic.waitingOn.isEmpty)
    }

    @Test("전달 번호와 멈춤은 없어도 읽고, 없거나 거짓이면 다시 내보낼 때 키를 생략한다", arguments: [
        ("", nil, false, []),
        (#","delivery_id":"dlv_1""#, "dlv_1", false, ["delivery_id"]),
        (#","stopped":true"#, nil, true, ["stopped"]),
        (#","delivery_id":"dlv_1","stopped":true"#, "dlv_1", true, ["delivery_id", "stopped"]),
        (#","delivery_id":null,"stopped":false"#, nil, false, []),
    ] as [(String, String?, Bool, Set<String>)])
    func deliveryAndStopped(_ extra: String, _ deliveryID: String?, _ stopped: Bool, _ keys: Set<String>) throws {
        let topic = try decodeTopic(waitingOn: "[\(itemJSON("dlg_1", state: "reporting").dropLast())\(extra)}]")
        let item = try #require(topic.waitingOn.first)
        #expect(item == WaitingOn(
            delegationID: "dlg_1", profile: "mira", topicID: "topic_2", state: .reporting, deliveryID: deliveryID, stopped: stopped))
        guard case .object(let object) = try encodedJSON(item) else { Issue.record("객체가 아니다"); return }
        #expect(Set(object.keys) == keys.union(["delegation_id", "profile", "topic_id", "state"]))
        #expect(try decode(WaitingOn.self, .object(object)) == item)
    }

    @Test("계약 예시 topics-get-waiting·event-topic-updated-waiting의 waiting_on을 읽는다")
    func contractExamples() throws {
        let fromGet = try decode(Topic.self, ExampleFiles.load("plugin", "topics-get-waiting.json").response)
        #expect(fromGet.waitingOn == [
            WaitingOn(delegationID: "dlg_example_1", profile: "mira", topicID: "topic_example_1", state: .working, deliveryID: "dlv_example_wait_t0"),
            WaitingOn(
                delegationID: "dlg_example_2", profile: "atlas", topicID: "topic_example_33", state: .reporting,
                deliveryID: "dlv_example_wait_t1", stopped: true),
        ])
        let data = try #require(try ExampleFiles.load("plugin", "event-topic-updated-waiting.json").object["data"])
        let event = try decode(TopicUpdatedData.self, data)
        #expect(event.reason == .status && event.previousStatus == event.topic.status && !event.takeoff)
        #expect(event.topic.waitingOn == [
            WaitingOn(delegationID: "dlg_example_1", profile: "mira", topicID: "topic_example_1", state: .working, deliveryID: "dlv_example_wait_t0"),
        ])
        for topic in [fromGet, event.topic] {
            #expect(topic.isDelegating && topic.boardStatus == .boarding)
        }
        #expect(try decode(Topic.self, ExampleFiles.load("plugin", "topics-get-ok.json").response).waitingOn.isEmpty)
    }

    // MARK: - 상태 단어

    @Test("boardStatus: 결정 대기 > 내 답 필요 > 실패 > 작업 중 > status(계약 8절의 순서)")
    func boardStatusTable() {
        // 주제 자신의 status. 아래 줄들은 이 순서대로 그려질 단어다.
        let own: [TopicStatus] = [.holding, .paging, .boarding, .departed, .delayed]
        let paging: [TopicStatus] = [.paging, .paging, .paging, .paging, .paging]
        let working: [TopicStatus] = [.holding, .paging, .boarding, .boarding, .boarding]
        let failed: [TopicStatus] = [.holding, .paging, .delayed, .delayed, .delayed]
        // (기다리는 직원, 개발 짝, 그려질 단어)
        let table: [([WaitingOn], DevLink?, [TopicStatus])] = [
            ([], nil, own),
            ([], link(.departed), own),
            ([], link(.boarding), working),
            ([], link(.paging), working),
            ([], link(.delayed), failed),
            ([], link(.paging, .start), paging),
            ([], link(.delayed, .other), paging),
            (waiting(.working), nil, working),
            (waiting(.working), link(.departed), working),
            (waiting(.working), link(.boarding), working),
            (waiting(.working), link(.delayed), failed),
            (waiting(.working), link(.paging, .review), paging),
            (waiting(.reporting), nil, working),
            (waiting(.reporting), link(.departed), working),
            (waiting(.reporting), link(.boarding), working),
            (waiting(.reporting), link(.delayed), failed),
            (waiting(.reporting), link(.paging, .push), paging),
            (waiting(.failed), nil, failed),
            (waiting(.failed), link(.departed), failed),
            (waiting(.failed), link(.boarding), failed),
            (waiting(.failed), link(.delayed), failed),
            (waiting(.failed), link(.paging, .question), paging),
            (waiting(.working, .reporting), nil, working),
            (waiting(.working, .failed), nil, failed),
            (waiting(.working, .failed), link(.boarding, .start), paging),
        ]
        for (waitingOn, devLink, expected) in table {
            let row = "기다림 \(waitingOn.map(\.state)), 짝 \(String(describing: devLink?.status)), 결정 \(String(describing: devLink?.attention))"
            #expect(own.map { topic($0, devLink: devLink, waitingOn: waitingOn).boardStatus } == expected, "\(row)")
            #expect(own.map { topic($0, archived: true, devLink: devLink, waitingOn: waitingOn).boardStatus } == own, "보관, \(row)")
        }
    }

    // MARK: - 맡긴 일과 필터

    @Test("맡긴 일이 있는지는 보관 여부와 무관하고, 기다리는 중으로 보이는 것은 보관되지 않은 주제뿐이다")
    func openWorkAndDelegating() {
        let table: [([WaitingOn], DevLink?, Bool)] = [
            ([], nil, false), ([], link(.departed), false),
            ([], link(.boarding), true), ([], link(.paging), true), ([], link(.delayed), true),
            (waiting(.working), nil, true), (waiting(.reporting), nil, true), (waiting(.failed), nil, true),
            (waiting(.working), link(.departed), true),
        ]
        for (waitingOn, devLink, open) in table {
            let shown = topic(.departed, devLink: devLink, waitingOn: waitingOn)
            let archived = topic(.departed, archived: true, devLink: devLink, waitingOn: waitingOn)
            #expect(shown.hasOpenWork == open && shown.isDelegating == open)
            #expect(archived.hasOpenWork == open && !archived.isDelegating)
        }
    }

    @Test("필터: 기다리는 직원이 있으면 상태와 보관 여부에 상관없이 ACTIVE이고 DONE이 아니다", arguments: [false, true])
    func filterIncludesWaiting(_ archived: Bool) {
        for state in WaitingState.allCases {
            for status in TopicStatus.allCases {
                let waitingTopic = topic(status, archived: archived, waitingOn: waiting(state))
                #expect(TopicFilter.allCases.filter { $0.includes(waitingTopic) } == [.all, .active], "\(status), \(state)")
            }
        }
        #expect(TopicFilter.allCases.filter { $0.includes(topic(.departed, archived: archived)) } == [.all, .done])
        // 개발은 반영됐어도 기다리는 직원이 남아 있으면 ACTIVE다.
        let both = topic(.departed, archived: archived, devLink: link(.departed), waitingOn: waiting(.reporting))
        #expect(TopicFilter.allCases.filter { $0.includes(both) } == [.all, .active])
    }
}
