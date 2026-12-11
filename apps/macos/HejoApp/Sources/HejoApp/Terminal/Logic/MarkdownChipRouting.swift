// HEJO v1 10단계 추가 7(갈래 D). 본문 칩(controls.md R1)을 앱 동작으로 잇는 순수 규칙.
// 렌더러(`FormattedMessageText`)는 칩 이름·편명만 돌려주고, 어느 직원·주제인지는 여기서 정한다.
import Foundation
import HejoCore

enum MarkdownChipRouting {
    /// `@이름` 칩이 가리키는 직원. 직원의 프로필 또는 표시 이름이 칩 글자의 **앞부분**과 같으면 일치로 본다
    /// (`@흑우에게`는 칩 글자가 '흑우에게'로 오므로 '흑우'가 접두 일치). 여럿이면 가장 긴 이름이, 길이가 같으면 앞선 직원이 이긴다.
    /// 대소문자는 가리지 않는다. 일치하는 직원이 없으면 `nil`.
    static func member(forMention name: String, members: [Member]) -> Member? {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        var best: (member: Member, length: Int)?
        for member in members {
            for candidate in [member.profile, member.displayName] {
                let key = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty, needle.hasPrefix(key) else { continue }
                if key.count > (best?.length ?? 0) { best = (member, key.count) }
            }
        }
        return best?.member
    }

    /// 편명 칩(`HJ001`)이 가리키는 주제. 지금 불러온 주제 목록에서 전체 편명이 같은(대소문자 무시) 첫 주제. 없으면 `nil`.
    static func topic(forFlight code: String, topics: [Topic]) -> Topic? {
        let key = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !key.isEmpty else { return nil }
        return topics.first { $0.flightCode.uppercased() == key }
    }

    /// 멘션 칩을 눌렀을 때 낼 동작: 그 직원의 정보 팝오버(C8). 일치 직원이 없으면 `nil`(아무 일도 없음).
    static func action(forMention name: String, members: [Member]) -> TerminalAction? {
        member(forMention: name, members: members).map { .showAgentInfo(profile: $0.profile) }
    }

    /// 편명 칩을 눌렀을 때 낼 동작: 그 주제 선택(C3와 같은 `selectTopic`). 없는 편명이면 `nil`.
    static func action(forFlight code: String, topics: [Topic]) -> TerminalAction? {
        topic(forFlight: code, topics: topics).map { .selectTopic($0.id) }
    }
}
