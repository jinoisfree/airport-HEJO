import Foundation
import Testing
@testable import HejoCore

// 보호하는 계약: 6절 **기기 서명**·**푸시 검토**. 서버(Python)와 같은 표본을 읽어 지문과 서명 글이 바이트까지 같은지 본다.
// Swift의 문자열 ==는 자모가 분리된 한글도 같다고 보므로 UTF-8 바이트로 견준다.

/// `plugin/tests/studio/fixtures/approval_digest.json`의 항목.
private struct DigestSample: Decodable {
    let name, profile: String
    let record: StudioApproval
    let messageID: String?
    let canonical, digest, device, nonce, text: String
    let expires: Int
    enum CodingKeys: String, CodingKey {
        case name, profile, record, messageID = "message_id", canonical, digest, device, nonce, expires, text
    }
}

@Suite("푸시 승인 기록과 서명할 지문")
struct StudioApprovalTests {
    private func samples() throws -> [DigestSample] {
        let url = ExampleFiles.repositoryRoot.appendingPathComponent("plugin/tests/studio/fixtures/approval_digest.json")
        return try JSONDecoder().decode([DigestSample].self, from: Data(contentsOf: url))
    }

    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    /// 표본의 첫 기록을 고칠 수 있는 사전으로 연다.
    private func record() throws -> [String: Any] {
        let data = try JSONEncoder().encode(try #require(try samples().first).record)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decode(_ record: [String: Any]) throws -> StudioApproval {
        try JSONDecoder().decode(StudioApproval.self, from: JSONSerialization.data(withJSONObject: record))
    }

    @Test("공용 표본: 정규 JSON·지문·서명 글이 서버와 같고, 다시 적은 기록도 같은 지문이다")
    func matchesSharedSamples() throws {
        let samples = try samples()
        #expect(Set(samples.map(\.name)).isSuperset(of: ["plain", "message", "korean_emoji_quotes", "newline_control_nulls",
                                                          "decomposed_korean"]))
        for sample in samples {
            let again = try JSONDecoder().decode(StudioApproval.self, from: JSONEncoder().encode(sample.record))
            for record in [sample.record, again] {
                let body = StudioConsent.Body.push(record, messageID: sample.messageID)
                #expect(record.developer == sample.profile)
                let canonical = StudioConsent.canonicalJSON(profile: record.developer, operation: .push, body: body)
                #expect(bytes(canonical) == bytes(sample.canonical), "\(sample.name): 정규 JSON")
                let digest = StudioConsent.digest(profile: record.developer, operation: .push, body: body)
                #expect(digest == sample.digest, "\(sample.name): 지문")
                let text = StudioConsent.text(device: sample.device, digest: digest, nonce: sample.nonce, expires: sample.expires)
                #expect(bytes(text) == bytes(sample.text), "\(sample.name): 서명 글")
            }
        }
    }

    @Test("부여·연결·해제의 지문은 요청 본문에서 consent를 뺀 내용으로 낸다")
    func changeDigests() {
        let package = StudioPackage(kind: "tool", name: "daily-report", version: "1.0.0", description: "일일 보고", features: ["보고"],
            dependencies: [], service: "reports", scopes: ["read"], sha256: "a", commit: "b")
        // 기대 지문은 기대 글을 `printf '%s' '…' | shasum -a 256`에 넣어 낸 값이다.
        let cases: [(StudioConsent.Operation, StudioConsent.Body, String, String)] = [
            (.grants, .grant(package, action: "grant", revision: 0),
             #"{"body":{"action":"grant","kind":"tool","name":"daily-report","revision":0,"version":"1.0.0"},"operation":"grants","profile":"atlas"}"#,
             "1b3f627c13addce4f791154eeea32ea4d8230146bf4efe84d91b3b7931d4d95d"),
            (.connections, .connection(service: "reports", scopes: ["read", "write"], revision: 4),
             #"{"body":{"revision":4,"scopes":["read","write"],"service":"reports"},"operation":"connections","profile":"atlas"}"#,
             "2cf5032eae41ffc1cdc2709c3d64115977c9a1e11339218d5091eb30ad104f70"),
            (.disconnect, .disconnection(service: "reports", revision: 1),
             #"{"body":{"revision":1,"service":"reports"},"operation":"disconnect","profile":"atlas"}"#,
             "645b3962a2d5e120693a08e683b77649690d77dd0a917d8b8d268a1f71b6c786")
        ]
        for (operation, body, canonical, digest) in cases {
            #expect(StudioConsent.canonicalJSON(profile: "atlas", operation: operation, body: body) == canonical)
            #expect(StudioConsent.digest(profile: "atlas", operation: operation, body: body) == digest)
        }
    }

    @Test("정규 JSON의 이스케이프와 키 순서는 계약의 글 그대로다")
    func canonicalRules() {
        func canonical(_ body: StudioConsent.Body) -> [UInt8] {
            bytes(StudioConsent.canonicalJSON(profile: "p", operation: .push, body: body))
        }
        func expected(_ body: String) -> [UInt8] { bytes(#"{"body":"# + body + #","operation":"push","profile":"p"}"#) }
        #expect(canonical(.string("\u{08}\u{0C}\n\r\t\r\n")) == expected(#""\b\f\n\r\t\r\n""#))
        #expect(canonical(.string("\u{00}\u{0B}\u{1F}")) == expected(#""\u0000\u000b\u001f""#))
        // 여기부터는 이스케이프하지 않는다.
        #expect(canonical(.string("/ <&>'\u{7F}\u{85}\u{2028}\u{FEFF}é✈️")) == expected("\"/ <&>'\u{7F}\u{85}\u{2028}\u{FEFF}é✈️\""))
        #expect(canonical(.list([.null, .integer(-1), .integer(.max), .list([]), .object([:])]))
                == expected("[null,-1,9223372036854775807,[],{}]"))
        // 코드 포인트 순: 대문자, 밑줄, 소문자, U+FF5E, U+1F600. UTF-16 순서면 끝의 둘이 바뀐다.
        #expect(canonical(.object(["\u{1F600}": .null, "\u{FF5E}": .null, "a_b": .null, "aB": .null, "ab": .null, "a": .null]))
                == expected("{\"a\":null,\"aB\":null,\"a_b\":null,\"ab\":null,\"\u{FF5E}\":null,\"\u{1F600}\":null}"))
    }

    @Test("키가 하나 더 있거나 빠진 기록은 해독하지 않는다")
    func rejectsOtherKeys() throws {
        let record = try record()
        #expect(record.count == 14)
        #expect(throws: DecodingError.self) { try decode(record.merging(["note": NSNull()]) { $1 }) }
        for key in record.keys {
            var missing = record
            missing[key] = nil
            #expect(throws: DecodingError.self, "\(key) 없음") { try decode(missing) }
        }
    }

    @Test("형식이 다른 값과 정해지지 않은 자리의 null은 해독하지 않는다")
    func rejectsOtherTypes() throws {
        let record = try record()
        let wrong: [Any] = [1_767_225_600.5, true, "1767225600", NSNull()]
        for value in wrong {
            #expect(throws: DecodingError.self, "shown_at \(value)") { try decode(record.merging(["shown_at": value]) { $1 }) }
        }
        for key in record.keys where key != "shown_at" {
            #expect(throws: DecodingError.self, "\(key) 숫자") { try decode(record.merging([key: 1]) { $1 }) }
            let empty = record.merging([key: NSNull()]) { $1 }
            if ["flight", "topic_id", "base"].contains(key) {
                #expect(throws: Never.self) { try decode(empty) }
            } else {
                #expect(throws: DecodingError.self, "\(key) null") { try decode(empty) }
            }
        }
    }

    @Test("null도 14개 키로 다시 적고, 모르는 kind도 읽으며, 24시간 뒤에 만료된다")
    func roundTripAndExpiry() throws {
        let changed = try record().merging(["flight": NSNull(), "topic_id": NSNull(), "base": NSNull(), "kind": "later"]) { $1 }
        let approval = try decode(changed)
        #expect(approval.kind == "later" && approval.flight == nil && approval.topicID == nil && approval.base == nil)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(approval)) as? NSDictionary)
        #expect(again == changed as NSDictionary)
        #expect(approval.expiresAt == Date(timeIntervalSince1970: 1_767_225_600 + 86_400))
    }
}
