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

    // MARK: 주제에 실린 기록(5절 `Topic.offers`·`Topic.offer_messages`·`Topic.sign_request`)

    /// 예시 주제에서 세 키만 바꿔 읽는다. nil이면 키가 없다.
    private func topic(offers: Any?, messages: Any? = nil, signRequest: Any? = nil) throws -> Topic {
        let data = try JSONEncoder().encode(ExampleFiles.load("plugin", "topics-get-push-offer.json").response)
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["offers"] = offers; fields["offer_messages"] = messages; fields["sign_request"] = signRequest
        return try JSONDecoder().decode(Topic.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test("주제에 실린 기록과 지시한 글로 낸 지문이 서버와 같다")
    func offerDigest() throws {
        let sample = try #require(try samples().first { $0.name == "message" })
        let sent = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample.record)) as? [String: Any])
        let topic = try topic(offers: [sent], signRequest: ["message_id": "msg_example_1", "approval_id": "apr_example_1"])
        let request = try #require(topic.signRequest)
        let offer = try #require(topic.offers.first { $0.approvalID == request.approvalID })
        let digest = StudioConsent.digest(profile: offer.developer, operation: .push, body: .push(offer, messageID: request.messageID))
        #expect(digest == sample.digest)
    }

    @Test("모르는 키가 든 기록만 빠지고, 모르는 kind는 그대로 남으며, 주제는 늘 읽힌다")
    func offersAreLenient() throws {
        let push = try record()
        let release = push.merging(["approval_id": "apr_example_2", "kind": "release"]) { $1 }
        let extra = push.merging(["approval_id": "apr_example_3", "note": "더 있음"]) { $1 }
        let mixed = try topic(offers: [extra, push, "기록 아님", release])
        #expect(mixed.offers.map(\.approvalID) == ["apr_example_1", "apr_example_2"] && mixed.offers.map(\.kind) == ["push", "release"])
        for broken in [NSNull(), "기록 아님", ["approval_id": "apr_example_1"]] as [Any] {
            #expect(try topic(offers: broken).offers.isEmpty)
        }
        for broken in [NSNull(), "요청 아님", ["message_id": "msg_example_1"], ["message_id": 1, "approval_id": "apr_example_1"]] as [Any] {
            #expect(try topic(offers: [push], signRequest: broken).signRequest == nil)
        }
    }

    @Test("승인마다 보여 준 글의 id를 읽고 다시 적으며, 읽지 못하면 빈 값이다")
    func offerMessages() throws {
        let shown = ["apr_example_1": "msg_example_shown"], read = try topic(offers: [record()], messages: shown)
        #expect(read.offerMessages == shown)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any])
        #expect(again["offer_messages"] as? [String: String] == shown)
        for broken in [NSNull(), "msg_example_shown", ["apr_example_1": 1]] as [Any] {
            let topic = try topic(offers: [record()], messages: broken)
            #expect(topic.offerMessages.isEmpty && topic.offers.count == 1)
        }
    }

    @Test("세 키가 없으면 빈 값과 nil이고, 다시 내보낼 때도 키가 없다")
    func absentOffers() throws {
        let topic = try topic(offers: nil)
        #expect(topic.offers.isEmpty && topic.offerMessages.isEmpty && topic.signRequest == nil)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(topic)) as? [String: Any])
        #expect(Set(again.keys).isDisjoint(with: ["offers", "offer_messages", "sign_request"]))
    }

    // MARK: 기기

    @Test("모르는 kind의 기기도 읽고, passkey가 아닌 기기를 다시 적을 때는 두 칸이 없다")
    func unknownDevice() throws {
        let json = #"{"nonce":"n","expires":1,"uid":501,"gid":20,"devices":[{"id":"a","kind":"mac"},{"id":"b","kind":"later","model":"x"}]}"#
        let ticket = try JSONDecoder().decode(StudioConsentTicket.self, from: Data(json.utf8))
        #expect(ticket.devices.map(\.kind) == ["mac", "later"] && ticket.devices.allSatisfy { $0.credentialID == nil && $0.origin == nil })
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ticket.devices))
        #expect(again == .array([.object(["id": .string("a"), "kind": .string("mac")]), .object(["id": .string("b"), "kind": .string("later")])]))
    }
}

@Suite("아이폰의 등록 값(계약 6절 기기 등록부)")
struct StudioPasskeyTests {
    /// P-256의 기준점(SEC 2)이다. 지문은 이 65바이트를 `shasum -a 256`에 넣어 낸 값이다.
    private let key = "BGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfU="
    private let fingerprint = "698bea63dc44a344663ff1429aea10842df27b6b991ef25866b2c6c02cdcc5be"
    private let id = "Y3JlZF9leGFtcGxlXzE"
    private let origin = "https://hejo.example.com"

