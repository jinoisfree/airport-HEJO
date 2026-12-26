import Foundation
import Testing
@testable import HejoMessagesKit

@Suite("읽기")
struct ReadingTests {
    let fixture: Fixture
    let helper: Helper

    init() throws {
        fixture = try Fixture()
        helper = fixture.helper()
    }

    // MARK: 대화

    @Test("최근 대화는 마지막 문자 순서이고 이름은 연락처 이름, 없으면 번호다")
    func recentChats() throws {
        let chats = try helper.call("chats", ["limit": 10, "unread_only": false]).list("chats")
        #expect(chats.compactMap { $0["chat_id"] as? Int } == [1, 4, 3, 2])
        #expect(chats.compactMap { $0["name"] as? String }
            == ["길동 홍", "길동 홍, user@example.com", "주말 모임", "+821000000001"])
        #expect(chats.compactMap { $0["is_group"] as? Bool } == [false, true, true, false])
        #expect(chats[0]["handles"] as? [String] == ["+821000000000"])
        #expect(chats[0]["unread"] as? Int == 2)
        #expect(chats[0]["last_at"] as? String == "2026-01-02T03:05:05Z")
        #expect(try helper.call("chats", ["limit": 2, "unread_only": false]).ids("chats", "chat_id") == [1, 4])
    }

    @Test("안 읽은 대화만")
    func unreadChats() throws {
        #expect(try helper.call("chats", ["limit": 10, "unread_only": true]).ids("chats", "chat_id") == [1])
    }

    @Test("이름과 번호로 대화 찾기", arguments: [
        ("길동", [1, 4, 3]),
        ("홍길동", [1, 4, 3]),
        ("홍 길동", [1, 4, 3]),
        ("주말", [3]),
        ("010-0000-0000", [1, 4, 3]),
        ("+82 10-0000-0001", [3, 2]),
        ("USER@example.com", [4]),
        ("0001", []),
        ("없는 이름", []),
    ])
    func findChats(query: String, expected: [Int]) throws {
        let reply = try helper.call("chats", ["limit": 10, "unread_only": false, "query": query])
        #expect(reply.ids("chats", "chat_id") == expected)
    }

    @Test("찾은 뒤에 limit으로 자른다")
    func findBeyondLimit() throws {
        #expect(try helper.call("chats", ["limit": 1, "query": "010-0000-0001"]).ids("chats", "chat_id") == [3])
    }

    @Test("대화 하나")
    func oneChat() throws {
        #expect(try helper.call("chats", ["limit": 1, "unread_only": false, "chat_id": 2]).ids("chats", "chat_id") == [2])
        #expect(try helper.call("chats", ["limit": 1, "unread_only": false, "chat_id": 99]).code == "not_found")
    }

    @Test("연락처를 읽지 못하면 번호로 보인다")
    func withoutContacts() throws {
        let helper = fixture.helper(contacts: FakeContacts(unavailable: true))
        #expect(try helper.call("chats", ["limit": 1]).list("chats").first?["name"] as? String == "+821000000000")
        #expect(try helper.call("status").result?["contacts"] as? Bool == false)
    }

    // MARK: 문자

    @Test("한 대화의 문자는 오래된 것부터다")
    func history() throws {
        let messages = try helper.call("history", ["chat_id": 1, "limit": 50]).list("messages")
        #expect(messages.compactMap { $0["id"] as? Int } == [1, 2, 7, 8])
        #expect(messages.compactMap { $0["sender"] as? String } == ["길동 홍", "", "길동 홍", "길동 홍"])
        #expect(messages.compactMap { $0["from_me"] as? Bool } == [false, true, false, false])
        #expect(messages[0]["at"] as? String == "2026-01-02T03:04:05Z")
        #expect(messages[0]["chat_name"] as? String == "길동 홍")
        // 사진만 있는 문자
        #expect(messages[2]["text"] as? String == "")
        #expect(messages[2]["attachments"] as? Int == 1)
        #expect(try helper.call("history", ["chat_id": 1, "limit": 2]).ids("messages") == [7, 8])
        #expect(try helper.call("history", ["chat_id": 99, "limit": 2]).code == "not_found")
    }

    @Test("before는 그 문자보다 앞선 것만. 같은 시각의 문자도 가른다")
    func historyBefore() throws {
        #expect(try helper.call("history", ["chat_id": 1, "limit": 50, "before": 8]).ids("messages") == [1, 2, 7])
        #expect(try helper.call("history", ["chat_id": 1, "limit": 1, "before": 8]).ids("messages") == [7])
        #expect(try helper.call("history", ["chat_id": 1, "limit": 1, "before": 7]).ids("messages") == [2])
        #expect(try helper.call("history", ["chat_id": 1, "limit": 5, "before": 1]).ids("messages") == [])
        // 다른 대화의 문자
        #expect(try helper.call("history", ["chat_id": 1, "limit": 5, "before": 3]).code == "not_found")
    }

    @Test("같은 시각의 문자가 많아도 빠짐없이 앞으로 넘어간다")
    func historyBeforeManySameTime() throws {
        try fixture.run((100..<120).map { Fixture.message($0, chat: 2, handle: 2, "줄 \($0)", at: 500) }.joined())
        #expect(try helper.call("history", ["chat_id": 2, "limit": 3, "before": 105]).ids("messages") == [102, 103, 104])
        #expect(try helper.call("history", ["chat_id": 2, "limit": 3, "before": 100]).ids("messages") == [3])
    }

    @Test("낱말 검색은 최근 것부터고 인증번호도 그대로다")
    func search() throws {
        #expect(try helper.call("search", ["query": "점심", "limit": 10]).ids("messages") == [4, 1])
        #expect(try helper.call("search", ["query": "점심", "limit": 1]).ids("messages") == [4])
        let code = try helper.call("search", ["query": "인증번호", "limit": 10]).list("messages")
        #expect(code.first?["text"] as? String == "[Web발신] 인증번호 123456")
        #expect(code.first?["sender"] as? String == "+821000000001")
        #expect(try helper.call("search", ["query": " ", "limit": 10]).code == "bad_request")
    }

    @Test("after는 rowid 순서로 이어 읽고 반응과 내가 보낸 것도 준다")
    func after() throws {
        let first = try helper.call("after", ["since_rowid": 0, "limit": 5])
        #expect(first.ids("messages") == [1, 2, 3, 4, 5])
        #expect(first.result?["next_rowid"] as? Int == 5)
        #expect(first.result?["has_more"] as? Bool == true)
        let second = try helper.call("after", ["since_rowid": 5, "limit": 5])
        #expect(second.ids("messages") == [6, 7, 8])
        #expect(second.list("messages").compactMap { $0["is_reaction"] as? Bool } == [true, false, false])
        #expect(second.result?["next_rowid"] as? Int == 8)
        #expect(second.result?["has_more"] as? Bool == false)
        let end = try helper.call("after", ["since_rowid": 8, "limit": 5])
        #expect(end.ids("messages") == [])
        #expect(end.result?["next_rowid"] as? Int == 8)
    }

    @Test("latest와 generation. 파일이 바뀌면 generation도 바뀐다")
    func latest() throws {
        let latest = try helper.call("latest").result
        #expect(latest?["rowid"] as? Int == 8)
        let generation = try #require(latest?["generation"] as? String)
        #expect(try helper.call("after", ["since_rowid": 8, "limit": 1]).result?["generation"] as? String == generation)

        // 옛 파일을 남겨 두어 inode가 다시 쓰이지 않게 한다.
        let copy = fixture.databasePath + ".new"
        try FileManager.default.copyItem(atPath: fixture.databasePath, toPath: copy)
        try FileManager.default.moveItem(atPath: fixture.databasePath, toPath: fixture.databasePath + ".old")
        try FileManager.default.moveItem(atPath: copy, toPath: fixture.databasePath)
        let changed = try helper.call("latest").result
        #expect(changed?["rowid"] as? Int == 8)
        #expect(changed?["generation"] as? String != generation)
    }

    // MARK: 연락처

    @Test("연락처 찾기", arguments: ["길동", "홍길동", "010-0000-0000", "+821000000000"])
    func findContact(name: String) throws {
        let contacts = try helper.call("find_contact", ["name": name]).list("contacts")
        #expect(contacts.count == 1)
        #expect(contacts.first?["name"] as? String == "길동 홍")
        #expect(contacts.first?["handle"] as? String == "+821000000000")
    }

    @Test("없는 연락처는 빈 목록이다", arguments: ["아무개", "010-0000-0009", "user@example.com"])
    func missingContact(name: String) throws {
        let reply = try helper.call("find_contact", ["name": name])
        #expect(reply.code == nil)
        #expect(reply.list("contacts").isEmpty)
    }

    // MARK: 요청 모양과 권한

    @Test("허용 목록 밖의 method와 잘못된 인자는 bad_request다")
    func badRequests() throws {
        for method in ["", "delete", "watch.subscribe", "react", "send.tracked", "Status"] {
            #expect(try helper.call(method).code == "bad_request")
        }
        let wrong: [(String, [String: Any])] = [
            ("chats", ["limit": 0]), ("chats", ["limit": 1001]), ("chats", ["limit": "10"]), ("chats", ["limit": true]),
            ("chats", ["limit": 1.5]), ("chats", ["limit": 10, "unread_only": 1]), ("history", ["limit": 10]),
            ("search", ["limit": 10]), ("after", ["limit": 10]), ("find_contact", [:]),
        ]
        for (method, params) in wrong { #expect(try helper.call(method, params).code == "bad_request") }
        let notJSON = try JSONSerialization.jsonObject(with: helper.answer(Data("글".utf8))) as? NSDictionary
        #expect(notJSON == ["id": NSNull(), "error": ["code": "bad_request"]])
    }

    @Test("id는 받은 값을 그대로 돌려준다. null 인자는 없는 것과 같다")
    func echoesID() throws {
        for id in [#""a/b""#, "7", "null"] {
            let line = #"{"id": \#(id), "method": "history", "params": {"chat_id": 2, "limit": 1, "before": null}}"#
            let answer = String(decoding: helper.answer(Data(line.utf8)), as: UTF8.self)
            #expect(answer.contains(#""id":\#(id)"#) && answer.contains(#""messages""#))
            #expect(answer.filter { $0 == "\n" }.count == 1 && answer.hasSuffix("\n"))
        }
    }

    @Test("권한이 없으면 no_permission이고, 켜지면 다음 요청부터 된다")
    func permission() throws {
        #expect(chmod(fixture.databasePath, 0) == 0)
        #expect(try helper.call("status").result?["database"] as? String == "no_permission")
        #expect(try helper.call("latest").code == "no_permission")
        #expect(try helper.call("send", ["chat_id": 1, "text": "안녕"]).code == "no_permission")
        #expect(chmod(fixture.databasePath, 0o600) == 0)
        #expect(try helper.call("status").result?["database"] as? String == "ok")
        #expect(try helper.call("latest").result?["rowid"] as? Int == 8)
    }

    @Test("파일이 없으면 status는 missing, 나머지는 failed다")
    func missingDatabase() throws {
        try FileManager.default.removeItem(atPath: fixture.databasePath)
        let status = try helper.call("status").result
        #expect(status?["database"] as? String == "missing")
        #expect(status?["version"] as? String == helperVersion)
        #expect(try helper.call("latest").code == "failed")
        #expect(!FileManager.default.fileExists(atPath: fixture.databasePath))
    }
}
