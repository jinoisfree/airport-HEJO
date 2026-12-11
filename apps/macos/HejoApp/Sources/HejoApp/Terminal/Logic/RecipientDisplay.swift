// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 입력창의 '받는 직원 표시'. 서버의 받는 직원 규칙(계약 9.1)을 화면에 미리 보여 주는 순수 계산이다.
/// - @멘션이 있으면 멘션된 직원들(중복 제거, 멘션 순서)
/// - 없으면 `Topic.default_recipient`(마지막으로 답을 끝낸 직원 → 프로젝트 담당)
/// 서버가 최종 결정하며, `to`가 멘션의 유일한 출처다(본문의 `@이름`은 서버가 해석하지 않는다).
enum RecipientDisplay: Equatable {
    case mentioned([Member])
    case lastResponder(Member)
    case lead(Member)
    /// 본문의 `@이름` 중 프로젝트 멤버가 아닌 것이 있다(보내면 서버가 거절하므로 보내지 않는다).
    case unknownMention([String])
    /// 받을 직원이 없다(멘션도, 마지막 답한 직원도, 담당도 없음).
    case none

    /// 입력창 안내 문구 앞부분(직원 이름들).
    var title: String {
        switch self {
        case .mentioned(let members): return members.map(\.displayNameOrProfile).joined(separator: ", ")
        case .lastResponder(let member), .lead(let member): return member.displayNameOrProfile
        case .unknownMention(let names): return names.map { "@" + $0 }.joined(separator: ", ")
        case .none: return ""
        }
    }

    /// 받는 이유(작게 보이는 보조 문구).
    var reasonText: String {
        switch self {
        case .mentioned: return "멘션"
        case .lastResponder: return "마지막으로 답함"
        case .lead: return "프로젝트 담당"
        case .unknownMention: return "멤버가 아님"
        case .none: return "받는 직원 없음"
        }
    }

    /// 입력창 자리표시 문구(시안: `Atlas에게 메시지 · @직원, /commands, /skills`).
    var placeholder: String {
        switch self {
        case .mentioned, .lastResponder, .lead:
            return "\(title)에게 메시지 · @직원, /commands, /skills"
        case .unknownMention(let names):
            return "프로젝트 멤버가 아닌 직원: " + names.map { "@" + $0 }.joined(separator: ", ")
        case .none:
            return "받을 직원이 없어요 · @직원으로 지정하세요"
        }
    }

    /// 보내도 되는가(받는 직원이 정해졌고 멤버가 아닌 멘션이 없다).
    var canSend: Bool {
        switch self {
        case .mentioned, .lastResponder, .lead: return true
        case .unknownMention, .none: return false
        }
    }

    /// `sendMessage(to:)`에 넘길 프로필. 멘션이 아닌 기본 수신자는 `nil`(서버가 규칙대로 정한다).
    var explicitRecipients: [String]? {
        if case .mentioned(let members) = self { return members.map(\.profile) }
        return nil
    }

    /// 설정·컨텍스트 메뉴가 가리키는 직원(여럿이면 첫 번째).
    var primaryProfile: String? {
        switch self {
        case .mentioned(let members): return members.first?.profile
        case .lastResponder(let member), .lead(let member): return member.profile
        case .unknownMention, .none: return nil
        }
    }
}

extension Member {
    var displayNameOrProfile: String { displayName.isEmpty ? profile : displayName }
}

enum RecipientResolver {
    /// 본문에서 `@이름`을 찾아 멤버와 맞춘다.
    /// - `@`는 글 맨 앞이나 공백 바로 뒤에 있을 때만 멘션이다(이메일 주소 제외).
    /// - 이름은 직원 표시 이름 또는 프로필 이름과 대소문자 무시로 맞는다. 이름 뒤에 한글 조사가 붙어도(`@아틀라스에게`) 맞는 것으로 본다.
    ///   영문·숫자가 더 이어지면(`@Atlasia`) 다른 이름이다.
    static func mentions(in text: String, members: [Member]) -> (members: [Member], unknown: [String]) {
        var found: [Member] = []
        var unknown: [String] = []
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let isStart = index == 0 || characters[index - 1].isWhitespace
            guard characters[index] == "@", isStart else { index += 1; continue }
            var end = index + 1
            while end < characters.count, !characters[end].isWhitespace, !terminators.contains(characters[end]) { end += 1 }
            let token = String(characters[(index + 1)..<end])
            index = end
            guard !token.isEmpty else { continue }
            if let member = match(token: token, members: members) {
                if !found.contains(where: { $0.profile == member.profile }) { found.append(member) }
            } else if !unknown.contains(token) {
                unknown.append(token)
            }
        }
        return (found, unknown)
    }

    static func resolve(text: String, members: [Member], defaultRecipient: DefaultRecipient?) -> RecipientDisplay {
        let parsed = mentions(in: text, members: members)
        if !parsed.unknown.isEmpty { return .unknownMention(parsed.unknown) }
        if !parsed.members.isEmpty { return .mentioned(parsed.members) }
        guard let recipient = defaultRecipient,
              let member = members.first(where: { $0.profile == recipient.profile }) else { return .none }
        switch recipient.reason {
        case .lastResponder: return .lastResponder(member)
        case .lead: return .lead(member)
        }
    }

    /// 사용자 메시지 아래 '전달됨' 표시(시안: `Atlas에게 전달됨`).
    /// 프로젝트 멤버가 1명이면 받는 직원을 고를 일이 없으므로 보이지 않는다(10단계 추가 5). 이미 보낸 메시지도 지금 멤버 수를 따른다.
    /// 전달 실패·재시도 같은 상태 표시는 이 글과 별개라 그대로 보인다.
    static func receiptText(recipients: [String]?, members: [Member]) -> String? {
        guard members.count != 1 else { return nil }
        guard let recipients, !recipients.isEmpty else { return nil }
        let names = recipients.map { profile in
            members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
        }
        return names.joined(separator: ", ") + "에게 전달됨"
    }

    private static let terminators: Set<Character> = [",", ".", ";", ":", "!", "?", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'"]

    private static func match(token: String, members: [Member]) -> Member? {
        let lowered = token.lowercased()
        var best: (member: Member, length: Int)?
        for member in members {
            for name in [member.profile, member.displayName] where !name.isEmpty {
                let candidate = name.lowercased()
                guard lowered.hasPrefix(candidate) else { continue }
                let rest = lowered.dropFirst(candidate.count)
                if let first = rest.first, first.isASCII, first.isLetter || first.isNumber || first == "_" || first == "-" { continue }
                if best == nil || candidate.count > best!.length { best = (member, candidate.count) }
            }
        }
        return best?.member
    }
}