    private func value(key: String? = nil, id: String? = nil, origin: String? = nil) -> String {
        "HEJO-passkey-v1 \(key ?? self.key) \(id ?? self.id) \(origin ?? self.origin)"
    }
    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    @Test("맞는 값: 앞뒤 공백과 줄바꿈만 떼고 네 값을 준다")
    func reads() throws {
        for pasted in [value(), "\n  \(value()) \r\n", "\t\(value())\n\n"] {
            let passkey = try StudioPasskey(pasted)
            #expect(passkey.line == value() && passkey.fingerprint == fingerprint)
            #expect(passkey.publicKey == Data(base64Encoded: key) && passkey.publicKey.count == 65)
            #expect(passkey.credentialID == id && passkey.origin == origin)
        }
    }

    @Test("계약의 모든 주소와 열쇠 번호를 받는다")
    func acceptsContractValues() throws {
        for origin in ["https://localhost", "https://1a-b.hejo.example.com:8443", "https://xn--9d0bm53a.example.com:65535",
                       "https://\(String(repeating: "a", count: 63)).example.com", "https://hejo.example.com:1"] {
            #expect(try StudioPasskey(value(origin: origin)).origin == origin)
        }
        for id in ["_w", "-_-_", base64URL(Data(repeating: 0xFB, count: 1024))] {
            #expect(try StudioPasskey(value(id: id)).credentialID == id)
        }
    }

    @Test("네 칸짜리 한 줄이 아니면 거절한다")
    func rejectsLine() {
        for line in ["", "HEJO-passkey-v1", "HEJO-passkey-v1 \(key) \(id)", value() + " mac", "\(key) \(id) \(origin)",
                     value().replacingOccurrences(of: "v1", with: "v2"), value().replacingOccurrences(of: "HEJO", with: "hejo"),
                     value().replacingOccurrences(of: "v1 ", with: "v1  "), value().replacingOccurrences(of: " ", with: "\t"),
                     value().replacingOccurrences(of: " https", with: "\nhttps"), value() + "\n" + value(), "등록 값: " + value(),
                     value().replacingOccurrences(of: " ", with: "\u{00A0}"), value(origin: "https://헤조.example.com")] {
            #expect(throws: StudioPasskey.Problem.line, "\(line)") { try StudioPasskey(line) }
        }
    }

    @Test("P-256 공개키 65바이트의 표준 base64가 아니면 거절한다")
    func rejectsPublicKey() throws {
        let good = try #require(Data(base64Encoded: key))
        var offCurve = good, otherForm = good
        offCurve[64] ^= 1; otherForm[0] = 0x07
        let wrong = [offCurve, otherForm, good.dropLast(), good + [0], Data([0x03]) + good[1..<33], Data(repeating: 0, count: 65)]
        for text in wrong.map({ $0.base64EncodedString() }) + ["key", id, key + "=", String(key.dropLast()),
            // 같은 바이트로 읽히지만 버려지는 비트가 다른 글.
            String(key.dropLast(2)) + "V=", key.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")] {
            #expect(throws: StudioPasskey.Problem.publicKey, "\(text)") { try StudioPasskey(value(key: text)) }
        }
    }

    @Test("열쇠 번호가 1~1024바이트의 base64url이 아니면 거절한다")
    func rejectsCredentialID() {
        // QR은 읽히지만 버려지는 비트가 남아 다시 적으면 QQ다.
        for text in ["", "A", "QR", "Y3JlZA==", "+/+/", "Y3Jl.ZA", "Y3Jl=ZA", "$(id)", base64URL(Data(count: 1025))] {
            #expect(throws: StudioPasskey.Problem.credentialID, "\(text)") { try StudioPasskey(value(id: text)) }
        }
    }

    @Test("주소가 https 이름과 선택 포트뿐인 소문자 origin이 아니면 거절한다")
    func rejectsOrigin() {
        for text in ["https://", "hejo.example.com", "http://hejo.example.com", "HTTPS://hejo.example.com", "https://Hejo.example.com",
                     "https://hejo.example.com/", "https://hejo.example.com/app", "https://hejo.example.com?a", "https://hejo.example.com#a",
                     "https://user@example.com", "https://hejo.example.com:", "https://hejo.example.com:0", "https://hejo.example.com:443",
                     "https://hejo.example.com:08443", "https://hejo.example.com:65536", "https://hejo.example.com:abc",
                     "https://127.0.0.1", "https://127.0.0.1:8443", "https://127.1", "https://2130706433", "https://0x7f.0x1", "https://[::1]",
                     "https://hejo.example.com.", "https://hejo..example.com", "https://.example.com", "https://-hejo.example.com",
                     "https://hejo-.example.com", "https://he_jo.example.com", "https://*.example.com",
                     "https://\(String(repeating: "a", count: 64)).example.com", "https://hejo.example.com,https://example.com",
                     "https://hejo.example.com;id", "https://hejo.example.com'", "https://$(id).example.com"] {
            #expect(throws: StudioPasskey.Problem.origin, "\(text)") { try StudioPasskey(value(origin: text)) }
        }
    }
}
