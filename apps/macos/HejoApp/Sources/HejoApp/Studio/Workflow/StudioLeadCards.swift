import SwiftUI
import HejoCore

// 개발팀장 대화(계약 "개발팀장과 외주") 화면 부품. 팀장은 추천·제안만 하고 결정은 모두 사용자가 카드 버튼으로 한다.
// StudioRelayLine과 StudioAttentionBadge는 갈래 V(Studio/Workspace)가 쓰는 경계다.

/// 시작 화면 위의 한 줄 팀장 추천. 미리 고를 뿐 시작하지 않는다.
struct StudioRecommendationLine: View {
    let recommendation: StudioDevRecommendation
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "lightbulb").foregroundStyle(palette.accent)
            Text(verbatim: StudioLeadNames.recommendation(recommendation))
                .foregroundStyle(palette.cardSubtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("studio.flow.start.recommendation")
    }
}

/// 팀장 제안 카드(card.kind proposal). 수락·닫기만 보내고, grant 수락 뒤에는 기존 등록·부여 화면을 연다.
struct StudioProposalCard: View {
    let card: StudioDevCard
    let job: StudioDevJob
    let actions: StudioFlowActions
    @Environment(\.palette) private var palette
    @Local private var busy = false
    @Local private var failed = false
    /// 이 화면에서 방금 처리한 결과(accepted·dismissed). 다음 상태 갱신이 오기 전까지 버튼을 숨긴다.
    @Local private var handled: String? = nil

    var body: some View {
        if let proposal = StudioProposalLogic.find(card, in: job) {
            StudioFlowBox(identifier: "studio.flow.proposal") {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: StudioProposalLogic.kindLabel(proposal)).font(.caption2.bold())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(palette.accent.opacity(0.18), in: Capsule())
                    Text(verbatim: proposal.title).font(.caption.bold()).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(StudioProposalLogic.details(proposal), id: \.label) { detail in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: detail.label).foregroundStyle(palette.cardSubtle).frame(minWidth: 52, alignment: .leading)
                        Text(verbatim: detail.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let line = closedLine(proposal) {
                    StudioFlowNote(text: line, identifier: "studio.flow.proposal.state")
                } else {
                    HStack(spacing: 6) {
                        if let label = StudioProposalLogic.acceptLabel(proposal) {
                            StudioFlowPrimary(label: busy ? "보내는 중…" : label, disabled: busy, identifier: "studio.flow.proposal.accept") {
                                run(proposal, accept: true)
                            }
                        }
                        StudioFlowChip(label: "닫기", disabled: busy, identifier: "studio.flow.proposal.dismiss") { run(proposal, accept: false) }
                    }
                }
                if failed { StudioFlowNote(text: "제안을 처리하지 못했어요. 다시 시도해 주세요.", warning: true) }
            }
        } else {
            StudioFlowNote(text: "이 제안을 찾을 수 없어요.", identifier: "studio.flow.proposal.missing")
        }
    }

    private func closedLine(_ proposal: StudioDevProposal) -> String? {
        if let line = StudioProposalLogic.stateLine(proposal) { return line }
        guard let handled else { return nil }
        return handled == "accepted" ? "수락함" : "닫은 제안"
    }

    private func run(_ proposal: StudioDevProposal, accept: Bool) {
        guard !busy else { return }
        busy = true; failed = false
        Task {
            let ok = accept
                ? await StudioFlowCommands.acceptProposal(proposal, actions)
                : await StudioFlowCommands.dismissProposal(proposal, actions)
            if ok { handled = accept ? "accepted" : "dismissed" } else { failed = true }
            busy = false
        }
    }
}

/// 서버가 팀장에게 보낸 진행 알림(timeline kind relay) 한 줄. 흐리게 그린다.
struct StudioRelayLine: View {
    let item: StudioDevTimelineItem
    @Environment(\.palette) private var palette

    init(item: StudioDevTimelineItem) { self.item = item }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "arrow.turn.down.right").font(.caption2)
            Text(verbatim: item.summary).lineLimit(1).truncationMode(.tail)
        }
        .font(.caption)
        .foregroundStyle(palette.dim)
        .help(item.summary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "진행 알림: " + item.summary))
        .accessibilityIdentifier("studio.flow.relay")
    }
}

/// 사용자 결정이 필요한 것(job.attention) 작은 표시. 모르는 값이나 nil이면 그리지 않는다.
struct StudioAttentionBadge: View {
    let attention: String?
    @Environment(\.palette) private var palette

    init(attention: String?) { self.attention = attention }

    var body: some View {
        if let label = StudioLeadNames.attention(attention) {
            Text(verbatim: label)
                .font(.caption2.bold())
                .foregroundStyle(TerminalPalette.amberInk)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(palette.accent, in: Capsule())
                .accessibilityIdentifier("studio.flow.attention")
        }
    }
}
