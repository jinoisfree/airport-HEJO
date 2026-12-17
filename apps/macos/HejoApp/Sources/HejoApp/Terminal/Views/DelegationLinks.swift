// 헤드 위임(V7.7, docs/changes/head-delegation/handoff.md REQ-HDG-05): 헤드의 답 아래 위임 줄과, 직원 표시 이름 찾기.
import HejoCore
import SwiftUI

/// 직원 프로필의 표시 이름 찾기. 위임 줄과 대기 카드가 함께 쓴다.
/// 선택한 프로젝트 구성원(`crew`)을 먼저 보고, 모델이 아는 다른 프로젝트·관제실·금융 공간의 구성원도 본다.
/// 아무 데도 없으면 프로필 이름 그대로(REQ-HDG-05 AC-05).
enum StaffNames {
    /// 이 모델이 아는 직원 전부(앞의 것이 우선).
    @MainActor
    static func knownMembers(_ model: TerminalModel) -> [Member] {
        var all = model.crew
        for project in model.projects.items { all += project.members }
        if let head = model.headProject { all += head.members }
        if let finance = model.financeProject { all += finance.members }
        return all
    }

    /// `members`에서 그 프로필의 표시 이름(앞의 것이 우선). 없으면 프로필 그대로.
    static func displayName(of profile: String, among members: [Member]) -> String {
        members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
    }

    @MainActor
    static func displayName(of profile: String, model: TerminalModel) -> String {
        displayName(of: profile, among: knownMembers(model))
    }
}

/// 헤드의 답 아래 위임 줄(위임마다 한 줄). 누르면 그 위임의 주제로 간다(`TerminalModel.openTopic(id:)`).
struct DelegationLinksView: View {
    let links: [DelegationLink]
    let model: TerminalModel
    @Environment(\.palette) private var palette

    static let accessibilityID = "chat.delegation.link"

    /// 줄 문구: 보고면 "자세히 보기 · <직원>의 <편명> <제목>", 그 밖(넘김)은 "넘긴 작업 · …". 제목이 비면 편명만.
    static func label(for link: DelegationLink, displayName: String) -> String {
        let head = link.isReport ? "자세히 보기" : "넘긴 작업"
        let title = link.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = title.isEmpty ? link.flightCode : "\(link.flightCode) \(title)"
        return "\(head) · \(displayName)의 \(target)"
    }

    var body: some View {
        let members = StaffNames.knownMembers(model)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(links) { link in
                let text = Self.label(for: link, displayName: StaffNames.displayName(of: link.profile, among: members))
                Button { Task { await model.openTopic(id: link.topicID) } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: link.isReport ? "doc.text.magnifyingglass" : "arrow.turn.down.right")
                            .font(.system(size: 11, weight: .semibold))
                        Text(text).font(.system(size: 12, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.accent.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.hejo)
                .accessibilityLabel(text)
                .accessibilityIdentifier(Self.accessibilityID)
            }
        }
    }
}
