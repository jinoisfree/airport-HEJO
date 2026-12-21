import Foundation
import Testing
@testable import HejoCore

/// 능동 헤드 1차(V7.8): `HeadProactive`, `Memory.remind_at`, 먼저 말 걸기·다시 볼 날짜 요청 본문.
@Suite("능동 헤드 모델과 요청 본문")
struct HeadProactiveModelTests {
    private func proactiveJSON(hold: String) -> String {
        #"{"revision":1,"enabled":true,"daily_limit":5,"quiet_start":"23:00","quiet_end":"07:30","sent_today":2,"hold":\#(hold)}"#
    }

    private func object(_ data: Data) throws -> [String: JSONValue] {
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            Issue.record("객체가 아님")
            return [:]
        }
        return o
    }

    private func memoryJSON(remind: String?) -> String {
        let tail = remind.map { #","remind_at":"\#($0)""# } ?? ""
        return #"{"id":"mem_example_9","kind":"record","line":"구매","body":"샀다","keywords":["구매"],"project_id":null,"#
            + #""topic_id":"topic_example_5","sensitive":false,"status":"active","valid_from":null,"valid_to":null,"#
            + #""superseded_by":null,"user_confirmed":true,"use_count":0,"last_used_at":null,"version":1,"gen":1,"#
            + #""created_at":"2026-01-01T00:05:20Z","updated_at":"2026-01-02T09:30:00Z"\#(tail)}"#
    }

    private func client(_ server: MockServer) -> PluginClient {
        PluginClient(baseURL: URL(string: "https://example.com")!,
                     credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    // MARK: HeadProactive

    @Test func decodesProactiveFields() throws {
        let p = try JSONDecoder().decode(HeadProactive.self, from: Data(proactiveJSON(hold: "null").utf8))
        #expect(p == HeadProactive(revision: 1, enabled: true, dailyLimit: 5, quietStart: "23:00", quietEnd: "07:30",
                                   sentToday: 2, hold: nil))
        #expect(!p.isHeld)
    }

    @Test(arguments: ["guard_unavailable", "retry_wait", "future_reason"])
    func decodesHoldAsText(_ reason: String) throws {
        let p = try JSONDecoder().decode(HeadProactive.self, from: Data(proactiveJSON(hold: "\"\(reason)\"").utf8))
        #expect(p.hold == reason && p.isHeld)
        let again = try object(JSONEncoder().encode(p))
        #expect(again["hold"] == .string(reason))
    }

    @Test func encodesNilHoldAsNull() throws {
        let p = HeadProactive(revision: 0, enabled: true, dailyLimit: 3, quietStart: "22:00", quietEnd: "08:00")
        let o = try object(JSONEncoder().encode(p))
        #expect(o["hold"] == .null)
        #expect(Set(o.keys) == ["revision", "enabled", "daily_limit", "quiet_start", "quiet_end", "sent_today", "hold"])
        #expect(o["daily_limit"] == .number(3) && o["quiet_end"] == .string("08:00") && o["sent_today"] == .number(0))
    }

    // MARK: Memory.remind_at

    @Test func memoryRemindAtRoundTrip() throws {
        let without = try JSONDecoder().decode(Memory.self, from: Data(memoryJSON(remind: nil).utf8))
        #expect(without.remindAt == nil && without.kind == "record")
        #expect(try object(JSONEncoder().encode(without))["remind_at"] == nil)
        #expect(try object(JSONEncoder().encode(without)) == object(Data(memoryJSON(remind: nil).utf8)))

        let with = try JSONDecoder().decode(Memory.self, from: Data(memoryJSON(remind: "2026-01-09T00:00:00Z").utf8))
        #expect(with.remindAt == "2026-01-09T00:00:00Z")
        let o = try object(JSONEncoder().encode(with))
        #expect(o["remind_at"] == .string("2026-01-09T00:00:00Z"))
        #expect(o == (try object(Data(memoryJSON(remind: "2026-01-09T00:00:00Z").utf8))))
    }

    @Test func memoryDetailCarriesRemindAt() throws {
        let text = String(memoryJSON(remind: "2026-01-09T00:00:00Z").dropLast()) + #","sources":[],"links":[],"history":[]}"#
        let detail = try JSONDecoder().decode(MemoryDetail.self, from: Data(text.utf8))
        #expect(detail.memory.remindAt == "2026-01-09T00:00:00Z")
        #expect(try object(JSONEncoder().encode(detail)) == object(Data(text.utf8)))
    }

    // MARK: 요청 본문

    @Test func updateHeadMemoryRemindAtBody() async throws {
        let server = MockServer()
        let detail = String(memoryJSON(remind: nil).dropLast()) + #","sources":[],"links":[],"history":[]}"#
        server.stub(.json(200, detail))
        let api = client(server)

        _ = try await api.updateHeadMemory(id: "mem_example_9", line: "새 줄")
        _ = try await api.updateHeadMemory(id: "mem_example_9", remindAt: .some(nil))
        _ = try await api.updateHeadMemory(id: "mem_example_9", remindAt: "2026-01-09T00:00:00Z")
        _ = try await api.updateHeadMemory(id: "mem_example_9", body: "본문", remindAt: .none)

        let requests = server.requests
        try #require(requests.count == 4)
        #expect(requests[3].bodyJSON == .object(["body": .string("본문")]))
        #expect(requests.allSatisfy { $0.method == "PATCH" && $0.path == "/api/plugins/hejo_app/head/memory/mem_example_9" })
        #expect(requests[0].bodyJSON == .object(["line": .string("새 줄")]))
        #expect(requests[1].bodyJSON == .object(["remind_at": .null]))
        #expect(requests[2].bodyJSON == .object(["remind_at": .string("2026-01-09T00:00:00Z")]))
    }

    @Test func updateHeadProactiveBodyOmitsNil() async throws {
        let server = MockServer()
        server.stub(.json(200, proactiveJSON(hold: "null")))
        let api = client(server)

        let got = try await api.headProactive()
        #expect(got.dailyLimit == 5)
        _ = try await api.updateHeadProactive(revision: 0, dailyLimit: 5, quietStart: "23:00", quietEnd: "07:30")
        _ = try await api.updateHeadProactive(revision: 1, enabled: false)

        let requests = server.requests
        try #require(requests.count == 3)
        #expect(requests[0].method == "GET" && requests[0].path == "/api/plugins/hejo_app/head/proactive")
        #expect(requests[1].method == "PUT" && requests[1].path == "/api/plugins/hejo_app/head/proactive")
        #expect(requests[1].bodyJSON == .object([
            "revision": .number(0), "daily_limit": .number(5), "quiet_start": .string("23:00"), "quiet_end": .string("07:30"),
        ]))
        #expect(requests[2].bodyJSON == .object(["revision": .number(1), "enabled": .bool(false)]))
    }

    @Test func updateHeadProactiveErrors() async throws {
        let server = MockServer()
        server.stub { request in
            let body = request.bodyJSON
            if case .object(let o) = body, o["enabled"] != nil {
                return .json(409, #"{"error":{"code":"revision_conflict","message":"m","details":{"revision":1}}}"#)
            }
            return .json(400, #"{"error":{"code":"invalid_request","message":"m","details":{"field":"daily_limit"}}}"#)
        }
        let api = client(server)
        do {
            _ = try await api.updateHeadProactive(revision: 0, enabled: false)
            Issue.record("충돌이어야 한다")
        } catch let error as HejoError {
            guard case .conflict(.other, let m) = error else { Issue.record("분류: \(error)"); return }
            #expect(m.code == "revision_conflict")
        }
        do {
            _ = try await api.updateHeadProactive(revision: 0, dailyLimit: 21)
            Issue.record("잘못된 요청이어야 한다")
        } catch let error as HejoError {
            guard case .invalidRequest(let m) = error else { Issue.record("분류: \(error)"); return }
            #expect(m.code == "invalid_request")
        }
    }
}
