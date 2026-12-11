// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 입력 중인 `@직원` 조각(I2). 위치는 UTF-16 단위(`NSTextView` 선택 범위와 같다).
struct MentionQuery: Equatable, Sendable {
    /// `@`의 위치.
    var start: Int
    /// `@`부터 커서까지의 길이.
    var length: Int
    /// `@` 뒤 글자(비어 있을 수 있다).
    var query: String

    /// 커서 바로 앞의 단어가 `@`로 시작하면 그 조각을 돌려준다.
    /// `@`는 글 맨 앞이나 공백 바로 뒤일 때만 멘션이다(`name@example.com` 같은 이메일 모양은 제외).
    static func detect(text: String, caret: Int) -> MentionQuery? {
        let ns = text as NSString
        let end = min(max(caret, 0), ns.length)
        var index = end
        while index > 0 {
            let unit = ns.character(at: index - 1)
            if let scalar = Unicode.Scalar(unit), CharacterSet.whitespacesAndNewlines.contains(scalar) { break }
            index -= 1
        }
        guard end > index, ns.character(at: index) == 0x40 else { return nil }   // "@"
        let query = ns.substring(with: NSRange(location: index + 1, length: end - index - 1))
        guard !query.contains("@") else { return nil }
        return MentionQuery(start: index, length: end - index, query: query)
    }

    /// 후보: 이름이 입력과 같은 글자로 시작하는 직원을 먼저, 글자가 들어 있는 직원을 뒤에(멤버 순서 유지). 입력이 비면 모두.
    static func suggestions(for query: String, members: [Member]) -> [Member] {
        let needle = query.lowercased()
        guard !needle.isEmpty else { return members }
        func names(_ member: Member) -> [String] { [member.profile, member.displayName].filter { !$0.isEmpty }.map { $0.lowercased() } }
        let prefix = members.filter { names($0).contains { $0.hasPrefix(needle) } }
        let rest = members.filter { member in
            !prefix.contains { $0.profile == member.profile } && names(member).contains { $0.contains(needle) }
        }
        return prefix + rest
    }

    /// 후보를 골랐을 때의 새 본문과 커서. `@조각`을 `@프로필 `로 바꾼다. 프로필 이름은 공백이 없어 본문의 멘션 해석
    /// (`RecipientResolver`)이 그대로 `to`로 옮긴다.
    func applying(_ member: Member, to text: String) -> (text: String, caret: Int) {
        let ns = text as NSString
        let range = NSRange(location: start, length: length)
        let tail = ns.substring(from: range.location + range.length)
        let needsSpace = !(tail.first?.isWhitespace ?? false)
        let token = "@" + member.profile + (needsSpace ? " " : "")
        let result = ns.replacingCharacters(in: range, with: token)
        return (result, start + (token as NSString).length + (needsSpace ? 0 : 1))
    }
}
