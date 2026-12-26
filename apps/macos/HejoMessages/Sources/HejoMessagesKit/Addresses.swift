import Foundation
import IMsgCore

/// 전화번호와 메일 주소. 번호는 한국 지역으로 정규화해 비교한다(`010-0000-0000`과 `+821000000000`은 같다).
final class Addresses: @unchecked Sendable {
    static let region = "KR"

    private let lock = NSLock()
    private let sender = MessageSender()

    /// 번호나 메일이 아니면 `nil`.
    func normalized(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.wholeMatch(of: /[^\s@;]+@[^\s@;]+\.[^\s@;]+/) != nil { return value.lowercased() }
        guard value.wholeMatch(of: /\+?[0-9 ().\-]+/) != nil, value.filter(\.isNumber).count >= 3 else { return nil }
        return lock.withLock { sender.normalizedRecipient(value, region: Self.region) }
    }

    /// 문자 DB의 번호는 대부분 이미 `+82…` 모양이라 그대로 쓴다.
    func isSame(_ handle: String, as normalizedAddress: String) -> Bool {
        handle == normalizedAddress || (!handle.hasPrefix("+") && normalized(handle) == normalizedAddress)
    }
}

/// 이름 찾기. 연락처는 이름을 "길동 홍"처럼 이름, 성 순서로 준다.
/// 한글 이름을 붙여 쓰거나("홍길동") 성부터 띄어 쓴("홍 길동") 말로도 찾게 그 순서를 함께 본다.
struct NameQuery {
    let forms: [String]

    init(_ query: String) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let joined = query.filter { !$0.isWhitespace }
        guard joined.wholeMatch(of: /[가-힣]{2,5}/) != nil else {
            forms = [query]
            return
        }
        // 성은 한 글자이거나 두 글자다.
        forms = [query] + (1...2).filter { $0 < joined.count }.map { "\(joined.dropFirst($0)) \(joined.prefix($0))" }
    }

    func matches(_ name: String) -> Bool {
        forms.contains { name.range(of: $0, options: .caseInsensitive) != nil }
    }
}
