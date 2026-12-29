import HejoCore
import SwiftUI

/// 메시지 본문(직원 답·사용자 메시지·고객 카드 markdown 대체 글)을 서식으로 그린다(10단계 추가 7).
/// 말풍선 배경·여백은 부르는 쪽이 입히고, 여기서는 글만 그린다. 칩 누르기는 컨트롤 R1:
/// `@직원` → 그 직원 정보 팝오버(C8 `showAgentInfo`), `HJ001` → 그 주제 선택(C3 `selectTopic`).
/// 일치하는 직원·주제가 없으면 아무 일도 하지 않는다(`MarkdownChipRouting`).
struct MessageBodyText: View {
    let source: String
    let isStreaming: Bool
    let scheme: MarkdownScheme?
    let members: [Member]
    let model: TerminalModel
    /// 직원 답에서 저장된 결과물. 값이 있으면 본문의 결과물을 칩으로 바꾼다(내 글은 `nil`).
    var artifacts: [MessageArtifact]?
    /// 답 전체에서 이 말풍선에 배정된 조각. 없으면 원문을 그린다.
    var visible: [AnswerRevealParts.Visible]?
    /// 한 말풍선이면 본문 안에서만 시계를 돌린다.
    var reveal: AnswerRevealContext?
    @Local private var cache = AnswerRevealCache()

    var body: some View {
        if let visible {
            pieces(visible)
        } else if let reveal, cache.isActive(for: reveal) {
            let parts = cache.parts(texts: [source], isStreaming: isStreaming, artifacts: artifacts ?? [])
            AnswerRevealText(reveal: reveal, parts: parts) { pieces($0) }
        } else {
            whole
        }
    }

    private func pieces(_ visible: [AnswerRevealParts.Visible]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(visible.enumerated()), id: \.offset) { _, part in
                switch part {
                case .markdown(let blocks): formatted(blocks)
                case .chip(let chip, let alpha): artifactChip(chip).opacity(alpha)
                }
            }
        }
    }

    /// 효과 없이 모두 그린다.
    @ViewBuilder private var whole: some View {
        let pieces = artifacts.map { ArtifactFence.pieces(source, artifacts: $0, streaming: isStreaming) } ?? [.markdown(source)]
        if case .markdown(let text)? = pieces.first, pieces.count == 1 {
            formatted(text)
        } else {
            let isLong = ArtifactFence.isLong(pieces)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .markdown(let text): formatted(text, isPlain: isLong)
                    case .chip(let chip): artifactChip(chip)
                    }
                }
            }
        }
    }

    private func artifactChip(_ chip: ArtifactChipModel) -> some View {
        ArtifactChip(chip: chip) { id, version in model.openArtifact(id, version: version) }
    }

    // 렌더러는 폭을 끝까지 채우므로, 짧은 말풍선이 늘어나지 않게 글이 원하는 폭까지만 쓰도록 감싼다.
    private func formatted(_ source: String, isPlain: Bool = false) -> some View {
        ShrinkWrapLayout {
            FormattedMessageText(
                source: source, style: MessageTextStyle(scheme: scheme, isStreaming: isStreaming, isPlain: isPlain),
                onMention: openMention, onFlight: openFlight)
        }
    }

    private func formatted(_ blocks: [RevealedBlock]) -> some View {
        ShrinkWrapLayout {
            FormattedMessageText(
                blocks: blocks, style: MessageTextStyle(scheme: scheme, isStreaming: isStreaming),
                onMention: openMention, onFlight: openFlight)
        }
    }

    private func openMention(_ name: String) {
        if let action = MarkdownChipRouting.action(forMention: name, members: members) { model.submit(action) }
    }

    private func openFlight(_ code: String) {
        if let action = MarkdownChipRouting.action(forFlight: code, topics: model.topics.items) { model.submit(action) }
    }
}
