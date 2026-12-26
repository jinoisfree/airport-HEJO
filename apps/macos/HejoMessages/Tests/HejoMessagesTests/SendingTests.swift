import Foundation
import os
import Testing
@testable import HejoMessagesKit

/// 실제로 보내지 않는다. 보내는 부분을 바꿔 엔진의 오류 모양(엔진 문서 `docs/rpc.md`)만 흉내 낸다.
@Suite("보내기")
struct SendingTests {
    let fixture: Fixture

    init() throws { fixture = try Fixture() }

    private static func failure(_ disposition: String, _ detail: String = "") -> [String: Any] {
        ["code": disposition == "not_started" ? -32603 : -32001, "message": "",
         "data": ["disposition": disposition, "transport": "applescript", "operation": "send", "detail": detail]]
    }

    @Test("대화와 번호로 보낸다")
    func sends() throws {
        let sent = OSAllocatedUnfairLock<[String]>(initialState: [])
        let helper = fixture.helper { params, _ in
            let target = params["chat_id"].map { "\($0)" } ?? params["to"] as? String ?? ""
            let line = "\(target) \(params["text"] ?? "") \(params["transport"] ?? "") \(params["region"] ?? "")"
            sent.withLock { $0.append(line) }
            return nil
        }
        #expect(try helper.call("send", ["chat_id": 1, "text": "안녕"]).result?["sent"] as? Bool == true)
        #expect(try helper.call("send", ["to": "010-0000-0002", "text": "안녕"]).result?["sent"] as? Bool == true)
        #expect(try helper.call("send", ["to": "user@example.com", "text": "안녕"]).result?["sent"] as? Bool == true)
        #expect(sent.withLock { $0 } == [
            "1 안녕 applescript KR", "+821000000002 안녕 applescript KR", "user@example.com 안녕 applescript KR",
        ])
    }

    @Test("인자가 틀리거나 없는 대화면 보내는 부분을 부르지 않는다")
    func refusesBeforeSending() throws {
        let helper = fixture.helper()
        #expect(try helper.call("send", ["chat_id": 99, "text": "안녕"]).code == "not_found")
        let wrong: [[String: Any]] = [
            ["chat_id": 1], ["chat_id": 1, "text": " \n"], ["text": "안녕"], ["to": "홍길동", "text": "안녕"],
            ["to": "any;-;+821000000000", "text": "안녕"], ["chat_id": 1, "to": "010-0000-0000", "text": "안녕"],
        ]
        for params in wrong {
            let reply = try helper.call("send", params)
            #expect(reply.code == "bad_request")
            #expect(reply.error?["maybe_sent"] == nil)
        }
    }

    @Test("나갔는지 모르는 실패만 maybe_sent다")
    func maybeSent() throws {
        let cases: [([String: Any], String, Bool)] = [
            (Self.failure("may_have_completed"), "failed", true),
            (Self.failure("still_in_flight"), "failed", true),
            (Self.failure("새로 생긴 값"), "failed", true),
            ([:], "failed", true),  // 엔진이 답하지 않음
            (["code": -32603, "data": "까닭 모름"], "failed", true),
            (Self.failure("not_started", "Messages automation failed with AppleScript error -1728."), "failed", false),
            (["code": -32602, "data": "invalid"], "failed", false),
            (["code": -32002, "data": ["retryable": true]], "failed", false),
            (Self.failure("not_started", "Messages automation failed with AppleScript error -1743."), "no_automation", false),
        ]
        for (failure, code, maybeSent) in cases {
            let shared = try JSONSerialization.data(withJSONObject: failure)
            let helper = fixture.helper { _, _ in
                (try? JSONSerialization.jsonObject(with: shared)) as? [String: Any]
            }
            let reply = try helper.call("send", ["chat_id": 1, "text": "안녕"])
            #expect(reply.code == code)
            #expect(reply.error?["maybe_sent"] as? Bool ?? false == maybeSent)
        }
    }

    @Test("한 번에 하나씩 보낸다")
    func oneAtATime() throws {
        let counter = Counter()
        let helper = fixture.helper { _, _ in
            counter.enter()
            usleep(20_000)
            counter.leave()
            return nil
        }
        DispatchQueue.concurrentPerform(iterations: 6) { _ in _ = try? helper.call("send", ["chat_id": 1, "text": "안녕"]) }
        #expect(counter.total == 6)
        #expect(counter.most == 1)
    }

    /// 진짜 엔진에 붙여 오류 모양을 확인한다. 없는 대화라 메시지 앱을 부르기 전에 거절된다.
    @Test("엔진의 거절은 보내지 않은 것으로 읽는다")
    func engineRefusal() throws {
        let failure = try #require(Sender.messagesApp(
            ["chat_id": 99, "text": "안녕", "region": "KR", "transport": "applescript"], fixture.databasePath))
        #expect(failure["code"] as? Int == -32602)
        #expect(Sender.helperError(failure) == HelperError(code: .failed, maybeSent: false))
    }
}
