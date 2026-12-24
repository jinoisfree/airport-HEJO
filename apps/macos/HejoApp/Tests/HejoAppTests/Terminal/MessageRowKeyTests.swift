// 채팅 행을 언제 다시 그리는지 정하는 값(`MessageRowKey`)의 비교 규칙 시험.
import HejoCore
import Testing

@testable import HejoApp

@Suite struct MessageRowKeyTests {
    private let mira = Member(profile: "mira", displayName: "미라", role: "writer", status: .standby, joinedAt: Fixture.ts, replyCount: 3)
    private let nova = Member(profile: "nova", displayName: "노바", role: "researcher", status: .standby, joinedAt: Fixture.ts)

    private func key(
        _ members: [Member], text: String = "글", isLocal: Bool = false, gate: String = "G1", cardButtons: [String] = [],
        target: ChatReadingPosition.Row? = nil
    ) -> MessageRowKey {
        let message = Message(id: "m1", topicID: "t", seq: 1, authorKind: .user, text: text, state: .completed, createdAt: Fixture.ts)
        return MessageRowKey(
            row: ChatRow(id: "m1", message: message, isLocal: isLocal), members: members, gate: gate, cardButtons: cardButtons,
            target: target)
    }

    private func changed(_ change: (inout Member) -> Void) -> Member {
        var member = mira
        change(&member)
        return member
    }

    // 규칙: 답 수만 다르면 같은 행이다. 행에 넘기는 값은 받은 그대로다.
    @Test func replyCountAloneKeepsTheRow() {
        let answered = changed { $0.replyCount = 4 }
        #expect(key([mira, nova]) == key([answered, nova]))
        #expect(key([answered, nova]).members == [answered, nova])
    }

    // 규칙: 직원의 다른 값이나 구성원·순서가 다르면 다시 그린다. 답 수가 함께 바뀌어도 같다.
    @Test func otherMemberChangesRedrawTheRow() {
        let changes = [
            changed { $0.displayName = "미라 2"; $0.replyCount = 4 },
            changed { $0.profile = "mira2" },
            changed { $0.role = nil },
            changed { $0.status = .boarding },
            changed { $0.joinedAt = "2026-01-02T00:00:00Z" },
        ]
        for member in changes { #expect(key([mira, nova]) != key([member, nova])) }
        #expect(key([mira, nova]) != key([mira]))
        #expect(key([mira, nova]) != key([nova, mira]))
    }

    // 규칙: 직원 말고 행이 받는 값은 하나만 달라도 다시 그린다.
    @Test func otherRowValuesRedrawTheRow() {
        let base = key([mira])
        #expect(base == key([mira]))
        #expect(base != key([mira], text: "고친 글"))
        #expect(base != key([mira], isLocal: true))
        #expect(base != key([mira], gate: "G2"))
        #expect(base != key([mira], cardButtons: ["승인"]))
        #expect(base != key([mira], target: .init(id: "m1", seq: 1, fraction: 0.5)))
    }
}
